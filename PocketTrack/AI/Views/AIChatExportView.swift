import SwiftUI
import UniformTypeIdentifiers
import CoreTransferable

private nonisolated struct ChatFile: Transferable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { file in file.data }
            .suggestedFileName { $0.filename }
    }
}

struct AIChatExportView: View {
    let conversation: AIConversation
    let storage: AIChatStorageService
    @Environment(\.dismiss) private var dismiss
    @State private var file: ChatFile?
    @State private var saving = false
    @State private var error: String?

    private var unavailable: Bool {
        let lock = AppLockController.shared
        return (lock.isAppLockEnabled && lock.isLocked) || storage.isConversationDeleted(conversation.id)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("This JSON file is unencrypted. It may include amounts, names, notes, tool arguments and transaction details. Share only with someone you trust.", systemImage: "lock.open")
                        .font(.callout)
                    if conversation.isEphemeral {
                        Text("Saving or sharing creates a copy outside this ephemeral chat.")
                            .foregroundStyle(.orange)
                    }
                    LabeledContent("Messages", value: "\(conversation.messages.count)")
                    LabeledContent("Tool records", value: "\(conversation.messages.reduce(0) { $0 + $1.toolCalls.count })")
                } header: {
                    Text("Current conversation only")
                } footer: {
                    Text("Includes final replies, tool results as summaries, cards, chart data, plans, drafts and available diagnostics. Deleting the chat won’t remove exported copies.")
                }

                if let error {
                    Text(error).foregroundStyle(.red)
                }
                if let file, !unavailable {
                    Section {
                        Button { saving = true } label: {
                            Label("Save to Files", systemImage: "folder")
                        }
                        ShareLink(item: file, preview: SharePreview(file.filename)) {
                            Label("Share JSON", systemImage: "square.and.arrow.up")
                        }
                    } footer: {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))
                    }
                } else if error == nil {
                    ProgressView("Preparing export…")
                }

                Section("Transcript preview") {
                    ForEach(conversation.messages) { message in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(message.role == .user ? "You" : message.role == .assistant ? "PocketTrack AI" : "Notice")
                                .font(.caption.bold()).foregroundStyle(.secondary)
                            Text(verbatim: message.content)
                            ForEach(message.toolCalls) { record in
                                DisclosureGroup(record.toolName) {
                                    Text(verbatim: record.argumentsJSON).font(.caption.monospaced())
                                    Text(verbatim: record.summaryText).font(.caption)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Export Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .fileExporter(isPresented: $saving, document: file.map { DataExportDocument(data: $0.data) },
                          contentType: .json, defaultFilename: file?.filename) { result in
                switch result {
                case .success: dismiss()
                case .failure: error = "Couldn’t save this chat. Please try again."
                }
            }
        }
        .privacySensitive()
        .task {
            guard !unavailable else { dismiss(); return }
            let transcript = AIChatExport(conversation)
            do {
                let data = try await Task.detached(priority: .userInitiated) { try transcript.data() }.value
                guard !Task.isCancelled, !unavailable else { return }
                file = ChatFile(data: data, filename: "PocketTrack-Chat-\(Int(transcript.exportedAt.timeIntervalSince1970)).json")
            } catch {
                self.error = "Couldn’t prepare this chat for export."
            }
        }
        .onChange(of: unavailable) { _, blocked in
            if blocked { saving = false; file = nil; dismiss() }
        }
    }
}
