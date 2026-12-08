// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Local day and segment coordinates derived from a capture timestamp.
public nonisolated struct PhotosCapturePlacement: Equatable, Sendable {
    public let capturedAt: String
    public let day: String
    public let segment: String
    public let offsetSeconds: Int

    public init(capturedAt: String, day: String, segment: String, offsetSeconds: Int) {
        self.capturedAt = capturedAt
        self.day = day
        self.segment = segment
        self.offsetSeconds = offsetSeconds
    }
}

/// Deterministic SHA-256 hashing and placement helpers shared across Apple photo sources.
public nonisolated enum PhotosHashing {
    /// Lowercase hexadecimal SHA-256 digest of `data`.
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Deterministic UUID formed from the first 16 bytes of a hexadecimal SHA-256 string.
    public static func itemID(forHash hex: String) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        var index = hex.startIndex
        for slot in 0..<16 {
            guard hex.distance(from: index, to: hex.endIndex) >= 2 else { break }
            let next = hex.index(index, offsetBy: 2)
            bytes[slot] = UInt8(hex[index..<next], radix: 16) ?? 0
            index = next
        }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// Formats advisory day/segment placement in the supplied `timeZone`.
    public static func placement(of date: Date, timeZone: TimeZone) -> PhotosCapturePlacement {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = parts.year ?? 1970
        let month = parts.month ?? 1
        let day = parts.day ?? 1
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        let second = parts.second ?? 0
        let offset = timeZone.secondsFromGMT(for: date)
        let capturedAt: String
        if offset == 0 {
            capturedAt = String(format: "%04d-%02d-%02dT%02d:%02d:%02dZ", year, month, day, hour, minute, second)
        } else {
            let sign = offset < 0 ? "-" : "+"
            let absolute = abs(offset)
            capturedAt = String(
                format: "%04d-%02d-%02dT%02d:%02d:%02d%@%02d:%02d",
                year, month, day, hour, minute, second, sign, absolute / 3600, (absolute % 3600) / 60
            )
        }
        return PhotosCapturePlacement(
            capturedAt: capturedAt,
            day: String(format: "%04d%02d%02d", year, month, day),
            segment: String(format: "%02d%02d%02d_1", hour, minute, second),
            offsetSeconds: offset
        )
    }

    /// True when the raw `PHAssetMediaSubtype` bitmask contains `screenshotRaw`.
    public static func isScreenshot(mediaSubtypeRaw: UInt, screenshotRaw: UInt) -> Bool {
        screenshotRaw != 0 && mediaSubtypeRaw & screenshotRaw != 0
    }
}

