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
    @State private var isRenaming = false
    @State private var renameDraft = ""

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
        .onChange(of: session?.hasPendingEdits ?? false) { _, hasEdits in
            controller.setHasUnsavedEdits(hasEdits, for: record.id)
        }
        .onDisappear {
            controller.setHasUnsavedEdits(false, for: record.id)
            session?.teardown()
        }
        .alert("Rename Recording", isPresented: $isRenaming) {
            TextField("Recording name", text: $renameDraft)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if let current = session?.record {
                    controller.renameRecording(current, to: renameDraft)
                }
            }
            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Renames the video and its .txt and .srt transcript files together.")
        }
    }

    @ViewBuilder
    private func editorContent(_ session: EditorSession) -> some View {
        VStack(spacing: 0) {
            headerBar(session)
            Divider()

            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    videoStage(session)
                    cleanupPanel(session)

                    if let error = session.errorMessage ?? controller.errorMessage {
                        StatusBannerView(message: error, isError: true)
                    } else if let status = session.statusMessage {
                        StatusBannerView(message: status, isError: false)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                if showTranscript {
                    Divider()
                    transcriptInspector(session)
                        .frame(width: 280)
                }
            }

            Divider()
            stickyExportFooter(session)
        }
    }

    private func headerBar(_ session: EditorSession) -> some View {
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(session.record.title)
                    .font(.headline)
                    .lineLimit(1)

                Button {
                    renameDraft = session.record.title
                    isRenaming = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(session.isExporting || controller.isExporting(recordID: session.record.id) || session.hasPendingEdits)
                .help(session.hasPendingEdits ? "Save or reset edits before renaming" : "Rename recording and transcript files")
                .accessibilityLabel("Rename Recording")

                Text(headerSpecs(session))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button("Finder") {
                controller.revealInFinder(session.record)
            }
            .help("Reveal in Finder")

            ShareFileButton(urls: [session.record.outputPaths.videoURL], label: "Share…")

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showTranscript.toggle()
                }
            } label: {
                Label("Transcript", systemImage: "sidebar.right")
            }
            .buttonStyle(.bordered)
            .tint(showTranscript ? Color.accentColor : nil)

            SettingsToolbarButton()
        }
        .padding(.horizontal, 20)
        .frame(height: 44)
    }

    private func headerSpecs(_ session: EditorSession) -> String {
        var parts = [
            "\(session.record.width)×\(session.record.height)",
            session.record.preset == .compact ? "HEVC" : "H.264",
        ]
        if let size = session.videoFileSize {
            parts.append(size)
        }
        if session.record.includesWebcam {
            parts.append("Webcam")
        }
        return parts.joined(separator: " · ")
    }

    private func videoStage(_ session: EditorSession) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black)

            if session.isLoading {
                ProgressView()
                    .controlSize(.large)
            } else if session.videoFileExists {
                PlayerLayerView(player: session.player)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minHeight: 220)
    }

    private func cleanupPanel(_ session: EditorSession) -> some View {
        let controlsDisabled = session.isLoading || session.isExporting || controller.isExporting(recordID: session.record.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    session.togglePlayPause()
                } label: {
                    Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 16, height: 16)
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
                    Label(cutSelection == nil ? "Cut Section" : "Cancel Cut", systemImage: "scissors")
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
                HStack(spacing: 10) {
                    Image(systemName: "scissors")
                        .foregroundStyle(.red)
                    Text("Cut \(TimeFormatting.preciseMs(cut.lowerBound)) – \(TimeFormatting.preciseMs(cut.upperBound)) (\(TimeFormatting.preciseMs(cut.upperBound - cut.lowerBound)))")
                        .font(.caption.monospacedDigit())
                    Spacer()
                    Button("Cancel") {
                        cutSelection = nil
                    }
                    .controlSize(.small)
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
                    .controlSize(.small)
                    .disabled(controlsDisabled)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .surfacePanel()
    }

    private func transcriptInspector(_ session: EditorSession) -> some View {
        let cues = session.displayCues
        let plainText = session.remappedPlainText
        let activeSourceMs = session.currentSourceTimelineMs

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Transcript")
                    .font(.subheadline.weight(.semibold))
                if let count = session.remappedTranscript?.document.words.count, count > 0 {
                    Text("\(count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(plainText, forType: .string)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .disabled(plainText.isEmpty)

                if session.subtitlesFileExists {
                    Button(".srt") {
                        NSWorkspace.shared.activateFileViewerSelecting([session.record.outputPaths.subtitlesURL])
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Reveal .srt in Finder")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if cues.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "text.alignleft")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                    Text("No transcript available")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(cues) { cue in
                            let isActive = !cue.isCut && activeSourceMs >= cue.startMs && activeSourceMs <= cue.endMs
                            Button {
                                session.seek(toSourceTimelineMs: cue.startMs)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(TimeFormatting.durationMs(cue.startMs))
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(cue.isCut ? Color.secondary : Color.accentColor)
                                    Text(cue.text)
                                        .font(.caption)
                                        .foregroundStyle(cue.isCut ? Color.secondary : Color.primary)
                                        .strikethrough(cue.isCut, color: .secondary)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    isActive
                                        ? Color.accentColor.opacity(0.14)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .opacity(cue.isCut ? 0.45 : 1.0)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private func stickyExportFooter(_ session: EditorSession) -> some View {
        let exportBusy = session.isExporting || controller.isExporting(recordID: session.record.id)
        let controlsDisabled = session.isLoading || exportBusy

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if session.hasPendingEdits {
                    let removedMs = max(0, session.videoDurationMs - session.editedDurationMs)
                    Text("Unsaved edits · \(TimeFormatting.preciseMs(removedMs)) removed")
                        .font(.caption.weight(.medium))
                } else {
                    Text("Ready to share · click any transcript cue to jump")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("Compatibility re-encode", isOn: Bindable(session).compatibilityReencode)
                    .font(.caption2)
                    .toggleStyle(.checkbox)
                    .disabled(controlsDisabled)
                    .help("Re-encodes instead of lossless passthrough to avoid edit-list quirks in older players.")
            }

            Spacer(minLength: 8)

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
        .padding(.horizontal, 20)
        .frame(height: 54)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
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
