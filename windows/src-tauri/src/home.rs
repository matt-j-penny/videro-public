use crate::engine;
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Mutex, OnceLock};
use tauri::ipc::Response;
use tauri::{AppHandle, Emitter, Manager, Runtime};
use tauri_plugin_opener::OpenerExt;

/// Registry, profile and skill files change one request at a time.
static HOME_LOCK: Mutex<()> = Mutex::new(());
static CATALOG: OnceLock<Value> = OnceLock::new();

/// Runs one `videro-engine home` request: VideroCore's rules for the home screen and Settings, off the project's engine.
pub fn request(request: Value) -> Result<Value, String> {
    let _guard = HOME_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let mut command = Command::new(engine::engine_path());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x0800_0000);
    }
    let mut child = command
        .arg("home")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
        .map_err(|e| format!("engine_unavailable: {e}"))?;
    let mut line = request.to_string();
    line.push('\n');
    child.stdin.take().unwrap().write_all(line.as_bytes()).map_err(|e| format!("engine_unavailable: {e}"))?;
    let mut reply = String::new();
    BufReader::new(child.stdout.take().unwrap()).read_line(&mut reply).map_err(|e| format!("engine_unavailable: {e}"))?;
    let _ = child.wait();
    let reply: Value = serde_json::from_str(&reply).map_err(|_| "engine_unavailable: no reply".to_string())?;
    if reply["ok"] == true {
        Ok(reply)
    } else {
        Err(format!("{}: {}", reply["error"].as_str().unwrap_or("failed"), reply["message"].as_str().unwrap_or("")))
    }
}

pub fn catalog() -> Result<Value, String> {
    if let Some(catalog) = CATALOG.get() {
        return Ok(catalog.clone());
    }
    let catalog = request(json!({"command": "catalog"}))?["catalog"].clone();
    Ok(CATALOG.get_or_init(|| catalog).clone())
}

fn app_data<R: Runtime>(app: &AppHandle<R>) -> Result<PathBuf, String> {
    app.path().app_data_dir().map_err(|e| format!("no_app_data_dir: {e}"))
}

fn registry_path<R: Runtime>(app: &AppHandle<R>) -> Result<String, String> {
    let name = catalog()?["registryFilename"].as_str().unwrap_or("project-registry.json").to_string();
    Ok(app_data(app)?.join(name).to_string_lossy().into_owned())
}

pub fn profiles_dir<R: Runtime>(app: &AppHandle<R>) -> Result<String, String> {
    Ok(app_data(app)?.join("Profiles").to_string_lossy().into_owned())
}

pub fn user_skills_dir() -> Option<PathBuf> {
    let home = std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" }).map(PathBuf::from)?;
    Some(home.join(".videro").join("skills"))
}

pub fn bundled_skills_dir<R: Runtime>(app: &AppHandle<R>) -> Option<PathBuf> {
    let shipped = app.path().resource_dir().ok().map(|dir| dir.join("Skills"));
    let repo = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../Sources/Videro/Resources/Skills");
    shipped.into_iter().chain([repo]).find(|dir| dir.is_dir())
}

#[tauri::command(async)]
pub fn home_catalog() -> Result<Value, String> {
    catalog()
}

#[tauri::command(async)]
pub fn home_projects(app: AppHandle) -> Result<Value, String> {
    Ok(request(json!({"command": "projects", "registryPath": registry_path(&app)?}))?["projects"].clone())
}

#[tauri::command(async)]
pub fn home_register_project(app: AppHandle, path: String) -> Result<Value, String> {
    let projects = request(json!({"command": "registerProject", "registryPath": registry_path(&app)?, "path": path}))?["projects"].clone();
    let _ = app.emit("projects-changed", &projects);
    Ok(projects)
}

#[tauri::command(async)]
pub fn home_remove_projects(app: AppHandle, paths: Vec<String>) -> Result<Value, String> {
    request(json!({"command": "removeProjects", "registryPath": registry_path(&app)?, "paths": paths}))
        .map(|reply| reply["projects"].clone())
}

/// Moves the projects to the Recycle Bin and drops them from the list; names the ones that couldn't be moved.
#[tauri::command(async)]
pub fn home_delete_projects(app: AppHandle, paths: Vec<String>) -> Result<Value, String> {
    let mut deleted = Vec::new();
    let mut failed = Vec::new();
    for path in paths {
        if !Path::new(&path).exists() || trash::delete(&path).is_ok() {
            deleted.push(path);
        } else {
            failed.push(Path::new(&path).file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or(path));
        }
    }
    let projects = home_remove_projects(app, deleted)?;
    Ok(json!({"projects": projects, "failedNames": failed}))
}

