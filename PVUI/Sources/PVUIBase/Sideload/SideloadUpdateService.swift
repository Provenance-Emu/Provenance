//
//  SideloadUpdateService.swift
//  PVUIBase
//
//  Tells a sideloaded install about a newer build in the Provenance source and about
//  a signature about to run out: in Settings, as a toast, and on the web dashboard.
//

#if canImport(JITManager)
import Foundation
import JITManager
import PVLogging
import PVWebServerHost

@MainActor
public final class SideloadUpdateService: ObservableObject {
    public static let shared = SideloadUpdateService()

    /// The source is read at most this often, unless a refresh is forced.
    private static let refetchInterval: TimeInterval = 6 * 60 * 60
    /// The toast repeats at most this often.
    private static let reminderInterval: TimeInterval = 20 * 60 * 60
    private static let lastReminderKey = "SideloadUpdateService.lastReminder"

    /// Whether this install updates through a sideload source. Nothing else here runs otherwise.
    public let isApplicable: Bool
    @Published public private(set) var status: SideloadStatus
    /// The source could not be read on the last attempt.
    @Published public private(set) var feedUnavailable = false
    @Published public private(set) var isChecking = false

    private let bundleIdentifier: String
    private let feedURL: URL
    private let defaults: UserDefaults
    private var lastFetch: Date?

    init(distribution: AppDistribution = .current,
         bundle: Bundle = .main,
         feedURL: URL = SideloadFeed.officialURL,
         defaults: UserDefaults = .standard) {
        isApplicable = SideloadStatus.applies(to: distribution)
        status = .current(bundle: bundle)
        bundleIdentifier = bundle.bundleIdentifier ?? ""
        self.feedURL = feedURL
        self.defaults = defaults
    }

    /// Reads the source and updates ``status`` and the web dashboard's notice.
    public func refresh(force: Bool = false) async {
        guard isApplicable, !isChecking else { return }
        if !force, let lastFetch, Date().timeIntervalSince(lastFetch) < Self.refetchInterval { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let (data, _) = try await URLSession.shared.data(from: feedURL)
            let feed = try JSONDecoder().decode(SideloadFeed.self, from: data)
            status.latest = feed.app(forInstalledBundleIdentifier: bundleIdentifier)?.versions.first
            feedUnavailable = false
            lastFetch = Date()
        } catch {
            WLOG("Sideload: could not read \(feedURL.absoluteString): \(error.localizedDescription)")
            feedUnavailable = true
        }
        PVHostedWebServer.appNotice = status.notice()
    }

    /// ``refresh(force:)``, then a toast when there is something to say and none was shown recently.
    public func refreshAndRemind() async {
        guard isApplicable else { return }
        await refresh()
        guard let notice = status.notice() else { return }
        if let last = defaults.object(forKey: Self.lastReminderKey) as? Date,
           Date().timeIntervalSince(last) < Self.reminderInterval {
            return
        }
        defaults.set(Date(), forKey: Self.lastReminderKey)
        ILOG("Sideload: \(notice)")
        PVToastManager.post(notice, type: status.expiresSoon() ? .warning : .info, duration: Self.toastDuration, icon: "arrow.down.app")
    }

    private static let toastDuration: TimeInterval = 8
}
#endif
