//  ServiceProvider.swift
//  TopShelf
//
//  Created by David Muzi on 2015-12-15.
//  Copyright © 2015 James Addyman. All rights reserved.
//
//  Reads the shared PVLibrarySnapshot (github.com/Provenance-Emu/PVLibrarySnapshot,
//  the same package iCube and iFly use) from the App Group. The host app writes
//  it and mirrors cover JPEGs into the group's media folder (PVUIBase
//  `LibrarySnapshotWriter`); this extension never opens Realm and never fetches
//  artwork over the network.
//
//  Why: there is no extension→host-app IPC on tvOS, and Top Shelf is queried
//  precisely when Provenance is not running. Every failure path degrades to
//  `nil`, which shows the static Top Shelf image.
//
import CryptoKit
import Foundation
import UIKit
import ImageIO
import os
import PVLibrarySnapshotConfig
import TVServices

private let log = Logger(subsystem: ProvenanceSnapshot.configuration.telemetrySubsystem, category: "topshelf")

@objc(ServiceProvider)
public final class ServiceProvider: TVTopShelfContentProvider {
    /// Maximum number of games to show in each section.
    private static let maxGamesPerSection = 10

    private let telemetry = ExtensionTelemetry(.topShelf)

    // MARK: - TVTopShelfContentProvider

    public override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        let sections = telemetry.measure(.topShelfBuild) { buildSections() }
        guard !sections.isEmpty else {
            completionHandler(nil)
            return
        }
        completionHandler(TVTopShelfSectionedContent(sections: sections))
    }

    private func buildSections() -> [TVTopShelfItemCollection<TVTopShelfSectionedItem>] {
        let (snapshot, outcome) = ProvenanceSnapshot.store.loadWithOutcome()
        telemetry.record(outcome)

        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        var covers = 0
        var activeImages = Set<String>()

        func addSection(_ title: String, _ prefix: String, _ games: [LibrarySnapshotGame]) {
            let items = games.prefix(Self.maxGamesPerSection).map { game -> TVTopShelfSectionedItem in
                // The same game can appear in two sections, so identifiers carry the section.
                let item = TVTopShelfSectionedItem(identifier: "\(prefix)-\(game.id)")
                item.title = game.title
                let coverURL = Self.shelfImage(for: game)
                switch Self.artworkShape(at: coverURL) {
                case .poster: item.imageShape = .poster
                case .square: item.imageShape = .square
                case .wide: item.imageShape = .hdtv
                }
                if let url = coverURL, FileManager.default.fileExists(atPath: url.path) {
                    item.setImageURL(url, for: .screenScale1x)
                    item.setImageURL(url, for: .screenScale2x)
                    activeImages.insert(url.lastPathComponent)
                    covers += 1
                }
                if let launch = game.launchURL {
                    let action = TVTopShelfAction(url: launch)
                    item.playAction = action
                    item.displayAction = action
                }
                return item
            }
            guard !items.isEmpty else { return }
            let collection = TVTopShelfItemCollection(items: Array(items))
            collection.title = title
            sections.append(collection)
        }

        // Before anything has been played on this Apple TV, lead with the newest
        // imports so a fresh library still fills the shelf.
        if snapshot.recentlyPlayed.isEmpty {
            addSection(Self.sectionTitleRecentlyAdded, "added", snapshot.recentlyAdded)
            addSection(Self.sectionTitleFavorites, "favorite", snapshot.favorites)
        } else {
            addSection(Self.sectionTitleRecentlyPlayed, "recent", snapshot.recentlyPlayed)
            addSection(Self.sectionTitleFavorites, "favorite", snapshot.favorites)
            addSection(Self.sectionTitleRecentlyAdded, "added", snapshot.recentlyAdded)
        }

        // .notice, not .info: .info is not persisted, so it never reaches a sysdiagnose.
        log.notice("""
            load: \(outcome.reason, privacy: .public) recent=\(snapshot.recentlyPlayed.count) \
            favorites=\(snapshot.favorites.count) added=\(snapshot.recentlyAdded.count) \
            sections=\(sections.count) covers=\(covers)
            """)
        Self.pruneTitleCards(keeping: activeImages)
        return sections
    }

    private static var titleCardDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("TopShelfTitles", isDirectory: true)
    }

    /// Leave room for the last shelf while tvOS switches to the new snapshot.
    private static func pruneTitleCards(keeping active: Set<String>) {
        let manager = FileManager.default
        let limit = 6 * maxGamesPerSection
        guard let directory = titleCardDirectory,
              let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > limit else { return }
        let unused = files.filter { $0.pathExtension == "jpg" && !active.contains($0.lastPathComponent) }
        let ordered = unused.sorted {
            let lhs = try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let rhs = try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (lhs ?? .distantPast) < (rhs ?? .distantPast)
        }
        for url in ordered.prefix(files.count - limit) {
            try? manager.removeItem(at: url)
        }
    }

    /// Homebrew often has no indexed art. Give tvOS a readable image instead of its loading placeholder.
    private static func shelfImage(for game: LibrarySnapshotGame) -> URL? {
        if let url = game.coverURL, FileManager.default.isReadableFile(atPath: url.path) {
            return url
        }
        guard let cache = titleCardDirectory else { return nil }
        let title = game.title.isEmpty ? game.filename : game.title
        let digest = SHA256.hash(data: Data(("v1:" + title).utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        let url = cache.appendingPathComponent("title-\(name).jpg")
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 360)
        let data = UIGraphicsImageRenderer(bounds: bounds, format: format).jpegData(withCompressionQuality: 0.92) { renderer in
            let context = renderer.cgContext
            let colors = [UIColor(red: 0.32, green: 0.12, blue: 0.56, alpha: 1).cgColor,
                          UIColor(red: 0.05, green: 0.04, blue: 0.17, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: bounds.width, y: bounds.height), options: [])
            }
            let accent = UIColor(red: 0.49, green: 0.95, blue: 0.89, alpha: 1)
            UIImage(systemName: "gamecontroller.fill")?.withTintColor(accent, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 43, y: 40, width: 72, height: 46))
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let font = UIFont.systemFont(ofSize: 66, weight: .bold)
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white, .paragraphStyle: style]
            let text = NSAttributedString(string: title, attributes: attributes)
            let layout = NSStringDrawingContext()
            layout.minimumScaleFactor = 0.58
            text.draw(with: CGRect(x: 40, y: 143, width: 560, height: 170),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: layout)
        }
        do {
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            log.error("Unable to cache Top Shelf title artwork: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// ImageIO reads dimensions without decoding the cover into a pixel buffer.
    private static func artworkShape(at url: URL?) -> LibraryArtworkShape {
        guard let url,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber else { return .square }
        return LibraryArtworkShape.shape(for: CGSize(width: width.doubleValue, height: height.doubleValue))
    }

    // MARK: - Localized strings

    private static let sectionTitleRecentlyPlayed = NSLocalizedString(
        "topshelf.section.recently-played", value: "Recently Played",
        comment: "Top Shelf section heading for recently played games"
    )
    private static let sectionTitleFavorites = NSLocalizedString(
        "topshelf.section.favorites", value: "Favorites",
        comment: "Top Shelf section heading for favorite games"
    )
    private static let sectionTitleRecentlyAdded = NSLocalizedString(
        "topshelf.section.recently-added", value: "Recently Added",
        comment: "Top Shelf section heading for recently imported games"
    )
}
