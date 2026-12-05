import BitChordCore
import Foundation
import InnerTube
import NetworkLibrary

/// The Jellyfin server behind Home, Explore and Search, in the shape the YouTube Music repository
/// answers them (`BrowseCatalog`). Chosen by the active music source (`AppModel.catalog`), so the
/// screens, their models and their tests don't know which of the two they are drawing.
///
/// What Jellyfin has no counterpart for answers empty rather than failing: there is no paged home
/// feed (everything arrives at once, so no continuation), no supplement browse ids, and search has
/// no continuation or separate video results.
struct JellyfinCatalog: BrowseCatalog {
    let library: JellyfinMusicLibrary
    /// Where the hearts the server knows are seeded, so a row shows its heart before the Library is opened.
    let likeState: LikeState

    func home() async throws -> HomeFeed {
        // "Recents" is its own request (`homeRecentlyPlayed`), which the page shows at its head.
        let shelves = try await library.home().filter { $0.title != "Recently played" }
        seedHearts()
        return HomeFeed(shelves: shelves, continuation: nil)
    }

    func homeRecentlyPlayed() async throws -> HomeShelf? {
        guard var shelf = try await library.recentlyPlayedShelf() else { return nil }
        shelf.title = HomeScreen.recentsTitle
        return shelf
    }

    private func seedHearts() {
        let library = library
        let likeState = likeState
        Task {
            guard let ids = try? await library.favoriteSongIds() else { return }
            await MainActor.run { likeState.seedLiked(ids) }
        }
    }

    func homeSupplement(browseId: String) async throws -> [HomeShelf] { [] }

    func moreHome(token: String) async throws -> HomeFeed { HomeFeed(shelves: [], continuation: nil) }

    func moodAndGenres() async throws -> [MoodGenreSection] { try await library.genres() }

    func moodGenreShelves(browseId: String, params: String?) async throws -> [HomeShelf] {
        try await library.genreShelves(browseId: browseId)
    }

    func moodGenreArtwork(browseId: String, params: String?) async throws -> String? {
        try await library.genreArtwork(browseId: browseId)
    }

    func searchPage(query: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        InnerTubeParser.SearchPage(rows: try await library.search(query: query, filter: filter), continuation: nil)
    }

    func searchContinuation(token: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        InnerTubeParser.SearchPage(rows: [], continuation: nil)
    }

    func searchSuggestions(input: String) async throws -> [String] {
        try await library.suggestions(for: input)
    }

    func searchTypeahead(input: String) async throws -> InnerTubeParser.SearchPage {
        InnerTubeParser.SearchPage(rows: try await library.search(query: input, filter: .all), continuation: nil)
    }
}
