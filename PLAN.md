# Dysplay v1 Implementation Plan

A lean, staged build plan grounded in [PRODUCT.md](./PRODUCT.md), [research/README.md](./research/README.md), and [AGENTS.md](./AGENTS.md).

## Locked v1 Decisions

- **Platform:** Native Swift 6 / SwiftUI + AppKit, **macOS 26+ on Apple Silicon (`arm64`) only** (single `SpeechAnalyzer`/`SpeechTranscriber` path; no Intel or `SFSpeechRecognizer` fallbacks).
- **Project toolchain:** SwiftPM (`Package.swift`, `swift build` / `swift test`) + a minimal `scripts/bundle-app.sh` (works with Swift Command Line Tools, no XcodeGen or `.xcodeproj` required).
- **App shell:** Lightweight standard macOS window (setup + recent recordings / editor) + menu-bar recording indicator & stop control while recording.
- **Capture:** `SCContentSharingPicker` (screen or single application window) + `SCStream` + `AVCaptureSession` webcam, anchored to `CMClockGetHostTimeClock()` with 30 fps CFR pacing. Optional **system audio toggle** mixed into the single 48 kHz AAC track.
- **Webcam overlay:** Non-activating floating circular `NSPanel`, excluded from capture and **composited per frame with Core Image** (`IOSurface`-backed `CVPixelBufferPool`). Movable and resizable during recording; preview mirrored, recorded video unmirrored; clamped inside window bounds for single-window capture.
- **Encoding & presets:** Direct-to-MP4 `AVAssetWriter` + VideoToolbox, 30 fps, even dimensions, 1–2 s GOP, **no B-frames** (`AVVideoAllowFrameReorderingKey = false`), fast-start (`shouldOptimizeForNetworkUse = true`). **2 presets:** Standard (H.264 `avc1`) and Compact (HEVC `hvc1`), empirically tuned against Clipchamp in Phase 4.
- **Transcription:** Native `SpeechAnalyzer` running **silently in the background** on mic-only PCM so `.txt` and `.srt` are ready right on stop. No Hex integration in v1.
- **Output & metadata layout:** Flat sibling files in the user's output folder (`Demo.mp4`, `Demo.txt`, `Demo.srt`). Immutable original word-timed transcript + edit-list JSON stored in Application Support.
- **Editing & file safety:** Kept `[CMTimeRange]`s + `UndoManager` snapshots + `AVMutableComposition` preview. Default to **fast passthrough export** (`AVAssetExportPresetPassthrough`) with a **hardware re-encode fallback**. Regenerate `.txt`/`.srt` from word timestamps. Default to **Replace Original** (same-volume temp staging outside synced folders + validation + `FileManager.replaceItemAt`) with a **Save Copy** option.

## Explicitly Deferred (Out of v1)

Revisit only if real recordings or profiling trigger them:
- Post-recording **"Reduce size"** (fast follow-up phase after v1)
- Custom **Metal SDF** compositor (only if Core Image drops frames at 4K/5K60)
- Windowed-sinc **audio drift resampler** & **Core Audio process taps** (only if 30–60 min SCK tests drift or fail)
- **Hex** / FluidAudio / WhisperKit integration
- **Smart cutting** (partial-GOP re-encode) & **audio crossfades at cuts**
- **Fragmented MP4** crash recovery, **10-bit/HDR/P3**, and custom screen/area picker
- Text-based editing (selecting words to cut) and speaker diarization

---

## Execution Strategy (Hybrid)

- **Phases 0–1 (Sequential, main thread):** Bootstrap the repo/package, lock shared core types, and verify one real end-to-end recording + live transcription on hardware before fanning out.
- **Phase 2 (Parallel, 3 independent worktree slices):** Once Phase 1 compiles and records cleanly, run Slices 2A, 2B, and 2C in parallel with zero file overlap, then review and integrate in the main thread.
- **Phases 3–4 (Sequential, main thread):** Wire the UI/editor, run empirical quality/color/compatibility validation, and complete the milestone cross-model review.
- Every non-trivial phase follows the [AGENTS.md](./AGENTS.md) **Change loop** (`streamline` → cross-vendor review → fix real bugs/security issues).

---

## Module Layout

