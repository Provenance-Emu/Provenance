//
//  NearbyLibrariesModel.swift
//  PVSwiftUI
//
//  State for Settings › Library › Nearby Libraries: Bonjour discovery of iFly,
//  iCube and Provenance libraries (Continuity v2), one browse model per opened
//  peer, and copying a game into the local library
//  (docs/superpowers/specs/2026-11-25-one-continuity-package-design.md).
//

#if os(iOS) || os(tvOS)
import Combine
import Foundation
import Observation
import PVLibrary
import PVLibrarySharing
import PVLogging
import PVMediaCache
import PVRealm
import enum PVRemoteLibrary.TransferState
import PVSystems
import PVUIBase
import RealmSwift
import UIKit

/// Parent navigation and peer screens each own discovery while visible.
struct NearbyDiscoveryLifetime {
    var libraryVisible = false
    var peerIDs: Set<String> = []

    func shouldBrowse(environmentEligible: Bool) -> Bool {
        environmentEligible && (libraryVisible || !peerIDs.isEmpty)
    }
}

/// Discovery plus the shared pieces every peer browse needs.
@MainActor
@Observable
final class NearbyLibrariesModel {
    private(set) var snapshot = PeerBrowserSnapshot() {
        didSet { peerModels.values.forEach { $0.receiveEnvironmentChanged() } }
    }
    /// Systems Provenance has a core for; peers and items outside it are hidden.
    private(set) var playableSystems: Set<SystemIdentifier> = []
    private(set) var localIndex = LocalLibraryIndex(entries: [])
    /// "N systems · M games" once a peer's catalogue has been loaded, keyed by peer id.
    private(set) var loadedSummaries: [String: String] = [:]

    @ObservationIgnored private let browser = PeerBrowser()
    /// Copies land here before the importer moves them into the library.
    /// App Caches, not `Imports/`: that folder is watched (see `LibraryStaging`).
    @ObservationIgnored let staging = NearbyLibrariesModel.incomingStaging

    static let incomingStaging = LibraryStaging(
        root: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LibrarySharing/Incoming", isDirectory: true)
    )
    @ObservationIgnored private var browseTask: Task<Void, Never>?
    @ObservationIgnored private var discoveryLifetime = NearbyDiscoveryLifetime()
    @ObservationIgnored private var browseEnvironmentObservation: AnyCancellable?
    @ObservationIgnored private var peerModels: [String: NearbyPeerLibraryModel] = [:]
    /// Loaded on first use, not in `init`: the Keychain is only touched when a peer is opened.
    @ObservationIgnored private var loadedIdentity: PeerIdentity?
    var identity: PeerIdentity {
        if let loadedIdentity { return loadedIdentity }
        // Name Provenance so the iFly/iCube owner knows which app is asking.
        let created = LibrarySourceFactory.identity()
        loadedIdentity = created
        return created
    }

    /// Content servers the user added by URL (phase 5). Passwords are never
    /// stored: the first sign-in uses the one typed in `pendingPasswords`,
    /// and the server's token then lives in the Keychain.
    struct ContentServer: Codable, Hashable, Identifiable {
        var url: URL
        var username: String
        // Older saved servers predate the unsigned browse probe.
        var verifiedAnonymousBrowse: Bool? = nil
        var id: URL { url }
    }

    static let contentServersKey = "LibrarySharing.contentServers"
    private(set) var contentServers: [ContentServer] = {
        guard let data = UserDefaults.standard.data(forKey: NearbyLibrariesModel.contentServersKey) else { return [] }
        return (try? JSONDecoder().decode([ContentServer].self, from: data)) ?? []
    }()
    func reloadContentServers() {
        let data = UserDefaults.standard.data(forKey: Self.contentServersKey)
        let servers = data.flatMap { try? JSONDecoder().decode([ContentServer].self, from: $0) } ?? []
        guard servers != contentServers else { return }
        let ids = Set(servers.map { contentServerPeer($0).id })
        for removed in contentServers.map(contentServerPeer) where !ids.contains(removed.id) {
            peerModels.removeValue(forKey: removed.id)?.cancel()
        }
        contentServers = servers
    }

    @ObservationIgnored private var pendingPasswords: [URL: String] = [:]

    init() {
        browseEnvironmentObservation = NearbyLibraryAutomaticService.shared.manualEnvironmentDidChange.sink { [weak self] in
            self?.refreshBrowsing()
        }
    }

    func addContentServer(url: URL, username: String, password: String, accessToken: String? = nil) {
        let hasCredentials = accessToken != nil || !password.isEmpty || !username.isEmpty
        let server = ContentServer(url: url, username: username,
                                   verifiedAnonymousBrowse: hasCredentials ? nil : true)
        contentServers.removeAll { $0.url == url }
        contentServers.append(server)
        // A re-added server signs in again with the new password. Address-only re-adds clear old credentials.
        pendingPasswords[url] = password.isEmpty ? nil : password
        KeychainECSTokenStore().setToken(accessToken, for: url)
        peerModels[contentServerPeer(server).id]?.cancel()
        peerModels[contentServerPeer(server).id] = nil
        saveContentServers()
    }

