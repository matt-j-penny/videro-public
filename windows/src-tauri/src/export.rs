use crate::audio::{Mixer, Plan};
use ffmpeg::{codec, encoder, format, frame, software::scaling, Dictionary, Packet, Rational};
use ffmpeg_next as ffmpeg;
use serde::Deserialize;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

const AUDIO_RATE: u32 = 48_000;
const PCM_FRAME: usize = 1024;

/// The export sheet's codecs, as the engine's prepared job names them.
#[derive(Deserialize, Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum Codec {
    #[serde(rename = "h264")]
    H264,
    #[serde(rename = "h265")]
    H265,
    #[serde(rename = "prores")]
    ProRes,
    #[serde(rename = "hevcHDR")]
    HevcHdr,
}

impl Codec {
    const ALL: [Codec; 4] = [Codec::H264, Codec::H265, Codec::ProRes, Codec::HevcHdr];

    /// VideroCore's `VideoCodec` raw value, which the export sheet shows.
    pub fn title(self) -> &'static str {
        match self {
            Codec::H264 => "H.264",
            Codec::H265 => "H.265",
            Codec::ProRes => "ProRes",
            Codec::HevcHdr => "HEVC 10-bit HDR",
        }
    }

    /// Encoders tried in order, and the pixel formats each may take. Hardware and OS encoders come first.
    fn encoders(self, hdr: bool) -> (&'static [&'static str], &'static [format::Pixel]) {
        const HEVC: &[&str] = &["hevc_videotoolbox", "hevc_mf", "hevc_nvenc", "hevc_qsv", "hevc_amf", "libx265"];
        match (self, hdr) {
            (Codec::H264, _) => (
                &["h264_videotoolbox", "h264_mf", "h264_nvenc", "h264_qsv", "h264_amf", "libx264", "libopenh264"],
                &[format::Pixel::YUV420P, format::Pixel::NV12],
            ),
            (Codec::ProRes, _) => (&["prores_ks", "prores_aw"], &[format::Pixel::YUV422P10LE]),
            (_, false) => (HEVC, &[format::Pixel::YUV420P, format::Pixel::NV12]),
            (_, true) => (HEVC, &[format::Pixel::YUV420P10LE, format::Pixel::P010LE]),
        }
    }
}

#[derive(Deserialize, Clone, Copy, PartialEq, Eq, Debug)]
#[serde(rename_all = "lowercase")]
pub enum Transfer {
    Hlg,
    Pq,
}

/// A queued video export as the engine prepared it.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoSpec {
    pub width: u32,
    pub height: u32,
    pub fps: u32,
    pub total_frames: i64,
    pub codec: Codec,
    pub hdr_transfer: Option<Transfer>,
    pub bit_rate: i64,
    pub audio_plan: Plan,
}

/// Which codecs this FFmpeg build can encode on this machine, by the export sheet's names. Probed once.
pub fn available_codecs() -> &'static HashMap<&'static str, bool> {
    static AVAILABLE: OnceLock<HashMap<&'static str, bool>> = OnceLock::new();
    AVAILABLE.get_or_init(|| {
        Codec::ALL.iter().map(|&c| (c.title(), open_video(c, (c == Codec::HevcHdr).then_some(Transfer::Hlg), 256, 144, 30, 1_000_000, false).is_ok())).collect()
    })
}

