import SwiftUI

/// Preferences window (⌘,).
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("lumen.cacheBudgetGiB") private var cacheBudget = 10

    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            storage.tabItem { Label("Storage", systemImage: "internaldrive") }
        }
        .frame(width: 520, height: 500)
    }

    private var general: some View {
        @Bindable var model = model
        return Form {
            Toggle("Confirm before moving to Trash", isOn: $model.confirmBeforeDelete)
            VStack(alignment: .leading) {
                Text("Slideshow interval: \(model.slideshowInterval, specifier: "%.1f")s")
                Slider(value: $model.slideshowInterval, in: 1...10, step: 0.5)
            }
            Picker("Default sort", selection: $model.sortOrder) {
                ForEach(SortOrder.allCases) { Text($0.rawValue).tag($0) }
            }
        }
        .padding(20)
    }

    private var storage: some View {
        Form {
            Section("Metadata Backup & Recovery") {
                Text(model.storageIssue == nil ? "Metadata is saved on this Mac." : "Storage needs attention. Changes are not being saved.")
                    .foregroundStyle(model.storageIssue == nil ? Color.secondary : .orange)
                HStack {
                    Button("Export Backup…") { model.exportMetadataBackup() }
                    if model.storageIssue != nil { Button("Retry Storage") { model.retryMetadataStorage() } }
                    Button("Restore Backup…") { model.restoreMetadataBackup() }
                }.disabled(model.isStorageBusy)
                Button("Show Automatic Backups") { model.revealMetadataBackups() }
                if let backup = model.lastBackup {
                    Text(backup.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                }
                if model.isStorageBusy { ProgressView().controlSize(.small) }
                Button("Recently Deleted…") { model.showRecovery = true }
            }
            LabeledContent("Photos loaded", value: "\(model.totalCount)")
            LabeledContent("Geotagged", value: "\(model.exif.values.lazy.filter { $0.hasGPS }.count)")

            Section("Duplicates") {
                HStack {
                    Button("Scan for Duplicates") { model.findDuplicates() }
                        .disabled(model.isFindingDuplicates || model.totalCount == 0)
                    if model.isFindingDuplicates {
                        ProgressView().controlSize(.small)
                    }
                    Spacer()
                    Text("\(model.duplicatePaths.count) found").foregroundStyle(.secondary)
                }
                Text("Reads file contents — can be slow on network volumes.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Thumbnail Cache") {
                LabeledContent("Stored previews", value: "\(model.cacheFileCount.formatted()) · \(Format.size(model.cacheBytes))")
                Picker("Cleanup target", selection: $cacheBudget) {
                    Text("2 GB").tag(2); Text("5 GB").tag(5); Text("10 GB").tag(10); Text("20 GB").tag(20); Text("Unlimited").tag(0)
                }
                Text("After a background pass, older previews are removed to meet this target. Originals are kept.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Clean Up Now") { model.refreshCacheUsage(trim: true) }
                    Button("Clear Cache") { model.clearThumbnailCache() }
                }.disabled(model.isCacheBusy)
                if model.isCacheBusy { ProgressView().controlSize(.small) }
                if let issue = model.cacheIssue { Text(issue).foregroundStyle(.orange).font(.caption) }
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshCacheUsage() }
    }
}
