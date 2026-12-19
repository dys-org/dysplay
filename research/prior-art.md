# Prior Art: Open-Source macOS Recorders, Loom Alternatives, and Reusable Components

Research checked **2026-12-18**. Repositories were cloned shallowly into `/tmp/dysplay-prior` and inspected at the commits noted below; license files and package manifests were read directly. GitHub metadata (stars, last push) is as of the check date. Apple framework references were verified by HTTP status and by usage in inspected source.

## TL;DR & Recommendations

**No existing project is a drop-in fit for Dysplay.** The closest native apps each cover only part of the product: Glance composites a circular bubble into one MP4 but has no transcription/editing; Voom has transcription, cuts, and transcript timestamp adjustment but uses FluidAudio rather than SpeechAnalyzer and overwrites the source on edit; Capso provides reusable MIT Swift packages but records the camera as a floating window and has no transcription; Snatch Cam has excellent native recording and SpeechAnalyzer word timing but deliberately outputs separate `.mov`/`.wav` files and never cuts. Cap is AGPL and a large Rust/GPUI app; QuickRecorder is AGPL; Azayaka, pitchcam, and anomalyco/clip have no license file.

Recommended reuse strategy:

1. **Build the core in native Swift/SwiftUI.** Use Apple's `Capturing screen content in macOS` sample and MIT Swift references for ScreenCaptureKit capture and AVAssetWriter.
   - **Snatch Cam** (`Sources/SnatchCore/ScreenCapture.swift`, `VideoFileWriter.swift`, `Transcription.swift`, all MIT) is the strongest reference for frame pacing, color handling, fragmented writing, and Apple SpeechAnalyzer word timestamps.
   - **OpenScreen's native Swift helper** (`electron/native/screencapturekit/Sources/OpenScreenCaptureCore`, MIT) is the strongest reference for timestamp gating and mixing mic/system audio into one track.
   - **Glance** (`Glance/Media/VideoCompositor.swift`, `CameraOverlayLayout.swift`, `RecordingFinalizer.swift`, MIT) is the cleanest reference for baking the circular webcam bubble into every encoded frame and producing one fast-start MP4.
2. **Prefer per-frame camera compositing, not a floating camera window.** Display capture can include a floating panel via `SCContentFilter` exceptions, but single-window capture (`SCContentFilter(desktopIndependentWindow:)`) cannot include another app window. Voom documents this exact limitation in `CameraCompositor.swift`, and Glance composites onto the screen frame before `AVAssetWriter` for both display and window sources.
3. **Use `AuralKit` as the leading direct SPM candidate for live SpeechAnalyzer transcription** (MIT, macOS 26+, live partial/final results, model install, mic and ScreenCaptureKit audio paths, tests). Also inspect **Scrawl's `helper/LiveTranscribe.swift` + `Media.swift`** (MIT) for a proven PCM-stream-to-SpeechAnalyzer implementation and asset reservation/install behavior. Keep **Snatch Cam's `AppleTranscriber` + `srt()`** as a simple batch/word-timing reference.
4. **Write SRT/VTT directly for now.** Snatch Cam and Voom already implement the few dozen lines needed for SRT/VTT (`Transcription.swift` `srt()`, `TranscriptExporter.swift`). Add `SwiftSubtitles` only if importing/parsing multiple subtitle formats becomes a requirement; it is MIT, macOS 10.13+, but pulls three transitive Swift packages.
5. **Adapt the edit architecture, not the apps.** Voom's `VideoEditor.cutSections` + `adjustTranscript` and Capso's `TrimRegion.keptRanges` + `CutExporter` are useful MIT reference code for multi-range middle cuts and timestamp remapping. Do **not** copy Voom's behavior of deleting the original and moving the export over it; preserve the original until the edited export verifies successfully. Passthrough vs. re-encode behavior for multi-range `AVMutableComposition` exports needs practical testing.
6. **Do not integrate Hex into the initial app.** Hex is a large Rust workspace (1,239 `.rs` files) with a local API, downloadable GGUF models, and multiple third-party model licenses. Its Apple Speech model is currently marked unavailable in source and retained only for migration. Integrating it would add a separate Rust app/runtime or external dependency for little advantage over native `SpeechAnalyzer`; an optional local-API adapter can remain a future experiment.
7. **No Rune integration.** Rune is a MIT Rust GPU UI framework, not a Swift/SwiftUI component. It is relevant only as architecture/agent-testing inspiration. `anomalyco/clip`, a Rune macOS recorder, has no license file and is reference-only.

Licensing bottom line: **MIT/BSD/Apache-2.0 code can be adapted with attribution; avoid copying Cap or QuickRecorder (AGPL-3.0) and avoid Azayaka, pitchcam, and Clip (no license).** Hex's MIT code is reusable, but its downloaded model weights carry separate licenses.

## Reuse Labels

