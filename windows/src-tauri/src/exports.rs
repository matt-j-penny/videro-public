use crate::engine::{self, Engine};
use crate::export::{Session, VideoSpec};
use ffmpeg_next as ffmpeg;
use serde::Serialize;
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};
use tauri::{AppHandle, Emitter, Manager};

/// One row of the export queue; `status` and the field names are the manage_exports contract.
#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct JobRow {
    job_id: String,
    project_id: String,
    filename: String,
    path: String,
    source: String,
    format_name: String,
    created_at: u64,
    status: &'static str,
    progress: f64,
    queue_position: Option<usize>,
    error: Option<String>,
    warnings: Vec<String>,
    videro_report: Option<Value>,
}

enum Work {
    Video(Value),
    Document(String),
    Videro(Value),
}

struct Job {
    row: JobRow,
    work: Option<Work>,
    snapshot: Option<String>,
    silent_audio: usize,
}

const RUNNING: [&str; 3] = ["preparing", "rendering", "canceling"];

impl Job {
    fn running(&self) -> bool {
        RUNNING.contains(&self.row.status)
    }

    fn pending(&self) -> bool {
        self.row.status == "queued" || self.running()
    }
}

/// The app's export queue, shared by the export sheet and the agent. Jobs run one at a time, oldest first, as on the Mac.
/// Video frames come from the editor window's compositor (`export-render`); documents and packages are written here.
#[derive(Default)]
pub struct ExportQueue {
    jobs: Mutex<Vec<Job>>,
    session: Mutex<Option<(String, Session)>>,
    package: Mutex<Option<Child>>,
}

static NEXT_ID: AtomicU64 = AtomicU64::new(1);

fn new_job_id() -> String {
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_nanos());
    let mixed = nanos ^ ((NEXT_ID.fetch_add(1, Ordering::Relaxed) as u128) << 64) ^ std::process::id() as u128;
    let hex = format!("{mixed:032X}");
    format!("{}-{}-{}-{}-{}", &hex[..8], &hex[8..12], &hex[12..16], &hex[16..20], &hex[20..])
}

fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as u64)
}

fn same_path(a: &str, b: &str) -> bool {
    let normalize = |p: &str| {
        let p = p.trim_end_matches(['/', '\\']).replace('\\', "/");
        if cfg!(windows) { p.to_lowercase() } else { p }
    };
    normalize(a) == normalize(b)
}

/// What a finished job reports.
#[derive(Default)]
struct Done {
    warnings: Vec<String>,
    report: Option<Value>,
}

impl ExportQueue {
    /// Adds the engine's prepared job; refuses a destination another pending job already writes.
    pub fn enqueue(&self, app: &AppHandle, prepared: &Value) -> Result<Value, String> {
        let text = |key: &str| prepared[key].as_str().unwrap_or_default().to_string();
        let path = text("path");
        let work = match prepared["kind"].as_str() {
            Some("video") => Work::Video(prepared["video"].clone()),
            Some("document") => Work::Document(text("contents")),
            Some("videro") => Work::Videro(prepared["package"].clone()),
            _ => return Err("invalid_export: unknown kind".into()),
        };
        let id = new_job_id();
        {
            let mut jobs = self.jobs.lock().unwrap();
            if jobs.iter().any(|j| j.pending() && same_path(&j.row.path, &path)) {
                return Err(format!("An export to {} is already waiting or in progress.", text("filename")));
            }
            jobs.push(Job {
                row: JobRow {
                    job_id: id.clone(), project_id: text("projectId"), filename: text("filename"), path, source: text("source"),
                    format_name: text("formatName"), created_at: now_ms(), status: "queued", progress: 0.0, queue_position: None,
                    error: None, warnings: prepared["warnings"].as_array().into_iter().flatten()
                        .filter_map(|w| w.as_str().map(str::to_owned)).collect(),
                    videro_report: None,
                },
                snapshot: prepared["video"]["snapshotId"].as_str().map(str::to_owned),
                silent_audio: prepared["video"]["audioPlan"]["skipped"].as_array().map_or(0, Vec::len),
                work: Some(work),
            });
        }
        self.start_next(app);
        let rows = self.rows();
        let row = rows.iter().find(|r| r.job_id == id).ok_or("invalid_export: job vanished")?;
        Ok(json!({ "jobId": id, "started": row.queue_position.is_none(), "queuePosition": row.queue_position.unwrap_or(0) }))
    }

