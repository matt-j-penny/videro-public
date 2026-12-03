use crate::{engine, transcribe};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, Manager, Runtime, State};

use std::sync::atomic::{AtomicBool, Ordering};

/// Videro's MCP port, the same as the Mac app's; VIDERO_MCP_PORT moves it for development beside the Mac app.
pub fn mcp_port() -> u16 {
    std::env::var("VIDERO_MCP_PORT").ok().and_then(|p| p.parse().ok()).unwrap_or(19789)
}

/// Whether this app's MCP server is listening; chats must not reach another app on the same port.
static MCP_LISTENING: AtomicBool = AtomicBool::new(false);
const MAX_BODY: usize = 16 * 1024 * 1024;

/// The timeline and playhead the user is looking at; agent tools act on them.
#[derive(Default)]
pub struct AgentView(Mutex<Option<(String, i64)>>);

/// Claude Code session and Codex thread per chat, so follow-ups continue the same conversation, and the running turn.
#[derive(Default)]
pub struct Chats {
    sessions: Mutex<HashMap<String, String>>,
    threads: Mutex<HashMap<String, String>>,
    running: Mutex<Option<Running>>,
}

struct Running {
    engine: std::process::Child,
    /// Claude Code or Codex, which the engine runs as its own process.
    agent_pid: Option<u32>,
}

/// What a tool returned for the agent: text, and images such as rendered frames.
pub struct ToolReply {
    pub text: String,
    pub is_error: bool,
    /// `{base64, mediaType}` objects.
    pub images: Vec<Value>,
}

impl ToolReply {
    fn error(text: impl Into<String>) -> Self {
        ToolReply { text: text.into(), is_error: true, images: Vec::new() }
    }
}

#[tauri::command]
pub fn agent_view(view: State<'_, AgentView>, timeline_id: String, frame: i64) {
    *view.0.lock().unwrap() = Some((timeline_id, frame.max(0)));
}

/// Serves MCP over HTTP on loopback only; each request is answered on its own thread.
pub fn start_mcp_server(app: AppHandle) {
    std::thread::spawn(move || {
        let port = mcp_port();
        let listener = match TcpListener::bind(("127.0.0.1", port)) {
            Ok(listener) => listener,
            Err(e) => {
                eprintln!("mcp: cannot listen on 127.0.0.1:{port}: {e}");
                let _ = app.emit("agent-mcp-failed", format!("{e}"));
                return;
            }
        };
        MCP_LISTENING.store(true, Ordering::Relaxed);
        for stream in listener.incoming().flatten() {
            let app = app.clone();
            std::thread::spawn(move || {
                if let Err(e) = serve(stream, &app) {
                    eprintln!("mcp: {e}");
                }
            });
        }
    });
}

fn serve<R: Runtime>(mut stream: TcpStream, app: &AppHandle<R>) -> std::io::Result<()> {
    let mut reader = BufReader::new(stream.try_clone()?);
    let mut request_line = String::new();
    reader.read_line(&mut request_line)?;
    let mut headers = HashMap::new();
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line)? == 0 || line == "\r\n" || line == "\n" {
            break;
        }
        if let Some((name, value)) = line.split_once(':') {
            headers.insert(name.trim().to_ascii_lowercase(), value.trim().to_string());
        }
    }
    let method = request_line.split_whitespace().next().unwrap_or("");
    // A browser page must not drive the editor: only local origins, or none, may call.
    if let Some(origin) = headers.get("origin") {
        if !["http://localhost", "http://127.0.0.1", "tauri://localhost"].iter().any(|o| origin.starts_with(o)) {
            return respond(&mut stream, "403 Forbidden", None);
        }
    }
    if method != "POST" {
        return respond(&mut stream, "405 Method Not Allowed", None);
    }
    let length: usize = headers.get("content-length").and_then(|v| v.parse().ok()).unwrap_or(0);
    if length > MAX_BODY {
        return respond(&mut stream, "413 Payload Too Large", None);
    }
    let mut body = vec![0; length];
    reader.read_exact(&mut body)?;
    let message: Value = match serde_json::from_slice(&body) {
        Ok(message) => message,
        Err(_) => return respond(&mut stream, "400 Bad Request", Some(&rpc_error(Value::Null, -32700, "Parse error"))),
    };
    match handle(&message, app) {
        Some(reply) => respond(&mut stream, "200 OK", Some(&reply)),
        None => respond(&mut stream, "202 Accepted", None),
    }
}