    func removeContentServers(at offsets: IndexSet) {
        for server in offsets.map({ contentServers[$0] }) {
            pendingPasswords[server.url] = nil
            UserDefaults.standard.removeObject(forKey: "LibrarySharing.games." + contentServerPeer(server).id)
            KeychainECSTokenStore().setToken(nil, for: server.url)
            peerModels[contentServerPeer(server).id]?.cancel()
            peerModels[contentServerPeer(server).id] = nil
        }
        contentServers.remove(atOffsets: offsets)
        saveContentServers()
    }

    private func saveContentServers() {
        UserDefaults.standard.set(try? JSONEncoder().encode(contentServers), forKey: Self.contentServersKey)
    }

    /// A content server presented as a peer, so the browse screen is shared.
    func contentServerPeer(_ server: ContentServer) -> DiscoveredPeer {
        DiscoveredPeer(app: .contentServer, serviceName: (server.url.host ?? "Content Server") + (server.url.port.map { ":\($0)" } ?? ""), advertisement: PeerAdvertisement(
            payloadVersion: 1, sessionId: "", sharesLibrary: true, peerId: server.url.absoluteString, urlCandidates: [server.url]
        ))
    }

    /// The source for a content server: the typed password once, then the Keychain token.
    func contentServerSource(for peer: DiscoveredPeer) -> ECSSource? {
        guard let url = peer.baseURLs.first else { return nil }
        let server = contentServers.first(where: { $0.url == url })
        return ECSSource(
            server: url, username: server?.username ?? "", password: pendingPasswords.removeValue(forKey: url),
            deviceName: identity.name, systems: playableSystems, tokens: KeychainECSTokenStore()
        )
    }

    /// This device's own peer id: with Share This Library on, its own adverts
    /// show up in the browse and must be left out.
    private(set) var ownPeerId: String?

    /// Peers worth listing: libraries whose app serves a system Provenance
    /// plays, never this device itself.
    var visiblePeers: [DiscoveredPeer] {
        snapshot.peers.filter { $0.isVisible(ownPeerId: ownPeerId, playable: playableSystems) }
    }

    /// A browse failure, for the status footer. An empty list with a failed
    /// browse must not look like "no peers".
    var browseProblems: [BrowseProblem] {
        switch snapshot.state {
        case .failed(let reason):
            return [BrowseProblem(message: "Couldn't search for nearby libraries: \(reason)")]
        case .waiting(let reason, let denied) where !denied:
            return [BrowseProblem(message: "Waiting to search for nearby libraries: \(reason)")]
        default:
            return []
        }
    }

    struct BrowseProblem: Identifiable {
        let message: String
        var id: String { message }
    }

    func start() {
        loadLocalLibrary()
        discoveryLifetime.libraryVisible = true
        refreshBrowsing()
    }

    func peerDidAppear(_ peerID: String) {
        discoveryLifetime.peerIDs.insert(peerID)
        refreshBrowsing()
    }

    func peerDidDisappear(_ peerID: String) {
        discoveryLifetime.peerIDs.remove(peerID)
        refreshBrowsing()
    }

    private func startBrowsing() {
        guard browseTask == nil else { return }
        ownPeerId = identity.continuityPeerID
        loadLocalLibrary()
        let staging = staging
        Task.detached(priority: .utility) { staging.sweep() }
        let stream = browser.snapshots()
        browseTask = Task { [weak self] in
            for await snapshot in stream {
                guard !Task.isCancelled else { return }
                self?.snapshot = snapshot
            }
        }
    }

    func stop() {
        discoveryLifetime.libraryVisible = false
        refreshBrowsing()
    }

    private func refreshBrowsing() {
        if discoveryLifetime.shouldBrowse(environmentEligible: NearbyLibraryAutomaticService.shared.allowsManualDiscovery) {
            startBrowsing()
        } else {
            stopBrowsing()
        }
    }

    private func stopBrowsing() {
        browseTask?.cancel()
        browseTask = nil
        browser.stop()
        snapshot = PeerBrowserSnapshot()
    }

    /// One browse model per peer, kept so returning to a peer reuses its
    /// token, cached catalogue and art.
    func peerModel(for peer: DiscoveredPeer) -> NearbyPeerLibraryModel {
        if let existing = peerModels[peer.id] { return existing }
        let model = NearbyPeerLibraryModel(peer: peer, owner: self)
        peerModels[peer.id] = model
        return model
    }

    /// The browse model behind a pushed `.peer` screen. Cached models win, so an open
    /// screen survives its peer dropping out of the browse for a moment.
    func peerModel(forPeerID id: String) -> NearbyPeerLibraryModel? {
        if let existing = peerModels[id] { return existing }
        let listed = visiblePeers + contentServers.map(contentServerPeer)
        return listed.first { $0.id == id }.map(peerModel(for:))
    }

    func didLoad(_ catalogue: RemoteCatalogue, for peer: DiscoveredPeer) {
        let systems = catalogue.systems.filter(playableSystems.contains).count
        let games = catalogue.filtered(to: playableSystems).items.count
        loadedSummaries[peer.id] = "\(systems) system\(systems == 1 ? "" : "s") · \(games) game\(games == 1 ? "" : "s")"
    }

    func isInLibrary(_ item: RemoteLibraryItem) -> Bool {
        localIndex.contains(item)
    }

    /// The library lists the game but its file is not on this device (an iCloud entry
    /// not downloaded, or a purged cache), so the peer's copy can fill it in.
    func isMissingFile(_ item: RemoteLibraryItem) -> Bool {
        localIndex.isMissingFile(item)
    }

