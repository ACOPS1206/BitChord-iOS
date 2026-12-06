import BitChordCore
import Foundation

// The music folder (or archive) as the app's catalogue: what the YouTube and Jellyfin sources answer
// for Home, Search, Library and the album / artist pages, answered from the small index of tags.
// Nothing here touches the audio; a row only says where it is.

/// An album or "Songs" page: its header and its tracks.
public struct LocalSongPage: Hashable, Sendable {
    public var title: String
    public var subtitle: String
    public var thumbnailUrl: String?
    public var songs: [Song]
}

public struct LocalMusicLibrary: Sendable {
    /// Browse ids. Not under `local:`, which the app already uses for its own pages.
    public enum BrowseID {
        public static let albumPrefix = "localfolder:album:"
        public static let artistPrefix = "localfolder:artist:"
        public static func album(_ key: String) -> String { albumPrefix + key }
        public static func artist(_ key: String) -> String { artistPrefix + key }
        public static func isLocalFolder(_ browseId: String) -> Bool {
            let id = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
            return id.hasPrefix(albumPrefix) || id.hasPrefix(artistPrefix) || id.hasPrefix("localfolder:shelf:")
        }
        static func stripped(_ browseId: String) -> String { browseId.hasPrefix("VLlocalfolder:") ? String(browseId.dropFirst(2)) : browseId }
        public static func key(of browseId: String, prefix: String) -> String? {
            let id = stripped(browseId)
            return id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : nil
        }
    }

    /// Ids of the shelves a "See all" opens.
    public enum ShelfID {
        public static let albums = "localfolder:shelf:albums"
        public static let artists = "localfolder:shelf:artists"
        public static let songs = "localfolder:shelf:songs"
        public static let recentAlbums = "localfolder:shelf:recent-albums"
        public static let randomAlbums = "localfolder:shelf:random-albums"
        public static let randomSongs = "localfolder:shelf:random-songs"
    }

    static let shelfSize = 20

    public let index: LocalFolderIndex
    private let artDirectory: URL
    /// The folder's own URL (for a folder source), so a row can name its file; nil for an archive.
    private let root: URL?
    /// Where an archive's tracks are unpacked to when played (see ``LocalArchiveCache``).
    private let unpackDirectory: URL?

    private let albums: [Album]
    private let artists: [Artist]
    private let byAlbum: [String: Album]
    private let byArtist: [String: Artist]
    private let byID: [String: LocalTrack]

    struct Album: Sendable {
        var key: String
        var title: String
        var artist: String
        var artistKey: String
        var artKey: String?
        var modified: Int64
        var tracks: [LocalTrack]
    }

    struct Artist: Sendable {
        var key: String
        var name: String
        var albums: [Album]
        var artKey: String? { albums.lazy.compactMap(\.artKey).first }
    }

    public init(index: LocalFolderIndex, root: URL?, artDirectory: URL, unpackDirectory: URL? = nil) {
        self.index = index
        self.root = root
        self.unpackDirectory = unpackDirectory
        self.artDirectory = artDirectory
        let grouped = Dictionary(grouping: index.tracks) { LocalFolderScanner.albumKey($0.albumArtist, $0.album) }
        let albums = grouped.map { key, tracks -> Album in
            let sorted = tracks.sorted(by: Self.trackOrder)
            let first = sorted[0]
            return Album(key: key, title: first.album, artist: first.albumArtist, artistKey: Self.artistKey(first.albumArtist),
                         artKey: sorted.lazy.compactMap(\.artKey).first, modified: sorted.map(\.modified).max() ?? 0, tracks: sorted)
        }.sorted { Self.compare($0.title, $1.title) }
        self.albums = albums
        let artists = Dictionary(grouping: albums, by: \.artistKey).map { key, albums in
            Artist(key: key, name: albums[0].artist, albums: albums)
        }.sorted { Self.compare($0.name, $1.name) }
        self.artists = artists
        byAlbum = Dictionary(uniqueKeysWithValues: albums.map { ($0.key, $0) })
        byArtist = Dictionary(uniqueKeysWithValues: artists.map { ($0.key, $0) })
        byID = Dictionary(index.tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public var isEmpty: Bool { index.tracks.isEmpty }
    public var trackCount: Int { index.tracks.count }
    public var albumCount: Int { albums.count }
    public var artistCount: Int { artists.count }

    static func artistKey(_ name: String) -> String { LocalNaming.hash("artist\u{1}" + name.lowercased()) }

    static func compare(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric]) == .orderedAscending
    }

