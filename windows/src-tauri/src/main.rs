#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod agent;
mod audio;
mod audio_analysis;
mod decoder;
mod engine;
mod export;
mod exports;
mod home;
mod look_render;
mod profiles_skills;
mod samples;
mod settings;
mod templates;
mod text_measure;
mod transcribe;
mod updates;
mod waveform;

use ffmpeg_next as ffmpeg;
use serde_json::Value;
use std::path::Path;
use std::sync::Arc;
use tauri::ipc::Response;
use tauri::{AppHandle, Emitter, Manager, State};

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

/// Export decodes full-size frames with its own decoders so the preview's stay warm.
#[derive(Default)]
struct ExportDecoders(decoder::Decoders);

#[tauri::command(async)]
fn export_media_frame(
    decoders: State<'_, ExportDecoders>,
    path: String,
    t: f64,
    width: u32,
    height: u32,
) -> Result<Response, String> {
    if width == 0 || height == 0 || width > 7680 || height > 4320 || !t.is_finite() || t < 0.0 {
        return Err(format!("invalid frame request {width}x{height} at {t}"));
    }
    decoders.0.frame(&path, t, width, height).map(Response::new)
}

/// Which codecs the export sheet can offer with this FFmpeg build.
#[tauri::command(async)]
fn export_capabilities() -> &'static std::collections::HashMap<&'static str, bool> {
    export::available_codecs()
}

/// The export sheet's job: the engine prepares it from the sheet's choices, then it joins the queue.
#[tauri::command(async)]
fn export_enqueue(
    app: AppHandle,
    engine: State<'_, engine::Engine>,
    queue: State<'_, exports::ExportQueue>,
    settings: Value,
) -> Result<Value, String> {
    let response = engine.request(serde_json::json!({ "command": "prepareExport", "exportSettings": settings }))?;
    if response["ok"] != true {
        return Err(response["message"].as_str().unwrap_or("The export couldn't be prepared.").to_string());
    }
    let prepared = &response["preparedExport"];
    queue.enqueue(&app, prepared).inspect_err(|_| {
        if let Some(snapshot) = prepared["video"]["snapshotId"].as_str() {
            let _ = engine.request(serde_json::json!({ "command": "releaseExport", "snapshotId": snapshot }));
        }
    })
}

#[tauri::command(async)]
fn export_jobs(queue: State<'_, exports::ExportQueue>) -> Vec<exports::JobRow> {
    queue.rows()
}

/// The body is the rendering job's next frame as raw RGBA bytes; its id is the `job-id` header. False once it is canceling.
#[tauri::command(async)]
fn export_frame(app: AppHandle, queue: State<'_, exports::ExportQueue>, request: tauri::ipc::Request<'_>) -> Result<bool, String> {
    let tauri::ipc::InvokeBody::Raw(rgba) = request.body() else {
        return Err("invalid_frame: expected raw bytes".into());
    };
    let id = request.headers().get("job-id").and_then(|v| v.to_str().ok()).ok_or("invalid_frame: no job-id")?;
    queue.write_frame(&app, id, rgba)
}

#[tauri::command(async)]
fn export_render_done(app: AppHandle, queue: State<'_, exports::ExportQueue>, job_id: String) -> Result<(), String> {
    queue.render_done(&app, &job_id)
}

#[tauri::command(async)]
fn export_render_failed(app: AppHandle, queue: State<'_, exports::ExportQueue>, job_id: String, message: String) {
    queue.render_failed(&app, &job_id, message);
}

#[tauri::command(async)]
fn export_cancel_job(app: AppHandle, queue: State<'_, exports::ExportQueue>, job_id: String) -> bool {
    queue.cancel(&app, &job_id)
}

#[tauri::command(async)]
fn export_remove_job(app: AppHandle, queue: State<'_, exports::ExportQueue>, job_id: String) {
    queue.remove(&app, &job_id);
}

#[tauri::command(async)]
fn export_clear_finished(app: AppHandle, queue: State<'_, exports::ExportQueue>, project_id: String) {
    queue.clear_finished(&app, &project_id);
}