#[tauri::command(async)]
pub fn home_reveal(app: AppHandle, path: String) -> Result<(), String> {
    app.opener().reveal_item_in_dir(&path).map_err(|e| e.to_string())
}

/// The project's cover image bytes, read off the main thread.
#[tauri::command(async)]
pub fn home_thumbnail(path: String) -> Result<Response, String> {
    let thumbnail = catalog()?["thumbnailFilename"].as_str().unwrap_or("thumbnail.jpg").to_string();
    std::fs::read(Path::new(&path).join(thumbnail)).map(Response::new).map_err(|e| format!("no_thumbnail: {e}"))
}

/// Writes the editor's cover image into the project package, replacing the old one only when the new one is complete.
#[tauri::command(async)]
pub fn home_write_thumbnail(request: tauri::ipc::Request<'_>) -> Result<(), String> {
    let tauri::ipc::InvokeBody::Raw(jpeg) = request.body() else {
        return Err("invalid_thumbnail: expected raw bytes".into());
    };
    let path = request.headers().get("x-project-path").and_then(|v| v.to_str().ok()).ok_or("invalid_thumbnail: no project path")?;
    let path = percent_encoding::percent_decode_str(path).decode_utf8().map_err(|e| e.to_string())?.into_owned();
    if jpeg.len() < 4 || jpeg[..2] != [0xFF, 0xD8] || !Path::new(&path).is_dir() {
        return Err("invalid_thumbnail".into());
    }
    let name = catalog()?["thumbnailFilename"].as_str().unwrap_or("thumbnail.jpg").to_string();
    let destination = Path::new(&path).join(&name);
    let staged = Path::new(&path).join(format!(".{name}.{}.tmp", std::process::id()));
    std::fs::write(&staged, jpeg).and_then(|_| std::fs::rename(&staged, &destination)).map_err(|e| {
        let _ = std::fs::remove_file(&staged);
        format!("thumbnail_failed: {e}")
    })
}

/// Documents\Videro, where new projects go as on the Mac.
#[tauri::command(async)]
pub fn home_default_folder(app: AppHandle) -> Result<String, String> {
    let folder = app.path().document_dir().map_err(|e| e.to_string())?.join("Videro");
    std::fs::create_dir_all(&folder).map_err(|e| format!("folder_failed: {e}"))?;
    Ok(folder.to_string_lossy().into_owned())
}

#[tauri::command(async)]
pub fn open_external(app: AppHandle, url: String) -> Result<(), String> {
    if !(url.starts_with("https://") || url.starts_with("cursor://")) {
        return Err("invalid_url".into());
    }
    app.opener().open_url(url, None::<&str>).map_err(|e| e.to_string())
}

// MARK: Samples

/// The samples backend, as the Mac's VideroConvexHttpURL; set at build time or in the environment.
fn samples_base() -> Option<String> {
    std::env::var("VIDERO_CONVEX_HTTP_URL")
        .ok()
        .or_else(|| option_env!("VIDERO_CONVEX_HTTP_URL").map(str::to_owned))
        .filter(|url| !url.is_empty())
        .map(|url| url.trim_end_matches('/').to_string())
}

fn get(url: &str) -> Result<ureq::Response, String> {
    ureq::get(url).call().map_err(|e| match e {
        ureq::Error::Status(code, _) => format!("http_{code}: Server returned HTTP {code}."),
        e => format!("network: {e}"),
    })
}

/// The sample list; empty when no backend is configured, as the Mac hides the strip then.
#[tauri::command(async)]
pub fn samples_list() -> Result<Value, String> {
    let Some(base) = samples_base() else { return Ok(json!([])) };
    let body = get(&format!("{base}/v1/samples"))?.into_string().map_err(|e| e.to_string())?;
    serde_json::from_str(&body).map_err(|_| "malformed: The sample response was malformed.".to_string())
}

