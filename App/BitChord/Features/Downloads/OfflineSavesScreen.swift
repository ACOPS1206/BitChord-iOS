import BitChordCore
import Downloads
import Lyrics
import SwiftUI

/// Offline storage (iOS only): everything kept on this device so it plays with no connection, in
/// one place. The offline switch; what is on disk (downloads, songs kept automatically, saved
/// lyrics); the rules for keeping streamed songs on their own; and the lists to prune them.
struct OfflineSavesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var appSettings

    @State private var usage: DownloadStorageUsage?
    @State private var kept: [AutoKeepLedger.Kept] = []
    @State private var keptBytes: Int64 = 0
    @State private var lyrics: [LyricsDiskStore.PinnedLyrics] = []
    @State private var backupRun = BackupRun.idle
    @State private var confirming: Confirmation?

    private enum BackupRun: Equatable {
        case idle
        case running(done: Int, total: Int)
        case finished(saved: Int, missing: Int)
    }

    private enum Confirmation: Identifiable {
        case deleteKept, deleteLyrics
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
                storageRow(OfflineText.tr("saved_lyrics_row"), count: lyrics.count, bytes: Int64(lyrics.reduce(0) { $0 + $1.bytes }), action: nil)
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

            Section {
                Toggle(OfflineText.tr("lyrics_with_downloads"), isOn: $saves.saveLyricsWithDownloads)
                Button(action: saveLyricsForBackup) {
                    HStack {
                        Text(OfflineText.tr("lyrics_for_backup"))
                        Spacer()
                        if case .running = backupRun { ProgressView() }
                    }
                }
                .disabled(backupRunning)
                if let status = backupStatus {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text(OfflineText.tr("lyrics_section"))
            } footer: {
                Text(OfflineText.tr("lyrics_with_downloads_footer"))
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

            if !lyrics.isEmpty {
                Section(OfflineText.tr("lyrics_list_header")) {
                    ForEach(lyrics) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title.isEmpty ? entry.videoId : entry.title).lineLimit(1)
                            Text(entry.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                model.lyrics.unpinLyrics(entry.videoId)
                                reload()
                            } label: { Text(OfflineText.tr("remove")) }
                        }
                    }
                    Button(OfflineText.tr("delete_all_lyrics"), role: .destructive) { confirming = .deleteLyrics }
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
                case .deleteLyrics: model.lyrics.unpinAllLyrics()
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
        case .deleteLyrics: return OfflineText.tr("delete_all_lyrics")
        case nil: return ""
        }
    }

    // MARK: Work

    private func reload() {
        usage = model.downloadLibrary.storageUsage()
        kept = model.autoKeeper.kept
        keptBytes = model.autoKeeper.keptBytes()
        lyrics = model.lyrics.pinnedLyrics()
    }

    private var backupRunning: Bool {
        if case .running = backupRun { return true }
        return false
    }

    private var backupStatus: String? {
        switch backupRun {
        case .idle: return nil
        case .running(let done, let total): return OfflineText.format("lyrics_for_backup_progress", done, total)
        case .finished(let saved, let missing): return OfflineText.format("lyrics_for_backup_done", saved, missing)
        }
    }

    /// Looks up and keeps the lyrics of every song the offline backup holds whole, so they play
    /// with their words with no connection.
    private func saveLyricsForBackup() {
        let preferences = LyricsPreferences(settings: appSettings)
        Task {
            let songs = await model.offlineBackup.songs()
            var saved = 0
            var missing = 0
            backupRun = .running(done: 0, total: songs.count)
            for (index, song) in songs.enumerated() {
                if Task.isCancelled { break }
                let track = LyricsTrack(videoId: song.videoId, title: song.title, artist: song.artist, album: song.albumName,
                                        durationMs: song.durationMillis)
                if case .saved = await model.lyrics.pinLyrics(for: track, preferences: preferences) { saved += 1 } else { missing += 1 }
                backupRun = .running(done: index + 1, total: songs.count)
            }
            backupRun = .finished(saved: saved, missing: missing)
            reload()
        }
    }
}
