# Native Transcription & Hex Integration — Research

_Inspected 2026-12-18. Runtime probe on macOS 26.7.3 (arm64), CLT SDK 27.0. Source repos inspected at the commits listed under Sources._

## TL;DR & Recommendations

- **Use Apple `SpeechAnalyzer` + `SpeechTranscriber` as the primary engine.** It is native, on-device after model installation, has no one-minute session cap, returns finalized phrases plus per-run audio time ranges, and streams live results. It requires **macOS 26+** and `SpeechTranscriber.isAvailable == true` (Apple Silicon/ANE-class hardware).
- **On macOS 26 Intel/VM Macs, use `DictationTranscriber` as the same-framework fallback** (Scrawl and Snatch both ship this pattern). If Dysplay must support **macOS 15 or older**, `SpeechAnalyzer` alone sets **macOS 26 as the minimum**; the fallback options are `SFSpeechRecognizer` (on-device Dictation model, Speech Recognition permission, 1-minute task limit, lower accuracy) or a bundled CoreML model via FluidAudio/Parakeet or WhisperKit. That is a product decision, not a small compatibility shim.
- **Do not make Hex a dependency.** Current Hex (`anomalyco/hex`) is a Rust application, not a Swift library. It exposes a local HTTP API v2 and a TypeScript SDK, has no Swift package/XPC/URL scheme/App Intents, excludes its Apple Speech backend from the active catalog, gates timestamps behind a Labs flag, and its embedded helper distribution is not turnkey. Native `SpeechAnalyzer` is simpler and gives better structured timestamps.
- **Reuse MIT-licensed reference code where helpful:** Scrawl's `helper/Media.swift` and `helper/LiveTranscribe.swift` are the closest working implementation of SpeechAnalyzer batch + live word-timed transcription; Snatch Cam's `Transcription.swift` is a clean batch/write-transcript reference (but it transcribes **after** recording, not live). Apple's WWDC25 sample is also usable under its MIT-style sample license.
- **Persist a word-timed internal transcript and derive outputs from it.** Use final results for files; use volatile results only for the live UI. Keep word/token ranges (`CMTimeRange` → integer ms), phrase/segment ranges, and an immutable original timeline plus kept edit ranges. Emit `.txt` + `.srt` by default; `.vtt` is worth having if browser/HTML5 playback is a target. QuickTime and Dropbox preview do not reliably render sidecar SRT/VTT.
- **Validate empirically before locking choices:** technical/developer vocabulary WER, stop-tail latency, and CPU/ANE/memory/thermal impact while screen-recording and hardware-encoding simultaneously. Published benchmarks are conversational/LibriSpeech, not Dysplay's workload.

---

## 1. Apple SpeechAnalyzer vs SFSpeechRecognizer

### Verified API and availability

| | `SpeechAnalyzer` / `SpeechTranscriber` | `SFSpeechRecognizer` |
|---|---|---|
| Minimum OS | macOS 26.0, iOS 26.0, tvOS 26.0, visionOS 26.0 | macOS 10.15+ |
| Hardware | `SpeechTranscriber.isAvailable` checks hardware/capabilities; false on Intel Macs and some VMs. `DictationTranscriber` is the older-device fallback. | `supportsOnDeviceRecognition` varies by locale/device; on-device uses system Dictation model. |
| Model install | `AssetInventory`: system-managed assets, downloadable/shared, no app bundle | Dictation asset via System Settings; no `AssetInventory`; Speech Recognition permission required |
| Offline | Yes after assets installed; Apple's docs state transcriber modules do not send audio to Apple servers | Only with `requiresOnDeviceRecognition = true` and `supportsOnDeviceRecognition == true`; otherwise can use network |
| Duration | Documented long-form; no 1-minute cap | Header explicitly documents a **1-minute audio duration limit** per task; Scrawl chunks at silence to work around it |
| Timestamps | `Result.range` (`CMTimeRange`) for phrase; each run in `Result.text` can carry `audioTimeRange` (`CMTimeRange`) | `SFTranscriptionSegment.timestamp` / `duration` (seconds), word-like segments |
| Permissions | Microphone permission for mic capture; official sample does not request Speech Recognition permission (see caveat below) | `SFSpeechRecognizer.requestAuthorization` + `NSSpeechRecognitionUsageDescription`, required even with on-device recognition |

Local runtime probe (macOS 26.7.3, arm64):
- `SpeechTranscriber.isAvailable == true`
- `SpeechTranscriber.supportedLocales`: 30 locales (`en-*`, `de-*`, `es-*`, `fr-*`, `it-CH`, `ja-JP`, `ko-KR`, `pt-*`, `yue-CN`, `zh-*` on this machine)
- `DictationTranscriber.supportedLocales`: 54 locales
- `AssetInventory.maximumReservedLocales == 5`
- `en-US` resolved via `supportedLocale(equivalentTo:)` to `en-US`; status `.supported` before installation.

