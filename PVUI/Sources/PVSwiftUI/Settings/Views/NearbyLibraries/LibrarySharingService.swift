//
//  LibrarySharingService.swift
//  PVSwiftUI
//
//  "Share this library": serves Provenance's games to nearby iFly, iCube and
//  Provenance devices over Continuity v2
//  (docs/superpowers/specs/2026-11-25-one-continuity-package-design.md).
//

#if os(iOS) || os(tvOS)
import Foundation
import Observation
import PVLibrary
import PVLibrarySharing
import PVLogging
import PVMediaCache
import PVRealm
import PVSystems
import PVUIBase
import RealmSwift
import SwiftUI
import UIKit

/// Owns the sharing host while "Share this library" is on.
///
/// Runs only while the app is active on iOS (the listeners stop in the
/// background); tvOS keeps serving while the app is open.
@MainActor
@Observable
public final class LibrarySharingService {
    public static let shared = LibrarySharingService(defaults: .standard, supportFolder: supportFolder) {
        NearbyLibraryAutomaticService.shared.trustChanged($0)
    }

    enum Keys {
        static let enabled = "LibrarySharing.enabled"
        static let excludedSystems = "LibrarySharing.excludedSystems"
    }

    enum Status: Equatable {
        case off
        case starting
        case running
        case failed(String)
    }

    private(set) var status: Status = .off
    private(set) var trustedPeers: [TrustedPeer] = []
    /// Peer id, then v2 app name.
    private(set) var grants: [String: [String: LibraryGrant]] = [:]

    /// One app on a trusted device: a row of Trusted Devices.
    struct TrustedAccess: Identifiable {
        let peer: TrustedPeer
        /// The v2 app name.
        let app: String
        /// Nil for an app the owner hasn't answered for; it asks again.
        let grant: LibraryGrant?
        var id: String { "\(peer.id)|\(app)" }
    }

    /// Every app of every trusted device, in the order the devices were added.
    var trustedAccess: [TrustedAccess] {
        trustedPeers.flatMap { peer -> [TrustedAccess] in
            let byApp = grants[peer.id] ?? [:]
            guard !byApp.isEmpty else { return [TrustedAccess(peer: peer, app: peer.app, grant: nil)] }
            return byApp.sorted { $0.key < $1.key }.map { TrustedAccess(peer: peer, app: $0.key, grant: $0.value) }
        }
    }

    /// Devices this one may copy from, each as the app it was browsed in.
    private(set) var receivePeers: [TrustedPeer] = []

