#!/bin/bash
# scripts/dev.sh — build the debug bundle, launch it, and stream its OSLog.
# Usage: scripts/dev.sh [--speech] [--telemetry] [--all] [--no-stream]

set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

stream=true
bundle_args=(debug --fast)
for arg in "$@"; do
    case "$arg" in
        --no-stream) stream=false ;;
        *) bundle_args+=("$arg") ;;
    esac
done

"$ROOT/scripts/bundle.sh" "${bundle_args[@]}"

if ! $stream; then
    open "$ROOT/.build/Vidiot.app"
    exit 0
fi

echo "Streaming OSLog (subsystem=com.vidiot.app). Ctrl-C to quit app and stop." >&2
echo >&2

cleanup() {
    pid=$(pgrep -f "Vidiot.app/Contents/MacOS/PalmierPro" | head -1 || true)
    if [ -n "$pid" ]; then
        osascript -e 'quit app "Vidiot"' 2>/dev/null || kill "$pid" 2>/dev/null || true
    fi
}
trap cleanup INT TERM EXIT

( sleep 0.5 && open "$ROOT/.build/Vidiot.app" ) &
log stream \
    --predicate 'subsystem == "com.vidiot.app"' \
    --level info \
    --style compact
