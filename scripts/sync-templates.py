#!/usr/bin/env python3
"""Sync HyperFrames motion templates into Resources/Templates and render their thumbnails.

Usage:
  scripts/sync-templates.py templates <path to hyperframes/templates>
  scripts/sync-templates.py registry <path to hyperframes/registry>

Each mode replaces only its own catalog entries; registry items live under Templates/registry.
"""
import concurrent.futures
import functools
import http.server
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import urllib.parse
import urllib.request
from pathlib import Path

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
THUMBNAIL_WIDTH = 480
THUMBNAIL_WORKERS = 6
ROOT = Path(__file__).resolve().parent.parent / "Sources/Videro/Resources/Templates"
REGISTRY = "registry"
HYPERFRAMES_CORE = "0.9.106"
RUNTIME = ROOT / REGISTRY / "vendor/hyperframe.runtime.iife.js"
SHARED = ["assets", "vendor", "js-video-editor/assets", "js-video-editor/hf-anim.js"]
IGNORED = shutil.ignore_patterns(".DS_Store", "*.py")
# Classic scripts only: ES modules resolve sibling imports on the CDN, so they stay remote.
CDN_SCRIPT = re.compile(
    r'(<script\b(?![^>]*\btype="module")[^>]*\bsrc=")(https://(?:cdn\.jsdelivr\.net|cdnjs\.cloudflare\.com)/[^"]+)"'
)
BUNDLE = """import { bundleToSingleHtml } from "@hyperframes/core/compiler";
import { readFileSync, writeFileSync } from "node:fs";
for (const job of JSON.parse(readFileSync(process.argv[2], "utf8"))) {
  const html = await bundleToSingleHtml(job.dir, {
    entryFile: job.entry, runtime: "placeholder", inlineAssets: false, staticGuard: false,
  });
  writeFileSync(job.out, html);
}
"""
POSTER = """<!doctype html><body style="margin:0;overflow:hidden">
<iframe style="border:0"></iframe>
<script>
const params = new URLSearchParams(location.search);
const frame = document.querySelector("iframe");
frame.style.width = params.get("w") + "px";
frame.style.height = params.get("h") + "px";
frame.src = params.get("src");
// Keeps re-seeking: the templates' autoplay hook and the HyperFrames runtime both reset playback after load.
setInterval(() => {
  const page = frame.contentWindow;
  // The runtime also shows and hides clips by its own clock.
  if (page.__player) return page.__player.seek(page.__player.getDuration() * 0.6);
  const timelines = Object.values(page.__timelines || {});
  // Sub-composition timelines are nested in their host's and follow it.
  timelines.filter((t) => !timelines.includes(t.parent)).forEach((t) => t.pause().progress(0.6));
}, 100);
</script>"""
# A page whose body is one <template> is a sub-composition: it renders nothing until mounted.
BARE_SUB_COMPOSITION = re.compile(r"(<body[^>]*>\s*)<template[^>]*>(.*)</template>(?=\s*</body>)", re.S)


def is_registry(template: dict) -> bool:
    return template["path"].startswith(REGISTRY + "/")


def catalog() -> list:
    path = ROOT / "catalog.json"
    return json.loads(path.read_text()) if path.exists() else []


def write_catalog(templates: list) -> None:
    ids = [template["id"] for template in templates]
    assert len(ids) == len(set(ids)), "duplicate template ids"
    (ROOT / "catalog.json").write_text(json.dumps(templates, indent=1, ensure_ascii=False))


def sync_templates(source: Path) -> None:
    index = json.loads((source / "templates.json").read_text())
    templates = index["templates"] + index["mg-templates"]
    for template in templates:
        template["path"] = template["path"].removeprefix("templates/")
    kept = [template for template in catalog() if is_registry(template)]
    kept_ids = {template["id"] for template in kept}

    for child in ROOT.iterdir():
        if child.name not in (REGISTRY, "thumbnails"):
            shutil.rmtree(child) if child.is_dir() else child.unlink()
    for thumbnail in (ROOT / "thumbnails").glob("*.jpg"):
        if thumbnail.stem not in kept_ids:
            thumbnail.unlink()
    for path in SHARED:
        if (source / path).is_dir():
            shutil.copytree(source / path, ROOT / path, ignore=IGNORED)
        else:
            (ROOT / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source / path, ROOT / path)
    for template in templates:
        (ROOT / template["path"]).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source / template["path"], ROOT / template["path"])
    write_catalog(templates + kept)

    render_thumbnails(templates)