    /// Every job, oldest first, with each waiting job's 1-based place in line.
    pub fn rows(&self) -> Vec<JobRow> {
        let jobs = self.jobs.lock().unwrap();
        let mut waiting = 0;
        jobs.iter()
            .map(|job| {
                let mut row = job.row.clone();
                if row.status == "queued" {
                    waiting += 1;
                    row.queue_position = Some(waiting);
                }
                row
            })
            .collect()
    }

    fn emit(&self, app: &AppHandle) {
        let _ = app.emit("export-jobs", self.rows());
    }

    fn start_next(&self, app: &AppHandle) {
        let (id, path, work) = {
            let mut jobs = self.jobs.lock().unwrap();
            if jobs.iter().any(Job::running) {
                drop(jobs);
                return self.emit(app);
            }
            let Some(job) = jobs.iter_mut().find(|j| j.row.status == "queued") else {
                drop(jobs);
                return self.emit(app);
            };
            job.row.status = "preparing";
            (job.row.job_id.clone(), job.row.path.clone(), job.work.take())
        };
        self.emit(app);
        let app = app.clone();
        match work {
            Some(Work::Video(spec)) => self.start_video(&app, id, &path, spec),
            Some(Work::Document(contents)) => {
                std::thread::spawn(move || {
                    let result = write_document(Path::new(&path), &contents).map(|_| Done::default());
                    app.state::<ExportQueue>().finish(&app, &id, result);
                });
            }
            Some(Work::Videro(request)) => {
                std::thread::spawn(move || {
                    let queue = app.state::<ExportQueue>();
                    let result = queue.run_package(&app, &id, &request);
                    queue.finish(&app, &id, result);
                });
            }
            None => self.finish(&app, &id, Err("invalid_export: the job has nothing to do".into())),
        }
    }

    fn start_video(&self, app: &AppHandle, id: String, path: &str, spec: Value) {
        let started = serde_json::from_value::<VideoSpec>(spec.clone())
            .map_err(|e| format!("invalid_export: {e}"))
            .and_then(|spec| Session::start(Path::new(path), spec));
        match started {
            Ok(session) => {
                *self.session.lock().unwrap() = Some((id.clone(), session));
                self.set_status(&id, "rendering");
                let _ = app.emit("export-render", json!({
                    "jobId": id, "snapshotId": spec["snapshotId"], "width": spec["width"], "height": spec["height"],
                    "fps": spec["fps"], "totalFrames": spec["totalFrames"],
                }));
                self.emit(app);
            }
            Err(error) => self.finish(app, &id, Err(error)),
        }
    }

    fn set_status(&self, id: &str, status: &'static str) {
        let mut jobs = self.jobs.lock().unwrap();
        if let Some(job) = jobs.iter_mut().find(|j| j.row.job_id == id && j.row.status != "canceling") {
            job.row.status = status;
        }
    }

