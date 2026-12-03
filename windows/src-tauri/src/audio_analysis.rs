use crate::audio::SegmentReader;
use ffmpeg_next as ffmpeg;
use serde::Serialize;
use serde_json::{json, Value};
use sherpa_onnx::{LinearResampler, SileroVadModelConfig, VadModelConfig, VoiceActivityDetector};
use std::f32::consts::FRAC_1_SQRT_2;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::SystemTime;

const RATE: u32 = 16_000;
const VAD_WINDOW: usize = 512;
/// The Mac's AudioEnvelopeExtractor: 40-sample hops at 16 kHz.
const ENVELOPE_HOP: usize = 40;
const ENVELOPE_HOP_SECONDS: f64 = ENVELOPE_HOP as f64 / RATE as f64;
/// The Mac's WaveformExtractor: peaks per second, at most this many per file, normalized above this floor.
const WAVEFORM_PER_SECOND: f64 = 200.0;
const WAVEFORM_MAX_SAMPLES: f64 = 240_000.0;
const NOISE_FLOOR_DB: f32 = -50.0;
/// The Mac's Silero settings: speech from 0.5, held while above 0.35 (sherpa's threshold - 0.15), then duration filters.
const ONSET: f32 = 0.5;
const MIN_SPEECH_SECONDS: f32 = 0.25;
const MIN_SILENCE_SECONDS: f32 = 0.1;
/// Sherpa's C API swaps 0 for its own defaults; 16 samples is under one window, so each window decides alone.
const SHORTEST_DURATION: f32 = 0.001;
/// Speech runs longer than this would make sherpa raise its threshold; no real run gets near it.
const NEVER_SPLIT_SECONDS: f32 = 100_000.0;
const MAX_CACHED: usize = 16;

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Span {
    pub start: f64,
    pub end: f64,
}

/// The engine's speechActivity answer.
#[derive(Serialize, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Speech {
    pub chunk_count: usize,
    pub segments: Vec<Span>,
    pub waveform: Vec<f32>,
}

#[derive(Clone, PartialEq)]
struct FileKey {
    path: String,
    size: u64,
    modified: Option<SystemTime>,
}

#[derive(Clone)]
struct Measured {
    envelope: Arc<Vec<f32>>,
    speech: Option<Arc<Speech>>,
}

/// Answers the engine's speechActivity and loudness callbacks. Each file is decoded once per size and
/// modification time; the speech pass also yields its loudness.
pub struct AudioAnalysis {
    vad_model: PathBuf,
    cache: Mutex<Vec<(FileKey, Measured)>>,
    on_missing_model: Box<dyn Fn() + Send + Sync>,
}

impl AudioAnalysis {
    pub fn new(vad_model: PathBuf, on_missing_model: impl Fn() + Send + Sync + 'static) -> Self {
        AudioAnalysis { vad_model, cache: Mutex::new(Vec::new()), on_missing_model: Box::new(on_missing_model) }
    }

    pub fn answer(&self, callback: &Value) -> Value {
        let path = callback["path"].as_str().ok_or_else(|| "missing path".to_string());
        let answer = match callback["callback"].as_str() {
            Some("speechActivity") if callback["cachedOnly"] == true => path
                .and_then(|p| self.cached_speech(p)?.ok_or_else(|| "pending".to_string()))
                .map(|s| serde_json::to_value(&*s).unwrap_or_default()),
            Some("speechActivity") => path.and_then(|p| self.speech(p)).map(|s| serde_json::to_value(&*s).unwrap_or_default()),
            Some("loudness") => path.and_then(|p| {
                let start = callback["startSeconds"].as_f64().unwrap_or(f64::NAN);
                let end = callback["endSeconds"].as_f64().unwrap_or(f64::NAN);
                self.loudness(p, start, end).map(|samples| json!({"hopSeconds": ENVELOPE_HOP_SECONDS, "samples": samples}))
            }),
            other => Err(format!("unknown callback {other:?}")),
        };
        answer.unwrap_or_else(|error| json!({"error": error}))
    }