#[tauri::command(async)]
fn export_cancel_all(app: AppHandle, queue: State<'_, exports::ExportQueue>) {
    queue.cancel_all(&app);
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

/// The Audio tab's background speech analysis of one file, which the engine's silence commands then read from the cache.
#[tauri::command(async)]
fn analyze_speech(analysis: State<'_, Arc<audio_analysis::AudioAnalysis>>, path: String) -> Result<(), String> {
    if !analysis.has_speech_model() {
        return Err("model_not_installed".into());
    }
    analysis.speech(&path).map(|_| ())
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

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct Probe {
    path: String,
    duration_seconds: Option<f64>,
    has_audio: bool,
    width: Option<u32>,
    height: Option<u32>,
    fps: Option<f64>,
}

/// What import needs to know about each file; unreadable files come back with no duration.
// ponytail: ignores rotation metadata, so portrait phone video reports landscape size; read the display matrix when that matters.
fn probe_media(paths: Vec<String>) -> Vec<Probe> {
    paths
        .into_iter()
        .map(|path| {
            let Ok(input) = ffmpeg::format::input(&path) else {
                return Probe { path, duration_seconds: None, has_audio: false, width: None, height: None, fps: None };
            };
            let duration = input.duration();
            let video = input.streams().best(ffmpeg::media::Type::Video).and_then(|stream| {
                let decoder = ffmpeg::codec::context::Context::from_parameters(stream.parameters()).ok()?.decoder().video().ok()?;
                let rate = f64::from(stream.avg_frame_rate());
                Some((decoder.width(), decoder.height(), (rate.is_finite() && rate > 0.0).then_some(rate)))
            });
            Probe {
                duration_seconds: (duration > 0).then(|| duration as f64 / 1_000_000.0),
                has_audio: input.streams().best(ffmpeg::media::Type::Audio).is_some(),
                width: video.map(|v| v.0).filter(|w| *w > 0),
                height: video.map(|v| v.1).filter(|h| *h > 0),
                fps: video.and_then(|v| v.2),
                path,
            }
        })
        .collect()
}

/// The engine's answer to a probeMedia callback: what import needs to know about each file.
fn probe_reply(callback: &Value) -> Value {
    let paths: Vec<String> = callback["paths"].as_array().into_iter().flatten().filter_map(|p| p.as_str().map(str::to_owned)).collect();
    serde_json::json!({ "probes": probe_media(paths) })
}

/// The engine's writeMatte callback: a solid-colour PNG, staged beside the destination and renamed into place.
fn write_matte(callback: &Value) -> Value {
    let path = Path::new(callback["path"].as_str().unwrap_or_default());
    let size = |key: &str| callback[key].as_u64().filter(|v| (2..=16_384).contains(v)).map(|v| v as u32);
    let rgb: Vec<u8> = callback["rgb"].as_array().into_iter().flatten().map(|c| c.as_u64().unwrap_or(0).min(255) as u8).collect();
    let (Some(width), Some(height), true, Some(dir)) = (size("width"), size("height"), rgb.len() == 3, path.parent()) else {
        return serde_json::json!({ "error": "invalid matte request" });
    };
    let staged = path.with_extension("png.partial");
    let written = (|| -> Result<(), Box<dyn std::error::Error>> {
        std::fs::create_dir_all(dir)?;
        let mut encoder = png::Encoder::new(std::io::BufWriter::new(std::fs::File::create(&staged)?), width, height);
        encoder.set_color(png::ColorType::Rgb);
        encoder.set_depth(png::BitDepth::Eight);
        let mut stream = encoder.write_header()?.into_stream_writer()?;
        let row = rgb.repeat(width as usize);
        for _ in 0..height {
            std::io::Write::write_all(&mut stream, &row)?;
        }
        stream.finish()?;
        std::fs::rename(&staged, path)?;
        Ok(())
    })();
    match written {
        Ok(()) => serde_json::json!({}),
        Err(error) => {
            let _ = std::fs::remove_file(&staged);
            serde_json::json!({ "error": error.to_string() })
        }
    }
}

#[tauri::command(async)]
fn templates_catalog(app: AppHandle) -> Result<Vec<templates::Template>, String> {
    templates::catalog(&templates::root(&app)?)
}

/// A project path passed on the command line, as "Open with" and file associations do.
#[tauri::command]
fn launch_project() -> Option<String> {
    std::env::args().skip(1).find(|arg| arg.to_lowercase().trim_end_matches(['/', '\\']).ends_with(".videro"))
}

#[tauri::command(async)]
fn transcription_model_status(app: AppHandle, transcriber: State<'_, transcribe::Transcriber>) -> Result<transcribe::ModelStatus, String> {
    Ok(transcriber.status(&transcribe::model_dir(&app)?))
}

/// Downloads the model once; progress arrives as `transcription-model-progress` events carrying the status.
#[tauri::command]
async fn transcription_model_install(app: AppHandle) -> Result<transcribe::ModelStatus, String> {
    let dir = transcribe::model_dir(&app)?;
    tauri::async_runtime::spawn_blocking(move || {
        let transcriber = app.state::<transcribe::Transcriber>();
        transcriber.install(&dir, |status| {
            let _ = app.emit("transcription-model-progress", status);
        })?;
        Ok(transcriber.status(&dir))
    })
    .await
    .map_err(|e| format!("install_failed: {e}"))?
}

#[tauri::command(async)]
fn transcription_model_cancel(transcriber: State<'_, transcribe::Transcriber>) {
    transcriber.cancel_install();
}

#[tauri::command(async)]
fn transcription_model_remove(app: AppHandle, transcriber: State<'_, transcribe::Transcriber>) -> Result<transcribe::ModelStatus, String> {
    let dir = transcribe::model_dir(&app)?;
    transcriber.remove(&dir)?;
    let status = transcriber.status(&dir);
    let _ = app.emit("transcription-model-progress", &status);
    Ok(status)
}

/// The MCP server's address, for the Help window's connection instructions.
#[tauri::command]
fn mcp_endpoint() -> String {
    format!("http://127.0.0.1:{}/mcp", agent::mcp_port())
}

/// Writes the transcript JSON to `out_path`. Without a range the whole file is transcribed.
#[tauri::command]
async fn transcribe_media(
    app: AppHandle,
    path: String,
    out_path: String,
    start_seconds: Option<f64>,
    end_seconds: Option<f64>,
) -> Result<(), String> {
    let range = match (start_seconds, end_seconds) {
        (Some(start), Some(end)) => Some((start, end)),
        (None, None) => None,
        _ => return Err("invalid_range: give both startSeconds and endSeconds or neither".into()),
    };
    let dir = transcribe::model_dir(&app)?;
    tauri::async_runtime::spawn_blocking(move || {
        let transcript = app.state::<transcribe::Transcriber>().transcribe(&dir, &path, range)?;
        transcribe::write_transcript(&transcript, Path::new(&out_path))
    })
    .await
    .map_err(|e| format!("transcription_failed: {e}"))?
}

/// The body is a voice note as 16 kHz mono f32 little-endian samples, at most three minutes as on the Mac; returns what was said.
#[tauri::command(async)]
fn transcribe_voice_note(
    app: AppHandle,
    transcriber: State<'_, transcribe::Transcriber>,
    request: tauri::ipc::Request<'_>,
) -> Result<String, String> {
    let tauri::ipc::InvokeBody::Raw(bytes) = request.body() else {
        return Err("invalid_samples: expected raw bytes".into());
    };
    if bytes.is_empty() || bytes.len() % 4 != 0 || bytes.len() > 16_000 * 180 * 4 {
        return Err(format!("invalid_samples: {} bytes", bytes.len()));
    }
    let samples: Vec<f32> = bytes.chunks_exact(4).map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])).collect();
    if !samples.iter().all(|s| s.is_finite()) {
        return Err("invalid_samples: not finite".into());
    }
    Ok(transcriber.transcribe_samples(&transcribe::model_dir(&app)?, &samples)?.text)
}

