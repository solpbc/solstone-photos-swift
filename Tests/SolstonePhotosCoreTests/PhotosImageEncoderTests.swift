// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Foundation
import ImageIO
import SolstonePhotosCore
import XCTest

final class PhotosImageEncoderTests: XCTestCase {
    private enum CornerColor: Equatable {
        case red, green, blue, yellow

        var rgba: (UInt8, UInt8, UInt8, UInt8) {
            switch self {
            case .red: (255, 0, 0, 255)
            case .green: (0, 255, 0, 255)
            case .blue: (0, 0, 255, 255)
            case .yellow: (255, 255, 0, 255)
            }
        }

        static func nearest(r: UInt8, g: UInt8, b: UInt8) -> Self {
            let candidates: [Self] = [.red, .green, .blue, .yellow]
            return candidates.min { a, bColor in
                let ca = a.rgba
                let cb = bColor.rgba
                let da = (Int(r) - Int(ca.0)) * (Int(r) - Int(ca.0))
                    + (Int(g) - Int(ca.1)) * (Int(g) - Int(ca.1))
                    + (Int(b) - Int(ca.2)) * (Int(b) - Int(ca.2))
                let db = (Int(r) - Int(cb.0)) * (Int(r) - Int(cb.0))
                    + (Int(g) - Int(cb.1)) * (Int(g) - Int(cb.1))
                    + (Int(b) - Int(cb.2)) * (Int(b) - Int(cb.2))
                return da < db
            }!
        }
    }

