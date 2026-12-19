import AppKit
import AVKit
import DysplayCore
import SwiftUI

struct EditorView: View {
    let record: RecordingRecord
    @Bindable var controller: RecordingController

    @Environment(\.undoManager) private var undoManager
    @State private var session: EditorSession?
    @State private var cutSelection: ClosedRange<Int64>?
    @State private var showTranscript = true

    var body: some View {
        Group {
            if let session {
                editorContent(session)
            } else {
                ProgressView("Loading recording…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: EditorReloadKey(id: record.id, updatedAt: record.updatedAt)) {
            session?.teardown()
            cutSelection = nil
            let next = EditorSession(record: record, store: controller.store)
            session = next
            await next.load()
        }
        .onDisappear {
            session?.teardown()
        }
    }

    @ViewBuilder
    private func editorContent(_ session: EditorSession) -> some View {
        VStack(spacing: 0) {
            headerBar(session)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    videoStage(session)
                    cleanupPanel(session)
                    exportBar(session)

                    if let error = session.errorMessage {
                        StatusBannerView(message: error, isError: true)
                    } else if let status = session.statusMessage {
                        StatusBannerView(message: status, isError: false)
                    }

                    transcriptSection(session)
                }
                .padding(24)
            }
        }
    }

    private func headerBar(_ session: EditorSession) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.record.title)
                    .font(.headline)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text("\(session.record.width)×\(session.record.height)")
                    Text("·")
                    Text(session.record.preset.displayName)
                    if let size = session.videoFileSize {
                        Text("·")
                        Text(size)
                    }
                    if session.record.includesWebcam {
                        Text("· Webcam")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                controller.revealInFinder(session.record)
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }

            ShareFileButton(urls: [session.record.outputPaths.videoURL])
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func videoStage(_ session: EditorSession) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black)

            if session.isLoading {
                ProgressView()
                    .controlSize(.large)
            } else if session.videoFileExists {
                PlayerLayerView(player: session.player)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "film")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Video file is missing from \(session.record.outputPaths.directory.lastPathComponent).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxHeight: 420)
        .frame(maxWidth: .infinity)
    }

    private func cleanupPanel(_ session: EditorSession) -> some View {
        let controlsDisabled = session.isLoading || session.isExporting || controller.isExporting(recordID: session.record.id)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    session.togglePlayPause()
                } label: {
                    Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!session.videoFileExists || controlsDisabled)

                Text("\(TimeFormatting.preciseMs(session.currentEditedTimeMs)) / \(TimeFormatting.preciseMs(session.editedDurationMs))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.primary)

                Spacer()

                Button {
                    toggleCutSelection(for: session)
                } label: {
                    Label(cutSelection == nil ? "Mark Section to Cut" : "Cancel Cut", systemImage: "scissors")
                }
                .disabled(!session.videoFileExists || controlsDisabled)

                ControlGroup {
                    Button {
                        undoManager?.undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .help("Undo (⌘Z)")
                    .disabled(!(undoManager?.canUndo ?? false) || controlsDisabled)

                    Button {
                        undoManager?.redo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .help("Redo (⇧⌘Z)")
                    .disabled(!(undoManager?.canRedo ?? false) || controlsDisabled)
                }
                .controlGroupStyle(.navigation)

                if session.hasPendingEdits {
                    Button("Reset") {
                        cutSelection = nil
                        session.resetEdits(undoManager: undoManager)
                    }
                    .disabled(controlsDisabled)
                }
            }

            TimelineView(
                durationMs: session.videoDurationMs,
                editState: session.currentVideoEdits,
                playheadSourceMs: session.currentSourceTimelineMs,
                cutSelection: $cutSelection,
                onSeekSourceMs: { sourceMs in
                    session.seek(toSourceTimelineMs: sourceMs)
                },
                onCommitTrim: { startMs, endMs in
                    session.commitTrim(startMs: startMs, endMs: endMs, undoManager: undoManager)
                }
            )
            .disabled(controlsDisabled)

            if let cut = cutSelection {
                HStack(spacing: 12) {
                    Image(systemName: "scissors")
                        .foregroundStyle(.red)
                    Text("Cut \(TimeFormatting.preciseMs(cut.lowerBound)) – \(TimeFormatting.preciseMs(cut.upperBound)) (\(TimeFormatting.preciseMs(cut.upperBound - cut.lowerBound)))")
                        .font(.callout.monospacedDigit())
                    Spacer()
                    Button("Cancel") {
                        cutSelection = nil
                    }
                    .disabled(controlsDisabled)
                    Button("Remove Section", role: .destructive) {
                        session.commitRemoveSection(
                            startMs: cut.lowerBound,
                            endMs: cut.upperBound,
                            undoManager: undoManager
                        )
                        cutSelection = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(controlsDisabled)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .surfacePanel()
    }

    private func exportBar(_ session: EditorSession) -> some View {
        let exportBusy = session.isExporting || controller.isExporting(recordID: session.record.id)
        let controlsDisabled = session.isLoading || exportBusy
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if session.hasPendingEdits {
                    let removedMs = max(0, session.videoDurationMs - session.editedDurationMs)
                    Text("Unsaved edits · \(TimeFormatting.preciseMs(removedMs)) removed")
                        .font(.callout.weight(.medium))
                } else {
                    Text("Ready to share · drag trim handles or mark a section to clean up")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Toggle("Compatibility re-encode (slower, avoids edit-list quirks)", isOn: Bindable(session).compatibilityReencode)
                    .font(.caption)
                    .toggleStyle(.checkbox)
                    .disabled(controlsDisabled)
            }

            Spacer()

            if exportBusy {
                ProgressView()
                    .controlSize(.small)
            }

            Button("Save Copy") {
                cutSelection = nil
                Task {
                    let updated = await controller.runExport(for: session.record.id) {
                        await session.export(disposition: .saveCopy(), undoManager: undoManager)
                    }
                    if let updated {
                        controller.updateRecordAfterExport(updated, selectNew: false)
                    }
                }
            }
            .disabled(!session.videoFileExists || controlsDisabled)

            Button("Replace Original") {
                cutSelection = nil
                Task {
                    let updated = await controller.runExport(for: session.record.id) {
                        await session.export(disposition: .replaceOriginal, undoManager: undoManager)
                    }
                    if let updated {
                        controller.updateRecordAfterExport(updated, selectNew: false)
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!session.videoFileExists || !session.hasPendingEdits || controlsDisabled)
        }
        .surfacePanel()
    }

    private func transcriptSection(_ session: EditorSession) -> some View {
        DisclosureGroup(isExpanded: $showTranscript) {
            VStack(alignment: .leading, spacing: 10) {
                let text = session.remappedTranscript?.plainText ?? ""
                if text.isEmpty {
                    Text("No transcript available for this recording.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                } else {
                    Text(text)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)

                    HStack(spacing: 10) {
                        Button("Copy Transcript") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }
                        .controlSize(.small)

                        if session.subtitlesFileExists {
                            Button("Reveal .srt") {
                                NSWorkspace.shared.activateFileViewerSelecting([session.record.outputPaths.subtitlesURL])
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Text("Transcript")
                    .font(.subheadline.weight(.semibold))
                if let count = session.remappedTranscript?.document.words.count, count > 0 {
                    Text("\(count) words")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if session.hasPendingEdits {
                    Text("· live preview")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .surfacePanel()
    }

    private func toggleCutSelection(for session: EditorSession) {
        if cutSelection != nil {
            cutSelection = nil
            return
        }
        let duration = session.videoDurationMs
        guard duration > 500 else { return }
        let span = min(max(1_000, duration / 6), 5_000)
        let center = session.currentSourceTimelineMs
        let start = max(0, min(center - span / 2, duration - span))
        let end = min(duration, start + span)
        cutSelection = start...end
    }
}

private struct EditorReloadKey: Equatable {
    let id: UUID
    let updatedAt: Date
}

private struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
