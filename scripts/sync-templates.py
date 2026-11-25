#!/usr/bin/env python3
"""Copy a HyperFrames template library into Resources/Templates and render its thumbnails.

Usage: scripts/sync-templates.py <path to hyperframes/templates>
"""
import functools
import http.server
import json
import shutil
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
THUMBNAIL_WIDTH = 480
SHARED = ["assets", "vendor", "js-video-editor/assets", "js-video-editor/hf-anim.js"]
IGNORED = shutil.ignore_patterns(".DS_Store", "*.py")
POSTER = """<!doctype html><body style="margin:0;overflow:hidden">
<iframe src="{src}" style="border:0;width:{w}px;height:{h}px"></iframe>
<script>
const frame = document.querySelector("iframe");
// Runs after the templates' own in-iframe autoplay hook, which would restart the timeline.
setTimeout(function seek() {{
  const timelines = Object.values(frame.contentWindow.__timelines || {{}});
  if (!timelines.length) return setTimeout(seek, 100);
  timelines.forEach((t) => t.pause().progress(0.6));
}}, 1000);
</script>"""


def main() -> None:
    source = Path(sys.argv[1]).resolve()
    destination = Path(__file__).resolve().parent.parent / "Sources/Videro/Resources/Templates"
    index = json.loads((source / "templates.json").read_text())
    templates = index["templates"] + index["mg-templates"]
    for template in templates:
        template["path"] = template["path"].removeprefix("templates/")

    shutil.rmtree(destination, ignore_errors=True)
    for path in SHARED:
        if (source / path).is_dir():
            shutil.copytree(source / path, destination / path, ignore=IGNORED)
        else:
            (destination / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source / path, destination / path)
    for template in templates:
        (destination / template["path"]).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source / template["path"], destination / template["path"])
    (destination / "catalog.json").write_text(json.dumps(templates, indent=1, ensure_ascii=False))

    render_thumbnails(destination, templates)


def render_thumbnails(root: Path, templates: list) -> None:
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=root)
    handler.log_message = lambda *_: None
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    thumbnails = root / "thumbnails"
    thumbnails.mkdir()
    poster = root / "poster.html"
    with tempfile.TemporaryDirectory() as scratch:
        for template in templates:
            size = template["technical"]
            poster.write_text(POSTER.format(src=template["path"], w=size["width"], h=size["height"]))
            shot = Path(scratch) / "shot.png"
            subprocess.run(
                [CHROME, "--headless", "--hide-scrollbars", "--autoplay-policy=no-user-gesture-required",
                 f"--user-data-dir={scratch}/chrome", f"--window-size={size['width']},{size['height']}",
                 "--virtual-time-budget=5000", f"--screenshot={shot}",
                 f"http://127.0.0.1:{server.server_port}/poster.html"],
                check=True, capture_output=True)
            subprocess.run(
                ["sips", "-s", "format", "jpeg", "-s", "formatOptions", "70",
                 "--resampleWidth", str(THUMBNAIL_WIDTH), str(shot),
                 "--out", str(thumbnails / f"{template['id']}.jpg")],
                check=True, capture_output=True)
            print(template["id"])
    poster.unlink()
    server.shutdown()


main()