#[tauri::command(async)]
fn transcribe_media_cancel(transcriber: State<'_, transcribe::Transcriber>) {
    transcriber.cancel_transcriptions();
}

/// The fonts the window ships (`fonts/<Family>/*.ttf`, copied by scripts/copy-fonts.mjs), from the app's embedded assets.
fn bundled_fonts(app: &AppHandle) -> Vec<(String, Vec<u8>)> {
    let resolver = app.asset_resolver();
    let paths: Vec<String> = resolver.iter().map(|(path, _)| path.to_string()).collect();
    paths
        .into_iter()
        .filter_map(|path| {
            let relative = path.trim_start_matches('/').strip_prefix("fonts/")?.to_string();
            let (family, file) = relative.split_once('/')?;
            let lower = file.to_ascii_lowercase();
            if !(lower.ends_with(".ttf") || lower.ends_with(".otf")) {
                return None;
            }
            Some((family.to_string(), resolver.get(path.clone())?.bytes))
        })
        .collect()
}

/// The Text inspector's font menu: bundled families, then the system's others.
#[tauri::command(async)]
fn font_families(fonts: State<'_, Arc<text_measure::Fonts>>) -> serde_json::Value {
    let (featured, all) = fonts.families();
    serde_json::json!({ "featured": featured, "all": all })
}