    /// Creates a top-down bitmap with solid quadrants:
    /// top-left = Red, top-right = Green, bottom-left = Blue, bottom-right = Yellow.
    private func makeQuadrantCGImage(width: Int, height: Int) throws -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let isRight = x >= width / 2
                let isBottom = y >= height / 2
                let color: CornerColor = switch (isBottom, isRight) {
                case (false, false): .red
                case (false, true): .green
                case (true, false): .blue
                case (true, true): .yellow
                }
                let idx = (y * width + x) * 4
                let rgba = color.rgba
                bytes[idx] = rgba.0
                bytes[idx + 1] = rgba.1
                bytes[idx + 2] = rgba.2
                bytes[idx + 3] = rgba.3
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    /// Decodes JPEG into a top-down RGBA buffer and samples the four quadrant centers.
    private func decodeQuadrants(_ jpeg: Data) throws -> (w: Int, h: Int, tl: CornerColor, tr: CornerColor, bl: CornerColor, br: CornerColor) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let w = cg.width
        let h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // In CGContext, byte row 0 corresponds to top of drawn CGImage (visual top-down layout).
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        func sample(x: Int, y: Int) -> CornerColor {
            let idx = (y * w + x) * 4
            return CornerColor.nearest(r: buf[idx], g: buf[idx + 1], b: buf[idx + 2])
        }
        return (
            w, h,
            tl: sample(x: w / 4, y: h / 4),
            tr: sample(x: (3 * w) / 4, y: h / 4),
            bl: sample(x: w / 4, y: (3 * h) / 4),
            br: sample(x: (3 * w) / 4, y: (3 * h) / 4)
        )
    }

    /// Stored pixel quadrants: row0-col0 = R, row0-colMax = G, rowMax-col0 = B, rowMax-colMax = Y.
    /// Verifies exact EXIF 1..8 specification mapping onto visual (TL, TR, BL, BR).
    func testAllEightExifOrientationsRenderUpright() throws {
        let src = try self.makeQuadrantCGImage(width: 120, height: 80)
        let cases: [(CGImagePropertyOrientation, Int, Int, CornerColor, CornerColor, CornerColor, CornerColor)] = [
            // 1 (.up): row0=top, col0=left -> TL=R, TR=G, BL=B, BR=Y
            (.up, 120, 80, .red, .green, .blue, .yellow),
            // 2 (.upMirrored): row0=top, col0=right -> TL=G, TR=R, BL=Y, BR=B
            (.upMirrored, 120, 80, .green, .red, .yellow, .blue),
            // 3 (.down): row0=bottom, col0=right -> TL=Y, TR=B, BL=G, BR=R
            (.down, 120, 80, .yellow, .blue, .green, .red),
            // 4 (.downMirrored): row0=bottom, col0=left -> TL=B, TR=Y, BL=R, BR=G
            (.downMirrored, 120, 80, .blue, .yellow, .red, .green),
            // 5 (.leftMirrored): row0=left, col0=top -> TL=R, TR=B, BL=G, BR=Y
            (.leftMirrored, 80, 120, .red, .blue, .green, .yellow),
            // 6 (.right): row0=right, col0=top -> TL=B, TR=R, BL=Y, BR=G
            (.right, 80, 120, .blue, .red, .yellow, .green),
            // 7 (.rightMirrored): row0=right, col0=bottom -> TL=Y, TR=G, BL=B, BR=R
            (.rightMirrored, 80, 120, .yellow, .green, .blue, .red),
            // 8 (.left): row0=left, col0=bottom -> TL=G, TR=Y, BL=R, BR=B
            (.left, 80, 120, .green, .yellow, .red, .blue),
        ]

        for (orientation, expW, expH, tl, tr, bl, br) in cases {
            let jpeg = try XCTUnwrap(
                PhotosImageEncoder.encodeUprightRasterJPEG(
                    cgImage: src,
                    orientation: orientation,
                    maxEdge: 512,
                    quality: 0.95
                ),
                "Failed to encode orientation \(orientation.rawValue)"
            )
            XCTAssertTrue(PhotosImageEncoder.isRasterOnlyJPEG(jpeg), "Orientation \(orientation.rawValue) not raster-only")
            let decoded = try self.decodeQuadrants(jpeg)
            XCTAssertEqual(decoded.w, expW, "Width mismatch for orientation \(orientation.rawValue)")
            XCTAssertEqual(decoded.h, expH, "Height mismatch for orientation \(orientation.rawValue)")
            XCTAssertEqual(
                [decoded.tl, decoded.tr, decoded.bl, decoded.br],
                [tl, tr, bl, br],
                "Corner mismatch for EXIF orientation \(orientation.rawValue)"
            )
        }
    }

    func testScalingAndNonUpscalingBounds() throws {
        let large = try self.makeQuadrantCGImage(width: 1200, height: 900)
        let rotated = try XCTUnwrap(PhotosImageEncoder.encodeUprightRasterJPEG(
            cgImage: large, orientation: .right, maxEdge: 512, quality: 0.85
        ))
        XCTAssertTrue(PhotosImageEncoder.isRasterOnlyJPEG(rotated))
        let rotDecoded = try self.decodeQuadrants(rotated)
        XCTAssertEqual(rotDecoded.w, 384)
        XCTAssertEqual(rotDecoded.h, 512)

        let small = try self.makeQuadrantCGImage(width: 120, height: 80)
        let smallJPEG = try XCTUnwrap(PhotosImageEncoder.encodeUprightRasterJPEG(
            cgImage: small, orientation: .up, maxEdge: 512, quality: 0.85
        ))
        let smallDecoded = try self.decodeQuadrants(smallJPEG)
        XCTAssertEqual(smallDecoded.w, 120)
        XCTAssertEqual(smallDecoded.h, 80)
    }

    func testRasterOnlyNegativeControlsRejectMetadataAndTrailingBytes() throws {
        let src = try self.makeQuadrantCGImage(width: 32, height: 32)
        let clean = try XCTUnwrap(PhotosImageEncoder.encodeUprightRasterJPEG(
            cgImage: src, orientation: .up, maxEdge: 64, quality: 0.85
        ))
        XCTAssertTrue(PhotosImageEncoder.isRasterOnlyJPEG(clean))

        // Inject APP1 EXIF right after SOI.
        var withExif = Data([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x08, 0x45, 0x78, 0x69, 0x66, 0x00, 0x00])
        withExif.append(clean.dropFirst(2))
        XCTAssertFalse(PhotosImageEncoder.isRasterOnlyJPEG(withExif))

        // Inject COM comment segment right after SOI.
        var withComment = Data([0xFF, 0xD8, 0xFF, 0xFE, 0x00, 0x06, 0x74, 0x65, 0x73, 0x74])
        withComment.append(clean.dropFirst(2))
        XCTAssertFalse(PhotosImageEncoder.isRasterOnlyJPEG(withComment))

        // Inject trailing byte after EOI.
        var withTrailing = clean
        withTrailing.append(0x00)
        XCTAssertFalse(PhotosImageEncoder.isRasterOnlyJPEG(withTrailing))

        // Inject JFIF APP0 with non-zero thumbnail dimensions.
        var withThumbApp0 = Data([
            0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10,
            0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00,
            0x00, 0x01, 0x00, 0x01, 0x01, 0x01,
        ])
        withThumbApp0.append(clean.dropFirst(2))
        XCTAssertFalse(PhotosImageEncoder.isRasterOnlyJPEG(withThumbApp0))

        // Stripping injected metadata restores a valid raster-only JPEG; trailing bytes fail closed.
        let stripped = try XCTUnwrap(PhotosImageEncoder.stripMetadataSegments(withExif))
        XCTAssertTrue(PhotosImageEncoder.isRasterOnlyJPEG(stripped))
        XCTAssertNil(PhotosImageEncoder.stripMetadataSegments(withTrailing))
    }

    func testPhotosHashingAndPlacementHelpers() {
        let hex = PhotosHashing.sha256Hex(Data("abc".utf8))
        XCTAssertEqual(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(PhotosHashing.itemID(forHash: hex).uuidString, "BA7816BF-8F01-CFEA-4141-40DE5DAE2223")

        let utc = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01T00:00:00Z
        let placed = PhotosHashing.placement(of: date, timeZone: utc)
        XCTAssertEqual(placed.day, "20260101")
        XCTAssertEqual(placed.segment, "000000_1")
        XCTAssertEqual(placed.capturedAt, "2026-01-01T00:00:00Z")
        XCTAssertEqual(placed.offsetSeconds, 0)

        let denverFixed = TimeZone(secondsFromGMT: -7 * 3600)!
        let offsetPlaced = PhotosHashing.placement(of: date, timeZone: denverFixed)
        XCTAssertEqual(offsetPlaced.capturedAt, "2025-12-31T17:00:00-07:00")
        XCTAssertEqual(offsetPlaced.day, "20251231")

        XCTAssertTrue(PhotosHashing.isScreenshot(mediaSubtypeRaw: 0b100, screenshotRaw: 0b100))
        XCTAssertFalse(PhotosHashing.isScreenshot(mediaSubtypeRaw: 0b010, screenshotRaw: 0b100))
        XCTAssertFalse(PhotosHashing.isScreenshot(mediaSubtypeRaw: 0b111, screenshotRaw: 0))
    }
}
