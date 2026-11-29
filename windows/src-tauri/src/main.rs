#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod audio;
mod decoder;
mod engine;
mod samples;
mod waveform;

use ffmpeg_next as ffmpeg;
use serde_json::Value;
use tauri::ipc::Response;
use tauri::State;

#[tauri::command(async)]
fn engine_request(engine: State<'_, engine::Engine>, request: Value) -> Result<Value, String> {
    engine.request(request)
}

#[tauri::command(async)]
fn media_frame(
    decoders: State<'_, decoder::Decoders>,
    path: String,
    t: f64,
    width: u32,
    height: u32,
) -> Result<Response, String> {
    if width == 0 || height == 0 || width > 7680 || height > 4320 || !t.is_finite() || t < 0.0 {
        return Err(format!("invalid frame request {width}x{height} at {t}"));
    }
    decoders.frame(&path, t, width, height).map(Response::new)
}

/// Filmstrip thumbnails use their own decoders so they never disturb preview playback.
#[derive(Default)]
struct Thumbnails(decoder::Decoders);

#[tauri::command(async)]
fn thumbnail(
    thumbnails: State<'_, Thumbnails>,
    path: String,
    t: f64,
    width: u32,
    height: u32,
) -> Result<Response, String> {
    if width == 0 || height == 0 || width > 1024 || height > 1024 || !t.is_finite() || t < 0.0 {
        return Err(format!("invalid thumbnail request {width}x{height} at {t}"));
    }
    thumbnails.0.frame(&path, t, width, height).map(Response::new)
}

#[tauri::command(async)]
fn waveform(waveforms: State<'_, waveform::Waveforms>, path: String) -> Result<Response, String> {
    let peaks = waveforms.peaks(&path)?;
    Ok(Response::new(peaks.iter().flat_map(|p| p.to_le_bytes()).collect::<Vec<u8>>()))
}

#[tauri::command(async)]
fn audio_play(audio: State<'_, audio::Audio>, plan: audio::Plan, from_seconds: f64) -> Result<(), String> {
    audio.play(plan, from_seconds)
}

#[tauri::command(async)]
fn audio_stop(audio: State<'_, audio::Audio>) {
    audio.stop();
}

#[tauri::command]
fn audio_position(audio: State<'_, audio::Audio>) -> Option<f64> {
    audio.position()
}

/// A project path passed on the command line, as "Open with" and file associations do.
#[tauri::command]
fn launch_project() -> Option<String> {
    std::env::args().skip(1).find(|arg| arg.to_lowercase().trim_end_matches(['/', '\\']).ends_with(".videro"))
}

fn main() {
    ffmpeg::init().expect("failed to initialize ffmpeg");
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .manage(engine::Engine::default())
        .manage(decoder::Decoders::default())
        .manage(Thumbnails::default())
        .manage(waveform::Waveforms::default())
        .manage(audio::Audio::default())
        .invoke_handler(tauri::generate_handler![
            engine_request, media_frame, thumbnail, waveform, launch_project, audio_play, audio_stop, audio_position
        ])
        .run(tauri::generate_context!())
        .expect("failed to run Videro");
}