    /// The devices copies may come from: every browsed one, as the app it was browsed in,
    /// then trusted ones never browsed (stored before browsed devices had their own file).
    /// A device whose app is refused here is not copied from either. A browsed record
    /// wins over the trusted one, whose `app` is only the app the device first came in with.
    static func receivePeers(
        trusted: [TrustedPeer], grants: [String: [String: LibraryGrant]], browsed: [TrustedPeer]
    ) -> [TrustedPeer] {
        let browsedIDs = Set(browsed.map(\.id))
        return (browsed + trusted.filter { !browsedIDs.contains($0.id) }).filter { grants[$0.id]?[$0.app] != .denied }
    }

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.enabled)
            updateSharing()
        }
    }

    /// Systems the owner has turned off, as `SystemIdentifier` raw values.
    var excludedSystems: Set<String> {
        didSet {
            defaults.set(Array(excludedSystems), forKey: Keys.excludedSystems)
            Task { await host?.refreshAdvertisements() }
        }
    }

    @ObservationIgnored private var host: ContinuityLibraryHost?
    @ObservationIgnored private var pendingStop: Task<Void, Never>?
    @ObservationIgnored private var appActive = true
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let receivePeersChanged: @MainActor ([TrustedPeer]) -> Void
    /// Continuity v2 trusts device keys by their v2 peer id; the v1 file's ids don't carry over.
    @ObservationIgnored let trust: FileHostTrustStore

    static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LibrarySharing", isDirectory: true)
    }

    /// Peers this device browsed, by the key they answered with. Never read by the host.
    @ObservationIgnored let browsed: FileHostTrustStore

    init(defaults: UserDefaults, supportFolder: URL, receivePeersChanged: @escaping @MainActor ([TrustedPeer]) -> Void) {
        self.defaults = defaults
        self.receivePeersChanged = receivePeersChanged
        trust = FileHostTrustStore(fileURL: supportFolder.appendingPathComponent("trusted-peers-v2.json"))
        browsed = FileHostTrustStore(fileURL: supportFolder.appendingPathComponent("browsed-peers-v2.json"))
        isEnabled = defaults.bool(forKey: Keys.enabled)
        excludedSystems = Set(defaults.stringArray(forKey: Keys.excludedSystems) ?? [])
    }

    /// Systems with at least one game in the library, for the settings list.
    private(set) var librarySystems: [SystemIdentifier] = []

    func loadLibrarySystems() async {
        librarySystems = await Task.detached(priority: .userInitiated) { () -> [SystemIdentifier] in
            guard let realm = try? Realm(configuration: RealmConfiguration.realmConfig) else { return [] }
            let ids = Set(realm.objects(PVGame.self).distinct(by: ["systemIdentifier"]).map(\.systemIdentifier))
            return ids.compactMap(SystemIdentifier.init(rawValue:)).sorted()
        }.value
    }

    // MARK: - Lifecycle

    /// Called from the app's scene-phase handler. Only `.background` stops
    /// the listeners: `.inactive` also covers the Local Network permission
    /// alert that the first listener start raises, and Control Center, and
    /// stopping there would churn the host.
    public static func handleScenePhase(_ phase: ScenePhase) {
        NearbyLibraryAutomaticService.shared.sceneChanged(phase)
        switch phase {
        case .active:
            shared.appActive = true
        case .background:
            #if os(iOS)
            shared.appActive = false
            #endif
        default:
            return
        }
        shared.updateSharing()
    }

    private var shouldRun: Bool { isEnabled && appActive }

    private func updateSharing() {
        if !shouldRun {
            status = .off
            if let host {
                self.host = nil
                let previousStop = pendingStop
                pendingStop = Task {
                    await previousStop?.value
                    await host.stop()
                }
            }
            return
        }
        Task {
            guard shouldRun else { return }
            if let host {
                await host.refreshAdvertisements()
            } else {
                await start()
            }
        }
    }

    private func start() async {
        let identity = LibrarySourceFactory.identity()
        let device = HostDevice(
            name: UIDevice.current.name,
            platform: UIDevice.current.userInterfaceIdiom == .tv ? "tvOS" : "iOS",
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        )
        let host: ContinuityLibraryHost
        do {
            host = try ContinuityLibraryHost(
                identity: identity, device: device, deviceType: Self.continuityDeviceType, library: RealmSharedLibrary(),
                trust: trust, approver: HostPromptPresenter(),
                hashes: FileHashCache(storeURL: Self.supportFolder.appendingPathComponent("hashes.json")),
                onTrustChanged: { await LibrarySharingService.shared.refreshTrust() }
            )
        } catch {
            status = .failed(error.localizedDescription)
            ELOG("Library sharing: couldn't start: \(error)")
            await refreshTrust()
            return
        }
        await start(host)
    }

    /// Installs a prepared host for the current sharing session.
    func start(_ host: ContinuityLibraryHost) async {
        guard shouldRun, self.host == nil else { return }
        status = .starting
        self.host = host
        do {
            await pendingStop?.value
            guard self.host === host, shouldRun else { return }
            pendingStop = nil
            try await host.start()
            let port = await host.port ?? 0
            guard self.host === host, shouldRun else { return }
            status = .running
            ILOG("Library sharing: serving on port \(port)")
        } catch {
            guard self.host === host, shouldRun else { return }
            self.host = nil
            status = .failed(error.localizedDescription)
            ELOG("Library sharing: couldn't start: \(error)")
        }
        await refreshTrust()
    }

    // MARK: - Trusted devices

    func refreshTrust() async {
        trustedPeers = await trust.allPeers()
        var loaded: [String: [String: LibraryGrant]] = [:]
        for peer in trustedPeers {
            loaded[peer.id] = await trust.grants(forPeerId: peer.id)
        }
        grants = loaded
        receivePeers = Self.receivePeers(trusted: trustedPeers, grants: grants, browsed: await browsed.allPeers())
        receivePeersChanged(receivePeers)
    }

    /// `dt` in the advert: iPhone, iPad or Apple TV.
    private static var continuityDeviceType: String? {
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: return "ip"
        case .pad: return "pd"
        case .tv: return "tv"
        default: return nil
        }
    }

    /// Records a peer that granted this device access, by the key its connection is pinned to,
    /// so copies from it (iCube's automatic copy) stay bound to that key. Kept apart from
    /// `trust`: browsing a device must not let that device into this library.
    func rememberBrowsedPeer(_ source: ContinuityPeerSource, name: String) async {
        guard let publicKey = source.publicKey, await browsed.peer(withId: source.peerID) == nil else { return }
        await browsed.add(TrustedPeer(id: source.peerID, name: name, publicKey: publicKey, app: source.app.continuityApp?.rawValue ?? source.app.rawValue))
        await refreshTrust()
    }

    func setGrant(_ grant: LibraryGrant, for access: TrustedAccess) {
        let peer = access.peer
        // Copies from the device stop only when the app they come from is refused.
        let stopsCopies = grant == .denied && receivePeers.contains { $0.id == peer.id && $0.app == access.app }
        if stopsCopies { NearbyLibraryAutomaticService.shared.peerWasRevoked(peer.id) }
        Task {
            await trust.setGrant(grant, forPeerId: peer.id, app: access.app)
            if grant == .denied {
                if stopsCopies { NearbyLibraryAutomaticService.shared.setEnabled(false, peerID: peer.id) }
                // Drops the device's tokens; its other apps get new ones without a prompt.
                await host?.revoke(peerId: peer.id)
            } else {
                await host?.reloadTrust()
            }
            await refreshTrust()
        }
    }

    func remove(_ peer: TrustedPeer) {
        NearbyLibraryAutomaticService.shared.peerWasRevoked(peer.id)
        NearbyLibraryAutomaticService.shared.setEnabled(false, peerID: peer.id)
        Task {
            await trust.remove(peerId: peer.id)
            await browsed.remove(peerId: peer.id)
            await host?.revoke(peerId: peer.id)
            await refreshTrust()
        }
    }
}