    pub fn speech(&self, path: &str) -> Result<Arc<Speech>, String> {
        let key = file_key(path)?;
        if let Some(speech) = self.cached(&key).and_then(|m| m.speech) {
            return Ok(speech);
        }
        if !self.vad_model.is_file() {
            (self.on_missing_model)();
            return Err("model_not_installed".into());
        }
        let (envelope, speech) = match measure(path, Some(&self.vad_model)) {
            Ok((envelope, speech)) => (envelope, speech.expect("a pass with a VAD model measures speech")),
            Err(Failure::NoAudio) => (Vec::new(), Speech { chunk_count: 0, segments: Vec::new(), waveform: Vec::new() }),
            Err(Failure::Other(error)) => return Err(error),
        };
        let speech = Arc::new(speech);
        self.store(key, Measured { envelope: Arc::new(envelope), speech: Some(speech.clone()) });
        Ok(speech)
    }

    /// The file's speech when it has been analyzed and hasn't changed since.
    pub fn cached_speech(&self, path: &str) -> Result<Option<Arc<Speech>>, String> {
        Ok(self.cached(&file_key(path)?).and_then(|m| m.speech))
    }

    pub fn has_speech_model(&self) -> bool {
        self.vad_model.is_file()
    }

    /// The loudness envelope over `start..end` source seconds.
    pub fn loudness(&self, path: &str, start: f64, end: f64) -> Result<Vec<f32>, String> {
        if !start.is_finite() || !end.is_finite() || start < 0.0 || end <= start {
            return Err(format!("invalid_range: {start}..{end}"));
        }
        let key = file_key(path)?;
        let envelope = match self.cached(&key) {
            Some(measured) => measured.envelope,
            None => {
                let envelope = Arc::new(measure(path, None).map_err(Failure::into_message)?.0);
                self.store(key, Measured { envelope: envelope.clone(), speech: None });
                envelope
            }
        };
        if envelope.is_empty() {
            return Err("no_audio".into());
        }
        Ok(envelope_slice(&envelope, start, end).to_vec())
    }

    fn cached(&self, key: &FileKey) -> Option<Measured> {
        let mut cache = self.cache.lock().unwrap();
        let index = cache.iter().position(|(k, _)| k == key)?;
        let entry = cache.remove(index);
        let measured = entry.1.clone();
        cache.push(entry);
        Some(measured)
    }

    fn store(&self, key: FileKey, measured: Measured) {
        let mut cache = self.cache.lock().unwrap();
        cache.retain(|(k, _)| k.path != key.path);
        cache.push((key, measured));
        if cache.len() > MAX_CACHED {
            cache.remove(0);
        }
    }
}

fn file_key(path: &str) -> Result<FileKey, String> {
    let metadata = std::fs::metadata(path).map_err(|e| format!("unreadable_media: {path}: {e}"))?;
    Ok(FileKey { path: path.to_string(), size: metadata.len(), modified: metadata.modified().ok() })
}

enum Failure {
    NoAudio,
    Other(String),
}

impl Failure {
    fn into_message(self) -> String {
        match self {
            Failure::NoAudio => "no_audio".into(),
            Failure::Other(message) => message,
        }
    }
}