    func isDiscovered(_ peer: DiscoveredPeer) -> Bool {
        snapshot.peers.contains { $0.id == peer.id && $0.advertisement.peerId == peer.advertisement.peerId }
    }

    // MARK: - Local library

    fileprivate func refreshPlayableSystems() {
        guard let realm = try? Realm(configuration: RealmConfiguration.realmConfig) else { return }
        updatePlayableSystems(in: realm)
    }

    private func updatePlayableSystems(in realm: Realm) {
        // Lite builds carry records for cores they do not ship.
        let available = Set(realm.objects(PVSystem.self)
            .filter { system in system.cores.contains { !$0.disabled && $0.hasCoreClass } }
            .compactMap { SystemIdentifier(rawValue: $0.identifier) })
        if playableSystems != available { playableSystems = available }
    }

    /// Reads which systems have a core and the MD5s of the games on the
    /// systems peers can serve. Single-file images only: Provenance hashes the
    /// cue/m3u/gdi text of CD sets, which never matches a peer's MD5.
    func loadLocalLibrary() {
        do {
            let realm = try Realm(configuration: RealmConfiguration.realmConfig)
            updatePlayableSystems(in: realm)

            let shareable = PeerApp.allCases.reduce(into: Set<SystemIdentifier>()) {
                $0.formUnion(SystemMap.systems(servedBy: $1))
            }
            let ids = shareable.map(\.rawValue)
            let resolver = FileLocationResolver.shared
            let entries: [LocalLibraryEntry] = realm.objects(PVGame.self)
                .filter("systemIdentifier IN %@ AND contentless == false", ids)
                .compactMap { game in
                    guard let system = SystemIdentifier(rawValue: game.systemIdentifier), !game.md5Hash.isEmpty else {
                        return nil
                    }
                    let path = game.file?.partialPath ?? ""
                    let isOnDisk = !path.isEmpty && FileManager.default.fileExists(atPath: resolver.bestURL(for: path).path)
                    return LocalLibraryEntry(
                        md5: game.md5Hash,
                        systemIdentifier: system,
                        sizeBytes: Int64(game.fileSize),
                        isSingleFileImage: LocalLibraryEntry.isSingleFileImage(
                            primaryFileExtension: (game.romPath as NSString).pathExtension,
                            relatedFileCount: game.relatedFiles.count
                        ),
                        isOnDisk: isOnDisk
                    )
                }
            localIndex = LocalLibraryIndex(entries: entries)
        } catch {
            ELOG("Nearby Libraries: couldn't read the local library: \(error)")
        }
    }
}

/// Where one copy stands, for its row.
enum NearbyCopyState: Equatable {
    case preparing(LibraryBrowseProgress)
    /// 0...1 over the game's files.
    case downloading(Double)
    case verifying
    /// The importer has the files; the game appears in the library once it's done.
    case importing
    case completed
    case failed(String)

    var isActive: Bool {
        switch self {
        case .preparing, .downloading, .verifying: return true
        case .importing, .completed, .failed: return false
        }
    }

    /// What the shared progress views show for this copy; nil once it is done.
    var transferState: TransferState? {
        switch self {
        case .preparing: return .queued
        case .downloading(let fraction): return .downloading(fraction)
        case .verifying: return .verifying
        case .importing: return .importing
        case .completed: return nil
        case .failed(let message): return .failed(message)
        }
    }
}

/// Browsing one peer: auth or pairing, catalogue, art, copies.
@MainActor
@Observable
final class NearbyPeerLibraryModel {
    enum Phase: Equatable {
        case idle
        case loading(LibraryBrowseProgress)
        case loaded
        /// The peer wants PIN pairing first. Offer to show a PIN on the other device.
        case needsPairing
        /// The PIN is on the other screen; waiting for the user to type it.
        case enteringCode(PINRequest)
        case confirmingCode
        case failed(String)
    }

