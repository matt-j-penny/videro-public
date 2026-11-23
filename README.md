# Vidiot

An AI-native video editor for Mac. You and your agent edit and generate video together inside the timeline.

Requires macOS 26 (Tahoe) on Apple Silicon.

## Download

Get the latest build from the [releases page](https://github.com/matt-j-penny/vidiot/releases). Unzip it and move `Vidiot.app` to Applications.

The build is not signed with an Apple Developer ID, so macOS refuses to open it the first time. Go to System Settings, Privacy & Security, and click **Open Anyway**.

## Status

Vidiot is an early fork. It builds and passes its automated tests, but has had little hands-on use. There are no accounts and no backend, so cloud AI generation, upscaling, cloud captions, and music generation are unavailable. The AI agent works with your own API key or through the local MCP server.

See the [roadmap](ROADMAP.md) for what is planned.

## Build

You need Xcode 26 and the Swift 6.2 toolchain.

```bash
git clone https://github.com/matt-j-penny/vidiot
cd vidiot
swift build
swift run
```

For a bundled debug build that launches the `.app` and streams its log:

```bash
./scripts/dev.sh
```

Run the tests with `swift test`.

## MCP server

Vidiot runs a local MCP server while it is open, so an agent can read the timeline, edit clips, and manage tracks.

```bash
claude mcp add --transport http vidiot http://127.0.0.1:19789/mcp
```

```bash
codex mcp add vidiot --url http://127.0.0.1:19789/mcp
```

## Origin and license

Vidiot is a modified fork of [Palmier Pro](https://github.com/palmier-io/palmier-pro), taken from its last GPLv3 source commit (`8805801`, 24 August 2026) and changed since 22 November 2026. It is not affiliated with or endorsed by Palmier, Inc.

Copyright (C) 2026 Palmier, Inc.
Modifications copyright (C) 2026 the Vidiot contributors.

Vidiot is open source under [GPLv3](LICENSE).
