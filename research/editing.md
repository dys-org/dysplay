# Lightweight Editing and Transcript Synchronization

Research for Dysplay's optional post-recording cleanup. Scope: non-destructive edit model and undo, editing preview, export without unnecessary re-encoding, audio at cuts, atomic output, and transcript/subtitle synchronization.

**Empirical environment:** macOS 26.7.3, Apple M4, Swift 6.4, AVFoundation; tests used synthetic 30 fps H.264/HEVC MP4s with 2 s GOPs and `ffmpeg`/`ffprobe` for frame/audio validation. Unless stated otherwise, findings are from local tests on that machine, not guarantees for older macOS releases.

## TL;DR & Recommendations

1. **Model edits as kept ranges over the original asset.** Keep a sorted, non-overlapping list of kept `CMTimeRange`s (or deleted ranges and derive the complement). Store it beside the recording; never mutate the original. Use snapshot-based undo through Foundation `UndoManager`, coalesced around committed trims/cuts rather than every drag tick.
2. **Preview with `AVMutableComposition`.** Insert kept ranges into a composition and play that in `AVPlayer`, rebuilding/replacing the `AVPlayerItem` on committed edits. Do not skip deleted ranges with a periodic time observer: seeking near cuts is slower, less exact, and prone to audio glitches/stalls.
3. **Default export: `AVMutableComposition` + `AVAssetExportPresetPassthrough`.** On macOS 26.7.3 this was frame-accurate without re-encoding H.264 and `hvc1` HEVC from VideoToolbox (no B-frames), including multiple non-keyframe cuts. It writes multi-entry MP4 edit lists (`elst`) and stores hidden pre-roll GOP packets. This is fast (tens to a couple hundred ms for 10–21 s 1440p/4K samples) but creates player-compatibility risk and is **not** suitable for HEVC with B-frames in the tested case.
4. **Do not trust passthrough audio for click-free cuts.** Passthrough copies AAC packets and ignores `AVMutableAudioMix`; cuts are hard. For audible ramps/crossfades, either (a) use `AVAssetExportPresetHighestQuality` / `AVAssetExportPresetHEVCHighestQuality` with `AVMutableAudioMix` on a matching source where video remains passthrough and only audio is re-encoded, or (b) use `AVAssetReader` + `AVAssetWriter` to copy video and re-encode AAC. Option (b) worked cleanly for H.264/HEVC without B-frames and preserved edit lists; it glitched/lost frames with B-frame sources in our tests.
5. **Make HEVC MP4 use `hvc1`, not `hev1`.** `hev1`-tagged HEVC reported `AVAsset.isPlayable == false`, and AVAssetExportSession re-encode presets failed (`-11838` / OSStatus `-16976`). Remuxing/tagging as `hvc1` made it playable and exports worked. HEVC with B-frames (`libx265`) corrupted across multiple composition segments, even keyframe-aligned; single-range trim worked.
6. **Ship a full hardware re-encode fallback** for incompatible sources/players or HEVC B-frames. On an M4 base with synthetic 30 fps content, native-size re-encode measured ~129 fps at 1440p and ~60 fps at 4K (≈70 s for 5 min 1440p; ≈150 s for 5 min 4K; ≈3.5 / ≈7.5 min for 15 min). Use **1–2 s GOPs** in recordings; shorter GOPs reduce hidden pre-roll overhead and improve cut/seek behavior.
7. **Generate transcript/SRT timestamps from word-level original times**, not by editing existing SRT cues. Store words with original `start`/`end`, remap through kept ranges, split cues/words at cut boundaries, enforce minimum cue duration, then renumber. Transcript alignment should use the actual exported timeline (frame-rounded cuts for re-encode; requested cuts for verified edit-list export; audio-copy cuts can differ slightly at AAC frames).
8. **Write to a same-volume temporary file, validate, then atomically replace.** Use `FileManager.replaceItemAt` (same volume required) or an atomic rename; keep the original until success. For Dropbox, prefer a same-volume replacement/temp directory outside the synced folder if possible, or verify that the chosen temp naming is ignored; do not write a half-finished final-named file into a synced folder.
9. **Skip smart cutting for v1 and keep text-based editing out of scope.** `PRODUCT.md` does not require selecting words to cut. Native smart-cut (re-encode only partial GOPs) is substantially more complex than passthrough + fallback and is not an AVFoundation public API. LosslessCut implements it with ffmpeg and still calls it experimental / not for all files.

## 1. Edit List / Undo Model and Preview

### 1.1 Data model

- Represent the timeline as `[CMTimeRange]` in source time, sorted and normalized:
  - clamp to `[0, sourceDuration]`; drop zero/negative ranges;
  - merge overlapping/adjacent ranges;
  - represent empty result as "no kept media" (disallow export or export failure UI).
- Store the edit list in a small sidecar (e.g. `edits.json`) next to the recording or in the library database, keyed by recording id; the original MP4 and original transcript remain untouched. Derive deleted ranges as the complement only for UI/rendering.
- Keep an immutable `EditState` value (kept ranges, selected cut, optional title) as the unit of undo. Snapshots are simpler and safer than replaying individual handle deltas, especially after normalization/merging.
- Inverse mapping (edited time → source time) is also needed for player playhead restoration after an edit; use the same cumulative kept-range math as the transcript mapping.