- **(a) Direct dependency**: usable as a Swift package dependency from a remote URL.
- **(b) Vendor/adapt**: permissive source to copy or adapt with attribution; not packaged as a drop-in remote dependency.
- **(c) Reference only**: different language or incompatible/absent license; inspect ideas, do not copy code.

## Comparison Matrix: Required Priority Projects

| Project | URL | Stack | Min macOS | License | Status / Activity | What's Reusable | Notes |
|---|---|---|---|---|---|---|---|
| Snatch Cam | https://github.com/wesbos/snatch-cam | Swift 6.2 / SwiftUI / SwiftPM + CLI, ScreenCaptureKit, AVFoundation, Speech | 26.0 | MIT | Active; pushed 2026-12-17; 70 stars; inspected `c4a1df6` | (b) `Sources/SnatchCore/ScreenCapture.swift`, `VideoFileWriter.swift`, `DeviceCapture.swift`, `Transcription.swift` | Multi-source, separate synced `.mov`/`.wav` files for Resolve; no webcam compositing, no editing; Apple SpeechAnalyzer word timing and SRT writer. |
| Cap | https://github.com/CapSoftware/Cap | Rust; desktop is Rust/GPUI (no Tauri/webview since 0.6.1) | 12.3 | AGPL-3.0 root; MIT for `cap-camera*` and `scap-*` crates | Very active; pushed 2026-12-18; 26,748 stars; inspected `a370ed6` | (c) architecture/UX only; (b) MIT Rust crates only if using Rust | Massive cross-platform Loom product with accounts/cloud/team features; not Swift; AGPL app code must not be copied into Dysplay. |
| Hex | https://github.com/anomalyco/hex | Rust workspace + Swift helpers + Rune UI | 15.0 | MIT code; downloaded models have separate licenses | Very active; pushed 2026-12-18; 10,991 stars; inspected `2b717b7` | (c) architecture; optional future local-API adapter; (b) isolated Swift helper sources with attribution | Old `kitlangton/Hex` is archived; this is the current repo. Apple Speech definition returns `false` in `src/transcription/definitions.rs`; default is downloadable GGUF models. Local API v2 supports `/transcriptions` and `/streams`. |
| Scrawl | https://github.com/kitlangton/scrawl | Rust GPUI app + embedded Swift helper executable (`swiftc`) | 15.0; live transcription + Liquid Glass need 26.0 | MIT | Active; pushed 2026-12-12; 1,042 stars; inspected `706ea6e` | (b) `helper/LiveTranscribe.swift`, `helper/Media.swift`, `helper/Export.swift` | Swift helper is highly relevant despite Rust host: live SpeechAnalyzer PCM stream, model install/reservation, word timing, HEVC shrink preserving timeline, MP4 export. Live transcription is an off-by-default experiment. No SRT or middle-cut transcript sync. |
| Rune | https://github.com/anomalyco/rune | Rust native GPU UI framework | n/a | MIT | Active; pushed 2026-12-18; 11,426 stars; inspected `5808945` | (c) reference only | Pre-release cross-platform UI framework; no Swift/SwiftUI integration. |

## Comparison Matrix: Other Relevant macOS Recorders and Loom Alternatives

