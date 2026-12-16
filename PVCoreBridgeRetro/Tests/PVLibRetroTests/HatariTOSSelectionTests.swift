//
//  HatariTOSSelectionTests.swift
//  PVLibRetroTests
//
//  Tests for picking the Atari ST TOS image out of the BIOS folder: a damaged or
//  unrelated image must not block a valid one beside it.
//

import Testing
import Foundation
@testable import PVCoreBridgeRetro

struct HatariTOSSelectionTests {

    /// Size of a 192 KB TOS 1.x ROM image.
    private static let tosImageSize = 192 * 1024
    /// Header offset of the big-endian TOS version word.
    private static let versionOffset = 2
    /// Header offset of the big-endian ROM base address.
    private static let baseAddressOffset = 8

    /// A blank image with a TOS 1.04 header at base address 0xFC0000.
    private static func validTOSImage() -> Data {
        var data = Data(count: tosImageSize)
        data[versionOffset] = 0x01
        data[versionOffset + 1] = 0x04
        data[baseAddressOffset + 1] = 0xFC
        return data
    }

    /// An image of the right size whose header is all zeroes (version 0.00).
    private static func invalidTOSImage() -> Data {
        Data(count: tosImageSize)
    }

    private static func makeBIOSDirectory(_ files: [String: Data]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HatariTOSSelectionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, data) in files {
            try data.write(to: dir.appendingPathComponent(name))
        }
        return dir
    }

    private static func select(_ files: [String: Data]) throws -> (PVThinLibretroCore.HatariTOSSelection, URL) {
        let dir = try makeBIOSDirectory(files)
        defer { try? FileManager.default.removeItem(at: dir) }
        return (PVThinLibretroCore.selectHatariTOSImage(inBIOSDirectory: dir.path), dir)
    }

    @Test func validImage_isSelectedWithoutError() throws {
        let (selection, dir) = try Self.select(["tos.img": Self.validTOSImage()])

        #expect(selection.path == dir.appendingPathComponent("tos.img").path)
        #expect(selection.error == nil)
    }

    @Test func invalidImageSortedFirst_doesNotBlockValidImage() throws {
        let (selection, dir) = try Self.select([
            "tos.img": Self.invalidTOSImage(),
            "tos104.img": Self.validTOSImage()
        ])

        #expect(selection.path == dir.appendingPathComponent("tos104.img").path)
        #expect(selection.error == nil)
    }

    @Test func invalidCanonicalImage_fallsBackToValidImageWithOtherName() throws {
        let (selection, dir) = try Self.select([
            "tos.img": Self.invalidTOSImage(),
            "etos512k.rom": Self.validTOSImage()
        ])

        #expect(selection.path == dir.appendingPathComponent("etos512k.rom").path)
        #expect(selection.error == nil)
    }

    @Test func canonicalNameWins_whenBothAreValid() throws {
        let (selection, dir) = try Self.select([
            "aaa.rom": Self.validTOSImage(),
            "TOS206.ROM": Self.validTOSImage()
        ])

        #expect(selection.path == dir.appendingPathComponent("TOS206.ROM").path)
        #expect(selection.error == nil)
    }

    @Test func onlyInvalidImages_reportFirstCandidateAndItsError() throws {
        let (selection, dir) = try Self.select([
            "tos.img": Self.invalidTOSImage(),
            "other.rom": Data(count: 1)
        ])

        #expect(selection.path == dir.appendingPathComponent("tos.img").path)
        #expect(selection.error?.contains("version") == true)
    }

    @Test func noImages_reportNotFound() throws {
        let (selection, _) = try Self.select(["hatari.cfg": Data("[ROM]".utf8)])

        #expect(selection.path == nil)
        #expect(selection.error?.contains("not found") == true)
    }
}
