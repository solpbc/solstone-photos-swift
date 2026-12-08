// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SolstonePhotosCore
import UniformTypeIdentifiers
import XCTest

final class FolderPhotoPOSIXFileProcessorTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("solstone-posix-photo-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeJPEG(width: Int = 80, height: Int = 60, dateTimeOriginal: String? = "2026:07:14 10:00:00") throws -> Data {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("CGContext creation failed")
            return Data()
        }
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = ctx.makeImage() else {
            XCTFail("CGImage creation failed")
            return Data()
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
            XCTFail("CGImageDestination creation failed")
            return Data()
        }
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        if let dto = dateTimeOriginal {
            props[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifDateTimeOriginal: dto,
                kCGImagePropertyExifOffsetTimeOriginal: "+00:00",
            ]
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testSeekableReaderReadsOffsetsClampsEOFAndGuardsOverflow() throws {
        let dir = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("bytes.bin")
        let payload = Data((0..<128).map { UInt8($0) })
        try payload.write(to: file)

        let fd = open(file.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }

        let reader = FolderPhotoPOSIXSeekableReader(fd: fd, fileLength: UInt64(payload.count))
        XCTAssertEqual(try reader.read(at: 10, length: 16), payload.subdata(in: 10..<26))
        XCTAssertEqual(try reader.read(at: 120, length: 32), payload.subdata(in: 120..<128))
        XCTAssertEqual(try reader.read(at: 128, length: 8), Data())
        XCTAssertEqual(try reader.read(at: UInt64(Int64.max) + 1, length: 8), Data())
        XCTAssertEqual(try reader.read(at: 0, length: 0), Data())
    }

    func testInspectHeaderStreamedHashPreviewAndReadOriginal() throws {
        let dir = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("sample.jpg")
        let jpeg = try self.makeJPEG(width: 900, height: 600)
        try jpeg.write(to: file)

        let fd = open(file.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var st = stat()
        XCTAssertEqual(fstat(fd, &st), 0)

        let xmp = Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
          <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4"/>
          </rdf:RDF>
        </x:xmpmeta>
        """.utf8)
        let inspected = FolderPhotoPOSIXFileProcessor.inspectStillHeader(
            fd: fd,
            fileLength: UInt64(st.st_size),
            sidecarState: .unique,
            readSidecar: { xmp }
        )
        guard case .extracted(let meta) = inspected.outcome else {
            return XCTFail("Expected extracted metadata, got \(inspected.outcome)")
        }
        guard case .exactInstant(let instant, _, _, _) = meta.captureTime else {
            return XCTFail("Expected exactInstant capture time, got \(meta.captureTime)")
        }
        XCTAssertEqual(instant, "2026-07-14T10:00:00Z")
        XCTAssertEqual(meta.rating?.value, 4)
        XCTAssertEqual(meta.rating?.provenance, .sidecarXmp)
        XCTAssertGreaterThan(inspected.bytesRead, UInt64(xmp.count))

        let expectedSHA = PhotosHashing.sha256Hex(jpeg)
        XCTAssertEqual(FolderPhotoPOSIXFileProcessor.sha256HexStreamed(fd: fd), expectedSHA)

        let preview = FolderPhotoPOSIXFileProcessor.preparePreview512(
            fd: fd,
            resolvedPath: file.path,
            beforeStat: st,
            maxEdge: 512,
            maxBytes: 262_144,
            downloadedFromCloud: true
        )
        switch preview {
        case .success(let payload):
            XCTAssertEqual(payload.originalSHA256, expectedSHA)
            XCTAssertEqual(payload.downloadedFromCloud, true)
            XCTAssertFalse(payload.bytes.isEmpty)
            XCTAssertLessThanOrEqual(UInt64(payload.bytes.count), 262_144)
        case .failure(let err):
            XCTFail("Unexpected preview failure: \(err)")
        }

        let original = FolderPhotoPOSIXFileProcessor.readOriginal(
            fd: fd,
            resolvedPath: file.path,
            beforeStat: st,
            maxBytes: UInt64(jpeg.count + 1024),
            downloadedFromCloud: false
        )
        switch original {
        case .success(let payload):
            XCTAssertEqual(payload.bytes, jpeg)
            XCTAssertEqual(payload.originalSHA256, expectedSHA)
            XCTAssertEqual(payload.downloadedFromCloud, false)
        case .failure(let err):
            XCTFail("Unexpected original failure: \(err)")
        }

        let tooSmallCap = FolderPhotoPOSIXFileProcessor.readOriginal(
            fd: fd,
            resolvedPath: file.path,
            beforeStat: st,
            maxBytes: UInt64(max(1, jpeg.count - 1)),
            downloadedFromCloud: false
        )
        XCTAssertEqual(tooSmallCap, .failure(.exceedsMaxBytes))
    }

    func testVerifyUnchangedRejectsInPlaceMutationAndPathReplacement() throws {
        let dir = try self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("race.jpg")
        let jpeg = try self.makeJPEG()
        try jpeg.write(to: file)

        let fd = open(file.path, O_RDONLY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var before = stat()
        XCTAssertEqual(fstat(fd, &before), 0)
        XCTAssertTrue(FolderPhotoPOSIXFileProcessor.verifyUnchanged(fd: fd, resolvedPath: file.path, before: before))

        // Atomic replace at resolvedPath changes inode -> verifyUnchanged must reject!
        let replacement = dir.appendingPathComponent("replacement.jpg")
        try jpeg.write(to: replacement)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: replacement)
        XCTAssertFalse(FolderPhotoPOSIXFileProcessor.verifyUnchanged(fd: fd, resolvedPath: file.path, before: before))

        let previewAfterReplace = FolderPhotoPOSIXFileProcessor.preparePreview512(
            fd: fd,
            resolvedPath: file.path,
            beforeStat: before,
            maxEdge: 512,
            maxBytes: 262_144,
            downloadedFromCloud: false
        )
        XCTAssertEqual(previewAfterReplace, .failure(.unavailable))
    }
}