| Project | URL | Stack | Min macOS | License | Status / Activity | What's Reusable | Notes |
|---|---|---|---|---|---|---|---|
| Capso | https://github.com/lzhgus/Capso | Swift 6 / SwiftUI; 12 local SwiftPM packages | 15.0 | MIT | Active; pushed 2026-12-17; 1,623 stars; 811 tests; inspected `bd5e258` | (b) `RecordingKit`, `CameraKit`, `ExportKit`, `EditorKit`; (a) only after vendoring/local path dependency | `RecordingKit/ScreenRecorder.swift` records H.264 `.mov` with system+mic AAC tracks and 5s fragments. `ExportKit/MP4Exporter.swift` shows passthrough video + audio mixing; `CutExporter.swift` shows multi-range `AVMutableComposition` cuts. Camera PiP is a floating panel, not composited; window capture cannot include it. No transcription. |
| BetterCapture | https://github.com/jsattler/BetterCapture | Swift / SwiftUI / AppKit, ScreenCaptureKit, AVFoundation, VideoToolbox | 15.2 | MIT | Active; pushed 2026-12-17; 1,764 stars; inspected `1f63142` | (b) `Service/AssetWriter.swift`, `AssetWriterSettings.swift`, `CaptureEngine.swift`, `ContentFilterRules.swift` | Display/window/app/area capture, H.264/HEVC/ProRes, HDR/alpha, system+mic tracks, fragmented writer, CLI and URL scheme. Camera overlay is a floating window excepted from the content filter; not frame-composited. No transcription or editing. |
| Glance | https://github.com/UtkarshCodecom/glance-screen-recorder | Swift / SwiftUI / Xcode project; ScreenCaptureKit, AVFoundation, Core Image/Metal | 15.0 | MIT | Early active project; pushed 2026-10-16; 0 stars; 56 tests + CI; inspected `6ff470a` | (b) `Glance/Media/VideoCompositor.swift`, `MediaWriter.swift`, `RecordingFinalizer.swift`, `Glance/Models/CameraOverlayLayout.swift`, `RecordingEngine.swift` | Closest circular-bubble architecture: fixed-rate timer composites latest screen + camera frame into one encoded MP4, then remuxes video and mixes audio to a single AAC track. No transcription or editing. Known bug: system audio may record silence on some macOS 26 setups (README issue #1). |
| Voom | https://github.com/aritropaul/voom | Swift / SwiftUI; local Swift packages + FluidAudio | 15.0 | MIT | Active-ish; pushed 2026-10-01; 17 stars; inspected `410fb86` | (b) `CameraCompositor.swift`, `VideoEditor.swift` (`adjustTranscript`), `TranscriptExporter.swift` | Display capture includes floating PiP via filter exception; single-window capture composites via `CameraCompositor` (Core Image circular mask). Has trim/middle cuts, transcript timestamp remapping, SRT/VTT/TXT. Uses FluidAudio Parakeet, not SpeechAnalyzer; only one test; overwrites source after edit. |
| free-mac-screen-recorder | https://github.com/penguinpecker/free-mac-screen-recorder | Swift 5.9 packages: CaptureCore, DeviceKit, EncoderKit, RecorderUI | 13.0 | MIT | Active; pushed 2026-12-14; 4 stars; inspected `6808183` | (b) `Sources/CaptureCore/CaptureSession.swift`, `Sources/EncoderKit/VideoEncoder.swift`, `Sources/RecorderUI/WebcamOverlay.swift` | Display/window/app/region capture, system+mic tracks, H.264/HEVC/ProRes/GIF, pause PTS rewriting, circular webcam overlay. Source explicitly notes overlays are absent from window captures (filter exceptions). No tests, no transcription, no middle-cut editor. |
| OpenScreen | https://github.com/getopenscreen/openscreen | Electron/TypeScript + native Swift ScreenCaptureKit helper; Windows WGC, Linux PipeWire | 13.0 | MIT | Very active; pushed 2026-12-18; 9,635 stars; inspected `211cfab` | (b) `electron/native/screencapturekit/Sources/OpenScreenCaptureCore/*` and `ScreenCaptureRecorder.swift` | Continuation of archived `siddharthvaddem/openscreen` (40,044 stars, MIT). Native helper has timestamp gate, audio track mixer, system/mic capture, fragmented H.264 MP4, picker session. App is Electron, not native Swift; macOS webcam is recorded as a separate file and attached later, not composited. Auto captions/transcript cuts exist in app. |
| QuickRecorder | https://github.com/lihaoyun6/QuickRecorder | Swift / SwiftUI / Xcode project | 12.3 | AGPL-3.0 | Last push 2025-06-11; 8,868 stars; inspected `e820517` | (c) reference only | Lightweight recorder with screen/window/app/device capture, Presenter Overlay on macOS 14, floating camera window fallback, HEVC alpha, VideoToolbox/SCRecordingOutput. Editor only `AVPlayerView.beginTrimming` + passthrough trim. No transcription. AGPL prohibits copying into Dysplay. |
| Azayaka | https://github.com/Mnpn/Azayaka | Swift / Xcode project | 13.0 | **No LICENSE file** (all rights reserved) | Last push 2025-08-26; 769 stars; inspected `9fb0ac9` | (c) reference only | Simple menu-bar screen/system-audio recorder; macOS 15 uses `SCRecordingOutput`, older uses AVAssetWriter. No transcription/editor. Do not copy code. |
| Kap | https://github.com/wulkano/Kap | TypeScript / Electron / React | 10.12.0 | MIT | Effectively inactive; last commit 2024-02-14, last push 2024-11-12; 19,449 stars | (c) reference only | Menubar recorder with plugins; not native Swift, no transcription workflow. |
| Clipy (Local) | https://github.com/clipy-recorder/clipy | Rust/Tauri desktop + React/TS; CLI | 12.3 | Apache-2.0 | Active; pushed 2026-12-10; 4,021 stars; inspected `db7cee2` | (c) reference only | AI/agent-oriented local screen recorder with transcript, moments, screenshots; not native Swift, broad product scope. |
| anomalyco/clip | https://github.com/anomalyco/clip | Rust + Rune (macOS app) | 15.0 (README) | **No LICENSE file** (all rights reserved) | Active-ish; pushed 2026-11-14; 27 stars; inspected `c7e1d9b` | (c) reference only | Rune app: screen record, trim/crop/zoom/speed/background, MP4/GIF export. No LICENSE in tree and GitHub license API returns 404. Do not reuse. |
| pitchcam | https://github.com/jmsalcido/pitchcam | Swift 6 SwiftPM executable + bundled FFmpeg | 15.0 | **No LICENSE file** (all rights reserved) | Active; pushed 2026-12-08; 0 stars; inspected `a3cb1e0` | (c) reference only | Round face bubble, mic/system audio, click ripples, H.264 MP4 via FFmpeg. No LICENSE. |