/// Decodes the file's first audio stream once: its loudness envelope and, with a VAD model, its speech and waveform.
fn measure(path: &str, vad_model: Option<&Path>) -> Result<(Vec<f32>, Option<Speech>), Failure> {
    let mut reader = SegmentReader::open(path, 0.0, None).map_err(|error| match error {
        ffmpeg::Error::StreamNotFound => Failure::NoAudio,
        error => Failure::Other(format!("unreadable_media: {path}: {error}")),
    })?;
    let rate = reader.rate();
    // AVFoundation mixes stereo to mono at equal power, and the Mac's levels are measured that way.
    let is_mono = reader.is_mono();
    let resampler = match rate {
        RATE => None,
        rate => Some(LinearResampler::create(rate as i32, RATE as i32).ok_or_else(|| Failure::Other("resampler_failed".into()))?),
    };
    let mut detector = match vad_model {
        Some(model) => Some(Detector::new(model).ok_or_else(|| Failure::Other(format!("model_load_failed: {}", model.display())))?),
        None => None,
    };
    let mut peaks = Peaks::new(rate, reader.duration_seconds());
    let mut envelope = Envelope::default();
    loop {
        let samples = reader.read(rate as usize);
        let finished = samples.len() < rate as usize;
        let mono: Vec<f32> = samples.iter().map(|&(left, right)| if is_mono { left } else { (left + right) * FRAC_1_SQRT_2 }).collect();
        if detector.is_some() {
            peaks.push(&mono);
        }
        let mono = match &resampler {
            Some(resampler) => resampler.resample(&mono, finished),
            None => mono,
        };
        envelope.push(&mono);
        if let Some(detector) = &mut detector {
            detector.push(&mono);
        }
        if finished {
            break;
        }
    }
    let speech = detector.map(|detector| {
        let flags = detector.finish();
        Speech { chunk_count: flags.len(), segments: speech_spans(&flags), waveform: peaks.finish() }
    });
    Ok((envelope.finish(), speech))
}

/// Sherpa-onnx Silero VAD fed one 512-sample window at a time, recording whether each window is speech.
struct Detector {
    vad: VoiceActivityDetector,
    pending: Vec<f32>,
    flags: Vec<bool>,
}

impl Detector {
    fn new(model: &Path) -> Option<Self> {
        let config = VadModelConfig {
            silero_vad: SileroVadModelConfig {
                model: Some(model.to_string_lossy().into_owned()),
                threshold: ONSET,
                min_silence_duration: SHORTEST_DURATION,
                min_speech_duration: SHORTEST_DURATION,
                window_size: VAD_WINDOW as i32,
                max_speech_duration: NEVER_SPLIT_SECONDS,
            },
            sample_rate: RATE as i32,
            num_threads: 1,
            ..Default::default()
        };
        let vad = VoiceActivityDetector::create(&config, 60.0)?;
        Some(Detector { vad, pending: Vec::new(), flags: Vec::new() })
    }

    fn push(&mut self, samples: &[f32]) {
        self.pending.extend_from_slice(samples);
        let whole = self.pending.len() / VAD_WINDOW * VAD_WINDOW;
        for window in self.pending[..whole].chunks(VAD_WINDOW) {
            self.vad.accept_waveform(window);
            self.flags.push(self.vad.detected());
            self.vad.clear();
        }
        self.pending.drain(..whole);
    }

    /// One flag per window; a short last window is padded with silence, as the Mac pads it.
    fn finish(mut self) -> Vec<bool> {
        if !self.pending.is_empty() {
            self.pending.resize(VAD_WINDOW, 0.0);
            self.vad.accept_waveform(&self.pending);
            self.flags.push(self.vad.detected());
        }
        self.flags
    }
}

/// The Mac's VADPipeline.binarize with Silero defaults, from sherpa's per-window decisions. Sherpa confirms
/// speech one window after the first window over the onset and ends it one window after the first under the
/// offset, so each run moves a window earlier.
fn speech_spans(flags: &[bool]) -> Vec<Span> {
    let n = flags.len();
    if n == 0 {
        return Vec::new();
    }
    let speech: Vec<bool> = (0..n).map(|i| flags.get(i + 1).map_or(flags[i], |&next| next)).collect();
    let chunk = VAD_WINDOW as f32 / RATE as f32;
    let frame = (n as f32 * chunk) / n as f32;
    let mut runs: Vec<(f32, f32)> = Vec::new();
    let mut start: Option<f32> = None;
    for (i, &is_speech) in speech.iter().enumerate() {
        let time = i as f32 * frame;
        match (is_speech, start) {
            (true, None) => start = Some(time),
            (false, Some(s)) => {
                runs.push((s, time));
                start = None;
            }
            _ => {}
        }
    }
    if let Some(s) = start {
        runs.push((s, n as f32 * frame));
    }
    runs.retain(|(s, e)| e - s >= MIN_SPEECH_SECONDS);
    let mut merged: Vec<(f32, f32)> = Vec::new();
    for run in runs {
        match merged.last_mut() {
            Some(last) if run.0 - last.1 < MIN_SILENCE_SECONDS => last.1 = run.1,
            _ => merged.push(run),
        }
    }
    merged.into_iter().map(|(s, e)| Span { start: s as f64, end: e as f64 }).collect()
}

