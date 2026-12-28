<p align="center">
  <img src="App/AppIcon.png" width="128" height="128" alt="Dysplay icon" />
</p>

<h1 align="center">Dysplay</h1>

<p align="center">
  Fast, native macOS screen recorder with a floating webcam, live local transcription, and instant trim/cut cleanup.
</p>

---

### What it does

- **Screen or single-window capture** at 30 fps CFR with optional system audio mixed into a single 48 kHz AAC track.
- **Floating circular webcam** you can drag and resize live — excluded from capture and composited directly into each frame.
- **Live on-device transcription** via Apple's `SpeechAnalyzer`, writing `.txt` and `.srt` files alongside every `.mp4` the moment you hit Stop.
- **Lightweight cleanup editor** to trim edges, cut middle sections, and export losslessly (Replace Original via atomic swap, or Save Copy) with transcripts automatically remapped.
- **Zero Electron, zero cloud** — built natively in Swift 6, SwiftUI, AppKit, ScreenCaptureKit, VideoToolbox, and Core Image.

### Download

Grab the latest signed & notarized DMG from [GitHub Releases](https://github.com/dys-org/dysplay/releases/latest) (requires **macOS 26+** on **Apple Silicon**).

### Build from Source

Requires Swift 6 Command Line Tools (no full Xcode install required):

```bash
./scripts/bundle-app.sh
open build/Dysplay.app
```

For a release build:

```bash
./scripts/bundle-app.sh --release
open build/Dysplay.app
```

### License

[MIT](LICENSE)