// MARK: - The library, from Realm

/// Reads shareable games from Realm (cached briefly): every game whose files
/// are on this device, minus the systems the owner turned off. Primary file first, then related files (GDI tracks,
/// cue/bin sets) with their path relative to the primary's folder.
final class RealmSharedLibrary: SharedLibraryProviding, @unchecked Sendable {
    /// How long one read of the library serves catalogue, art and file
    /// requests. A browse fires one art request per visible row; re-reading
    /// Realm and stat-ing every file for each would be wasteful.
    static let snapshotLifetime: TimeInterval = 30

    private struct Snapshot {
        let excluded: Set<String>
        let games: [SharedGame]
        let artKeys: [String: String]
        let takenAt: Date
    }

    private let lock = NSLock()
    private var snapshot: Snapshot?

    func sharedGames() async -> [SharedGame] {
        await current().games
    }

    func artwork(forGameId id: String) async -> Data? {
        guard let key = await current().artKeys[id], let url = PVMediaCache.filePath(forKey: key) else { return nil }
        return try? Data(contentsOf: url)
    }

    private func current() async -> Snapshot {
        let excluded = Set(UserDefaults.standard.stringArray(forKey: LibrarySharingService.Keys.excludedSystems) ?? [])
        if let cached = lock.withLock({ snapshot }), cached.excluded == excluded,
           Date().timeIntervalSince(cached.takenAt) < Self.snapshotLifetime {
            return cached
        }
        let (games, keys) = await Task.detached(priority: .userInitiated) { Self.read(excluding: Array(excluded)) }.value
        let fresh = Snapshot(excluded: excluded, games: games, artKeys: keys, takenAt: Date())
        lock.withLock { snapshot = fresh }
        return fresh
    }

