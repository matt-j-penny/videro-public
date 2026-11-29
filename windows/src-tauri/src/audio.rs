use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use ffmpeg_next as ffmpeg;
use serde::Deserialize;
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::sync_channel;
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;

const CHUNK_FRAMES: usize = 1024;
const BUFFER_SECONDS: f64 = 0.4;

/// The engine's audio plan: one segment per audible clip, gains per timeline frame from VideroCore.
#[derive(Deserialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct Segment {
    path: String,
    start_frame: i64,
    duration_frames: i64,
    source_start_seconds: f64,
    gain: Option<f32>,
    gains: Option<Vec<f32>>,
}

#[derive(Deserialize)]
pub struct Plan {
    fps: u32,
    segments: Vec<Segment>,
}

impl Segment {
    fn span(&self, fps: f64) -> (f64, f64) {
        (self.start_frame as f64 / fps, (self.start_frame + self.duration_frames) as f64 / fps)
    }

    /// Gain at a fractional frame offset into the clip, linear between frames as the Mac's volume ramps are.
    fn gain_at(&self, offset: f64) -> f32 {
        if let Some(gain) = self.gain {
            return gain;
        }
        let gains = self.gains.as_deref().unwrap_or(&[]);
        if gains.is_empty() {
            return 1.0;
        }
        let i = (offset.floor().max(0.0) as usize).min(gains.len() - 1);
        let next = gains[(i + 1).min(gains.len() - 1)];
        let t = (offset - i as f64).clamp(0.0, 1.0) as f32;
        gains[i] + (next - gains[i]) * t
    }
}

/// Decodes one file from a source time onward as stereo at the output rate.
pub struct SegmentReader {
    input: ffmpeg::format::context::Input,
    decoder: ffmpeg::decoder::Audio,
    stream_index: usize,
    seconds_per_tick: f64,
    skip_until: f64,
    rate: u32,
    step: f64,
    position: f64,
    buffer: VecDeque<(f32, f32)>,
    finished: bool,
}

impl SegmentReader {
    /// `out_rate` of `None` keeps the file's own sample rate.
    pub fn open(path: &str, seconds: f64, out_rate: Option<u32>) -> Result<Self, ffmpeg::Error> {
        let mut input = ffmpeg::format::input(&path)?;
        let stream = input.streams().best(ffmpeg::media::Type::Audio).ok_or(ffmpeg::Error::StreamNotFound)?;
        let stream_index = stream.index();
        let seconds_per_tick = f64::from(stream.time_base());
        let decoder = ffmpeg::codec::context::Context::from_parameters(stream.parameters())?.decoder().audio()?;
        let source_rate = decoder.rate().max(1);
        let rate = out_rate.unwrap_or(source_rate);
        let target = (seconds * 1_000_000.0) as i64;
        // Seeking to 0 lands on the first video sample, which can start after the audio does.
        if target > 0 {
            input.seek(target, ..target)?;
        }
        Ok(Self {
            input,
            decoder,
            stream_index,
            seconds_per_tick,
            skip_until: seconds,
            rate,
            step: source_rate as f64 / rate as f64,
            position: 0.0,
            buffer: VecDeque::new(),
            finished: false,
        })
    }

    fn decode_more(&mut self) {
        let mut frame = ffmpeg::frame::Audio::empty();
        while !self.finished {
            if self.decoder.receive_frame(&mut frame).is_ok() {
                let start = frame.timestamp().or(frame.pts()).map(|t| t as f64 * self.seconds_per_tick);
                let rate = frame.rate().max(1) as f64;
                let mut skip = start.map(|s| ((self.skip_until - s) * rate).round().max(0.0) as usize).unwrap_or(0);
                let buffer = &mut self.buffer;
                crate::samples::for_each_sample(&frame, |values| {
                    if skip > 0 {
                        skip -= 1;
                        return;
                    }
                    let left = values[0];
                    let right = *values.get(1).unwrap_or(&left);
                    buffer.push_back((left, right));
                });
                return;
            }
            match self.input.packets().next() {
                Some((stream, packet)) if stream.index() == self.stream_index => {
                    if self.decoder.send_packet(&packet).is_err() {
                        self.finished = true;
                    }
                }
                Some(_) => {}
                None => {
                    let _ = self.decoder.send_eof();
                    if self.decoder.receive_frame(&mut frame).is_err() {
                        self.finished = true;
                    }
                }
            }
        }
    }

    pub fn rate(&self) -> u32 {
        self.rate
    }

    pub fn is_mono(&self) -> bool {
        self.decoder.channels() < 2
    }

    /// The container's duration, when it states one.
    pub fn duration_seconds(&self) -> Option<f64> {
        let duration = self.input.duration();
        (duration > 0).then(|| duration as f64 / 1_000_000.0)
    }

