use ffmpeg_next as ffmpeg;

/// Calls `each` once per sample time with that sample's channel values as f32, whatever the decoder's format.
pub fn for_each_sample(frame: &ffmpeg::frame::Audio, mut each: impl FnMut(&[f32])) {
    use ffmpeg::format::sample::{Sample, Type};
    let samples = frame.samples();
    let channels = frame.channels() as usize;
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
    let mut values = vec![0f32; channels];
    for i in 0..samples {
        for (c, value) in values.iter_mut().enumerate() {
            let (plane, offset) = if planar { (c, i * width) } else { (0, (i * channels + c) * width) };
            *value = read(&frame.data(plane)[offset..offset + width]);
        }
        each(&values);
    }
}