```text
Package.swift
Sources/
  DysplayCore/
    Models/          # RecordingMetadata, TranscriptDocument, EditState, KeptRange, QualityPreset
    Storage/         # AppSupportStore, OutputPaths, AtomicFileReplacer
    Capture/         # CaptureSession, ScreenCaptureSource, WebcamSource, AudioMixer, CFRPacer
    Compositing/     # FrameCompositor (Core Image), OverlayGeometry (AppKit <-> CG/SCK mapping)
    Encoding/        # MP4Writer (AVAssetWriter + VideoToolbox, canApply preflight)
    Transcription/   # LiveTranscriber (SpeechAnalyzer + AssetInventory), TranscriptRemapper, SubtitleWriter
    Editing/         # CompositionBuilder, VideoExporter (passthrough + re-encode fallback)
  DysplayApp/
    App/             # DysplayApp, MenuBarController, Permissions
    Setup/           # SetupView, DevicePickers, OutputFolderPicker
    Overlay/         # WebcamOverlayPanel (NSPanel), CircularPreviewView, ResizeHandles
    Library/         # RecordingsListView, Share/Finder actions
    Editor/          # EditorView, TimelineView, Trim/Cut controls, UndoManager wiring
Tests/
  DysplayCoreTests/  # Pure unit tests + AVFoundation export/remap verification
scripts/
  bundle-app.sh      # Wraps swift build binary into Dysplay.app with Info.plist & entitlements
```

---

## Build Phases

### Phase 0 — Bootstrap & Shared Contracts *(Sequential)*

1. Initialize git + `.gitignore` (ignoring `HANDOFF.md`, `NOTES.md`, `.build/`, `build/`, `*.app`).
2. Create `Package.swift` targeting `.macOS(.v26)` with `DysplayCore`, `DysplayApp`, and `DysplayCoreTests`.
3. Add `scripts/bundle-app.sh`, `Info.plist` (`NSCameraUsageDescription`, `NSMicrophoneUsageDescription`, `NSCameraUseContinuityCameraDeviceType`), and entitlements.
4. Define the stable, immutable contracts in `DysplayCore/Models` & `DysplayCore/Storage`:
   - `QualityPreset` (`standard` H.264 `avc1`, `compact` HEVC `hvc1`), `OverlayGeometry` (normalized rect + visibility + single-window clamping).
   - `TranscriptDocument` (`words: [TimedWord]` with integer ms on original timeline, `segments`, `locale`, `originalDurationMs`).
   - `EditState` (normalized sorted `[KeptRange]`, inverse/forward time mapping helpers).
   - `RecordingRecord` + `AppSupportStore` (JSON sidecars in `~/Library/Application Support/Dysplay/`) + flat output naming (`<Name>.mp4`, `.txt`, `.srt`).
5. **Gate:** `swift build && swift test` passes; `scripts/bundle-app.sh` produces a launchable `Dysplay.app`.

### Phase 1 — Minimal Vertical Recording Spine *(Sequential)*

Prove OS permissions, clocks, hardware encoding, and live transcription on real hardware before fanning out:

1. **Capture & Sync:** `SCContentSharingPicker` (screen or single window) → `SCStream` (`.screen`, `.microphone`, optional `.audio`), anchored to `CMClockGetHostTimeClock()` with future origin (~0.5 s), first-frame hold, and 30 fps CFR pacing (adapting MIT patterns from `Snatch Cam` / `OpenScreen`).
2. **Direct MP4 Writer:** `AVAssetWriter` with `canApply(outputSettings:forMediaType:)` preflight, even dimensions, 2 s GOP, `AVVideoAllowFrameReorderingKey = false`, single 48 kHz AAC track (mic + optional system audio), `shouldOptimizeForNetworkUse = true`, and explicit color properties.
3. **Silent Background Transcription:** Direct Swift `SpeechAnalyzer` + `SpeechTranscriber` with `AssetInventory` model check/install and `audioTimeRange` word extraction (adapting MIT `Scrawl` `helper/LiveTranscribe.swift` + `Snatch Cam` `Transcription.swift`), fed from mic-only PCM on the shared recording timeline. Writes `<Name>.txt`, `<Name>.srt`, and App Support JSON on stop.
4. **Minimal harness UI:** Barebones window to pick screen/window, mic, system-audio toggle, preset, output folder, and Start/Stop.
5. **Gate:** Record a real 30 s narrated screen demo → verify playable MP4 (`ffprobe`: H.264/HEVC `hvc1`, no B-frames, 1–2 s GOP, 1 AAC 48 kHz track, `moov` before `mdat`) + accurate `.txt`/`.srt` immediately available on stop.

### Phase 2 — Three Parallel Executor Slices *(Parallel in separate worktrees)*

- **Slice 2A — Floating Webcam Overlay & Core Image Compositor**
  - `DysplayApp/Overlay/`: Non-activating floating circular `NSPanel` (`canJoinAllSpaces`, `fullScreenAuxiliary`, `hidesOnDeactivate = false`, clear background, custom border/shadow, hover resize handles, mirrored `AVCaptureVideoPreviewLayer`, excluded from SCK by window ID).
  - `DysplayCore/Compositing/`: AppKit bottom-left ↔ CG/SCK top-left coordinate mapping, single-window bounds clamping, live rect updates during recording, and `CIContext` + `CIRadialGradient` mask compositing into an `IOSurface`-backed `CVPixelBufferPool` (unmirrored output).
  - *Reference:* MIT `Glance` (`VideoCompositor.swift`, `CameraOverlayLayout.swift`), `Voom` (`CameraCompositor.swift`), `Hex` (`Mirror.swift`).
