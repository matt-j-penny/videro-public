use crate::audio::SegmentReader;
use ffmpeg_next as ffmpeg;
use serde::Serialize;
use sherpa_onnx::{
    LinearResampler, OfflineRecognizer, OfflineRecognizerConfig, OfflineTransducerModelConfig, SileroVadModelConfig,
    VadModelConfig, VoiceActivityDetector,
};
use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::{AppHandle, Manager, Runtime};

const MODEL_URL: &str =
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2";
const VAD_URL: &str = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx";
const MODEL_NAME: &str = "parakeet-tdt-0.6b-v3-int8";
const ARCHIVE_FILES: [&str; 4] = ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"];
const VAD_FILE: &str = "silero_vad.onnx";
const SAMPLE_RATE: i32 = 16_000;
/// The VAD splits speech longer than this at its quietest point; Parakeet is most accurate on utterance-length input.
const MAX_SPEECH_SECONDS: f32 = 20.0;
const VAD_WINDOW: i32 = 512;
const SEGMENT_PAUSE_SECONDS: f64 = 0.8;
const PROGRESS_STEP: f64 = 0.005;

/// The speech model's folder, in the per-user local app data folder: it's large and belongs to this machine.
pub fn model_dir<R: Runtime>(app: &AppHandle<R>) -> Result<PathBuf, String> {
    app.path().app_local_data_dir().map(|dir| dir.join("TranscriptionModels").join(MODEL_NAME)).map_err(|e| format!("no_app_data_dir: {e}"))
}

/// The Silero VAD model installed with the speech model.
pub fn vad_model(dir: &Path) -> PathBuf {
    dir.join(VAD_FILE)
}

#[derive(Serialize, Clone, Debug, PartialEq)]
#[serde(tag = "state", rename_all = "camelCase")]
pub enum ModelStatus {
    NotInstalled,
    Downloading { fraction: f64 },
    Installed,
    Failed { message: String },
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Word {
    pub text: String,
    pub start: f64,
    pub end: f64,
}

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Segment {
    pub text: String,
    pub start: f64,
    pub end: f64,
}

/// The Mac transcript shape. Parakeet reports no language and there is no diarization, so those keys are omitted.
#[derive(Serialize, Debug, PartialEq)]
pub struct Transcript {
    pub text: String,
    pub words: Vec<Word>,
    pub segments: Vec<Segment>,
}

#[derive(Default)]
enum Install {
    #[default]
    Idle,
    Running { fraction: f64, cancel: Arc<AtomicBool> },
    Failed(String),
}

/// Owns the model install and the loaded recognizer, which is reused across transcriptions.
#[derive(Default)]
pub struct Transcriber {
    install: Mutex<Install>,
    recognizer: Mutex<Option<OfflineRecognizer>>,
    running: Mutex<Vec<Arc<AtomicBool>>>,
}

impl Transcriber {
    pub fn status(&self, dir: &Path) -> ModelStatus {
        match &*self.install.lock().unwrap() {
            Install::Running { fraction, .. } => return ModelStatus::Downloading { fraction: *fraction },
            Install::Failed(message) => return ModelStatus::Failed { message: message.clone() },
            Install::Idle => {}
        }
        if is_installed(dir) { ModelStatus::Installed } else { ModelStatus::NotInstalled }
    }

    /// Downloads and installs the model; `report` gets each status change. Cancelling returns `cancelled`.
    pub fn install(&self, dir: &Path, mut report: impl FnMut(ModelStatus)) -> Result<(), String> {
        let cancel = {
            let mut install = self.install.lock().unwrap();
            if matches!(*install, Install::Running { .. }) {
                return Err("install_in_progress".into());
            }
            if is_installed(dir) {
                *install = Install::Idle;
                return Ok(());
            }
            let cancel = Arc::new(AtomicBool::new(false));
            *install = Install::Running { fraction: 0.0, cancel: cancel.clone() };
            cancel
        };
        report(ModelStatus::Downloading { fraction: 0.0 });
        let result = download_model(dir, &cancel, |fraction| {
            if let Install::Running { fraction: current, .. } = &mut *self.install.lock().unwrap() {
                *current = fraction;
            }
            report(ModelStatus::Downloading { fraction });
        });
        let result = if cancel.load(Ordering::Relaxed) { Err("cancelled".to_string()) } else { result };
        *self.install.lock().unwrap() = match &result {
            Err(message) if message != "cancelled" => Install::Failed(message.clone()),
            _ => Install::Idle,
        };
        report(self.status(dir));
        result
    }

