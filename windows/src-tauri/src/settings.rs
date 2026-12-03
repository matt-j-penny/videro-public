use crate::{home, transcribe};
use serde_json::{json, Map, Value};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, Manager, Runtime, State, WebviewUrl, WebviewWindowBuilder};

const SETTINGS_FILE: &str = "settings.json";
const KEYRING_SERVICE: &str = "com.videro.windows";
const DEEPGRAM_ACCOUNT: &str = "deepgram-api-key";

/// The app's preferences, under the Mac's UserDefaults key names, in `settings.json` in the app data folder.
#[derive(Default)]
pub struct Settings(Mutex<Option<Map<String, Value>>>);

fn settings_path<R: Runtime>(app: &AppHandle<R>) -> Result<PathBuf, String> {
    app.path().app_data_dir().map(|dir| dir.join(SETTINGS_FILE)).map_err(|e| format!("no_app_data_dir: {e}"))
}

fn load(path: &Path) -> Map<String, Value> {
    std::fs::read(path).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default()
}

/// Writes beside the file, then replaces it, so a failed write never leaves half a file.
fn store(path: &Path, values: &Map<String, Value>) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("settings_write_failed: {e}"))?;
    }
    let staged = path.with_extension(format!("json.{}.tmp", std::process::id()));
    let data = serde_json::to_vec_pretty(values).map_err(|e| e.to_string())?;
    std::fs::write(&staged, data).and_then(|_| std::fs::rename(&staged, path)).map_err(|e| {
        let _ = std::fs::remove_file(&staged);
        format!("settings_write_failed: {e}")
    })
}

impl Settings {
    fn with<T, R: Runtime>(&self, app: &AppHandle<R>, body: impl FnOnce(&mut Map<String, Value>) -> T) -> Result<T, String> {
        let mut slot = self.0.lock().unwrap();
        if slot.is_none() {
            *slot = Some(load(&settings_path(app)?));
        }
        Ok(body(slot.as_mut().unwrap()))
    }
}

#[tauri::command(async)]
pub fn settings_get(app: AppHandle, settings: State<'_, Settings>) -> Result<Map<String, Value>, String> {
    settings.with(&app, |values| values.clone())
}

/// Stores one preference (null removes it) and tells every window, which apply it live.
#[tauri::command(async)]
pub fn settings_set(app: AppHandle, settings: State<'_, Settings>, key: String, value: Value) -> Result<(), String> {
    if key.is_empty() || key.len() > 128 {
        return Err("invalid_key".into());
    }
    let path = settings_path(&app)?;
    settings.with(&app, |values| {
        let previous = values.clone();
        if value.is_null() {
            values.remove(&key);
        } else {
            values.insert(key.clone(), value.clone());
        }
        store(&path, values).inspect_err(|_| *values = previous)
    })??;
    let _ = app.emit("settings-changed", json!({"key": key, "value": value}));
    Ok(())
}

/// First-launch setup shows once; anyone with a project registry already set up Videro before it existed.
#[tauri::command(async)]
pub fn onboarding_needed(app: AppHandle, settings: State<'_, Settings>) -> Result<bool, String> {
    let catalog = home::catalog()?;
    let key = catalog["onboardingCompletedKey"].as_str().unwrap_or("onboarding.completed").to_string();
    if settings.with(&app, |values| values.get(&key) == Some(&Value::Bool(true)))? {
        return Ok(false);
    }
    let registry = app.path().app_data_dir().map_err(|e| e.to_string())?.join(catalog["registryFilename"].as_str().unwrap_or_default());
    if registry.exists() {
        settings_set(app, settings, key, Value::Bool(true))?;
        return Ok(false);
    }
    Ok(true)
}

