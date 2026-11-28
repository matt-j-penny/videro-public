use ffmpeg_next as ffmpeg;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

const FORWARD_DECODE_SECONDS: f64 = 2.0;
const MAX_OPEN_DECODERS: usize = 8;

/// One open decoder per media file; moving forward keeps decoding instead of seeking.
pub struct Decoder {
    size: (u32, u32),
    input: ffmpeg::format::context::Input,
    video: ffmpeg::decoder::Video,
    stream_index: usize,
    seconds_per_tick: f64,
    frame_seconds: f64,
    // Time of the last frame returned while the decoder can still continue from it.
    position: Option<f64>,
}

impl Decoder {
    pub fn open(path: &str, width: u32, height: u32) -> Result<Self, ffmpeg::Error> {
        let input = ffmpeg::format::input(&path)?;
        let stream = input
            .streams()
            .best(ffmpeg::media::Type::Video)
            .ok_or(ffmpeg::Error::StreamNotFound)?;
        let stream_index = stream.index();
        let seconds_per_tick = f64::from(stream.time_base());
        let rate = f64::from(stream.avg_frame_rate());
        let frame_seconds = if rate > 0.0 { 1.0 / rate } else { 1.0 / 30.0 };
        let mut context = ffmpeg::codec::context::Context::from_parameters(stream.parameters())?;
        context.set_threading(ffmpeg::threading::Config {
            kind: ffmpeg::threading::Type::Frame,
            ..Default::default()
        });
        let video = context.decoder().video()?;
        Ok(Self { size: (width, height), input, video, stream_index, seconds_per_tick, frame_seconds, position: None })
    }

    pub fn frame_at(&mut self, t: f64) -> Result<Vec<u8>, ffmpeg::Error> {
        let (width, height) = self.size;
        let half_frame = self.frame_seconds / 2.0;
        // ponytail: fixed forward window; read keyframe positions from the index if GOPs run longer.
        let continue_forward = self
            .position
            .is_some_and(|p| t > p + half_frame && t - p <= FORWARD_DECODE_SECONDS);
        if !continue_forward {
            let target_us = (t * 1_000_000.0) as i64;
            // Single-image inputs cannot seek; their only frame is at the start.
            if let Err(error) = self.input.seek(target_us, ..target_us) {
                if t > self.frame_seconds {
                    return Err(error);
                }
            }
            self.video.flush();
        }
        self.position = None;
        let earliest = ((t - half_frame) / self.seconds_per_tick) as i64;
        let mut frame = ffmpeg::frame::Video::empty();
        let mut last: Option<ffmpeg::frame::Video> = None;
        let mut eof_sent = false;
        let mut packets = self.input.packets();
        loop {
            while self.video.receive_frame(&mut frame).is_ok() {
                let pts = frame.timestamp().or(frame.pts()).unwrap_or(i64::MAX);
                if pts >= earliest {
                    if !eof_sent {
                        self.position = Some(pts as f64 * self.seconds_per_tick);
                    }
                    return to_rgba(&frame, width, height);
                }
                last = Some(frame.clone());
            }
            if eof_sent {
                // Past the last frame (stills, or trims at the very end): show the final frame.
                return match last {
                    Some(f) => to_rgba(&f, width, height),
                    None => Err(ffmpeg::Error::Eof),
                };
            }
            match packets.next() {
                Some((stream, packet)) if stream.index() == self.stream_index => {
                    self.video.send_packet(&packet)?;
                }
                Some(_) => {}
                None => {
                    self.video.send_eof()?;
                    eof_sent = true;
                }
            }
        }
    }
}

fn to_rgba(frame: &ffmpeg::frame::Video, width: u32, height: u32) -> Result<Vec<u8>, ffmpeg::Error> {
    let mut scaler = ffmpeg::software::scaling::Context::get(
        frame.format(),
        frame.width(),
        frame.height(),
        ffmpeg::format::Pixel::RGBA,
        width,
        height,
        ffmpeg::software::scaling::Flags::BILINEAR,
    )?;
    let mut rgba = ffmpeg::frame::Video::empty();
    scaler.run(frame, &mut rgba)?;
    let stride = rgba.stride(0);
    let row = width as usize * 4;
    let data = rgba.data(0);
    let mut out = Vec::with_capacity(row * height as usize);
    for y in 0..height as usize {
        out.extend_from_slice(&data[y * stride..y * stride + row]);
    }
    Ok(out)
}

/// Decoders by media path. Separate files decode in parallel; one file's requests run in order.
#[derive(Default)]
pub struct Decoders {
    open: Mutex<(HashMap<String, Arc<Mutex<Decoder>>>, Vec<String>)>,
}

impl Decoders {
    pub fn frame(&self, path: &str, t: f64, width: u32, height: u32) -> Result<Vec<u8>, String> {
        let decoder = {
            let mut guard = self.open.lock().unwrap();
            let (map, order) = &mut *guard;
            let current = map.get(path).filter(|d| d.lock().unwrap().size == (width, height)).cloned();
            match current {
                Some(d) => d,
                None => {
                    let d = Arc::new(Mutex::new(Decoder::open(path, width, height).map_err(|e| format!("open {path}: {e}"))?));
                    order.retain(|p| p != path);
                    order.push(path.to_string());
                    map.insert(path.to_string(), d.clone());
                    // ponytail: evicts the oldest-opened decoder, not least-recently-used.
                    while order.len() > MAX_OPEN_DECODERS {
                        let oldest = order.remove(0);
                        map.remove(&oldest);
                    }
                    d
                }
            }
        };
        let result = decoder.lock().unwrap().frame_at(t);
        result.map_err(|e| format!("no frame at {t:.3}s in {path}: {e}"))
    }
}
