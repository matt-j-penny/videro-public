//! Software updates, after the Mac's Sparkle setup: a check at launch and every hour raises the update badge,
//! and the update sheet downloads the installer, then installs it and relaunches.
use serde::Serialize;
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};
use tauri::utils::{config::BundleType, platform::bundle_type};
use tauri::{AppHandle, Emitter, Manager, State};
use tauri_plugin_updater::{Update, UpdaterExt};

const CHECK_INTERVAL: Duration = Duration::from_secs(60 * 60);
const CHECK_TIMEOUT: Duration = Duration::from_secs(30);
const PROGRESS_INTERVAL: Duration = Duration::from_millis(100);

#[derive(Clone, Copy, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Phase {
    #[default]
    Idle,
    Available,
    Downloading,
    Ready,
    Installing,
}

#[derive(Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateStatus {
    /// Only an installed build can replace itself; development and unbundled runs never check.
    supported: bool,
    current_version: String,
    phase: Phase,
    checking: bool,
    version: Option<String>,
    notes: Option<String>,
    downloaded: u64,
    total: Option<u64>,
}

#[derive(Default)]
struct Inner {
    status: UpdateStatus,
    update: Option<Update>,
    installer: Option<Vec<u8>>,
    checked_at: Option<Instant>,
    cancel_download: Option<Box<dyn FnOnce() + Send>>,
}

pub struct Updates {
    inner: Mutex<Inner>,
    check_gate: tauri::async_runtime::Mutex<()>,
}

impl Updates {
    pub fn new(app: &AppHandle) -> Self {
        let status = UpdateStatus {
            supported: cfg!(windows) && bundle_type() == Some(BundleType::Nsis),
            current_version: app.package_info().version.to_string(),
            ..Default::default()
        };
        Self { inner: Mutex::new(Inner { status, ..Default::default() }), check_gate: Default::default() }
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap()
    }
}

fn publish(app: &AppHandle, status: &UpdateStatus) {
    let _ = app.emit("update-status", status);
}

/// Checks now and then every hour. Failures here are only logged: being offline must not nag.
pub fn start(app: AppHandle) {
    if !app.state::<Updates>().lock().status.supported {
        return;
    }
    std::thread::spawn(move || loop {
        if let Err(error) = tauri::async_runtime::block_on(check(&app)) {
            eprintln!("update check failed: {error}");
        }
        std::thread::sleep(CHECK_INTERVAL);
    });
}

async fn check(app: &AppHandle) -> Result<UpdateStatus, String> {
    let updates = app.state::<Updates>();
    if !updates.lock().status.supported {
        return Err("updates_unavailable: only an installed copy of Videro can update itself".into());
    }
    let requested = Instant::now();
    let _gate = updates.check_gate.lock().await;
    {
        let mut inner = updates.lock();
        // A check that finished while this one waited answers it; an update in hand is never replaced.
        if inner.checked_at.is_some_and(|at| at >= requested) || !matches!(inner.status.phase, Phase::Idle | Phase::Available) {
            return Ok(inner.status.clone());
        }
        inner.status.checking = true;
        publish(app, &inner.status);
    }
    let found = match app.updater_builder().timeout(CHECK_TIMEOUT).build() {
        Ok(updater) => updater.check().await,
        Err(error) => Err(error),
    };
    let mut inner = updates.lock();
    inner.status.checking = false;
    let found = match found {
        Ok(found) => found,
        Err(error) => {
            publish(app, &inner.status);
            return Err(format!("check_failed: {error}"));
        }
    };
    inner.checked_at = Some(Instant::now());
    if matches!(inner.status.phase, Phase::Idle | Phase::Available) {
        inner.status.phase = if found.is_some() { Phase::Available } else { Phase::Idle };
        inner.status.version = found.as_ref().map(|u| u.version.clone());
        inner.status.notes = found.as_ref().and_then(|u| u.body.clone()).filter(|notes| !notes.trim().is_empty());
        inner.update = found;
    }
    publish(app, &inner.status);
    Ok(inner.status.clone())
}