    fn status(&self, id: &str) -> Option<&'static str> {
        self.jobs.lock().unwrap().iter().find(|j| j.row.job_id == id).map(|j| j.row.status)
    }

    /// Records progress, telling listeners each whole percent.
    fn set_progress(&self, app: &AppHandle, id: &str, progress: f64) {
        let changed = {
            let mut jobs = self.jobs.lock().unwrap();
            let Some(job) = jobs.iter_mut().find(|j| j.row.job_id == id && j.pending()) else { return };
            let before = (job.row.progress * 100.0) as i64;
            job.row.progress = progress.clamp(0.0, 1.0);
            if job.row.status == "preparing" {
                job.row.status = "rendering";
            }
            before != (job.row.progress * 100.0) as i64
        };
        if changed {
            self.emit(app);
        }
    }

    /// The next frame of the rendering job, tightly packed RGBA. False once the job is canceling.
    pub fn write_frame(&self, app: &AppHandle, id: &str, rgba: &[u8]) -> Result<bool, String> {
        if self.status(id) == Some("canceling") {
            self.session.lock().unwrap().take();
            self.finish(app, id, Err("canceled".into()));
            return Ok(false);
        }
        let mut slot = self.session.lock().unwrap();
        let Some((_, session)) = slot.as_mut().filter(|(active, _)| active == id) else {
            return Err("no_export: that export isn't rendering".into());
        };
        match session.write_frame(rgba) {
            Ok(written) => {
                let progress = written as f64 / session.total_frames() as f64;
                drop(slot);
                self.set_progress(app, id, progress);
                Ok(true)
            }
            Err(error) => {
                slot.take();
                drop(slot);
                self.finish(app, id, Err(error.clone()));
                Err(error)
            }
        }
    }

    /// The window rendered every frame: flush the encoders and install the file.
    pub fn render_done(&self, app: &AppHandle, id: &str) -> Result<(), String> {
        let mut slot = self.session.lock().unwrap();
        if !slot.as_ref().is_some_and(|(active, _)| active == id) {
            return Err("no_export: that export isn't rendering".into());
        }
        let (_, session) = slot.take().unwrap();
        drop(slot);
        let silent = self.jobs.lock().unwrap().iter().find(|j| j.row.job_id == id).map_or(0, |j| j.silent_audio);
        let result = session.finish().map(|unreadable| {
            let silent = silent + unreadable.len();
            let warnings = match silent {
                0 => vec![],
                1 => vec!["Audio from 1 clip isn't in the export yet.".to_string()],
                n => vec![format!("Audio from {n} clips isn't in the export yet.")],
            };
            Done { warnings, report: None }
        });
        let error = result.as_ref().err().cloned();
        self.finish(app, id, result);
        error.map_or(Ok(()), Err)
    }

    /// The window couldn't render the job, or stopped because it was canceled.
    pub fn render_failed(&self, app: &AppHandle, id: &str, message: String) {
        let mut slot = self.session.lock().unwrap();
        if slot.as_ref().is_some_and(|(active, _)| active == id) {
            slot.take();
        }
        drop(slot);
        self.finish(app, id, Err(message));
    }

    fn finish(&self, app: &AppHandle, id: &str, result: Result<Done, String>) {
        let (snapshot, finished) = {
            let mut jobs = self.jobs.lock().unwrap();
            let Some(job) = jobs.iter_mut().find(|j| j.row.job_id == id && !matches!(j.row.status, "completed" | "failed" | "canceled"))
            else { return };
            match result {
                Ok(done) => {
                    job.row.status = "completed";
                    job.row.progress = 1.0;
                    job.row.warnings.extend(done.warnings);
                    if let Some(report) = done.report {
                        job.row.warnings = report["warnings"].as_array().into_iter().flatten()
                            .filter_map(|w| w.as_str().map(str::to_owned)).collect();
                        job.row.videro_report = Some(report);
                    }
                }
                Err(_) if job.row.status == "canceling" => job.row.status = "canceled",
                Err(error) if error == "canceled" => job.row.status = "canceled",
                Err(error) => {
                    job.row.status = "failed";
                    job.row.error = Some(error);
                }
            }
            job.work = None;
            (job.snapshot.take(), job.row.clone())
        };
        release_snapshot(app, snapshot);
        let _ = app.emit("export-finished", &finished);
        self.start_next(app);
    }

    /// Takes a waiting job out of line, or starts canceling the running one. False when it has already finished.
    pub fn cancel(&self, app: &AppHandle, id: &str) -> bool {
        let status = {
            let mut jobs = self.jobs.lock().unwrap();
            let Some(job) = jobs.iter_mut().find(|j| j.row.job_id == id) else { return false };
            let status = job.row.status;
            match status {
                "queued" => {
                    job.row.status = "canceled";
                    job.work = None;
                    release_snapshot(app, job.snapshot.take());
                }
                "preparing" | "rendering" => job.row.status = "canceling",
                "canceling" => {}
                _ => return false,
            }
            status
        };
        if status != "queued" {
            if let Some(child) = self.package.lock().unwrap().as_mut() {
                let _ = child.kill();
            }
            let _ = app.emit("export-cancel", json!({ "jobId": id }));
        }
        self.emit(app);
        true
    }

    pub fn cancel_all(&self, app: &AppHandle) {
        let pending: Vec<String> = self.jobs.lock().unwrap().iter().filter(|j| j.pending()).map(|j| j.row.job_id.clone()).collect();
        for id in pending {
            self.cancel(app, &id);
        }
        let rendering = self.session.lock().unwrap().take();
        if let Some((id, _)) = rendering {
            self.finish(app, &id, Err("canceled".into()));
        }
    }

    pub fn remove(&self, app: &AppHandle, id: &str) {
        self.jobs.lock().unwrap().retain(|j| j.row.job_id != id || j.pending());
        self.emit(app);
    }

    pub fn clear_finished(&self, app: &AppHandle, project_id: &str) {
        self.jobs.lock().unwrap().retain(|j| j.row.project_id != project_id || j.pending());
        self.emit(app);
    }

    /// Packages the project with `videro-engine package`, which reports staging, progress and the result as JSON lines.
    fn run_package(&self, app: &AppHandle, id: &str, request: &Value) -> Result<Done, String> {
        let mut cmd = Command::new(engine::engine_path());
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            cmd.creation_flags(0x0800_0000);
        }
        let mut child = cmd.arg("package").stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::inherit()).spawn()
            .map_err(|e| format!("engine_unavailable: {e}"))?;
        let mut stdin = child.stdin.take().ok_or("engine_unavailable")?;
        let stdout = child.stdout.take().ok_or("engine_unavailable")?;
        writeln!(stdin, "{request}").map_err(|e| format!("engine_unavailable: {e}"))?;
        drop(stdin);
        *self.package.lock().unwrap() = Some(child);
        if self.status(id) == Some("canceling") {
            if let Some(child) = self.package.lock().unwrap().as_mut() {
                let _ = child.kill();
            }
        }
        let (mut staging, mut outcome) = (None, Err("The packaging process stopped unexpectedly.".to_string()));
        for line in BufReader::new(stdout).lines().map_while(Result::ok) {
            let Ok(event) = serde_json::from_str::<Value>(&line) else { continue };
            match event["type"].as_str() {
                Some("staging") => staging = event["path"].as_str().map(str::to_owned),
                Some("progress") => self.set_progress(app, id, event["value"].as_f64().unwrap_or(0.0)),
                Some("done") => outcome = Ok(Done { warnings: vec![], report: Some(event["report"].clone()) }),
                Some("failed") => outcome = Err(event["message"].as_str().unwrap_or("Packaging failed.").to_string()),
                _ => {}
            }
        }
        if let Some(mut child) = self.package.lock().unwrap().take() {
            let _ = child.wait();
        }
        if self.status(id) == Some("canceling") && outcome.is_err() {
            if let Some(staging) = staging.filter(|s| Path::new(s).exists()) {
                let _ = std::fs::remove_dir_all(staging);
            }
            return Err("canceled".into());
        }
        outcome
    }
}