fn respond(stream: &mut TcpStream, status: &str, body: Option<&Value>) -> std::io::Result<()> {
    let body = body.map(|b| b.to_string()).unwrap_or_default();
    let content_type = if body.is_empty() { "" } else { "Content-Type: application/json\r\n" };
    write!(stream, "HTTP/1.1 {status}\r\n{content_type}Content-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len())?;
    stream.flush()
}

fn rpc_error(id: Value, code: i64, message: &str) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}})
}

/// Answers one JSON-RPC message; notifications get no reply.
fn handle<R: Runtime>(message: &Value, app: &AppHandle<R>) -> Option<Value> {
    let id = message.get("id")?.clone();
    let method = message["method"].as_str().unwrap_or("");
    let params = &message["params"];
    let result = match method {
        "initialize" => {
            let instructions = app
                .state::<engine::Engine>()
                .request(json!({"command": "listTools"}))
                .ok()
                .and_then(|r| r["instructions"].as_str().map(str::to_string));
            json!({
                "protocolVersion": params["protocolVersion"].as_str().unwrap_or("2025-06-18"),
                "capabilities": {"tools": {"listChanged": false}},
                "serverInfo": {"name": "videro", "version": env!("CARGO_PKG_VERSION")},
                "instructions": instructions,
            })
        }
        "ping" => json!({}),
        "tools/list" => match list_tools(app) {
            Ok(tools) => json!({"tools": tools}),
            Err(e) => return Some(rpc_error(id, -32603, &e)),
        },
        "tools/call" => {
            let Some(name) = params["name"].as_str() else {
                return Some(rpc_error(id, -32602, "tools/call requires name"));
            };
            let arguments = params.get("arguments").cloned().unwrap_or_else(|| json!({}));
            let reply = call_tool(app, name, &arguments);
            let images = reply.images.iter().map(|i| json!({"type": "image", "data": i["base64"], "mimeType": i["mediaType"]}));
            let content: Vec<Value> = std::iter::once(json!({"type": "text", "text": reply.text})).chain(images).collect();
            json!({"content": content, "isError": reply.is_error})
        }
        _ => return Some(rpc_error(id, -32601, &format!("Method not found: {method}"))),
    };
    Some(json!({"jsonrpc": "2.0", "id": id, "result": result}))
}

fn list_tools<R: Runtime>(app: &AppHandle<R>) -> Result<Value, String> {
    let response = app.state::<engine::Engine>().request(json!({"command": "listTools"}))?;
    let tools = response["toolsJSON"].as_str().ok_or("engine_protocol: listTools without tools")?;
    serde_json::from_str(tools).map_err(|e| format!("engine_protocol: {e}"))
}

/// Where cached transcripts live, created if missing; the engine names each file by its media's path, size and date.
pub fn transcripts_dir<R: Runtime>(app: &AppHandle<R>) -> Result<PathBuf, String> {
    let dir = crate::settings::cache_dir(app).map_err(|e| format!("Videro can't find its cache folder: {e}"))?.join("Transcripts");
    std::fs::create_dir_all(&dir).map_err(|e| format!("Videro can't create its transcript cache: {e}"))?;
    Ok(dir)
}

#[tauri::command(async)]
pub fn transcripts_directory(app: AppHandle) -> Result<String, String> {
    transcripts_dir(&app).map(|dir| dir.to_string_lossy().into_owned())
}

