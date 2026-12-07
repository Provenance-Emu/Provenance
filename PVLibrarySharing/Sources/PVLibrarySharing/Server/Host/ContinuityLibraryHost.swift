//
//  ContinuityLibraryHost.swift
//  PVLibrarySharing
//
//  "Share this library" over Continuity v2 (ContinuityKit 2.0): one TLS
//  listener and one `_pvcontinuity._tcp` advert serve iFly, iCube and
//  Provenance alike. Spec: docs/superpowers/specs/2026-11-25-one-continuity-package-design.md
//

#if canImport(Network) && !os(watchOS)
import ContinuityKit
import CryptoKit
import Foundation
import PVLogging
import PVSystems

/// The scopes Provenance grants. Saves and continue are not served yet (spec steps 7 and 8).
enum LibraryScopes {
    static let browse = "browse"
    static let copy = "copy"
    static let all: Set<String> = [browse, copy]
}

/// The owner's trust decisions, readable without awaiting: ContinuityKit asks
/// for a peer's policy synchronously from inside its own actors.
final class TrustPolicySnapshot: @unchecked Sendable {
    private let lock = NSLock()
    private var peers: [String: TrustedPeer] = [:]
    /// Peer id, then v2 app name.
    private var grants: [String: [String: LibraryGrant]] = [:]

    func replace(peers: [TrustedPeer], grants: [String: [String: LibraryGrant]]) {
        lock.withLock {
            self.peers = Dictionary(peers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.grants = grants
        }
    }

    /// This app's grant on a trusted device presenting this exact key. Nil for a
    /// stranger and for an app of that device the owner hasn't answered for.
    func grant(for client: ContinuityV2AuthPeer) -> LibraryGrant? {
        lock.withLock {
            guard let peer = peers[client.pid], peer.publicKey == client.publicKey else { return nil }
            return grants[client.pid]?[client.app]
        }
    }

    /// A stranger is asked about, and so is an app new to a known device: the apps
    /// of one device share its key, and one app's grant is not another's. A known
    /// app is allowed or refused by its own grant.
    func policy(for client: ContinuityV2AuthPeer) -> ContinuityV2HostAuthorization.Policy {
        lock.withLock {
            guard let peer = peers[client.pid] else { return .ask }
            guard peer.publicKey == client.publicKey else { return .deny }
            switch grants[client.pid]?[client.app] {
            case nil: return .ask
            case .denied: return .deny
            case .everything, .askPerGame: return .grant(LibraryScopes.all)
            }
        }
    }
}

/// The shared library as Continuity v2 catalogue entries and transfers.
struct ContinuityLibraryProvider: ContinuityV2CatalogueProviding, ContinuityV2TransferProviding {
    let library: any SharedLibraryProviding
    let hashes: FileHashCache
    /// Asks the owner before a copy; false refuses it.
    let approveCopy: @Sendable (ContinuityV2AuthPeer, SharedGame) async -> Bool

    /// `md5:<md5>`, or the game id when there is no MD5.
    static func key(for game: SharedGame) -> String {
        game.md5.map { "md5:\($0.lowercased())" } ?? "id:\(game.id)"
    }

    /// A GameCube or Wii disc id: six letters and digits.
    static func discID(_ serial: String?) -> String? {
        guard let id = serial?.uppercased(), id.count == 6, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return nil
        }
        return id
    }

    static func identity(of game: SharedGame) -> ContinuityV2GameIdentity {
        let md5 = game.md5?.lowercased()
        return ContinuityV2GameIdentity(
            system: game.system.rawValue,
            title: game.title,
            sizeBytes: UInt64(max(game.sizeBytes, 0)),
            md5: md5.flatMap { $0.count == 32 && $0.allSatisfy(\.isHexDigit) ? $0 : nil },
            serial: game.serial,
            gameId: game.system == .GameCube || game.system == .Wii ? discID(game.serial) : nil
        )
    }

    /// Manifest paths: `<file>` alone, `<primary stem>/<path>` for a set, primary first.
    static func layout(of game: SharedGame) -> [(path: String, file: SharedFile)] {
        guard let primary = game.primaryFile else { return [] }
        if game.files.count == 1 { return [(primary.fileName, primary)] }
        let folder = (primary.fileName as NSString).deletingPathExtension
        return game.files.map { ("\(folder)/\($0.relativePath)", $0) }
    }