Counts and installed state vary by OS build/hardware; always resolve through `supportedLocale(equivalentTo:)` and compare BCP-47 identifiers, never assume `Locale.current`/`en_US` matches directly (Apple forum thread 790108).

### Core API surface (from SDK `arm64e-apple-macos.swiftinterface` and Apple docs)

- `SpeechTranscriber(locale:preset:)` or `(locale:transcriptionOptions:reportingOptions:attributeOptions:)`.
  - `TranscriptionOption`: `.etiquetteReplacements` only (no `.punctuation`; punctuation/casing are produced by default).
  - `ReportingOption`: `.volatileResults`, `.fastResults` (faster, less accurate), `.alternativeTranscriptions`.
  - `ResultAttributeOption`: `.audioTimeRange`, `.transcriptionConfidence`.
  - Presets include `.transcription`, `.transcriptionWithAlternatives`, `.progressiveTranscription`, `.timeIndexedTranscriptionWithAlternatives`, `.timeIndexedProgressiveTranscription`.
  - `Result`: `text: AttributedString`, `alternatives: [AttributedString]`, `range: CMTimeRange`, `resultsFinalizationTime: CMTime`, `isFinal: Bool`; results are delivered in order.
- `DictationTranscriber(locale:preset:)` / options: `.punctuation`, `.emoji`, `.etiquetteReplacements`; reporting: `.volatileResults`, `.alternativeTranscriptions`, `.frequentFinalization`; attributes: `.audioTimeRange`, `.transcriptionConfidence`; content hints: `.shortForm`, `.farField`, `.atypicalSpeech`, `.customizedLanguage(modelConfiguration:)`; presets include `.longDictation`, `.progressiveLongDictation`, `.timeIndexedLongDictation`.
- `SpeechAnalyzer` is an `actor`; `SpeechAnalyzer(modules:options:)` accepts `SpeechAnalyzer.Options(priority:modelRetention: .whileInUse/.lingering/.processLifetime)`.
- Live input: `AsyncStream<AnalyzerInput>` (or any `AsyncSequence` whose element is `AnalyzerInput`), `AnalyzerInput(buffer: AVAudioPCMBuffer)` or `AnalyzerInput(buffer:bufferStartTime: CMTime)`. Use `analyzer.prepareToAnalyze(in:)` to preheat, `start(inputSequence:)` to run, and `finalizeAndFinishThroughEndOfInput()` / `finalizeAndFinish(through:)` / `cancelAndFinishNow()` to finish/cancel. Terminating the input stream alone is documented not to finish the session.
- File input: `SpeechAnalyzer(inputAudioFile: AVAudioFile, modules:, finishAfterFile:)` or `start(inputAudioFile:finishAfterFile:)` / `analyzeSequence(from:)` handles format conversion for you.
- Buffer input: `bestAvailableAudioFormat(compatibleWith:)` after assets are installed; Apple docs state the analyzer **does not transparently resample/convert buffer input** to keep `CMTime` sample-accurate. Convert with `AVAudioConverter` (Apple sample sets `primeMethod = .none` to avoid timestamp drift). `prepareToAnalyze(in:)` reconfigures if actual format differs.
- `AnalysisContext.contextualStrings` (`[.general: [String]]`) biases recognition toward custom vocabulary; `DictationTranscriber` also supports `SFCustomLanguageModelData` / `SFSpeechLanguageModel.Configuration`.
- `SpeechDetector` is an optional VAD module (`sensitivityLevel`, `speechDetected`): useful for skipping silence, not required for transcription.

### Volatile vs finalized results and timestamps