/// Encodes composited RGBA frames and the timeline mix, staged beside the destination until finished.
pub struct Session {
    output: format::context::Output,
    video: encoder::Video,
    video_stream: usize,
    video_time_base: Rational,
    pixels: Pixels,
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

/// How RGBA becomes the encoder's pixels: swscale for Rec. 709, our own conversion for HDR.
enum Pixels {
    Sdr(Scaler),
    Hdr(Transfer, format::Pixel),
}

impl Session {
    pub fn start(destination: &Path, spec: VideoSpec) -> Result<Self, String> {
        let VideoSpec { width, height, fps, total_frames, codec, hdr_transfer, bit_rate, audio_plan, .. } = spec;
        if width == 0 || height == 0 || width % 2 != 0 || height % 2 != 0 || width > 7680 || height > 4320 {
            return Err(format!("invalid_size: {width}x{height}"));
        }
        if fps == 0 || total_frames <= 0 {
            return Err(format!("invalid_length: {total_frames} frames at {fps} fps"));
        }
        let name = destination.file_name().ok_or("invalid_destination")?.to_string_lossy();
        let container = match destination.extension().and_then(|e| e.to_str()).map(str::to_ascii_lowercase).as_deref() {
            Some("mov") => "mov",
            _ => "mp4",
        };
        let staging = destination.with_file_name(format!(".{name}.{}.partial", std::process::id()));
        let mut output = format::output_as(&staging, container).map_err(|e| format!("output_failed: {e}"))?;
        let global_header = output.format().flags().contains(format::Flags::GLOBAL_HEADER);

        let hdr = hdr_transfer.filter(|_| matches!(codec, Codec::H265 | Codec::HevcHdr));
        let (video, video_name) = open_video(codec, hdr, width, height, fps, bit_rate, global_header)
            .map_err(|_| format!("no_video_encoder: this FFmpeg build can't encode {} on this computer", codec.title()))?;
        eprintln!("export: video encoder {video_name}");
        let mut video_stream = output.add_stream(encoder::find_by_name(video_name)).map_err(|e| e.to_string())?;
        video_stream.set_parameters(&video);
        video_stream.set_time_base(Rational(1, fps as i32));
        if matches!(codec, Codec::H265 | Codec::HevcHdr) {
            // Apple players only open HEVC tagged hvc1, which the Mac writes.
            unsafe { (*(*video_stream.as_mut_ptr()).codecpar).codec_tag = u32::from_le_bytes(*b"hvc1") };
        }
        let video_stream = video_stream.index();

        let (audio, audio_codec) = open_audio(codec, hdr.is_some(), global_header)?;
        let mut audio_stream = output.add_stream(audio_codec).map_err(|e| e.to_string())?;
        audio_stream.set_parameters(&audio);
        audio_stream.set_time_base(Rational(1, AUDIO_RATE as i32));
        let audio_stream = audio_stream.index();

        let mut options = Dictionary::new();
        options.set("movflags", "+faststart");
        output.write_header_with(options).map_err(|e| format!("output_failed: {e}"))?;

        let pixels = match hdr {
            Some(transfer) => Pixels::Hdr(transfer, video.format()),
            None => {
                let scaler = scaling::Context::get(format::Pixel::RGBA, width, height, video.format(), width, height, scaling::Flags::BILINEAR)
                    .map_err(|e| e.to_string())?;
                set_rec709_conversion(&scaler);
                Pixels::Sdr(Scaler(scaler))
            }
        };
        Ok(Self {
            video_time_base: Rational(1, fps as i32),
            audio_time_base: Rational(1, AUDIO_RATE as i32),
            mixer: Mixer::new(audio_plan, 0.0, AUDIO_RATE),
            output, video, video_stream, pixels, audio, audio_stream,
            size: (width, height), frames_written: 0, total_frames, pending: Vec::new(), samples_written: 0,
            staging, destination: destination.to_path_buf(), finished: false,
        })
    }

