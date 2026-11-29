use crate::audio::{Mixer, Plan};
use ffmpeg::{codec, color, encoder, format, frame, software::scaling, Dictionary, Packet, Rational};
use ffmpeg_next as ffmpeg;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

const AUDIO_RATE: u32 = 48_000;
/// Tried in order; the first that opens wins. Hardware and OS encoders come first since the LGPL FFmpeg has no x264.
const VIDEO_ENCODERS: &[&str] =
    &["h264_videotoolbox", "h264_mf", "h264_nvenc", "h264_qsv", "h264_amf", "libx264", "libopenh264", "mpeg4"];

/// Encodes composited RGBA frames and the timeline mix into an MP4, staged beside the destination until finished.
pub struct Session {
    output: format::context::Output,
    video: encoder::Video,
    video_stream: usize,
    video_time_base: Rational,
    scaler: Scaler,
    size: (u32, u32),
    frames_written: i64,
    total_frames: i64,
    audio: encoder::Audio,
    audio_stream: usize,
    audio_time_base: Rational,
    mixer: Mixer,
    pending: Vec<(f32, f32)>,
    samples_written: i64,
    staging: PathBuf,
    destination: PathBuf,
    finished: bool,
}

impl Session {
    pub fn start(destination: &Path, width: u32, height: u32, total_frames: i64, plan: Plan, fps: u32) -> Result<Self, String> {
        if width == 0 || height == 0 || width % 2 != 0 || height % 2 != 0 || width > 7680 || height > 4320 {
            return Err(format!("invalid_size: {width}x{height}"));
        }
        if fps == 0 || total_frames <= 0 {
            return Err(format!("invalid_length: {total_frames} frames at {fps} fps"));
        }
        let name = destination.file_name().ok_or("invalid_destination")?.to_string_lossy();
        let staging = destination.with_file_name(format!(".{name}.{}.partial.mp4", std::process::id()));
        let mut output = format::output_as(&staging, "mp4").map_err(|e| format!("output_failed: {e}"))?;
        let global_header = output.format().flags().contains(format::Flags::GLOBAL_HEADER);

        let (video, video_name) = open_video(width, height, fps, global_header)?;
        eprintln!("export: video encoder {video_name}");
        let mut video_stream = output.add_stream(encoder::find_by_name(video_name)).map_err(|e| e.to_string())?;
        video_stream.set_parameters(&video);
        video_stream.set_time_base(Rational(1, fps as i32));
        let video_stream = video_stream.index();

        let audio = open_audio(global_header)?;
        let mut audio_stream = output.add_stream(encoder::find(codec::Id::AAC)).map_err(|e| e.to_string())?;
        audio_stream.set_parameters(&audio);
        audio_stream.set_time_base(Rational(1, AUDIO_RATE as i32));
        let audio_stream = audio_stream.index();

        let mut options = Dictionary::new();
        options.set("movflags", "+faststart");
        output.write_header_with(options).map_err(|e| format!("output_failed: {e}"))?;

        let scaler = scaling::Context::get(format::Pixel::RGBA, width, height, video.format(), width, height, scaling::Flags::BILINEAR)
            .map_err(|e| e.to_string())?;
        set_rec709_conversion(&scaler);
        let scaler = Scaler(scaler);
        Ok(Self {
            video_time_base: Rational(1, fps as i32),
            audio_time_base: Rational(1, AUDIO_RATE as i32),
            mixer: Mixer::new(plan, 0.0, AUDIO_RATE),
            output, video, video_stream, scaler, audio, audio_stream,
            size: (width, height), frames_written: 0, total_frames, pending: Vec::new(), samples_written: 0,
            staging, destination: destination.to_path_buf(), finished: false,
        })
    }

    /// Appends the next frame, tightly packed RGBA at the session size, and the audio up to its end.
    pub fn write_frame(&mut self, rgba: &[u8]) -> Result<i64, String> {
        let (width, height) = self.size;
        if rgba.len() != width as usize * height as usize * 4 {
            return Err(format!("invalid_frame: {} bytes for {width}x{height}", rgba.len()));
        }
        if self.frames_written >= self.total_frames {
            return Err("too_many_frames".into());
        }
        let mut source = frame::Video::new(format::Pixel::RGBA, width, height);
        let stride = source.stride(0);
        let row = width as usize * 4;
        for (y, line) in rgba.chunks_exact(row).enumerate() {
            source.data_mut(0)[y * stride..y * stride + row].copy_from_slice(line);
        }
        let mut converted = frame::Video::empty();
        self.scaler.0.run(&source, &mut converted).map_err(|e| e.to_string())?;
        converted.set_pts(Some(self.frames_written));
        self.video.send_frame(&converted).map_err(|e| format!("encode_failed: {e}"))?;
        self.drain_video()?;
        self.frames_written += 1;
        self.write_audio_until(self.frames_written)?;
        Ok(self.frames_written)
    }

