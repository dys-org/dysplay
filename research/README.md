# Dysplay Technical Research Summary

Research conducted on **2026-12-17 / 2026-12-18** against [PRODUCT.md](../PRODUCT.md), local macOS headers (**macOS 26.7.3** runtime on Apple Silicon arm64, **Command Line Tools SDK 27.0**), official Apple documentation, live AVFoundation/SpeechAnalyzer probes, and pinned shallow clones of upstream repositories.

> **Scope note:** This directory captures technical findings, trade-offs, reuse opportunities, and open questions only. It is **not** an implementation plan or codebase.
>
> **SDK vs. runtime note:** The test machine ran macOS 26.7.3 with SDK 27.0. APIs introduced in macOS 27.0 (such as `SCRecordingOutputConfiguration.mixesAudioWithMicrophone` and `kVTCompressionPropertyKey_ConstantQualityFactor`) are flagged explicitly so they are not assumed available on macOS 26.

## Reports

| Area | File | Core Conclusion |
|---|---|---|
| Screen/audio capture & sync | [capture.md](./capture.md) | `SCStream` + `SCContentFilter` → `AVAssetWriter` (not `SCRecordingOutput`, which cannot composite the webcam or set bitrate). Single Mach host clock, future origin (~0.5 s), CFR pacing, and explicit audio drift correction for 30–60+ min takes. |
| Webcam overlay & compositing | [compositing.md](./compositing.md) | Exclude a non-activating floating `NSPanel` preview from capture and **composite the circular webcam directly into each encoded frame** via `IOSurface`-backed buffers (Core Image or Metal SDF). On-screen capture breaks single-window recording. |
| Hardware encoding & fidelity | [encoding.md](./encoding.md) | Direct hardware-encoded single MP4 via `AVAssetWriter` + VideoToolbox. Default **H.264 High 8-bit 4:2:0** (`avc1`) for broad compatibility; optional **HEVC** (`hvc1`) for smaller files / 5K+. 1–2 s keyframes, no B-frames, single AAC 48 kHz track, fast-start (`moov` first). |
| Transcription & Hex integration | [transcription.md](./transcription.md) | Primary engine: native Apple **`SpeechAnalyzer` + `SpeechTranscriber`** (macOS 26+, `DictationTranscriber` fallback on Intel/VM) with word-level `audioTimeRange` timestamps. **Do not depend on Hex** initially (Rust app, no Swift SDK, Apple backend disabled, timestamps Lab-gated, live streams lack word timings). |
| Lightweight editing & transcript sync | [editing.md](./editing.md) | Store edits as normalized kept `CMTimeRange`s with `UndoManager` snapshots. Preview via `AVMutableComposition` in `AVPlayer`. Export with `AVAssetExportPresetPassthrough` (frame-accurate via multi-entry `elst` on B-frame-free H.264 and `hvc1` HEVC), with a hardware re-encode fallback. Remap word-level original timestamps and regenerate `.txt`/`.srt`. |
| Prior art & reusable components | [prior-art.md](./prior-art.md) | **No drop-in fit exists.** Combine native Swift/SwiftUI with selectively adapted MIT code (`Snatch Cam`, `Scrawl`, `Glance`, `Voom`, `Capso`, `BetterCapture`, `OpenScreen`) and optionally `AuralKit` (MIT SPM). Avoid copying AGPL (`Cap`, `QuickRecorder`), GPL (`OBS`, `LosslessCut`), and unlicensed (`Azayaka`, `anomalyco/clip`, `pitchcam`) repos. |

---

## Key Findings & Architecture Consensus

1. **Important correction to `PRODUCT.md` assumption about Snatch Cam:**
   - Verified in `wesbos/snatch-cam` (`Sources/SnatchCore/Transcription.swift`, `PostTake.swift`): **Snatch Cam transcribes post-take, not in real time.** It also intentionally writes separate high-bitrate fragmented `.mov`/`.wav` files (60–120 Mb/s, ~27 GB/hr at 4K30) for Resolve and never composites or cuts. Use it as a reference for ScreenCaptureKit, color tagging, CFR pacing, drift correction, and word-timed SRT formatting—not for live streaming transcription, compositing, or output bitrates.