    /// `count` stereo samples at the output rate; fewer at the end of the file.
    pub fn read(&mut self, count: usize) -> Vec<(f32, f32)> {
        let mut out = Vec::with_capacity(count);
        for _ in 0..count {
            let index = self.position.floor() as usize;
            while self.buffer.len() < index + 2 && !self.finished {
                self.decode_more();
            }
            let Some(&a) = self.buffer.get(index) else { break };
            let b = self.buffer.get(index + 1).copied().unwrap_or(a);
            let t = (self.position - index as f64) as f32;
            out.push((a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t));
            self.position += self.step;
        }
        let consumed = (self.position.floor() as usize).min(self.buffer.len());
        self.buffer.drain(..consumed);
        self.position -= consumed as f64;
        out
    }
}

struct Shared {
    buffer: Mutex<VecDeque<(f32, f32)>>,
    played: AtomicU64,
    stop: AtomicBool,
}

struct Playback {
    shared: Arc<Shared>,
    rate: u32,
    start_seconds: f64,
    threads: Vec<JoinHandle<()>>,
}

/// Plays the timeline mix from a point. The position is what the device has actually played, so video can follow it.
#[derive(Default)]
pub struct Audio(Mutex<Option<Playback>>);

impl Audio {
    pub fn play(&self, plan: Plan, from_seconds: f64) -> Result<(), String> {
        self.stop();
        if !from_seconds.is_finite() || from_seconds < 0.0 || plan.fps == 0 {
            return Err(format!("invalid audio start {from_seconds} at {} fps", plan.fps));
        }
        let shared = Arc::new(Shared { buffer: Mutex::new(VecDeque::new()), played: AtomicU64::new(0), stop: AtomicBool::new(false) });

        let (ready_tx, ready_rx) = sync_channel::<Result<u32, String>>(1);
        let output_shared = shared.clone();
        let output = thread::spawn(move || {
            let started = (|| -> Result<(cpal::Stream, u32), String> {
                let device = cpal::default_host().default_output_device().ok_or("no audio output device")?;
                let config = device.default_output_config().map_err(|e| e.to_string())?.config();
                let (channels, rate) = (config.channels as usize, config.sample_rate);
                let callback_shared = output_shared.clone();
                let stream = device
                    .build_output_stream::<f32, _, _>(
                        config,
                        move |data: &mut [f32], _| {
                            let mut played = 0u64;
                            let mut buffer = callback_shared.buffer.try_lock().ok();
                            for frame in data.chunks_mut(channels) {
                                let (left, right) = match buffer.as_mut().and_then(|b| b.pop_front()) {
                                    Some(sample) => {
                                        played += 1;
                                        sample
                                    }
                                    None => (0.0, 0.0),
                                };
                                for (c, out) in frame.iter_mut().enumerate() {
                                    *out = match (channels, c) {
                                        (1, _) => (left + right) * 0.5,
                                        (_, 0) => left,
                                        (_, 1) => right,
                                        _ => 0.0,
                                    };
                                }
                            }
                            callback_shared.played.fetch_add(played, Ordering::Relaxed);
                        },
                        |error| eprintln!("audio output error: {error}"),
                        None,
                    )
                    .map_err(|e| e.to_string())?;
                stream.play().map_err(|e| e.to_string())?;
                Ok((stream, rate))
            })();
            match started {
                Ok((stream, rate)) => {
                    let _ = ready_tx.send(Ok(rate));
                    while !output_shared.stop.load(Ordering::Relaxed) {
                        thread::sleep(Duration::from_millis(20));
                    }
                    drop(stream);
                }
                Err(error) => {
                    let _ = ready_tx.send(Err(error));
                }
            }
        });
        let rate = match ready_rx.recv() {
            Ok(Ok(rate)) => rate,
            Ok(Err(error)) => {
                let _ = output.join();
                return Err(format!("audio_unavailable: {error}"));
            }
            Err(_) => return Err("audio_unavailable: output thread stopped".into()),
        };

        let mixer_shared = shared.clone();
        let mixer = thread::spawn(move || mix(plan, from_seconds, rate, &mixer_shared));
        *self.0.lock().unwrap() = Some(Playback { shared, rate, start_seconds: from_seconds, threads: vec![output, mixer] });
        Ok(())
    }

    pub fn stop(&self) {
        let playback = self.0.lock().unwrap().take();
        if let Some(playback) = playback {
            playback.shared.stop.store(true, Ordering::Relaxed);
            for thread in playback.threads {
                let _ = thread.join();
            }
        }
    }

    /// Timeline seconds the listener has heard up to, or nil when not playing.
    pub fn position(&self) -> Option<f64> {
        self.0.lock().unwrap().as_ref().map(|p| {
            p.start_seconds + p.shared.played.load(Ordering::Relaxed) as f64 / p.rate as f64
        })
    }
}

