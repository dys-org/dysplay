# Product Vision

A local-first Loom for macOS, without accounts, subscriptions, recording limits, or unnecessary production features.

Provide the recording simplicity of Microsoft Clipchamp while delivering better visual fidelity, reasonable file sizes, automatic local transcription, and lightweight post-recording cleanup.

## Core Experience

1. Open the application.
2. Select a screen or application window.
3. Position and resize a circular webcam overlay.
4. Start recording.
5. Present while transcription occurs in real time.
6. Stop recording.
7. Optionally trim or remove unwanted footage.
8. Access a finished video and transcript, ready to share.

## Functional Requirements

- Native macOS application using Swift and SwiftUI.
- Screen or individual application window recording.
- Movable, resizable circular webcam overlay composited into the recording.
- Camera and microphone selection.
- Simple recording controls.
- Automatic, real-time, on-device transcription.
- Single, broadly compatible MP4 output.
- Separate plain-text transcript and timestamped subtitle file.
- Configurable output directory, including Dropbox.
- Native macOS sharing and Finder integration.
- Optional post-recording file size reduction.

## Post-Recording Cleanup

Provide lightweight, intuitive editing tools for removing unwanted footage without requiring an external video editor.

- Preview the completed recording.
- Trim the beginning and end.
- Remove one or more sections from the middle.
- Undo editing operations before saving.
- Automatically update the transcript and subtitle timestamps to reflect edits.
- Preserve the original recording until the edited export succeeds.
- Avoid unnecessary re-encoding where technically feasible.

Editing is entirely optional. An unedited recording should be immediately available for sharing.

The editing interface should remain substantially simpler than a conventional video editor. Its purpose is recording cleanup, not video production.

## Recording Quality

Recording quality should be a product differentiator without introducing unnecessary configuration.

- Prioritize sharp text, code, and application interfaces.
- Preserve source aspect ratio and accurate colors.
- Produce reasonable file sizes without sacrificing noticeable visual quality.
- Use hardware-accelerated encoding where appropriate.
- Prefer direct compression during recording to avoid mandatory post-processing.
- Investigate H.264 and HEVC.
- Expose simple quality presets rather than individual encoding parameters.
- Validate quality against comparable Clipchamp recordings.

Specific encoding parameters should be determined through practical testing rather than predetermined optimization targets.

## Technical Direction

Prefer native Apple frameworks and modern macOS APIs.

Investigate ScreenCaptureKit, AVFoundation, VideoToolbox, Core Image, Metal, and SpeechAnalyzer.

Use Snatch Cam as a reference for native recording and real-time transcription. Investigate Anomaly's Hex, Scrawl, and Rune projects for relevant implementations and potential integration opportunities.

Apple's native transcription framework is the preferred initial direction. Hex integration is desirable if it provides meaningful benefits without introducing substantial complexity or required external dependencies.

Reuse existing open-source implementations where appropriate and license-compatible.

## Non-Goals

- Multitrack editing and advanced video production.
- Multiple simultaneous displays or cameras.
- Separate production-grade video tracks.
- Accounts, subscriptions, or cloud infrastructure.
- Proprietary sharing services.
- Artificial recording limits.
- Extensive encoding configuration.
- Cross-platform support.
- Premature optimization or speculative extensibility.

## Success Criteria

- Recording a narrated software demonstration is effortless.
- Webcam positioning requires minimal interaction.
- Text and interface details remain crisp.
- File sizes are practical for Dropbox and other file-sharing services.
- Recording does not noticeably interfere with normal desktop activity.
- Video and transcript are available shortly after stopping.
- Unwanted footage can be removed quickly without an external editor.
- Transcripts remain synchronized after editing.
- Core functionality works entirely offline once any required speech models are installed.
- The application remains focused, maintainable, and enjoyable to use.