2. **macOS 26 is the natural floor if `SpeechAnalyzer` is core:**
   - `SpeechAnalyzer` / `SpeechTranscriber` require macOS 26.0 (`DictationTranscriber` covers Intel/VM Macs on 26 where `SpeechTranscriber.isAvailable == false`).
   - All recommended capture APIs are already present on macOS 14–15 (`SCContentSharingPicker` 14.0, `captureResolution` 14.0, `captureMicrophone` 15.0, `AVVideoTransferFunction_IEC_sRGB` 15.0). Supporting macOS 15 or older requires maintaining either `SFSpeechRecognizer` (1-minute task limit, lower accuracy, Speech Recognition permission) or a bundled CoreML fallback (FluidAudio/Parakeet or WhisperKit).
3. **Exclude the preview panel and composite per frame:**
   - `SCContentFilter(desktopIndependentWindow:)` captures *only* the target window, so an on-screen floating camera window is omitted (verified in QuickRecorder, Cap Instant, Voom, and `free-mac-screen-recorder`).
   - Per-frame compositing also keeps underlying pixels intact when the bubble moves, keeps hover resize handles/toolbars out of the recording, avoids double-resampling, and lets preview mirroring differ from recorded mirroring.
   - Because ScreenCaptureKit is change-driven, drive compositing on a **constant frame clock (CFR)** repeating the latest screen frame alongside the latest camera frame so webcam motion still records over a static screen.
4. **Recording settings directly enable (or break) lossless cleanup:**
   - **Disable frame reordering / B-frames** (`AVVideoAllowFrameReorderingKey = false`). Verified in [editing.md](./editing.md): HEVC with B-frames (`libx265`) **corrupted** across multiple `AVMutableComposition` segments (RPS/POC errors), even when keyframe-aligned; B-frames also break `AVAssetReader`+`AVAssetWriter` video-copy remuxing and cause invalid v0 `trun` atoms in fragmented MP4 (verified in `OpenScreen`).
   - **Tag HEVC as `hvc1`, not `hev1`.** `AVVideoCodecType.hevc` emits `"hvc1"` (`AVVideoSettings.h`). Verified: `hev1` reports `isPlayable == false` and fails `AVAssetExportSession` presets (`-11838` / `-16976`).
   - **Use 1–2 s max keyframe interval (GOP).** AVFoundation passthrough does *not* snap cuts to keyframes—it keeps hidden pre-roll GOP packets and writes multi-entry MP4 edit lists (`elst`). Short GOPs cap that hidden storage overhead and narrow seeking glitches.
   - **Skip smart cutting for v1.** No public AVFoundation API exists; passthrough + `elst` plus a full hardware re-encode fallback (~129 fps at 1440p, ~60 fps at 4K on base M4) is far simpler and proportional.
5. **Single clock, drift correction, and single AAC track:**
   - Anchor everything to `CMClockGetHostTimeClock()`, convert `AVCaptureSession` timestamps via `CMSyncConvertTime`, wait for all sources to deliver before a future origin (`~0.5 s`), and hold the first frame at `t0`.
   - Over 30–60+ min, device clock drift is real (Snatch Cam measured −68 ppm ≈ 245 ms/hr before resampling). `AVAssetWriter` also collapses audio timestamp gaps unless silence is explicitly inserted.
   - Mix system audio + mic into **one** AAC-LC track (48 kHz, 128–192 kb/s) for the final MP4 because consumer players often play only the first track. Feed **mic-only** audio (fan-out) to `SpeechAnalyzer` on the same canonical PCM timeline.
