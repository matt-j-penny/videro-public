use percent_encoding::percent_decode_str;
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Component, Path, PathBuf};
use tauri::http::{header, Request, Response, StatusCode};
use tauri::{AppHandle, Manager, Runtime};

/// The URI scheme that serves the bundled templates to the webview, so a page's relative URLs resolve beside it.
pub const SCHEME: &str = "templates";

/// Templates register paused GSAP timelines on window.__timelines; previews replay them on a loop, as the Mac does.
const AUTOPLAY: &str = r#"<script>(function () {
  function play() {
    var timelines = window.__timelines || {}, ids = Object.keys(timelines);
    if (!ids.length) { setTimeout(play, 150); return; }
    ids.forEach(function (id) {
      var timeline = timelines[id];
      timeline.eventCallback("onComplete", function () {
        setTimeout(function () { timeline.restart(); }, 1200);
      });
      timeline.restart();
    });
  }
  play();
  document.querySelectorAll("video").forEach(function (video) {
    video.muted = true; video.loop = true; video.play();
  });
})();</script>"#;

#[derive(Deserialize)]
struct CatalogEntry {
    id: String,
    name: String,
    path: String,
    description: String,
    technical: Technical,
}

#[derive(Deserialize)]
struct Technical {
    width: u32,
    height: u32,
}

/// One catalog template as the Templates tab shows it.
#[derive(Serialize, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Template {
    pub id: String,
    pub name: String,
    /// The page under the templates root, with `/` separators, as the scheme serves it.
    pub path: String,
    /// The page on disk, for the agent to read.
    pub html_path: String,
    pub description: String,
    pub width: u32,
    pub height: u32,
}

/// The bundled Templates folder: a Tauri resource, copied beside the executable in development builds.
pub fn root<R: Runtime>(app: &AppHandle<R>) -> Result<PathBuf, String> {
    app.path().resource_dir().map(|dir| dir.join("Templates")).map_err(|e| format!("templates_unavailable: {e}"))
}

/// catalog.json's templates whose pages exist under `root`.
pub fn catalog(root: &Path) -> Result<Vec<Template>, String> {
    let data = std::fs::read(root.join("catalog.json")).map_err(|e| format!("templates_unavailable: {e}"))?;
    let entries: Vec<CatalogEntry> = serde_json::from_slice(&data).map_err(|e| format!("templates_unreadable: {e}"))?;
    Ok(entries
        .into_iter()
        .filter_map(|entry| {
            let page = resolve(root, &entry.path).filter(|page| page.is_file());
            let Some(page) = page.filter(|_| entry.technical.width > 0 && entry.technical.height > 0) else {
                eprintln!("templates: skipping {} (missing page or size)", entry.id);
                return None;
            };
            Some(Template {
                html_path: page.to_string_lossy().into_owned(),
                id: entry.id,
                name: entry.name,
                path: entry.path,
                description: entry.description,
                width: entry.technical.width,
                height: entry.technical.height,
            })
        })
        .collect())
}

/// The file `relative` names under `root`, or None when it would leave the root, symlinks included.
pub fn resolve(root: &Path, relative: &str) -> Option<PathBuf> {
    let relative = Path::new(relative);
    if relative.as_os_str().is_empty() || !relative.components().all(|c| matches!(c, Component::Normal(_))) {
        return None;
    }
    let root = root.canonicalize().ok()?;
    let file = root.join(relative).canonicalize().ok()?;
    file.starts_with(&root).then_some(file)
}

/// Answers one request of the templates scheme; `?autoplay` on a page starts its timelines.
pub fn respond(root: &Path, request: &Request<Vec<u8>>) -> Response<Vec<u8>> {
    let path = percent_decode_str(request.uri().path().trim_start_matches('/')).decode_utf8_lossy().into_owned();
    let Some(file) = resolve(root, &path).filter(|file| file.is_file()) else {
        return status(StatusCode::NOT_FOUND);
    };
    let content_type = content_type(&file);
    let autoplay = request.uri().query().is_some_and(|q| q.split('&').any(|p| p == "autoplay"));
    if content_type == "text/html" && autoplay {
        return match std::fs::read_to_string(&file) {
            Ok(html) => ok(content_type, with_autoplay(&html).into_bytes()),
            Err(_) => status(StatusCode::INTERNAL_SERVER_ERROR),
        };
    }
    let range = request.headers().get(header::RANGE).and_then(|v| v.to_str().ok()).map(str::to_owned);
    match read(&file, range.as_deref()) {
        Ok((bytes, None)) => ok(content_type, bytes),
        Ok((bytes, Some((start, end, total)))) => Response::builder()
            .status(StatusCode::PARTIAL_CONTENT)
            .header(header::CONTENT_TYPE, content_type)
            .header(header::CONTENT_RANGE, format!("bytes {start}-{end}/{total}"))
            .header(header::ACCEPT_RANGES, "bytes")
            .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
            .body(bytes)
            .unwrap(),
        Err(code) => status(code),
    }
}

