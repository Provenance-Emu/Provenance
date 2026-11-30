// CheatCatalogLoader.swift
// PVUI
//
// Looks up the cheats known for the running game when the cheats menu opens:
// the bundled database straight away, the online sources in the background.

import Foundation
import Observation
import PVLibrary
import PVLogging

/// The game the cheats menu is open for, as the cheat sources need it.
struct CheatCatalogQuery: Equatable, Sendable {
    let gameMD5: String?
    let gameTitle: String?
    /// The libretro cheat folder name of the game's system.
    let systemName: String?
    let romSerial: String?

    /// Identifies the game in the session cache; `nil` when nothing identifies it.
    var cacheKey: String? {
        if let gameMD5, !gameMD5.isEmpty { return gameMD5.uppercased() }
        guard let gameTitle, !gameTitle.isEmpty else { return nil }
        return "\(systemName ?? "")|\(gameTitle)"
    }
}

/// The online cheats found for games this session, so that opening the menu
/// again shows them at once. The sources keep their own 24-hour disk cache;
/// this one saves the wait for them to answer.
@MainActor
final class CheatCatalogSessionCache {
    static let shared = CheatCatalogSessionCache()

    /// Games remembered before the oldest is dropped.
    static let capacity = 24

    private var entries: [String: [CheatDatabaseEntry]] = [:]
    private var order: [String] = []

    init() {}

    func online(for key: String) -> [CheatDatabaseEntry]? { entries[key] }

    func invalidate(_ key: String) {
        entries.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }

    func store(_ online: [CheatDatabaseEntry], for key: String) {
        order.removeAll { $0 == key }
        order.append(key)
        entries[key] = online
        while order.count > Self.capacity {
            entries.removeValue(forKey: order.removeFirst())
        }
    }
}

/// Loads the cheats on offer for one game and reports how far it is.
@MainActor
@Observable
final class CheatCatalogLoader {
    /// Where the background online lookup stands.
    enum OnlineState: Equatable, Sendable {
        case idle
        case loading
        case loaded
        /// Some online sources answered and some could not be reached. What
        /// was found is shown; it is not remembered as the full answer.
        case incomplete
        /// No online source could be reached. The list still shows the saved
        /// and bundled cheats, and the cheats fetched earlier if any.
        case failed
    }

    typealias BundledSearch = @Sendable (CheatCatalogQuery) async throws -> [CheatDatabaseEntry]
    /// The flag is true for a refresh the user asked for, which skips the caches.
    typealias OnlineSearch = @Sendable (CheatCatalogQuery, Bool) async -> OnlineCheatSearchResult

    /// The cheats on offer, bundled first, without duplicates. Rebuilt when a
    /// lookup finishes, so that drawing the list does not normalize every code again.
    private(set) var offered: [CheatCatalogItem] = []
    private(set) var isLoadingBundled = false
    private(set) var onlineState: OnlineState = .idle

    /// True from creation until both lookups have finished, and during a refresh.
    var isLoading: Bool { !hasStarted || isLoadingBundled || onlineState == .loading }

    private let query: CheatCatalogQuery
    private let cache: CheatCatalogSessionCache
    private let searchBundled: BundledSearch
    private let searchOnline: OnlineSearch
    private var bundled: [CheatDatabaseEntry] = []
    private var online: [CheatDatabaseEntry] = []
    private var hasStarted = false
    /// The online lookup in flight; a refresh asked for meanwhile runs after it.
    private var onlineTask: Task<Void, Never>?

    init(
        query: CheatCatalogQuery,
        cache: CheatCatalogSessionCache = .shared,
        searchBundled: @escaping BundledSearch = CheatCatalogLoader.defaultBundledSearch,
        searchOnline: @escaping OnlineSearch = CheatCatalogLoader.defaultOnlineSearch
    ) {
        self.query = query
        self.cache = cache
        self.searchBundled = searchBundled
        self.searchOnline = searchOnline
        if let key = query.cacheKey, let cached = cache.online(for: key) {
            online = cached
            onlineState = .loaded
            rebuildOffered()
        }
    }

    /// Loads both sources the first time the menu appears. Later calls do nothing.
    func loadIfNeeded() async {
        guard !hasStarted else { return }
        hasStarted = true
        async let bundledDone: Void = loadBundled()
        // Cheats remembered from earlier this session are already showing.
        if onlineState != .loaded {
            await loadOnline(forceRefresh: false)
        }
        await bundledDone
    }

    /// Fetches the online cheats again, past every cache. The user's refresh.
    /// Asked for while a lookup runs, it starts when that lookup ends.
    func refresh() async {
        hasStarted = true
        async let bundledDone: Void = loadBundled()
        await loadOnline(forceRefresh: true)
        await bundledDone
    }

    private func loadBundled() async {
        guard !isLoadingBundled else { return }
        isLoadingBundled = true
        defer { isLoadingBundled = false }
        do {
            bundled = try await searchBundled(query)
            rebuildOffered()
        } catch {
            WLOG("CheatCatalogLoader: bundled cheat search failed: \(error)")
        }
    }

    private func loadOnline(forceRefresh: Bool) async {
        while let inFlight = onlineTask {
            await inFlight.value
            if !forceRefresh { return }
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runOnlineSearch(forceRefresh: forceRefresh)
            self.onlineTask = nil
        }
        onlineTask = task
        await task.value
    }

    private func runOnlineSearch(forceRefresh: Bool) async {
        onlineState = .loading
        let result = await searchOnline(query, forceRefresh)
        if !result.isComplete, let key = query.cacheKey { cache.invalidate(key) }
        if result.isComplete {
            online = result.entries
            onlineState = .loaded
            if let key = query.cacheKey {
                cache.store(result.entries, for: key)
            }
        } else if result.entries.isEmpty {
            // Quiet by design: no network is an ordinary state for this menu.
            // Whatever was fetched before stays on screen.
            ILOG("CheatCatalogLoader: no online cheat source could be reached")
            onlineState = .failed
        } else {
            // Not cached: the next time the menu opens the sources are asked again.
            online = result.entries + online
            onlineState = .incomplete
        }
        rebuildOffered()
    }

    private func rebuildOffered() {
        offered = CheatCatalog.offered(bundled: bundled, online: online)
    }
}

// MARK: - Sources

extension CheatCatalogLoader {
    /// The bundled databases only, so this never waits on the network.
    nonisolated static let defaultBundledSearch: BundledSearch = { query in
        try await CheatDatabase.shared.searchAllCheats(
            byMD5: query.gameMD5,
            title: query.gameTitle,
            systemIdentifier: query.systemName
        )
    }

    /// The libretro cheat repository, GameHacking.org and, for GameCube and
    /// Wii discs, the Gecko code server.
    nonisolated static let defaultOnlineSearch: OnlineSearch = { query, forceRefresh in
        await CheatDatabase.shared.searchCheatsOnline(
            title: query.gameTitle,
            systemIdentifier: query.systemName,
            romSerial: query.romSerial,
            forceRefresh: forceRefresh
        )
    }
}
