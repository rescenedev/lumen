import SwiftUI

/// Observe frequent job updates here, outside the photo browser's view tree.
struct ActivityToolbarView: View {
    @Environment(AppModel.self) private var model
    @ObservedObject var warming: WarmingMonitor
    @ObservedObject var scan: ScanMonitor
    @ObservedObject var export: ExportMonitor
    @State private var showing = false
    @State private var detail: Detail?

    private enum Detail { case metadata, thumbnails, export }
    private var running: Bool {
        scan.isScanning || export.isExporting || model.isIndexingExif || warming.remaining > 0
    }

    var body: some View {
        Button {
            detail = nil
            showing.toggle()
        } label: {
            Label("Activity", systemImage: "waveform.path")
                .overlay(alignment: .topTrailing) {
                    if running || !model.jobFailures.isEmpty {
                        Circle()
                            .fill(model.jobFailures.isEmpty ? Color.accentColor : .orange)
                            .frame(width: 6, height: 6)
                            .offset(x: 4, y: -3)
                    }
                }
        }
        .help(running ? "Background activity in progress" : "Background activity and recent issues")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    if detail != nil {
                        Button { detail = nil } label: {
                            Label("Back", systemImage: "chevron.left")
                        }
                        .buttonStyle(.borderless)
                    }
                    Text("Activity").font(.headline)
                    Spacer()
                    Button { showing = false } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close Activity")
                }
                .padding(16)
                Divider()
                switch detail {
                case .metadata: MetadataJobPopover()
                case .thumbnails: ThumbnailJobPopover(warming: warming)
                case .export: ExportJobPopover(export: export)
                case nil: overview
                }
            }
            .frame(width: 420)
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let issue = model.jobLogIssue {
                Text("Activity history could not be saved: \(issue)").font(.caption).foregroundStyle(.orange).padding(12)
            }
            if model.isFileOperationBusy {
                ProgressView("Moving photos…").controlSize(.small).padding(16)
            }
            if scan.isScanning {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label(scan.isStopping ? "Stopping Import…" : "Importing Photos", systemImage: "square.and.arrow.down")
                            .font(.body.weight(.medium))
                        Spacer()
                        Button("Stop") { model.cancelScan() }
                            .disabled(scan.isStopping)
                    }
                    Text("\(scan.found.formatted()) found · \(scan.added.formatted()) added")
                        .font(.callout).foregroundStyle(.secondary)
                    if let folder = scan.folder {
                        Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(16)
                Divider()
            }
            if export.isExporting || export.total > 0 {
                activityRow("Export", icon: "square.and.arrow.up",
                            status: "\(export.done.formatted()) of \(export.total.formatted()) · \(export.failed) failed",
                            active: export.isExporting, destination: .export)
                Divider()
            }
            activityRow("Thumbnails", icon: "photo.on.rectangle",
                        status: warming.remaining > 0
                            ? BackgroundWorkText.counts(done: warming.done, total: warming.total)
                            : issueStatus(.thumbnail),
                        active: warming.remaining > 0, destination: .thumbnails)
            Divider()
            activityRow("Photo Metadata", icon: "info.circle",
                        status: model.isIndexingExif
                            ? BackgroundWorkText.counts(done: model.exifIndexDone, total: model.exifIndexTotal)
                            : issueStatus(.metadata),
                        active: model.isIndexingExif, destination: .metadata)
        }
    }

    private func issueStatus(_ kind: JobFailure.Kind) -> String {
        let count = model.jobFailureCounts[kind] ?? 0
        return count > 0 ? "\(count.formatted()) photos need retry" : (model.jobProgress[kind.rawValue]?.summary ?? "No active task")
    }

    private func activityRow(_ title: String, icon: String, status: String,
                             active: Bool, destination: Detail) -> some View {
        Button { detail = destination } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title3).frame(width: 24)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.body.weight(.medium))
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if active { ProgressView().controlSize(.small) }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