    pub fn total_frames(&self) -> i64 {
        self.total_frames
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
        let mut converted = match &mut self.pixels {
            Pixels::Sdr(scaler) => {
                let mut source = frame::Video::new(format::Pixel::RGBA, width, height);
                let stride = source.stride(0);
                let row = width as usize * 4;
                for (y, line) in rgba.chunks_exact(row).enumerate() {
                    source.data_mut(0)[y * stride..y * stride + row].copy_from_slice(line);
                }
                let mut converted = frame::Video::empty();
                scaler.0.run(&source, &mut converted).map_err(|e| e.to_string())?;
                converted
            }
            Pixels::Hdr(transfer, pixel) => hdr_frame(rgba, width as usize, height as usize, *transfer, *pixel),
        };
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

    fn audio_frame_size(&self) -> usize {
        match self.audio.frame_size() {
            0 => PCM_FRAME,
            n => n as usize,
        }
    }

    fn write_audio_until(&mut self, frames: i64) -> Result<(), String> {
        let fps = self.video_time_base.1 as i64;
        let target = frames * AUDIO_RATE as i64 / fps;
        let have = self.samples_written + self.pending.len() as i64;
        if target > have {
            let mut more = self.mixer.next((target - have) as usize);
            self.pending.append(&mut more);
        }
        let frame_size = self.audio_frame_size();
        let whole = self.pending.len() / frame_size * frame_size;
        let ready: Vec<_> = self.pending.drain(..whole).collect();
        self.encode_audio(ready, false)
    }

    /// Encodes whole encoder frames; with `last`, a short final frame too.
    fn encode_audio(&mut self, samples: Vec<(f32, f32)>, last: bool) -> Result<(), String> {
        let frame_size = self.audio_frame_size();
        for chunk in samples.chunks(frame_size) {
            if chunk.len() < frame_size && !last {
                break;
            }
            let mut audio = frame::Audio::new(self.audio.format(), chunk.len(), self.audio.channel_layout());
            audio.set_rate(AUDIO_RATE);
            if self.audio.format() == format::Sample::I16(format::sample::Type::Packed) {
                let data = audio.data_mut(0);
                for (i, (left, right)) in chunk.iter().enumerate() {
                    data[i * 4..i * 4 + 2].copy_from_slice(&pcm16(*left).to_le_bytes());
                    data[i * 4 + 2..i * 4 + 4].copy_from_slice(&pcm16(*right).to_le_bytes());
                }
            } else {
                for (i, (left, right)) in chunk.iter().enumerate() {
                    audio.plane_mut::<f32>(0)[i] = *left;
                    audio.plane_mut::<f32>(1)[i] = *right;
                }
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

fn pcm16(sample: f32) -> i16 {
    (sample.clamp(-1.0, 1.0) * i16::MAX as f32).round() as i16
}

fn open_video(
    codec_kind: Codec, hdr: Option<Transfer>, width: u32, height: u32, fps: u32, bit_rate: i64, global_header: bool,
) -> Result<(encoder::Video, &'static str), ()> {
    let (names, pixels) = codec_kind.encoders(hdr.is_some());
    for name in names {
        let Some(codec) = encoder::find_by_name(name) else { continue };
        let Ok(video) = codec.video() else { continue };
        let formats: Vec<format::Pixel> = video.formats().map(|f| f.collect()).unwrap_or_default();
        let Some(pixel) = pixels.iter().copied().find(|p| formats.is_empty() || formats.contains(p)) else { continue };
        let Ok(mut context) = codec::context::Context::new_with_codec(codec).encoder().video() else { continue };
        context.set_width(width);
        context.set_height(height);
        context.set_format(pixel);
        context.set_time_base(Rational(1, fps as i32));
        context.set_frame_rate(Some(Rational(fps as i32, 1)));
        context.set_gop(fps * 2);
        if codec_kind != Codec::ProRes {
            context.set_bit_rate(bit_rate.max(1) as usize);
        }
        context.set_color_range(ffmpeg::color::Range::MPEG);
        use ffmpeg::ffi::{AVColorPrimaries::*, AVColorSpace::*, AVColorTransferCharacteristic::*};
        let (primaries, transfer, matrix) = match hdr {
            None => (AVCOL_PRI_BT709, AVCOL_TRC_BT709, AVCOL_SPC_BT709),
            Some(Transfer::Hlg) => (AVCOL_PRI_BT2020, AVCOL_TRC_ARIB_STD_B67, AVCOL_SPC_BT2020_NCL),
            Some(Transfer::Pq) => (AVCOL_PRI_BT2020, AVCOL_TRC_SMPTE2084, AVCOL_SPC_BT2020_NCL),
        };
        unsafe {
            let raw = context.as_mut_ptr();
            (*raw).color_primaries = primaries;
            (*raw).color_trc = transfer;
            (*raw).colorspace = matrix;
        }
        if global_header {
            context.set_flags(codec::Flags::GLOBAL_HEADER);
        }
        let mut options = Dictionary::new();
        match codec_kind {
            Codec::ProRes => options.set("profile", "standard"),
            _ if hdr.is_some() => options.set("profile", "main10"),
            _ => {}
        }
        if let Ok(opened) = context.open_as_with(codec, options) {
            return Ok((opened, name));
        }
    }
    Err(())
}

fn open_audio(codec_kind: Codec, hdr: bool, global_header: bool) -> Result<(encoder::Audio, ffmpeg::Codec), String> {
    let (id, sample, bit_rate) = match codec_kind {
        Codec::ProRes => (codec::Id::PCM_S16LE, format::Sample::I16(format::sample::Type::Packed), 0),
        _ if hdr => (codec::Id::AAC, format::Sample::F32(format::sample::Type::Planar), 192_000),
        _ => (codec::Id::AAC, format::Sample::F32(format::sample::Type::Planar), 256_000),
    };
    let codec = encoder::find(id).ok_or("no_audio_encoder")?;
    let mut context = codec::context::Context::new_with_codec(codec).encoder().audio().map_err(|e| e.to_string())?;
    context.set_rate(AUDIO_RATE as i32);
    context.set_format(sample);
    context.set_channel_layout(ffmpeg::ChannelLayout::STEREO);
    if bit_rate > 0 {
        context.set_bit_rate(bit_rate);
    }
    context.set_time_base(Rational(1, AUDIO_RATE as i32));
    if global_header {
        context.set_flags(codec::Flags::GLOBAL_HEADER);
    }
    let opened = context.open_as(codec).map_err(|e| format!("no_audio_encoder: {e}"))?;
    Ok((opened, codec))
}

/// RGB in full range to Rec. 709 limited-range YUV, matching the tags written on the stream.
fn set_rec709_conversion(scaler: &scaling::Context) {
    unsafe {
        let table = ffmpeg::ffi::sws_getCoefficients(ffmpeg::ffi::SWS_CS_ITU709 as i32);
        ffmpeg::ffi::sws_setColorspaceDetails(scaler.as_ptr() as *mut _, table, 1, table, 0, 0, 1 << 16, 1 << 16);
    }
}

/// swscale contexts have no thread affinity; a session is only used by one thread at a time.
struct Scaler(scaling::Context);
unsafe impl Send for Scaler {}

// MARK: HDR

/// SDR reference white lands at 75% HLG signal and at 203 nits PQ (ITU-R BT.2408), as the Mac's Core Image conversion does.
const HLG_SDR_WHITE: f32 = 0.2647;
const PQ_SDR_WHITE_NITS: f32 = 203.0;
const BT709_TO_BT2020: [[f32; 3]; 3] = [[0.6274, 0.3293, 0.0433], [0.0691, 0.9195, 0.0114], [0.0164, 0.0880, 0.8956]];

fn bt709_to_linear(v: f32) -> f32 {
    if v < 0.081 { v / 4.5 } else { ((v + 0.099) / 1.099).powf(1.0 / 0.45) }
}

fn hlg(e: f32) -> f32 {
    const A: f32 = 0.178_832_77;
    const B: f32 = 0.284_668_92;
    const C: f32 = 0.559_910_7;
    if e <= 1.0 / 12.0 { (3.0 * e).sqrt() } else { A * (12.0 * e - B).ln() + C }
}

fn pq(y: f32) -> f32 {
    const M1: f32 = 0.159_301_76;
    const M2: f32 = 78.843_75;
    const C1: f32 = 0.835_937_5;
    const C2: f32 = 18.851_563;
    const C3: f32 = 18.6875;
    let p = y.max(0.0).powf(M1);
    ((C1 + C2 * p) / (1.0 + C3 * p)).powf(M2)
}

/// One composited Rec. 709 RGBA pixel as BT.2020 non-linear R'G'B'.
fn hdr_rgb(px: &[u8], linear: &[f32; 256], transfer: Transfer) -> [f32; 3] {
    let rgb = [linear[px[0] as usize], linear[px[1] as usize], linear[px[2] as usize]];
    let m = &BT709_TO_BT2020;
    let wide = [0, 1, 2].map(|i| (m[i][0] * rgb[0] + m[i][1] * rgb[1] + m[i][2] * rgb[2]).clamp(0.0, 1.0));
    wide.map(|l| match transfer {
        Transfer::Hlg => hlg(l * HLG_SDR_WHITE),
        Transfer::Pq => pq(l * PQ_SDR_WHITE_NITS / 10_000.0),
    })
}

/// 10-bit limited-range BT.2020 4:2:0 planes: Y, then Cb and Cr at half size.
fn hdr_planes(rgba: &[u8], width: usize, height: usize, transfer: Transfer) -> (Vec<u16>, Vec<u16>, Vec<u16>) {
    let linear: [f32; 256] = std::array::from_fn(|i| bt709_to_linear(i as f32 / 255.0));
    let (cw, ch) = (width / 2, height / 2);
    let mut y = vec![0u16; width * height];
    let mut cb = vec![0u16; cw * ch];
    let mut cr = vec![0u16; cw * ch];
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).min(ch.max(1));
    let band = ch.div_ceil(threads);
    std::thread::scope(|scope| {
        let bands = y.chunks_mut(band * 2 * width).zip(cb.chunks_mut(band * cw)).zip(cr.chunks_mut(band * cw));
        for (i, ((y, cb), cr)) in bands.enumerate() {
            let linear = &linear;
            scope.spawn(move || {
                for (row, (cb_row, cr_row)) in cb.chunks_mut(cw).zip(cr.chunks_mut(cw)).enumerate() {
                    let top = (i * band + row) * 2;
                    for cx in 0..cw {
                        let mut sum = [0.0f32; 3];
                        for (dy, dx) in [(0, 0), (0, 1), (1, 0), (1, 1)] {
                            let (px, py) = (cx * 2 + dx, top + dy);
                            let [r, g, b] = hdr_rgb(&rgba[(py * width + px) * 4..], linear, transfer);
                            let luma = 0.2627 * r + 0.6780 * g + 0.0593 * b;
                            y[(row * 2 + dy) * width + px] = (64.0 + 876.0 * luma).round() as u16;
                            sum[0] += luma;
                            sum[1] += b;
                            sum[2] += r;
                        }
                        let luma = sum[0] / 4.0;
                        cb_row[cx] = (512.0 + 896.0 * (sum[1] / 4.0 - luma) / 1.8814).round().clamp(0.0, 1023.0) as u16;
                        cr_row[cx] = (512.0 + 896.0 * (sum[2] / 4.0 - luma) / 1.4746).round().clamp(0.0, 1023.0) as u16;
                    }
                }
            });
        }
    });
    (y, cb, cr)
}

fn hdr_frame(rgba: &[u8], width: usize, height: usize, transfer: Transfer, pixel: format::Pixel) -> frame::Video {
    let (y, cb, cr) = hdr_planes(rgba, width, height, transfer);
    let mut out = frame::Video::new(pixel, width as u32, height as u32);
    let cw = width / 2;
    let write = |out: &mut frame::Video, plane: usize, rows: &mut dyn Iterator<Item = Vec<u16>>| {
        let stride = out.stride(plane);
        let data = out.data_mut(plane);
        for (r, row) in rows.enumerate() {
            for (x, v) in row.iter().enumerate() {
                data[r * stride + x * 2..r * stride + x * 2 + 2].copy_from_slice(&v.to_le_bytes());
            }
        }
    };
    if pixel == format::Pixel::P010LE {
        write(&mut out, 0, &mut y.chunks(width).map(|r| r.iter().map(|v| v << 6).collect()));
        write(&mut out, 1, &mut cb.chunks(cw).zip(cr.chunks(cw)).map(|(b, r)| b.iter().zip(r).flat_map(|(b, r)| [b << 6, r << 6]).collect()));
    } else {
        write(&mut out, 0, &mut y.chunks(width).map(<[u16]>::to_vec));
        write(&mut out, 1, &mut cb.chunks(cw).map(<[u16]>::to_vec));
        write(&mut out, 2, &mut cr.chunks(cw).map(<[u16]>::to_vec));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spec(codec: Codec, hdr: Option<Transfer>, total_frames: i64) -> VideoSpec {
        VideoSpec {
            width: 64, height: 36, fps: 30, total_frames, codec, hdr_transfer: hdr, bit_rate: 1_000_000,
            audio_plan: serde_json::from_value(serde_json::json!({ "fps": 30, "segments": [] })).unwrap(),
        }
    }

    fn export(name: &str, codec: Codec, hdr: Option<Transfer>) -> PathBuf {
        ffmpeg::init().unwrap();
        let destination = std::env::temp_dir().join(format!("videro-export-{}-{name}", std::process::id()));
        let mut session = Session::start(&destination, spec(codec, hdr, 15)).unwrap();
        for i in 0..15u8 {
            session.write_frame(&vec![i * 16; 64 * 36 * 4]).unwrap();
        }
        assert!(session.write_frame(&[0; 64 * 36 * 4]).is_err());
        session.finish().unwrap();
        destination
    }

    #[test]
    fn exports_every_frame_with_audio_and_installs_the_file() {
        let destination = export("h264.mp4", Codec::H264, None);
        let input = ffmpeg::format::input(&destination).unwrap();
        let video = input.streams().best(ffmpeg::media::Type::Video).unwrap();
        let audio = input.streams().best(ffmpeg::media::Type::Audio).unwrap();
        assert_eq!(video.frames(), 15);
        assert_eq!(video.parameters().id(), codec::Id::H264);
        assert!((f64::from(audio.time_base()) * audio.duration() as f64 - 0.5).abs() < 0.03);
        let _ = std::fs::remove_file(&destination);
    }

    #[test]
    fn hdr_exports_are_hevc_main10_tagged_bt2020_hlg() {
        if !available_codecs()["HEVC 10-bit HDR"] {
            return;
        }
        let destination = export("hdr.mov", Codec::HevcHdr, Some(Transfer::Hlg));
        let input = ffmpeg::format::input(&destination).unwrap();
        let params = input.streams().best(ffmpeg::media::Type::Video).unwrap().parameters();
        let raw = unsafe { &*params.as_ptr() };
        assert_eq!(params.id(), codec::Id::HEVC);
        assert_eq!(raw.codec_tag, u32::from_le_bytes(*b"hvc1"));
        assert_eq!(raw.color_trc, ffmpeg::ffi::AVColorTransferCharacteristic::AVCOL_TRC_ARIB_STD_B67);
        assert_eq!(raw.color_primaries, ffmpeg::ffi::AVColorPrimaries::AVCOL_PRI_BT2020);
        let _ = std::fs::remove_file(&destination);
    }

    #[test]
    fn sdr_white_lands_on_the_bt2408_reference_levels() {
        let linear: [f32; 256] = std::array::from_fn(|i| bt709_to_linear(i as f32 / 255.0));
        let hlg_white = hdr_rgb(&[255, 255, 255, 255], &linear, Transfer::Hlg);
        let pq_white = hdr_rgb(&[255, 255, 255, 255], &linear, Transfer::Pq);
        assert!((hlg_white[1] - 0.75).abs() < 0.005);
        assert!((pq_white[1] - 0.58).abs() < 0.005);
        let (y, cb, _) = hdr_planes(&[0; 4 * 4 * 4], 4, 4, Transfer::Pq);
        assert_eq!((y[0], cb[0]), (64, 512));
    }

    #[test]
    fn unfinished_exports_leave_nothing_behind() {
        ffmpeg::init().unwrap();
        let destination = std::env::temp_dir().join(format!("videro-export-cancel-{}.mp4", std::process::id()));
        let mut session = Session::start(&destination, spec(Codec::H264, None, 15)).unwrap();
        session.write_frame(&vec![0; 64 * 36 * 4]).unwrap();
        let staging = session.staging.clone();
        assert!(staging.exists());
        assert!(session.finish().unwrap_err().starts_with("incomplete"));
        assert!(!staging.exists() && !destination.exists());
    }
}