### Additional camera-overlay projects (narrower scope)

| Project | URL | Stack | Min macOS | License | Status / Activity | What's Reusable | Notes |
|---|---|---|---|---|---|---|---|
| Camera Overlay | https://github.com/Abir-Molla/Camera-Overlay | Swift / AppKit / SwiftUI / Vision | 13.0 | MIT | Pushed 2026-10-06; 2 stars; inspected `a830652` | (b) `Overlay/CameraOverlayController.swift`, `Shapes/CameraShape.swift`, `Tracking/FaceTracker.swift`, `Recording/ScreenRecorder.swift` | Floating circular/rounded camera bubble with face tracking and optional `.mov` screen recording. Bubble is an external window, not composited; no window capture/transcription/editing. |
| mac-bubble-camera | https://github.com/shyamukumawat/mac-bubble-camera | Swift / AppKit / AVFoundation / Vision | 14.0 | MIT | Pushed 2026-11-05; 0 stars; inspected `009fb23` | (b) `Sources/main.swift` | Single-file floating camera bubble with shapes, Vision person segmentation, virtual backgrounds. No recording/transcription. Useful only for camera overlay UI/segmentation ideas. |

## Reusable Components & Libraries

| Component | URL / path | Stack | Min macOS | License | Status / Activity | What's Reusable | Notes |
|---|---|---|---|---|---|---|---|
| AuralKit | https://github.com/rryam/AuralKit | SwiftPM; SpeechAnalyzer/SpeechTranscriber, ScreenCaptureKit, AVFoundation | 26.0 | MIT | Active; pushed 2026-11-28; 171 stars; inspected `3200871` | **(a) direct SPM candidate** for live transcription | `Sources/AuralKit/SpeechSession.swift`, `SpeechSession+ScreenCapture.swift`, `ScreenCaptureAudioProcessor.swift`, `ModelManager.swift`. Supports partial/final results, model downloads, microphone and ScreenCaptureKit audio, locale reservation, tests. Main `SpeechSession` is `@MainActor`. |
| swift-speech-transcriber | https://github.com/arraypress/swift-speech-transcriber | SwiftPM; SpeechAnalyzer engine + optional Whisper/Parakeet/MLX products | 26.0 | MIT | Very new; pushed 2026-12-09; 2 stars; inspected `541b3e0` | (a) SPM possible; (b) reference especially for SRT/VTT and live streaming | `Sources/SpeechTranscriber/Streaming.swift` (`transcribe(audioInput:)`), `Internal/SubtitleExport.swift`, `Models/Transcript.swift`. Live streaming and SRT/VTT/JSON. Package manifest declares optional engines and `swift-subtitle-kit`; despite README saying "zero dependencies" for Apple engine, verify resolved graph before adoption. |
| swift-subtitle-kit | https://github.com/arraypress/swift-subtitle-kit | SwiftPM | — | MIT | Pushed 2026-10-11; 1 star | (a) SPM candidate | SubRip/WebVTT read/write with zero dependencies; used by swift-speech-transcriber. |
| SwiftSubtitles | https://github.com/dagronf/SwiftSubtitles | SwiftPM; SRT/VTT/SBV/SUB/LRC/ASS/etc. | 10.13 | MIT | Last push 2025-08-11; 99 stars; inspected `485c6f1` | (a) SPM candidate | `Package.swift`, `Sources/SwiftSubtitles/Subtitles.swift`. Multi-format read/write, but brings `DSFRegex`, `TinyCSV`, `BytesParser`. Overkill if only writing `.srt`/`.vtt`. |
| ScreenCaptureKit-Recording-example (nonstrict) | https://github.com/nonstrict-hq/ScreenCaptureKit-Recording-example | SwiftPM executable; ScreenCaptureKit + AVAssetWriter | 13.0 | MIT | Last push 2023-09-28; 64 stars; inspected `5387e82` | (b) minimal reference | `Sources/sckrecording/main.swift`: AVOutputSettingsAssistant, sRGB/Display P3 modes, AVAssetWriter sample buffers. Older example; no audio. |
| Apple: Capturing screen content in macOS | https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos | Apple sample / docs | — | Apple sample license (verify before redistribution) | HTTP 200 verified 2026-12-18 | (b)/(c) canonical baseline | Used as reference by free-mac-screen-recorder and OpenScreen; read terms before copying sample files. |
| Apple: Bringing advanced speech-to-text capabilities to your app | https://developer.apple.com/documentation/Speech/bringing-advanced-speech-to-text-capabilities-to-your-app | Apple SpeechAnalyzer sample / docs | 26.0 for these APIs | Apple sample license | Sample download HTTP 200 verified 2026-12-18 | (b)/(c) canonical baseline | AuralKit states its `BufferConverter` adapts this sample and preserves Apple's notice in `LICENSE-Apple-SpeechExample.txt`. |
| Snatch Cam transcription | https://github.com/wesbos/snatch-cam/blob/main/Sources/SnatchCore/Transcription.swift | Swift; SpeechAnalyzer | 26.0 | MIT | Active; see Snatch Cam | (b) batch transcription + SRT writer | `AppleTranscriber` uses `SpeechTranscriber` + `AudioTimeRange` for word timings; `Transcript.write` produces `transcript.txt`, `.srt`, `.json`; `srt()` handles cue length/duration/pauses. No streaming input. |
| Scrawl live transcription + media helpers | https://github.com/kitlangton/scrawl/tree/main/helper | Swift helper (`swiftc`); SpeechAnalyzer, AVFoundation, Core Image | 15.0; live transcription 26.0 | MIT | Active; see Scrawl | (b) vendor/adapt helper sources | `LiveTranscribe.swift`: stdin 16k PCM -> analyzer -> JSON words, matches WAV pass timing; `Media.swift`: SpeechModel choose/install/reserve, `Recognizer` fallback, HEVC shrink preserving PTS/audio; `Export.swift`: AVAssetReader/CIContext/CGContext -> AVAssetWriter MP4. |
| Capso packages | https://github.com/lzhgus/Capso/tree/main/Packages | Swift 6 SwiftPM packages | 15.0 | MIT | Active; see Capso | (b) vendor/adapt packages | `RecordingKit`, `CaptureKit`, `CameraKit`, `EditorKit`, `ExportKit`. Each package has local `../SharedKit` path dependencies, so they are not drop-in remote SPM packages; useful directly as source references. |