    static func trackOrder(_ a: LocalTrack, _ b: LocalTrack) -> Bool {
        if (a.discNumber ?? 1) != (b.discNumber ?? 1) { return (a.discNumber ?? 1) < (b.discNumber ?? 1) }
        switch (a.trackNumber, b.trackNumber) {
        case let (x?, y?) where x != y: return x < y
        case (_?, nil): return true
        case (nil, _?): return false
        default: return compare(a.title, b.title)
        }
    }

    // MARK: Mapping

    private func coverURL(_ key: String?) -> String? {
        key.map { artDirectory.appending(path: $0 + ".jpg").absoluteString }
    }

    public func track(forID id: String) -> LocalTrack? { byID[id] }

    public func song(_ track: LocalTrack) -> Song {
        Song(
            videoId: track.id,
            title: track.title,
            artist: track.artist,
            thumbnailUrl: coverURL(track.artKey),
            durationText: track.durationMs > 0 ? DurationText.format(millis: Int(track.durationMs)) : nil,
            artistId: BrowseID.artist(Self.artistKey(track.albumArtist)),
            albumId: BrowseID.album(LocalFolderScanner.albumKey(track.albumArtist, track.album)),
            albumName: track.album,
            localUri: fileURL(of: track)?.absoluteString,
            localDateAddedSeconds: track.modified > 0 ? track.modified : nil
        )
    }

    public func song(forID id: String) -> Song? { byID[id].map(song) }

    /// Where the track's file is: in the folder itself, or, for an archive's track, where it is put
    /// when played (there is no file there until then).
    public func fileURL(of track: LocalTrack) -> URL? {
        switch index.kind {
        case .folder: return root.map { $0.appending(path: track.path) }
        case .archive: return unpackDirectory.map { LocalArchiveCache.destination(for: track, in: $0) }
        }
    }

    private func browseItem(_ album: Album) -> BrowseItem {
        BrowseItem(browseId: BrowseID.album(album.key), title: album.title, subtitle: Self.subtitle(album), thumbnailUrl: coverURL(album.artKey), type: .album)
    }

    private func browseItem(_ artist: Artist) -> BrowseItem {
        BrowseItem(browseId: BrowseID.artist(artist.key), title: artist.name, subtitle: "Artist", thumbnailUrl: coverURL(artist.artKey), type: .artist)
    }

    private func shelfItem(_ album: Album) -> ShelfItem {
        ShelfItem(title: album.title, subtitle: Self.subtitle(album), thumbnailUrl: coverURL(album.artKey), videoId: nil, browseId: BrowseID.album(album.key))
    }

    private func shelfItem(_ artist: Artist) -> ShelfItem {
        ShelfItem(title: artist.name, subtitle: "Artist", thumbnailUrl: coverURL(artist.artKey), videoId: nil, browseId: BrowseID.artist(artist.key))
    }

    private func shelfItem(_ track: LocalTrack) -> ShelfItem {
        ShelfItem(title: track.title, subtitle: track.artist, thumbnailUrl: coverURL(track.artKey), videoId: track.id, browseId: nil)
    }

    static func subtitle(_ album: Album) -> String { ["Album", album.artist].filter { !$0.isEmpty }.joined(separator: " • ") }

    private var sortedSongs: [LocalTrack] {
        index.tracks.sorted { a, b in
            a.title.compare(b.title, options: [.caseInsensitive, .diacriticInsensitive, .numeric]) == .orderedAscending
        }
    }

    // MARK: Home and Library

    public func home() -> [HomeShelf] {
        var shelves: [HomeShelf] = []
        let recent = albums.sorted { ($0.modified, $1.title) > ($1.modified, $0.title) }
        if recent.contains(where: { $0.modified > 0 }) {
            shelves.append(HomeShelf(title: "Recently added", items: recent.prefix(Self.shelfSize).map(shelfItem), moreBrowseId: ShelfID.recentAlbums))
        }
        if !albums.isEmpty {
            shelves.append(HomeShelf(title: "Albums to explore", items: albums.shuffled().prefix(Self.shelfSize).map(shelfItem), moreBrowseId: ShelfID.randomAlbums))
        }
        if !index.tracks.isEmpty {
            shelves.append(HomeShelf(title: "Songs", items: index.tracks.shuffled().prefix(Self.shelfSize).map(shelfItem), moreBrowseId: ShelfID.randomSongs))
        }
        return shelves
    }