6. **Persist an immutable, word-timed internal transcript:**
   - Store original word/token ranges (`CMTimeRange` → integer ms) and phrase segments in a JSON sidecar alongside the original recording. Derive `.txt` and `.srt` (and optionally `.vtt`) from kept ranges after edits rather than editing an existing SRT file.
   - Note: QuickTime Player and Dropbox web preview do **not** reliably display external sidecar SRT/VTT files.
7. **Atomic, Dropbox-safe replacement:**
   - Write edited exports to a same-volume temp directory (ideally *outside* the synced Dropbox folder via `FileManager.url(for:in:appropriateFor:create:)` so Dropbox never syncs partial files), validate the output, then swap with `FileManager.replaceItemAt`. Do not overwrite originals until export succeeds.
8. **Hex and Rune are not initial integration targets:**
   - Active Hex (`anomalyco/hex`; `kitlangton/Hex` is archived) is a 1,200+ file Rust workspace using GGUF models via `transcribe.cpp`. Its Apple Speech backend is excluded from the active catalog, timestamps are gated behind a Labs flag (`403` when off), live `/streams` omit word timings, and it has no Swift SDK/XPC/URL scheme. Treat it as a possible *optional* local-API adapter later, not a dependency.
   - `anomalyco/rune` is a Rust GPU UI framework with no Swift/SwiftUI integration (useful only as a reference for `NSPanel` exclusion policies and macOS `AVPlayer` seek-stall workarounds).

---

## Reuse Opportunities & Licensing Matrix

Reuse modes: **(a)** direct SwiftPM dependency, **(b)** vendor/adapt permissive source with attribution, **(c)** reference only (do not copy code).

