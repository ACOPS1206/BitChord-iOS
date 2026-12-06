import BitChordCore
import Downloads
import Foundation
import InnerTube

/// The local music source (a folder or archive chosen in Files) behind Home, Explore and Search, in
/// the shape the YouTube Music repository answers them (`BrowseCatalog`). Chosen by the active music
/// source (`AppModel.catalog`).
///
/// It answers from the small index kept on this device, so nothing waits on a network. What a folder
/// has no counterpart for answers empty: no continuation, no genre grid (the index doesn't read
/// genres), no separate video results.
struct LocalCatalog: BrowseCatalog {
    let library: LocalMusicLibrary

    func home() async throws -> HomeFeed { HomeFeed(shelves: library.home(), continuation: nil) }
    func homeRecentlyPlayed() async throws -> HomeShelf? { nil }
    func homeSupplement(browseId: String) async throws -> [HomeShelf] { [] }
    func moreHome(token: String) async throws -> HomeFeed { HomeFeed(shelves: [], continuation: nil) }
    func moodAndGenres() async throws -> [MoodGenreSection] { [] }
    func moodGenreShelves(browseId: String, params: String?) async throws -> [HomeShelf] { [] }
    func moodGenreArtwork(browseId: String, params: String?) async throws -> String? { nil }

    func searchPage(query: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        InnerTubeParser.SearchPage(rows: library.search(query: query, filter: filter), continuation: nil)
    }

    func searchContinuation(token: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        InnerTubeParser.SearchPage(rows: [], continuation: nil)
    }

    func searchSuggestions(input: String) async throws -> [String] { library.suggestions(for: input) }

    func searchTypeahead(input: String) async throws -> InnerTubeParser.SearchPage {
        InnerTubeParser.SearchPage(rows: library.search(query: input, filter: .all), continuation: nil)
    }
}