#[tauri::command]
pub fn update_status(updates: State<'_, Updates>) -> UpdateStatus {
    updates.lock().status.clone()
}

#[tauri::command]
pub async fn update_check(app: AppHandle) -> Result<UpdateStatus, String> {
    check(&app).await
}

/// Downloads and verifies the installer, reporting `update-status` progress. Fails with `cancelled` when stopped.
#[tauri::command]
pub async fn update_download(app: AppHandle) -> Result<UpdateStatus, String> {
    let updates = app.state::<Updates>();
    let mut update = {
        let mut inner = updates.lock();
        if inner.status.phase != Phase::Available {
            return Ok(inner.status.clone());
        }
        let update = inner.update.clone().ok_or("no_update")?;
        inner.status.phase = Phase::Downloading;
        inner.status.downloaded = 0;
        inner.status.total = None;
        publish(&app, &inner.status);
        update
    };
    // The check's timeout would cut a large download short.
    update.timeout = None;
    let progress = app.clone();
    let mut last_published = Instant::now();
    let task = tauri::async_runtime::spawn(async move {
        update
            .download(
                move |chunk, total| {
                    let updates = progress.state::<Updates>();
                    let mut inner = updates.lock();
                    inner.status.downloaded += chunk as u64;
                    inner.status.total = total;
                    if last_published.elapsed() >= PROGRESS_INTERVAL {
                        last_published = Instant::now();
                        publish(&progress, &inner.status);
                    }
                },
                || {},
            )
            .await
    });
    let abort = task.inner().abort_handle();
    updates.lock().cancel_download = Some(Box::new(move || abort.abort()));
    let result = task.await;
    let mut inner = updates.lock();
    inner.cancel_download = None;
    let outcome = match result {
        Ok(Ok(installer)) => {
            inner.installer = Some(installer);
            inner.status.phase = Phase::Ready;
            Ok(inner.status.clone())
        }
        Ok(Err(error)) => Err(format!("download_failed: {error}")),
        Err(_) => Err("cancelled".to_string()),
    };
    if outcome.is_err() {
        inner.status.phase = Phase::Available;
    }
    publish(&app, &inner.status);
    outcome
}

#[tauri::command]
pub fn update_cancel_download(updates: State<'_, Updates>) {
    let cancel = updates.lock().cancel_download.take();
    if let Some(cancel) = cancel {
        cancel();
    }
}

/// Runs the downloaded installer, which quits Videro and opens the new version when it finishes.
#[tauri::command(async)]
pub fn update_install(app: AppHandle, updates: State<'_, Updates>) -> Result<(), String> {
    let (update, installer) = {
        let mut inner = updates.lock();
        if inner.status.phase != Phase::Ready {
            return Err("not_ready: download the update first".into());
        }
        let update = inner.update.clone().ok_or("no_update")?;
        let installer = inner.installer.take().ok_or("no_update")?;
        inner.status.phase = Phase::Installing;
        publish(&app, &inner.status);
        (update, installer)
    };
    match update.install(&installer) {
        Ok(()) => app.restart(),
        Err(error) => {
            let mut inner = updates.lock();
            inner.installer = Some(installer);
            inner.status.phase = Phase::Ready;
            publish(&app, &inner.status);
            Err(format!("install_failed: {error}"))
        }
    }
}

/// Brings the main window forward with the update sheet open, for Check for Updates in Settings.
#[tauri::command]
pub fn update_show(app: AppHandle) -> Result<(), String> {
    let window = app.get_webview_window("main").ok_or("no_main_window")?;
    let _ = window.unminimize();
    window.set_focus().map_err(|e| e.to_string())?;
    app.emit_to("main", "update-show", ()).map_err(|e| e.to_string())
}
