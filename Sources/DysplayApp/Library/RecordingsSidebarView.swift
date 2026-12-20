import DysplayCore
import SwiftUI

struct RecordingsSidebarView: View {
    @Bindable var controller: RecordingController
    @State private var recordPendingDelete: RecordingRecord?
    @State private var recordPendingRename: RecordingRecord?
    @State private var renameDraft = ""

    var body: some View {
        List(selection: $controller.selection) {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: controller.isRecording ? "record.circle.fill" : "record.circle")
                        .foregroundStyle(controller.isRecording ? .red : Color.accentColor)
                    Text("New Recording")
                        .fontWeight(.medium)
                    Spacer()
                    if controller.isRecording {
                        Text(TimeFormatting.clock(controller.elapsedSeconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 2)
                .tag(SidebarSelection.studio)
            }

            Section("Recordings") {
                if controller.recordings.isEmpty {
                    Text("No recordings yet")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(controller.recordings) { record in
                        recordingRow(record)
                            .tag(SidebarSelection.recording(record.id))
                            .contextMenu {
                                Button("Rename…") {
                                    renameDraft = record.title
                                    recordPendingRename = record
                                }
                                .disabled(
                                    controller.isExporting(recordID: record.id)
                                        || controller.hasUnsavedEdits(recordID: record.id)
                                )
                                Button("Reveal in Finder") {
                                    controller.revealInFinder(record)
                                }
                                Divider()
                                Button("Delete…", role: .destructive) {
                                    recordPendingDelete = record
                                }
                                .disabled(controller.isExporting(recordID: record.id))
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        .confirmationDialog(
            "Delete \"\(recordPendingDelete?.title ?? "Recording")\"?",
            isPresented: Binding(
                get: { recordPendingDelete != nil },
                set: { if !$0 { recordPendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let record = recordPendingDelete {
                Button("Move Video & Transcript to Trash", role: .destructive) {
                    controller.deleteRecording(record, trashFiles: true)
                    recordPendingDelete = nil
                }
                Button("Remove from Dysplay Only") {
                    controller.deleteRecording(record, trashFiles: false)
                    recordPendingDelete = nil
                }
                Button("Cancel", role: .cancel) {
                    recordPendingDelete = nil
                }
            }
        } message: {
            Text("You can either move the exported files to the Trash or keep them in your output folder.")
        }
        .alert(
            "Rename Recording",
            isPresented: Binding(
                get: { recordPendingRename != nil },
                set: { if !$0 { recordPendingRename = nil } }
            )
        ) {
            TextField("Recording name", text: $renameDraft)
            Button("Cancel", role: .cancel) {
                recordPendingRename = nil
            }
            Button("Rename") {
                if let record = recordPendingRename {
                    controller.renameRecording(record, to: renameDraft)
                }
                recordPendingRename = nil
            }
            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Renames the video and its .txt and .srt transcript files together.")
        }
    }

    private func recordingRow(_ record: RecordingRecord) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(record.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(TimeFormatting.durationMs(record.durationMs))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                Text("·")
                Text("\(record.width)×\(record.height)")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}