fn mix(plan: Plan, from_seconds: f64, rate: u32, shared: &Shared) {
    let max_buffered = (BUFFER_SECONDS * rate as f64) as usize;
    let mut mixer = Mixer::new(plan, from_seconds, rate);
    while !shared.stop.load(Ordering::Relaxed) {
        if shared.buffer.lock().unwrap().len() > max_buffered {
            thread::sleep(Duration::from_millis(5));
            continue;
        }
        let chunk = mixer.next(CHUNK_FRAMES);
        shared.buffer.lock().unwrap().extend(chunk);
    }
}

/// Renders the timeline mix as consecutive stereo chunks from a start time; playback and export share it.
pub struct Mixer {
    plan: Plan,
    from_seconds: f64,
    rate: u32,
    readers: Vec<Option<Result<SegmentReader, ()>>>,
    produced: u64,
    unreadable: Vec<String>,
}

impl Mixer {
    pub fn new(plan: Plan, from_seconds: f64, rate: u32) -> Self {
        let readers = plan.segments.iter().map(|_| None).collect();
        Self { plan, from_seconds, rate, readers, produced: 0, unreadable: Vec::new() }
    }

    /// Files that could not be read and play as silence.
    pub fn unreadable(&self) -> &[String] {
        &self.unreadable
    }

    /// The next `count` samples, clamped to [-1, 1].
    pub fn next(&mut self, count: usize) -> Vec<(f32, f32)> {
        let fps = self.plan.fps as f64;
        let out_rate = self.rate as f64;
        let chunk_start = self.from_seconds + self.produced as f64 / out_rate;
        let chunk_end = chunk_start + count as f64 / out_rate;
        let mut mixed = vec![(0f32, 0f32); count];
        for (segment, reader) in self.plan.segments.iter().zip(self.readers.iter_mut()) {
            let (start, end) = segment.span(fps);
            if end <= chunk_start {
                *reader = None;
                continue;
            }
            if start >= chunk_end {
                continue;
            }
            let first = (((start - chunk_start) * out_rate).ceil().max(0.0) as usize).min(count);
            let last = (((end - chunk_start) * out_rate).floor().max(0.0) as usize).min(count);
            if first >= last {
                continue;
            }
            let (rate, unreadable) = (self.rate, &mut self.unreadable);
            let reader = reader.get_or_insert_with(|| {
                let into_clip = (chunk_start + first as f64 / out_rate - start).max(0.0);
                SegmentReader::open(&segment.path, segment.source_start_seconds + into_clip, Some(rate)).map_err(|error| {
                    eprintln!("audio: cannot read {}: {error}", segment.path);
                    unreadable.push(segment.path.clone());
                })
            });
            let Ok(reader) = reader else { continue };
            for (k, (left, right)) in reader.read(last - first).into_iter().enumerate() {
                let time = chunk_start + (first + k) as f64 / out_rate;
                let gain = segment.gain_at((time - start) * fps);
                mixed[first + k].0 += left * gain;
                mixed[first + k].1 += right * gain;
            }
        }
        self.produced += count as u64;
        mixed.into_iter().map(|(l, r)| (l.clamp(-1.0, 1.0), r.clamp(-1.0, 1.0))).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gains_interpolate_between_frames() {
        let segment = Segment {
            path: String::new(), start_frame: 0, duration_frames: 3, source_start_seconds: 0.0,
            gain: None, gains: Some(vec![0.0, 1.0, 1.0]),
        };
        assert_eq!(segment.gain_at(0.5), 0.5);
        assert_eq!(segment.gain_at(2.9), 1.0);
        assert_eq!(segment.gain_at(-1.0), 0.0);
    }

    #[test]
    fn reader_starts_at_the_source_time_and_resamples() {
        ffmpeg::init().unwrap();
        let path = std::env::temp_dir().join(format!("videro-mix-{}.wav", std::process::id()));
        // Silence for 1 s, then a tone: reading from 1 s must start on the tone.
        let status = std::process::Command::new("ffmpeg")
            .args(["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=mono:d=1"])
            .args(["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=1"])
            .args(["-filter_complex", "[0][1]concat=n=2:v=0:a=1"])
            .arg(&path)
            .status()
            .expect("ffmpeg CLI is needed for this test");
        assert!(status.success());
        let mut reader = SegmentReader::open(path.to_str().unwrap(), 1.0, Some(48_000)).unwrap();
        let samples = reader.read(4_800);
        let _ = std::fs::remove_file(&path);
        assert_eq!(samples.len(), 4_800);
        let loud = samples[100..].iter().filter(|(l, _)| l.abs() > 0.05).count();
        assert!(loud > 1_000, "expected the tone right away, got {loud} loud samples");
        assert!((reader.step - 44_100.0 / 48_000.0).abs() < 1e-9);
    }
}
