import BitChordCore
import Downloads
import NetworkLibrary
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
    @State private var zip: ZipState = .idle

    @State private var server: ServerState = .idle

    /// Saving a whole list from the Jellyfin server: read the list, say how long it is, then queue.
    private enum ServerState: Equatable {
        case idle
        case loading
        case confirm(ServerScope, [Song])
        case failed(String)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.loading, .loading): return true
            case let (.confirm(a, x), .confirm(b, y)): return a == b && x.map(\.videoId) == y.map(\.videoId)
            case let (.failed(a), .failed(b)): return a == b
            default: return false
            }
        }
    }

    private enum ServerScope: Equatable {
        case favorites
        case everything
    }

    private enum Confirmation: Identifiable {
        case deleteKept
        var id: Self { self }
    }

    private enum ZipState: Equatable {
        case idle
        case preparing
        case ready(ZipExporter.Archive)
        case failed(String)
    }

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

            if model.jellyfinLibrary != nil {
                Section {
                    serverRows
                } header: {
                    Text(OfflineText.tr("server_section"))
                } footer: {
                    Text(OfflineText.tr("server_footer"))
                }
            }

            if (usage?.downloadedCount ?? 0) > 0 {
                Section {
                    zipRow
                } header: {
                    Text(OfflineText.tr("zip_section"))
                } footer: {
                    Text(OfflineText.tr("zip_footer"))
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
        .onDisappear { if case .ready = zip { ZipExporter.clearOldArchives() } }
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
        .confirmationDialog(serverConfirmationTitle, isPresented: Binding(
            get: { if case .confirm = server { return true } else { return false } },
            set: { if !$0, case .confirm = server { server = .idle } }
        ), titleVisibility: .visible) {
            if case .confirm(_, let songs) = server {
                Button(OfflineText.tr("server_download")) { queueServerList(songs) }
            }
        } message: {
            Text(OfflineText.format("server_confirm_message", usage.flatMap(\.availableBytes).map(DownloadStorageUsage.formatted) ?? "—"))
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

    @ViewBuilder
    private var serverRows: some View {
        if server == .loading {
            HStack {
                Text(OfflineText.tr("server_loading"))
                Spacer()
                ProgressView()
            }
        } else {
            Button(OfflineText.tr("server_favorites")) { loadServerList(.favorites) }
                .accessibilityIdentifier("offlineSaves.serverFavorites")
            Button(OfflineText.tr("server_everything")) { loadServerList(.everything) }
                .accessibilityIdentifier("offlineSaves.serverEverything")
            if case .failed(let message) = server {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var zipRow: some View {
        switch zip {
        case .idle:
            Button(OfflineText.tr("zip_prepare")) { prepareZip() }
                .accessibilityIdentifier("offlineSaves.zipPrepare")
        case .preparing:
            HStack {
                Text(OfflineText.tr("zip_preparing"))
                Spacer()
                ProgressView()
            }
        case .ready(let archive):
            ShareLink(item: archive.url) {
                Label(OfflineText.format("zip_share", archive.songCount, DownloadStorageUsage.formatted(archive.bytes)), systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("offlineSaves.zipShare")
            Button(OfflineText.tr("zip_discard"), role: .destructive) {
                ZipExporter.clearOldArchives()
                zip = .idle
            }
        case .failed(let message):
            Text(message).foregroundStyle(.secondary)
            Button(OfflineText.tr("zip_prepare")) { prepareZip() }
        }
    }

    private var confirmationTitle: String {
        switch confirming {
        case .deleteKept: return OfflineText.tr("delete_all_kept")
        case nil: return ""
        }
    }

    // MARK: Work

    private func loadServerList(_ scope: ServerScope) {
        guard let library = model.jellyfinLibrary else { return }
        server = .loading
        Task {
            do {
                let songs = scope == .favorites ? try await library.everyFavoriteSong() : try await library.everySong()
                server = songs.isEmpty ? .failed(OfflineText.tr("server_empty")) : .confirm(scope, songs)
            } catch {
                server = .failed(OfflineText.format("server_failed", error.localizedDescription))
            }
        }
    }

    private func queueServerList(_ songs: [Song]) {
        let holding = model.downloads.isWaitingForWiFi
        let outcome = model.downloads.download(songs, as: nil)
        if let line = DownloadNotice.make(for: outcome, requested: songs.count, queueHoldingForWiFi: holding) {
            model.player.notice = QueueNotice(message: line.message, symbol: line.symbol)
        }
        server = .idle
        reload()
    }

    private var serverConfirmationTitle: String {
        guard case .confirm(let scope, let songs) = server else { return "" }
        return OfflineText.format(scope == .favorites ? "server_confirm_favorites" : "server_confirm_everything", songs.count)
    }

    private func prepareZip() {
        zip = .preparing
        let entries = ZipExporter.entries(from: model.downloadLibrary)
        Task {
            do {
                zip = .ready(try await ZipExporter.makeArchive(entries))
            } catch ZipExporter.Failure.nothingToShare {
                zip = .failed(OfflineText.tr("zip_nothing"))
            } catch {
                zip = .failed(OfflineText.format("zip_failed", error.localizedDescription))
            }
        }
    }

    private func reload() {
        usage = model.downloadLibrary.storageUsage()
        kept = model.autoKeeper.kept
        keptBytes = model.autoKeeper.keptBytes()
    }
}