fn with_autoplay(html: &str) -> String {
    match html.to_ascii_lowercase().rfind("</body>") {
        Some(index) => format!("{}{AUTOPLAY}{}", &html[..index], &html[index..]),
        None => format!("{html}{AUTOPLAY}"),
    }
}

/// The whole file, or the byte range a `Range: bytes=…` header asks for with its first, last and total length.
fn read(file: &Path, range: Option<&str>) -> Result<(Vec<u8>, Option<(u64, u64, u64)>), StatusCode> {
    let mut handle = File::open(file).map_err(|_| StatusCode::NOT_FOUND)?;
    let total = handle.metadata().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?.len();
    let Some(spec) = range.and_then(|r| r.strip_prefix("bytes=")) else {
        let mut bytes = Vec::with_capacity(total as usize);
        handle.read_to_end(&mut bytes).map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
        return Ok((bytes, None));
    };
    let (first, last) = spec.split_once('-').ok_or(StatusCode::RANGE_NOT_SATISFIABLE)?;
    let (start, end) = match (first.trim().parse::<u64>().ok(), last.trim().parse::<u64>().ok()) {
        (Some(start), Some(end)) => (start, end.min(total.saturating_sub(1))),
        (Some(start), None) if last.trim().is_empty() => (start, total.saturating_sub(1)),
        (None, Some(suffix)) if first.trim().is_empty() && suffix > 0 => (total.saturating_sub(suffix), total.saturating_sub(1)),
        _ => return Err(StatusCode::RANGE_NOT_SATISFIABLE),
    };
    if total == 0 || start > end || start >= total {
        return Err(StatusCode::RANGE_NOT_SATISFIABLE);
    }
    let mut bytes = vec![0; (end - start + 1) as usize];
    handle.seek(SeekFrom::Start(start)).and_then(|_| handle.read_exact(&mut bytes)).map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    Ok((bytes, Some((start, end, total))))
}

fn content_type(file: &Path) -> &'static str {
    let ext = file.extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase();
    match ext.as_str() {
        "html" | "htm" => "text/html",
        "css" => "text/css",
        "js" | "mjs" => "text/javascript",
        "json" => "application/json",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "webp" => "image/webp",
        "gif" => "image/gif",
        "mp4" | "m4v" => "video/mp4",
        "mov" => "video/quicktime",
        "webm" => "video/webm",
        "m4a" => "audio/mp4",
        "mp3" => "audio/mpeg",
        "wav" => "audio/wav",
        "woff" => "font/woff",
        "woff2" => "font/woff2",
        "ttf" => "font/ttf",
        "otf" => "font/otf",
        "md" | "txt" => "text/plain",
        _ => "application/octet-stream",
    }
}

fn ok(content_type: &str, body: Vec<u8>) -> Response<Vec<u8>> {
    Response::builder()
        .header(header::CONTENT_TYPE, content_type)
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*")
        .body(body)
        .unwrap()
}