    let peer: DiscoveredPeer
    private(set) var phase: Phase = .idle
    private(set) var catalogue: RemoteCatalogue? {
        didSet { catalogueRevision &+= 1 }
    }
    struct ServerLibrary: Identifiable {
        let id: String
        let name: String
    }
    private(set) var serverLibraries: [ServerLibrary] = []
    private(set) var nextServerPage: ECSSource.CatalogueCursor?
    private(set) var loadingMore = false
    private(set) var pageError: String?
    private(set) var selectedLibraryID = ""
    var searchText = "" {
        didSet {
            guard peer.app == .contentServer, searchText != oldValue else { return }
            searchTask?.cancel()
            searchTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
                self?.reloadCatalogue()
            }
        }
    }
    private(set) var importedGameIDs: [String: String] = [:]
    private(set) var activeServerGame: RemoteLibraryItem?

    /// Set when a code entry was rejected, shown under the code field.
    private(set) var codeError: String?
    private(set) var artwork: [String: UIImage] = [:]
    /// Covers written to the media cache, by item id, so the library's own cells can draw them.
    private(set) var coverKeys: [String: String] = [:]
    /// Copies started from this peer, by item id.
    private(set) var copies: [String: NearbyCopyState] = [:]

    @ObservationIgnored private weak var owner: NearbyLibrariesModel?
    @ObservationIgnored private var copyTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var copyGenerations: [String: UUID] = [:]
    @ObservationIgnored private var receiveEnvironmentObservation: AnyCancellable?
    @ObservationIgnored private let source: any LibrarySource
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var pairedThisSession = false
    @ObservationIgnored private var artRequested: Set<String> = []
    @ObservationIgnored private var libraryGames: [String: PVGame] = [:]
    /// The load whose partial results are on screen, while a whole library is still arriving.
    @ObservationIgnored private var partialLoad: UUID?
    @ObservationIgnored private var wholeLoad: UUID?
    /// When partial results last reached the screen, so a large library redraws a few times a second at most.
    @ObservationIgnored private var lastPartialShown: Date?
    /// False while the games on screen are only the first part of a library that is still arriving.
    @ObservationIgnored private var catalogueComplete = false
    /// Counts catalogue changes, so `sections` regroups only when the games change.
    @ObservationIgnored private var catalogueRevision = 0
    @ObservationIgnored private var sectionsCache: (revision: Int, search: String, playable: Set<SystemIdentifier>, value: [SystemSection], all: [RemoteLibraryItem])?
    /// When the catalogue was last read in full, so a return visit refreshes it behind the scenes.
    @ObservationIgnored private var loadedAt: Date?
    /// The content-server library and search the games on screen were read for.
    @ObservationIgnored private var catalogueSelection: String?
    /// The library and search the user has chosen now.
    private var requestedSelection: String { selectedLibraryID + "\n" + searchText }
    /// How old a content server's catalogue can be before a visit reads it again (iFly uses the same).
    private static let refreshInterval: TimeInterval = 600

    init(peer: DiscoveredPeer, owner: NearbyLibrariesModel) {
        self.peer = peer
        self.owner = owner
        if peer.app == .contentServer {
            importedGameIDs = UserDefaults.standard.dictionary(forKey: "LibrarySharing.games." + peer.id) as? [String: String] ?? [:]
        }
        let peerSource: any LibrarySource = LibrarySourceFactory.peerSource(for: peer, identity: owner.identity, systems: owner.playableSystems)
        if peer.app == .contentServer, let server = owner.contentServerSource(for: peer) {
            source = server
        } else {
            source = peerSource
        }
        receiveEnvironmentObservation = NearbyLibraryAutomaticService.shared.manualEnvironmentDidChange.sink { [weak self] in
            self?.receiveEnvironmentChanged()
        }
    }

    var title: String { catalogue?.deviceName ?? peer.serviceName }

    struct SystemSection: Identifiable {
        let system: SystemIdentifier
        let items: [RemoteLibraryItem]
        var id: SystemIdentifier { system }
    }

    /// Supported items grouped by system, in system order.
    /// Read several times per redraw, so it is grouped and sorted once per change to the games or the search.
    var sections: [SystemSection] {
        guard let catalogue, let owner else { return [] }
        // A content server filters by search itself, so the local search text doesn't change its sections.
        let search = peer.app == .contentServer ? "" : searchText
        let playableSystems = owner.playableSystems
        if let cached = sectionsCache, cached.revision == catalogueRevision,
           cached.search == search, cached.playable == playableSystems {
            return cached.value
        }
        let playable = catalogue.filtered(to: playableSystems).items.filter {
            search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)
        }
        let value = Dictionary(grouping: playable) { $0.systemIdentifier ?? .Unknown }
            .sorted { $0.key < $1.key }
            .map { group in
                SystemSection(
                    system: group.key,
                    items: group.value.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
                )
            }
        let all = value.flatMap(\.items).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        sectionsCache = (catalogueRevision, search, playableSystems, value, all)
        return value
    }

    /// Every playable game across systems, by title.
    var allItems: [RemoteLibraryItem] {
        _ = sections
        return sectionsCache?.all ?? []
    }

    /// Items on systems Provenance can't play, shown as a count only.
    var unsupportedCount: Int {
        guard let catalogue, let owner else { return 0 }
        return catalogue.items.count - catalogue.filtered(to: owner.playableSystems).items.count
    }

    func isMissingFile(_ item: RemoteLibraryItem) -> Bool {
        owner?.isMissingFile(item) ?? false
    }

    func isInLibrary(_ item: RemoteLibraryItem) -> Bool {
        owner?.isInLibrary(item) ?? false
    }

    /// A generation becomes permanently stale on foreground, trust, discovery or emulation loss.
    func receiveEnvironmentChanged() {
        guard peer.app == .iCube, !manualReceiveEligible else { return }
        cancelManualCopies()
    }

    private var manualReceiveEligible: Bool {
        guard let owner, let peerID = peer.advertisement.peerId else { return false }
        return NearbyLibraryAutomaticService.shared.canReceiveManually(from: peerID) && owner.isDiscovered(peer)
    }

    private func isCurrentCopy(_ itemID: String, generation: UUID) -> Bool {
        copyGenerations[itemID] == generation && (peer.app != .iCube || manualReceiveEligible)
    }

    private func cancelManualCopies() {
        for id in copyTasks.keys {
            copyGenerations[id] = nil
            copies[id] = nil
            copyTasks[id]?.cancel()
        }
    }

    // MARK: - Browse

    /// Reacquires discovery on every appearance, including cached non-idle catalogues.
    func appear() {
        owner?.peerDidAppear(peer.id)
        if phase == .idle {
            load()
        } else if phase == .loaded, peer.app == .contentServer, loadTask == nil,
                  Self.needsRefresh(loadedAt: loadedAt) {
            // The games already shown stay up while the server is read again.
            load(keepCatalogue: true)
        }
    }

    /// Whether a content server's catalogue read at `loadedAt` should be read again on a visit.
    /// A library that never finished loading has no `loadedAt`, so it is always read again.
    static func needsRefresh(loadedAt: Date?, now: Date = Date()) -> Bool {
        loadedAt.map { now.timeIntervalSince($0) > refreshInterval } ?? true
    }

    /// How long partial results wait between redraws once the first games are on screen.
    static let partialRedrawInterval: TimeInterval = 0.5

    /// Whether newly arrived partial results should be drawn now.
    static func drawsPartial(lastDrawn: Date?, now: Date, showingGames: Bool) -> Bool {
        guard showingGames, let lastDrawn else { return true }
        return now.timeIntervalSince(lastDrawn) >= partialRedrawInterval
    }

    enum LoadFailure: Equatable {
        /// The games on screen stay, with the error above them.
        case keepLibrary
        /// Only part of the library is on screen; it stays, marked incomplete, and is read again on the next visit.
        case keepIncompleteLibrary
        /// Nothing usable is on screen, so the failure screen with its retry is shown.
        case showFailure
    }

    /// What a failed load leaves on screen.
    /// - Parameter sameSelection: false when the games on screen were read for another library or search.
    static func failure(loadingMore: Bool, showingGames: Bool, libraryComplete: Bool, sameSelection: Bool = true) -> LoadFailure {
        if loadingMore { return .keepLibrary }
        // Games from another library or search would read as results for the new choice.
        guard showingGames, sameSelection else { return .showFailure }
        return libraryComplete ? .keepLibrary : .keepIncompleteLibrary
    }

    /// True while the rest of a content server's library is still arriving after the first games.
    var isLoadingRest: Bool { loadingMore && nextServerPage == nil }

    /// Systems with playable games, for a system filter.
    var systems: [SystemIdentifier] { sections.map(\.system) }

    func selectLibrary(_ id: String) {
        guard selectedLibraryID != id else { return }
        selectedLibraryID = id
        searchTask?.cancel()
        if peer.app == .contentServer {
            // Another library's games would sit under this one's name, so its games load from scratch.
            catalogue = nil
            catalogueSelection = nil
            catalogueComplete = false
            loadedAt = nil
        }
        reloadCatalogue()
    }

    private func reloadCatalogue() {
        loadTask?.cancel()
        loadTask = nil
        load(keepCatalogue: true)
    }

    func load(keepCatalogue: Bool = false, more: Bool = false) {
        guard loadTask == nil else { return }
        if more {
            guard nextServerPage != nil else { return }
        } else {
            nextServerPage = nil
            if !keepCatalogue || catalogue == nil { phase = .loading(.connecting) }
        }
        loadingMore = more
        pageError = nil
        let id = UUID()
        loadID = id
        loadTask = Task { [weak self] in
            await self?.runLoad(more: more)
            if self?.loadID == id {
                self?.loadTask = nil
                self?.loadingMore = false
            }
        }
    }

    /// Stops polling (consent or approval) when the view goes away.
    func cancel() {
        if peer.app == .iCube || peer.app == .contentServer { cancelManualCopies() }
        owner?.peerDidDisappear(peer.id)
        searchTask?.cancel()
        loadTask?.cancel()
        loadTask = nil
        // Partial results still on their way from the cancelled load are dropped.
        wholeLoad = nil
        partialLoad = nil
        loadingMore = false
        if case .loading = phase { phase = .idle }
        if case .enteringCode(let request) = phase {
            request.cancel()
            phase = .needsPairing
        }
        if phase == .confirmingCode { phase = .needsPairing }
    }

    private func runLoad(more: Bool) async {
        do {
            var loadedSelection: String?
            if let ecs = source as? ECSSource, serverLibraries.isEmpty {
                let available = try await ecs.libraries()
                try Task.checkCancellation()
                serverLibraries = available.map { ServerLibrary(id: $0.id, name: $0.name) }
            }
            let report: @Sendable (LibraryBrowseProgress) -> Void = { [weak self] progress in
                Task { @MainActor in
                    guard let self, case .loading = self.phase else { return }
                    self.phase = .loading(progress)
                }
            }
            let loaded: RemoteCatalogue
            if let ecs = source as? ECSSource, more, let cursor = nextServerPage {
                // Kept for a cursor left over from an older load; whole loads leave none.
                let page = try await ecs.browseCatalogue(after: cursor)
                try Task.checkCancellation()
                nextServerPage = page.next
                loadedSelection = catalogueSelection
                var updated = page.catalogue
                if let catalogue {
                    let existing = Set(catalogue.items.map(\.id))
                    updated.items = catalogue.items + updated.items.filter { !existing.contains($0.id) }
                }
                loaded = updated
            } else if let ecs = source as? ECSSource {
                let ids = serverLibraries.map(\.id).filter { selectedLibraryID.isEmpty || $0 == selectedLibraryID }
                // A saved tab can create its source before the app finishes loading its cores.
                owner?.refreshPlayableSystems()
                // The whole library is read up front, like iFly, so scrolling never waits on the server.
                // The first games are shown as soon as they arrive, unless older results are already up.
                let generation = loadID
                let selection = requestedSelection
                // Games read for another search are replaced as soon as the new results start arriving.
                let showingOtherSelection = catalogue != nil && catalogueSelection != selection
                if showingOtherSelection { loadedAt = nil }
                wholeLoad = generation
                if catalogue == nil || phase != .loaded || !catalogueComplete || showingOtherSelection { partialLoad = generation }
                defer { if wholeLoad == generation { wholeLoad = nil } }
                loaded = try await ecs.wholeCatalogue(
                    libraryIDs: ids, search: searchText, playableSystems: owner?.playableSystems
                ) { [weak self] partial in
                    Task { @MainActor in self?.showPartial(partial, of: generation, selection: selection) }
                }
                try Task.checkCancellation()
                wholeLoad = nil
                nextServerPage = nil
                loadedAt = Date()
                loadedSelection = selection
            } else {
                loaded = try await source.catalogue(progress: report)
            }
            try Task.checkCancellation()
            if peer.app == .iCube, let continuity = source as? ContinuityPeerSource {
                // Manual and automatic copies from iCube are bound to the key it granted access with.
                await LibrarySharingService.shared.rememberBrowsedPeer(continuity, name: peer.serviceName)
            }
            catalogue = loaded
            catalogueSelection = loadedSelection
            catalogueComplete = true
            RecoverySourceDirectory.noteCatalogueLoaded(from: peer)
            phase = .loaded
            owner?.didLoad(loaded, for: peer)
        } catch is CancellationError {
            return
        } catch LibrarySharingError.notPaired where !pairedThisSession {
            phase = .needsPairing
        } catch LibrarySharingError.notPaired {
            // Paired, yet still refused: the owner hasn't granted this device access.
            phase = .failed("\(title) isn't sharing its library with this device. Check Library Sharing in \(peer.appDisplayName).")
        } catch {
            guard !Task.isCancelled else { return }
            WLOG("Nearby Libraries: browsing \(peer.serviceName) failed: \(error)")
            let sameSelection = !(source is ECSSource) || catalogueSelection == requestedSelection
            switch Self.failure(loadingMore: more, showingGames: catalogue != nil && phase == .loaded,
                                libraryComplete: catalogueComplete, sameSelection: sameSelection) {
            case .keepLibrary:
                // A failed refresh keeps the games already on screen and says what went wrong above them.
                pageError = error.localizedDescription
            case .keepIncompleteLibrary:
                loadedAt = nil
                pageError = "Only part of the library loaded. Refresh or open it again to read the rest. (\(error.localizedDescription))"
            case .showFailure:
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Shows the games read so far while the rest of the library arrives.
    private func showPartial(_ partial: RemoteCatalogue, of generation: UUID, selection: String) {
        // Results for the same library and search only grow; results for a new one replace the old games.
        let sameSelection = catalogueSelection == selection
        guard loadID == generation, loadTask != nil, wholeLoad == generation, partialLoad == generation,
              !partial.items.isEmpty, !sameSelection || partial.items.count >= catalogue?.items.count ?? 0 else { return }
        // The first games show at once; after that a large library redraws a few times a second at most.
        // The finished load replaces whatever partial list is up, so a skipped update loses nothing.
        let now = Date()
        guard Self.drawsPartial(lastDrawn: lastPartialShown, now: now, showingGames: phase == .loaded && sameSelection) else { return }
        lastPartialShown = now
        catalogue = partial
        catalogueSelection = selection
        // Until the whole library arrives, leaving or a failure keeps it marked as incomplete.
        catalogueComplete = false
        loadedAt = nil
        loadingMore = true
        if phase != .loaded { phase = .loaded }
    }

    // MARK: - PIN pairing

    /// Asks the peer to show a PIN; `submitCode` hands the typed PIN back.
    func beginPairing() {
        guard let continuity = source as? ContinuityPeerSource else { return }
        codeError = nil
        phase = .loading(.connecting)
        loadTask = Task { [weak self] in
            do {
                try await continuity.pair { _ in
                    guard let self else { throw CancellationError() }
                    return try await self.awaitPIN()
                }
                self?.pairedThisSession = true
                self?.loadTask = nil
                self?.load()
                return
            } catch LibrarySharingError.wrongCode {
                self?.codeError = LibrarySharingError.wrongCode.localizedDescription
                self?.phase = .needsPairing
            } catch is CancellationError {
                return
            } catch {
                self?.phase = .failed(error.localizedDescription)
            }
            self?.loadTask = nil
        }
    }

    func submitCode(_ code: String, for request: PINRequest) {
        codeError = nil
        phase = .confirmingCode
        request.resume(with: code)
    }

    private func awaitPIN() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            phase = .enteringCode(PINRequest(continuation))
        }
    }

    // MARK: - Copy

    /// Copies `item` into staging, verified, then hands every game file to the
    /// importer with the mapped system. Tapping again after a failure resumes
    /// from the partial files and the cached pull manifest.
    func copy(_ item: RemoteLibraryItem, playAfterImport: Bool = false, temporarily: Bool = false) {
        guard copyTasks[item.id] == nil, let owner, let system = item.systemIdentifier else { return }
        guard peer.app != .iCube || manualReceiveEligible else { return }
        guard peer.app != .contentServer || activeServerGame == nil else { return }
        if peer.app == .contentServer { activeServerGame = item }
        let generation = UUID()
        copyGenerations[item.id] = generation
        #if os(tvOS)
        let localRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let localRoot = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
        let temporaryRoot = temporarily
            ? localRoot.appendingPathComponent(PVGame.temporaryServerGamesDirectory).appendingPathComponent(generation.uuidString)
            : nil
        let staging = temporaryRoot.map(LibraryStaging.init(root:)) ?? owner.staging
        let puller = LibraryPuller(staging: staging, peerKey: peer.id)
        let source = source
        copies[item.id] = .preparing(.connecting)
        copyTasks[item.id] = Task { [weak self] in
            var handedOff = false
            defer {
                if let temporaryRoot, !handedOff { staging.discard(temporaryRoot) }
                if self?.activeServerGame?.id == item.id { self?.activeServerGame = nil }
            }
            do {
                if source.app == .iCube {
                    _ = try await NearbyLibraryReceiveService.receive(
                        item, source: source, peerKey: self?.peer.id ?? "icube", staging: staging, checkEligibility: { [weak self] in
                        guard self?.isCurrentCopy(item.id, generation: generation) == true else { throw CancellationError() }
                    }) { progress in
                        Task { @MainActor in
                            guard self?.isCurrentCopy(item.id, generation: generation) == true else { return }
                            self?.update(item.id, with: progress)
                        }
                    }
                    try Task.checkCancellation()
                    guard self?.isCurrentCopy(item.id, generation: generation) == true else { throw CancellationError() }
                    self?.copies[item.id] = .completed
                    self?.copyTasks[item.id] = nil
                    self?.copyGenerations[item.id] = nil
                    return
                }
                let pulled = try await puller.pull(item, from: source) { progress in
                    Task { @MainActor in self?.update(item.id, with: progress) }
                }
                if !pulled.skippedKinds.isEmpty {
                    ILOG("Nearby Libraries: \(item.title): left \(pulled.skippedKinds.joined(separator: ", ")) on the other device")
                }
                try Task.checkCancellation()
                if source.app == .contentServer {
                    try ECSDownloadedGame.validate(pulled)
                    guard !GameImporter.shared.isPausedForEmulation else { throw CancellationError() }
                    let queued = ImportQueueItem(url: pulled.primaryFile)
                    queued.userChosenSystem = system
                    if let temporaryRoot {
                        let gameID = await queued.gameMD5Async()?.uppercased()
                        try Task.checkCancellation()
                        guard let gameID, let realm = try? await Realm(configuration: RealmConfiguration.realmConfig),
                              let systemInfo = realm.object(ofType: PVSystem.self, forPrimaryKey: system.rawValue) else {
                            throw LibrarySharingError.itemUnavailable
                        }
                        let path = pulled.primaryFile.resolvingSymlinksInPath().path
                        let base = localRoot.resolvingSymlinksInPath().path + "/"
                        guard path.hasPrefix(base) else { throw LibrarySharingError.itemUnavailable }
                        let relativePath = String(path.dropFirst(base.count))
                        let game = PVGame()
                        game.title = item.title
                        game.md5Hash = gameID
                        game.romPath = relativePath
                        game.file = PVFile(withPartialPath: relativePath)
                        game.system = systemInfo
                        game.systemIdentifier = system.rawValue
                        self?.copyTasks[item.id] = nil
                        self?.copyGenerations[item.id] = nil
                        self?.copies[item.id] = nil
                        handedOff = true
                        SceneCoordinator.shared.launchTemporaryServerGame(game, folder: temporaryRoot)
                        return
                    }
                    queued.requiresContentBasedDuplicateCheck = true
                    await GameImporter.shared.addImport(queued)
                    let accepted = await GameImporter.shared.importQueue.contains { $0.id == queued.id }
                    if accepted {
                        self?.copies[item.id] = .importing
                        GameImporter.shared.startProcessing()
                        try await NearbyImportCompletion(item: queued).wait()
                    }
                    guard let realm = try? await Realm(configuration: RealmConfiguration.realmConfig) else {
                        throw LibrarySharingError.itemUnavailable
                    }
                    // The importer reports the row's UUID, while Realm's primary key is the ROM identity MD5.
                    let imported = queued.gameDatabaseID.flatMap { realm.objects(PVGame.self).filter("id == %@", $0).first }
                    let game: PVGame?
                    if let imported {
                        game = imported
                    } else if let md5 = await queued.gameMD5Async() {
                        game = realm.object(ofType: PVGame.self, forPrimaryKey: md5.uppercased())
                    } else {
                        game = nil
                    }
                    guard let game, game.systemIdentifier == system.rawValue else {
                        throw LibrarySharingError.itemUnavailable
                    }
                    try Task.checkCancellation()
                    self?.importedGameIDs[item.id] = game.md5Hash
                    if let self { UserDefaults.standard.set(self.importedGameIDs, forKey: "LibrarySharing.games." + self.peer.id) }
                    staging.markHandedOff(pulled.folder)
                    self?.copies[item.id] = .completed
                    if playAfterImport { SceneCoordinator.shared.launchGame(game.freeze()) }
                    self?.copyTasks[item.id] = nil
                    self?.copyGenerations[item.id] = nil
                    return
                }
                // The library already lists this game without its file: put the file where
                // the game expects it. The game, its saves and its artwork stay as they are.
                if let md5 = item.md5, self?.isMissingFile(item) == true,
                   await MissingROMRecoveryService.shared.restore(pulled, toGameWithMD5: md5, staging: staging) {
                    self?.owner?.loadLocalLibrary()
                    self?.copies[item.id] = .completed
                    self?.copyTasks[item.id] = nil
                    self?.copyGenerations[item.id] = nil
                    return
                }
                await GameImporter.shared.addImports(forPaths: pulled.gameFiles, targetSystem: system)
                GameImporter.shared.startProcessing()
                staging.markHandedOff(pulled.folder)
                self?.copies[item.id] = .importing
            } catch is CancellationError {
                self?.copies[item.id] = nil
            } catch {
                guard self?.isCurrentCopy(item.id, generation: generation) == true else {
                    self?.copyTasks[item.id] = nil
                    return
                }
                WLOG("Nearby Libraries: copying \(item.title) from \(self?.peer.serviceName ?? "?") failed: \(error)")
                self?.copies[item.id] = .failed(error.localizedDescription)
            }
            self?.copyTasks[item.id] = nil
            self?.copyGenerations[item.id] = nil
        }
    }

    /// Stops a copy. Its partial files stay, so copying again resumes.
    func cancelCopy(_ item: RemoteLibraryItem) {
        if peer.app == .iCube {
            copyGenerations[item.id] = nil
            copies[item.id] = nil
        }
        copyTasks[item.id]?.cancel()
    }

    private func update(_ itemId: String, with progress: LibraryPullProgress) {
        guard copies[itemId]?.isActive == true else { return }
        switch progress {
        case .preparing(let step):
            copies[itemId] = .preparing(step)
        case let .downloading(_, _, _, done, total):
            let fraction = total > 0 ? Double(done) / Double(total) : 0
            if case .downloading(let previous) = copies[itemId], previous > fraction { return }
            copies[itemId] = .downloading(fraction)
        case .verifying:
            copies[itemId] = .verifying
        }
    }

    // MARK: - Art

    /// What a cover request is known by. A cover the server changes has a new key, so it is read again.
    static func artworkRequestKey(for item: RemoteLibraryItem) -> String {
        item.id + "|" + (item.artKey ?? "")
    }

    func loadArtwork(for item: RemoteLibraryItem) async {
        let request = Self.artworkRequestKey(for: item)
        guard item.artKey != nil, artRequested.insert(request).inserted else { return }
        guard let data = try? await source.artwork(for: item), let image = UIImage(data: data) else { return }
        artwork[item.id] = image
        let key = "nearby-cover|\(peer.id)|\(request)"
        let written = await Task.detached(priority: .utility) {
            (try? PVMediaCache.writeImage(toDisk: image, withKey: key)) != nil
        }.value
        if written {
            coverKeys[item.id] = key
        } else {
            // The library's cells read covers from the media cache, so let the next appearance try again.
            WLOG("Nearby Libraries: couldn't cache the cover of \(item.title)")
            artRequested.remove(request)
        }
    }

    /// `item` as a game the library's cells can draw. It is not in the database and has no file.
    func libraryGame(for item: RemoteLibraryItem) -> PVGame {
        let cover = coverKeys[item.id] ?? ""
        let system = item.systemIdentifier?.rawValue ?? ""
        // A refresh can rename a game or move it to another system, so both are part of the key.
        let cacheKey = [item.id, cover, item.title, system].joined(separator: "|")
        if let cached = libraryGames[cacheKey] { return cached }
        let game = PVGame()
        game.id = Self.libraryGameID(for: item)
        game.md5Hash = game.id
        game.title = item.title
        game.systemIdentifier = system
        game.customArtworkURL = cover
        libraryGames[cacheKey] = game
        return game
    }

    /// The id of `item`'s cell: unique per peer, and never a real game's id.
    static func libraryGameID(for item: RemoteLibraryItem) -> String {
        "remote|" + item.source.rawValue + "|" + item.id
    }
}
extension NearbyPeerLibraryModel {
    func canPlay(_ item: RemoteLibraryItem) -> Bool { localGame(item) != nil }

    func play(_ item: RemoteLibraryItem) {
        guard let game = localGame(item) else { return }
        SceneCoordinator.shared.launchGame(game.freeze())
    }

    private func localGame(_ item: RemoteLibraryItem) -> PVGame? {
        guard let id = importedGameIDs[item.id] ?? item.md5?.uppercased(),
              let realm = try? Realm(configuration: RealmConfiguration.realmConfig),
              let game = realm.object(ofType: PVGame.self, forPrimaryKey: id),
              game.systemIdentifier == item.systemIdentifier?.rawValue else { return nil }
        return game
    }

}
/// A PIN the other device is showing, waiting for the user to type it.
/// Answered once: by `resume(with:)`, or by `cancel()` when the screen goes away.
@MainActor
final class PINRequest: Equatable {
    private var continuation: CheckedContinuation<String, Error>?

    init(_ continuation: CheckedContinuation<String, Error>) {
        self.continuation = continuation
    }

    func resume(with pin: String) {
        continuation?.resume(returning: pin)
        continuation = nil
    }

    func cancel() {
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }

    nonisolated static func == (lhs: PINRequest, rhs: PINRequest) -> Bool { lhs === rhs }
}
#endif
