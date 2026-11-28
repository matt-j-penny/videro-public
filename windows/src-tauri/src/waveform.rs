use ffmpeg_next as ffmpeg;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

pub const PEAKS_PER_SECOND: u32 = 100;
const MAX_CACHED: usize = 32;

/// Peak amplitude per 1/100 s of a file's first audio stream, decoded once per path.
#[derive(Default)]
pub struct Waveforms(Mutex<(HashMap<String, Arc<Vec<f32>>>, Vec<String>)>);

impl Waveforms {
    pub fn peaks(&self, path: &str) -> Result<Arc<Vec<f32>>, String> {
        if let Some(peaks) = self.0.lock().unwrap().0.get(path) {
            return Ok(peaks.clone());
        }
        // ponytail: two callers racing on the same new file both decode it; dedupe if that shows up.
        let peaks = Arc::new(decode_peaks(path).map_err(|e| format!("waveform {path}: {e}"))?);
        let mut guard = self.0.lock().unwrap();
        let (map, order) = &mut *guard;
        map.insert(path.to_string(), peaks.clone());
        order.retain(|p| p != path);
        order.push(path.to_string());
        while order.len() > MAX_CACHED {
            let oldest = order.remove(0);
            map.remove(&oldest);
        }
        Ok(peaks)
    }
}

#[derive(Default)]
struct PeakAccumulator {
    peaks: Vec<f32>,
    current: f32,
    count: usize,
}

impl PeakAccumulator {
    fn push(&mut self, value: f32, bucket: usize) {
        self.current = self.current.max(value.abs());
        self.count += 1;
        if self.count >= bucket {
            self.peaks.push(self.current.min(1.0));
            self.current = 0.0;
            self.count = 0;
        }
    }

    /// Loudest channel per sample, in whatever sample format the decoder produced.
    fn push_frame(&mut self, frame: &ffmpeg::frame::Audio) {
        use ffmpeg::format::sample::{Sample, Type};
        let samples = frame.samples();
        let channels = frame.channels() as usize;
        let bucket = (frame.rate() / PEAKS_PER_SECOND).max(1) as usize;
        if samples == 0 || channels == 0 {
            return;
        }
        let (width, planar, read): (usize, bool, fn(&[u8]) -> f32) = match frame.format() {
            Sample::U8(t) => (1, t == Type::Planar, |b| (b[0] as f32 - 128.0) / 128.0),
            Sample::I16(t) => (2, t == Type::Planar, |b| i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.0),
            Sample::I32(t) => (4, t == Type::Planar, |b| i32::from_le_bytes([b[0], b[1], b[2], b[3]]) as f32 / 2147483648.0),
            Sample::F32(t) => (4, t == Type::Planar, |b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])),
            Sample::F64(t) => (8, t == Type::Planar, |b| f64::from_le_bytes([b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]]) as f32),
            _ => return,
        };
        for i in 0..samples {
            let mut loudest = 0f32;
            for c in 0..channels {
                let (plane, offset) = if planar { (c, i * width) } else { (0, (i * channels + c) * width) };
                loudest = loudest.max(read(&frame.data(plane)[offset..offset + width]).abs());
            }
            self.push(loudest, bucket);
        }
    }
}

fn decode_peaks(path: &str) -> Result<Vec<f32>, ffmpeg::Error> {
    let mut input = ffmpeg::format::input(&path)?;
    let stream = input
        .streams()
        .best(ffmpeg::media::Type::Audio)
        .ok_or(ffmpeg::Error::StreamNotFound)?;
    let index = stream.index();
    let mut decoder = ffmpeg::codec::context::Context::from_parameters(stream.parameters())?
        .decoder()
        .audio()?;
    let mut acc = PeakAccumulator::default();
    let mut frame = ffmpeg::frame::Audio::empty();
    for (stream, packet) in input.packets() {
        if stream.index() == index {
            decoder.send_packet(&packet)?;
            while decoder.receive_frame(&mut frame).is_ok() {
                acc.push_frame(&frame);
            }
        }
    }
    decoder.send_eof()?;
    while decoder.receive_frame(&mut frame).is_ok() {
        acc.push_frame(&frame);
    }
    if acc.count > 0 {
        acc.peaks.push(acc.current.min(1.0));
    }
    Ok(acc.peaks)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn peaks_follow_a_known_tone() {
        ffmpeg::init().unwrap();
        let path = std::env::temp_dir().join(format!("videro-tone-{}.wav", std::process::id()));
        let status = std::process::Command::new("ffmpeg")
            .args(["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=1"])
            .args(["-af", "volume=0.5", "-ar", "48000"])
            .arg(&path)
            .status()
            .expect("ffmpeg CLI is needed for this test");
        assert!(status.success());
        let peaks = decode_peaks(path.to_str().unwrap()).unwrap();
        let _ = std::fs::remove_file(&path);
        assert!((99..=101).contains(&peaks.len()), "got {} peaks", peaks.len());
        let middle = &peaks[10..90];
        assert!(middle.iter().all(|p| (0.05..0.4).contains(p)), "unexpected peaks {:?}", &middle[..5]);
    }
}
