//
//  SentryEventFilter.swift
//  PVSwiftUI
//
//  Pure filtering logic for Sentry `beforeSend` — testable without the Sentry SDK.
//

import Foundation
import PVLibrary

/// Lightweight stack frame metadata extracted from a Sentry event.
public struct SentryEventFrame: Equatable, Sendable {
    public let function: String?
    public let filename: String?
    public let package: String?
    public let inApp: Bool

    public init(function: String?, filename: String?, package: String?, inApp: Bool) {
        self.function = function
        self.filename = filename
        self.package = package
        self.inApp = inApp
    }
}

/// Normalized view of a Sentry event used by `shouldReport(_:)`.
public struct SentryEventSnapshot: Equatable, Sendable {
    public let mechanismType: String?
    public let exceptionValue: String?
    public let exceptionType: String?
    public let level: String?
    public let transaction: String?
    public let requestURL: String?
    public let requestMethod: String?
    public let title: String?
    public let tags: [String: String]
    public let frames: [SentryEventFrame]

    public init(
        mechanismType: String?,
        exceptionValue: String?,
        exceptionType: String?,
        level: String?,
        transaction: String?,
        requestURL: String?,
        requestMethod: String? = nil,
        title: String?,
        tags: [String: String],
        frames: [SentryEventFrame]
    ) {
        self.mechanismType = mechanismType
        self.exceptionValue = exceptionValue
        self.exceptionType = exceptionType
        self.level = level
        self.transaction = transaction
        self.requestURL = requestURL
        self.requestMethod = requestMethod
        self.title = title
        self.tags = tags
        self.frames = frames
    }
}

/// Decides whether a Sentry event should be uploaded (returns `true`) or suppressed (`false`).
public enum SentryEventFilter {

    /// Host suffixes for third-party artwork / skin CDNs — transient 5xx is not actionable.
    private static let externalArtworkCDNHostSuffixes: [String] = [
        "cdn.thegamesdb.net",
        "api.thegamesdb.net",
        "thumbnails.libretro.com",
        "media.retroachievements.org",
        "retroachievements.org"
    ]

    /// Returns `true` when the event should be sent to Sentry; `false` to drop it.
    public static func shouldReport(_ snapshot: SentryEventSnapshot) -> Bool {
        if shouldDropHTTPClientError(snapshot) { return false }
        if shouldDropMetricKitCPUException(snapshot) { return false }
        if shouldDropMetricKitDiskWriteException(snapshot) { return false }
        if shouldDropIntentionalROMLoadFileIO(snapshot) { return false }
        if shouldDropLowSignalPerformanceInfo(snapshot) { return false }
        return true
    }

    // MARK: - HTTP failed requests (PROVENANCE-17Y)

    private static func shouldDropHTTPClientError(_ snapshot: SentryEventSnapshot) -> Bool {
        guard snapshot.mechanismType == "HTTPClientError" else { return false }

        // HEAD requests are existence probes (e.g. `LibretroArtwork.validateURL`);
        // a 404 is the expected "no artwork" answer, not a failure.
        if snapshot.requestMethod?.uppercased() == "HEAD",
           snapshot.exceptionValue?.contains("status code: 404") == true {
            return true
        }

        if let urlString = resolvedRequestURL(snapshot),
           isExternalArtworkCDNHost(urlString) {
            return true
        }

        if let value = snapshot.exceptionValue,
           value.localizedCaseInsensitiveContains("status code: 5"),
           let urlString = resolvedRequestURL(snapshot),
           isExternalArtworkCDNHost(urlString) {
            return true
        }

        return false
    }

    private static func resolvedRequestURL(_ snapshot: SentryEventSnapshot) -> String? {
        if let requestURL = snapshot.requestURL { return requestURL }
        if let urlTag = snapshot.tags["url"] { return urlTag }
        return nil
    }