- With `reportingOptions: [.volatileResults]`, a phrase is emitted repeatedly as it improves, then finalized (`isFinal == true`). Without `.volatileResults`, only final results arrive (Scrawl's live path uses final-only results and emits each as it arrives).
- `Result.range` gives the audio span of the phrase/segment. Add `attributeOptions: [.audioTimeRange]` to get `audioTimeRange` (`CMTimeRange`) on runs inside `result.text` (`AttributedString`). Scrawl and Snatch both iterate `result.text.runs`, read `run.audioTimeRange`, and treat each run's substring as a word/token. Confidence is available with `.transcriptionConfidence`.
- Apple also provides `AttributedString.rangeOfAudioTimeRangeAttributes(intersecting:)` to select text by time. The Speech attribute scope is `Codable` (`SpeechAttributes.DecodingConfiguration` / `EncodingConfiguration`) if persisting `AttributedString` directly; extracting to your own JSON model is simpler and more stable.
- **Granularity caveat:** word ranges are useful for playback synchronization, subtitle timing, and remapping edits, but they are not exact forced alignment to silence boundaries. `speech-analyzer-cli` explicitly warns not to interpret them as precise quiet-boundary times. For cuts, prefer cut points near word/pause boundaries or snap after the fact.
- **Punctuation/formatting:** SpeechTranscriber returns punctuated, cased text. It does not expose a punctuation toggle; `DictationTranscriber` does. There is no speaker diarization in either transcriber.
- **No speaker labels:** group paragraphs from sentence punctuation and pauses, or add diarization separately (FluidAudio has diarization; out of scope for Dysplay's narrated demo).

### Model installation and offline behavior

`AssetInventory` flow (verified in docs, Scrawl, Snatch, Hex, and Apple sample):
1. Build module with resolved locale (`SpeechTranscriber.supportedLocale(equivalentTo:)`).
2. Check `AssetInventory.status(forModules: [module])` → `.unsupported`, `.downloading`, `.supported` (downloadable), `.installed`.
3. `AssetInventory.assetInstallationRequest(supporting: [module])` returns `AssetInstallationRequest?`; call `downloadAndInstall()` and optionally observe `request.progress` (`Progress`). Repeated requests are consolidated and safe; it may return `nil` when assets are already present.
4. Reserve/release locale slots via `AssetInventory.reserve(locale:)` / `release(reservedLocale:)`; respect `maximumReservedLocales` (5 in local probe). Assets persist across launches and are shared across apps, though the system may unsubscribe unused assets.
5. Once installed, transcription is local/offline. Network is needed only for the Apple-managed asset download. Model files are not in the app bundle and their size is not published by Apple.

### Permissions caveat

Apple's sample project sets only `NSMicrophoneUsageDescription`, performs no `SFSpeechRecognizer.requestAuthorization`, and uses SpeechAnalyzer. Apple's documentation says the Speech Recognition permission section applies to server-based `SFSpeechRecognizer`; Hex's iOS implementation also comments that SpeechAnalyzer works on iOS 26+ without Speech Recognition authorization (verified with that permission denied). Conversely, Snatch Cam, Hex's macOS bridge, and `speech-analyzer-cli` still request/report Speech Recognition authorization. Treat **SpeechAnalyzer as not requiring Speech Recognition authorization** for the primary path, include microphone usage description, and empirically verify behavior when Speech Recognition is denied in System Settings. Include `NSSpeechRecognitionUsageDescription` only if shipping the `SFSpeechRecognizer` fallback.

### Long-form, latency, and accuracy

- **Long-form:** SpeechAnalyzer is designed for long-form audio; no 1-minute limit is documented. `SpeechTranscriber` is described as appropriate for normal conversation/general purposes; `DictationTranscriber` has explicit long-dictation presets.
- **Stop latency:** Scrawl's live helper streams 16 kHz PCM into a long-lived `SpeechAnalyzer` and, on stop, feeds the remaining WAV tail and waits up to 6 s (`TAIL_TIMEOUT`); its code comments say the analyzer keeps up with real time and the tail normally finishes in well under 100 ms once the model is loaded. That is implementation evidence, not a guarantee; cold model load can dominate a short recording.
- **Throughput/accuracy evidence (third-party; treat as directional):** Argmax's June 2025 benchmark on 10% of Earnings-22 (long-form conversational, M4 Mac mini, macOS 26 beta) reported SpeechTranscriber ~14.0% WER at ~70× real-time vs Whisper base.en ~15.2% / 111× and small.en ~12.8% / 35×. A 2026 independent LibriSpeech benchmark reported Apple SpeechAnalyzer 2.12% test-clean / 4.56% test-other vs Whisper Small 3.74% / 7.95%, ~3× faster than Small; legacy SFSpeechRecognizer 9.02% / 16.25%. None of these measure developer vocabulary/code terms.
- **Technical vocabulary:** no official developer-jargon benchmark. `AnalysisContext.contextualStrings` is the direct Apple mechanism for names, product terms, and code identifiers; DictationTranscriber additionally supports custom language models. Post-processing (e.g., vocabulary replacement, cleanup) may still be needed. Scrawl's docs explicitly note speech recognition mishears names/code terms.
- **Simultaneous recording/encoding:** no official CPU/ANE/memory figures. Apple docs note the system limits simultaneous analyses to a conservative number and throws `insufficientResources`. ScreenCaptureKit + VideoToolbox encoding compete for system media/ANE resources; measure on target Macs with real screen content and long recordings before committing quality presets.

### Fallback story

- **macOS 26+ Apple Silicon:** `SpeechTranscriber`; check `isAvailable`, fallback `DictationTranscriber` if false.
- **macOS 26 Intel/VM:** `SpeechTranscriber.isAvailable` is false; `DictationTranscriber` is the documented older-device module and is used by Scrawl on Macs/VMs without SpeechTranscriber. Test quality and latency there; it uses system Dictation models rather than the new long-form model.
- **macOS 15 or older:** SpeechAnalyzer APIs do not exist. Options:
  - `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`, `addsPunctuation = true`, `NSSpeechRecognitionUsageDescription`, Speech Recognition permission, and Dictation model present. Enforce chunking below the 1-minute task limit (Scrawl splits at silence and offsets timestamps; it also checks the Dictation model by recognizing 0.5 s of silence because `supportsOnDeviceRecognition` can be true before download). Accuracy is substantially lower than SpeechAnalyzer in published benchmarks. There are also reports of `SFSpeechRecognizer` recognition tasks never firing on macOS 26; avoid it on 26+.
  - Or add FluidAudio/Parakeet or WhisperKit as a bundled/downloaded CoreML fallback. That adds a Swift package, model download/storage, attribution obligations, and engine-selection complexity.

---

## 2. Hex, Scrawl, Rune, and Snatch Cam

| Repo (inspected commit) | SPDX | What it is | Transcription relevance |
|---|---|---|---|
| [anomalyco/hex](https://github.com/anomalyco/hex) `2b717b79df1c` | MIT | Current local voice dictation/meeting app; Rust + native shells | Owner of local HTTP API v2, GGUF speech models via `transcribe.cpp`, TypeScript SDK; Apple Speech bridge exists but is excluded from active catalog |
| [kitlangton/Hex](https://github.com/kitlangton/Hex) `3e300721b878` | MIT | Archived legacy Swift app (macOS 14+, Apple Silicon) | Uses WhisperKit + FluidAudio Parakeet, local app only; no SpeechAnalyzer; not maintained |
| [kitlangton/scrawl](https://github.com/kitlangton/scrawl) `706ea6e45ac4` | MIT | Capture/annotation app; Rust + Swift helper | **Best MIT reference:** Swift `helper/Media.swift` + `LiveTranscribe.swift` implement SpeechAnalyzer batch/live word timings, DictationTranscriber fallback, AssetInventory install, macOS 15 SFSpeech fallback; Rust `src/hex.rs` shows optional Hex local-API integration |
| [anomalyco/rune](https://github.com/anomalyco/rune) `5808945ae4ac` | MIT | Native Rust GPU-rendered UI framework | No speech/transcription/audio implementation; irrelevant to Dysplay transcription |
| [wesbos/snatch-cam](https://github.com/wesbos/snatch-cam) `c4a1df6a7bc1` | MIT | macOS 26 multi-source recorder (Apple Silicon + Intel) | `Sources/SnatchCore/Transcription.swift` uses SpeechAnalyzer **post-take**, writes word-timed JSON/SRT/TXT; good output/model reference, **not real-time** |
| [anomalyco/transcribe.cpp](https://github.com/anomalyco/transcribe.cpp) | MIT | ggml speech inference for 16+ model families | Hex's inference engine; Rust/C++ integration, not a Swift-native choice |
| [argmaxinc/argmax-oss-swift](https://github.com/argmaxinc/argmax-oss-swift) (WhisperKit repo redirects here) | MIT | On-device Speech AI SDK (WhisperKit) | Alternative fallback; CoreML Whisper models (model repo MIT) |
| [ggerganov/whisper.cpp](https://github.com/ggerganov/whisper.cpp) `c331e9ca30b5` | MIT | C/C++ Whisper inference | Alternative fallback; C bridging; Metal/CoreML; experimental word timestamps |
| [FluidInference/FluidAudio](https://github.com/FluidInference/FluidAudio) `7c22cc6131a6` | Apache-2.0 | Swift SPM audio AI (Parakeet, VAD, diarization) | Best Swift alternative for macOS <26 or model choice; CoreML Parakeet on ANE |
| [simonw/speech-analyzer-cli](https://github.com/simonw/speech-analyzer-cli) `c8855f53712c` | MIT | CLI for SpeechAnalyzer + SRT/VTT/JSON | Reference for permission handling, SRT/VTT cueing, word-JSON shape |
| Apple sample (`BringingAdvancedSpeechToTextCapabilitiesToYourApp`) | Apple sample license (MIT-style) | WWDC25 sample app | Reference for `SpeechAnalyzer`, `AssetInventory`, buffer conversion, volatile UI |

### How Hex actually transcribes

- **Current Hex (`anomalyco/hex`)** does not use SpeechAnalyzer as its production engine. Its catalog uses GGUF models through `transcribe.cpp`; default English model is Parakeet Unified English (`src/transcription/artifacts.rs`, `definitions.rs`; ~731 MB Q8_0, listed with `~163x` and `1.60` WER metadata in Hex's catalog). Parakeet v3 (~740 MB) is multilingual; Whisper large-v3-turbo (~886 MB) is multilingual. A dormant Apple Speech FFI bridge exists (`src/apple_speech.swift` + `src/apple_speech.rs`) and an iOS SpeechAnalyzer implementation exists (`ios/HEXMobile/AppleSpeechTranscriber.swift`), but the desktop native catalog excludes `apple_speech` (`models.rs` test; `docs/specs/local-transcription-service.md` lines 318–321; SDK README). Hex downloads models on demand and does not ship weights.
- **Legacy Hex (`kitlangton/Hex`)** is a Swift TCA app using WhisperKit and FluidAudio Parakeet (`Hex/Clients/TranscriptionClient.swift`, `ParakeetClient.swift`, `HexCore/Package.swift` + Xcode SPM refs). It is archived, Apple Silicon-only, macOS 14+, and not a reusable library or SpeechAnalyzer implementation.
- **Scrawl** uses Apple SpeechAnalyzer by default; optional `"transcriber": "hex"` talks to Hex's local API. Scrawl's client requests no timestamps, so it receives text only (no word times); it cuts speech islands and spreads words by length with `estimated: true`. It falls back to Apple on any Hex failure. It also supports `"transcriber": "command"` for an external JSON transcript command.
- **Snatch Cam** uses Apple SpeechAnalyzer for its `apple` provider (`AppleTranscriber` in `Sources/SnatchCore/Transcription.swift`): `SpeechTranscriber` with `.audioTimeRange`, `AssetInventory.assetInstallationRequest(...).downloadAndInstall()`, `AVAudioFile`, `SpeechAnalyzer(modules:)`, `start(inputAudioFile:finishAfterFile:true)`, then collects runs. `PostTake.swift` runs it after a take finishes, along with title/segments, and writes `transcript.json`, `transcript.srt`, `transcript.txt`. It is not real-time; it also offers cloud providers and still requests Speech Recognition permission in its Permissions UI.

### Does Hex expose an integration surface?

| Surface | Verified state | Fit for Dysplay |
|---|---|---|
| HTTP local API v2 | Running app publishes owner-only `local-api.json` in `~/Library/Application Support/hex` (legacy `voice-control`) with `port`, `token`, `apiVersion`; `Authorization: Bearer <token>`; endpoints `GET /health`, `GET /capabilities`, `GET /models`, `POST /models/{id}/prepare`, `POST /transcriptions`, `POST /processing`, plus `/streams/*` | Usable from Swift via URLSession if user already runs Hex, but requires external app + model + auth discovery; not self-contained |
| `POST /transcriptions` timestamps | `?timestamps=segment|word`; **Labs › Timestamps in API transcripts, off by default**; off → `403 timestamps-disabled`; Apple backend segment-only; GGUF model may support word or segment only (`422 unsupported-timestamps`) | Gives real segment/word times only for GGUF models and only when user enables Lab; not reliable as a product dependency |
| Live `/streams` | Running desktop app only (embedded service reports `"streams": false`); 16 kHz mono f32le/s16le; SSE `partial`/`segment`/`final`; **word timings are not sent**; only one stream; uses currently loaded GGUF dictation model; no model switching/download | Segment-level live text only; still lacks word timings and depends on Hex being open with a streaming GGUF model |
| `hex transcribe <file>` CLI | Reads audio/video, prints transcript text; `--model`/`--language`/`--json` exists for control reply but no timed/word output; works with Hex stopped by spawning an embedded service | Text-only; not useful for synchronized subtitles/edits |
| TypeScript SDK `@kitlangton/hex` | MIT, ESM, Node ≥20.3; supports Promise/Effect, `create({command})`, `connect()`, timestamps option; bundled native helper **not published**, signed consumer distribution unverified | No Swift SDK; would require spawning/owning a helper or reimplementing HTTP client |
| URL scheme / XPC / App Intents / shared Swift package | None found in source/docs; Hex is standalone app + localhost HTTP + CLI + TypeScript SDK | No native embed route |
| `hex-service service --embedded` | Stdio lease + localhost bearer API; final-only `POST /transcriptions`; no streams; packaged helper distribution still planned/unverified | Large Rust binary + model downloads; final-only; not worthwhile for Dysplay |

**Recommendation:** implement SpeechAnalyzer directly in Swift. If Hex support is revisited, treat it as an **optional user-installed external engine** behind a feature preference, not a required dependency, and do not rely on its Apple Speech or word-timestamp paths. If code reuse is desired, adapt Scrawl (MIT) or Snatch Cam (MIT) with attribution rather than linking Hex's Rust backend. Hex's iOS/macOS Apple Speech code can be read for patterns (asset reservation, final/volatile handling), but it is not packaged as a Swift library.

### Licensing details

- All repos listed above are MIT except **FluidAudio: Apache-2.0** and the **Apple sample: Apple sample-code license (MIT-style, © 2025 Apple)**. Apple's Speech framework itself is proprietary/system-provided.
- Model licenses are separate from code:
  - Hex Parakeet v2/v3 GGUF: **CC-BY-4.0**; Parakeet Unified English: **NVIDIA Open Model License**; Whisper large-v3-turbo: **MIT**; Orukeet: CC-BY-SA-4.0; Fluid Speech Pro: CC-BY-4.0. Hex downloads on demand and publishes notices in `THIRD_PARTY_NOTICES.md`. If Dysplay bundles or downloads any model itself, keep the model card attribution/license.
  - FluidAudio Parakeet CoreML models (`FluidInference/parakeet-tdt-0.6b-v3-coreml`, `...-v2-coreml`): Hugging Face metadata says **CC-BY-4.0** (despite FluidAudio's general README saying MIT/Apache-2.0; check each model card). Legacy Hex's Parakeet target comment cites ~650 MB.
  - WhisperKit model repo `argmaxinc/whisperkit-coreml` and OpenAI Whisper weights: **MIT**.
  - Apple-managed assets are not redistributed in the app and are governed by system/OS terms.

---

## 3. Output Formats and Internal Transcript Representation

### `.txt`, `.srt`, `.vtt` compatibility

| Format | Strengths | Limits |
|---|---|---|
| `.txt` | Universal; plain transcript for reading/search | No timing; derive paragraphs from segments/pauses |
| `.srt` | Broadest player/editor compatibility (VLC, most editors, YouTube uploads, many web platforms); simple `HH:MM:SS,mmm` cues | Not natively supported by HTML5 `<track>`; QuickTime Player does not reliably load external SRT (needs an embedded subtitle track); Dropbox web preview does not reliably show sidecar SRT |
| `.vtt` (WebVTT) | Native HTML5 `<track>` format, CSS styling/voice tags; works in browsers and VLC | Not a native external file for QuickTime Player; Dropbox preview not reliable; still plain text |

Recommendation: generate cues once in memory and emit **`.srt` by default** (or both `.srt` and `.vtt` if cheap; they share timing/text). Do not promise Dropbox preview subtitles or QuickTime external SRT playback. Snatch groups words into cues at roughly 42 chars / 3.5 s / >0.7 s pause / sentence punctuation; `speech-analyzer-cli` groups by sentence punctuation plus word/character/duration caps. Either approach is reasonable; keep cue text free of `-->`/blank-line issues (VTT also requires escaping `&`, `<`, `>`).

### Internal representation for clean post-recording editing

Minimum model needed:
- **Word/token timings:** `text`, `startMs`, `endMs`, optional `confidence`; integer milliseconds derived from `CMTime` on the **original recording timeline**. Each token should carry any attached punctuation/whitespace rules so text reconstructs without drift.
- **Phrase/segment timings:** `startMs`, `endMs`, text; useful for paragraph breaks and natural subtitle grouping. Apple gives both `Result.range` and run-level `audioTimeRange`; keep both or derive segments from runs.
- **Metadata:** locale/language, engine (`speech-analyzer` / `dictation` / `sfspeech`), model/asset version if available, `estimated` flag for any non-measured times, original duration, creation date.
- **Edit state:** keep the immutable original transcript and a list of kept intervals (trim head/tail, removed middle ranges) in original-time coordinates; derive final video timestamps and transcript/subtitle/GOP mapping from that, rather than destructively rewriting text. Preserve original until export succeeds (already a PRODUCT requirement). Undo/redo is simply editing this list.
- **Persistence:** a JSON sidecar (or app-managed project file) with the word/segment records is sturdier than relying on `AttributedString` serialization; the Apple Speech attribute scope is `Codable`, but a small schema is easier to migrate and to map across edits. Snatch uses `transcript.json` + `transcript.srt` + `transcript.txt`; Scrawl uses `TranscriptData { source, model, text, segments, words, estimated, missing }`.
- **Editing semantics:** after removing intervals, remap every kept word/segment by subtracting removed duration before its start. Drop tokens fully inside removed ranges; handle words straddling a cut explicitly (prefer spacing cuts at word/pause boundaries or trim partial tokens). Rebuild txt/paragraphs and SRT/VTT cues from the remapped kept tokens. Keep the original edit list until export succeeds so the transcript can be re-derived if timing is corrected.
- **Speaker/paragraph breaks:** no diarization from Apple's transcribers. Store optional speaker later if added; for now paragraph breaks from sentence boundaries/pauses are enough. Do not expose estimated word times as precise alignment.

### Mic-only vs mic + system audio

- Dysplay's narrated demonstration use case is **mic narration**. Transcribing the mic-only stream is simpler, cleaner, and avoids music/app sounds/other voices polluting transcript and timestamps.
- If system audio is later transcribed, SpeechAnalyzer takes one stream and has no per-source labels. Either mix mic-dominant + system audio (risk: system audio/silence/music degrades recognition) or run a separate analyzer for system audio and merge timelines (risk: concurrency limits/`insufficientResources`, duplicate speech). Keep mic-only as the default; system audio transcription is a separate feature, not needed for the core loop.
- ScreenCaptureKit system audio is a separate capture path from the microphone; microphone permission is still required for narration. If video is captured to MP4 separately, ensure audio clock/start timestamps align with the video timeline before remapping edits.

---

## 4. Alternative On-Device Swift Libraries (brief context)

| Option | License / models | Where it beats/complements SpeechAnalyzer | Costs |
|---|---|---|---|
| **FluidAudio / Parakeet** ([FluidAudio](https://github.com/FluidInference/FluidAudio), Parakeet CoreML) | Apache-2.0; Parakeet models CC-BY-4.0 | Works on macOS 15+ (legacy Hex targets macOS 14 and links FluidAudio); Parakeet 0.6B runs on ANE, strong accuracy/speed, streaming variants (Parakeet EOU), VAD/diarization available; Hex uses Parakeet-derived GGUF models with vocabulary support | Adds SPM dependency + hundreds-of-MB model download/storage; model license attribution; API/model management; test macOS version/ANE compatibility |
| **WhisperKit / Argmax OSS Swift** | MIT; Whisper models MIT | Supports older macOS (macOS 14+), many languages/model sizes (tiny ~40 MB to large-v3-turbo ~626 MB), SPM/CoreML, streaming CLI/server | Lower accuracy than Apple on published clean/conversational benchmarks and often slower; model download/storage; more configuration; Whisper hallucination/filler risk requires tuning |
| **whisper.cpp** | MIT; Whisper models MIT | Portable C++, Metal/CoreML acceleration, VAD, offline; useful if needing non-Swift reuse or very small models | C bridging, model files, experimental word timestamps, more integration work than native Speech or Swift SPM options |
| **SFSpeechRecognizer** | Apple system | No extra package; macOS 15 fallback; speech recognition permission/Dictation asset already on system | 1-minute per-task limit, permission, lower accuracy, chunking complexity, reported macOS 26 reliability issues; not preferred on macOS 26+ |

**Takeaway:** SpeechAnalyzer should be the default. Only add FluidAudio/Parakeet if Dysplay must support macOS <26, needs speaker diarization, or empirical testing shows SpeechAnalyzer misses developer vocabulary/accuracy targets. WhisperKit is a secondary fallback/benchmarking option, not a default.

---

## 5. Verified vs Assumptions / Unverified

### Verified (direct source/docs/runtime inspection)

- macOS 26 `SpeechAnalyzer`/`SpeechTranscriber` API surface, availability annotations, options, result structs, `audioTimeRange` attribute, `AssetInventory` installation/reservation APIs, and `DictationTranscriber` options (SDK swiftinterface + Apple DocC + WWDC25 sample).
- Local probe counts/availability/`maximumReservedLocales` on macOS 26.7.3 arm64.
- Scrawl's working SpeechAnalyzer batch/live code, DictationTranscriber fallback, SFSpeech macOS 15 fallback, Hex local API client, and `estimated` flags.
- Snatch Cam's SpeechAnalyzer `AppleTranscriber`, post-take pipeline, and `transcript.json`/`.srt`/`.txt` output; it is not live.
- Hex local API v2 discovery/auth, `/transcriptions` timestamp Lab gate, `/streams` limits/no-word-timings, Apple Speech excluded from catalog, embedded helper final-only/no streams, TypeScript-only SDK.
- Legacy Hex uses WhisperKit + FluidAudio and is archived; Rune has no transcription code.
- Exact repo licenses and model-card licenses listed above; Apple sample license text.
- SFSpeechRecognizer documented 1-minute audio limit and permission requirements (headers/docs).

### Assumptions / Unverified (needs empirical validation)

- **Technical/developer vocabulary accuracy** of SpeechTranscriber on code identifiers, acronyms, product names, and screen-demo narration. No public benchmark covers this; contextual strings may help but are untested here.
- **Simultaneous load:** CPU/ANE/GPU/memory/thermal impact and recording quality while ScreenCaptureKit captures/encodes video and SpeechAnalyzer transcribes live; no official or measured figures for this combination. Test target Apple Silicon and Intel Macs at intended resolutions/FPS.
- **Stop-tail latency and reliability:** Scrawl's under-100 ms comment is implementation observation; measure cold/warm stop latency and long recordings (multi-hour) on target hardware, plus behavior when model load is still in progress.
- **SpeechAnalyzer permission behavior:** official sample and Hex iOS say no Speech Recognition auth is needed, while several shipping apps still request it; verify under denied Speech Recognition TCC in a signed Dysplay-like bundle.
- **Intel macOS 26 fallback:** `DictationTranscriber` availability/quality on Intel Macs is supported by Scrawl comments and third-party reports, not run on this arm64 machine.
- **Dropbox/QuickTime/player behavior** for sidecar captions changes over time; verify current Dropbox web preview and QuickTime versions before promising playback. Standards facts (HTML5 WebVTT support, SRT not native) are verified.
- **Hex API stability/performance:** v2 API and Labs gates are current at inspected commit; behavior may change across Hex releases. Word timing quality for GGUF models and Apple Speech catalog availability are version-dependent. `/streams` no-word-timing limit is explicit in current docs.
- **Apple asset size/storage and locale breadth** are OS/hardware-dependent and not published by Apple; the local counts are only one machine snapshot.

---

## Sources

### Apple

- SpeechAnalyzer: https://developer.apple.com/documentation/speech/speechanalyzer
- SpeechTranscriber: https://developer.apple.com/documentation/speech/speechtranscriber
- SpeechTranscriber.Result / ReportingOption / Preset / audioTimeRange: https://developer.apple.com/documentation/speech/speechtranscriber/result , https://developer.apple.com/documentation/speech/speechtranscriber/reportingoption , https://developer.apple.com/documentation/speech/speechtranscriber/preset , https://developer.apple.com/documentation/speech/speechtranscriber/resultattributeoption/audiotimerange
- DictationTranscriber: https://developer.apple.com/documentation/speech/dictationtranscriber
- AssetInventory: https://developer.apple.com/documentation/speech/assetinventory
- AnalysisContext: https://developer.apple.com/documentation/speech/analysiscontext
- bestAvailableAudioFormat: https://developer.apple.com/documentation/speech/speechanalyzer/bestavailableaudioformat(compatiblewith:)
- Asking permission: https://developer.apple.com/documentation/speech/asking-permission-to-use-speech-recognition
- WWDC25 277: https://developer.apple.com/videos/play/wwdc2025/277/
- Sample article + code: https://developer.apple.com/documentation/speech/bringing-advanced-speech-to-text-capabilities-to-your-app (zip: https://docs-assets.developer.apple.com/published/e40c20fc5641/BringingAdvancedSpeechToTextCapabilitiesToYourApp.zip)
- Forum locale matching: https://developer.apple.com/forums/thread/790108
- Local SDK swiftinterface: `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/System/Library/Frameworks/Speech.framework/Versions/A/Modules/Speech.swiftmodule/arm64e-apple-macos.swiftinterface`
- SFSpeech headers: `/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/System/Library/Frameworks/Speech.framework/Versions/A/Headers/SFSpeechRecognizer.h`, `SFSpeechRecognitionRequest.h`, `SFTranscriptionSegment.h`

### Repos / code

- Hex current: https://github.com/anomalyco/hex — `src/local_api.rs`, `src/local_api/timestamps.rs`, `src/apple_speech.rs`, `src/apple_speech.swift`, `src/transcription/models.rs`, `src/transcription/definitions.rs`, `src/transcription/artifacts.rs`, `src/transcription/transcript.rs`, `src/control/cli/transcribe.rs`, `docs/specs/local-transcription-service.md`, `docs/streams.md`, `docs/transcript-cli.md`, `sdk/typescript/README.md`, `THIRD_PARTY_NOTICES.md`
- Hex legacy: https://github.com/kitlangton/Hex — `Hex/Clients/TranscriptionClient.swift`, `Hex/Clients/ParakeetClient.swift`, `HexCore/Package.swift`, `Hex.xcodeproj/project.pbxproj`
- Scrawl: https://github.com/kitlangton/scrawl — `helper/Media.swift`, `helper/LiveTranscribe.swift`, `src/transcribe.rs`, `src/live_transcribe.rs`, `src/hex.rs`, `src/model.rs`, `docs/keyframes-and-text.md`
- Snatch Cam: https://github.com/wesbos/snatch-cam — `Sources/SnatchCore/Transcription.swift`, `Sources/SnatchCore/PostTake.swift`, `Sources/SnatchCore/Providers.swift`, `Sources/SnatchCam/Permissions.swift`, `docs/transcripts.md`
- Rune: https://github.com/anomalyco/rune — no speech/transcription implementation found
- Argmax/WhisperKit: https://github.com/argmaxinc/argmax-oss-swift (WhisperKit redirect), model repo https://huggingface.co/argmaxinc/whisperkit-coreml
- FluidAudio: https://github.com/FluidInference/FluidAudio — README, `LICENSE`; Parakeet models https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml , https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml
- whisper.cpp: https://github.com/ggerganov/whisper.cpp
- speech-analyzer-cli: https://github.com/simonw/speech-analyzer-cli — `Sources/SpeechAnalyzerCLI/AppleTranscriber.swift`, `Sources/SpeechAnalyzerCore/Formatter.swift`
- transcribe.cpp: https://github.com/anomalyco/transcribe.cpp

### Benchmarks / format references

- Argmax benchmark (Apple vs WhisperKit): https://www.argmaxinc.com/blog/apple-and-argmax
- Independent LibriSpeech benchmark: https://get-inscribe.com/blog/apple-speech-api-benchmark.html
- HTML5 captions/WebVTT (MDN): https://developer.mozilla.org/en-US/docs/Web/Media/Guides/Audio_and_video_delivery/Adding_captions_and_subtitles_to_HTML5_video
- Dropbox community on sidecar subtitles: https://community.dropbox.com/en/discussion/527829/stream-videos-using-srt-subtitles-within-dropbox
- QuickTime external subtitle limitation (Apple Community): https://discussions.apple.com/thread/251525082
