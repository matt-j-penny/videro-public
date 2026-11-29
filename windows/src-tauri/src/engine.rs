use serde_json::Value;
use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::Mutex;

/// The VideroCore engine process; requests and responses are one JSON object per line.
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

#[derive(Default)]
pub struct Engine(Mutex<Option<Process>>);

pub fn engine_path() -> PathBuf {
    if let Some(path) = std::env::var_os("VIDERO_ENGINE_PATH") {
        return PathBuf::from(path);
    }
    let name = if cfg!(windows) { "videro-engine.exe" } else { "videro-engine" };
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../engine/.build/release").join(name)
}

fn spawn() -> Result<Process, String> {
    let path = engine_path();
    let mut cmd = Command::new(&path);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // CREATE_NO_WINDOW: no console window for the engine.
        cmd.creation_flags(0x0800_0000);
    }
    let mut child = cmd
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::inherit())
        .spawn()
        .map_err(|e| format!("engine_unavailable: cannot start {}: {e}", path.display()))?;
    let stdin = child.stdin.take().unwrap();
    let stdout = BufReader::new(child.stdout.take().unwrap());
    Ok(Process { child, stdin, stdout, next_id: 1 })
}

impl Engine {
    pub fn request(&self, mut request: Value) -> Result<Value, String> {
        let mut slot = self.0.lock().unwrap();
        if slot.is_none() {
            *slot = Some(spawn()?);
        }
        let process = slot.as_mut().unwrap();
        let id = process.next_id;
        process.next_id += 1;
        request["id"] = Value::from(id);
        let mut line = request.to_string();
        line.push('\n');
        let mut reply = String::new();
        let io = process
            .stdin
            .write_all(line.as_bytes())
            .and_then(|_| process.stdin.flush())
            .and_then(|_| process.stdout.read_line(&mut reply));
        match io {
            Ok(n) if n > 0 => {}
            result => {
                *slot = None;
                return Err(format!("engine_unavailable: engine stopped ({result:?})"));
            }
        }
        let response: Value = serde_json::from_str(&reply).map_err(|e| format!("engine_protocol: {e}"))?;
        if response["id"] != Value::from(id) {
            *slot = None;
            return Err("engine_protocol: response id mismatch".into());
        }
        Ok(response)
    }
}
