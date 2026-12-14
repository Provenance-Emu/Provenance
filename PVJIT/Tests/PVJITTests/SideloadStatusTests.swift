//
//  SideloadStatusTests.swift
//  PVJITTests
//
//  Reading the sideload source, ordering builds, and the signing reminder.
//

import XCTest
import JITManager

final class SideloadStatusTests: XCTestCase {

    private let feedJSON = """
    {
      "name": "Provenance",
      "identifier": "com.provenance-emu.provenance.altstore",
      "apps": [
        { "name": "Provenance", "bundleIdentifier": "org.provenance-emu.provenance",
          "versions": [ { "version": "3.3.0", "date": "2026-03-14" } ] },
        { "name": "Provenance Alpha", "bundleIdentifier": "org.provenance-emu.provenance.alpha",
          "versions": [ { "version": "3.4.0", "buildVersion": "11573",
                          "marketingVersion": "3.4.0-alpha.20261208.42bbe8f",
                          "downloadURL": "https://example.com/Provenance.ipa" } ] }
      ]
    }
    """

    private func feed() throws -> SideloadFeed {
        try JSONDecoder().decode(SideloadFeed.self, from: Data(feedJSON.utf8))
    }

    // MARK: - Feed

    func testDecodesOfficialFeedShape() throws {
        let feed = try feed()
        XCTAssertEqual(feed.apps.count, 2)
        XCTAssertEqual(feed.apps[1].versions.first?.buildVersion, "11573")
        XCTAssertNil(feed.apps[0].versions.first?.buildVersion)
    }

    func testMatchesStableAndAlphaByBundleIdentifier() throws {
        let feed = try feed()
        XCTAssertEqual(feed.app(forInstalledBundleIdentifier: "org.provenance-emu.provenance")?.name, "Provenance")
        XCTAssertEqual(feed.app(forInstalledBundleIdentifier: "org.provenance-emu.provenance.alpha")?.name, "Provenance Alpha")
    }

    func testMatchesBundleIdentifierWithAppendedTeam() throws {
        let feed = try feed()
        XCTAssertEqual(feed.app(forInstalledBundleIdentifier: "org.provenance-emu.provenance.alpha.ABCDE12345")?.name,
                       "Provenance Alpha")
        XCTAssertEqual(feed.app(forInstalledBundleIdentifier: "org.provenance-emu.provenance.ABCDE12345")?.name,
                       "Provenance")
    }

    func testRejectsForeignAndNonDottedBundleIdentifiers() throws {
        let feed = try feed()
        XCTAssertNil(feed.app(forInstalledBundleIdentifier: "com.example.emulator"))
        XCTAssertNil(feed.app(forInstalledBundleIdentifier: "org.provenance-emu.provenancex"))
    }

    // MARK: - Ordering

    func testNewerMarketingVersionWins() {
        let candidate = SideloadFeed.Version(version: "3.10.0")
        XCTAssertTrue(SideloadVersionOrder.isNewer(candidate, thanVersion: "3.9.1", build: "9000"))
        XCTAssertFalse(SideloadVersionOrder.isNewer(candidate, thanVersion: "3.10.0", build: "9000"))
        XCTAssertFalse(SideloadVersionOrder.isNewer(candidate, thanVersion: "4.0", build: nil))
    }

    func testEqualVersionsCompareBuildNumbers() {
        let candidate = SideloadFeed.Version(version: "3.4.0", buildVersion: "11573")
        XCTAssertTrue(SideloadVersionOrder.isNewer(candidate, thanVersion: "3.4.0", build: "11500"))
        XCTAssertFalse(SideloadVersionOrder.isNewer(candidate, thanVersion: "3.4.0", build: "11573"))
        XCTAssertFalse(SideloadVersionOrder.isNewer(candidate, thanVersion: "3.4.0", build: nil))
    }

    func testStableEntryWithoutBuildIsNotNewerAtSameVersion() {
        let candidate = SideloadFeed.Version(version: "3.3.0")
        XCTAssertFalse(SideloadVersionOrder.isNewer(candidate, thanVersion: "3.3.0", build: "9951"))
    }

    // MARK: - Status

    func testAvailableUpdate() {
        let latest = SideloadFeed.Version(version: "3.4.0", buildVersion: "11573")
        var status = SideloadStatus(installedVersion: "3.4.0", installedBuild: "11500", latest: latest, signingExpiresAt: nil)
        XCTAssertEqual(status.availableUpdate, latest)
        status.installedBuild = "11573"
        XCTAssertNil(status.availableUpdate)
    }

    func testExpiryReminder() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let day: TimeInterval = 86_400
        func status(expiringIn interval: TimeInterval?) -> SideloadStatus {
            SideloadStatus(installedVersion: "3.4.0", installedBuild: nil, latest: nil,
                           signingExpiresAt: interval.map { now.addingTimeInterval($0) })
        }
        XCTAssertEqual(status(expiringIn: 6.5 * day).daysUntilExpiry(now: now), 6)
        XCTAssertFalse(status(expiringIn: 6.5 * day).expiresSoon(now: now))
        XCTAssertTrue(status(expiringIn: 1.5 * day).expiresSoon(now: now))
        XCTAssertTrue(status(expiringIn: -day).expiresSoon(now: now))
        XCTAssertFalse(status(expiringIn: nil).expiresSoon(now: now))
    }

    func testNotice() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let latest = SideloadFeed.Version(version: "3.4.1")
        let quiet = SideloadStatus(installedVersion: "3.4.1", installedBuild: nil, latest: latest,
                                   signingExpiresAt: now.addingTimeInterval(5 * 86_400))
        XCTAssertNil(quiet.notice(now: now))

        let both = SideloadStatus(installedVersion: "3.4.0", installedBuild: nil, latest: latest,
                                  signingExpiresAt: now.addingTimeInterval(3_600))
        XCTAssertEqual(both.notice(now: now),
                       "Provenance's signature expires today. Refresh it in SideStore or AltStore. "
                       + "Provenance 3.4.1 is available in SideStore and AltStore.")
    }

    func testOnlySideloadedInstallsApply() {
        XCTAssertTrue(SideloadStatus.applies(to: .sideloaded))
        XCTAssertTrue(SideloadStatus.applies(to: .development))
        XCTAssertFalse(SideloadStatus.applies(to: .appStore))
        XCTAssertFalse(SideloadStatus.applies(to: .testFlight))
        XCTAssertFalse(SideloadStatus.applies(to: .simulator))
    }

    // MARK: - Store links

    func testStoreSourceLinks() {
        XCTAssertEqual(SideloadStore.sideStore.sourceURL()?.absoluteString,
                       "sidestore://source?url=https://provenance-emu.com/apps.json")
        XCTAssertEqual(SideloadStore.altStore.sourceURL()?.absoluteString,
                       "altstore://source?url=https://provenance-emu.com/apps.json")
    }
}
