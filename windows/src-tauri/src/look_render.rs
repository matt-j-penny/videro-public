use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{mpsc, Mutex};
use std::time::Duration;
use tauri::{AppHandle, Emitter, Runtime, State};

const RENDER_TIMEOUT: Duration = Duration::from_secs(30);

/// Engine `renderLook` callbacks, answered by the editor window's compositor: the request goes out as a
/// `render-look` event and the window's `render_look_reply` comes back to the waiting engine thread.
#[derive(Default)]
pub struct LookRenders {
    next: AtomicU64,
    waiting: Mutex<HashMap<u64, mpsc::Sender<Value>>>,
}

impl LookRenders {
    pub fn answer<R: Runtime>(&self, app: &AppHandle<R>, callback: &Value) -> Value {
        let token = self.next.fetch_add(1, Ordering::Relaxed);
        let rx = self.register(token);
        let mut request = callback.clone();
        request["token"] = token.into();
        let reply = match app.emit("render-look", &request) {
            Err(e) => json!({"error": e.to_string()}),
            Ok(()) => rx
                .recv_timeout(RENDER_TIMEOUT)
                .unwrap_or_else(|_| json!({"error": "the editor window didn't render the frame in time"})),
        };
        self.waiting.lock().unwrap().remove(&token);
        reply
    }

    fn register(&self, token: u64) -> mpsc::Receiver<Value> {
        let (tx, rx) = mpsc::channel();
        self.waiting.lock().unwrap().insert(token, tx);
        rx
    }

    fn reply(&self, token: u64, reply: Value) {
        if let Some(tx) = self.waiting.lock().unwrap().remove(&token) {
            let _ = tx.send(reply);
        }
    }
}

#[tauri::command]
pub fn render_look_reply(renders: State<'_, LookRenders>, token: u64, reply: Value) {
    renders.reply(token, reply);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_reply_reaches_only_its_waiting_request() {
        let renders = LookRenders::default();
        let first = renders.register(1);
        let second = renders.register(2);
        renders.reply(2, json!({"jpeg": "b"}));
        renders.reply(7, json!({"jpeg": "stray"}));
        assert_eq!(second.try_recv().unwrap(), json!({"jpeg": "b"}));
        assert!(first.try_recv().is_err());
    }
}