/// Runs a tool in the engine, transcribing any media it needs first, and tells the editor when the timeline changed.
pub fn call_tool<R: Runtime>(app: &AppHandle<R>, name: &str, arguments: &Value) -> ToolReply {
    let Some((timeline_id, frame)) = app.state::<AgentView>().0.lock().unwrap().clone() else {
        return ToolReply::error("No project is open in Videro. Open one, then try again.");
    };
    let transcripts = match transcripts_dir(app) {
        Ok(dir) => dir,
        Err(e) => return ToolReply::error(e),
    };
    let request = json!({
        "command": "callTool", "tool": name, "arguments": arguments.to_string(),
        "timelineId": timeline_id, "frame": frame, "transcriptDirectory": transcripts.to_string_lossy(),
        "skillDirectories": skill_directories(app),
    });
    let engine = app.state::<engine::Engine>();
    let mut transcribed = false;
    loop {
        let response = match engine.request(request.clone()) {
            Ok(response) => response,
            Err(e) => return ToolReply::error(format!("The Videro engine stopped: {e}")),
        };
        if response["error"] == "transcripts_required" && !transcribed {
            if let Err(e) = transcribe_jobs(app, &response["transcriptsNeeded"]) {
                return ToolReply::error(e);
            }
            transcribed = true;
            continue;
        }
        if response["ok"] != true {
            return ToolReply::error(response["message"].as_str().unwrap_or("The tool failed."));
        }
        // A tool that brings another timeline to the front: the next call targets it, as the editor will.
        let switched = response["timelineId"].as_str().filter(|id| *id != timeline_id);
        if let Some(id) = switched {
            *app.state::<AgentView>().0.lock().unwrap() = Some((id.to_string(), 0));
        }
        if response["changed"] == true || switched.is_some() {
            let _ = app.emit("agent-edit", &response);
        }
        let result = &response["toolResult"];
        let _ = app.emit("agent-activity", json!({"tool": name, "arguments": arguments, "activity": result["activity"]}));
        return ToolReply {
            text: result["text"].as_str().unwrap_or_default().to_string(),
            is_error: result["isError"] == true,
            images: result["images"].as_array().cloned().unwrap_or_default(),
        };
    }
}

fn transcribe_jobs<R: Runtime>(app: &AppHandle<R>, jobs: &Value) -> Result<(), String> {
    match transcribe_into_cache(app, jobs, |name| {
        let _ = app.emit("agent-transcribing", name);
    }) {
        Ok(()) => {
            let _ = app.emit("agent-transcribing", "");
            Ok(())
        }
        Err(CacheTranscriptionError::ModelMissing(deepgram_failed)) => {
            let _ = app.emit("agent-needs-speech-model", ());
            Err(match deepgram_failed {
                None => "Transcription needs Videro's on-device speech model, which isn't downloaded. Ask the user to download it from the Agent panel, then try again.".into(),
                Some(name) => format!("Deepgram couldn't transcribe {name}, and the on-device speech model isn't downloaded."),
            })
        }
        Err(CacheTranscriptionError::Failed(message)) => Err(message),
    }
}

/// Why media couldn't be transcribed into the cache.
pub enum CacheTranscriptionError {
    /// The on-device model is needed and not downloaded; names the file Deepgram failed on when it was tried first.
    ModelMissing(Option<String>),
    Failed(String),
}

/// Transcribes each `{path, outPath}` job into its cache file: Deepgram when a key is stored, on-device when it isn't or Deepgram fails, as on the Mac.
pub fn transcribe_into_cache<R: Runtime>(
    app: &AppHandle<R>,
    jobs: &Value,
    on_file: impl Fn(&str),
) -> Result<(), CacheTranscriptionError> {
    let model = transcribe::model_dir(app).map_err(CacheTranscriptionError::Failed)?;
    let transcriber = app.state::<transcribe::Transcriber>();
    let deepgram = crate::settings::deepgram_key();
    let installed = matches!(transcriber.status(&model), transcribe::ModelStatus::Installed);
    if deepgram.is_none() && !installed {
        return Err(CacheTranscriptionError::ModelMissing(None));
    }
    for job in jobs.as_array().into_iter().flatten() {
        let (Some(path), Some(out)) = (job["path"].as_str(), job["outPath"].as_str()) else { continue };
        let name = PathBuf::from(path).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        on_file(&name);
        let via_deepgram = deepgram.as_deref().map(|key| crate::settings::deepgram_transcribe(key, path, &PathBuf::from(out)));
        match via_deepgram {
            Some(Ok(())) => continue,
            Some(Err(e)) => eprintln!("deepgram failed for {name}, using on-device: {e}"),
            None => {}
        }
        if !installed {
            return Err(CacheTranscriptionError::ModelMissing(Some(name)));
        }
        let transcript = transcriber
            .transcribe(&model, path, None)
            .map_err(|e| CacheTranscriptionError::Failed(format!("Couldn't transcribe {name}: {e}")))?;
        transcribe::write_transcript(&transcript, &PathBuf::from(out)).map_err(CacheTranscriptionError::Failed)?;
    }
    Ok(())
}