    pub fn cancel_install(&self) {
        if let Install::Running { cancel, .. } = &*self.install.lock().unwrap() {
            cancel.store(true, Ordering::Relaxed);
        }
    }

    /// One transcription runs at a time; later calls wait for the recognizer.
    pub fn transcribe(&self, dir: &Path, media: &str, range: Option<(f64, f64)>) -> Result<Transcript, String> {
        if let Some((start, end)) = range {
            if !start.is_finite() || !end.is_finite() || start < 0.0 || end <= start {
                return Err(format!("invalid_range: {start}..{end}"));
            }
        }
        self.with_recognizer(dir, |recognizer, cancel| transcribe(recognizer, &dir.join(VAD_FILE), media, range, cancel))
    }

    /// Transcribes a voice note recorded as 16 kHz mono samples.
    pub fn transcribe_samples(&self, dir: &Path, samples: &[f32]) -> Result<Transcript, String> {
        self.with_recognizer(dir, |recognizer, cancel| {
            let vad = voice_activity_detector(&dir.join(VAD_FILE))?;
            let mut words = Vec::new();
            recognize_speech(recognizer, &vad, samples, true, 0.0, &mut words, cancel)?;
            Ok(transcript(words))
        })
    }

    /// Runs `work` with the loaded recognizer as one cancellable transcription.
    fn with_recognizer<T>(
        &self,
        dir: &Path,
        work: impl FnOnce(&OfflineRecognizer, &AtomicBool) -> Result<T, String>,
    ) -> Result<T, String> {
        let cancel = Arc::new(AtomicBool::new(false));
        self.running.lock().unwrap().push(cancel.clone());
        let result = (|| {
            let mut recognizer = self.recognizer.lock().unwrap();
            if cancel.load(Ordering::Relaxed) {
                return Err("cancelled".into());
            }
            if !is_installed(dir) {
                return Err("model_not_installed".into());
            }
            if recognizer.is_none() {
                *recognizer = Some(
                    OfflineRecognizer::create(&recognizer_config(dir))
                        .ok_or_else(|| format!("model_load_failed: {}", dir.display()))?,
                );
            }
            work(recognizer.as_ref().unwrap(), &cancel)
        })();
        self.running.lock().unwrap().retain(|c| !Arc::ptr_eq(c, &cancel));
        result
    }

    /// Cancels every running and waiting transcription.
    pub fn cancel_transcriptions(&self) {
        for cancel in self.running.lock().unwrap().iter() {
            cancel.store(true, Ordering::Relaxed);
        }
    }

    /// Deletes the installed model once no transcription holds it; refused while it downloads.
    pub fn remove(&self, dir: &Path) -> Result<(), String> {
        if matches!(*self.install.lock().unwrap(), Install::Running { .. }) {
            return Err("install_in_progress".into());
        }
        self.cancel_transcriptions();
        let mut recognizer = self.recognizer.lock().unwrap();
        *recognizer = None;
        *self.install.lock().unwrap() = Install::Idle;
        match fs::remove_dir_all(dir) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => Err(format!("remove_failed: {e}")),
            _ => Ok(()),
        }
    }
}