/// Opens or brings forward the Settings, Help or setup window; `tab` picks its pane.
#[tauri::command]
pub async fn open_window(app: AppHandle, kind: String, tab: Option<String>) -> Result<(), String> {
    let (title, size, min) = match kind.as_str() {
        "settings" => ("Settings", (1200.0, 800.0), (860.0, 640.0)),
        "help" => ("Help", (900.0, 560.0), (820.0, 520.0)),
        "onboarding" => ("Set Up Videro", (860.0, 640.0), (860.0, 640.0)),
        _ => return Err("invalid_window".into()),
    };
    if let Some(window) = app.get_webview_window(&kind) {
        if let Some(tab) = &tab {
            let _ = app.emit_to(kind.as_str(), "show-tab", tab);
        }
        let _ = window.unminimize();
        window.show().map_err(|e| e.to_string())?;
        return window.set_focus().map_err(|e| e.to_string());
    }
    let url = format!("settings.html#{kind}/{}", tab.unwrap_or_default());
    WebviewWindowBuilder::new(&app, &kind, WebviewUrl::App(url.into()))
        .title(title)
        .inner_size(size.0, size.1)
        .min_inner_size(min.0, min.1)
        .center()
        .build()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

// MARK: Deepgram

fn deepgram_entry() -> Result<keyring::Entry, String> {
    keyring::Entry::new(KEYRING_SERVICE, DEEPGRAM_ACCOUNT).map_err(|e| format!("credentials_unavailable: {e}"))
}

/// The stored Deepgram key, from Windows Credential Manager.
pub fn deepgram_key() -> Option<String> {
    deepgram_entry().ok()?.get_password().ok().filter(|key| !key.trim().is_empty())
}

/// Masked as the Mac shows it: the last four characters after a row of dots.
#[tauri::command(async)]
pub fn deepgram_key_status() -> Option<String> {
    deepgram_key().map(|key| {
        let tail: String = key.chars().rev().take(4).collect::<Vec<_>>().into_iter().rev().collect();
        if key.chars().count() > 4 { format!("{}{tail}", "\u{2022}".repeat(36)) } else { "\u{2022}".repeat(32) }
    })
}

/// Stores the key only after Deepgram accepts it.
#[tauri::command(async)]
pub fn deepgram_key_save(key: String) -> Result<(), String> {
    let key = key.trim().to_string();
    if key.is_empty() || key.len() > 512 || key.chars().any(char::is_control) {
        return Err("Paste a Deepgram API key.".into());
    }
    let spec = home::request(json!({"command": "deepgramRequest"}))?["deepgram"].clone();
    let (status, body, text) = send(ureq::get(spec["verifyURL"].as_str().unwrap_or_default())
        .set("Authorization", &format!("{}{key}", spec["authorizationPrefix"].as_str().unwrap_or_default()))
        .call())?;
    home::request(json!({"command": "deepgramCheck", "status": status, "body": body, "statusText": text})).map_err(message)?;
    deepgram_entry()?.set_password(&key).map_err(|e| format!("Couldn't store the key in Credential Manager: {e}"))
}

#[tauri::command(async)]
pub fn deepgram_key_remove() -> Result<(), String> {
    match deepgram_entry()?.delete_credential() {
        Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
        Err(e) => Err(format!("Couldn't remove the key: {e}")),
    }
}

fn message(error: String) -> String {
    error.split_once(": ").map(|(_, m)| m.to_string()).unwrap_or(error)
}

fn send(result: Result<ureq::Response, ureq::Error>) -> Result<(u16, String, String), String> {
    let response = match result {
        Ok(response) | Err(ureq::Error::Status(_, response)) => response,
        Err(e) => return Err(format!("Couldn't reach Deepgram: {e}")),
    };
    let status = response.status();
    let text = response.status_text().to_string();
    Ok((status, response.into_string().unwrap_or_default(), text))
}

/// Transcribes the file's audio through Deepgram into the transcript cache file at `out`, in the Mac's transcript shape.
pub fn deepgram_transcribe(key: &str, media: &str, out: &Path) -> Result<(), String> {
    let spec = home::request(json!({"command": "deepgramRequest"}))?["deepgram"].clone();
    let wav = transcribe::wav_16k_mono(media)?;
    let (status, body, text) = send(
        ureq::post(spec["listenURL"].as_str().unwrap_or_default())
            .timeout(std::time::Duration::from_secs_f64(spec["timeoutSeconds"].as_f64().unwrap_or(900.0)))
            .set("Authorization", &format!("{}{key}", spec["authorizationPrefix"].as_str().unwrap_or_default()))
            .set("Content-Type", spec["contentType"].as_str().unwrap_or("audio/wav"))
            .send_bytes(&wav),
    )?;
    home::request(json!({
        "command": "deepgramTranscript", "status": status, "body": body, "statusText": text, "outPath": out.to_string_lossy(),
    }))
    .map(|_| ())
    .map_err(message)
}

// MARK: Storage

fn folder_bytes(path: &Path) -> u64 {
    let Ok(entries) = std::fs::read_dir(path) else { return 0 };
    entries
        .flatten()
        .map(|entry| match entry.file_type() {
            Ok(kind) if kind.is_dir() => folder_bytes(&entry.path()),
            Ok(_) => entry.metadata().map(|m| m.len()).unwrap_or(0),
            Err(_) => 0,
        })
        .sum()
}

/// The folder Clear Cache empties. On Windows the app cache folder is also the local app data folder, which holds the
/// speech model, samples and the WebView's data, so the cache gets a folder of its own.
pub fn cache_dir<R: Runtime>(app: &AppHandle<R>) -> Result<PathBuf, String> {
    app.path().app_cache_dir().map(|dir| dir.join("Cache")).map_err(|e| format!("no_cache_dir: {e}"))
}

/// The cache folder (transcripts) and the downloaded speech model, with their sizes.
#[tauri::command(async)]
pub fn storage_usage(app: AppHandle) -> Result<Value, String> {
    let cache = cache_dir(&app)?;
    let model = transcribe::model_dir(&app)?;
    Ok(json!({
        "cachePath": cache.to_string_lossy(), "cacheBytes": folder_bytes(&cache),
        "modelPath": model.to_string_lossy(), "modelBytes": folder_bytes(&model),
    }))
}

/// Empties the cache folder; its files rebuild as needed.
#[tauri::command(async)]
pub fn storage_clear_cache(app: AppHandle) -> Result<Value, String> {
    let cache = cache_dir(&app)?;
    let mut failed = 0;
    for entry in std::fs::read_dir(&cache).into_iter().flatten().flatten() {
        let path = entry.path();
        let removed = if path.is_dir() { std::fs::remove_dir_all(&path) } else { std::fs::remove_file(&path) };
        failed += removed.is_err() as usize;
    }
    if failed > 0 {
        return Err(format!("Couldn't remove {failed} cached file(s)."));
    }
    storage_usage(app)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clearing_the_cache_cannot_reach_the_speech_model_or_local_app_data() {
        let app = tauri::test::mock_app();
        let cache = cache_dir(app.handle()).unwrap();
        assert!(!transcribe::model_dir(app.handle()).unwrap().starts_with(&cache));
        assert!(!app.path().app_local_data_dir().unwrap().starts_with(&cache));
    }
}
