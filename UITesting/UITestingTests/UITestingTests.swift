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

    @Test("A failed restoration reports the backup path and preserves recoverable bytes")
    func reportsRecoveryPathWhenRestoreFails() async throws {
        let cache = try temporaryCache()
        defer { removeTemporaryCache(cache) }
        try original.write(to: cache)
        let backup = cache.appendingPathExtension(TestSkinResources.backupSuffix)
        let files = DenyingRemovalFileManager(cache)

        do {
            try await TestSkinResources.withFixtureCache(fixture, at: cache, fileManager: files) {}
            Issue.record("Expected the injected restoration failure")
        } catch {
            #expect(error.localizedDescription.contains(backup.path))
            let saved = try Data(contentsOf: backup)
            #expect(saved == original)
        }

        try TestSkinResources.restoreFixtureCache(at: cache)
        let restored = try Data(contentsOf: cache)
        #expect(restored == original)
        #expect(!FileManager.default.fileExists(atPath: backup.path))
    }

    @Test("A later launch removes an interrupted fixture when no cache existed before it")
    func recoversInterruptedNewCache() throws {
        let cache = try temporaryCache()
        defer { removeTemporaryCache(cache) }
        let marker = cache.appendingPathExtension(TestSkinResources.absentSuffix)
        try Data().write(to: marker)
        try fixture.write(to: cache)

        try TestSkinResources.restoreFixtureCache(at: cache)

        #expect(!FileManager.default.fileExists(atPath: cache.path))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    private final class DenyingRemovalFileManager: FileManager, @unchecked Sendable {
        private let cache: URL

        init(_ cache: URL) {
            self.cache = cache
            super.init()
        }

        override func removeItem(at url: URL) throws {
            if url == cache {
                throw CocoaError(.fileWriteNoPermission)
            }
            try super.removeItem(at: url)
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