/// The file's first audio stream as 16 kHz mono 16-bit WAV, the upload Deepgram gets as on the Mac.
pub fn wav_16k_mono(media: &str) -> Result<Vec<u8>, String> {
    let mut reader = crate::audio::SegmentReader::open(media, 0.0, Some(SAMPLE_RATE as u32)).map_err(|error| match error {
        ffmpeg::Error::StreamNotFound => format!("no_audio: {media} has no audio track"),
        error => format!("unreadable_media: {media}: {error}"),
    })?;
    let mut pcm = Vec::new();
    loop {
        let samples = reader.read(SAMPLE_RATE as usize);
        for (left, right) in &samples {
            let mono = ((left + right) * 0.5).clamp(-1.0, 1.0);
            pcm.extend_from_slice(&((mono * 32767.0).round() as i16).to_le_bytes());
        }
        if samples.len() < SAMPLE_RATE as usize {
            break;
        }
    }
    let rate = SAMPLE_RATE as u32;
    let mut wav = Vec::with_capacity(44 + pcm.len());
    wav.extend_from_slice(b"RIFF");
    wav.extend_from_slice(&(36 + pcm.len() as u32).to_le_bytes());
    wav.extend_from_slice(b"WAVEfmt ");
    wav.extend_from_slice(&16u32.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&1u16.to_le_bytes());
    wav.extend_from_slice(&rate.to_le_bytes());
    wav.extend_from_slice(&(rate * 2).to_le_bytes());
    wav.extend_from_slice(&2u16.to_le_bytes());
    wav.extend_from_slice(&16u16.to_le_bytes());
    wav.extend_from_slice(b"data");
    wav.extend_from_slice(&(pcm.len() as u32).to_le_bytes());
    wav.extend_from_slice(&pcm);
    Ok(wav)
}

fn is_installed(dir: &Path) -> bool {
    ARCHIVE_FILES.iter().chain([&VAD_FILE]).all(|name| fs::metadata(dir.join(name)).is_ok_and(|m| m.is_file() && m.len() > 0))
}

fn recognizer_config(dir: &Path) -> OfflineRecognizerConfig {
    let file = |name: &str| Some(dir.join(name).to_string_lossy().into_owned());
    let mut config = OfflineRecognizerConfig::default();
    config.model_config.transducer = OfflineTransducerModelConfig {
        encoder: file("encoder.int8.onnx"),
        decoder: file("decoder.int8.onnx"),
        joiner: file("joiner.int8.onnx"),
    };
    config.model_config.tokens = file("tokens.txt");
    config.model_config.model_type = Some("nemo_transducer".into());
    config.model_config.num_threads = std::thread::available_parallelism().map_or(4, |n| n.get().min(8)) as i32;
    config
}

fn vad_config(model: &Path) -> VadModelConfig {
    VadModelConfig {
        silero_vad: SileroVadModelConfig {
            model: Some(model.to_string_lossy().into_owned()),
            threshold: 0.5,
            min_silence_duration: 0.5,
            min_speech_duration: 0.25,
            window_size: VAD_WINDOW,
            max_speech_duration: MAX_SPEECH_SECONDS,
        },
        sample_rate: SAMPLE_RATE,
        num_threads: 1,
        ..Default::default()
    }
}

/// Transcribes a file's first audio stream, or `range` of it in source seconds. Times in the result are source seconds.
pub fn transcribe(
    recognizer: &OfflineRecognizer,
    vad_model: &Path,
    media: &str,
    range: Option<(f64, f64)>,
    cancel: &AtomicBool,
) -> Result<Transcript, String> {
    let start = range.map_or(0.0, |(start, _)| start);
    let mut reader = SegmentReader::open(media, start, None).map_err(|error| match error {
        ffmpeg::Error::StreamNotFound => format!("no_audio: {media} has no audio track"),
        error => format!("unreadable_media: {media}: {error}"),
    })?;
    let rate = reader.rate();
    let mut remaining = range.map(|(start, end)| ((end - start) * rate as f64).round() as usize);
    let resampler = match rate as i32 {
        SAMPLE_RATE => None,
        rate => Some(LinearResampler::create(rate, SAMPLE_RATE).ok_or("resampler_failed")?),
    };
    let vad = voice_activity_detector(vad_model)?;
    let mut words = Vec::new();
    loop {
        if cancel.load(Ordering::Relaxed) {
            return Err("cancelled".into());
        }
        let want = remaining.map_or(rate as usize, |r| r.min(rate as usize));
        let samples = reader.read(want);
        if let Some(r) = &mut remaining {
            *r -= samples.len();
        }
        let finished = samples.len() < want || remaining == Some(0);
        let mono: Vec<f32> = samples.iter().map(|(left, right)| (left + right) * 0.5).collect();
        let mono = match &resampler {
            Some(resampler) => resampler.resample(&mono, finished),
            None => mono,
        };
        recognize_speech(recognizer, &vad, &mono, finished, start, &mut words, cancel)?;
        if finished {
            return Ok(transcript(words));
        }
    }
}

