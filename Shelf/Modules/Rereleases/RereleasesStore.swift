import Foundation
import Observation

/// Loads the listings and keeps them while the app runs, so reopening the module is instant.
@MainActor @Observable
final class RereleasesStore {
    static let shared = RereleasesStore()
    static let usernameKey = "rereleases.username"

    private(set) var listings: RereleaseListings?
    private(set) var error: String?
    private(set) var isLoading = false
    private var loadedUsername: String?

    /// Loads unless the listings for `username` are already here; `force` reloads anyway (pull to refresh).
    func load(username: String, force: Bool = false) async {
        guard !username.isEmpty, force || username != loadedUsername else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            listings = try await Self.fetchListings(username: username)
            loadedUsername = username
            error = nil
        } catch is CancellationError {
        } catch let urlError as URLError where urlError.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Not on the main actor: matching takes about a second in a debug build.
    nonisolated private static func fetchListings(username: String) async throws -> RereleaseListings {
        async let feed = MovieFeed.fetch()
        async let watchlist = Watchlist.fetch(username: username)
        let (loaded, films) = try await (feed, watchlist)
        return RereleaseListings.build(feed: loaded.feed, isCachedFeed: loaded.isCached, watchlist: films, now: .now)
    }
}