def sync_registry(source: Path) -> None:
    others = []
    for template in catalog():
        if is_registry(template):
            (ROOT / "thumbnails" / f"{template['id']}.jpg").unlink(missing_ok=True)
        else:
            others.append(template)
    shutil.rmtree(ROOT / REGISTRY, ignore_errors=True)

    entries, jobs = [], []
    for kind in ("blocks", "components"):
        for item_file in sorted((source / kind).glob("*/registry-item.json")):
            item = json.loads(item_file.read_text())
            folder = ROOT / REGISTRY / kind / item["name"]
            shutil.copytree(item_file.parent, folder, ignore=IGNORED)
            fetch_assets(item, folder)
            if kind == "blocks":
                entry = next(f["path"] for f in item["files"] if f["type"] == "hyperframes:composition")
                html = (folder / entry).read_text()
                width, height = item["dimensions"]["width"], item["dimensions"]["height"]
            else:
                entry = "demo.html"
                html = (folder / entry).read_text()
                viewport = re.search(r'name="viewport" content="width=(\d+), height=(\d+)"', html)
                # ponytail: a few responsive demos declare no size and fill whatever frame they get
                width, height = map(int, viewport.groups()) if viewport else (1920, 1080)
            standalone = BARE_SUB_COMPOSITION.sub(r"\1\2", html, count=1)
            if standalone != html:
                entry = "index.html"
                (folder / entry).write_text(standalone)
            if "data-composition-src" in html:
                jobs.append({"dir": str(folder), "entry": entry, "out": str(folder / "index.html")})
                entry = "index.html"
            entries.append({
                "id": item["name"],
                "name": item["title"],
                "path": str((folder / entry).relative_to(ROOT)),
                "description": item["description"],
                "tags": item.get("tags", []),
                "technical": {"framework": "HyperFrames", "width": width, "height": height},
            })

    bundle(jobs)
    for entry in entries:
        page = ROOT / entry["path"]
        html = page.read_text().replace(
            'data-hyperframes-preview-runtime="1" src=""',
            f'data-hyperframes-preview-runtime="1" src="{os.path.relpath(RUNTIME, page.parent)}"',
        )
        html = CDN_SCRIPT.sub(lambda m: f'{m[1]}{os.path.relpath(vendor(m[2]), page.parent)}"', html)
        page.write_text(html)
    write_catalog(others + entries)

    render_thumbnails(entries)


def fetch_assets(item: dict, folder: Path) -> None:
    """Large registry assets ship as a url in registry-item.json instead of a file in the item folder."""
    for file in item["files"]:
        path = folder / file["path"]
        if "url" in file and not path.exists():
            path.parent.mkdir(parents=True, exist_ok=True)
            with urllib.request.urlopen(file["url"]) as response:
                path.write_bytes(response.read())


def bundle(jobs: list) -> None:
    """Inline sub-compositions so hosts play standalone from file://, against the vendored runtime."""
    with tempfile.TemporaryDirectory() as tool:
        subprocess.run(
            ["npm", "install", "--silent", "--prefix", tool, f"@hyperframes/core@{HYPERFRAMES_CORE}"], check=True
        )
        (Path(tool) / "bundle.mjs").write_text(BUNDLE)
        (Path(tool) / "jobs.json").write_text(json.dumps(jobs))
        subprocess.run(["node", f"{tool}/bundle.mjs", f"{tool}/jobs.json"], check=True)
        RUNTIME.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(Path(tool, "node_modules/@hyperframes/core/dist/hyperframe.runtime.iife.js"), RUNTIME)


def vendor(url: str) -> Path:
    parsed = urllib.parse.urlparse(url)
    path = ROOT / REGISTRY / "vendor" / parsed.netloc / parsed.path.lstrip("/")
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        with urllib.request.urlopen(url) as response:
            path.write_bytes(response.read())
    return path


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass


def render_thumbnails(templates: list) -> None:
    handler = functools.partial(QuietHandler, directory=ROOT)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    (ROOT / "thumbnails").mkdir(exist_ok=True)
    poster = ROOT / "poster.html"
    poster.write_text(POSTER)
    try:
        with tempfile.TemporaryDirectory() as scratch, \
                concurrent.futures.ThreadPoolExecutor(THUMBNAIL_WORKERS) as pool:
            render = functools.partial(render_thumbnail, server.server_port, Path(scratch))
            list(pool.map(render, templates))
    finally:
        poster.unlink()
        server.shutdown()


def render_thumbnail(port: int, scratch: Path, template: dict) -> None:
    size = template["technical"]
    query = urllib.parse.urlencode({"src": template["path"], "w": size["width"], "h": size["height"]})
    shot = scratch / f"{template['id']}.png"
    subprocess.run(
        [CHROME, "--headless", "--hide-scrollbars", "--autoplay-policy=no-user-gesture-required",
         f"--user-data-dir={scratch / template['id']}", f"--window-size={size['width']},{size['height']}",
         "--virtual-time-budget=5000", f"--screenshot={shot}",
         f"http://127.0.0.1:{port}/poster.html?{query}"],
        check=True, capture_output=True)
    subprocess.run(
        ["sips", "-s", "format", "jpeg", "-s", "formatOptions", "70",
         "--resampleWidth", str(THUMBNAIL_WIDTH), str(shot),
         "--out", str(ROOT / "thumbnails" / f"{template['id']}.jpg")],
        check=True, capture_output=True)
    print(template["id"])


ROOT.mkdir(parents=True, exist_ok=True)
{"templates": sync_templates, "registry": sync_registry}[sys.argv[1]](Path(sys.argv[2]).resolve())