    /// Changes whenever anything a peer sees of an entry does: its key, any
    /// identity field (title, system, serial, size) or its artwork flag.
    static func version(of entries: [ContinuityV2CatalogueEntry]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var hash = SHA256()
        for entry in entries.sorted(by: { $0.key < $1.key }) {
            // Encoding these plain value types cannot fail; the key still counts if it ever does.
            hash.update(data: (try? encoder.encode(entry)) ?? Data(entry.key.utf8))
            hash.update(data: Data([0x0A]))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The games served, by catalogue key. Two games with one key (the same MD5) are one entry.
    static func servedGames(from shared: [SharedGame]) -> [String: SharedGame] {
        let served = shared.filter { !$0.files.isEmpty && $0.system != .Unknown }
        return Dictionary(served.map { (key(for: $0), $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The catalogue's entries: what `catalogue()` serves and the advert's version is taken from.
    static func entries(for shared: [SharedGame]) -> [ContinuityV2CatalogueEntry] {
        servedGames(from: shared).map { key, game in
            ContinuityV2CatalogueEntry(key: key, identity: identity(of: game), hasArtwork: game.hasArtwork)
        }
    }

    private func games() async -> [String: SharedGame] {
        Self.servedGames(from: await library.sharedGames())
    }

    func catalogue() async throws -> (version: String, entries: [ContinuityV2CatalogueEntry]) {
        let entries = Self.entries(for: await library.sharedGames())
        return (Self.version(of: entries), entries)
    }

    func artwork(for key: String) async throws -> (data: Data, contentType: String)? {
        guard let game = await games()[key], game.hasArtwork,
              let data = await library.artwork(forGameId: game.id),
              let type = Self.imageType(of: data) else { return nil }
        return (data, type)
    }

    func isArtworkShared(for key: String) async throws -> Bool {
        await games()[key]?.hasArtwork == true
    }

    func isShared(key: String) async -> Bool {
        await games()[key] != nil
    }

    func transfer(key: String, include: Set<String>, grant: ContinuityV2HostAuthorization.Grant) async throws -> ContinuityV2HostedTransfer? {
        guard let game = await games()[key], await approveCopy(grant.client, game) else { return nil }
        var files: [ContinuityV2TransferManifest.File] = []
        var urls: [String: URL] = [:]
        for (path, file) in Self.layout(of: game) {
            let sha = try await hashes.sha256(of: file.url)
            files.append(.init(path: path, kind: "game", sizeBytes: UInt64(max(file.size, 0)), sha256: sha, required: true))
            urls[path] = file.url
        }
        let manifest = try ContinuityV2TransferManifest(key: key, identity: Self.identity(of: game), files: files)
        return ContinuityV2HostedTransfer(manifest: manifest, files: urls)
    }

    /// PNG and JPEG are what the media cache holds; anything else isn't served.
    static func imageType(of data: Data) -> String? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        return nil
    }
}

/// Runs Provenance's side of library sharing while "Share this library" is on.
///
/// One `ContinuityV2LANListener` (TLS, first free port from 8484) serves every
/// route; the advert lists the shared systems. Turning sharing off stops the
/// listener, withdraws the advert and drops every token.
public actor ContinuityLibraryHost {
    public let identity: PeerIdentity
    /// This device's Continuity v2 peer id (SHA-256 of its public key).
    public nonisolated let peerID: String
    private let device: HostDevice
    private let deviceType: String?
    private let library: any SharedLibraryProviding
    private let trust: any HostTrustStore
    private let policies: TrustPolicySnapshot
    private let continuityIdentity: ContinuityPeerIdentity
    private let sharing: SharingFlag
    private let access: ContinuityV2AccessRoutes
    private let catalogue: ContinuityV2CatalogueRoutes
    private let transfers: ContinuityV2TransferRoutes
    private let onTrustChanged: @Sendable () async -> Void

    private var session: UUID?
    private var resetAccess: Task<Void, Never>?
    private var binding: (listener: ContinuityV2LANListener, task: Task<UInt16, Error>)?
    private var listener: ContinuityV2LANListener?
    private var advertised: ContinuityV2DiscoveryRecord?
    private var advertRevision = 0
    private var trustRevision = 0

    /// - Parameters:
    ///   - deviceType: `ip`, `pd` or `tv` for the advert's `dt`.
    ///   - onTrustChanged: called after a peer was added or its grant changed here.
    public init(
        identity: PeerIdentity,
        device: HostDevice,
        deviceType: String?,
        library: any SharedLibraryProviding,
        trust: any HostTrustStore,
        approver: any LibraryHostApproving,
        hashes: FileHashCache,
        onTrustChanged: @escaping @Sendable () async -> Void = {}
    ) throws {
        self.identity = identity
        self.device = device
        self.deviceType = deviceType
        self.library = library
        self.trust = trust
        self.onTrustChanged = onTrustChanged
        let continuity = try ContinuityPeerIdentity(id: identity.id, name: device.name, privateKeyData: identity.privateKeyData)
        continuityIdentity = continuity
        peerID = ContinuityV2AuthPeer.peerID(for: continuity.publicKeyData)

        let flag = SharingFlag()
        let policies = TrustPolicySnapshot()
        sharing = flag
        self.policies = policies
        let enabled: @Sendable () -> Bool = { flag.value }
        let decisions = HostDecisions(trust: trust, policies: policies, approver: approver, onTrustChanged: onTrustChanged)
        access = ContinuityV2AccessRoutes(
            identity: continuity, app: ContinuityV2DiscoveryRecord.App.provenance.rawValue,
            sharingEnabled: enabled,
            policy: { policies.policy(for: $0) },
            approvePairing: { await decisions.approvePairing($0) },
            displayPIN: { await decisions.showPIN($1, to: $0) },
            savePeer: { await decisions.remember($0, grant: nil) },
            approveAccess: { await decisions.approveAccess($0) }
        )
        catalogue = ContinuityV2CatalogueRoutes(
            provider: ContinuityLibraryProvider(library: library, hashes: hashes, approveCopy: { _, _ in true }),
            authorization: access.authorization, sharingEnabled: enabled, allowsAnonymousBrowse: { false }
        )
        transfers = ContinuityV2TransferRoutes(
            provider: ContinuityLibraryProvider(library: library, hashes: hashes) { peer, game in
                await decisions.approveCopy(of: game, by: peer)
            },
            authorization: access.authorization, sharingEnabled: enabled
        )
    }

    public var isRunning: Bool { sharing.value }

    /// The bound port, while running.
    public var port: UInt16? { listener?.port }

    /// Starts the listener and publishes the advert.
    public func start() async throws {
        guard session == nil else { return }
        let session = UUID()
        self.session = session
        do {
            await resetAccess?.value
            guard self.session == session else { throw CancellationError() }
            resetAccess = nil
            await reloadTrust()
            try await startListener(for: session)
            sharing.value = true
            await refreshAdvertisements()
            guard self.session == session else { throw CancellationError() }
        } catch {
            if self.session == session { await stop() }
            throw error
        }
    }

    public func stop() async {
        session = nil
        sharing.value = false
        binding?.task.cancel()
        binding?.listener.stop()
        binding = nil
        listener?.stop()
        listener = nil
        advertised = nil
        trustRevision &+= 1
        // A restart must wait for this session's token reset before serving.
        let reset = resetAccess ?? Task { [access] in await access.reset() }
        resetAccess = reset
        await reset.value
    }

    /// Re-reads the shared library and republishes the advert when its systems,
    /// catalogue version or addresses changed. Call after an import, a deletion,
    /// a sharing-settings change, and when the app comes back to the foreground.
    /// Also binds again when the listener died (iOS defuncts suspended apps' sockets).
    public func refreshAdvertisements() async {
        guard sharing.value, let session else { return }
        if listener?.port == nil {
            guard binding == nil else { return }
            listener?.stop()
            listener = nil
            advertised = nil
            do {
                try await startListener(for: session)
            } catch is CancellationError {
                return
            } catch {
                ELOG("Library sharing: couldn't bind again: \(error)")
                return
            }
        }
        guard self.session == session, let listener, let port = listener.port else { return }
        advertRevision &+= 1
        let revision = advertRevision
        let record = await advertRecord(port: port)
        guard self.session == session, self.listener === listener, listener.port == port,
              advertRevision == revision, record != advertised else { return }
        do {
            try listener.advertise(record, serviceName: "Provenance on \(device.name)")
            advertised = record
            ILOG("Library sharing: advertising \(ContinuityV2DiscoveryRecord.serviceType) on port \(port)")
        } catch {
            ELOG("Library sharing: couldn't advertise: \(error)")
        }
    }

    /// Re-reads trusted peers and grants after Settings changed them.
    public func reloadTrust() async {
        trustRevision &+= 1
        let revision = trustRevision
        var grants: [String: [String: LibraryGrant]] = [:]
        let peers = await trust.allPeers()
        for peer in peers {
            grants[peer.id] = await trust.grants(forPeerId: peer.id)
        }
        guard revision == trustRevision else { return }
        policies.replace(peers: peers, grants: grants)
    }

    /// Forgets one peer's tokens (removed from Trusted Devices or refused).
    public func revoke(peerId: String) async {
        await reloadTrust()
        await access.authorization.revoke(peerID: peerId)
    }

    // MARK: - Listener

    private func startListener(for session: UUID) async throws {
        guard self.session == session else { throw CancellationError() }
        let box = ListenerBox()
        let identity = continuityIdentity
        let listener = ContinuityV2LANListener(
            name: "Continuity v2",
            identityProvider: { try ContinuityV2PeerTLS.listenerIdentity(for: identity, app: .provenance) },
            onUnexpectedStop: { [weak self] in
                Task { await self?.listenerStopped(id: box.id) }
            },
            handler: router()
        )
        box.id = ObjectIdentifier(listener)
        let task = Task { try await listener.start() }
        binding = (listener, task)
        defer {
            if binding?.listener === listener { binding = nil }
        }
        do {
            _ = try await task.value
            guard self.session == session, binding?.listener === listener, listener.port != nil else { throw CancellationError() }
            self.listener = listener
        } catch {
            listener.stop()
            throw error
        }
    }

    /// The socket died under us. The advert must not keep naming a port another
    /// app may take: drop it, bind again on whatever port is free and republish.
    private func listenerStopped(id: ObjectIdentifier?) async {
        guard sharing.value, let current = listener, ObjectIdentifier(current) == id else { return }
        WLOG("Library sharing: listener stopped; binding again")
        current.stop()
        listener = nil
        advertised = nil
        await refreshAdvertisements()
    }

    private func advertRecord(port: UInt16) async -> ContinuityV2DiscoveryRecord? {
        let shared = await library.sharedGames().filter { !$0.files.isEmpty && $0.system != .Unknown }
        // The advert takes lower-case compact ids only; anything else would void the whole record.
        let systems = Set(shared.map { SystemMap.compact($0.system).lowercased() })
            .filter { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) } }
            .sorted()
        let entries = ContinuityLibraryProvider.entries(for: shared)
        return ContinuityV2DiscoveryRecord(
            app: .provenance, peerID: peerID, publicKey: continuityIdentity.publicKeyData, deviceType: deviceType,
            capabilities: [.library], systems: systems,
            catalogueVersionPrefix: String(ContinuityLibraryProvider.version(of: entries).prefix(8)),
            origins: LANFilter.baseURLs(port: port, useTLS: true)
        )
    }

    private func router() -> ContinuityV2RequestHandler {
        let access = access, catalogue = catalogue, transfers = transfers
        let flag = sharing
        let hello = Hello(
            app: ContinuityV2DiscoveryRecord.App.provenance.rawValue, appVersion: device.appVersion,
            protocolMinor: 0, systems: [], features: ["library", "codePairing"],
            limits: .init(maxPageSize: ContinuityV2CatalogueRoutes.maxPageSize,
                          tokenLifetimeSeconds: Int(ContinuityV2HostAuthorization.tokenLifetime))
        )
        let library = library
        return { request in
            guard flag.value else { return .error(404, "sharing disabled") }
            let path = request.path
            switch path {
            case "/continuity/v2/hello":
                guard request.method == "GET" else { return .error(405, "GET required") }
                var answer = hello
                answer.systems = Set(await library.sharedGames().map(\.system.rawValue)).sorted()
                return .encoded(answer)
            case "/continuity/v2/catalog", "/continuity/v2/art":
                return await catalogue.handle(request)
            case "/continuity/v2/manifest", "/continuity/v2/file":
                return await transfers.handle(request)
            default:
                if path.hasPrefix("/continuity/v2/auth/") || path.hasPrefix("/continuity/v2/pair/") {
                    return await access.handle(request)
                }
                return .error(404, "unknown route")
            }
        }
    }
}

/// `GET hello`.
private struct Hello: Encodable, Sendable {
    struct Limits: Encodable, Sendable {
        let maxPageSize: Int
        let tokenLifetimeSeconds: Int
    }

    let app: String
    let appVersion: String
    let protocolMinor: Int
    var systems: [String]
    let features: [String]
    let limits: Limits
}

/// The owner's answers, and what they change in the trust store.
private struct HostDecisions: Sendable {
    let trust: any HostTrustStore
    let policies: TrustPolicySnapshot
    let approver: any LibraryHostApproving
    let onTrustChanged: @Sendable () async -> Void

    /// "Ask for Each Game" prompts must be answered before the copying
    /// device's request times out (30 s without a byte).
    static let copyPromptTimeout: TimeInterval = 25
    /// The prompt leaves the screen this long before the copy is refused, so an
    /// answer the owner can still give is never one that arrives too late.
    static let copyPromptMargin: TimeInterval = 1

    func approvePairing(_ client: ContinuityV2AuthPeer) async -> Bool {
        guard let app = PeerApp(continuityName: client.app) else { return false }
        return await approver.approvePairing(peerName: client.name, app: app)
    }

    func showPIN(_ pin: String, to client: ContinuityV2AuthPeer) async {
        await approver.showPairingCode(peerName: client.name, code: pin)
    }

    /// A stranger asked to browse: the owner's answer becomes its grant.
    func approveAccess(_ approval: ContinuityV2HostAuthorization.Approval) async -> Set<String> {
        guard let app = PeerApp(continuityName: approval.client.app) else { return [] }
        let consent = await approver.approveBrowse(peerName: approval.client.name, app: app)
        switch consent {
        case .shareEverything:
            await remember(approval.client, grant: .everything)
        case .askPerGame:
            await remember(approval.client, grant: .askPerGame)
        case .dontShare:
            await remember(approval.client, grant: .denied)
            return []
        }
        return LibraryScopes.all.intersection(approval.scopes)
    }

    /// Trusts `client` (after pairing or consent). A nil grant keeps this app's
    /// current one, or asks per game when it has none (a device just paired).
    func remember(_ client: ContinuityV2AuthPeer, grant: LibraryGrant?) async {
        await trust.add(TrustedPeer(id: client.pid, name: client.name, publicKey: client.publicKey, app: client.app))
        if let grant {
            await trust.setGrant(grant, forPeerId: client.pid, app: client.app)
        } else if await trust.grants(forPeerId: client.pid)[client.app] == nil {
            await trust.setGrant(.askPerGame, forPeerId: client.pid, app: client.app)
        }
        await reload()
    }

    func approveCopy(of game: SharedGame, by client: ContinuityV2AuthPeer) async -> Bool {
        switch policies.grant(for: client) {
        case .everything: return true
        case .denied, nil: return false
        case .askPerGame: break
        }
        let consent = await withApprovalTimeout(Self.copyPromptTimeout) {
            await approver.approvePull(peerName: client.name, gameTitle: game.title,
                                       timeout: Self.copyPromptTimeout - Self.copyPromptMargin)
        } ?? .denyOnce
        switch consent {
        case .allowOnce: return true
        case .allowAlways:
            await trust.setGrant(.everything, forPeerId: client.pid, app: client.app)
            await reload()
            return true
        case .denyOnce: return false
        case .denyAlways:
            await trust.setGrant(.denied, forPeerId: client.pid, app: client.app)
            await reload()
            return false
        }
    }

    private func reload() async {
        var grants: [String: [String: LibraryGrant]] = [:]
        let peers = await trust.allPeers()
        for peer in peers {
            grants[peer.id] = await trust.grants(forPeerId: peer.id)
        }
        policies.replace(peers: peers, grants: grants)
        await onTrustChanged()
    }
}

/// Read per request, so turning sharing off takes effect at once.
final class SharingFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Names its listener for the stop callback, which is built before the listener exists.
private final class ListenerBox: @unchecked Sendable {
    var id: ObjectIdentifier?
}
#endif