/// Writes the whole document beside the destination, then moves it into place.
fn write_document(destination: &Path, contents: &str) -> Result<(), String> {
    let name = destination.file_name().ok_or("invalid_destination")?.to_string_lossy();
    let staging = destination.with_file_name(format!(".{name}.{}.partial", std::process::id()));
    let result = std::fs::write(&staging, contents).and_then(|_| std::fs::rename(&staging, destination));
    if result.is_err() {
        let _ = std::fs::remove_file(&staging);
    }
    result.map_err(|e| format!("Couldn't write {name}: {e}"))
}

/// The engine keeps each queued video's timeline until its job ends. The engine may be mid-request, so release later.
fn release_snapshot(app: &AppHandle, snapshot: Option<String>) {
    let Some(snapshot) = snapshot else { return };
    let app = app.clone();
    std::thread::spawn(move || {
        let _ = app.state::<Engine>().request(json!({ "command": "releaseExport", "snapshotId": snapshot }));
    });
}

/// The engine's `sourceTimecodes` callback: each file's timecode tag as FFmpeg reads it, and its frame rate.
pub fn source_timecodes(callback: &Value) -> Value {
    let mut timecodes = serde_json::Map::new();
    for path in callback["paths"].as_array().into_iter().flatten().filter_map(Value::as_str) {
        let Ok(input) = ffmpeg::format::input(&path) else { continue };
        let tagged = input.streams().find_map(|s| s.metadata().get("timecode").map(str::to_owned))
            .or_else(|| input.metadata().get("timecode").map(str::to_owned));
        let rate = input.streams().best(ffmpeg::media::Type::Video)
            .map(|s| if s.avg_frame_rate().numerator() > 0 { s.avg_frame_rate() } else { s.rate() })
            .filter(|r| r.numerator() > 0 && r.denominator() > 0);
        if let (Some(timecode), Some(rate)) = (tagged, rate) {
            timecodes.insert(path.to_string(), json!({ "timecode": timecode, "rateNum": rate.numerator(), "rateDen": rate.denominator() }));
        }
    }
    json!({ "timecodes": timecodes })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn documents_are_installed_whole_and_leave_no_staging() {
        let dir = std::env::temp_dir().join(format!("videro-doc-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let destination = dir.join("cut.fcpxml");
        std::fs::write(&destination, "old").unwrap();
        write_document(&destination, "<fcpxml/>").unwrap();
        assert_eq!(std::fs::read_to_string(&destination).unwrap(), "<fcpxml/>");
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn job_ids_are_unique_uuid_shaped() {
        let (a, b) = (new_job_id(), new_job_id());
        assert_ne!(a, b);
        assert_eq!(a.split('-').map(str::len).collect::<Vec<_>>(), [8, 4, 4, 4, 12]);
    }
}
