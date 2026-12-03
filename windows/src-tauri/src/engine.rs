use serde_json::Value;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::Mutex;

/// The VideroCore engine process; requests and responses are one JSON object per line. While handling a
/// request the engine may write callback lines (`{"callback": …}`), each answered with one line before it goes on.
struct Process {
    child: Child,
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    next_id: i64,
}

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// Answers the engine's callbacks, such as measureText.
pub type Host = Box<dyn Fn(&Value) -> Value + Send + Sync>;

pub struct Engine {
    process: Mutex<Option<Process>>,
    host: Host,
}

/// The engine's file name; `bundle.externalBin` installs it beside the app's executable in every build.
const ENGINE_NAME: &str = "videro-engine";

fn sidecar_beside(exe: &Path) -> PathBuf {
    exe.with_file_name(format!("{ENGINE_NAME}{}", std::env::consts::EXE_SUFFIX))
}

/// A command that runs the engine sidecar without a console window.
pub fn command() -> Result<Command, String> {
    let exe = tauri::utils::platform::current_exe().map_err(|e| format!("engine_unavailable: {e}"))?;
    #[cfg_attr(not(windows), allow(unused_mut))]
    let mut cmd = Command::new(sidecar_beside(&exe));
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // CREATE_NO_WINDOW: no console window for the engine.
        cmd.creation_flags(0x0800_0000);
    }
    Ok(cmd)
}

fn spawn() -> Result<Process, String> {
    let mut cmd = command()?;
    let mut child = cmd
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
        .map_err(|e| format!("engine_unavailable: cannot start {}: {e}", cmd.get_program().to_string_lossy()))?;
    let stdin = child.stdin.take().unwrap();
    let stdout = BufReader::new(child.stdout.take().unwrap());
    Ok(Process { child, stdin, stdout, next_id: 1 })
}

impl Engine {
    pub fn new(host: Host) -> Self {
        Engine { process: Mutex::new(None), host }
    }

    pub fn request(&self, mut request: Value) -> Result<Value, String> {
        let mut slot = self.process.lock().unwrap();
        if slot.is_none() {
            *slot = Some(spawn()?);
        }
        let process = slot.as_mut().unwrap();
        let id = process.next_id;
        process.next_id += 1;
        request["id"] = Value::from(id);
        let result = exchange(&mut process.stdin, &mut process.stdout, &request, &self.host);
        if result.is_err() {
            *slot = None;
        }
        result
    }
}

/// Sends one request and answers callbacks until the response with its id arrives.
fn exchange(stdin: &mut impl Write, stdout: &mut impl BufRead, request: &Value, host: &Host) -> Result<Value, String> {
    let mut send = |value: &Value| -> std::io::Result<()> {
        let mut line = value.to_string();
        line.push('\n');
        stdin.write_all(line.as_bytes())?;
        stdin.flush()
    };
    send(request).map_err(|e| format!("engine_unavailable: engine stopped ({e})"))?;
    loop {
        let mut reply = String::new();
        match stdout.read_line(&mut reply) {
            Ok(n) if n > 0 => {}
            result => return Err(format!("engine_unavailable: engine stopped ({result:?})")),
        }
        let message: Value = serde_json::from_str(&reply).map_err(|e| format!("engine_protocol: {e}"))?;
        if message.get("callback").is_some() {
            send(&host(&message)).map_err(|e| format!("engine_unavailable: engine stopped ({e})"))?;
            continue;
        }
        if message["id"] != request["id"] {
            return Err("engine_protocol: response id mismatch".into());
        }
        return Ok(message);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::io::Cursor;

    fn echo_host() -> Host {
        Box::new(|callback| json!({"width": callback["text"].as_str().unwrap_or("").len(), "height": 1}))
    }

    #[test]
    fn callbacks_are_answered_in_order_until_the_response_arrives() {
        let engine_output = concat!(
            r#"{"callback":"measureText","id":4,"text":"ab"}"#, "\n",
            r#"{"callback":"measureText","id":4,"text":"abcd"}"#, "\n",
            r#"{"id":4,"ok":true}"#, "\n",
        );
        let mut written = Vec::new();
        let response = exchange(&mut written, &mut Cursor::new(engine_output), &json!({"id": 4, "command": "callTool"}), &echo_host()).unwrap();
        assert_eq!(response, json!({"id": 4, "ok": true}));
        let lines: Vec<Value> = String::from_utf8(written).unwrap().lines().map(|l| serde_json::from_str(l).unwrap()).collect();
        assert_eq!(lines, vec![
            json!({"id": 4, "command": "callTool"}),
            json!({"width": 2, "height": 1}),
            json!({"width": 4, "height": 1}),
        ]);
    }

    #[test]
    fn a_stopped_engine_or_a_stray_response_is_an_error() {
        let request = json!({"id": 1, "command": "callTool"});
        let stopped = exchange(&mut Vec::new(), &mut Cursor::new(r#"{"callback":"measureText"}"#.to_owned() + "\n"), &request, &echo_host());
        assert!(stopped.unwrap_err().starts_with("engine_unavailable"));
        let stray = exchange(&mut Vec::new(), &mut Cursor::new("{\"id\":2}\n"), &request, &echo_host());
        assert_eq!(stray.unwrap_err(), "engine_protocol: response id mismatch");
    }

    #[test]
    fn the_engine_is_the_sidecar_beside_the_executable() {
        let exe = Path::new("Videro").join("videro.exe");
        let expected = format!("videro-engine{}", std::env::consts::EXE_SUFFIX);
        assert_eq!(sidecar_beside(&exe), Path::new("Videro").join(expected));
    }

    #[test]
    fn the_bundle_installs_the_engine_under_the_name_the_app_runs() {
        let config: Value = serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
        let bins = config["bundle"]["externalBin"].as_array().unwrap();
        assert!(bins.iter().any(|bin| Path::new(bin.as_str().unwrap()).file_name().unwrap() == ENGINE_NAME));
    }
}
