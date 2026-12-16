//
//  HatariConfigRewriteTests.swift
//  PVLibRetroTests
//
//  Tests for pointing hatari.cfg at the selected Atari ST TOS image: when the config
//  cannot be read or written, the boot must be refused, because the path left in it
//  may belong to an image that fails validation.
//

import Testing
import Foundation
@testable import PVCoreBridgeRetro

struct HatariConfigRewriteTests {

    /// Path an earlier launch left in the config.
    private static let stalePath = "/bios/tos.img"
    /// Path of the image that passed validation on this launch.
    private static let selectedPath = "/bios/tos104.img"
    /// Directory permissions that block writes (and so the atomic config update).
    private static let readOnlyPermissions = 0o555
    /// Directory permissions restored before the temporary folder is removed.
    private static let writablePermissions = 0o755

    private static func config(tosPath: String, diskPath: String = "") -> String {
        "[ROM]\nszTosImageFileName = \(tosPath)\n[Floppy]\nszDiskAFileName = \(diskPath)\n"
    }

    /// A fresh temporary BIOS folder; the returned URL is the `hatari.cfg` inside it.
    private static func makeConfigURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HatariConfigRewriteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("hatari.cfg")
    }

    private static func removeFolder(of cfg: URL) {
        let dir = cfg.deletingLastPathComponent()
        try? FileManager.default.setAttributes([.posixPermissions: writablePermissions], ofItemAtPath: dir.path)
        try? FileManager.default.removeItem(at: dir)
    }

    private static func makeFolderReadOnly(of cfg: URL) throws {
        let dir = cfg.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: readOnlyPermissions], ofItemAtPath: dir.path)
    }

    @Test func stalePath_isReplacedWithSelectedImage() throws {
        let cfg = try Self.makeConfigURL()
        defer { Self.removeFolder(of: cfg) }
        try Self.config(tosPath: Self.stalePath).write(to: cfg, atomically: true, encoding: .utf8)

        let refusal = PVThinLibretroCore.rewriteHatariConfig(atPath: cfg.path, tosPath: Self.selectedPath)

        let written = try String(contentsOf: cfg, encoding: .utf8)
        #expect(refusal == nil)
        #expect(written == Self.config(tosPath: Self.selectedPath))
    }

    @Test func configAlreadyPointingAtSelectedImage_isLeftAlone() throws {
        let cfg = try Self.makeConfigURL()
        defer { Self.removeFolder(of: cfg) }
        let content = Self.config(tosPath: Self.selectedPath)
        try content.write(to: cfg, atomically: true, encoding: .utf8)

        let refusal = PVThinLibretroCore.rewriteHatariConfig(atPath: cfg.path, tosPath: Self.selectedPath)

        let written = try String(contentsOf: cfg, encoding: .utf8)
        #expect(refusal == nil)
        #expect(written == content)
    }

    @Test func unreadableConfig_refusesBootWhenAnImageWasSelected() throws {
        let cfg = try Self.makeConfigURL()
        defer { Self.removeFolder(of: cfg) }

        let refusal = PVThinLibretroCore.rewriteHatariConfig(atPath: cfg.path, tosPath: Self.selectedPath)

        #expect(refusal?.contains("hatari.cfg") == true)
    }

    @Test func unreadableConfig_addsNoRefusalWithoutAnImage() throws {
        let cfg = try Self.makeConfigURL()
        defer { Self.removeFolder(of: cfg) }

        let refusal = PVThinLibretroCore.rewriteHatariConfig(atPath: cfg.path, tosPath: nil)

        #expect(refusal == nil)
    }

    @Test func failedWrite_refusesBootWhenTheConfigStillNamesAnotherImage() throws {
        let cfg = try Self.makeConfigURL()
        defer { Self.removeFolder(of: cfg) }
        let content = Self.config(tosPath: Self.stalePath)
        try content.write(to: cfg, atomically: true, encoding: .utf8)
        try Self.makeFolderReadOnly(of: cfg)

        let refusal = PVThinLibretroCore.rewriteHatariConfig(atPath: cfg.path, tosPath: Self.selectedPath)

        let written = try String(contentsOf: cfg, encoding: .utf8)
        #expect(refusal?.contains("hatari.cfg") == true)
        #expect(written == content)
    }

    @Test func failedWrite_addsNoRefusalWhenTheConfigAlreadyNamesTheSelectedImage() throws {
        let cfg = try Self.makeConfigURL()
        defer { Self.removeFolder(of: cfg) }
        // Only the Android placeholder needs clearing; the TOS path is already right.
        let content = Self.config(tosPath: Self.selectedPath, diskPath: "/storage/emulated/0/disk.st")
        try content.write(to: cfg, atomically: true, encoding: .utf8)
        try Self.makeFolderReadOnly(of: cfg)

        let refusal = PVThinLibretroCore.rewriteHatariConfig(atPath: cfg.path, tosPath: Self.selectedPath)

        #expect(refusal == nil)
    }
}