    /// Flushes both encoders and moves the finished file into place. Fails if frames are missing.
    pub fn finish(mut self) -> Result<Vec<String>, String> {
        if self.frames_written != self.total_frames {
            return Err(format!("incomplete: {} of {} frames", self.frames_written, self.total_frames));
        }
        self.video.send_eof().map_err(|e| e.to_string())?;
        self.drain_video()?;
        let rest = std::mem::take(&mut self.pending);
        self.encode_audio(rest, true)?;
        self.audio.send_eof().map_err(|e| e.to_string())?;
        self.drain_audio()?;
        self.output.write_trailer().map_err(|e| format!("output_failed: {e}"))?;
        std::fs::rename(&self.staging, &self.destination).map_err(|e| format!("install_failed: {e}"))?;
        self.finished = true;
        Ok(self.mixer.unreadable().to_vec())
    }

    fn write_audio_until(&mut self, frames: i64) -> Result<(), String> {
        let fps = self.video_time_base.1 as i64;
        let target = frames * AUDIO_RATE as i64 / fps;
        let have = self.samples_written + self.pending.len() as i64;
        if target > have {
            let mut more = self.mixer.next((target - have) as usize);
            self.pending.append(&mut more);
        }
        let frame_size = self.audio.frame_size().max(1) as usize;
        let whole = self.pending.len() / frame_size * frame_size;
        let ready: Vec<_> = self.pending.drain(..whole).collect();
        self.encode_audio(ready, false)
    }

    /// Encodes whole encoder frames; with `last`, a short final frame too.
    fn encode_audio(&mut self, samples: Vec<(f32, f32)>, last: bool) -> Result<(), String> {
        let frame_size = self.audio.frame_size().max(1) as usize;
        for chunk in samples.chunks(frame_size) {
            if chunk.len() < frame_size && !last {
                break;
            }
            let mut audio = frame::Audio::new(self.audio.format(), chunk.len(), self.audio.channel_layout());
            audio.set_rate(AUDIO_RATE);
            for (i, (left, right)) in chunk.iter().enumerate() {
                audio.plane_mut::<f32>(0)[i] = *left;
                audio.plane_mut::<f32>(1)[i] = *right;
            }
            audio.set_pts(Some(self.samples_written));
            self.samples_written += chunk.len() as i64;
            self.audio.send_frame(&audio).map_err(|e| format!("encode_failed: {e}"))?;
            self.drain_audio()?;
        }
        Ok(())
    }

    fn drain_video(&mut self) -> Result<(), String> {
        let stream_base = self.output.stream(self.video_stream).ok_or("missing stream")?.time_base();
        let mut packet = Packet::empty();
        while self.video.receive_packet(&mut packet).is_ok() {
            packet.set_stream(self.video_stream);
            packet.rescale_ts(self.video_time_base, stream_base);
            packet.write_interleaved(&mut self.output).map_err(|e| format!("output_failed: {e}"))?;
        }
        Ok(())
    }

    fn drain_audio(&mut self) -> Result<(), String> {
        let stream_base = self.output.stream(self.audio_stream).ok_or("missing stream")?.time_base();
        let mut packet = Packet::empty();
        while self.audio.receive_packet(&mut packet).is_ok() {
            packet.set_stream(self.audio_stream);
            packet.rescale_ts(self.audio_time_base, stream_base);
            packet.write_interleaved(&mut self.output).map_err(|e| format!("output_failed: {e}"))?;
        }
        Ok(())
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        if !self.finished {
            let _ = std::fs::remove_file(&self.staging);
        }
    }
}