fn voice_activity_detector(model: &Path) -> Result<VoiceActivityDetector, String> {
    VoiceActivityDetector::create(&vad_config(model), MAX_SPEECH_SECONDS * 2.0)
        .ok_or_else(|| format!("model_load_failed: {}", model.display()))
}

/// Feeds 16 kHz mono samples to the VAD and recognizes each utterance it finishes; `start` offsets word times.
fn recognize_speech(
    recognizer: &OfflineRecognizer,
    vad: &VoiceActivityDetector,
    mono: &[f32],
    finished: bool,
    start: f64,
    words: &mut Vec<Word>,
    cancel: &AtomicBool,
) -> Result<(), String> {
    // The VAD dates speech from the end of each call, so it gets one window at a time.
    for window in mono.chunks(VAD_WINDOW as usize) {
        vad.accept_waveform(window);
    }
    if finished {
        vad.flush();
    }
    while let Some(speech) = vad.front() {
        if cancel.load(Ordering::Relaxed) {
            return Err("cancelled".into());
        }
        let offset = start + speech.start() as f64 / SAMPLE_RATE as f64;
        let length = speech.n() as f64 / SAMPLE_RATE as f64;
        words.extend(recognize(recognizer, speech.samples(), offset, length)?);
        drop(speech);
        vad.pop();
    }
    Ok(())
}

fn recognize(recognizer: &OfflineRecognizer, samples: &[f32], offset: f64, length: f64) -> Result<Vec<Word>, String> {
    let stream = recognizer.create_stream();
    stream.accept_waveform(SAMPLE_RATE, samples);
    recognizer.decode(&stream);
    let result = stream.get_result().ok_or("recognition_failed: no result")?;
    let starts = result.timestamps.unwrap_or_default();
    if starts.len() != result.tokens.len() {
        return Err("recognition_failed: missing token timestamps".into());
    }
    Ok(words(&timed_tokens(&result.tokens, &starts, result.durations.as_deref(), offset, length)))
}

#[derive(Debug, PartialEq)]
struct TimedToken {
    text: String,
    start: f64,
    end: f64,
}

/// Moves chunk-relative token times to source seconds, rounded to the millisecond.
/// A token ends after its duration, or else where the next one starts, or else at the end of the chunk.
fn timed_tokens(tokens: &[String], starts: &[f32], durations: Option<&[f32]>, offset: f64, length: f64) -> Vec<TimedToken> {
    let seconds = |t: f64| ((offset + t) * 1000.0).round() / 1000.0;
    tokens
        .iter()
        .zip(starts)
        .enumerate()
        .map(|(i, (text, &start))| {
            let start = start as f64;
            let end = match durations.and_then(|d| d.get(i)) {
                Some(&duration) => start + duration as f64,
                None => starts.get(i + 1).map_or(length, |&next| next as f64),
            };
            TimedToken { text: text.clone(), start: seconds(start), end: seconds(end.max(start)) }
        })
        .collect()
}

/// SentencePiece pieces starting with "▁", which sherpa-onnx reports as a space, begin a word;
/// the rest, punctuation included, join the word before.
fn words(tokens: &[TimedToken]) -> Vec<Word> {
    let mut words: Vec<Word> = Vec::new();
    for token in tokens {
        match (token.text.strip_prefix([' ', '▁']), words.last_mut()) {
            (None, Some(word)) => {
                word.text.push_str(&token.text);
                word.end = token.end;
            }
            (piece, _) => words.push(Word {
                text: piece.unwrap_or(&token.text).to_string(),
                start: token.start,
                end: token.end,
            }),
        }
    }
    words.retain(|word| !word.text.trim().is_empty());
    words
}

fn ends_sentence(word: &str) -> bool {
    word.trim_end_matches(['"', '\'', ')', ']', '»', '”', '’']).ends_with(['.', '?', '!', '…'])
}