/// The Index tab's Transcribe: fills the transcript cache with the engine's jobs; `model_not_installed` when the on-device model is needed.
#[tauri::command(async)]
pub fn transcribe_to_cache(app: AppHandle, jobs: Value) -> Result<(), String> {
    let dir = std::fs::canonicalize(transcripts_dir(&app)?).map_err(|e| format!("Videro can't open its transcript cache: {e}"))?;
    let outside = jobs.as_array().into_iter().flatten().any(|job| {
        let parent = job["outPath"].as_str().and_then(|out| PathBuf::from(out).parent().and_then(|p| std::fs::canonicalize(p).ok()));
        parent.as_deref() != Some(dir.as_path())
    });
    if outside {
        return Err("invalid_jobs: transcripts go in the transcript cache".into());
    }
    transcribe_into_cache(&app, &jobs, |_| {}).map_err(|error| match error {
        CacheTranscriptionError::ModelMissing(_) => "model_not_installed".into(),
        CacheTranscriptionError::Failed(message) => message,
    })
}

/// Playbook folders for read_skill: the user's own skills first (shared with the Mac app), then the ones Videro ships.
fn skill_directories<R: Runtime>(app: &AppHandle<R>) -> Vec<String> {
    crate::home::user_skills_dir()
        .filter(|dir| dir.is_dir())
        .into_iter()
        .chain(crate::home::bundled_skills_dir(app))
        .map(|dir| dir.to_string_lossy().into_owned())
        .collect()
}

/// Where a CLI the user installed lives, if anywhere: Claude Code or Codex.
fn cli_path(tool: &str) -> Option<PathBuf> {
    let home = std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" }).map(PathBuf::from)?;
    let name = if cfg!(windows) { format!("{tool}.exe") } else { tool.to_string() };
    let mut candidates = vec![home.join(".local/bin").join(&name)];
    if tool == "claude" {
        candidates.push(home.join(".claude/local").join(&name));
    }
    if !cfg!(windows) {
        candidates.extend(["/opt/homebrew/bin", "/usr/local/bin"].map(|dir| PathBuf::from(dir).join(&name)));
        if tool == "codex" {
            candidates.push(PathBuf::from("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"));
        }
    }
    if let Some(path) = std::env::var_os("PATH") {
        candidates.extend(std::env::split_paths(&path).map(|dir| dir.join(&name)));
    }
    candidates.into_iter().find(|p| p.is_file())
}

/// API keys live in the platform's secure store: Windows Credential Manager, or the Keychain on a Mac build.
const KEY_SERVICE: &str = "Videro";

fn key_account(provider: &str) -> Result<&'static str, String> {
    match provider {
        "anthropic" => Ok("anthropic-api-key"),
        "openAI" => Ok("openai-api-key"),
        _ => Err(format!("unknown_provider: {provider}")),
    }
}

fn api_key(provider: &str) -> Option<String> {
    let entry = keyring::Entry::new(KEY_SERVICE, key_account(provider).ok()?).ok()?;
    entry.get_password().ok().filter(|key| !key.trim().is_empty())
}

/// Saves or, with no key, removes a provider's API key. The key never comes back to the window.
#[tauri::command(async)]
pub fn agent_set_api_key(provider: String, key: Option<String>) -> Result<(), String> {
    let entry = keyring::Entry::new(KEY_SERVICE, key_account(&provider)?).map_err(|e| format!("keystore_unavailable: {e}"))?;
    match key.map(|k| k.trim().to_string()).filter(|k| !k.is_empty()) {
        Some(key) => entry.set_password(&key).map_err(|e| format!("keystore_unavailable: {e}")),
        None => match entry.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(e) => Err(format!("keystore_unavailable: {e}")),
        },
    }
}

/// Whether a subscription tool is installed and signed in: `claude auth status` and `codex login status` exit non-zero when signed out.
fn signed_in(tool: &str) -> bool {
    let status: &[&str] = if tool == "claude" { &["auth", "status"] } else { &["login", "status"] };
    cli_path(tool).is_some_and(|path| {
        quiet(&path).args(status).stdin(Stdio::null()).status().is_ok_and(|s| s.success())
    })
}

fn quiet(program: &std::path::Path) -> Command {
    let mut cmd = Command::new(program);
    cmd.stdout(Stdio::null()).stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000);
    }
    cmd
}

