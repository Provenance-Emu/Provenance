//
//  ContinuityPeerSource.swift
//  PVLibrarySharing
//
//  A nearby iFly, iCube or Provenance library over Continuity v2 (ContinuityKit 2.0).
//

#if canImport(Network) && !os(watchOS)
import ContinuityKit
import Foundation
import PVSystems

/// Browses and copies from one Continuity v2 peer.
///
/// Every request goes over TLS pinned to the key in the peer's advert. The first
/// browse asks the peer for `browse` and `copy`: the owner there is asked about a
/// device it doesn't know, or the peer answers "pairing required" (`notPaired`),
/// and `pair(enterPIN:)` runs the PIN exchange before trying again.
public actor ContinuityPeerSource: LibrarySource {
    public nonisolated let app: PeerApp
    /// The peer's Continuity v2 id.
    public nonisolated let peerID: String

    /// The key the peer advertised, which every connection is pinned to.
    public nonisolated let publicKey: Data?

    private let deviceName: String
    /// The local identity and the pinned peer, or why there are none.
    private let pinned: Result<(identity: ContinuityPeerIdentity, remote: ContinuityV2AuthPeer, record: ContinuityV2DiscoveryRecord), Error>
    /// What this device can play and the peer says it has, as full system ids.
    private let wantedSystems: Set<String>

    private var connection: ContinuityV2PeerConnection?
    private var token: ContinuityV2HostAuthorization.Token?
    private var entries: [String: ContinuityV2CatalogueEntry] = [:]
    private var manifests: [String: ContinuityV2TransferManifest] = [:]

    /// A token is renewed this long before it expires.
    static let tokenRenewalMargin: TimeInterval = 60

    /// A peer whose advert carries no key to pin TLS to fails on first use (`unsupportedServer`).
    public init(peer: DiscoveredPeer, identity: PeerIdentity, systems: Set<SystemIdentifier>) {
        publicKey = peer.record?.publicKey
        app = peer.app
        peerID = peer.record?.peerID ?? peer.id
        deviceName = peer.serviceName
        pinned = Result {
            guard let record = peer.record, let key = record.publicKey else {
                throw LibrarySharingError.unsupportedServer("the advert carries no Continuity v2 key")
            }
            let local = try ContinuityPeerIdentity(id: identity.id, name: identity.name, privateKeyData: identity.privateKeyData)
            let remote = ContinuityV2AuthPeer(pid: record.peerID, app: record.app.rawValue, name: peer.serviceName, publicKey: key)
            return (local, remote, record)
        }
        let offered = peer.advertisement.systems.map { systems.intersection($0) } ?? systems
        wantedSystems = Set(offered.subtracting([.Unknown]).map(\.rawValue))
    }

    // MARK: - LibrarySource

    public func catalogue(progress: @escaping @Sendable (LibraryBrowseProgress) -> Void) async throws -> RemoteCatalogue {
        progress(.connecting)
        guard !wantedSystems.isEmpty else { return RemoteCatalogue(deviceName: deviceName, items: [], source: app) }
        return try await withRenewal {
            let grant = try await self.authorized()
            progress(.loadingCatalogue)
            return try await self.loadCatalogue(grant: grant)
        }
    }

    public func artwork(for item: RemoteLibraryItem) async throws -> Data? {
        guard let key = item.artKey else { return nil }
        return try await withRenewal {
            let client = try await self.catalogueClient(grant: self.authorized())
            switch try await client.artwork(key: key, etag: nil) {
            case let .image(data, _): return data
            case .missing, .unchanged: return nil
            @unknown default: return nil
            }
        }
    }

    public func pullManifest(
        for item: RemoteLibraryItem,
        progress: @escaping @Sendable (LibraryBrowseProgress) -> Void
    ) async throws -> RemoteManifest {
        guard let entry = entries[item.id] else { throw LibrarySharingError.itemUnavailable }
        progress(.connecting)
        let manifest = try await withRenewal {
            let grant = try await self.authorized()
            progress(.waitingForApproval)
            return try await self.reach { try await $0.libraryManifest(for: entry, token: grant.token) }
        }
        manifests[item.id] = manifest
        return RemoteManifest(itemId: item.id, files: manifest.files.map {
            RemoteFile(kind: $0.kind == Self.gameKind ? RemoteFile.gameFileKind : $0.kind, relativePath: $0.path,
                       sha256: $0.sha256, size: Int64(clamping: $0.sizeBytes), required: $0.required)
        })
    }

    public func download(
        _ file: RemoteFile,
        of manifest: RemoteManifest,
        to partialFile: URL,
        resumeOffset: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> LibraryDownloadResponse {
        // The host serves a file only to the token its manifest was issued to, so a
        // manifest saved by an earlier launch has to be asked for again (`fileUnavailable`).
        guard let descriptor = manifests[manifest.itemId]?.files.first(where: { $0.path == file.relativePath }) else {
            throw LibrarySharingError.fileUnavailable(file.fileName)
        }
        do {
            try await withRenewal {
                let grant = try await self.authorized()
                try await self.reach {
                    try await $0.download(descriptor, key: manifest.itemId, token: grant.token, staging: partialFile,
                                          source: .library) { progress(Int64(clamping: $0)) }
                }
            }
        } catch LibrarySharingError.itemUnavailable {
            // The token was renewed since the manifest, or the host restarted: the puller
            // asks for the manifest again and resumes from the partial file.
            manifests[manifest.itemId] = nil
            throw LibrarySharingError.fileUnavailable(file.fileName)
        }
        return LibraryDownloadResponse(status: 200, writtenFrom: 0, bytesOnDisk: Int64(clamping: descriptor.sizeBytes))
    }

    // MARK: - Pairing

    /// Runs PIN pairing: the peer shows a six-digit PIN, `enterPIN` returns what the
    /// user typed. Browse again afterwards to ask for access.
    public func pair(enterPIN: @escaping @Sendable (String) async throws -> String) async throws {
        do {
            let (identity, _, record) = try pinned.get()
            _ = try await reach { connection in
                try await ContinuityV2AccessClient(connection: connection, identity: identity, app: .provenance, remote: record)
                    .pair(enterPIN: enterPIN)
            }
        } catch {
            throw Self.mapped(error, pairing: true)
        }
        token = nil
    }

    // MARK: - Internals

    static let gameKind = "game"

    private func loadCatalogue(grant: ContinuityV2HostAuthorization.Token) async throws -> RemoteCatalogue {
        let client = try catalogueClient(grant: grant)
        for attempt in 0..<2 {
            var loaded: [String: ContinuityV2CatalogueEntry] = [:]
            var cursor: String?
            do {
                repeat {
                    try Task.checkCancellation()
                    let page = try await client.page(systems: wantedSystems, after: cursor)
                    for entry in page.entries { loaded[entry.key] = entry }
                    cursor = page.nextCursor
                } while cursor != nil
            } catch ContinuityV2AnonymousCatalogueClient.Failure.catalogueChanged where attempt == 0 {
                continue
            }
            entries = loaded
            let items = loaded.values.map { self.item(from: $0) }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            return RemoteCatalogue(deviceName: deviceName, items: items, source: app)
        }
        throw LibrarySharingError.invalidResponse(status: 409)
    }

    private func item(from entry: ContinuityV2CatalogueEntry) -> RemoteLibraryItem {
        let identity = entry.identity
        return RemoteLibraryItem(
            id: entry.key, title: identity.title, platform: identity.system,
            systemIdentifier: SystemIdentifier(rawValue: identity.system), md5: identity.md5,
            sizeBytes: Int64(clamping: identity.sizeBytes), artKey: entry.hasArtwork ? entry.key : nil, source: app,
            gameID: identity.gameId, discNumber: identity.discNumber.map { Int(clamping: $0) },
            revision: identity.revision.map { Int(clamping: $0) }
        )
    }

    private func catalogueClient(grant: ContinuityV2HostAuthorization.Token) throws -> ContinuityV2AnonymousCatalogueClient {
        guard let connection else { throw LibrarySharingError.unreachable }
        return try ContinuityV2AnonymousCatalogueClient(connection: connection, peer: pinned.get().remote, grant: grant)
    }

    /// A token with `browse` and `copy`, asking the peer when there is none.
    private func authorized() async throws -> ContinuityV2HostAuthorization.Token {
        if let token, Self.canReuseToken(expiresAt: token.expiresAt, hasConnection: connection != nil) { return token }
        token = nil
        let (identity, remote, record) = try pinned.get()
        let granted: ContinuityV2HostAuthorization.Token
        do {
            granted = try await reach { connection in
                try await ContinuityV2AccessClient(connection: connection, identity: identity, app: .provenance, remote: record)
                    .authorize(peer: remote, scopes: LibraryScopes.all)
            }
        } catch ContinuityV2AccessClient.Failure.httpStatus(403) {
            // The owner refused this device, not one game: `pullDeclined` would read as a refused copy.
            throw LibrarySharingError.declined
        }
        guard granted.scopes.contains(LibraryScopes.browse) else { throw LibrarySharingError.declined }
        token = granted
        return granted
    }

    static func canReuseToken(expiresAt: Date, hasConnection: Bool, now: Date = .now) -> Bool {
        hasConnection && expiresAt > now.addingTimeInterval(Self.tokenRenewalMargin)
    }

    /// Runs `body`; on a refused token (expired, or revoked and granted again) asks
    /// for a new one and runs it once more. Maps ContinuityKit's errors to the UI's.
    private func withRenewal<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch where Self.isTokenRefusal(error) {
            token = nil
            do { return try await body() } catch { throw failed(error) }
        } catch {
            throw failed(error)
        }
    }

    /// Maps an error for the UI. After a transport failure the next request asks for
    /// access again, which picks an origin that answers (the host may have bound again).
    private func failed(_ error: Error) -> Error {
        if error is URLError {
            connection = nil
            token = nil
        }
        return Self.mapped(error, pairing: false)
    }

    /// Sends over the connection that answered last, or tries each advertised HTTPS
    /// origin in order until one answers. Only transport failures move on, and a
    /// connection that stops answering is dropped for the others.
    private func reach<T: Sendable>(_ body: (ContinuityV2PeerConnection) async throws -> T) async throws -> T {
        if let cached = connection {
            do {
                return try await body(cached)
            } catch is URLError {
                connection = nil
            }
        }
        let (_, remote, record) = try pinned.get()
        for origin in record.origins where origin.scheme == "https" {
            try Task.checkCancellation()
            guard let candidate = try? ContinuityV2PeerConnection(origin: origin, peer: remote) else { continue }
            do {
                let value = try await body(candidate)
                connection = candidate
                return value
            } catch is URLError {
                continue
            } catch {
                connection = candidate
                throw error
            }
        }
        if connection == nil { token = nil }
        throw LibrarySharingError.unreachable
    }

    /// A manifest refused for this one game (not shared, refused, gone), so a
    /// mirror can skip it and carry on with the rest.
    public static func isItemSpecificManifestFailure(_ error: Error) -> Bool {
        switch error {
        case LibrarySharingError.itemUnavailable, LibrarySharingError.pullDeclined: return true
        default: return false
        }
    }

    static func isTokenRefusal(_ error: Error) -> Bool {
        switch error {
        case ContinuityV2AccessClient.Failure.httpStatus(401): return true
        case ContinuityV2AnonymousCatalogueClient.Failure.authorizationRequired: return true
        case ContinuityV2AnonymousCatalogueClient.Failure.httpStatus(401): return true
        default: return false
        }
    }

    static func mapped(_ error: Error, pairing: Bool) -> Error {
        switch error {
        case let error as LibrarySharingError: return error
        case is CancellationError: return error
        case ContinuityV2AccessClient.Failure.pairingRequired: return LibrarySharingError.notPaired
        case ContinuityV2AccessClient.Failure.expired: return pairing ? LibrarySharingError.expired : LibrarySharingError.approvalTimedOut
        case ContinuityV2AccessClient.Failure.httpStatus(403): return pairing ? LibrarySharingError.wrongCode : LibrarySharingError.pullDeclined
        case ContinuityV2AccessClient.Failure.httpStatus(404): return LibrarySharingError.itemUnavailable
        case ContinuityV2AccessClient.Failure.httpStatus(429): return LibrarySharingError.hostLimitReached
        case ContinuityV2AccessClient.Failure.httpStatus(let status): return LibrarySharingError.invalidResponse(status: status)
        case ContinuityV2AnonymousCatalogueClient.Failure.httpStatus(403): return LibrarySharingError.declined
        case ContinuityV2AnonymousCatalogueClient.Failure.httpStatus(let status): return LibrarySharingError.invalidResponse(status: status)
        case ContinuityV2PINPairing.Failure.invalidExchange: return LibrarySharingError.wrongCode
        case is URLError: return LibrarySharingError.unreachable
        default: return error
        }
    }
}
#endif