## What Is Directly Reusable vs. Reference Only

### Direct SwiftPM dependencies (a)

- **AuralKit** for live Apple SpeechAnalyzer transcription if macOS 26 is the floor. It is the strongest inspected library combining SpeechAnalyzer streaming, model installation, microphone capture, and ScreenCaptureKit audio handling behind a tested package API.
- **SwiftSubtitles** only if multi-format subtitle import/conversion is needed; for write-only SRT/VTT, the Snatch Cam/Voom writers are simpler.
- **swift-speech-transcriber** is an alternative direct dependency with built-in SRT/VTT, but is newer and its manifest pulls the SubtitleKit dependency (and declares optional engine packages).

### Vendor/adapt permissively licensed source (b)

- **Capture/writing**: Snatch Cam `ScreenCapture.swift`, `VideoFileWriter.swift`, `Transcription.swift`; OpenScreen `OpenScreenCaptureCore` and `ScreenCaptureRecorder.swift`; BetterCapture `AssetWriter.swift` / `ContentFilterRules.swift`; free-mac-screen-recorder `CaptureCore` / `EncoderKit`.
- **Circular bubble compositing**: Glance `VideoCompositor.swift`, `CameraOverlayLayout.swift`, `RecordingEngine.swift`; Voom `CameraCompositor.swift` (especially the documented reason window capture cannot use a floating overlay); Capso `CameraKit` for shape/device handling (though its recording path uses a floating panel).
- **Editing / transcript sync**: Voom `VideoEditor.swift` (`cutSections`, `adjustTranscript`) and `TranscriptExporter.swift`; Capso `TrimRegion.keptRanges` and `CutExporter.swift` for multi-range composition. Check subtle cases: cuts inside a transcript segment need boundary clamping/splitting; text/subtitle cues may need merging; word-level timestamps need the same mapping.
- **Transcription**: Scrawl `helper/LiveTranscribe.swift` and `Media.swift` for live PCM, model reservation, and fallback behavior; AuralKit source for package-level AURAL/SpeechAnalyzer concurrency and conversion details.

### Reference only (c)

- **Cap** and **QuickRecorder** are AGPL-3.0; reviewing UX or architecture is fine, copying/adapting app code into Dysplay is not. Cap's `cap-camera*`/`scap-*` Rust crates are MIT, but are Rust and not Swift-usable.
- **Azayaka**, **pitchcam**, and **anomalyco/clip** have no license file; treat as all rights reserved.
- **Hex** and **Rune** are Rust codebases; Hex's MIT code is legally reusable, but integrating it or extracting crates is disproportionate for this Swift app. Rune is not an application component for Dysplay.
- **Kap** and **Clipy** are Electron/Tauri apps; inspect UX/feature choices only.
- **Camera Overlay** and **mac-bubble-camera** are reference-only for UI/layout, not a complete recording solution.