/// The last four characters of a stored key for the settings field's mask, or "" for a key too short to hint at.
fn key_hint(provider: &str) -> Option<String> {
    api_key(provider).map(|key| {
        let chars: Vec<char> = key.chars().collect();
        if chars.len() > 4 { chars[chars.len() - 4..].iter().collect() } else { String::new() }
    })
}

#[tauri::command(async)]
pub fn agent_status() -> Value {
    json!({
        "signedIn": {"claudeCode": signed_in("claude"), "codex": signed_in("codex")},
        "installed": {"claudeCode": cli_path("claude").is_some(), "codex": cli_path("codex").is_some()},
        "apiKeys": {"anthropic": key_hint("anthropic"), "openAI": key_hint("openAI")},
        "mcp": {"listening": MCP_LISTENING.load(Ordering::Relaxed), "port": mcp_port()},
    })
}

/// Opens a web page from the agent settings, such as a provider's API key console, in the default browser.
#[tauri::command]
pub fn agent_open_link(url: String) -> Result<(), String> {
    if !url.starts_with("https://") {
        return Err(format!("invalid_link: {url}"));
    }
    let mut cmd = if cfg!(windows) { Command::new("rundll32") } else { Command::new("open") };
    if cfg!(windows) {
        cmd.arg("url.dll,FileProtocolHandler");
    }
    cmd.arg(&url).spawn().map(drop).map_err(|e| format!("open_failed: {e}"))
}

/// The install or sign-in step a Connect button is running, so Cancel can stop it.
#[derive(Default)]
pub struct Connector(Mutex<Option<(String, u32)>>);

/// Connects a subscription as the Mac's Connect button does: installs Claude Code when it's missing, then signs in
/// through the tool's own browser flow. Resolves true once the tool's status says it is signed in.
#[tauri::command(async)]
pub fn agent_connect(app: AppHandle, connector: State<'_, Connector>, provider: String) -> Result<bool, String> {
    let (tool, login): (&str, &[&str]) = match provider.as_str() {
        "claudeCode" => ("claude", &["auth", "login", "--claudeai"]),
        "codex" => ("codex", &["login"]),
        _ => return Err(format!("unknown_provider: {provider}")),
    };
    if connector.0.lock().unwrap().is_some() {
        return Err("connect_busy".into());
    }
    let run = |step: &str, mut cmd: Command| -> Result<bool, String> {
        let child = cmd.spawn().map_err(|e| format!("{step}_failed: {e}"))?;
        *connector.0.lock().unwrap() = Some((step.to_string(), child.id()));
        let _ = app.emit("agent-connect", json!({"provider": provider, "state": step}));
        let mut child = child;
        let ok = child.wait().is_ok_and(|s| s.success());
        let cancelled = connector.0.lock().unwrap().take().is_none();
        if cancelled { Err("cancelled".into()) } else { Ok(ok) }
    };
    if cli_path(tool).is_none() {
        if tool != "claude" {
            return Err("install_failed: Codex isn't installed".into());
        }
        let install = if cfg!(windows) {
            let mut cmd = quiet(std::path::Path::new("powershell"));
            cmd.args(["-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", "irm https://claude.ai/install.ps1 | iex"]);
            cmd
        } else {
            let mut cmd = quiet(std::path::Path::new("/bin/bash"));
            cmd.args(["-c", "set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash"]);
            cmd
        };
        if !run("installing", install)? || cli_path(tool).is_none() {
            return Err("install_failed: Claude Code didn't install".into());
        }
    }
    let path = cli_path(tool).ok_or("install_failed")?;
    // `claude auth login` quits at once on a closed stdin; an open pipe keeps it waiting for the browser.
    let mut login_cmd = quiet(&path);
    login_cmd.args(login).stdin(Stdio::piped());
    run("signingIn", login_cmd)?;
    // The login command's exit code isn't proof; the tool's own status is.
    Ok(signed_in(tool))
}

/// Stops the install or sign-in a Connect button started.
#[tauri::command]
pub fn agent_connect_cancel(connector: State<'_, Connector>) {
    if let Some((_, pid)) = connector.0.lock().unwrap().take() {
        if cfg!(windows) {
            let _ = Command::new("taskkill").args(["/PID", &pid.to_string(), "/T", "/F"]).status();
        } else {
            let _ = Command::new("kill").arg(pid.to_string()).status();
        }
    }
}

/// An earlier message, as text, for a chat the CLI has no session for.
#[derive(Deserialize, Serialize)]
pub struct ChatMessage {
    role: String,
    text: String,
}

