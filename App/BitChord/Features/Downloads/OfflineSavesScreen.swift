import BitChordCore
import Downloads
import SwiftUI

/// Offline storage (iOS only): everything kept on this device so it plays with no connection, in
/// one place. The offline switch; what is on disk (downloads and the songs kept automatically);
/// the rules for keeping streamed songs on their own; and the list to prune them.
struct OfflineSavesScreen: View {
    @Environment(AppModel.self) private var model

    @State private var usage: DownloadStorageUsage?
    @State private var kept: [AutoKeepLedger.Kept] = []
    @State private var keptBytes: Int64 = 0
    @State private var confirming: Confirmation?

    private enum Confirmation: Identifiable {
        case deleteKept
        var id: Self { self }
    }

    var body: some View {
        @Bindable var saves = model.offlineSaves
        List {
            Section {
                Toggle(OfflineText.tr("offline_mode"), isOn: $saves.offlineMode)
                    .accessibilityIdentifier("offlineSaves.offlineMode")
            } footer: {
                Text(OfflineText.tr("offline_mode_footer"))
            }

            Section(OfflineText.tr("on_this_device")) {
                storageRow(OfflineText.tr("downloads_row"), count: usage?.downloadedCount, bytes: usage?.downloadedBytes) {
                    model.router.open(.downloads)
                }
                storageRow(OfflineText.tr("auto_kept_row"), count: kept.count, bytes: keptBytes, action: nil)
                storageRow(DownloadsText.offlineBackup, count: nil, bytes: nil) { model.router.open(.offlineBackup) }
                if let free = usage?.availableBytes {
                    LabeledContent(OfflineText.tr("free_space"), value: DownloadStorageUsage.formatted(free))
                }
            }

            Section {
                Toggle(OfflineText.tr("auto_keep_toggle"), isOn: $saves.autoKeep)
                    .accessibilityIdentifier("offlineSaves.autoKeep")
                if saves.autoKeep {
                    Picker(OfflineText.tr("auto_keep_space"), selection: $saves.autoKeepCapGB) {
                        ForEach(AutoKeepRules.capChoicesGB, id: \.self) { Text("\($0) GB").tag($0) }
                    }
                    Picker(OfflineText.tr("auto_keep_plays"), selection: $saves.autoKeepPlays) {
                        ForEach(AutoKeepRules.playChoices, id: \.self) { Text(OfflineText.format("auto_keep_plays_value", $0)).tag($0) }
                    }
                    Toggle(OfflineText.tr("auto_keep_liked"), isOn: $saves.autoKeepLiked)
                }
            } header: {
                Text(OfflineText.tr("auto_keep_section"))
            } footer: {
                Text(OfflineText.tr("auto_keep_footer"))
            }

            if !kept.isEmpty {
                Section(OfflineText.tr("kept_list_header")) {
                    ForEach(kept) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).lineLimit(1)
                            Text(entry.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                model.autoKeeper.discard(entry.videoId)
                                reload()
                            } label: { Text(OfflineText.tr("remove")) }
                            Button {
                                model.autoKeeper.release(entry.videoId)
                                reload()
                            } label: { Text(OfflineText.tr("keep_for_good")) }
                            .tint(.accentColor)
                        }
                    }
                    Button(OfflineText.tr("delete_all_kept"), role: .destructive) { confirming = .deleteKept }
                }
            }
        }
        .collectionsListBottomInset()
        .navigationTitle(OfflineText.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { reload() }
        .confirmationDialog(confirmationTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible) {
            Button(L10n.delete, role: .destructive) {
                switch confirming {
                case .deleteKept: model.autoKeeper.discardAll()
                case nil: break
                }
                confirming = nil
                reload()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.offlineSaves")
    }

    // MARK: Rows

    @ViewBuilder
    private func storageRow(_ title: String, count: Int?, bytes: Int64?, action: (() -> Void)?) -> some View {
        let detail = [count.map(String.init), bytes.map(DownloadStorageUsage.formatted)].compactMap { $0 }.joined(separator: " · ")
        if let action {
            Button(action: action) {
                HStack {
                    Text(title).foregroundStyle(.primary)
                    Spacer()
                    Text(detail).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
        } else {
            LabeledContent(title, value: detail)
        }
    }

    private var confirmationTitle: String {
        switch confirming {
        case .deleteKept: return OfflineText.tr("delete_all_kept")
        case nil: return ""
        }
    }

    // MARK: Work

    private func reload() {
        usage = model.downloadLibrary.storageUsage()
        kept = model.autoKeeper.kept
        keptBytes = model.autoKeeper.keptBytes()
    }
}