fn open_video(width: u32, height: u32, fps: u32, global_header: bool) -> Result<(encoder::Video, &'static str), String> {
    for name in VIDEO_ENCODERS {
        let Some(codec) = encoder::find_by_name(name) else { continue };
        let Ok(video) = codec.video() else { continue };
        let formats: Vec<format::Pixel> = video.formats().map(|f| f.collect()).unwrap_or_default();
        let pixel = [format::Pixel::YUV420P, format::Pixel::NV12]
            .into_iter()
            .find(|p| formats.is_empty() || formats.contains(p));
        let Some(pixel) = pixel else { continue };
        let Ok(mut context) = codec::context::Context::new_with_codec(codec).encoder().video() else { continue };
        context.set_width(width);
        context.set_height(height);
        context.set_format(pixel);
        context.set_time_base(Rational(1, fps as i32));
        context.set_frame_rate(Some(Rational(fps as i32, 1)));
        context.set_gop(fps * 2);
        // ponytail: fixed 0.15 bits per pixel; add quality presets when export settings exist.
        context.set_bit_rate((width as f64 * height as f64 * fps as f64 * 0.15) as usize);
        context.set_colorspace(color::Space::BT709);
        context.set_color_range(color::Range::MPEG);
        unsafe {
            let raw = context.as_mut_ptr();
            (*raw).color_primaries = ffmpeg::ffi::AVColorPrimaries::AVCOL_PRI_BT709;
            (*raw).color_trc = ffmpeg::ffi::AVColorTransferCharacteristic::AVCOL_TRC_BT709;
        }
        if global_header {
            context.set_flags(codec::Flags::GLOBAL_HEADER);
        }
        if let Ok(opened) = context.open_as(codec) {
            return Ok((opened, name));
        }
    }
    Err("no_video_encoder: this FFmpeg build has no H.264 or MPEG-4 encoder".into())
}

fn open_audio(global_header: bool) -> Result<encoder::Audio, String> {
    let codec = encoder::find(codec::Id::AAC).ok_or("no_audio_encoder")?;
    let mut context = codec::context::Context::new_with_codec(codec).encoder().audio().map_err(|e| e.to_string())?;
    context.set_rate(AUDIO_RATE as i32);
    context.set_format(format::Sample::F32(format::sample::Type::Planar));
    context.set_channel_layout(ffmpeg::ChannelLayout::STEREO);
    context.set_bit_rate(256_000);
    context.set_time_base(Rational(1, AUDIO_RATE as i32));
    if global_header {
        context.set_flags(codec::Flags::GLOBAL_HEADER);
    }
    context.open_as(codec).map_err(|e| format!("no_audio_encoder: {e}"))
}

/// RGB in full range to Rec. 709 limited-range YUV, matching the tags written on the stream.
fn set_rec709_conversion(scaler: &scaling::Context) {
    unsafe {
        let table = ffmpeg::ffi::sws_getCoefficients(ffmpeg::ffi::SWS_CS_ITU709 as i32);
        ffmpeg::ffi::sws_setColorspaceDetails(scaler.as_ptr() as *mut _, table, 1, table, 0, 0, 1 << 16, 1 << 16);
    }
}

/// swscale contexts have no thread affinity; the session is only used under the `Exports` mutex.
struct Scaler(scaling::Context);
unsafe impl Send for Scaler {}

/// The export in progress, if any.
#[derive(Default)]
pub struct Exports(pub Mutex<Option<Session>>);

#[cfg(test)]
mod tests {
    use super::*;

    fn plan() -> Plan {
        serde_json::from_value(serde_json::json!({ "fps": 30, "segments": [] })).unwrap()
    }

    #[test]
    fn exports_every_frame_with_audio_and_installs_the_file() {
        ffmpeg::init().unwrap();
        let destination = std::env::temp_dir().join(format!("videro-export-{}.mp4", std::process::id()));
        let mut session = Session::start(&destination, 64, 36, 15, plan(), 30).unwrap();
        for i in 0..15u8 {
            session.write_frame(&vec![i * 16; 64 * 36 * 4]).unwrap();
        }
        assert!(session.write_frame(&[0; 64 * 36 * 4]).is_err());
        session.finish().unwrap();
        let input = ffmpeg::format::input(&destination).unwrap();
        let video = input.streams().best(ffmpeg::media::Type::Video).unwrap();
        let audio = input.streams().best(ffmpeg::media::Type::Audio).unwrap();
        assert_eq!(video.frames(), 15);
        assert!((f64::from(audio.time_base()) * audio.duration() as f64 - 0.5).abs() < 0.03);
        let _ = std::fs::remove_file(&destination);
    }

    #[test]
    fn unfinished_exports_leave_nothing_behind() {
        ffmpeg::init().unwrap();
        let destination = std::env::temp_dir().join(format!("videro-export-cancel-{}.mp4", std::process::id()));
        let mut session = Session::start(&destination, 64, 36, 15, plan(), 30).unwrap();
        session.write_frame(&vec![0; 64 * 36 * 4]).unwrap();
        let staging = session.staging.clone();
        assert!(staging.exists());
        assert!(session.finish().unwrap_err().starts_with("incomplete"));
        assert!(!staging.exists() && !destination.exists());
    }
}