/// Segments end at sentence-ending punctuation or a long pause.
fn transcript(words: Vec<Word>) -> Transcript {
    let mut segments = Vec::new();
    let mut first = 0;
    for (i, word) in words.iter().enumerate() {
        let pause = words.get(i + 1).is_none_or(|next| next.start - word.end >= SEGMENT_PAUSE_SECONDS);
        if pause || ends_sentence(&word.text) {
            let span = &words[first..=i];
            let text = span.iter().map(|w| w.text.as_str()).collect::<Vec<_>>().join(" ");
            segments.push(Segment { text, start: span[0].start, end: word.end });
            first = i + 1;
        }
    }
    let text = segments.iter().map(|s| s.text.as_str()).collect::<Vec<_>>().join(" ");
    Transcript { text, words, segments }
}

/// Writes the transcript JSON beside `destination`, then renames it into place.
pub fn write_transcript(transcript: &Transcript, destination: &Path) -> Result<(), String> {
    let json = serde_json::to_vec(transcript).map_err(|e| format!("encode_failed: {e}"))?;
    let staging = unique_sibling(destination, "partial.json")?;
    let written = fs::write(&staging, json).and_then(|()| fs::rename(&staging, destination));
    if written.is_err() {
        let _ = fs::remove_file(&staging);
    }
    written.map_err(|e| format!("write_failed: {}: {e}", destination.display()))
}

fn unique_sibling(path: &Path, suffix: &str) -> Result<PathBuf, String> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let name = path.file_name().ok_or_else(|| format!("invalid_path: {}", path.display()))?.to_string_lossy();
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_nanos());
    let n = NEXT.fetch_add(1, Ordering::Relaxed);
    Ok(path.with_file_name(format!(".{name}.{}-{nanos}-{n}.{suffix}", std::process::id())))
}

/// Downloads into a unique sibling folder, checks every file arrived, then renames it into place.
fn download_model(dir: &Path, cancel: &AtomicBool, progress: impl FnMut(f64)) -> Result<(), String> {
    let parent = dir.parent().ok_or("invalid_path")?;
    fs::create_dir_all(parent).map_err(|e| format!("install_failed: {}: {e}", parent.display()))?;
    let staging = unique_sibling(dir, "staging")?;
    let result = (|| {
        fs::create_dir(&staging).map_err(|e| format!("install_failed: {}: {e}", staging.display()))?;
        let agent = ureq::AgentBuilder::new().timeout_connect(Duration::from_secs(30)).timeout_read(Duration::from_secs(60)).build();
        let get = |url: &str| agent.get(url).call().map_err(|e| format!("download_failed: {url}: {e}"));
        let vad = get(VAD_URL)?;
        let mut file = fs::File::create(staging.join(VAD_FILE)).map_err(|e| format!("install_failed: {e}"))?;
        io::copy(&mut Cancellable { inner: vad.into_reader(), cancel }, &mut file).map_err(|e| format!("download_failed: {VAD_URL}: {e}"))?;
        let archive = get(MODEL_URL)?;
        let total = archive.header("Content-Length").and_then(|v| v.parse::<u64>().ok()).filter(|&n| n > 0);
        let reader = Progress { inner: Cancellable { inner: archive.into_reader(), cancel }, read: 0, total, reported: 0.0, progress };
        unpack_model(reader, &staging)?;
        if !is_installed(&staging) {
            return Err("invalid_model: missing files after download".into());
        }
        if dir.exists() {
            fs::remove_dir_all(dir).map_err(|e| format!("install_failed: {}: {e}", dir.display()))?;
        }
        fs::rename(&staging, dir).map_err(|e| format!("install_failed: {}: {e}", dir.display()))
    })();
    if result.is_err() {
        let _ = fs::remove_dir_all(&staging);
    }
    result
}

/// Extracts the model files from the release archive as it streams in.
fn unpack_model(reader: impl Read, staging: &Path) -> Result<(), String> {
    let mut archive = tar::Archive::new(bzip2::read::MultiBzDecoder::new(reader));
    let entries = archive.entries().map_err(|e| format!("download_failed: {e}"))?;
    for entry in entries {
        let mut entry = entry.map_err(|e| format!("download_failed: {e}"))?;
        let path = entry.path().map_err(|e| format!("invalid_model: {e}"))?.into_owned();
        let Some(name) = path.file_name().and_then(|n| n.to_str()).filter(|n| ARCHIVE_FILES.contains(n)) else { continue };
        if !entry.header().entry_type().is_file() {
            continue;
        }
        let mut file = fs::File::create(staging.join(name)).map_err(|e| format!("install_failed: {e}"))?;
        io::copy(&mut entry, &mut file).map_err(|e| format!("download_failed: {e}"))?;
    }
    Ok(())
}