/// Cross-platform `CoreGraphics` + `ImageIO` encoder producing upright, raster-only JPEG copies.
///
/// Output matches the journal's `reduced_library_jpeg_is_raster_only` validation rule:
/// pixels are rendered upright into an opaque sRGB bitmap clamped to `maxEdge`, encoded via
/// `CGImageDestination`, and stripped of all `APP0..APP15` and `COM` metadata segments (keeping
/// only a plain JFIF header if emitted without thumbnails, or pure JPEG frame/table/scan bytes).
public nonisolated enum PhotosImageEncoder {
    /// Renders `cgImage` applying `orientation`, scales the long edge to at most `maxEdge`
    /// without upscaling, and returns a raster-only JPEG with zero EXIF/GPS/XMP/IPTC/COM segments.
    public static func encodeUprightRasterJPEG(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        maxEdge: Int,
        quality: CGFloat
    ) -> Data? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0, maxEdge > 0 else { return nil }

        let swapsAxes: Bool
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            swapsAxes = true
        default:
            swapsAxes = false
        }

        let orientedW = CGFloat(swapsAxes ? srcH : srcW)
        let orientedH = CGFloat(swapsAxes ? srcW : srcH)
        let scale = min(1.0, CGFloat(maxEdge) / max(orientedW, orientedH))
        let dstW = max(1, Int(floor(orientedW * scale)))
        let dstH = max(1, Int(floor(orientedH * scale)))
        let outW = CGFloat(dstW)
        let outH = CGFloat(dstH)

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: dstW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Fill opaque white backdrop before drawing so translucent PNG/HEIC edges flatten cleanly.
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        ctx.interpolationQuality = .high

        let transform = Self.uprightTransform(for: orientation, targetWidth: outW, targetHeight: outH)
        ctx.concatenate(transform)
        let drawRect = swapsAxes
            ? CGRect(x: 0, y: 0, width: outH, height: outW)
            : CGRect(x: 0, y: 0, width: outW, height: outH)
        ctx.draw(cgImage, in: drawRect)

        guard let rendered = ctx.makeImage() else { return nil }

        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutable as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let clampedQuality = min(1.0, max(0.05, quality))
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: clampedQuality,
            kCGImageDestinationEmbedThumbnail: false,
            kCGImageDestinationOptimizeColorForSharing: true,
        ]
        CGImageDestinationAddImage(dest, rendered, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }

        return Self.stripMetadataSegments(mutable as Data)
    }

    /// Removes all `APP0..APP15` (except plain 14-byte thumbnail-free JFIF `APP0` and sRGB `APP2`
    /// ICC omitted for pure raster output) and `COM` segments, rejecting truncated or trailing data.
    /// The resulting bytes contain only `SOI`, essential JPEG frame/table/restart markers, `SOS`
    /// entropy data, and `EOI`.
    public static func stripMetadataSegments(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }

        var out = Data()
        out.reserveCapacity(bytes.count)
        out.append(contentsOf: [0xFF, 0xD8])

        var i = 2
        var sawSOS = false
        while i < bytes.count {
            guard bytes[i] == 0xFF else { return nil }
            while i < bytes.count && bytes[i] == 0xFF { i += 1 }
            guard i < bytes.count else { return nil }
            let marker = bytes[i]
            i += 1

            switch marker {
            case 0xD9:
                guard sawSOS, i == bytes.count else { return nil }
                out.append(contentsOf: [0xFF, 0xD9])
                return out
            case 0xD0...0xD7, 0x01:
                out.append(contentsOf: [0xFF, marker])
            case 0xE0...0xEF, 0xFE:
                guard i + 2 <= bytes.count else { return nil }
                let segLen = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
                guard segLen >= 2, i + segLen <= bytes.count else { return nil }
                // Retain standard thumbnail-free 14-byte JFIF APP0 header; drop all other APP/COM.
                if marker == 0xE0, segLen == 16 {
                    let payload = bytes[(i + 2)..<(i + segLen)]
                    if payload.starts(with: [0x4A, 0x46, 0x49, 0x46, 0x00]),
                       bytes[i + segLen - 2] == 0,
                       bytes[i + segLen - 1] == 0 {
                        out.append(contentsOf: [0xFF, marker])
                        out.append(contentsOf: bytes[i..<(i + segLen)])
                    }
                }
                i += segLen
            case 0xC0...0xC3, 0xC4, 0xDB, 0xDD:
                guard i + 2 <= bytes.count else { return nil }
                let segLen = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
                guard segLen >= 2, i + segLen <= bytes.count else { return nil }
                out.append(contentsOf: [0xFF, marker])
                out.append(contentsOf: bytes[i..<(i + segLen)])
                i += segLen
            case 0xDA:
                guard i + 2 <= bytes.count else { return nil }
                let segLen = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
                guard segLen >= 2, i + segLen <= bytes.count else { return nil }
                sawSOS = true
                out.append(contentsOf: [0xFF, marker])
                out.append(contentsOf: bytes[i..<(i + segLen)])
                i += segLen
                // Copy entropy-coded scan until next non-stuffed, non-restart marker.
                let scanStart = i
                while i < bytes.count {
                    if bytes[i] == 0xFF {
                        if i + 1 >= bytes.count { return nil }
                        let next = bytes[i + 1]
                        if next == 0x00 || (next >= 0xD0 && next <= 0xD7) {
                            i += 2
                            continue
                        }
                        break
                    }
                    i += 1
                }
                out.append(contentsOf: bytes[scanStart..<i])
            default:
                return nil
            }
        }
        return nil
    }

    /// Strict checker matching the raster-only JPEG invariant (no EXIF, XMP, IPTC, COM, or
    /// trailing bytes after `EOI`).
    public static func isRasterOnlyJPEG(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return false }
        var i = 2
        var sawSOS = false
        while i < bytes.count {
            guard bytes[i] == 0xFF else { return false }
            while i < bytes.count && bytes[i] == 0xFF { i += 1 }
            guard i < bytes.count else { return false }
            let marker = bytes[i]
            i += 1
            switch marker {
            case 0xD9:
                return sawSOS && i == bytes.count
            case 0xD0...0xD7, 0x01:
                continue
            case 0xE0:
                guard i + 2 <= bytes.count else { return false }
                let segLen = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
                guard segLen == 16, i + segLen <= bytes.count else { return false }
                let payload = bytes[(i + 2)..<(i + segLen)]
                guard payload.starts(with: [0x4A, 0x46, 0x49, 0x46, 0x00]),
                      bytes[i + segLen - 2] == 0,
                      bytes[i + segLen - 1] == 0 else { return false }
                i += segLen
            case 0xE1...0xEF, 0xFE:
                return false
            case 0xC0...0xC3, 0xC4, 0xDB, 0xDD:
                guard i + 2 <= bytes.count else { return false }
                let segLen = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
                guard segLen >= 2, i + segLen <= bytes.count else { return false }
                i += segLen
            case 0xDA:
                guard i + 2 <= bytes.count else { return false }
                let segLen = (Int(bytes[i]) << 8) | Int(bytes[i + 1])
                guard segLen >= 2, i + segLen <= bytes.count else { return false }
                sawSOS = true
                i += segLen
                while i < bytes.count {
                    if bytes[i] == 0xFF {
                        if i + 1 >= bytes.count { return false }
                        let next = bytes[i + 1]
                        if next == 0x00 || (next >= 0xD0 && next <= 0xD7) {
                            i += 2
                            continue
                        }
                        break
                    }
                    i += 1
                }
            default:
                return false
            }
        }
        return false
    }

    private static func uprightTransform(
        for orientation: CGImagePropertyOrientation,
        targetWidth w: CGFloat,
        targetHeight h: CGFloat
    ) -> CGAffineTransform {
        // CoreGraphics coordinate system has origin at bottom-left; drawing a CGImage upright
        // for EXIF orientations 1..8 maps each stored pixel corner into the upright canvas.
        switch orientation {
        case .up:
            return .identity
        case .upMirrored:
            return CGAffineTransform(translationX: w, y: 0).scaledBy(x: -1, y: 1)
        case .down:
            return CGAffineTransform(translationX: w, y: h).rotated(by: .pi)
        case .downMirrored:
            return CGAffineTransform(translationX: 0, y: h).scaledBy(x: 1, y: -1)
        case .leftMirrored:
            return CGAffineTransform(translationX: w, y: h)
                .rotated(by: .pi / 2)
                .scaledBy(x: -1, y: 1)
        case .right:
            return CGAffineTransform(translationX: 0, y: h).rotated(by: -.pi / 2)
        case .rightMirrored:
            return CGAffineTransform(translationX: 0, y: 0)
                .rotated(by: .pi / 2)
                .scaledBy(x: 1, y: -1)
        case .left:
            return CGAffineTransform(translationX: w, y: 0).rotated(by: .pi / 2)
        }
    }
}