/// The models the panel offers come from VideroCore, through the engine.
fn model_info<R: Runtime>(app: &AppHandle<R>, model: &str) -> Result<Value, String> {
    let catalog = app.state::<engine::Engine>().request(json!({"command": "agentModels"}))?;
    catalog["agentModels"].as_array().and_then(|models| models.iter().find(|m| m["id"] == model).cloned())
        .ok_or(format!("unknown_model: {model}"))
}

/// Starts one chat turn; its events arrive as `agent-chat` events ending in `done`, `failed` or `stopped`.
/// Claude Code and Codex take `text`, `contextHint` and `history`; an API-key turn takes the whole conversation as `messages`.
#[tauri::command(async)]
pub fn agent_send(
    app: AppHandle,
    chats: State<'_, Chats>,
    conversation_id: String,
    model: String,
    effort: String,
    text: String,
    context_hint: Option<String>,
    history: Vec<ChatMessage>,
    messages: Vec<Value>,
    profile_instructions: Option<String>,
) -> Result<(), String> {
    let info = model_info(&app, &model)?;
    let provider = info["provider"].as_str().unwrap_or_default().to_string();
    if !info["efforts"].as_array().is_some_and(|e| e.iter().any(|v| v == effort.as_str())) {
        return Err(format!("unknown_effort: {effort}"));
    }
    let mcp_url = format!("http://127.0.0.1:{}/mcp", mcp_port());
    let needs_mcp = provider == "claudeCode" || provider == "codex";
    if needs_mcp && !MCP_LISTENING.load(Ordering::Relaxed) {
        return Err(format!("mcp_unavailable: port {} is in use by another app", mcp_port()));
    }
    if chats.running.lock().unwrap().is_some() {
        return Err("chat_busy".into());
    }
    let user_text = match &context_hint {
        Some(hint) if !hint.is_empty() => format!("{hint}\n\n{text}"),
        _ => text.clone(),
    };
    let (subcommand, request) = match provider.as_str() {
        "claudeCode" => {
            let claude = cli_path("claude").ok_or("claude_not_installed")?;
            let working = app.path().app_data_dir().map_err(|e| e.to_string())?.join("ClaudeCode");
            std::fs::create_dir_all(&working).map_err(|e| format!("folder_unavailable: {e}"))?;
            let resume = chats.sessions.lock().unwrap().get(&conversation_id).cloned();
            ("chat", json!({
                "claudePath": claude.to_string_lossy(), "workingDirectory": working.to_string_lossy(),
                "mcpURL": mcp_url, "modelAlias": info["claudeCodeAlias"], "effort": effort, "resumeId": resume,
                "history": history, "text": text, "contextHint": context_hint,
                "skillDirectories": skill_directories(&app),
            }))
        }
        "codex" => {
            let codex = cli_path("codex").ok_or("codex_not_installed")?;
            let working = app.path().app_data_dir().map_err(|e| e.to_string())?.join("Codex");
            std::fs::create_dir_all(&working).map_err(|e| format!("folder_unavailable: {e}"))?;
            let thread = chats.threads.lock().unwrap().get(&conversation_id).cloned();
            ("codex", json!({
                "codexPath": codex.to_string_lossy(), "workingDirectory": working.to_string_lossy(),
                "mcpURL": mcp_url, "model": model, "effort": effort, "threadId": thread,
                "history": history, "text": user_text, "skillDirectories": skill_directories(&app),
            }))
        }
        _ => {
            let key = api_key(&provider).ok_or(format!("missing_api_key: {provider}"))?;
            ("agent", json!({
                "model": model, "effort": effort, "apiKey": key,
                "endpoint": std::env::var("VIDERO_AGENT_ENDPOINT").ok(),
                "messages": messages, "skillDirectories": skill_directories(&app),
                "profileInstructions": profile_instructions,
            }))
        }
    };
    let mut running = chats.running.lock().unwrap();
    if running.is_some() {
        return Err("chat_busy".into());
    }
    let mut cmd = engine::command()?;
    let mut child = cmd
        .arg(subcommand)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
        .map_err(|e| format!("engine_unavailable: {e}"))?;
    let mut stdin = child.stdin.take().unwrap();
    writeln!(stdin, "{request}").map_err(|e| format!("engine_unavailable: {e}"))?;
    let stdout = child.stdout.take().unwrap();
    *running = Some(Running { engine: child, agent_pid: None });
    drop(running);

    std::thread::spawn(move || {
        let chats = app.state::<Chats>();
        let mut finished = false;
        // API-key turns ask for tool calls over the same pipe; CLI turns read nothing more.
        let mut stdin = (subcommand == "agent").then_some(stdin);
        for line in BufReader::new(stdout).lines().map_while(Result::ok) {
            let Ok(event) = serde_json::from_str::<Value>(&line) else { continue };
            match event["type"].as_str() {
                Some("started") => {
                    if let Some(running) = chats.running.lock().unwrap().as_mut() {
                        running.agent_pid = event["pid"].as_u64().map(|p| p as u32);
                    }
                    continue;
                }
                Some("toolCall") => {
                    let _ = app.emit("agent-chat", json!({"conversationId": conversation_id, "event": event}));
                    let arguments = serde_json::from_str::<Value>(event["arguments"].as_str().unwrap_or("{}")).unwrap_or_else(|_| json!({}));
                    let reply = call_tool(&app, event["name"].as_str().unwrap_or_default(), &arguments);
                    let line = json!({"text": reply.text, "isError": reply.is_error, "images": reply.images});
                    if let Some(pipe) = stdin.as_mut() {
                        if writeln!(pipe, "{line}").is_err() {
                            break;
                        }
                    }
                    continue;
                }
                Some("done") => {
                    finished = true;
                    if let Some(session) = event["sessionId"].as_str() {
                        let store = if subcommand == "codex" { &chats.threads } else { &chats.sessions };
                        store.lock().unwrap().insert(conversation_id.clone(), session.to_string());
                    }
                }
                // A session the tool no longer has shouldn't block the chat forever.
                Some("failed") => {
                    finished = true;
                    chats.sessions.lock().unwrap().remove(&conversation_id);
                    chats.threads.lock().unwrap().remove(&conversation_id);
                }
                _ => {}
            }
            let _ = app.emit("agent-chat", json!({"conversationId": conversation_id, "event": event}));
        }
        drop(stdin);
        if let Some(mut running) = chats.running.lock().unwrap().take() {
            let _ = running.engine.wait();
        }
        if !finished {
            let _ = app.emit("agent-chat", json!({"conversationId": conversation_id, "event": {"type": "stopped"}}));
        }
    });
    Ok(())
}

