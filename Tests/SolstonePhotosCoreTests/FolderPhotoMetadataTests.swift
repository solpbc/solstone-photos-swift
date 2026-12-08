// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Foundation
import ImageIO
import SolstonePhotosCore
import UniformTypeIdentifiers
import XCTest

final class FolderPhotoMetadataTests: XCTestCase {
    // MARK: - Synthetic Image Builders

    /// Creates an RGBA bitmap with 4 distinct quadrant colors so rotation/mirroring bugs
    /// are caught immediately by inspecting upright corner pixels:
    /// top-left = RED, top-right = GREEN, bottom-left = BLUE, bottom-right = YELLOW.
    private func makeCornerCodedCGImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let right = x >= width / 2
                let bottom = y >= height / 2
                switch (right, bottom) {
                case (false, false): pixels[idx] = 250; pixels[idx + 1] = 10; pixels[idx + 2] = 10; pixels[idx + 3] = 255 // Red TL
                case (true, false): pixels[idx] = 10; pixels[idx + 1] = 240; pixels[idx + 2] = 10; pixels[idx + 3] = 255 // Green TR
                case (false, true): pixels[idx] = 10; pixels[idx + 1] = 10; pixels[idx + 2] = 250; pixels[idx + 3] = 255 // Blue BL
                case (true, true): pixels[idx] = 250; pixels[idx + 1] = 240; pixels[idx + 2] = 10; pixels[idx + 3] = 255 // Yellow BR
                }
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    private func makeSolidCGImage(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = r; pixels[i + 1] = g; pixels[i + 2] = b; pixels[i + 3] = 255
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    private func encodeImage(
        _ cgImage: CGImage,
        utType: UTType,
        properties: [CFString: Any] = [:]
    ) throws -> Data {
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, utType.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    /// Reads an RGBA pixel at `(x, y)` in top-left origin coordinates from JPEG data.
    private func samplePixel(in jpegData: Data, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpegData as CFData, nil))
        let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var buf = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &buf,
            width: cg.width,
            height: cg.height,
            bitsPerComponent: 8,
            bytesPerRow: cg.width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let idx = (y * cg.width + x) * 4
        return (buf[idx], buf[idx + 1], buf[idx + 2])
    }