/// log1p(RMS × 100) per hop of 16 kHz mono; a short last hop is kept.
#[derive(Default)]
struct Envelope {
    values: Vec<f32>,
    sum_squares: f32,
    count: usize,
}

impl Envelope {
    fn push(&mut self, samples: &[f32]) {
        for &sample in samples {
            self.sum_squares += sample * sample;
            self.count += 1;
            if self.count == ENVELOPE_HOP {
                self.flush();
            }
        }
    }

    fn flush(&mut self) {
        self.values.push(((self.sum_squares / self.count as f32).sqrt() * 100.0).ln_1p());
        self.sum_squares = 0.0;
        self.count = 0;
    }

    fn finish(mut self) -> Vec<f32> {
        if self.count > 0 {
            self.flush();
        }
        self.values
    }
}

/// Peak level per hop at the file's own rate, normalized as the Mac's waveform: 0 = full scale, 1 = the floor or quieter.
struct Peaks {
    hop: usize,
    values: Vec<f32>,
    peak: f32,
    count: usize,
}

impl Peaks {
    fn new(rate: u32, duration: Option<f64>) -> Self {
        let per_second = duration.map_or(WAVEFORM_PER_SECOND, |d| WAVEFORM_PER_SECOND.min(WAVEFORM_MAX_SAMPLES / d));
        let hop = ((rate as f64 / per_second).round() as usize).max(1);
        Peaks { hop, values: Vec::new(), peak: 0.0, count: 0 }
    }

    fn push(&mut self, samples: &[f32]) {
        for &sample in samples {
            self.peak = self.peak.max(sample.abs());
            self.count += 1;
            if self.count == self.hop {
                self.values.push(normalized_peak(self.peak));
                self.peak = 0.0;
                self.count = 0;
            }
        }
    }

    fn finish(mut self) -> Vec<f32> {
        if self.count > 0 {
            self.values.push(normalized_peak(self.peak));
        }
        self.values
    }
}

fn normalized_peak(peak: f32) -> f32 {
    if peak <= 0.0 {
        return 1.0;
    }
    (20.0 * peak.log10()).clamp(NOISE_FLOOR_DB, 0.0) / NOISE_FLOOR_DB
}