    public func library() -> LibraryPage {
        var shelves: [HomeShelf] = []
        if !albums.isEmpty { shelves.append(HomeShelf(title: "Albums", items: albums.prefix(Self.shelfSize * 2).map(shelfItem), moreBrowseId: ShelfID.albums)) }
        if !artists.isEmpty { shelves.append(HomeShelf(title: "Artists", items: artists.prefix(Self.shelfSize * 2).map(shelfItem), moreBrowseId: ShelfID.artists)) }
        if !index.tracks.isEmpty { shelves.append(HomeShelf(title: "Songs", items: sortedSongs.prefix(Self.shelfSize * 2).map(shelfItem), moreBrowseId: ShelfID.songs)) }
        return LibraryPage(likedSongs: [], librarySongs: [], shelves: shelves)
    }

    public func shelfItems(browseId: String) -> [ShelfItem] {
        switch browseId {
        case ShelfID.albums: return albums.map(shelfItem)
        case ShelfID.artists: return artists.map(shelfItem)
        case ShelfID.songs: return sortedSongs.map(shelfItem)
        case ShelfID.recentAlbums: return albums.sorted { ($0.modified, $1.title) > ($1.modified, $0.title) }.prefix(200).map(shelfItem)
        case ShelfID.randomAlbums: return albums.shuffled().prefix(60).map(shelfItem)
        case ShelfID.randomSongs: return index.tracks.shuffled().prefix(100).map(shelfItem)
        default: return []
        }
    }

    // MARK: Pages

    public func songPage(browseId: String) -> LocalSongPage? {
        guard let key = BrowseID.key(of: browseId, prefix: BrowseID.albumPrefix), let album = byAlbum[key] else { return nil }
        return LocalSongPage(title: album.title, subtitle: Self.subtitle(album), thumbnailUrl: coverURL(album.artKey), songs: album.tracks.map(song))
    }

    public func artistPage(browseId: String) -> ArtistPage? {
        guard let key = BrowseID.key(of: browseId, prefix: BrowseID.artistPrefix), let artist = byArtist[key] else { return nil }
        let songs = artist.albums.flatMap(\.tracks)
        return ArtistPage(
            songs: Array(songs.prefix(10)).map(song),
            moreSongsBrowseId: browseId,
            sections: [HomeShelf(title: "Albums", items: artist.albums.map(shelfItem))],
            thumbnailUrl: coverURL(artist.artKey),
            name: artist.name
        )
    }

    /// Every song of an artist or album.
    public func allSongs(browseId: String) -> [Song] {
        if let key = BrowseID.key(of: browseId, prefix: BrowseID.artistPrefix), let artist = byArtist[key] {
            return artist.albums.flatMap(\.tracks).map(song)
        }
        return songPage(browseId: browseId)?.songs ?? []
    }

    // MARK: Search

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    public func search(query text: String, filter: SearchFilter) -> [SearchResult] {
        let term = Self.fold(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !term.isEmpty else { return [] }
        let mixed = filter == .all
        var rows: [SearchResult] = []
        if filter == .songs || mixed {
            let hits = index.tracks.filter { Self.fold($0.title + " " + $0.artist + " " + $0.album).contains(term) }
            let ranked = hits.sorted { Self.fold($0.title).hasPrefix(term) && !Self.fold($1.title).hasPrefix(term) }
            for (offset, track) in ranked.prefix(mixed ? 6 : 100).enumerated() {
                rows.append(mixed && offset == 0 ? .topTrack(song(track)) : .track(song(track)))
            }
        }
        if filter == .artists || mixed {
            rows += artists.filter { Self.fold($0.name).contains(term) }.prefix(mixed ? 5 : 60).map { .browse(browseItem($0)) }
        }
        if filter == .albums || mixed {
            rows += albums.filter { Self.fold($0.title + " " + $0.artist).contains(term) }.prefix(mixed ? 5 : 60).map { .browse(browseItem($0)) }
        }
        return rows
    }

    public func suggestions(for input: String) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for row in search(query: input, filter: .all) {
            let name: String
            switch row {
            case .topTrack(let song), .track(let song): name = song.title
            case .browse(let item): name = item.title
            }
            if seen.insert(name.lowercased()).inserted { names.append(name) }
        }
        return Array(names.prefix(8))
    }
}