### 1.2 Undo with `UndoManager`

- Use Foundation's `UndoManager` and SwiftUI's `@Environment(\.undoManager)` ([docs: EnvironmentValues.undoManager](https://developer.apple.com/documentation/swiftui/environmentvalues/undomanager), [UndoManager](https://developer.apple.com/documentation/foundation/undomanager)). The environment value is `nil` when a context does not support undo; skip registration when nil.
- Register whole-state undo on committed operations: trim gesture end, cut insertion/removal, undo/redo. Call `setActionName(...)` so menu items read "Undo Trim", "Undo Remove Section". Group continuous drags with `beginUndoGrouping()`/`endUndoGrouping()` or by committing only on gesture end. Do not register every frame of a drag.
- Keep the model/controller owned by the view or store; `registerUndo(withTarget:handler:)` should reference that object. Guard against no-op state changes. Clear/reset undo history when opening a different recording.
- `UndoManager` handles Cmd-Z/Shift-Cmd-Z integration and action names; file persistence of the edit list is separate (save sidecar on commit/debounced).

### 1.3 Preview: composition playback vs observer seeking

| Approach | How it works | Pros | Cons |
|---|---|---|---|
| **Composition preview (recommended)** | Build an `AVMutableComposition` by inserting each kept `CMTimeRange` of the original video/audio track at cumulative offsets; assign to `AVPlayerItem`/`AVPlayer` ([AVMutableComposition](https://developer.apple.com/documentation/avfoundation/avmutablecomposition)) | Matches export timeline; native A/V sync; smooth playback/scrubbing; same range math as export; handles non-keyframe cuts through AVFoundation's own edit/decoding handling; no per-frame seek logic | Rebuild cost when cuts change (only rebuild on commit, not drag); mutating the composition in a live player item can glitch, so replace the item or pause/seek; seeking still has CoreMedia preroll behavior |
| **Observer seek skipping** | Keep the original `AVPlayerItem`; periodic/ boundary time observer watches playback and calls `seek` past deleted ranges | No composition rebuild; toggling a cut is just data; full original stream loaded | Not frame-exact; visible/audible pre-roll before seek; frequent seeks cause stalls/audio glitches; bad for scrubbing across multiple cuts; rapid toggle/undo racing with seek callbacks; duplicate code paths for preview vs export |

Player seek is not free: Snatch Cam uses `seek(to:toleranceBefore: .zero, toleranceAfter: .zero)` for exact seeks and still has custom segment/offset handling (`Sources/SnatchCore/TakesView.swift`). Rune's recent changelog documents exact AVPlayer seeks while playing losing targets and 1–3 s backwards dips due to CoreMedia timebase preroll, with custom retry/floor/recreate logic (`changelog/unreleased/2026-12-07-macos-avplayer-seek-floor-and-preroll-stall.md`). Observer-skipping multiplies those issues at every cut.

Recommended preview behavior:
- On committed edit: pause, rebuild composition with kept ranges, replace `AVPlayerItem`, seek to mapped playhead (clamped to nearest kept media), resume only if it was playing.
- During handle drag: preview the source/original trim range or a lightweight overlay, not a rebuilt multi-cut composition on every pointer event.
- Use exact-tolerance seeks for cut navigation; expose a small buffer around cut points if immediate seek stability is a problem.
- If a custom GPU preview is ever added (as Clip does for crop/zoom/background), use a pure `source_time(editedTime) -> sourceTime` mapping (see Clip `src/export.rs` symbols `source_time`/`source_at`) and a single source-time decoder; that is more work than Dysplay's cleanup scope needs.

## 2. Export Without Unnecessary Re-Encoding

### 2.1 Verified AVFoundation behavior on macOS 26.7.3

Test source: 1280×720, 30 fps, 12 s, H.264/HEVC with 2 s keyframes; representative kept ranges `[(0, 2.537), (5.213, 8.517), (8.813, 12.0)]` (three kept segments; non-keyframe starts and ends). Output frames were compared by decoded-frame MD5 against the source; MP4 `elst` entries were inspected with `ffprobe -v trace`.

| Source codec / encoding | Result with `AVMutableComposition` + `AVAssetExportPresetPassthrough` |
|---|---|
| H.264, VideoToolbox, no B-frames (`h264_videotoolbox`, `has_b_frames=0`) | **Exact** requested decoded frames (e.g. 271 displayed frames; runs `[0..76]`, `[157..255]`, `[265..359]`), duration within one frame tolerance; video and audio packets copied; multi-entry `edts/elst` written |
| H.264, libx264, 2 B-frames | Multi-segment passthrough decoded exact requested frames in a 720p test (270 frames); single-range trim exact |
| HEVC, VideoToolbox, no B-frames, **`hvc1` tag** | **Exact** decoded frames and durations; `AVAsset.isPlayable == true`; multi-entry edit lists; works at 720p, 1440p, 4K |
| HEVC, libx265, B-frames, `hvc1` | **Broken across multiple segments**: ffmpeg reports `Could not find ref with POC...` / `Error constructing the frame RPS`; missing/incorrect frames; keyframe-aligned 2-segment test still reported duplicate POC. Single-range trim (non-keyframe) decoded exact 180 frames. AVAssetReader+Writer remux also corrupted |
| HEVC, `hev1` sample entry | Passthrough export still produced a file, but `AVAsset.isPlayable == false`; AVAssetExportSession re-encode presets failed with `AVFoundationErrorDomain -11838` / underlying `-16976`. Retagging to `hvc1` made it playable and all presets worked |

Other verified details:
- **Non-keyframe cuts are not snapped to the previous keyframe by AVFoundation.** It stores the preceding GOP packets and uses multiple edit-list entries to hide them; decoded output presented the exact requested source frames. This matches LosslessCut issue [#3057](https://github.com/mifi/lossless-cut/issues/3057), which states: *"Apple's AVFoundation writes exactly these files when it exports without re-encoding."*
- **Hidden pre-roll is real storage overhead.** In the odd-cut H.264 12 s test, the output exposed 271 video frames but the track's sample table contained 317 video samples (~46 hidden frames / ~1.53 s at 30 fps, with 2 s GOPs). Shorter GOPs reduce this overhead.
- **ffmpeg/ffprobe raw packet reads of multi-`elst` files are odd.** `ffprobe` reported `nb_frames=317` but `nb_read_packets=379` (duplicate/overlapping packets around edits), and decoded output was still correct in normal playback. This is consistent with the known ffmpeg demuxer seeking/read behavior around multi-entry edit lists (see #3057).
- `AVAssetExportSession` with `AVAssetExportPresetHighestQuality` on a **matching H.264 source** behaved as passthrough for video (identical video stream hash/length to `Passthrough`) while re-encoding audio when an `AVMutableAudioMix` was attached. On `HEVC` source, `HighestQuality` transcoded video to H.264; `HEVCHighestQuality` preserved the HEVC video stream and re-encoded audio in the 720p test. Do not assume preset names are codec-preserving without checking output codec/hash.

### 2.2 Edit-list (`elst`) compatibility

- **Apple ecosystem:** Verified locally with AVFoundation/QuickTime-style playback and decoded output; LosslessCut #3057 also reports AVFoundation and QuickLook play such files frame-accurately. The same issue notes iOS Photos plays back but scrubs wrongly, and ffmpeg-based players seek incorrectly within roughly a GOP before a cut.
- **Firefox:** Mozilla bug [#1735300](https://bugzilla.mozilla.org/show_bug.cgi?id=1735300) *"Firefox does not respect mp4 edit list media start time"* was `RESOLVED FIXED` on 2026-08-01 (aligning presentation with Chrome/edit-list-aware tooling). Older installed Firefox versions may still misrender.
- **Chrome/Safari/MSE:** W3C media-source issue [#377](https://github.com/w3c/media-source/issues/377) documents divergent empty-edit (`media_time = -1`) behavior between engines and MSE/non-MSE playback. This is adjacent evidence that edit-list behavior is not uniform across browsers, not a direct test of multi-entry edits.
- **Dropbox preview, Slack, Windows players, VLC, QuickTime Player on other versions:** **Unverified locally.** Multi-entry `elst` support is a real compatibility risk. Do not ship passthrough-only output for "broadly compatible MP4" without testing the target clients; keep a full hardware re-encode fallback (or re-encode when compatibility mode is enabled).

### 2.3 Smart cutting / smart rendering

- LosslessCut is the best reference for the ffmpeg approach:
  - `src/renderer/src/smartcut.ts` `needsSmartCut`: find the next keyframe at/after the desired start; if the cut is not exactly on a keyframe, mark a smart cut.
  - `src/renderer/src/hooks/useFfmpegOperations.ts` (`cutMultiple` / `cutEncodeSmartPartWrapper`): if the start is non-keyframe, re-encode only from the desired start up to the next keyframe (matching source codec, bitrate ×1.2, B-frame count), copy from the keyframe onward (`keyframeCut`), then concatenate; if the whole segment lies between two keyframes, encode the whole segment. LosslessCut docs call it experimental and not working for all files; its docs recommend placing cut points on keyframes and note lossless cuts cannot start at non-keyframes.
- **Native AVFoundation/VideoToolbox equivalent:** There is no public "smart render" API. Implementing it natively requires decoding/encoding only a partial GOP with encoder settings matched to the source, managing B-frame reordering/PTS, matching color/bitrate/profile/level, concatenating with stream-copied GOPs, and handling audio edit lists/priming. That is high complexity and quality-seam risk for a cleanup feature.
- **Recommendation:** Do not build native smart cut initially. With a 1–2 s recording GOP, passthrough + edit lists already cuts without video re-encode; use hardware re-encode as fallback. Revisit smart cut only if recording GOPs cannot be kept short or file-size overhead proves significant.

### 2.4 GOP / keyframe interval lever

- Passthrough can present an exact cut point using edit lists, but must retain packets from the previous keyframe (hidden in storage). Worst-case hidden data per **non-keyframe kept-segment start** is roughly one GOP. In the 12 s / 2 s GOP / 3-segment test, ~46 hidden frames (~17% of stored video samples) were retained for two non-keyframe starts.
- A **1–2 s keyframe interval** is a good default for recordings:
  - cuts require at most ~1–2 s of hidden pre-roll (and usually less at 1 s);
  - seeking/preview and edit-list seek bugs affect a narrower window;
  - bitrate/file-size cost versus 2 s GOP must be measured in the recording-quality tests (screen content compresses well; keyframe overhead may be modest but is not measured here).
- Keep the recording encoder's real-time settings B-frame-free for maximum passthrough/remux compatibility. H.264 with B-frames passed passthrough in our tests, but HEVC with B-frames broke; avoiding B-frames also simplifies audio/video edit behavior.

### 2.5 Audio at cut points

Verified:
- With `AVAssetExportPresetPassthrough`, audio AAC packets are copied, not re-encoded. Edit lists hide AAC priming/pre-roll and select the displayed ranges. There is no crossfade/ramp at cut boundaries.
- `AVMutableAudioMix` attached to a passthrough export was **ignored**: setting track volume to `0.25` produced the identical audio stream hash and size as the unmodified passthrough output.
- In a noise-audio test, decoded audio interiors matched the source sample-for-sample, but the second and third kept segments began about **11–15 ms later** than requested relative to the video edit points (AAC frame/edit-list rounding). Treat copied-audio cut timing as approximate; verify with actual recordings. Any hard splice can click/pop if the waveform is not near zero at the cut.
- `AVAssetExportPresetHighestQuality` + `AVMutableAudioMix` on a matching H.264 source:
  - video stream hash/length stayed identical to passthrough (video not re-encoded);
  - audio was re-encoded and the 0.25 gain was applied (decoded RMS ratio 0.248);
  - wall time was ~0.206 s vs ~0.065 s passthrough for a 21 s 1440p export, and ~0.113 s vs ~0.061 s for a 10 s 4K export.
- `AVAssetExportPresetHEVCHighestQuality` + `AVMutableAudioMix` on a 720p `hvc1` HEVC source preserved the video stream hash and re-encoded audio. `AVAssetExportPresetHighestQuality` on HEVC transcoded video to H.264 (avoid if HEVC output is desired). Behavior at arbitrary/non-preset dimensions needs verification.
- `AVAssetReader` + `AVAssetWriter` remux path (video track output `outputSettings: nil` + `shouldOptimizeForNetworkUse` / writer input with source format hint; audio decoded to PCM via `AVAssetReaderAudioMixOutput`, mixed, encoded to AAC):
  - preserved the exact video frames and multi-entry edit lists for H.264 VT and `hvc1` HEVC VT sources (verified 720p and 1440p);
  - applied an audio mix (including gain) and produced a continuous AAC track;
  - did **not** work reliably with B-frame sources in testing: H.264 B-frame remux lost/glitched one frame around a cut; libx265 B-frame HEVC remained corrupt. Use only for known B-frame-free sources, or full re-encode.
- Relevant reference implementation: Hex `crates/capture/helper/Mux.swift` uses `AVMutableComposition` + `AVAssetReader`/`AVAssetWriter` with video output settings `nil` (copy) and audio mix/AAC encode.

**Recommendation:** default passthrough if temporary audio clicks from hard cuts are acceptable and chosen cuts land near pauses; otherwise use the video-copy + audio-re-encode path (preset + `AVMutableAudioMix`, or reader/writer) with short 5–15 ms fade-in/out ramps at each splice. Only re-encode video when source codec/B-frames/edit-list compatibility require it.

### 2.6 Hardware re-encode speed on Apple Silicon

Measured on Apple M4 (base), macOS 26.7.3, 30 fps synthetic `testsrc2` source, VideoToolbox hardware encoders, no effects or camera compositing:

| Workload | Time | Rate | Extrapolated 5 min (9000 frames) | Extrapolated 15 min (27000 frames) |
|---|---:|---:|---:|---:|
| AVAssetExportSession native-size videoComposition re-encode, 1440p, 900 frames (30 s) | 6.95 s | ~129 fps | ~70 s | ~3.5 min |
| AVAssetExportSession native-size videoComposition re-encode, 4K, 450 frames (15 s) | 7.54 s | ~60 fps | ~150 s | ~7.5 min |
| AVAssetExportSession `AVAssetExportPreset1920x1080`, 1440p→1080p, 630 frames (21 s) | 2.88 s | ~219 fps | ~41 s | ~2.1 min |
| AVAssetExportSession `AVAssetExportPreset1920x1080`, 4K→1080p, 300 frames (10 s) | 1.42 s | ~211 fps | ~43 s | ~2.1 min |
| ffmpeg `h264_videotoolbox` transcode, 1440p, 900 frames | 6.96 s | ~129 fps | ~70 s | ~3.5 min |
| ffmpeg `hevc_videotoolbox` transcode, 1440p, 900 frames | 7.34 s | ~123 fps | ~73 s | ~3.7 min |
| ffmpeg `h264_videotoolbox` transcode, 4K, 450 frames | 7.62 s | ~59 fps | ~153 s | ~7.6 min |
| ffmpeg `hevc_videotoolbox` transcode, 4K, 450 frames | 7.92 s | ~57 fps | ~159 s | ~7.9 min |

Compare passthrough: 21 s 1440p export took ~0.05–0.07 s (passthrough), 10 s 4K ~0.06–0.10 s (plus audio-only re-encode overhead above). Cap's own benchmark notes (`CapSoftware/Cap` `crates/export/EXPORT-FINDINGS.md`) report ~250–290 fps at 1080p and ~106–175 fps at 4K for their full render+encode pipeline on a real recording; use that as an order-of-magnitude cross-check. Results vary significantly with machine (M4 Pro/Max faster), bitrate, content complexity, and thermal state.

### 2.7 Atomic output and Dropbox

- Write to a temporary file on the **same volume** as the destination, then atomically replace/rename after export finishes and validates (duration, tracks, frame count, audio presence, optional short decode check). `FileManager.replaceItemAt(_:withItemAt:backupItemName:options:)` is documented to replace safely and requires same-volume locations; the docs recommend obtaining a temporary URL on the destination volume via `FileManager.url(for:in:appropriateFor:create:)` ([Apple docs](https://developer.apple.com/documentation/foundation/filemanager/replaceitemat(_:withitemat:backupitemname:options:))).
- Keep the original recording intact until the export succeeds. On failure/cancel, delete the temp file; never leave a partial file at the final name. If replacing an existing final file, retain the replacement backup/original until verification.
- **Dropbox caveat:** a temp file written inside a synced Dropbox folder can itself be uploaded/synced while incomplete, causing wasted bandwidth or conflicted copies; Dropbox's supported "ignored" mechanism is per-file/folder (`com.dropbox.ignored` / Do Not Sync, [Dropbox Help: ignored files](https://help.dropbox.com/sync/ignored-files)), and its help notes that some application temp patterns (e.g. Office `~$`/`.~`) are not synced ([Dropbox Help: files not syncing](https://help.dropbox.com/sync/files-not-syncing)). We did **not** verify that arbitrary hidden or `.tmp` names are ignored. Prefer staging in a same-volume temporary/replacement directory outside the Dropbox folder (so Dropbox only sees the final rename), or verify the chosen ignored-file strategy on the target Dropbox client.

## 3. Transcript and Subtitle Synchronization

### 3.1 Why word-level timings matter

- Apple's `SpeechAnalyzer`/`SpeechTranscriber` with `.audioTimeRange` reports per-run `CMTimeRange`s. Snatch Cam's `AppleTranscriber` requests `attributeOptions: [.audioTimeRange]`, iterates `result.text.runs`, and stores each word's `start`/`end` (`Sources/SnatchCore/Transcription.swift`, `Transcript.Word`). Hex does the same in `crates/capture/helper/Media.swift` (`analyzerTranscribe`, `words.append(["t0": ..., "t1": ..., "text": ...])`); Scrawl exposes measured word timings via its helper (`src/helper.rs`). See Apple's WWDC25 session [Bring advanced speech-to-text to your app with SpeechAnalyzer](https://developer.apple.com/videos/play/wwdc2025/277/).
- With only coarse segment/SRT timings, a cut inside a cue cannot be split accurately: you must either drop the whole cue or stretch/trim text and drift. Word times let you drop words that were deleted, rebuild cue text from surviving words, split a cue at the cut, and regenerate SRT from the *edited* timeline.
- Snatch Cam's SRT generator (`Transcription.swift` `srt()`) is a useful baseline cue builder: ~42 characters, ~3.5 s max cue, break on >0.7 s pauses, sentence-ending punctuation; sequential cue numbers in `HH:MM:SS,mmm --> HH:MM:SS,mmm` format. Generate SRT after remapping words, not by editing the original SRT.

### 3.2 Time remapping

Given normalized kept ranges `[(s_i, e_i)]` over source duration, sorted by source time, let `o_i = sum_{j<i}(e_j - s_j)` be the edited start of kept range `i`. For a source time `t`:

```
if s_i <= t < e_i:
    edited(t) = o_i + (t - s_i)
else if t < first s_i:
    edited(t) = 0
else if t >= last e_i:
    edited(t) = totalEditedDuration
else (inside a deleted gap):
    clamp to the nearest kept boundary
```

For a source range `[a, b]` (a word or cue), intersect with each kept range `[s_i, e_i]`. Each non-empty intersection maps to `[o_i + (max(a,s_i)-s_i), o_i + (min(b,e_i)-s_i)]`. This naturally splits a word/cue that spans a cut into one piece per surviving side; drop pieces whose intersection is empty.

- **Cut inside a word:** choose a policy. Recommended default: keep the word on both surviving sides if both intersections exceed a small threshold (e.g. 30–50 ms), or keep only the side containing the majority of the word; do not duplicate the word in the plain-text transcript (keep text based on the dominant side or merge with neighbor). Since Dysplay's UI can also snap cuts to nearby silence/word boundaries (optional), document the chosen policy and keep it deterministic.
- **Cut inside a cue:** split the cue into sub-cues using the words in each overlap; if the cue has no word timings (legacy/coarse transcript), interpolate the split proportionally by time or drop partial cues. Cap's `map_captions_to_edited_timeline` in `crates/project/src/caption_timing.rs` is a tested reference: it maps each caption/word intersection through timeline mappings (`map_time_range_within_mapping`), rebuilds text from mapped words, assigns split ids (`::edl` suffix), clamps word duration (`MAX_CAPTION_WORD_DURATION`), sorts by start, and synchronizes captions after timeline edits.
- **Cue text:** rebuild from surviving words with single-space normalization; trim leading/trailing spaces; avoid duplicated punctuation/spaces at joins (e.g. a cut deleting the word between `"hello"` and `"."`). For plain text, join surviving cues/words into paragraphs; preserve original sentence punctuation where present.

### 3.3 SRT generation rules after edits

- Rebuild cues from remapped words using the same length/pause/sentence rules as Snatch Cam; then post-process:
  - drop empty cues; ensure `end > start` (skip or merge zero/negative duration);
  - enforce a minimum cue duration (e.g. 0.7–1.0 s; tune by testing; extend into following/preceding silence only if no overlap and within edited duration);
  - sort by start, then resolve overlaps (trim previous cue end to next start; if resulting cue is too short, merge into a neighbor or drop);
  - clamp to `[0, editedDuration]`;
  - renumber cues sequentially from 1; format timestamps `HH:MM:SS,mmm`; write UTF-8 (match player compatibility; CRLF vs LF is generally tolerated, verify target players).
- Keep a separate plain-text transcript by joining surviving words/cues; do not derive it from whitespace-sensitive heuristics on the original text.
- **Align to the actual exported video timeline:** for verified passthrough video, video cuts are frame-accurate via edit lists, so use requested `CMTime` cut points (rounded to the asset's frame grid for display). For full re-encode, round cut boundaries to frame boundaries and remap using those frame-rounded times. For copied-audio passthrough, audio cuts measured ~11–15 ms off at AAC frame boundaries in one test; that is below a video frame and likely irrelevant for subtitles, but if exact A/V alignment matters, either re-encode audio or derive cut points from the exported file's edit list rather than the requested ranges. Never remap using keyframe-snapped times for AVFoundation passthrough, because video output is not keyframe-snapped (unlike raw ffmpeg keyframe-cut behavior).

### 3.4 Edge cases checklist

- Empty transcript / no speech; words with missing/zero timestamps; coarse fallback words (`SnatchCam.withCoarseWords` spreads words evenly when only segment text exists).
- Cuts at 0 or at end; deleting all media; adjacent/merged kept ranges; multiple cuts within one cue.
- Gaps/pauses across a cut; pause longer than cue threshold after remap; cue that becomes tiny after a cut.
- Punctuation/space joins; sentence capitalization after merge; duplicate words if a cut splits a word (keep policy consistent).
- Cue text reflow after split: don't reuse old cue character counts; re-run cue builder on mapped words.
- Subtitle/SRT timestamps must be non-overlapping and non-decreasing; renumber after all splitting/merging.
- File naming/writing: transcript files should be written atomically and only after edit/export succeeds; keep original transcript alongside original recording until edited export succeeds.

### 3.5 Text-based editing scope

`PRODUCT.md` does not mention selecting transcript words to cut or edit text. Treat text-based editing as **out of scope / non-goal**. Keeping word-level timings in the transcript data model makes it possible later without a schema migration, and supporting cut snapping to word/sentence boundaries is optional UI polish, not required behavior.

## 4. Reference Implementations and Licensing

All repository metadata/license files were checked via GitHub API and local clone on 2026-12; commit hashes are the inspected `HEAD`s.

| Repository | Commit | License (SPDX) | Relevant files / symbols | What it contributes / caveats |
|---|---|---|---|---|
| [wesbos/snatch-cam](https://github.com/wesbos/snatch-cam) | `c4a1df6` | **MIT** | `Sources/SnatchCore/Transcription.swift` (`Transcript.Word`, `AppleTranscriber`, `withCoarseWords`, `srt()`); `Sources/SnatchCore/Recovery.swift` (`finalizeMovie`, passthrough export, temp file + `FileManager.replaceItemAt`); `docs/editing.md`; `Sources/SnatchCore/TakesView.swift` (AVPlayer exact seek) | Word-level SpeechAnalyzer transcript + SRT builder; passthrough finalization and atomic replacement pattern. Explicitly does **not** cut/edit files ("nothing is ever cut"); no multi-cut UI. |
| [anomalyco/hex](https://github.com/anomalyco/hex) | `2b717b7` | **MIT** | `crates/capture/helper/Media.swift` (`Media.trim` single-range `AVAssetExportPresetPassthrough`; `analyzerTranscribe` with `audioTimeRange` words; `shrink`); `crates/capture/helper/Mux.swift` (`AVMutableComposition` + `AVAssetReader`/`AVAssetWriter`, video copy + AAC audio mix) | Native reference for video-copy/audio-encode remux and SpeechAnalyzer word timings. Trim helper is single start/end range only; no multi-segment edit list UI. |
| [kitlangton/scrawl](https://github.com/kitlangton/scrawl) | `706ea6e` | **MIT** | `src/helper.rs` (SpeechAnalyzer measured word timings); `docs/export-and-retention.md`; `helper/Export.swift` (AVAssetReader → Core Image/Core Graphics → AVAssetWriter re-render) | Shows full-frame re-render export and word timing capture; no multi-cut/edit-list path. |
| [anomalyco/rune](https://github.com/anomalyco/rune) | `5808945` | **MIT** | `crates/rune-media-av/src/video/macos/playback.rs`; `crates/rune-media-av/src/video/virtual_plan.rs`; `changelog/unreleased/2026-12-07-macos-avplayer-seek-floor-and-preroll-stall.md` | Native macOS AVPlayer/AVAssetReader playback reliability: documents exact seek stalls, preroll/timebase issues, retry/floor logic. Useful for preview robustness, not editing. |
| [anomalyco/clip](https://github.com/anomalyco/clip) | `c7e1d9b` | **No license file / GitHub reports none** (all rights reserved; do not copy code) | `src/export.rs` (`Plan`, `segments`, `length`, `source_time`/`source_at`, `audio_composition`); `src/pipeline.rs` (GPU render + AVAssetReader decode + AVAssetWriter encode) | Clean reference for edited↔source time mapping and full re-encode pipeline; shares only patterns, not code. |
| [CapSoftware/Cap](https://github.com/CapSoftware/Cap) | `a370ed6` | **AGPL-3.0** for most content (custom `LICENSE`; `cap-camera*` / `scap-*` crates **MIT**; `crates/rnnoise` BSD-3-Clause; verify per-repo before reuse) | `crates/project/src/caption_timing.rs` (`map_captions_to_edited_timeline`, `map_time_range_within_mapping`, `synchronize_captions`, `MAX_CAPTION_WORD_DURATION`); `crates/export/EXPORT-FINDINGS.md`; `crates/export/src/mp4.rs` (staged temp output + persist, full re-encode); `apps/mobile-ios/CapKit/Sources/CapKit/SegmentWriter.swift` | Tested caption timing projection/splitting algorithm; export benchmark data; atomic staged output and full hardware render/encode reference. AGPL copyleft: reference only unless Dysplay's distribution is AGPL-compatible. |
| [mifi/lossless-cut](https://github.com/mifi/lossless-cut) | `89a3d70` | **GPL-2.0** | `src/renderer/src/smartcut.ts` (`needsSmartCut`, `getCodecParams`); `src/renderer/src/hooks/useFfmpegOperations.ts` (`cutMultiple`, `cutEncodeSmartPartWrapper`); `docs/troubleshooting.md`; issue [#3057](https://github.com/mifi/lossless-cut/issues/3057) | Smart-cut algorithm, keyframe-cut limits, edit-list proof-of-concept and known player/seeking issues. GPL-2.0 copyleft: reference only; not code-reuse compatible with closed-source. |

Apple documentation / official references:
- [AVAssetExportSession](https://developer.apple.com/documentation/avfoundation/avassetexportsession), [AVMutableComposition](https://developer.apple.com/documentation/avfoundation/avmutablecomposition), [AVAssetReader](https://developer.apple.com/documentation/avfoundation/avassetreader), [AVAssetWriter](https://developer.apple.com/documentation/avfoundation/avassetwriter), [AVMutableAudioMix](https://developer.apple.com/documentation/avfoundation/avmutableaudiomix)
- [FileManager.replaceItemAt](https://developer.apple.com/documentation/foundation/filemanager/replaceitemat(_:withitemat:backupitemname:options:))
- [SwiftUI EnvironmentValues.undoManager](https://developer.apple.com/documentation/swiftui/environmentvalues/undomanager), [UndoManager](https://developer.apple.com/documentation/foundation/undomanager)
- [WWDC25: Bring advanced speech-to-text to your app with SpeechAnalyzer](https://developer.apple.com/videos/play/wwdc2025/277/)
- [Apple Developer Forums: making MP4 with AVMutableComposition/AVAssetExportSession, edit-list masking](https://developer.apple.com/forums/thread/50358) (snippet; page was behind a verification wall when fetched)
- [LosslessCut issue #3057: frame-accurate lossless cuts using MP4 edit lists](https://github.com/mifi/lossless-cut/issues/3057)
- [Mozilla bug 1735300: Firefox edit-list media start time](https://bugzilla.mozilla.org/show_bug.cgi?id=1735300)
- [W3C media-source issue #377: empty edit handling under MSE](https://github.com/w3c/media-source/issues/377)
- [Dropbox Help: ignored files](https://help.dropbox.com/sync/ignored-files), [Dropbox Help: files not syncing](https://help.dropbox.com/sync/files-not-syncing)

License summary:
- **MIT** (reuse allowed with copyright/license notice): Snatch Cam, Hex, Scrawl, Rune.
- **AGPL-3.0** (network copyleft; avoid copying into non-AGPL app): Cap (except MIT camera/scap crates and BSD-3-Clause rnnoise).
- **GPL-2.0** (copyleft; reference only): LosslessCut.
- **No license** (no reuse permission): Clip.

## 5. Verified Findings vs Assumptions / Unverified Gaps

### Verified (local tests or direct source/docs)
- `AVMutableComposition` + `AVAssetExportPresetPassthrough` on macOS 26.7.3 handles multiple kept `CMTimeRange`s with non-keyframe starts/ends by keeping pre-roll GOP packets and writing multi-entry `elst` edit lists; decoded output is frame-accurate to requested ranges for H.264 and `hvc1` HEVC VideoToolbox (no B-frames), at 720p/1440p/4K.
- H.264 with B-frames worked for multi-segment passthrough in one 720p test; HEVC with B-frames (`libx265`) was corrupt across multiple segments (RPS/POC decode errors, missing frames), even keyframe-aligned; single-range trim worked.
- `hev1` HEVC is not playable by AVFoundation and AVAssetExportSession re-encode presets fail; `hvc1` retag makes it playable and working.
- Passthrough copies audio AAC packets; `AVMutableAudioMix` does not apply under `AVAssetExportPresetPassthrough`. Matching-source `HighestQuality` + audio mix preserved H.264 video passthrough while re-encoding audio; `HEVCHighestQuality` + mix preserved HEVC video stream on a 720p test. Copied-audio segment starts measured ~11–15 ms late relative to requested cuts in a noise-audio test.
- `AVAssetReader` + `AVAssetWriter` video copy + PCM/AAC audio remux preserved exact video frames/edit lists for B-frame-free H.264/HEVC VT but glitched/lost a frame with B-frame sources.
- Hardware re-encode rates on M4 base/synthetic 30 fps: ~129 fps 1440p native, ~60 fps 4K native, ~211–219 fps when scaling to 1080p (5 min 1440p ≈70 s, 5 min 4K ≈150 s).
- Cap `caption_timing.rs` implements caption projection through edited timeline mappings, splitting captions per mapping and rebuilding from mapped words; Snatch Cam/Hex/Scrawl use `SpeechAnalyzer` `.audioTimeRange` for word timings and Snatch Cam generates SRT from words.
- `FileManager.replaceItemAt` requires same-volume locations and is designed for safe replacement; Dropbox supports per-file/folder ignore marking and documents some temp-file patterns as unsynced.

### Assumptions / unverified (needs empirical validation before shipping)
- **Cross-player compatibility of multi-entry `elst`:** Chrome, Safari, Firefox (current and older versions), VLC, Windows players, Dropbox preview, Slack preview, and QuickTime variants were not tested with our multi-segment outputs. Firefox's edit-list media-start bug was fixed in 2026 but deployed versions vary; MSE behavior differs from native playback. Test real exports on target clients or keep full re-encode fallback.
- **OS-version dependence:** all AVFoundation behavior above is from macOS 26.7.3 on M4. Older macOS versions may differ in passthrough/preset/edit-list/HEVC behavior; gate or test on minimum supported macOS.
- **Building `hvc1` output:** verify Dysplay's own AVAssetWriter recording output uses `hvc1` (not `hev1`) and enforce it when muxing HEVC.
- **B-frame freedom of real recordings:** verify VideoToolbox/AVAssetWriter settings keep B-frames off (or explicitly disable frame reordering) for both H.264/HEVC; if a source ever has B-frames, validate passthrough and remux behavior or fall back to full re-encode.
- **Audio click audibility and exact alignment:** hard-cut click severity depends on content/phase; 5–15 ms ramps and audio re-encode quality need listening tests on real speech recordings. The 11–15 ms copied-audio offset was measured on one synthetic AAC setup and may vary by encoder/priming/frame alignment.
- **`AVAssetExportPresetHighestQuality`/`HEVCHighestQuality` + audio mix at arbitrary resolutions/aspect ratios:** only a limited set of dimensions tested; verify video remains passthrough (not transcoded, especially HEVC → H.264) and audio is actually re-encoded on real recordings. Keep output-codec/hash validation.
- **GOP tradeoff for 1 s vs 2 s:** hidden pre-roll reduction and file-size increase were not benchmarked on real screen recordings; measure with the recording quality validation. Smart-cut complexity/benefit estimate is based on reference implementations, not a native prototype.
- **Dropbox temp-file behavior:** arbitrary hidden/`.tmp` filenames are not confirmed ignored; verify on Dropbox desktop. A same-volume temp directory outside the synced folder is recommended but should be tested for atomic replace behavior and Dropbox visibility.
- **Undo/UI details:** exact `UndoManager` grouping/coalescing behavior in SwiftUI views and drag gestures, and whether the model/controller is retained as expected, must be verified in the app implementation. Minimum SRT cue duration and cut-splitting word policy are product choices not specified in `PRODUCT.md`.