struct Cancellable<'a, R> {
    inner: R,
    cancel: &'a AtomicBool,
}

impl<R: Read> Read for Cancellable<'_, R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.cancel.load(Ordering::Relaxed) {
            return Err(io::Error::other("cancelled"));
        }
        self.inner.read(buf)
    }
}

struct Progress<R, F> {
    inner: R,
    read: u64,
    total: Option<u64>,
    reported: f64,
    progress: F,
}

impl<R: Read, F: FnMut(f64)> Read for Progress<R, F> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let n = self.inner.read(buf)?;
        self.read += n as u64;
        if let Some(total) = self.total {
            let fraction = (self.read as f64 / total as f64).min(1.0);
            if fraction - self.reported >= PROGRESS_STEP {
                self.reported = fraction;
                (self.progress)(fraction);
            }
        }
        Ok(n)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn token(text: &str, start: f64, end: f64) -> TimedToken {
        TimedToken { text: text.into(), start, end }
    }

    fn word(text: &str, start: f64, end: f64) -> Word {
        Word { text: text.into(), start, end }
    }

    #[test]
    fn token_times_move_to_source_seconds() {
        let tokens: Vec<String> = ["▁Hel", "lo", ","].map(String::from).into();
        let durations = [0.08, 0.16, 0.08];
        assert_eq!(
            timed_tokens(&tokens, &[0.0, 0.08, 0.24], Some(&durations), 12.5, 1.0),
            vec![token("▁Hel", 12.5, 12.58), token("lo", 12.58, 12.74), token(",", 12.74, 12.82)]
        );
    }

    #[test]
    fn tokens_without_durations_end_where_the_next_starts_or_at_the_chunk_end() {
        let tokens: Vec<String> = ["▁a", "▁b"].map(String::from).into();
        assert_eq!(
            timed_tokens(&tokens, &[0.1, 0.4], None, 2.0, 0.9),
            vec![token("▁a", 2.1, 2.4), token("▁b", 2.4, 2.9)]
        );
    }

    #[test]
    fn pieces_join_into_words_with_their_punctuation() {
        let tokens = [
            token("▁Hel", 0.0, 0.1), token("lo", 0.1, 0.2), token(",", 0.2, 0.25),
            token("▁", 0.3, 0.32), token("5", 0.32, 0.4), token(" world", 0.5, 0.8), token(".", 0.8, 0.85),
        ];
        assert_eq!(words(&tokens), vec![word("Hello,", 0.0, 0.25), word("5", 0.3, 0.4), word("world.", 0.5, 0.85)]);
    }

    #[test]
    fn segments_end_at_sentence_punctuation_and_long_pauses() {
        let transcript = transcript(vec![
            word("Hi", 0.0, 0.3), word("there.", 0.35, 0.7), word("Is", 0.8, 0.9), word("it", 0.95, 1.0),
            word("\"done?\"", 1.1, 1.4), word("Then", 1.5, 1.7), word("wait", 3.0, 3.3),
        ]);
        let spans: Vec<_> = transcript.segments.iter().map(|s| (s.text.as_str(), s.start, s.end)).collect();
        assert_eq!(spans, vec![("Hi there.", 0.0, 0.7), ("Is it \"done?\"", 0.8, 1.4), ("Then", 1.5, 1.7), ("wait", 3.0, 3.3)]);
        assert_eq!(transcript.text, "Hi there. Is it \"done?\" Then wait");
    }

    #[test]
    fn transcript_json_matches_the_mac_shape() {
        let json = serde_json::to_value(transcript(vec![word("Hi.", 1.0, 1.5)])).unwrap();
        assert_eq!(
            json,
            serde_json::json!({
                "text": "Hi.",
                "words": [{ "text": "Hi.", "start": 1.0, "end": 1.5 }],
                "segments": [{ "text": "Hi.", "start": 1.0, "end": 1.5 }],
            })
        );
        assert!(transcript(Vec::new()).segments.is_empty());
    }

    #[test]
    fn status_serializes_with_a_state_tag() {
        assert_eq!(serde_json::to_value(ModelStatus::Downloading { fraction: 0.5 }).unwrap(), serde_json::json!({ "state": "downloading", "fraction": 0.5 }));
        assert_eq!(serde_json::to_value(ModelStatus::NotInstalled).unwrap(), serde_json::json!({ "state": "notInstalled" }));
    }

    fn archive(files: &[(&str, &[u8])]) -> Vec<u8> {
        let mut builder = tar::Builder::new(bzip2::write::BzEncoder::new(Vec::new(), bzip2::Compression::fast()));
        for (path, contents) in files {
            let mut header = tar::Header::new_gnu();
            header.set_size(contents.len() as u64);
            header.set_mode(0o644);
            header.set_cksum();
            builder.append_data(&mut header, path, *contents).unwrap();
        }
        builder.into_inner().unwrap().finish().unwrap()
    }

    fn temp_dir(name: &str) -> PathBuf {
        let dir = unique_sibling(&std::env::temp_dir().join(name), "test").unwrap();
        fs::create_dir(&dir).unwrap();
        dir
    }

    #[test]
    fn unpacking_keeps_only_the_model_files() {
        let root = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8";
        let mut files: Vec<(String, &[u8])> = ARCHIVE_FILES.iter().map(|name| (format!("{root}/{name}"), b"x".as_slice())).collect();
        files.push((format!("{root}/test_wavs/en.wav"), b"wav"));
        let files: Vec<(&str, &[u8])> = files.iter().map(|(p, c)| (p.as_str(), *c)).collect();
        let dir = temp_dir("videro-unpack");
        unpack_model(archive(&files).as_slice(), &dir).unwrap();
        let mut names: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().file_name().into_string().unwrap()).collect();
        fs::remove_dir_all(&dir).unwrap();
        names.sort();
        assert_eq!(names, ["decoder.int8.onnx", "encoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"]);
    }

    #[test]
    fn cancelling_stops_the_download_stream() {
        let cancel = AtomicBool::new(true);
        let dir = temp_dir("videro-unpack-cancel");
        let data = archive(&[("a/tokens.txt", b"x")]);
        let result = unpack_model(Cancellable { inner: data.as_slice(), cancel: &cancel }, &dir);
        fs::remove_dir_all(&dir).unwrap();
        assert!(result.unwrap_err().contains("cancelled"));
    }

    #[test]
    fn writing_a_transcript_replaces_the_destination_and_leaves_no_staging_file() {
        let dir = temp_dir("videro-transcript");
        let destination = dir.join("out.json");
        fs::write(&destination, "old").unwrap();
        write_transcript(&transcript(vec![word("Hi.", 0.0, 0.5)]), &destination).unwrap();
        let written: serde_json::Value = serde_json::from_slice(&fs::read(&destination).unwrap()).unwrap();
        let entries = fs::read_dir(&dir).unwrap().count();
        fs::remove_dir_all(&dir).unwrap();
        assert_eq!(written["text"], "Hi.");
        assert_eq!(entries, 1);
    }

    #[test]
    fn transcribing_needs_an_installed_model_and_a_valid_range() {
        let transcriber = Transcriber::default();
        let missing = std::env::temp_dir().join("videro-no-model");
        assert_eq!(transcriber.status(&missing), ModelStatus::NotInstalled);
        assert!(transcriber.transcribe(&missing, "x.wav", Some((2.0, 1.0))).unwrap_err().starts_with("invalid_range"));
        assert!(transcriber.transcribe(&missing, "x.wav", Some((0.0, f64::NAN))).unwrap_err().starts_with("invalid_range"));
        assert_eq!(transcriber.transcribe(&missing, "x.wav", None).unwrap_err(), "model_not_installed");
        assert_eq!(transcriber.transcribe_samples(&missing, &[0.0; 16]).unwrap_err(), "model_not_installed");
    }

    /// `VIDERO_PARAKEET_MODEL_DIR` is an installed model folder; `VIDERO_VOICE_NOTE` is raw 16 kHz mono f32le speech saying "make this shot shorter".
    #[test]
    #[ignore]
    fn transcribes_a_voice_note_from_samples() {
        let dir = PathBuf::from(std::env::var("VIDERO_PARAKEET_MODEL_DIR").expect("set VIDERO_PARAKEET_MODEL_DIR"));
        let bytes = fs::read(std::env::var("VIDERO_VOICE_NOTE").expect("set VIDERO_VOICE_NOTE")).unwrap();
        let samples: Vec<f32> = bytes.chunks_exact(4).map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])).collect();
        let note = Transcriber::default().transcribe_samples(&dir, &samples).unwrap();
        println!("{}", note.text);
        assert!(note.text.to_lowercase().contains("shot shorter"));
    }

    /// `VIDERO_PARAKEET_MODEL_DIR` is an installed model folder; `VIDERO_SPEECH_CLIP` has at least two sentences with a pause between.
    #[test]
    #[ignore]
    fn transcribes_speech_with_the_installed_model() {
        ffmpeg::init().unwrap();
        let dir = PathBuf::from(std::env::var("VIDERO_PARAKEET_MODEL_DIR").expect("set VIDERO_PARAKEET_MODEL_DIR"));
        let clip = std::env::var("VIDERO_SPEECH_CLIP").expect("set VIDERO_SPEECH_CLIP");
        let transcriber = Transcriber::default();
        assert_eq!(transcriber.status(&dir), ModelStatus::Installed);
        let whole = transcriber.transcribe(&dir, &clip, None).unwrap();
        println!("{}", serde_json::to_string_pretty(&whole).unwrap());
        assert!(whole.segments.len() >= 2);
        assert!(whole.words.windows(2).all(|w| w[0].start <= w[0].end && w[0].end <= w[1].start));

        let second = &whole.segments[1];
        let from = (whole.segments[0].end + second.start) / 2.0;
        let tail = transcriber.transcribe(&dir, &clip, Some((from, second.end + 0.3))).unwrap();
        println!("from {from}: {}", serde_json::to_string(&tail.words).unwrap());
        assert_eq!(tail.text, second.text);
        assert!((tail.words[0].start - second.start).abs() < 0.1);

        let recognizer = transcriber.recognizer.lock().unwrap();
        let cancelled = transcribe(recognizer.as_ref().unwrap(), &dir.join(VAD_FILE), &clip, None, &AtomicBool::new(true));
        assert_eq!(cancelled.unwrap_err(), "cancelled");
    }

    #[test]
    fn deepgram_uploads_are_16k_mono_wav_of_the_whole_file() {
        ffmpeg::init().unwrap();
        let dir = temp_dir("videro-wav");
        let clip = dir.join("tone.m4a");
        let made = std::process::Command::new("ffmpeg")
            .args(["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=1.5", "-ac", "2"])
            .arg(&clip)
            .status()
            .expect("ffmpeg CLI is needed");
        assert!(made.success());
        let wav = wav_16k_mono(clip.to_str().unwrap()).unwrap();
        let missing = wav_16k_mono(dir.join("none.m4a").to_str().unwrap());
        fs::remove_dir_all(&dir).unwrap();
        assert_eq!(&wav[..4], b"RIFF");
        assert_eq!(u32::from_le_bytes(wav[24..28].try_into().unwrap()), 16_000);
        assert_eq!(u16::from_le_bytes(wav[22..24].try_into().unwrap()), 1);
        let seconds = (wav.len() - 44) as f64 / 32_000.0;
        assert!((seconds - 1.5).abs() < 0.1, "{seconds}");
        assert!(missing.unwrap_err().starts_with("unreadable_media"));
    }

    #[test]
    fn removing_the_model_deletes_its_folder_and_tolerates_a_missing_one() {
        let dir = temp_dir("videro-remove-model");
        fs::write(dir.join("tokens.txt"), "x").unwrap();
        let transcriber = Transcriber::default();
        transcriber.remove(&dir).unwrap();
        assert!(!dir.exists());
        transcriber.remove(&dir).unwrap();
    }
}