fn main() {
    ffmpeg::init().expect("failed to initialize ffmpeg");
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(settings::Settings::default())
        .register_asynchronous_uri_scheme_protocol(templates::SCHEME, |ctx, request, responder| {
            let app = ctx.app_handle().clone();
            tauri::async_runtime::spawn_blocking(move || {
                let response = match templates::root(&app) {
                    Ok(root) => templates::respond(&root, &request),
                    Err(_) => tauri::http::Response::builder().status(404).body(Vec::new()).unwrap(),
                };
                responder.respond(response);
            });
        })
        .manage(decoder::Decoders::default())
        .manage(Thumbnails::default())
        .manage(waveform::Waveforms::default())
        .manage(audio::Audio::default())
        .manage(ExportDecoders::default())
        .manage(exports::ExportQueue::default())
        .manage(transcribe::Transcriber::default())
        .manage(agent::AgentView::default())
        .manage(look_render::LookRenders::default())
        .manage(agent::Chats::default())
        .manage(agent::Connector::default())
        .setup(|app| {
            let handle = app.handle().clone();
            let fonts = Arc::new(text_measure::Fonts::new(move || bundled_fonts(&handle)));
            app.manage(fonts.clone());
            let vad_model = transcribe::model_dir(app.handle()).map(|dir| transcribe::vad_model(&dir)).unwrap_or_default();
            let notify = app.handle().clone();
            let analysis = Arc::new(audio_analysis::AudioAnalysis::new(vad_model, move || {
                let _ = notify.emit("agent-needs-speech-model", ());
            }));
            app.manage(analysis.clone());
            let looks = app.handle().clone();
            let queue = app.handle().clone();
            app.manage(engine::Engine::new(Box::new(move |callback| match callback["callback"].as_str() {
                Some("probeMedia") => probe_reply(callback),
                Some("writeMatte") => write_matte(callback),
                Some("renderLook") => looks.state::<look_render::LookRenders>().answer(&looks, callback),
                Some("speechActivity" | "loudness") => analysis.answer(callback),
                Some("sourceTimecodes") => exports::source_timecodes(callback),
                Some("enqueueExport") => queue.state::<exports::ExportQueue>().enqueue(&queue, &callback["job"])
                    .unwrap_or_else(|error| serde_json::json!({ "error": error })),
                Some("exportJobs") => serde_json::json!({ "jobs": queue.state::<exports::ExportQueue>().rows() }),
                Some("cancelExport") => serde_json::json!({
                    "accepted": queue.state::<exports::ExportQueue>().cancel(&queue, callback["jobId"].as_str().unwrap_or_default())
                }),
                _ => fonts.answer(callback),
            })));
            agent::start_mcp_server(app.handle().clone());
            app.manage(updates::Updates::new(app.handle()));
            updates::start(app.handle().clone());
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            engine_request, font_families, media_frame, thumbnail, waveform, analyze_speech, launch_project, audio_play, audio_stop, audio_position,
            export_media_frame, export_capabilities, export_enqueue, export_jobs, export_frame,
            export_render_done, export_render_failed, export_cancel_job, export_remove_job, export_clear_finished, export_cancel_all,
            transcription_model_status, transcription_model_install, transcription_model_cancel, transcribe_media,
            transcribe_media_cancel, transcribe_voice_note, templates_catalog, agent::agent_view, agent::agent_status,
            agent::agent_send, agent::agent_cancel, agent::agent_set_api_key, agent::agent_connect, agent::agent_connect_cancel,
            agent::agent_open_link, agent::transcripts_directory, agent::transcribe_to_cache, look_render::render_look_reply,
            transcription_model_remove, mcp_endpoint, home::home_catalog, home::home_projects, home::home_register_project,
            home::home_remove_projects, home::home_delete_projects, home::home_reveal, home::home_thumbnail,
            home::home_write_thumbnail, home::home_default_folder, home::open_external, home::samples_list, home::sample_open,
            settings::settings_get, settings::settings_set, settings::open_window, settings::onboarding_needed, settings::deepgram_key_status,
            settings::deepgram_key_save, settings::deepgram_key_remove, settings::storage_usage, settings::storage_clear_cache,
            profiles_skills::profiles_list, profiles_skills::profile_save, profiles_skills::profile_duplicate,
            profiles_skills::profile_delete, profiles_skills::profile_import_sound_effects, profiles_skills::skills_list,
            profiles_skills::skill_save, profiles_skills::skill_delete, profiles_skills::skills_open_folder,
            updates::update_status, updates::update_check, updates::update_download, updates::update_cancel_download,
            updates::update_install, updates::update_show
        ])
        .run(tauri::generate_context!())
        .expect("failed to run Videro");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn probe_reads_length_size_rate_and_sound() {
        ffmpeg::init().unwrap();
        let dir = std::env::temp_dir();
        let video = dir.join(format!("videro-probe-{}.mp4", std::process::id()));
        let silent = dir.join(format!("videro-probe-silent-{}.mp4", std::process::id()));
        let make = |path: &std::path::Path, audio: bool| {
            let mut cmd = std::process::Command::new("ffmpeg");
            cmd.args(["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=25:duration=2"]);
            if audio {
                cmd.args(["-f", "lavfi", "-i", "sine=duration=2"]);
            }
            assert!(cmd.args(["-shortest", "-pix_fmt", "yuv420p"]).arg(path).status().expect("ffmpeg CLI is needed").success());
        };
        make(&video, true);
        make(&silent, false);
        let probes = probe_media(vec![
            video.to_string_lossy().into(), silent.to_string_lossy().into(), "/nonexistent/x.mp4".into(),
        ]);
        let _ = (std::fs::remove_file(&video), std::fs::remove_file(&silent));
        assert!((probes[0].duration_seconds.unwrap() - 2.0).abs() < 0.1);
        assert_eq!((probes[0].width, probes[0].height, probes[0].has_audio), (Some(640), Some(360), true));
        assert!((probes[0].fps.unwrap() - 25.0).abs() < 0.01);
        assert!(!probes[1].has_audio);
        assert!(probes[2].duration_seconds.is_none());
    }

    #[test]
    fn probe_callbacks_answer_each_path_in_order() {
        ffmpeg::init().unwrap();
        let reply = probe_reply(&serde_json::json!({"callback": "probeMedia", "id": 3, "paths": ["/nonexistent/b.mp4", "/nonexistent/a.png"]}));
        let probes = reply["probes"].as_array().unwrap();
        assert_eq!(probes.iter().map(|p| p["path"].as_str().unwrap()).collect::<Vec<_>>(), ["/nonexistent/b.mp4", "/nonexistent/a.png"]);
        assert!(probes[0]["durationSeconds"].is_null() && probes[0]["hasAudio"] == false);
    }
}