## Technical Trade-offs and Findings

### 1. Camera overlay: floating window vs. frame compositing

- **Floating panel + SCK filter exception** (Capso, BetterCapture, free-mac-screen-recorder, Camera Overlay, QuickRecorder on older macOS):
  - Works for full-display/area captures by excluding controls and excepting the camera panel.
  - Does **not** work reliably for single-window capture: `SCContentFilter(desktopIndependentWindow:)` captures only that window's content. free-mac-screen-recorder explicitly notes this limitation; Voom's `CameraCompositor` comment says the same.
  - Can be affected by window ordering, screen position, and accidental capture of app chrome.
- **Per-frame compositing** (Glance for all sources; Voom for single-window capture; Cap/Capso editor exports):
  - Requires reading the latest camera `CVPixelBuffer`, masking/cropping to a circle, and writing a composited buffer into `AVAssetWriter` for every output frame.
  - Works for display, window, and area captures and produces a self-contained recording.
  - Needs a constant-rate output clock or idle-screen frames stop arriving. Glance's `RecordingEngine.startFrameClock()` composites on a timer; Snatch Cam's `ScreenCapture` repeats the last frame into exact `1/fps` slots.
- **Reliability details**: Snatch Cam's `ScreenCapture.swift` documents sRGB vs Rec. 709 gamma/color tagging and 10-bit capture fallback; its `VideoFileWriter.swift` copies frames out of ScreenCaptureKit's small pool and bounds encoder backlog. These are stronger engineering references than the minimal sample.

### 2. Encoding and MP4 writing

- **Hardware H.264/HEVC via `AVAssetWriter`** is the common native path (Glance, free-mac-screen-recorder, BetterCapture, Capso, Snatch Cam). Capso's recording writer is hard-coded to H.264 and outputs `.mov`; Glance/Voom/free-mac/BetterCapture support HEVC.
- **Fragmented MP4 for crash safety**: OpenScreen's `ScreenCaptureRecorder.swift` uses `movieFragmentInterval = 1s` and explicitly disables B-frames/reordering (`AVVideoAllowFrameReorderingKey: false`). Its source comment explains the failure mode: negative composition offsets from frame reordering are written as unsigned in a version-0 `trun`, causing `AVAssetWriter` failures at fragment boundaries. Snatch Cam also disables frame reordering and fragments every 2s (`.mov`). This is a concrete, verified implementation constraint worth carrying into any fragmented MP4 design.
- **Single broadly compatible MP4**: Capso's `MP4Exporter.swift` notes that multiple AAC tracks can play as silent in consumer tools that only read the first audio track; it mixes system+mic with `AVAssetReaderAudioMixOutput` and writes one AAC track while passing video through. Glance's `RecordingFinalizer.swift` does the same and verifies the result is playable before moving it into place. BetterCapture keeps separate audio tracks; free-mac does too. The single-mix approach better matches Dysplay's sharing requirement.
- **Fast start**: Glance sets `shouldOptimizeForNetworkUse = true` on the final MP4; Capso's MP4 exporter also sets it. Snatch Cam's intermediate writer explicitly does not optimize for network use.
- **Encoding parameters**: No project supplies a validated Clipchamp-comparable preset. Glance's `OutputSizing.videoBitrate` (0.08 bpp HEVC / 0.13 bpp H.264, clamped 1.5–60 Mbps) and BetterCapture's bits-per-pixel settings are reference data points, not validated targets. Product requirement to test quality/file size remains open.
- **Alternative recorder APIs**: Azayaka and QuickRecorder use `SCRecordingOutput` on macOS 15+, while older macOS paths use `AVAssetWriter`. `SCRecordingOutput` is simpler but limits control (e.g., pause handling and custom frame compositing), so the AVAssetWriter path is the relevant reference for Dysplay's composited bubble.

### 3. Editing and transcript synchronization

- **Trim/middle cuts**: Voom's `VideoEditor.cutSections` builds an `AVMutableComposition`, inserts kept ranges for video/audio, and exports with `AVAssetExportPresetPassthrough`. Capso's `CutExporter.exportMP4` does the same with `TrimRegion.keptRanges` and uses `AVAssetExportPresetHighestQuality`, which re-encodes. Which path avoids unnecessary re-encoding in practice depends on codec/container and keyframe alignment at cut boundaries; this must be measured.
- **Transcript timestamp update**: Voom's `VideoEditor.adjustTranscript(segments:removals:)` adjusts segment start/end times for removals, drops segments fully contained in a removal, and clamps boundaries inside a removal. This is useful MIT reference logic, but it is segment-level; word-level timestamps and cues split by a cut need more careful text handling.
- **Original preservation**: Voom's `PlayerView.applyCut`/`applyTrim` delete the original and move the edited file onto the original URL after export. This does not satisfy Dysplay's "preserve original until edited export succeeds" and "edited export" separation. Capso's editor works from a `RecordingProject` and exports separately, which is a better separation.
- **Undo**: Capso's `EditorCoordinator` models trim regions in an editable `RecordingProject`; Voom's UI keeps local `trimStart`/`trimEnd`/`cutRegions` state. Neither provides a complete undo stack matching Dysplay's requirement; this is a build-native concern.