    private static func isExternalArtworkCDNHost(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        if externalArtworkCDNHostSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return true
        }
        if host == "github.com" || host.hasSuffix(".github.com") {
            return true
        }
        return false
    }

    // MARK: - MetricKit CPU (PROVENANCE-12S, PROVENANCE-1AT, PROVENANCE-1AV)

    // Sustained CPU is inherent to emulation, so only a CPU exception that runs through
    // non-emulator app code is actionable. MetricKit frames are unsymbolicated on device
    // (`function` is nil, `package` is the binary name), so this cannot rely on function
    // names: a stack of only system and emulator binaries is dropped (PROVENANCE-251).
    // Single-core apps (iCube, iFly) link their core into the main executable, so its
    // frames arrive as `inApp` with the app's binary name and never match an emulator
    // pattern (ICUBE-T4). Those are recognized by the `emulating` tag or the host binary.
    private static func shouldDropMetricKitCPUException(_ snapshot: SentryEventSnapshot) -> Bool {
        guard snapshot.mechanismType == "mx_cpu_exception" else { return false }
        if snapshot.tags["emulating"] == "true" { return true }
        if framesIndicateEmulator(snapshot.frames) { return true }
        return !snapshot.frames.contains(where: isAppCode)
    }

    /// Main executables that statically link an emulator core (iCube embeds Dolphin), so
    /// their on-device MetricKit frames are emulator code even though Sentry marks them
    /// `inApp`. Unsymbolicated frames from these binaries are not counted as app code
    /// (ICUBE-KQ, ICUBE-T4). Tests and host apps may override this set.
    nonisolated(unsafe) static var emulatorHostBinaries: Set<String> = ["iCube", "iFly"]

    /// Sentry's `inApp` covers only the main executable, but most `PV*` modules ship as
    /// dynamic frameworks whose binary name is the module name.
    private static func isAppCode(_ frame: SentryEventFrame) -> Bool {
        if isEmulatorHostFrame(frame) { return false }
        return frame.inApp || frame.package?.hasPrefix("PV") == true
    }

    /// An unsymbolicated frame from an emulator-host executable. Symbolicated frames are
    /// left to `matchesEmulatorFunction`, so real app functions in those binaries still
    /// count as app code and keep their CPU exceptions reported.
    private static func isEmulatorHostFrame(_ frame: SentryEventFrame) -> Bool {
        guard frame.function == nil, let package = frame.package else { return false }
        let binary = (package as NSString).lastPathComponent
        return emulatorHostBinaries.contains(binary)
    }

    // MARK: - MetricKit disk write (PROVENANCE-1AW, PROVENANCE-13C, ICUBE-BC)

    // Emulator save states and autosaves are large by design (Dolphin's
    // `State::CompressAndDumpState` in iCube writes GBs a day), so a disk-write exception
    // from emulator code is not actionable. As with CPU exceptions, on-device frames are
    // unsymbolicated and single-core apps link the core into the main executable, so
    // emulator writes are recognized by the `emulating` tag or by a stack of only
    // emulator-host and system frames. Stacks with no emulator-host frame are still
    // reported, so disk writes from Provenance's own code stay visible.
    private static func shouldDropMetricKitDiskWriteException(_ snapshot: SentryEventSnapshot) -> Bool {
        guard snapshot.mechanismType == "mx_disk_write_exception" else { return false }
        if snapshot.tags["emulating"] == "true" { return true }
        if framesIndicateArtworkPipeline(snapshot.frames) { return true }
        if framesIndicateEmulator(snapshot.frames) { return true }
        return snapshot.frames.contains(where: isEmulatorHostFrame)
            && !snapshot.frames.contains(where: isAppCode)
    }

    // MARK: - File IO on main thread during ROM load (PROVENANCE-14W)

    private static func shouldDropIntentionalROMLoadFileIO(_ snapshot: SentryEventSnapshot) -> Bool {
        let isFileIOTitle = snapshot.title?.localizedCaseInsensitiveContains("File IO on Main Thread") == true
            || snapshot.exceptionType?.localizedCaseInsensitiveContains("File IO on Main Thread") == true
        guard isFileIOTitle || snapshot.exceptionValue?.contains(".") == true else { return false }

        guard looksLikeROMFilename(snapshot.exceptionValue) else { return false }

        return framesIndicateROMLoad(snapshot.frames)
            || snapshot.transaction?.contains("PVEmulatorViewController") == true
    }

    /// Whether a lowercased file extension belongs to a known system. Uses the same
    /// per-system registry as the importer (`systems.plist` → Realm cache). Tests
    /// substitute a fixed list because the test host has no populated library.
    nonisolated(unsafe) static var isKnownROMExtension: (String) -> Bool = { ext in
        PVEmulatorConfiguration.systemsFromCache(forFileExtension: ext) != nil
            || PVEmulatorConfiguration.systems(forFileExtension: ext) != nil
    }

    private static func looksLikeROMFilename(_ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return false }
        let ext = (value as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return isKnownROMExtension(ext)
    }

    private static func framesIndicateROMLoad(_ frames: [SentryEventFrame]) -> Bool {
        frames.contains { frame in
            matchesAny(frame, patterns: [
                "loadFile",
                "PVEmulatorViewController",
                "createEmulator",
                "EmulatorCoreIOInterface"
            ])
        }
    }

    // MARK: - Low-signal perf info (PROVENANCE-17Q)

    private static func shouldDropLowSignalPerformanceInfo(_ snapshot: SentryEventSnapshot) -> Bool {
        guard snapshot.level == "info" else { return false }

        let combined = [
            snapshot.title,
            snapshot.exceptionValue,
            snapshot.exceptionType
        ]
        .compactMap { $0 }
        .joined(separator: " ")

        if combined.localizedCaseInsensitiveContains("Degraded UI Performance") { return true }
        if combined.localizedCaseInsensitiveContains("Pre Runtime Init") { return true }
        return false
    }

    // MARK: - Frame heuristics

    private static func framesIndicateArtworkPipeline(_ frames: [SentryEventFrame]) -> Bool {
        frames.contains { frame in
            matchesAny(frame, patterns: [
                "ArtworkSearchQueue",
                "PVMediaCache",
                "ArtworkMatchingService",
                "FastArtworkLookupService",
                "writeImage",
                "writeData"
            ])
        }
    }

    private static func framesIndicateEmulator(_ frames: [SentryEventFrame]) -> Bool {
        frames.contains { frame in
            if matchesEmulatorFunction(frame.function) { return true }
            if matchesEmulatorPackage(frame.package) { return true }
            return false
        }
    }

    private static func matchesEmulatorFunction(_ function: String?) -> Bool {
        guard let function else { return false }
        let patterns = [
            "retro_",
            "CachedInterpreter",
            "JitBaseBlockCache",
            "Fifo::FifoManager",
            "CommandProcessor::",
            "VertexManagerBase",
            "PixelShaderManager",
            "PowerPC::",
            "FramebufferManager::Refresh",
            "Mixer::MixerFifo",
            "PrecisionTimer::SleepUntil",
            "PVCoreObjCBridge startEmulation",
            "PVThinLibretroCore",
            "Mednafen::",
            "MDFN_",
            "PPSSPP",
            "Flycast",
            "dolphin",
            "guarded_close_np",
            "guarded_pwrite_np",
            "thread_start",
            "swtch_pri",
            "tryCast",
            "mach_msg2_trap",
            "iokit_user_client_trap",
            "retro_api_version",
            "Common::ClassifyFloat"
        ]
        return patterns.contains { function.contains($0) }
    }

    private static func matchesEmulatorPackage(_ package: String?) -> Bool {
        guard let package else { return false }
        let lower = package.lowercased()
        let patterns = [
            "libretro",
            "pvcorebridge",
            "pvemulatorcore",
            "pvcoreaudio",
            "flycast",
            "dolphin",
            "mednafen",
            "ppsspp",
            "stella",
            "snes9x",
            "mupen"
        ]
        return patterns.contains { lower.contains($0) }
    }

    private static func matchesAny(_ frame: SentryEventFrame, patterns: [String]) -> Bool {
        let candidates = [frame.function, frame.filename, frame.package].compactMap { $0 }
        return candidates.contains { candidate in
            patterns.contains { candidate.contains($0) }
        }
    }
}
