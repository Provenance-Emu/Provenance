//
//  LibrarySource.swift
//  PVLibrarySharing
//
//  One abstraction over every place a library can come from (spec §2).
//

import Foundation

/// What the UI reports while a browse is in progress.
public enum LibraryBrowseProgress: Sendable, Equatable {
    case connecting
    /// The host is showing a consent prompt (iFly) and the client is polling.
    case waitingForApproval
    case loadingCatalogue
}

/// A peer library: iFly, iCube, and later another Provenance or an
/// emulator-content-server.
///
/// Browsing is `catalogue` and `artwork`. Copying is `pullManifest` then one
/// `download` per file, driven by `LibraryPuller`, which owns staging, resume
/// and verification so every source shares one pull path.
public protocol LibrarySource: Actor {
    nonisolated var app: PeerApp { get }

    /// The whole shared catalogue, authenticating first when needed.
    func catalogue(progress: @escaping @Sendable (LibraryBrowseProgress) -> Void) async throws -> RemoteCatalogue

    /// Returns only recovery candidates. Nil indicates that this host does not support lookup.
    func lookup(_ query: MissingGameQuery) async throws -> RemoteCatalogue?

    /// Cover art bytes for `item`, or nil when the host has none.
    func artwork(for item: RemoteLibraryItem) async throws -> Data?

    /// The files the host will send for `item`. May wait for the host owner's
    /// approval (`.waitingForApproval`). On iFly this is the metered call, so
    /// `LibraryPuller` caches its result and calls it once per copy.
    func pullManifest(
        for item: RemoteLibraryItem,
        progress: @escaping @Sendable (LibraryBrowseProgress) -> Void
    ) async throws -> RemoteManifest

    /// Downloads one file of `manifest` into `partialFile`, resuming at
    /// `resumeOffset`. Returns only 200, 206 and 416 answers; the rest throw
    /// (`fileUnavailable` for 404). Re-authenticates once on 401.
    func download(
        _ file: RemoteFile,
        of manifest: RemoteManifest,
        to partialFile: URL,
        resumeOffset: Int64,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> LibraryDownloadResponse
}

public extension LibrarySource {
    func lookup(_ query: MissingGameQuery) async throws -> RemoteCatalogue? { nil }
}

/// 200, 206 and 416 go back to `LibraryPuller`, which decides how to resume.
func isPullerHandledDownloadStatus(_ status: Int) -> Bool {
    status == 200 || status == 206 || status == 416
}