fn status(code: StatusCode) -> Response<Vec<u8>> {
    Response::builder().status(code).body(Vec::new()).unwrap()
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Fixture(PathBuf);

    impl Fixture {
        fn new() -> Self {
            let dir = std::env::temp_dir().join(format!("videro-templates-{}-{}", std::process::id(), rand_suffix()));
            std::fs::create_dir_all(dir.join("Templates/registry/card")).unwrap();
            std::fs::write(dir.join("Templates/lower.html"), "<html><body><p>Lower</p></body></html>").unwrap();
            std::fs::write(dir.join("Templates/registry/card/index.html"), "<p>Card</p>").unwrap();
            std::fs::write(dir.join("secret.txt"), "outside").unwrap();
            std::fs::write(dir.join("Templates/clip.mp4"), (0u8..100).collect::<Vec<u8>>()).unwrap();
            std::fs::write(
                dir.join("Templates/catalog.json"),
                r#"[{"id":"lower","name":"Lower","path":"lower.html","description":"A lower third","technical":{"width":1920,"height":1080},"bestFor":[]},
                    {"id":"card","name":"Card","path":"registry/card/index.html","description":"A card","technical":{"width":1080,"height":1920}},
                    {"id":"gone","name":"Gone","path":"gone.html","description":"","technical":{"width":1920,"height":1080}},
                    {"id":"escape","name":"Escape","path":"../secret.txt","description":"","technical":{"width":1920,"height":1080}}]"#,
            )
            .unwrap();
            Fixture(dir)
        }

        fn root(&self) -> PathBuf {
            self.0.join("Templates")
        }

        fn get(&self, uri: &str, range: Option<&str>) -> Response<Vec<u8>> {
            let mut request = Request::builder().uri(uri);
            if let Some(range) = range {
                request = request.header(header::RANGE, range);
            }
            respond(&self.root(), &request.body(Vec::new()).unwrap())
        }
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn rand_suffix() -> u128 {
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
    }

    #[test]
    fn catalog_lists_templates_whose_pages_exist_inside_the_root() {
        let fixture = Fixture::new();
        let templates = catalog(&fixture.root()).unwrap();
        assert_eq!(templates.iter().map(|t| t.id.as_str()).collect::<Vec<_>>(), ["lower", "card"]);
        let card = &templates[1];
        assert_eq!((card.width, card.height, card.path.as_str()), (1080, 1920, "registry/card/index.html"));
        assert_eq!(PathBuf::from(&card.html_path), fixture.root().canonicalize().unwrap().join("registry/card/index.html"));
    }

    #[test]
    fn pages_and_their_neighbours_are_served_but_nothing_outside_the_root() {
        let fixture = Fixture::new();
        let page = fixture.get("templates://localhost/registry/card/index.html", None);
        assert_eq!((page.status(), page.body().as_slice()), (StatusCode::OK, b"<p>Card</p>".as_slice()));
        assert_eq!(page.headers()[header::CONTENT_TYPE], "text/html");
        for escape in ["../secret.txt", "%2E%2E/secret.txt", "registry/../../secret.txt", "%2Fetc%2Fpasswd", ""] {
            assert_eq!(fixture.get(&format!("templates://localhost/{escape}"), None).status(), StatusCode::NOT_FOUND, "{escape}");
        }
        assert_eq!(fixture.get("http://templates.localhost/lower.html", None).status(), StatusCode::OK);
    }

    #[test]
    fn autoplay_injects_the_timeline_player_before_the_body_closes() {
        let fixture = Fixture::new();
        let body = String::from_utf8(fixture.get("templates://localhost/lower.html?autoplay", None).into_body()).unwrap();
        assert!(body.starts_with("<html><body><p>Lower</p><script>") && body.ends_with("</script></body></html>"));
        let plain = String::from_utf8(fixture.get("templates://localhost/lower.html", None).into_body()).unwrap();
        assert!(!plain.contains("__timelines"));
    }

    #[test]
    fn ranges_return_partial_content_for_media() {
        let fixture = Fixture::new();
        let part = fixture.get("templates://localhost/clip.mp4", Some("bytes=10-19"));
        assert_eq!(part.status(), StatusCode::PARTIAL_CONTENT);
        assert_eq!(part.headers()[header::CONTENT_RANGE], "bytes 10-19/100");
        assert_eq!(part.body().as_slice(), (10u8..20).collect::<Vec<_>>().as_slice());
        let tail = fixture.get("templates://localhost/clip.mp4", Some("bytes=-5"));
        assert_eq!(tail.body().as_slice(), [95, 96, 97, 98, 99]);
        assert_eq!(fixture.get("templates://localhost/clip.mp4", Some("bytes=200-")).status(), StatusCode::RANGE_NOT_SATISFIABLE);
        assert_eq!(fixture.get("templates://localhost/clip.mp4", None).body().len(), 100);
    }
}
