import SwiftUI

struct RecoveryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Recently Deleted").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("Photos stay in a recovery folder on their original volume. Connect that volume before restoring. Existing files are never overwritten.")
                .font(.callout).foregroundStyle(.secondary)
            if let error = model.recoveryError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("Try Again") { model.loadRecoveryBatches() }
            }
            if model.pendingRenameCount > 0 {
                HStack {
                    Text("\(model.pendingRenameCount) pending rename operations")
                    Button("Retry Metadata Remap") { model.recoverPendingRenames() }
                        .disabled(model.isFileOperationBusy || model.storageIssue != nil)
                }
            }
            if model.recoveryBatches.isEmpty {
                ContentUnavailableView("No Recorded Deletions", systemImage: "trash", description: Text("Older deletions may still be in a source folder’s hidden .LumenTrash folder."))
            } else {
                List(model.recoveryBatches) { batch in
                    HStack(spacing: 16) {
                        Image(systemName: "photo.stack").font(.title2).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(batch.moves.count.formatted()) photos").font(.headline)
                            Text(batch.date.formatted(date: .abbreviated, time: .shortened))
                                .foregroundStyle(.secondary)
                            if let first = batch.moves.first { Text(first.original.deletingLastPathComponent().lastPathComponent).font(.caption) }
                        }
                        Spacer()
                        Button("Restore") { model.undoDeletion(batch) }
                            .disabled(model.isFileOperationBusy || model.isStorageBusy || model.storageIssue != nil)
                    }.padding(.vertical, 6)
                }
            }
            if model.isFileOperationBusy { ProgressView("Moving photos…").controlSize(.small) }
        }
        .padding(24).frame(width: 580, height: 430)
        .onAppear { model.loadRecoveryBatches() }
    }
}