    /// Transforms an upright corner-coded image into the raw stored orientation so applying EXIF
    /// `orientation` restores the canonical Red-TL / Green-TR / Blue-BL / Yellow-BR layout.
    private func makeStoredImageForEXIFOrientation(_ orientation: CGImagePropertyOrientation) throws -> CGImage {
        let upright = try self.makeCornerCodedCGImage(width: 640, height: 480)
        // Build inverse pixel mapping: given stored coordinate (sx, sy), where does it land when
        // EXIF `orientation` is applied?
        let swaps = (orientation.rawValue >= 5 && orientation.rawValue <= 8)
        let dstW = swaps ? 480 : 640
        let dstH = swaps ? 640 : 480

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var srcBuf = [UInt8](repeating: 0, count: 640 * 480 * 4)
        let srcCtx = try XCTUnwrap(CGContext(
            data: &srcBuf, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 640 * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        srcCtx.draw(upright, in: CGRect(x: 0, y: 0, width: 640, height: 480))

        var dstBuf = [UInt8](repeating: 0, count: dstW * dstH * 4)
        for sy in 0..<dstH {
            for sx in 0..<dstW {
                // Map stored pixel (sx, sy) -> upright display coordinate (ux, uy) per EXIF spec:
                let ux: Int
                let uy: Int
                switch orientation {
                case .up: ux = sx; uy = sy
                case .upMirrored: ux = 639 - sx; uy = sy
                case .down: ux = 639 - sx; uy = 479 - sy
                case .downMirrored: ux = sx; uy = 479 - sy
                case .leftMirrored: ux = sy; uy = sx
                case .right: ux = 639 - sy; uy = sx
                case .rightMirrored: ux = 639 - sy; uy = 479 - sx
                case .left: ux = sy; uy = 479 - sx
                }
                let sIdx = (uy * 640 + ux) * 4
                let dIdx = (sy * dstW + sx) * 4
                dstBuf[dIdx] = srcBuf[sIdx]
                dstBuf[dIdx + 1] = srcBuf[sIdx + 1]
                dstBuf[dIdx + 2] = srcBuf[sIdx + 2]
                dstBuf[dIdx + 3] = 255
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(dstBuf) as CFData))
        return try XCTUnwrap(CGImage(
            width: dstW, height: dstH, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: dstW * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }

    // MARK: - A2: Bounded Header & Metadata Extraction Across All 7 Formats

    func testBoundedHeaderInspectsAllSevenFormatsAndSeeksPastLargePayloads() throws {
        let img = try self.makeCornerCodedCGImage(width: 120, height: 80)

        // 1. JPEG with EXIF DateTimeOriginal + Offset + GPS (S/W hemispheres) + Make/Model, padded >2 MiB.
        var jpeg = try self.encodeImage(img, utType: .jpeg, properties: [
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Fujifilm",
                kCGImagePropertyTIFFModel: "X100VI",
                kCGImagePropertyTIFFDateTime: "2020:01:01 00:00:00", // IFD0 DateTime must be ignored!
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:06:14 10:30:00",
                kCGImagePropertyExifOffsetTimeOriginal: "-06:00",
                kCGImagePropertyExifDateTimeDigitized: "2026:06:14 11:00:00",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitudeRef: "S",
                kCGImagePropertyGPSLatitude: 33.8688,
                kCGImagePropertyGPSLongitudeRef: "W",
                kCGImagePropertyGPSLongitude: 151.2093,
            ],
        ])
        jpeg.append(Data(repeating: 0xAA, count: 2_200_000)) // pad past 2 MiB after EOI
        let jpegMeta = try XCTUnwrap(FolderPhotoMetadataExtractor.inspectStillHeader(data: jpeg))
        XCTAssertEqual(jpegMeta.format, .jpeg)
        XCTAssertEqual(jpegMeta.width, 120)
        XCTAssertEqual(jpegMeta.height, 80)
        XCTAssertEqual(jpegMeta.cameraMake, "Fujifilm")
        XCTAssertEqual(jpegMeta.cameraModel, "X100VI")
        XCTAssertEqual(
            jpegMeta.captureTime,
            .exactInstant(instant: "2026-06-14T16:30:00Z", recordedOffsetSeconds: -21_600, precision: .second, provenance: .embeddedExif)
        )
        let loc = try XCTUnwrap(jpegMeta.location)
        XCTAssertEqual(loc.latitude, -33.8688, accuracy: 0.001)
        XCTAssertEqual(loc.longitude, -151.2093, accuracy: 0.001)
        XCTAssertLessThanOrEqual(jpegMeta.headerBytesRead, FolderPhotoMetadataConstants.maxHeaderReadBytes)

        // 2. PNG with post-IDAT >2 MiB pixel chunk + trailing tEXt screenshot marker (proves seeking past IDAT).
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        func appendPNGChunk(_ type: String, _ payload: Data) {
            var len = UInt32(payload.count).bigEndian
            png.append(Data(bytes: &len, count: 4))
            png.append(Data(type.utf8))
            png.append(payload)
            png.append(Data([0, 0, 0, 0])) // CRC placeholder (not validated by header parser)
        }
        var ihdr = Data()
        var wBE = UInt32(320).bigEndian; var hBE = UInt32(200).bigEndian
        ihdr.append(Data(bytes: &wBE, count: 4)); ihdr.append(Data(bytes: &hBE, count: 4))
        ihdr.append(Data([8, 2, 0, 0, 0]))
        appendPNGChunk("IHDR", ihdr)
        appendPNGChunk("IDAT", Data(repeating: 0x55, count: 2_200_000))
        appendPNGChunk("tEXt", Data("Software\0Apple Screenshot".utf8))
        appendPNGChunk("IEND", Data())
        let pngMeta = try XCTUnwrap(FolderPhotoMetadataExtractor.inspectStillHeader(data: png))
        XCTAssertEqual(pngMeta.format, .png)
        XCTAssertEqual(pngMeta.width, 320)
        XCTAssertEqual(pngMeta.height, 200)
        XCTAssertTrue(pngMeta.hasScreenshotMark)
        XCTAssertLessThanOrEqual(pngMeta.headerBytesRead, 1024) // Proves IDAT was seeked, not read!

        // 3. WebP (VP8X)
        var webp = Data("RIFF".utf8)
        var riffSize = UInt32(4 + 8 + 10).littleEndian
        webp.append(Data(bytes: &riffSize, count: 4))
        webp.append(Data("WEBP".utf8))
        webp.append(Data("VP8X".utf8))
        var vp8xLen = UInt32(10).littleEndian
        webp.append(Data(bytes: &vp8xLen, count: 4))
        webp.append(Data([0, 0, 0, 0, 0x3F, 0x01, 0x00, 0xEF, 0x00, 0x00])) // 320x240 (minus 1)
        let webpMeta = try XCTUnwrap(FolderPhotoMetadataExtractor.inspectStillHeader(data: webp))
        XCTAssertEqual(webpMeta.format, .webp)
        XCTAssertEqual(webpMeta.width, 320)
        XCTAssertEqual(webpMeta.height, 240)

        // 4. TIFF with IFD0 placed at EOF after >2 MiB of pixel strips (proves seek past pixel strips!).
        let pixelGap = 2_100_000
        let ifdOffset = UInt32(8 + pixelGap)
        var tiff = Data([0x49, 0x49, 0x2A, 0x00]) // II*\0
        var ifdOffLE = ifdOffset.littleEndian
        tiff.append(Data(bytes: &ifdOffLE, count: 4))
        tiff.append(Data(repeating: 0x00, count: pixelGap))
        var entryCount = UInt16(2).littleEndian
        tiff.append(Data(bytes: &entryCount, count: 2))
        func appendTIFFShortEntry(tag: UInt16, val: UInt32) {
            var t = tag.littleEndian; var k = UInt16(4).littleEndian
            var c = UInt32(1).littleEndian; var v = val.littleEndian
            tiff.append(Data(bytes: &t, count: 2)); tiff.append(Data(bytes: &k, count: 2))
            tiff.append(Data(bytes: &c, count: 4)); tiff.append(Data(bytes: &v, count: 4))
        }
        appendTIFFShortEntry(tag: 256, val: 640)
        appendTIFFShortEntry(tag: 257, val: 480)
        let tiffMeta = try XCTUnwrap(FolderPhotoMetadataExtractor.inspectStillHeader(data: tiff))
        XCTAssertEqual(tiffMeta.format, .tiff)
        XCTAssertEqual(tiffMeta.width, 640)
        XCTAssertEqual(tiffMeta.height, 480)
        XCTAssertLessThanOrEqual(tiffMeta.headerBytesRead, 1024)

        // 5. HEIF with trailing `meta` box after a >2 MiB `mdat` box (proves seek past mdat!).
        func makeBox(_ type: String, _ payload: Data) -> Data {
            var out = Data()
            var size = UInt32(8 + payload.count).bigEndian
            out.append(Data(bytes: &size, count: 4))
            out.append(Data(type.utf8))
            out.append(payload)
            return out
        }
        let ftyp = makeBox("ftyp", Data("heic".utf8) + Data([0, 0, 0, 0]) + Data("mif1heic".utf8))
        let mdat = makeBox("mdat", Data(repeating: 0x22, count: 2_100_000))
        var ispePayload = Data([0, 0, 0, 0])
        var hw = UInt32(800).bigEndian; var hh = UInt32(600).bigEndian
        ispePayload.append(Data(bytes: &hw, count: 4)); ispePayload.append(Data(bytes: &hh, count: 4))
        let ispe = makeBox("ispe", ispePayload)
        let irot = makeBox("irot", Data([1])) // 90 deg -> swaps 800x600 -> 600x800
        let ipco = makeBox("ipco", ispe + irot)
        let iprp = makeBox("iprp", ipco)
        let metaBox = makeBox("meta", Data([0, 0, 0, 0]) + iprp)
        let heif = ftyp + mdat + metaBox
        let heifMeta = try XCTUnwrap(FolderPhotoMetadataExtractor.inspectStillHeader(data: heif))
        XCTAssertEqual(heifMeta.format, .heif)
        XCTAssertEqual(heifMeta.width, 600)
        XCTAssertEqual(heifMeta.height, 800)
        XCTAssertLessThanOrEqual(heifMeta.headerBytesRead, 1024)

        // 6. GIF89a
        var gif = Data("GIF89a".utf8)
        var gw = UInt16(100).littleEndian; var gh = UInt16(75).littleEndian
        gif.append(Data(bytes: &gw, count: 2)); gif.append(Data(bytes: &gh, count: 2))
        gif.append(Data([0, 0, 0, 0]))
        let gifMeta = try XCTUnwrap(FolderPhotoMetadataExtractor.inspectStillHeader(data: gif))
        XCTAssertEqual(gifMeta.format, .gif)
        XCTAssertEqual(gifMeta.width, 100)
        XCTAssertEqual(gifMeta.height, 75)

        // 7. BMP (negative top-down height)
        var bmp = Data("BM".utf8)
        bmp.append(Data(repeating: 0, count: 12))
        var dib = UInt32(40).littleEndian
        var bw = Int32(250).littleEndian
        var bh = Int32(-180).littleEndian
        bmp.append(Data(bytes: &dib, count: 4))
        bmp.append(Data(bytes: &bw, count: 4))
        bmp.append(Data(bytes: &bh, count: 4))
        let bmpMeta = try XCTUnwrap(FolderPhotoMetadataExtractor.inspectStillHeader(data: bmp))
        XCTAssertEqual(bmpMeta.format, .bmp)
        XCTAssertEqual(bmpMeta.width, 250)
        XCTAssertEqual(bmpMeta.height, 180)

        // Negative twins: PDF masquerading as JPEG and corrupt bytes return nil.
        XCTAssertNil(FolderPhotoMetadataExtractor.inspectStillHeader(data: Data("%PDF-1.7\n1 0 obj\n".utf8)))
        XCTAssertNil(FolderPhotoMetadataExtractor.inspectStillHeader(data: Data(repeating: 0x00, count: 64)))
    }

    func testEXIFDateTruthfulnessAndIFD0Ignored() throws {
        let img = try self.makeCornerCodedCGImage(width: 64, height: 64)

        // Only IFD0 DateTime (tag 306), no DateTimeOriginal/Digitized -> MUST be .missing.
        let ifd0Only = try self.encodeImage(img, utType: .jpeg, properties: [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFDateTime: "2026:07:01 12:00:00"],
        ])
        let ifd0Meta = try XCTUnwrap(FolderPhotoMetadataExtractor.inspectStillHeader(data: ifd0Only))
        XCTAssertEqual(ifd0Meta.captureTime, .missing)

        // EXIF DateTimeOriginal without OffsetTimeOriginal -> MUST stay .localWallTime (never guessed TZ).
        let localOnly = try self.encodeImage(img, utType: .jpeg, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:07:02 09:15:30"],
        ])
        let localMeta = try XCTUnwrap(FolderPhotoMetadataExtractor.inspectStillHeader(data: localOnly))
        XCTAssertEqual(
            localMeta.captureTime,
            .localWallTime(local: "2026-07-02T09:15:30", precision: .second, provenance: .embeddedExif)
        )

        // Invalid calendar dates (Feb 30, 0000:00:00) return nil.
        XCTAssertNil(FolderPhotoMetadataExtractor.parseEXIFTimestamp("2026:02:30 10:00:00", offset: nil))
        XCTAssertNil(FolderPhotoMetadataExtractor.parseEXIFTimestamp("0000:00:00 00:00:00", offset: nil))
        XCTAssertNotNil(FolderPhotoMetadataExtractor.parseEXIFTimestamp("2024:02:29 10:00:00", offset: "+02:00"))
        XCTAssertNil(FolderPhotoMetadataExtractor.parseEXIFTimestamp("2025:02:29 10:00:00", offset: "+02:00"))
    }

    func testSidecarPairingExactVsAmbiguousXMPMergePackagesAndTakeout() {
        let paths = [
            "trip/IMG_001.JPG",
            "trip/IMG_001.CR2",
            "trip/IMG_001.xmp",        // ambiguous stem (JPG + CR2)
            "trip/IMG_002.JPG",
            "trip/IMG_002.CR2",
            "trip/IMG_002.JPG.xmp",    // exact full-filename disambiguation
            "trip/IMG_003.JPG",
            "trip/IMG_003.xmp",        // unique stem
            "Backup.photoslibrary/originals/A.JPG",
            "Catalog.lrdata/preview.jpg",
            "Catalog.lrcat-data/thumb.jpg",
        ]
        let paired = FolderPhotoMetadataExtractor.pairXMPSidecars(relativePaths: paths)
        XCTAssertEqual(paired["trip/IMG_001.JPG"], .ambiguous)
        XCTAssertEqual(paired["trip/IMG_002.JPG"], .unique("trip/IMG_002.JPG.xmp"))
        XCTAssertEqual(paired["trip/IMG_003.JPG"], .unique("trip/IMG_003.xmp"))
        XCTAssertNil(paired["Backup.photoslibrary/originals/A.JPG"])
        XCTAssertNil(paired["Catalog.lrdata/preview.jpg"])
        XCTAssertNil(paired["Catalog.lrcat-data/thumb.jpg"])

        XCTAssertTrue(FolderPhotoMetadataConstants.isPhotoLibraryPackagePath("a/Lib.photoslibrary/x.jpg"))
        XCTAssertTrue(FolderPhotoMetadataConstants.isPhotoLibraryPackagePath("a/Cat.lrdata/x.jpg"))
        XCTAssertTrue(FolderPhotoMetadataConstants.isPhotoLibraryPackagePath("a/Cat.lrcat-data/x.jpg"))
        XCTAssertTrue(FolderPhotoMetadataConstants.isPhotoLibraryPackagePath("a/Old.aplibrary/x.jpg"))
        XCTAssertFalse(FolderPhotoMetadataConstants.isPhotoLibraryPackagePath("a/Photos/x.jpg"))

        // Sidecar merge: unique overrides embedded and supports rating -1 (rejected), 0, positive.
        let sidecarRejectXMP = Data("""
        <x:xmpmeta><rdf:RDF><rdf:Description xmp:Rating="-1" xmp:Label="Blue" photoshop:DateCreated="2026-08-01T14:20:00Z">
        <dc:description><rdf:Alt><rdf:li xml:lang="x-default">Sunset &amp; hills &amp;#65;</rdf:li></rdf:Alt></dc:description>
        <dc:subject><rdf:Bag><rdf:li>hike</rdf:li><rdf:li>summer</rdf:li></rdf:Bag></dc:subject>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """.utf8)

        var uniqueMeta = ExtractedFolderPhotoMetadata(
            format: .jpeg,
            rating: PhotoRatedValue(value: 4, provenance: .embeddedXmp)
        )
        FolderPhotoMetadataExtractor.mergeSidecarXMP(into: &uniqueMeta, sidecarState: .unique, sidecarData: sidecarRejectXMP)
        XCTAssertEqual(uniqueMeta.rating, PhotoRatedValue(value: -1, provenance: .sidecarXmp))
        XCTAssertEqual(uniqueMeta.label, PhotoTextFieldWithProvenance(value: "Blue", provenance: .sidecarXmp))
        XCTAssertEqual(uniqueMeta.caption, PhotoTextFieldWithProvenance(value: "Sunset & hills &#65;", provenance: .sidecarXmp))
        XCTAssertEqual(uniqueMeta.keywords.map(\.value), ["hike", "summer"])
        XCTAssertEqual(
            uniqueMeta.captureTime,
            .exactInstant(instant: "2026-08-01T14:20:00Z", recordedOffsetSeconds: 0, precision: .second, provenance: .sidecar)
        )

        // Ambiguous pairing suppresses ALL sidecar fields (including -1 rejection) while keeping embedded EXIF/XMP.
        var ambigMeta = ExtractedFolderPhotoMetadata(
            format: .jpeg,
            rating: PhotoRatedValue(value: 5, provenance: .embeddedXmp)
        )
        FolderPhotoMetadataExtractor.mergeSidecarXMP(into: &ambigMeta, sidecarState: .ambiguous, sidecarData: sidecarRejectXMP)
        XCTAssertEqual(ambigMeta.rating, PhotoRatedValue(value: 5, provenance: .embeddedXmp))
        XCTAssertNil(ambigMeta.caption)
        XCTAssertEqual(ambigMeta.captureTime, .missing)

        // Takeout detection: archive_browser.html + Google Photos detects; random JSON returns nil.
        let takeout = FolderPhotoMetadataExtractor.detectRecognizedExport(relativePaths: [
            "Takeout/archive_browser.html",
            "Takeout/Google Photos/2026/IMG_1.jpg",
        ])
        XCTAssertEqual(takeout?.kind, "google_takeout")
        XCTAssertNil(FolderPhotoMetadataExtractor.detectRecognizedExport(relativePaths: [
            "notes/metadata.json",
            "notes/IMG_1.jpg",
        ]))
    }

    // MARK: - A3: Shared ImageIO preview_512 (All 8 Orientations, Embedded Thumbnail Twin, No Upscale, MaxBytes)

    func testPreview512AllEightOrientationsSingleTransformAndRasterOnly() throws {
        let allOrientations: [CGImagePropertyOrientation] = [
            .up, .upMirrored, .down, .downMirrored, .leftMirrored, .right, .rightMirrored, .left
        ]
        for orientation in allOrientations {
            let stored = try self.makeStoredImageForEXIFOrientation(orientation)
            let jpeg = try self.encodeImage(stored, utType: .jpeg, properties: [
                kCGImagePropertyOrientation: orientation.rawValue,
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:07:01 12:00:00"],
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLatitude: 39.7,
                    kCGImagePropertyGPSLongitudeRef: "W", kCGImagePropertyGPSLongitude: 105.0,
                ],
            ])
            let result = FolderPhotoPreviewEncoder.encodePreview512(data: jpeg)
            let out = try result.get()
            XCTAssertTrue(PhotosImageEncoder.isRasterOnlyJPEG(out), "Must strip metadata for orientation \(orientation.rawValue)")

            let src = try XCTUnwrap(CGImageSourceCreateWithData(out as CFData, nil))
            let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
            let w = try XCTUnwrap((props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue)
            let h = try XCTUnwrap((props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue)
            XCTAssertEqual(w, 512, "Expected upright landscape width 512 for orientation \(orientation.rawValue)")
            XCTAssertEqual(h, 384, "Expected upright landscape height 384 for orientation \(orientation.rawValue)")

            // Verify upright corner colors: TL=Red, TR=Green, BL=Blue, BR=Yellow.
            let tl = try self.samplePixel(in: out, x: 40, y: 40)
            let tr = try self.samplePixel(in: out, x: w - 40, y: 40)
            let bl = try self.samplePixel(in: out, x: 40, y: h - 40)
            let br = try self.samplePixel(in: out, x: w - 40, y: h - 40)
            XCTAssertGreaterThan(tl.r, 180, "TL red failed for orientation \(orientation.rawValue): \(tl)")
            XCTAssertLessThan(tl.g, 80, "TL red failed for orientation \(orientation.rawValue): \(tl)")
            XCTAssertGreaterThan(tr.g, 180, "TR green failed for orientation \(orientation.rawValue): \(tr)")
            XCTAssertLessThan(tr.r, 80, "TR green failed for orientation \(orientation.rawValue): \(tr)")
            XCTAssertGreaterThan(bl.b, 180, "BL blue failed for orientation \(orientation.rawValue): \(bl)")
            XCTAssertLessThan(bl.r, 80, "BL blue failed for orientation \(orientation.rawValue): \(bl)")
            XCTAssertGreaterThan(br.r, 180, "BR yellow failed for orientation \(orientation.rawValue): \(br)")
            XCTAssertGreaterThan(br.g, 180, "BR yellow failed for orientation \(orientation.rawValue): \(br)")
            XCTAssertLessThan(br.b, 80, "BR yellow failed for orientation \(orientation.rawValue): \(br)")
        }
    }

    func testPreview512IgnoresDifferingEmbeddedEXIFThumbnailNoUpscaleAndEnforcesMaxBytes() throws {
        // Primary image is solid GREEN 640x480; embed a conflicting solid RED 160x120 EXIF thumbnail!
        let greenPrimary = try self.makeSolidCGImage(width: 640, height: 480, r: 10, g: 240, b: 10)
        let redThumb = try self.makeSolidCGImage(width: 160, height: 120, r: 250, g: 10, b: 10)
        let redThumbData = try self.encodeImage(redThumb, utType: .jpeg)

        // Build a valid JPEG with an embedded EXIF thumbnail via kCGImageDestinationEmbedThumbnail,
        // then replace the thumbnail's APP1 payload or embed explicitly via ImageIO metadata.
        // Even simpler: ImageIO embeds thumbnail when kCGImageDestinationEmbedThumbnail=true, and we
        // can also build a manual JPEG with an APP1 IFD1 pointing at `redThumbData`!
        let greenJPEG = try self.encodeImage(greenPrimary, utType: .jpeg)
        let withConflictingThumb = Self.injectEXIFThumbnail(redThumbData, intoJPEG: greenJPEG)

        let out = try FolderPhotoPreviewEncoder.encodePreview512(data: withConflictingThumb).get()
        let center = try self.samplePixel(in: out, x: 256, y: 192)
        XCTAssertGreaterThan(center.g, 180, "Decoded stale embedded thumbnail instead of primary green image: \(center)")
        XCTAssertLessThan(center.r, 80, "Decoded stale embedded thumbnail instead of primary green image: \(center)")

        // Small image 200x150 must NOT be upscaled.
        let small = try self.makeCornerCodedCGImage(width: 200, height: 150)
        let smallPNG = try self.encodeImage(small, utType: .png)
        let smallOut = try FolderPhotoPreviewEncoder.encodePreview512(data: smallPNG).get()
        let smallSrc = try XCTUnwrap(CGImageSourceCreateWithData(smallOut as CFData, nil))
        let smallProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(smallSrc, 0, nil) as? [CFString: Any])
        XCTAssertEqual((smallProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, 200)
        XCTAssertEqual((smallProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, 150)

        // Negative twins: PDF fails cleanly; tight maxBytes returns .exceedsMaxBytes.
        XCTAssertEqual(
            FolderPhotoPreviewEncoder.encodePreview512(data: Data("%PDF-1.7\nhello world".utf8)),
            .failure(.unsupportedOrInvalidImage)
        )
        XCTAssertEqual(
            FolderPhotoPreviewEncoder.encodePreview512(data: greenJPEG, maxEdge: 512, maxBytes: 100),
            .failure(.exceedsMaxBytes)
        )
    }

    /// Injects an EXIF APP1 segment containing an IFD1 JPEG thumbnail right after SOI.
    private static func injectEXIFThumbnail(_ thumbJPEG: Data, intoJPEG jpeg: Data) -> Data {
        // Minimal Little-Endian TIFF with IFD0 (1 dummy Orientation entry + nextIFD -> IFD1)
        // and IFD1 (JPEGInterchangeFormat 0x0201 + JPEGInterchangeFormatLength 0x0202).
        var tiff = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00]) // header -> IFD0 at 8
        // IFD0 at offset 8: 1 entry (2 + 12 + 4 = 18 bytes -> IFD1 at 26)
        var n0 = UInt16(1).littleEndian; tiff.append(Data(bytes: &n0, count: 2))
        var t0 = UInt16(274).littleEndian; var k0 = UInt16(3).littleEndian; var c0 = UInt32(1).littleEndian; var v0 = UInt32(1).littleEndian
        tiff.append(Data(bytes: &t0, count: 2)); tiff.append(Data(bytes: &k0, count: 2))
        tiff.append(Data(bytes: &c0, count: 4)); tiff.append(Data(bytes: &v0, count: 4))
        var next0 = UInt32(26).littleEndian; tiff.append(Data(bytes: &next0, count: 4))
        // IFD1 at offset 26: 2 entries (2 + 24 + 4 = 30 bytes -> thumb data at 56)
        var n1 = UInt16(2).littleEndian; tiff.append(Data(bytes: &n1, count: 2))
        func addLong(_ tag: UInt16, _ val: UInt32) {
            var t = tag.littleEndian; var k = UInt16(4).littleEndian; var c = UInt32(1).littleEndian; var v = val.littleEndian
            tiff.append(Data(bytes: &t, count: 2)); tiff.append(Data(bytes: &k, count: 2))
            tiff.append(Data(bytes: &c, count: 4)); tiff.append(Data(bytes: &v, count: 4))
        }
        addLong(0x0201, 56)
        addLong(0x0202, UInt32(thumbJPEG.count))
        var next1 = UInt32(0).littleEndian; tiff.append(Data(bytes: &next1, count: 4))
        tiff.append(thumbJPEG)

        var app1 = Data([0xFF, 0xE1])
        let payload = Data([0x45, 0x78, 0x69, 0x66, 0x00, 0x00]) + tiff
        var segLen = UInt16(payload.count + 2).bigEndian
        app1.append(Data(bytes: &segLen, count: 2))
        app1.append(payload)

        return Data([0xFF, 0xD8]) + app1 + jpeg.dropFirst(2)
    }
}