/// Stops the running turn, Claude Code or Codex included, so it makes no further edits.
#[tauri::command]
pub fn agent_cancel(chats: State<'_, Chats>) {
    let Some(running) = chats.running.lock().unwrap().as_mut().map(|r| (r.engine.id(), r.agent_pid)) else { return };
    let (engine_pid, agent_pid) = running;
    for pid in agent_pid.into_iter().chain([engine_pid]) {
        if cfg!(windows) {
            let _ = Command::new("taskkill").args(["/PID", &pid.to_string(), "/T", "/F"]).status();
        } else {
            let _ = Command::new("kill").arg(pid.to_string()).status();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn notifications_get_no_reply_and_unknown_methods_an_error() {
        let app = tauri::test::mock_app();
        assert!(handle(&json!({"jsonrpc": "2.0", "method": "notifications/initialized"}), app.handle()).is_none());
        let reply = handle(&json!({"jsonrpc": "2.0", "id": 7, "method": "resources/list"}), app.handle()).unwrap();
        assert_eq!(reply["error"]["code"], -32601);
        assert_eq!(reply["id"], 7);
    }

    #[test]
    fn initialize_echoes_the_protocol_and_offers_tools() {
        let app = tauri::test::mock_app();
        app.manage(engine::Engine::new(Box::new(|_| serde_json::json!({"error": "no host in this test"}))));
        let reply = handle(
            &json!({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}}),
            app.handle(),
        )
        .unwrap();
        assert_eq!(reply["result"]["protocolVersion"], "2025-03-26");
        assert!(reply["result"]["capabilities"]["tools"].is_object());
        assert_eq!(reply["result"]["serverInfo"]["name"], "videro");
    }

    #[test]
    fn tool_calls_without_an_open_project_are_refused() {
        let app = tauri::test::mock_app();
        app.manage(AgentView::default());
        let reply = call_tool(app.handle(), "get_timeline", &json!({}));
        assert!(reply.is_error && reply.text.contains("No project is open"));
    }
}