/// The hops covering `start..end`, as the Mac reads a range: from the hop nearest `start`, short last hop included.
fn envelope_slice(envelope: &[f32], start: f64, end: f64) -> &[f32] {
    let lo = ((start / ENVELOPE_HOP_SECONDS).round() as usize).min(envelope.len());
    let count = ((end - start) / ENVELOPE_HOP_SECONDS - 1e-9).ceil() as usize;
    &envelope[lo..lo.saturating_add(count).min(envelope.len())]
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    fn tone(name: &str, filter: &str) -> PathBuf {
        let path = std::env::temp_dir().join(format!("videro-analysis-{name}-{}.wav", std::process::id()));
        let status = std::process::Command::new("ffmpeg")
            .args(["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", filter, "-ar", "48000"])
            .arg(&path)
            .status()
            .expect("ffmpeg CLI is needed for this test");
        assert!(status.success());
        path
    }

    #[test]
    fn audio_before_the_first_video_frame_is_measured_from_zero() {
        ffmpeg::init().unwrap();
        let path = std::env::temp_dir().join(format!("videro-analysis-late-video-{}.mp4", std::process::id()));
        let status = std::process::Command::new("ffmpeg")
            .args(["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=2"])
            .args(["-itsoffset", "0.5", "-f", "lavfi", "-i", "testsrc2=size=160x120:rate=25:duration=1.5"])
            .args(["-pix_fmt", "yuv420p"])
            .arg(&path)
            .status()
            .expect("ffmpeg CLI is needed for this test");
        assert!(status.success());
        let samples = AudioAnalysis::new(PathBuf::new(), || {}).loudness(path.to_str().unwrap(), 0.0, 10.0).unwrap();
        let _ = std::fs::remove_file(&path);
        assert!((790..=820).contains(&samples.len()), "got {} hops", samples.len());
    }

    #[test]
    fn speech_runs_move_a_window_earlier_and_follow_the_mac_duration_rules() {
        let window = VAD_WINDOW as f32 / RATE as f32;
        let mut flags = vec![false; 100];
        flags[10..30].fill(true);
        flags[31..40].fill(true);
        flags[60..63].fill(true);
        let spans = speech_spans(&flags);
        assert_eq!(spans.len(), 1, "{spans:?}");
        assert!((spans[0].start - (9.0 * window) as f64).abs() < 1e-6);
        assert!((spans[0].end - (39.0 * window) as f64).abs() < 1e-6);

        let mut open = vec![false; 20];
        open[5..].fill(true);
        assert_eq!(speech_spans(&open), vec![Span { start: (4.0 * window) as f64, end: (20.0 * window) as f64 }]);
        assert!(speech_spans(&[]).is_empty());
    }

    #[test]
    fn envelope_is_log_rms_per_hop_with_the_short_hop_kept() {
        let mut envelope = Envelope::default();
        envelope.push(&vec![0.5; ENVELOPE_HOP * 3 + 10]);
        let values = envelope.finish();
        assert_eq!(values.len(), 4);
        assert!(values.iter().all(|v| (v - 51f32.ln()).abs() < 1e-4), "{values:?}");
    }

    #[test]
    fn peaks_are_normalized_like_the_mac_waveform() {
        assert_eq!(normalized_peak(0.0), 1.0);
        assert_eq!(normalized_peak(1.0), 0.0);
        assert!((normalized_peak(0.1) - 0.4).abs() < 1e-6);
        assert_eq!(normalized_peak(1e-4), 1.0);
        assert_eq!(Peaks::new(48_000, Some(10.0)).hop, 240);
        assert_eq!(Peaks::new(48_000, Some(2400.0)).hop, 480);
        assert_eq!(Peaks::new(48_000, None).hop, 240);
    }

    #[test]
    fn a_range_reads_the_hops_from_its_start() {
        let envelope: Vec<f32> = (0..1000).map(|i| i as f32).collect();
        assert_eq!(envelope_slice(&envelope, 1.0, 1.01), &envelope[400..404]);
        assert_eq!(envelope_slice(&envelope, 2.4, 9.0), &envelope[960..]);
        assert!(envelope_slice(&envelope, 5.0, 6.0).is_empty());
        assert_eq!(envelope_slice(&envelope, 0.0, 1e300).len(), 1000);
    }

    #[test]
    fn loudness_follows_the_file_and_bad_requests_fail() {
        ffmpeg::init().unwrap();
        let path = tone("loud", "sine=frequency=440:duration=1");
        let analysis = AudioAnalysis::new(PathBuf::new(), || {});
        let p = path.to_str().unwrap();
        let samples = analysis.loudness(p, 0.25, 0.75).unwrap();
        let again = analysis.loudness(p, 0.25, 0.75).unwrap();
        let _ = std::fs::remove_file(&path);
        assert_eq!(samples.len(), 200);
        assert_eq!(samples, again);
        // ffmpeg's sine source has amplitude 1/8.
        let expected = (0.125f32 / 2f32.sqrt() * 100.0).ln_1p();
        assert!(samples.iter().all(|v| (v - expected).abs() < 0.05), "{:?}", &samples[..4]);
        assert!(analysis.loudness(p, 1.0, 0.5).unwrap_err().starts_with("invalid_range"));
        assert!(analysis.loudness("/nonexistent/x.wav", 0.0, 1.0).unwrap_err().starts_with("unreadable_media"));
    }

    #[test]
    fn speech_needs_the_model_and_says_so() {
        let asked = Arc::new(AtomicUsize::new(0));
        let counter = asked.clone();
        let analysis = AudioAnalysis::new(std::env::temp_dir().join("videro-no-model/silero_vad.onnx"), move || {
            counter.fetch_add(1, Ordering::Relaxed);
        });
        let path = std::env::temp_dir().join(format!("videro-analysis-exists-{}", std::process::id()));
        std::fs::write(&path, b"x").unwrap();
        let reply = analysis.answer(&json!({"callback": "speechActivity", "id": 1, "path": path.to_str().unwrap()}));
        let _ = std::fs::remove_file(&path);
        assert_eq!(reply, json!({"error": "model_not_installed"}));
        assert_eq!(asked.load(Ordering::Relaxed), 1);
        assert_eq!(analysis.answer(&json!({"callback": "loudness", "path": "x"}))["error"], "invalid_range: NaN..NaN");
    }

    #[test]
    fn cached_only_speech_is_pending_until_analyzed_and_never_asks_for_the_model() {
        let asked = Arc::new(AtomicUsize::new(0));
        let counter = asked.clone();
        let analysis = AudioAnalysis::new(std::env::temp_dir().join("videro-no-model/silero_vad.onnx"), move || {
            counter.fetch_add(1, Ordering::Relaxed);
        });
        let path = std::env::temp_dir().join(format!("videro-analysis-pending-{}", std::process::id()));
        std::fs::write(&path, b"x").unwrap();
        let reply = analysis.answer(&json!({"callback": "speechActivity", "id": 1, "path": path.to_str().unwrap(), "cachedOnly": true}));
        let _ = std::fs::remove_file(&path);
        assert_eq!(reply, json!({"error": "pending"}));
        assert_eq!(asked.load(Ordering::Relaxed), 0);
        assert!(!analysis.has_speech_model());
    }

    /// `VIDERO_PARAKEET_MODEL_DIR` is an installed speech model folder; `VIDERO_SPEECH_CLIP` is a recording with speech and pauses.
    /// Prints the speechActivity answer so it can be compared with the Mac's cached analysis of the same file.
    #[test]
    #[ignore]
    fn analyzes_speech_with_the_installed_model() {
        ffmpeg::init().unwrap();
        let dir = PathBuf::from(std::env::var("VIDERO_PARAKEET_MODEL_DIR").expect("set VIDERO_PARAKEET_MODEL_DIR"));
        let clip = std::env::var("VIDERO_SPEECH_CLIP").expect("set VIDERO_SPEECH_CLIP");
        let analysis = AudioAnalysis::new(crate::transcribe::vad_model(&dir), || panic!("the model is installed"));
        let started = std::time::Instant::now();
        let speech = analysis.speech(&clip).unwrap();
        let first = started.elapsed();
        let cached = std::time::Instant::now();
        assert!(Arc::ptr_eq(&speech, &analysis.speech(&clip).unwrap()));
        assert!(!analysis.loudness(&clip, 1.0, 2.0).unwrap().is_empty());
        eprintln!("analyzed in {first:?}, cached in {:?}", cached.elapsed());
        println!("{}", serde_json::to_string(&*speech).unwrap());
        assert!(!speech.segments.is_empty());
        assert!(speech.segments.windows(2).all(|w| w[0].end < w[1].start));
        let seconds = speech.chunk_count as f64 * VAD_WINDOW as f64 / RATE as f64;
        assert!((speech.waveform.len() as f64 / seconds - WAVEFORM_PER_SECOND.min(WAVEFORM_MAX_SAMPLES / seconds)).abs() < 1.0);
    }
}