### 4. Transcription stack

- **Apple SpeechAnalyzer (macOS 26+)**:
  - Snatch Cam `AppleTranscriber` is concise and shows word timings via `AttributedString` runs with `audioTimeRange`; its `srt()` writer is compact.
  - Scrawl `helper/LiveTranscribe.swift` is the most complete native live-stream reference: 16 kHz PCM on stdin, ~100 ms chunks, `SpeechAnalyzer` streaming, `analyzer.finalizeAndFinishThroughEndOfInput()`, and reported word times matching the finished WAV.
  - AuralKit wraps the same APIs behind a Swift package with partial/final streams, model downloads, microphone capture, and ScreenCaptureKit audio. It is the best candidate for a direct dependency if macOS 26 is acceptable.
  - `swift-speech-transcriber` offers live streaming plus SRT/VTT export, but is very new and declares extra optional engines; verify dependency resolution before adopting.
- **macOS 15 fallback**: Scrawl's `helper/Media.swift` switches to `SFSpeechRecognizer` on-device dictation on macOS 15, with explicit permission/model checks. If Dysplay targets macOS 15, this is the clearest verified fallback reference. If macOS 26+ is acceptable, a single SpeechAnalyzer path is simpler.
- **Hex's local models**: Hex defaults to downloaded Parakeet/Whisper/Cohere-class GGUF models via Rust/transcribe.cpp and its Apple Speech model definition is unavailable in current source. Its downloaded models have their own licenses (e.g., CC BY 4.0 / CC BY-SA 4.0 notices in `THIRD_PARTY_NOTICES.md`). Integration would add a large Rust app/model dependency and license surface, contrary to Dysplay's "native Apple frameworks first" direction.

### 5. Competitive UX gap

- **Cap**: powerful Loom replacement with cloud/team features, but AGPL app code, Rust/GPUI cross-platform architecture, and a much larger surface than Dysplay. Not a local-first lean Swift option.
- **QuickRecorder**: lightweight native Swift recorder, but AGPL, no transcript, only trim begin/end, and camera via floating panel/Presenter Overlay. It does not remove middle sections or synchronize transcripts.
- **Snatch Cam**: best native recording/transcription reference, but deliberately output-oriented (separate files for Resolve, multi-source takes, CLI/MCP, no editing, no webcam compositing). Using it directly does not meet Dysplay's finished MP4 workflow.
- **Capso / BetterCapture**: strong Swift recorders with export quality and cameras, but camera bubbles are recorded as floating windows, neither offers integrated Transcription+middle-cut sync, and their scope is broader (screenshots/CleanShot or pro presets/CLI).
- **Glance / Voom**: closest native Swift Loom alternatives. Glance has the right camera compositing and MP4 output but no transcription/editor and a known system-audio bug. Voom has transcription/cuts/SRT but uses FluidAudio, has weak test coverage, overwrites originals, and has a cloud-sharing product surface.
- **OpenScreen/Clipy**: feature-rich and permissively licensed, but Electron/Tauri with native helpers, larger binary/runtime surface, and cloud/AI-agent or Screen Studio-style scope. OpenScreen's macOS webcam is a separate file, not baked into the screen recording.
- **Gap**: a focused Swift/SwiftUI app that combines (1) reliable display/window capture, (2) a circular webcam bubble baked into one MP4, (3) on-device real-time SpeechAnalyzer transcription with plain text + subtitle output, and (4) lightweight middle-cut editing with synchronized transcript timestamps, without accounts/cloud features. No inspected project covers all four.

## Verified vs. Assumptions / Unverified

### Verified