| Project / Repo | License (SPDX) | Mode | High-Value Files / What to Reuse |
|---|---|---|---|
| [Snatch Cam](https://github.com/wesbos/snatch-cam) (`c4a1df6`) | **MIT** | (b) | `ScreenCapture.swift` (CFR pacing, sRGB tagging), `VideoFileWriter.swift` (`canApply` preflight, pool copy), `DriftCorrector.swift`, `Clock.swift`, `Transcription.swift` (`AppleTranscriber`, `srt()`), `Recovery.swift` (atomic replace), `Permissions.swift`. |
| [Scrawl](https://github.com/kitlangton/scrawl) (`706ea6e`) | **MIT** | (b) | `helper/LiveTranscribe.swift` (best live PCM → `SpeechAnalyzer` reference), `helper/Media.swift` (`AssetInventory` install/reserve, `DictationTranscriber` + macOS 15 `SFSpeechRecognizer` fallback, HEVC shrink with audio passthrough), `helper/Export.swift`. |
| [Glance](https://github.com/UtkarshCodecom/glance-screen-recorder) (`6ff470a`) | **MIT** | (b) | `VideoCompositor.swift`, `CameraOverlayLayout.swift`, `RecordingEngine.swift` (timer-driven Core Image circular webcam compositing), `RecordingFinalizer.swift`. *(Note: known macOS 26 system-audio silence bug.)* |
| [Voom](https://github.com/aritropaul/voom) (`410fb86`) | **MIT** | (b) | `CameraCompositor.swift` (Core Image circular mask for single-window), `VideoEditor.swift` (`cutSections`, `adjustTranscript`), `TranscriptExporter.swift`. *(Do **not** copy its destructive overwrite-on-edit behavior.)* |
| [Capso](https://github.com/lzhgus/Capso) (`bd5e258`) | **MIT** | (b) | `RecordingKit`, `CameraKit`, `ExportKit` (`MP4Exporter.swift` video passthrough + audio mix, `CutExporter.swift`), `EditorKit` (`TrimRegion.keptRanges`). 811 tests; uses local `../SharedKit` paths. |
| [BetterCapture](https://github.com/jsattler/BetterCapture) (`1f63142`) | **MIT** | (b) | `AssetWriter.swift`, `AssetWriterSettings.swift`, `CaptureEngine.swift`, `ContentFilterRules.swift`. |
| [OpenScreen](https://github.com/getopenscreen/openscreen) (`211cfab`) | **MIT** | (b) | `electron/native/screencapturekit/Sources/OpenScreenCaptureCore/*` (`VideoTimestampGate`, `AudioTrackMixer`, `ScreenCaptureRecorder.swift`). *(App itself is Electron.)* |
| [AuralKit](https://github.com/rryam/AuralKit) (`3200871`) | **MIT** | (a) | `SpeechSession`, `ModelManager`, SCK audio processor — tested SwiftPM wrapper for macOS 26 `SpeechAnalyzer` (`@MainActor`). |
| [Hex](https://github.com/anomalyco/hex) (`2b717b7`) | **MIT** *(models separate)* | (b)/(c) | `crates/capture/helper/Mux.swift` (video copy + AAC mix), `Mirror.swift` (`NSPanel`), `Media.swift`; Rust `capture-core` screen-text bitrate ceiling notes. *(Avoid copying private `TCCAccessPreflight` `dlopen` calls.)* |
| [Rune](https://github.com/anomalyco/rune) (`5808945`) | **MIT** | (c) | `OverlayPanel` options/exclusion notes; `AVPlayer` seek-stall changelog. |
| [Cap](https://github.com/CapSoftware/Cap) (`a370ed6`) | **AGPL-3.0** root; `cap-camera*`/`scap-*` **MIT**; `rnnoise` **BSD-3-Clause** | (c) | Architecture reference only for SDF shader (`composite-video-frame.wgsl`), `caption_timing.rs` splitting logic, camera window geometry, and export benchmarks. Do not copy AGPL code. |
| [QuickRecorder](https://github.com/lihaoyun6/QuickRecorder) (`e820517`) | **AGPL-3.0** | (c) | Reference only (hardware H.264 probe, `NSPanel`, Presenter Overlay observation). |
| [LosslessCut](https://github.com/mifi/lossless-cut) (`89a3d70`) | **GPL-2.0** | (c) | Reference only (smart-cut pitfalls, issue #3057 `elst` compatibility). |
| [OBS Studio](https://github.com/obsproject/obs-studio) | **GPL-2.0** | (c) | Reference only (`mac-sck-video-capture.m`). |
| [Azayaka](https://github.com/Mnpn/Azayaka), [anomalyco/clip](https://github.com/anomalyco/clip), [pitchcam](https://github.com/jmsalcido/pitchcam) | **No license file** (all rights reserved) | (c) | **Do not copy code.** `clip` is behavioral reference only. |
| Apple sample code (`CapturingScreenContentInMacOS`, WWDC25 Speech sample) | Apple Sample Code License (MIT-style) | (b)/(c) | Canonical SCK and `SpeechAnalyzer` (`BufferConverter`) baselines; preserve Apple notice if adapted. |

---

## Conflicting Recommendations & Trade-Offs

| Topic | Divergence Across Reports / Upstream | Recommended Resolution |
|---|---|---|
| **SDR color transfer tag** | `Snatch Cam` tags output with `AVVideoTransferFunction_IEC_sRGB` (macOS 15+), reporting Rec. 709 washed out greys (128 → 146). `Hex`, `Cap`, `QuickRecorder`, and `Scrawl` tag `ITU_R_709_2` (primaries/transfer/matrix). ([encoding.md](./encoding.md), [compositing.md](./compositing.md)) | **Unresolved without visual testing.** Test both on a grey-ramp/color-chart recording in QuickTime, Safari, Chrome, VLC, and Dropbox preview before locking defaults. |
| **Core Image vs. Metal compositing** | [compositing.md](./compositing.md) recommends Metal (custom SDF shader) for production and Core Image only for a first pass (noting it found no live Core Image recorder). [prior-art.md](./prior-art.md) subsequently identified `Glance` and `Voom` shipping live Core Image circular compositing (both early-stage). | Start with **Core Image** if prioritizing simplicity and built-in color management/HDR tone mapping; move to **Metal** if 4K/5K60 profiling shows `CIContext` bandwidth/memory pressure. Both use `IOSurface`-backed `CVPixelBufferPool`. |
| **Direct `SpeechAnalyzer` vs. `AuralKit`** | [transcription.md](./transcription.md) recommends implementing `SpeechAnalyzer` directly in Swift (adapting `Scrawl`/`Snatch Cam`). [prior-art.md](./prior-art.md) recommends `AuralKit` as a direct MIT SwiftPM dependency. | Direct `SpeechAnalyzer` avoids a third-party `@MainActor` abstraction and keeps tight control over the canonical PCM timeline shared with recording/editing; `AuralKit` is a solid fallback if you want faster initial wiring. |
| **Fast-start vs. fragmented MP4** | [encoding.md](./encoding.md) recommends standard fast-start MP4 (`shouldOptimizeForNetworkUse = true`) for broad compatibility and no post-processing. [prior-art.md](./prior-art.md) highlights `movieFragmentInterval` (1–2 s, B-frames off) for crash safety (`OpenScreen`, `Capso`, `Snatch Cam`). | Default to standard fast-start MP4 for instant sharing unless testing confirms fragmented MP4 plays cleanly in QuickTime, browsers, and Dropbox (and keep B-frames disabled). |
| **Rate-control key** | [encoding.md](./encoding.md) warns `AVVideoQualityKey` is documented only for JPEG/HEIC/ProRAW, though Hex/Scrawl use it for video. Local `VTCompressionProperties.h` also exposes documented `kVTCompressionPropertyKey_Quality` (macOS 10.8+, fixed-QP on some formats) and `kVTCompressionPropertyKey_ConstantQualityFactor` (macOS 27.0+). | Prefer documented `AverageBitRate` + `DataRateLimits` as the predictable baseline; test `kVTCompressionPropertyKey_Quality` (and later `ConstantQualityFactor` on macOS 27+) empirically rather than combining quality + hard caps blindly (Hex showed a tight cap overrides quality). |
| **Passthrough audio vs. click-free cuts** | [editing.md](./editing.md) verified `AVAssetExportPresetPassthrough` ignores `AVMutableAudioMix` (hard cuts may click; copied AAC shifted ~11–15 ms at cuts). Matching-codec `HighestQuality` / `HEVCHighestQuality` + `AVMutableAudioMix` (or `AVAssetReader`+`AVAssetWriter`) kept video passthrough and re-encoded only audio in ~0.1–0.2 s for 10–21 s 4K/1440p clips. | Use pure passthrough only if hard cuts at pauses sound clean; otherwise use video-copy + audio-re-encode with short 5–15 ms fade ramps (verify video codec/hash stays copied at non-standard window resolutions). |
| **System picker vs. custom picker** | [capture.md](./capture.md) notes `SCContentSharingPicker` avoids separate Screen Recording TCC and macOS 15+'s recurring bypass prompt, but lacks arbitrary region/area selection. | Because [PRODUCT.md](../PRODUCT.md) asks only for screen or individual window selection (not arbitrary area), prefer **`SCContentSharingPicker`** first. |
| **CFR pacing vs. VFR** | ScreenCaptureKit is change-driven (VFR). `Hex`/`Scrawl` keep VFR with final-frame hold; `Snatch Cam`/`Glance` pace to exact CFR slots. | Prefer **CFR pacing** for Dysplay: required for smooth webcam motion over a static screen and safer for multi-cut editing/transcript alignment. Measure idle-frame size cost. |

---

## Unresolved Questions

### Product Decisions
1. **Minimum macOS version:** Require **macOS 26** (single `SpeechAnalyzer` path), or support **macOS 15** (adds `SFSpeechRecognizer` or CoreML fallback)?
2. **Single-window + webcam outside bounds:** Clamp the bubble inside the window, clip it at the edge, or switch to a display/area capture (which reveals surrounding windows)?
3. **Webcam mirror behavior:** Mirror preview only (Cap Studio default) or also mirror the recorded output (QuickRecorder)?
4. **Edited export file handling:** Replace the original MP4 in place after verifying the export (atomic swap), or write a separate edited copy?
5. **Cut-inside-a-word & cue rules:** When a cut slices through a word, drop it, keep majority side, or snap cuts to word boundaries? What minimum SRT cue duration (e.g., 0.7–1.0 s)?
6. **Subtitle output:** Emit `.srt` only by default, or both `.srt` and `.vtt`?
7. **Dysplay's own license:** Not specified in [PRODUCT.md](../PRODUCT.md). (Sticking strictly to MIT/Apache-2.0/BSD-3-Clause reuse keeps both open-source and proprietary options open; H.264/HEVC patent licensing for distribution is separate and unassessed.)

### Empirical Validation Needed (Before Locking Defaults)
- **Clipchamp benchmark:** Compare 30–60 s real screen-demo recordings (dense code, scrolling text, dark/light themes, 1440p/4K, 30/60 fps) against Clipchamp for text sharpness, file size/hr, and 1 s vs. 2 s GOP overhead.
- **Color pipeline:** Verify sRGB vs. Rec. 709 transfer tags (and P3/HDR display behavior) across QuickTime, Safari, Chrome, VLC, and Dropbox preview.
- **Compositing throughput:** Benchmark Core Image vs. Metal + `AVAssetWriter` at 4K/5K60 with simultaneous `SpeechAnalyzer` transcription (dropped frames, CPU/GPU/ANE/memory, thermals).
- **Capture sync & drift:** Measure 30–60+ min `SCStream` `.audio`/`.microphone` drift and output latency across built-in, USB, and Bluetooth/AirPods devices; verify `SCContentSharingPicker` + own-panel exclusion on macOS 26.
- **Multi-entry `elst` playback:** Test multi-segment passthrough MP4s in Chrome, Safari, Firefox (current + older), VLC, Windows players, Slack, and Dropbox preview; verify whether `HighestQuality`/`HEVCHighestQuality` + `AVMutableAudioMix` preserves video passthrough on arbitrary window dimensions (e.g., 1440×900) and verify hard-cut click audibility.
- **Dropbox temp files:** Confirm `FileManager.url(for:in:appropriateFor:create:)` stages outside the synced Dropbox folder on the same volume and does not trigger partial uploads or conflicted copies.
- **`SpeechAnalyzer` runtime:** Measure developer-vocabulary accuracy (and `AnalysisContext.contextualStrings`), cold/warm stop-tail latency, and whether `SpeechAnalyzer` works when Speech Recognition TCC is denied in System Settings.

---

## Empirical Validation (Phase 4 — Hardware Verified on macOS 26.7.3 arm64)

- **4K30 hardware recording & passthrough export (`ffprobe` verified on real captures):**
  - Video: `3840×2160` H.264 (`avc1`), `has_b_frames=0`, exact `30/1` CFR, `bt709` primaries + `bt709` matrix + `iec61966-2-1` (sRGB) transfer, ~2.4–2.64 Mb/s average bitrate (~18–20 MB/min at 4K30).
  - Audio: single 48 kHz stereo AAC-LC (`mp4a`) track at ~150–160 kb/s.
  - Multi-cut passthrough export: preserves `avc1`, `has_b_frames=0`, exact edited duration, and 48 kHz AAC audio; `EditingExportTests` verifies both H.264 (`avc1`) and HEVC (`hvc1`) passthrough + compatibility re-encode, atomic replacement, and best-effort rollback on failure (29/29 tests passing).
- **Default resolution:** `1080p` cap (`OutputResolution.p1080`) for compact everyday sharing, with `Native` one click away in Studio.
- **Voice Isolation:** `SCStreamConfiguration` inherits per-app macOS Microphone Mode (`AVCaptureDevice.activeMicrophoneMode`), exposed via `AVCaptureDevice.showSystemUserInterface(.microphoneModes)` in Settings so users get Apple's neural Voice Isolation without breaking Bluetooth/USB routing.