- **Slice 2B — Transcript Remapping & Subtitle Regenerator**
  - `DysplayCore/Transcription/TranscriptRemapper.swift` & `SubtitleWriter.swift`: Remap `TranscriptDocument` words/segments through normalized `[KeptRange]`, split cues at cuts, handle cut-inside-a-word deterministically (keep majority side, no duplicate words in `.txt`), enforce minimum cue duration (~0.8 s), avoid overlaps, renumber `.srt`, and rebuild `.txt`.
  - Unit tests covering start/end trims, multiple middle cuts, cuts inside words/cues, empty transcripts, and edge-boundary clamping.
  - *Reference:* MIT `Snatch Cam` `srt()` and `Voom` `adjustTranscript`.
- **Slice 2C — Editing & Atomic Export Engine**
  - `DysplayCore/Editing/`: `CompositionBuilder` (`AVMutableComposition` from `[KeptRange]`), `VideoExporter` (`AVAssetExportPresetPassthrough` default + hardware re-encode fallback when passthrough fails or compatibility mode is requested), output validation (playable, expected duration, video + audio tracks).
  - `DysplayCore/Storage/AtomicFileReplacer.swift`: Stage temp export on the same volume via `FileManager.url(for:in:appropriateFor:create:)` (outside synced Dropbox folder), validate, then either `FileManager.replaceItemAt` (**Replace Original**) or move to a new sibling filename (**Save Copy**), updating `.txt`/`.srt` and App Support metadata only after video export succeeds.
  - Unit/integration tests on synthetic H.264 and `hvc1` HEVC MP4s verifying original preservation on failure, multi-cut frame accuracy, and duration.

**Gate:** All three slices merge cleanly, `swift test` passes, and every slice passes Change Loop review.

### Phase 3 — Integration, App Shell & Lightweight Editor UI *(Sequential)*

1. Wire `WebcamSource` + `FrameCompositor` + `WebcamOverlayPanel` into the Phase 1 recording session (keeping CFR re-compositing active so webcam motion records over a static screen).
2. Build the focused SwiftUI shell:
   - Setup controls (screen/window picker trigger, camera/mic pickers, system-audio toggle, Standard/Compact preset picker, output folder picker).
   - Menu-bar recording status indicator + Stop button while recording.
   - Recent recordings list with **Reveal in Finder** and native macOS **Share** (`ShareLink` / `NSSharingServicePicker`).
3. Build the lightweight post-recording cleanup view:
   - `AVMutableComposition` preview in `AVPlayer` (rebuilt on committed edits, not on every drag tick).
   - Start/end trim handles + "Remove Section" middle-cut markers.
   - Whole-state `EditState` undo/redo wired to `@Environment(\.undoManager)` (`Cmd-Z` / `Shift-Cmd-Z`).
   - Export controls: **Replace Original** (default) vs. **Save Copy**, plus a compatibility re-encode option if needed.
4. **Gate:** End-to-end UI run: pick window → position/resize circular bubble → record while moving bubble → stop → trim + remove 2 middle sections → undo/redo → export (both Replace Original and Save Copy) → verify `.mp4`, `.txt`, and `.srt` stay synchronized.

### Phase 4 — Empirical Validation, Preset Tuning & Milestone Review *(Sequential)*

1. **Color & Clipchamp validation:** Record a 30–60 s reference scene (dense code, scrolling text, dark/light themes, grey/color patches) at 1440p/4K; resolve the sRGB vs. Rec. 709 transfer tag question across QuickTime, Safari, Chrome, VLC, and Dropbox preview; tune Standard (H.264) and Compact (HEVC) bitrate/rate-limit presets against Clipchamp.
2. **Real-world runtime checks:**
   - Core Image compositing throughput at 4K/5K30 while `SpeechAnalyzer` runs live (dropped frames, CPU/GPU/ANE, stop-tail latency).
   - Multi-entry `elst` passthrough playback in Chrome, Safari, Firefox, VLC, and Dropbox preview.
   - Dropbox folder test: confirm temp staging does not trigger partial syncs or conflicted copies.
   - `SpeechAnalyzer` check when Speech Recognition TCC is denied in System Settings.
3. **Visual & UI QA:** Run automated UI smoke checks on `Dysplay.app` and inspect exported MP4s directly.
4. **Milestone review:** Run `multi-angle-code-review` across two vendors, fix real bugs/security issues only, and update [research/README.md](./research/README.md) with the empirically settled defaults.
