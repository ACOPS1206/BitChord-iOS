import BitChordCore
import Downloads
import SwiftUI
import UniformTypeIdentifiers

/// The local music source in Settings › Source: pick a folder or archive in Files, read it again,
/// see what it keeps on this device, and forget it. Nothing here copies music: a folder is read where
/// it is, and an archive's tracks are unpacked one at a time as they are played, into a capped cache.
struct LocalSourceSection: View {
    let store: LocalSourceStore
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var app
    @State private var choosing = false
    @State private var message: String?
    @State private var cacheUsage: Int64 = 0

    /// What the picker offers: folders, and the archives the source reads.
    static var contentTypes: [UTType] {
        let types: [UTType?] = [.folder, .zip, .gzip, UTType("public.tar-archive"), UTType(filenameExtension: "tar"), UTType(filenameExtension: "tgz")]
        return types.compactMap { $0 }
    }

    private static let limits: [Int64] = [256 << 20, 512 << 20, 1 << 30, 2 << 30, 4 << 30]

    var body: some View {
        SettingsGroup(header: LocalSourceText.title, footer: LocalSourceText.footer) {
            SettingsRow(symbol: "folder.badge.plus",
                        title: store.isConfigured ? LocalSourceText.chooseAnother : LocalSourceText.choose,
                        subtitle: LocalSourceText.chooseSubtitle) { choosing = true }
            // The presentations hang on this row alone: on the whole section each row would carry them.
            .fileImporter(isPresented: $choosing, allowedContentTypes: Self.contentTypes) { result in
                guard case .success(let url) = result else { return }
                Task { await choose(url) }
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button(LocalSourceText.ok, role: .cancel) {}
            }
            .task(id: store.revision) { cacheUsage = await store.cacheUsage() }
            if store.isConfigured, let library = store.library {
                SettingsRow(symbol: "music.note.house",
                            title: LocalSourceText.summary(name: store.name, songs: library.trackCount,
                                                           albums: library.albumCount, artists: library.artistCount),
                            subtitle: store.isScanning ? progressText : nil)
                SettingsRow(symbol: "arrow.clockwise", title: LocalSourceText.rescan, subtitle: LocalSourceText.rescanSubtitle,
                            enabled: !store.isScanning) {
                    Task { await store.rescan() }
                }
                saveLyricsRow
                SettingsRow(symbol: "internaldrive",
                            title: LocalSourceText.indexSize(Self.bytes(store.indexSize())),
                            subtitle: LocalSourceText.indexSizeSubtitle)
                if store.config?.kind == .archive {
                    SettingsRow(symbol: "archivebox",
                                title: LocalSourceText.unpacked(Self.bytes(cacheUsage), of: Self.bytes(store.cacheLimit)),
                                subtitle: LocalSourceText.unpackedSubtitle)
                    Picker(LocalSourceText.limit, selection: limitBinding) {
                        ForEach(limitChoices, id: \.self) { Text(Self.bytes($0)).tag($0) }
                    }
                    SettingsRow(symbol: "eraser", title: LocalSourceText.clearUnpacked, enabled: cacheUsage > 0) {
                        Task {
                            await store.clearCache()
                            cacheUsage = await store.cacheUsage()
                        }
                    }
                }
                SettingsRow(symbol: "trash", title: LocalSourceText.remove, subtitle: LocalSourceText.removeSubtitle) {
                    Task {
                        await store.remove()
                        settings.localSourceName = ""
                    }
                }
            }
        }
    }

    /// Writes a lyrics file for every song (see ``LocalLyricsWriter``), or stops doing so.
    @ViewBuilder
    private var saveLyricsRow: some View {
        if let progress = store.lyricsSave {
            SettingsRow(symbol: "stop.circle", title: LocalSourceText.saveLyricsStop,
                        subtitle: LocalSourceText.saveLyricsProgress(progress.done, of: progress.total)) {
                store.cancelLyricsSave()
            }
        } else {
            SettingsRow(symbol: "text.quote", title: LocalSourceText.saveLyricsAll, subtitle: saveLyricsSubtitle,
                        enabled: store.canSaveLyricsFiles && !store.isScanning) {
                Task {
                    if let summary = await app.saveLyricsFiles(ids: nil, announce: false) {
                        message = LocalSourceText.saveLyricsSummary(saved: summary.saved, alreadyThere: summary.alreadyThere,
                                                                    noLyrics: summary.noLyrics)
                    } else {
                        message = LocalSourceText.saveLyricsNotWritable
                    }
                }
            }
        }
    }

    private var saveLyricsSubtitle: String {
        guard store.canSaveLyricsFiles else { return LocalSourceText.saveLyricsUnsupported }
        return store.config?.kind == .archive ? LocalSourceText.saveLyricsTar : LocalSourceText.saveLyricsFolder
    }

    private var progressText: String {
        guard let progress = store.scanProgress else { return LocalSourceText.reading(0, of: 0) }
        return LocalSourceText.reading(progress.read, of: progress.found)
    }

    private var limitChoices: [Int64] {
        Array(Set(Self.limits + [store.cacheLimit])).sorted()
    }

    private var limitBinding: Binding<Int64> {
        Binding(get: { store.cacheLimit }, set: { limit in Task { await store.setCacheLimit(limit) } })
    }

    private func choose(_ url: URL) async {
        do {
            try await store.choose(url)
            settings.localSourceName = store.name
            settings.musicSource = .localFiles
        } catch LocalSourceStore.Failure.nothingFound {
            message = LocalSourceText.nothingFound
        } catch {
            message = LocalSourceText.unreadable
        }
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