    private static func read(excluding excluded: [String]) -> ([SharedGame], [String: String]) {
        guard let realm = try? Realm(configuration: RealmConfiguration.realmConfig) else { return ([], [:]) }
        var games: [SharedGame] = []
        var keys: [String: String] = [:]
        let rows = realm.objects(PVGame.self).filter("NOT (systemIdentifier IN %@) AND isHiddenPatchVariant == false AND contentless == false", excluded)
        for game in rows {
            guard let system = SystemIdentifier(rawValue: game.systemIdentifier),
                  let primary = game.file?.url, isRegularFile(primary) else { continue }
            let folder = primary.deletingLastPathComponent()
            var files = [file(primary, in: folder)]
            for related in game.relatedFiles {
                guard let url = related.url, url != primary, isRegularFile(url) else { continue }
                files.append(file(url, in: folder))
            }
            let artKey = [game.customArtworkURL, game.originalArtworkURL].first { !$0.isEmpty && PVMediaCache.fileExists(forKey: $0) }
            if let artKey { keys[game.md5Hash] = artKey }
            games.append(SharedGame(
                id: game.md5Hash, title: game.title, system: system, md5: game.md5Hash,
                serial: game.romSerial, files: files, hasArtwork: artKey != nil
            ))
        }
        return (games, keys)
    }

    /// Only games whose file is on this device are shared: an iCloud entry that was never
    /// downloaded has nothing to send. A folder is not a game file either (an empty stored
    /// path resolves to the library folder itself).
    private static func isRegularFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func file(_ url: URL, in folder: URL) -> SharedFile {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let base = folder.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        let relative = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
        return SharedFile(url: url, relativePath: relative, size: size)
    }
}

// MARK: - Owner prompts

/// Asks the owner with an alert on top of whatever is on screen: requests can
/// arrive anywhere in the app, not only in Settings.
struct HostPromptPresenter: LibraryHostApproving {
    func approveBrowse(peerName: String, app: PeerApp) async -> BrowseConsent {
        await ask(
            title: "\(peerName) wants to browse your library",
            message: "\(app.displayName) on that device will see the games it can play.",
            choices: [
                ("Share Everything", .default, BrowseConsent.shareEverything),
                ("Ask for Each Game", .default, .askPerGame),
                ("Not Now", .cancel, .denyOnce),
                ("Block Device", .destructive, .dontShare)
            ],
            fallback: .denyOnce
        )
    }

    func approvePairing(peerName: String, app: PeerApp) async -> Bool {
        await ask(
            title: "Pair with \(peerName)?",
            message: "\(app.displayName) on that device wants to pair. A code will appear here to type in there.",
            choices: [("Allow", .default, true), ("Don't Allow", .cancel, false)],
            fallback: false
        )
    }

    /// The PIN stays up until dismissed or it expires; the pairing request waits for nothing here.
    func showPairingCode(peerName: String, code: String) async {
        Task { @MainActor in
            _ = await ask(
                title: "Pairing code for \(peerName)",
                message: "Enter this code on \(peerName):\n\n\(code)",
                choices: [("Done", .default, ())],
                fallback: (),
                timeout: Self.pairingCodeLifetime
            )
        }
    }

    func approvePull(peerName: String, gameTitle: String, timeout: TimeInterval) async -> PullConsent {
        await ask(
            title: "\(peerName) wants to copy \(gameTitle)",
            message: "BIOS files and saves are never sent.",
            choices: [
                ("Allow", .default, PullConsent.allowOnce),
                ("Always Allow This Device", .default, .allowAlways),
                ("Don't Allow", .cancel, .denyOnce),
                ("Never Allow This Device", .destructive, .denyAlways)
            ],
            fallback: .denyOnce,
            timeout: timeout
        )
    }

    /// A little under the 120 s approval window, so the alert goes
    /// away before the peer is told "no".
    static let promptTimeout: TimeInterval = 115
    /// A pairing PIN expires after two minutes.
    static let pairingCodeLifetime: TimeInterval = 120

    /// Prompts queue in `PVAlertCenter`, so one that arrives while another is up waits its turn.
    @MainActor
    private func ask<T: Sendable>(
        title: String,
        message: String,
        choices: [(String, PVAlertAction.Role, T)],
        fallback: T,
        timeout: TimeInterval = HostPromptPresenter.promptTimeout
    ) async -> T {
        let alert = PVAlert(
            title: title,
            message: message,
            actions: choices.map { PVAlertAction($0.0, role: $0.1) }
        )
        let timeout = Task { @MainActor in
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            PVAlertCenter.shared.dismiss(alertID: alert.id)
        }
        defer { timeout.cancel() }
        guard let index = await PVAlertCenter.shared.presentAndWait(alert) else { return fallback }
        return choices[index].2
    }
}
#endif