/// The sample's project in the samples cache, downloading it first when needed; progress arrives as `sample-progress`.
#[tauri::command(async)]
pub fn sample_open(app: AppHandle, slug: String) -> Result<String, String> {
    let cache = app_data(&app)?.join("Samples").to_string_lossy().into_owned();
    if let Some(path) = request(json!({"command": "cachedSample", "destination": cache, "slug": slug}))?["package"]["packagePath"].as_str() {
        return Ok(path.to_string());
    }
    let base = samples_base().ok_or("not_configured: Backend not configured.")?;
    let resolve = format!("{base}/v1/samples/resolve?slug={}", percent_encoding::utf8_percent_encode(&slug, percent_encoding::NON_ALPHANUMERIC));
    let body = get(&resolve)?.into_string().map_err(|e| e.to_string())?;
    let package = request(json!({"command": "samplePackage", "body": body, "destination": cache, "slug": slug}))?["package"].clone();
    let folder = package["folder"].as_str().unwrap_or_default().to_string();
    let result = download_package(&app, &slug, &package);
    if let Err(e) = result {
        let _ = std::fs::remove_dir_all(&folder);
        return Err(e);
    }
    Ok(package["packagePath"].as_str().unwrap_or_default().to_string())
}

fn download_package<R: Runtime>(app: &AppHandle<R>, slug: &str, package: &Value) -> Result<(), String> {
    if let (Some(url), Some(path)) = (package["poster"]["url"].as_str(), package["poster"]["path"].as_str()) {
        let _ = download(url, Path::new(path));
    }
    let files: Vec<(String, String)> = package["downloads"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|f| Some((f["url"].as_str()?.to_string(), f["path"].as_str()?.to_string())))
        .collect();
    let total = files.len().max(1) as f64;
    let _ = app.emit("sample-progress", json!({"slug": slug, "fraction": 0.0}));
    let done = std::sync::atomic::AtomicUsize::new(0);
    let failure = Mutex::new(None::<String>);
    std::thread::scope(|scope| {
        let (done, failure) = (&done, &failure);
        for chunk in files.chunks(files.len().div_ceil(4).max(1)) {
            scope.spawn(move || {
                for (url, path) in chunk {
                    if failure.lock().unwrap().is_some() {
                        return;
                    }
                    if let Err(e) = download(url, Path::new(path)) {
                        failure.lock().unwrap().get_or_insert(e);
                        return;
                    }
                    let finished = done.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1;
                    let _ = app.emit("sample-progress", json!({"slug": slug, "fraction": finished as f64 / total}));
                }
            });
        }
    });
    match failure.into_inner().unwrap() {
        Some(e) => Err(e),
        None => Ok(()),
    }
}

/// Streams `url` to a staged file beside `target`, then moves it into place.
fn download(url: &str, target: &Path) -> Result<(), String> {
    let response = get(url)?;
    if let Some(parent) = target.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("write_failed: {e}"))?;
    }
    let staged = target.with_extension(format!("part{}", std::process::id()));
    let result = (|| {
        let mut file = std::fs::File::create(&staged)?;
        let mut reader = response.into_reader();
        let mut buffer = vec![0u8; 1 << 16];
        loop {
            let read = reader.read(&mut buffer)?;
            if read == 0 {
                break;
            }
            file.write_all(&buffer[..read])?;
        }
        file.sync_all()?;
        std::fs::rename(&staged, target)
    })();
    result.map_err(|e| {
        let _ = std::fs::remove_file(&staged);
        format!("download_failed: {e}")
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    /// A one-file HTTP server answering every request with `body`.
    fn serve(bodies: Vec<(&'static str, Vec<u8>)>) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            for stream in listener.incoming().flatten().take(bodies.len() * 2) {
                let mut stream = stream;
                let mut request = [0u8; 2048];
                let n = stream.read(&mut request).unwrap_or(0);
                let line = String::from_utf8_lossy(&request[..n]).to_string();
                let body = bodies.iter().find(|(path, _)| line.starts_with(&format!("GET {path}"))).map(|(_, b)| b.clone());
                let response = match body {
                    Some(b) => [format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", b.len()).into_bytes(), b].concat(),
                    None => b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_vec(),
                };
                let _ = stream.write_all(&response);
            }
        });
        format!("http://{address}")
    }

    #[test]
    fn downloads_stage_beside_the_target_and_failures_leave_nothing() {
        let base = serve(vec![("/a.bin", vec![7u8; 200_000])]);
        let dir = std::env::temp_dir().join(format!("videro-dl-{}", std::process::id()));
        let target = dir.join("media").join("a.bin");
        download(&format!("{base}/a.bin"), &target).unwrap();
        assert_eq!(std::fs::read(&target).unwrap().len(), 200_000);
        let missing = dir.join("media").join("b.bin");
        assert!(download(&format!("{base}/b.bin"), &missing).unwrap_err().starts_with("http_404"));
        assert_eq!(std::fs::read_dir(dir.join("media")).unwrap().count(), 1);
        let _ = std::fs::remove_dir_all(dir);
    }
}