- Repository existence, URLs, language, license metadata, star counts, and push dates were checked through the GitHub API on 2026-12-18; every project in the tables above was cloned and inspected locally except where explicitly marked metadata-only.
- License files were read for all table rows; findings that differ from GitHub's SPDX summary are called out (Cap root AGPL with MIT exceptions; Azayaka/pitchcam/anomalyco/clip with no license file).
- Source-level claims were checked in the listed files:
  - Snatch Cam `Package.swift` macOS 26 and `Sources/SnatchCore/Transcription.swift`, `ScreenCapture.swift`, `VideoFileWriter.swift`, `docs/editing.md`.
  - Cap `LICENSE`, `licenses/LICENSE-MIT`, `apps/desktop-gpui/README.md`, `apps/desktop-gpui/tauri.conf.json`, and Rust crates.
  - Hex `app/Info.plist` macOS 15, `src/transcription/definitions.rs` (`AppleSpeech` availability false), `src/apple_speech.swift`, `crates/capture-core`, `crates/capture/helper`, `src/local_api`.
  - Scrawl `README.md`, `helper/LiveTranscribe.swift`, `helper/Media.swift`, `helper/Export.swift`, `docs/keyframes-and-text.md`.
  - Capso `project.yml`, `Packages/RecordingKit/.../ScreenRecorder.swift`, `Packages/CameraKit/.../CameraManager.swift`, `Packages/ExportKit/.../MP4Exporter.swift`, `CutExporter.swift`, `App/Sources/Camera/CameraPiPWindow.swift`.
  - Glance `Glance/Media/VideoCompositor.swift`, `MediaWriter.swift`, `RecordingFinalizer.swift`, `RecordingEngine.swift`, `CameraOverlayLayout.swift`, known-issues README.
  - Voom `Packages/VoomCore/.../CameraCompositor.swift`, `VideoEditor.swift`, `TranscriptExporter.swift`, `TranscriptionService.swift`, `Packages/VoomApp/.../ScreenRecorder.swift`, `PlayerView.swift`.
  - BetterCapture `AssetWriter.swift`, `AssetWriterSettings.swift`, `ContentFilterRules.swift`, `CameraOverlayPanel.swift`, `PresenterOverlayMode.swift`.
  - free-mac-screen-recorder `Package.swift`, `CaptureSession.swift`, `VideoEncoder.swift`, `WebcamOverlay.swift`.
  - OpenScreen `electron/native/README.md`, `electron/native/screencapturekit/Package.swift`, `ScreenCaptureRecorder.swift`, `VideoTimestampGate.swift`, `AudioTrackMixer.swift`.
  - QuickRecorder `RecordEngine.swift`, `SCContext.swift`, `AVContext.swift`, `CameraOverlayer.swift`, `VideoEditor.swift`; Azayaka `Recording.swift`, `Processing.swift`, `ClassicProcessing.swift`.
  - AuralKit `README.md`, `Package.swift`, `SpeechSession.swift`, `SpeechSession+ScreenCapture.swift`, `ScreenCaptureAudioProcessor.swift`; swift-speech-transcriber `Package.swift`, `Streaming.swift`, `SubtitleExport.swift`; SwiftSubtitles `Package.swift`, `README.md`.
- Apple documentation URLs returned HTTP 200 on 2026-12-18.
- `anomalyco/clip` has no license file in the tree and GitHub's license endpoint returns 404; Azayaka and pitchcam likewise have no `LICENSE` file.
- Glance's README explicitly documents its system-audio silence issue (issue #1) and Voom's source explicitly deletes/replaces the recording after trim/cut.

### Assumptions / Unverified

- **Multi-range passthrough export behavior** with `AVMutableComposition` + `AVAssetExportPresetPassthrough` (frame-accuracy, keyframe alignment, actual re-encode behavior) was not tested on this machine. Voom uses passthrough, Capso uses highest-quality; treat this as an experiment.
- **AuralKit / swift-speech-transcriber runtime behavior** was assessed from source and tests, not compiled/run against a live microphone or a dysplay-like recording pipeline. Verify model download behavior, latency, locale handling, and macOS 26 API availability in a prototype.
- **swift-speech-transcriber's dependency footprint** is unclear from its README ("zero dependencies" vs. `Package.swift` declaring `swift-subtitle-kit` and optional engine dependencies); resolve the package graph before choosing it.
- **No Clipchamp quality/size comparison** was performed. Claims about H.264 vs. HEVC presets are source observations only.
- **Binary sizes/runtime footprint** were not measured for every app. Cap's repository is large (about 587k lines in `apps/desktop-gpui/src` alone), but no exact release binary size was verified here. OpenScreen/Clipy are Electron/Tauri stacks, which generally imply larger runtime footprints, but exact sizes were not measured.
- **`MacRecorder`**: `nicholaspsmith/MacRecorder` exists and reports MPL-2.0 (Swift, pushed 2026-12-09), but it was not source-inspected and is not included in the matrix.
- **`Recordit`**: no maintained open-source repository matching that name was verified; it appears to be a commercial/proprietary tool. Do not treat any "Recordit" code as reusable.
- **Hex local-API integration** was not prototyped; only the API routes and discovery docs were verified. Its practical fit with Dysplay's recording timeline is unknown.
- **SwiftSubtitles transitive dependencies** were not built or license-audited beyond the package manifest.
- **`Screen` (`yakushevhk/Screen`)** and **`Mirrorm8` (`JulCCrum/Mirrorm8`)** were checked and exist (MIT, macOS 14+ / 13+), but both are broad/early projects; `Screen` prefers Whisper with native Speech fallback and is very large, while `Mirrorm8` captures displays only with a floating camera panel and has no relevant transcription pipeline. Neither is recommended for direct reuse.
