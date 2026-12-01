//
//  UITestingTests.swift
//  UITestingTests
//
//  Created by Joseph Mattiello on 11/22/24.
//

import Foundation
import Testing
@testable import UITesting

struct UITestingTests {
    private let fixture = Data("fixture".utf8)
    private let original = Data("original".utf8)

    @Test("A new fixture cache is removed after loading")
    func removesNewFixtureCache() async throws {
        let cache = try temporaryCache()
        defer { removeTemporaryCache(cache) }

        try await TestSkinResources.withFixtureCache(fixture, at: cache) {
            let loaded = try Data(contentsOf: cache)
            #expect(loaded == fixture)
        }

        #expect(!FileManager.default.fileExists(atPath: cache.path))
    }

    @Test("An existing cache is restored after loading")
    func restoresExistingCache() async throws {
        let cache = try temporaryCache()
        defer { removeTemporaryCache(cache) }
        try original.write(to: cache)

        try await TestSkinResources.withFixtureCache(fixture, at: cache) {}

        let restored = try Data(contentsOf: cache)
        #expect(restored == original)
    }

    @Test("The original cache is restored before propagating a load error")
    func restoresCacheAfterLoadError() async throws {
        let cache = try temporaryCache()
        defer { removeTemporaryCache(cache) }
        try original.write(to: cache)

        await #expect(throws: LoadError.self) {
            try await TestSkinResources.withFixtureCache(fixture, at: cache) { throw LoadError.failed }
        }

        let restored = try Data(contentsOf: cache)
        #expect(restored == original)
    }

    @Test("A failed restoration reports the backup path and preserves the original bytes")
    func reportsRecoveryPathWhenRestoreFails() async throws {
        let cache = try temporaryCache()
        let directory = cache.deletingLastPathComponent()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            removeTemporaryCache(cache)
        }
        try original.write(to: cache)

        do {
            try await TestSkinResources.withFixtureCache(fixture, at: cache) {
                try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            }
            Issue.record("Expected restoration to fail in a read-only directory")
        } catch {
            let remaining = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            let backup = try #require(remaining.first { $0.pathExtension == "backup" })
            #expect(error.localizedDescription.contains(backup.path))
            let saved = try Data(contentsOf: backup)
            #expect(saved == original)
        }
    }

    private enum LoadError: Error { case failed }

    private func temporaryCache() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("cache.json")
    }

    private func removeTemporaryCache(_ cache: URL) {
        try? FileManager.default.removeItem(at: cache.deletingLastPathComponent())
    }
}
