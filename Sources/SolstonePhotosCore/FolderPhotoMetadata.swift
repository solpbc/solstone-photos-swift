// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Foundation
import ImageIO

/// Supported still image container formats verified from file magic bytes.
public nonisolated enum FolderPhotoStillFormat: String, Codable, Equatable, Hashable, Sendable {
    case jpeg
    case png
    case webp
    case tiff
    case heif
    case gif
    case bmp

    /// Canonical lowercase extension name for the detected container format.
    public var canonicalExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .webp: return "webp"
        case .tiff: return "tiff"
        case .heif: return "heic"
        case .gif: return "gif"
        case .bmp: return "bmp"
        }
    }
}

/// Constants and path/package/sidecar/Takeout helpers for watched-folder photo metadata.
public nonisolated enum FolderPhotoMetadataConstants {
    /// Hard read-byte cap while inspecting one image's header and embedded EXIF/XMP.
    public static let maxHeaderReadBytes: UInt64 = 256 * 1024
    /// Hard read-byte cap for an external `.xmp` sidecar file.
    public static let maxSidecarBytes: UInt64 = 256 * 1024

    fileprivate static let maxExifEntries = 1_000
    fileprivate static let maxIFDValueBytes = 64 * 1024
    fileprivate static let maxChunksOrBoxes = 4_096

    /// Supported still extensions (lowercase, without leading dot).
    public static let supportedStillExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "tif", "tiff", "heic", "heif", "gif", "bmp"
    ]

    /// RAW camera extensions considered when detecting ambiguous stem-based `.xmp` sidecars.
    public static let rawSidecarCompanionExtensions: Set<String> = [
        "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw", "rwl", "iiq", "3fr"
    ]

    /// Directory bundle suffixes excluded from folder walks and photo scans even when
    /// LaunchServices does not register them as UTI packages (e.g. `.lrdata` without Lightroom).
    public static let photoLibraryPackageSuffixes: [String] = [
        ".photoslibrary",
        ".photolibrary",
        ".aplibrary",
        ".lrdata",
        ".lrcat-data",
    ]

    /// Whether a single directory name is a photo-library package bundle.
    public static func isPhotoLibraryPackageDirectory(_ name: String) -> Bool {
        let lower = name.lowercased()
        return Self.photoLibraryPackageSuffixes.contains { lower.hasSuffix($0) }
    }

    /// Whether any path component of `relativePath` sits inside a photo-library package.
    public static func isPhotoLibraryPackagePath(_ relativePath: String) -> Bool {
        relativePath.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .contains { Self.isPhotoLibraryPackageDirectory(String($0)) }
    }

    /// Formats epoch milliseconds as UTC RFC3339 (`YYYY-MM-DDTHH:MM:SSZ`).
    public static func formatEpochMillisecondsRFC3339(_ epochMs: Int64) -> String {
        let sec = Self.floorDiv(epochMs, 1_000)
        let dayIndex = Self.floorDiv(sec, 86_400)
        let secOfDay = Self.floorMod(sec, 86_400)
        let (year, month, day) = Self.civilFromDays(dayIndex)
        let hour = secOfDay / 3_600
        let minute = (secOfDay % 3_600) / 60
        let second = secOfDay % 60
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02dZ", year, month, day, hour, minute, second)
    }

    /// Detects the supported still container format from the leading bytes (`>= 12` bytes recommended).
    /// Explicitly rejects PDFs and non-still containers.
    public static func detectFormat(leadingBytes: [UInt8]) -> FolderPhotoStillFormat? {
        guard leadingBytes.count >= 4 else { return nil }
        if leadingBytes.count >= 5,
           leadingBytes[0] == 0x25, leadingBytes[1] == 0x50, leadingBytes[2] == 0x44,
           leadingBytes[3] == 0x46, leadingBytes[4] == 0x2D
        {
            return nil
        }
        if leadingBytes[0] == 0xFF && leadingBytes[1] == 0xD8 {
            return .jpeg
        }
        if leadingBytes.count >= 8,
           leadingBytes[0] == 0x89, leadingBytes[1] == 0x50, leadingBytes[2] == 0x4E,
           leadingBytes[3] == 0x47, leadingBytes[4] == 0x0D, leadingBytes[5] == 0x0A,
           leadingBytes[6] == 0x1A, leadingBytes[7] == 0x0A
        {
            return .png
        }
        if leadingBytes.count >= 12,
           leadingBytes[0] == 0x52, leadingBytes[1] == 0x49, leadingBytes[2] == 0x46, leadingBytes[3] == 0x46,
           leadingBytes[8] == 0x57, leadingBytes[9] == 0x45, leadingBytes[10] == 0x42, leadingBytes[11] == 0x50
        {
            return .webp
        }
        if (leadingBytes[0] == 0x49 && leadingBytes[1] == 0x49 && leadingBytes[2] == 0x2A && leadingBytes[3] == 0x00)
            || (leadingBytes[0] == 0x4D && leadingBytes[1] == 0x4D && leadingBytes[2] == 0x00 && leadingBytes[3] == 0x2A)
        {
            return .tiff
        }
        if leadingBytes.count >= 12,
           leadingBytes[4] == 0x66, leadingBytes[5] == 0x74, leadingBytes[6] == 0x79, leadingBytes[7] == 0x70
        {
            return .heif
        }
        if leadingBytes.count >= 6,
           leadingBytes[0] == 0x47, leadingBytes[1] == 0x49, leadingBytes[2] == 0x46,
           leadingBytes[3] == 0x38, (leadingBytes[4] == 0x37 || leadingBytes[4] == 0x39), leadingBytes[5] == 0x61
        {
            return .gif
        }
        if leadingBytes[0] == 0x42 && leadingBytes[1] == 0x4D {
            return .bmp
        }
        return nil
    }

    private static func floorDiv(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        let r = a % b
        return (r != 0 && (r < 0) != (b < 0)) ? q - 1 : q
    }

    private static func floorMod(_ a: Int64, _ b: Int64) -> Int64 {
        a - Self.floorDiv(a, b) * b
    }

    fileprivate static func civilFromDays(_ zInput: Int64) -> (Int, Int, Int) {
        let z = zInput + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let year = y + (m <= 2 ? 1 : 0)
        return (Int(year), Int(m), Int(d))
    }

    fileprivate static func daysFromCivil(year yIn: Int, month m: Int, day d: Int) -> Int64 {
        let y = Int64(yIn - (m <= 2 ? 1 : 0))
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = Int64(m + (m > 2 ? -3 : 9))
        let doy = (153 * mp + 2) / 5 + Int64(d) - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}

/// Result of pairing external `.xmp` sidecars against sibling images in the same directory.
public nonisolated enum FolderPhotoSidecarMatch: Equatable, Hashable, Sendable {
    case none
    case unique(String)
    case ambiguous

    public var state: PhotoSidecarPairingState {
        switch self {
        case .none: return .none
        case .unique: return .unique
        case .ambiguous: return .ambiguous
        }
    }

    public var uniquePath: String? {
        if case .unique(let path) = self { return path }
        return nil
    }
}

/// Extracted metadata from a bounded still-image header (+ optional merged `.xmp` sidecar).
public nonisolated struct ExtractedFolderPhotoMetadata: Equatable, Sendable {
    public var format: FolderPhotoStillFormat?
    public var width: UInt32?
    public var height: UInt32?
    public var orientation: UInt16?
    public var captureTime: PhotoCaptureTimeEvidence
    public var location: PhotoCandidateLocation?
    public var cameraMake: String?
    public var cameraModel: String?
    public var rating: PhotoRatedValue?
    public var label: PhotoTextFieldWithProvenance?
    public var caption: PhotoTextFieldWithProvenance?
    public var keywords: [PhotoTextFieldWithProvenance]
    public var hasScreenshotMark: Bool
    public var headerBytesRead: UInt64

    public init(
        format: FolderPhotoStillFormat? = nil,
        width: UInt32? = nil,
        height: UInt32? = nil,
        orientation: UInt16? = nil,
        captureTime: PhotoCaptureTimeEvidence = .missing,
        location: PhotoCandidateLocation? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        rating: PhotoRatedValue? = nil,
        label: PhotoTextFieldWithProvenance? = nil,
        caption: PhotoTextFieldWithProvenance? = nil,
        keywords: [PhotoTextFieldWithProvenance] = [],
        hasScreenshotMark: Bool = false,
        headerBytesRead: UInt64 = 0
    ) {
        self.format = format
        self.width = width
        self.height = height
        self.orientation = orientation
        self.captureTime = captureTime
        self.location = location
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.rating = rating
        self.label = label
        self.caption = caption
        self.keywords = keywords
        self.hasScreenshotMark = hasScreenshotMark
        self.headerBytesRead = headerBytesRead
    }
}

/// Random-access byte source used by `FolderPhotoMetadataExtractor` to seek past pixel payloads
/// (`SOS`, `IDAT`, `mdat`, image strips) while enforcing a strict total read-byte cap.
public nonisolated protocol FolderPhotoSeekableReader {
    var fileLength: UInt64 { get }
    func read(at offset: UInt64, length: Int) throws -> Data
}

/// In-memory `Data` reader for tests and small buffers.
public nonisolated struct FolderPhotoDataReader: FolderPhotoSeekableReader, Sendable {
    private let data: Data
    public var fileLength: UInt64 { UInt64(self.data.count) }

    public init(_ data: Data) {
        self.data = data
    }

    public func read(at offset: UInt64, length: Int) throws -> Data {
        guard length > 0, offset < self.fileLength else { return Data() }
        let start = Int(offset)
        let end = min(self.data.count, start + length)
        return self.data[start..<end]
    }
}

/// Random-access `FileHandle` reader that seeks without loading whole files into RAM.
public nonisolated struct FolderPhotoFileHandleReader: FolderPhotoSeekableReader {
    private let handle: FileHandle
    public let fileLength: UInt64

    public init(fileHandle: FileHandle, fileLength: UInt64) {
        self.handle = fileHandle
        self.fileLength = fileLength
    }

    public func read(at offset: UInt64, length: Int) throws -> Data {
        guard length > 0, offset < self.fileLength else { return Data() }
        try self.handle.seek(toOffset: offset)
        return try self.handle.read(upToCount: length) ?? Data()
    }
}

/// Bounded wrapper tracking cumulative bytes read across seeks.
private nonisolated struct BoundedReader<R: FolderPhotoSeekableReader> {
    let inner: R
    let limit: UInt64
    var bytesRead: UInt64 = 0

    var fileLength: UInt64 { self.inner.fileLength }

    mutating func readExact(at offset: UInt64, count: Int) throws -> [UInt8]? {
        guard count >= 0 else { return nil }
        if count == 0 { return [] }
        let need = UInt64(count)
        guard self.bytesRead <= self.limit,
              self.limit - self.bytesRead >= need,
              offset <= self.fileLength,
              self.fileLength - offset >= need
        else {
            return nil
        }
        let data = try self.inner.read(at: offset, length: count)
        self.bytesRead &+= UInt64(data.count)
        guard data.count == count else { return nil }
        return [UInt8](data)
    }
}

/// Pure-Swift bounded header, EXIF, XMP, sidecar, and Takeout metadata extractor.
public nonisolated enum FolderPhotoMetadataExtractor {
    /// Pairs `.xmp` sidecars in each directory against supported still targets.
    ///
    /// - Exact full-filename convention (`IMG_001.JPG.xmp`) uniquely pairs `IMG_001.JPG`
    ///   even when `IMG_001.CR2` is also present.
    /// - Stem-based convention (`IMG_001.xmp`) pairs uniquely only when exactly one
    ///   supported still-or-RAW companion shares that stem; multiple companions yield `.ambiguous`.
    public static func pairXMPSidecars(relativePaths: [String]) -> [String: FolderPhotoSidecarMatch] {
        var dirs: [String: [String]] = [:]
        for path in relativePaths where !FolderPhotoMetadataConstants.isPhotoLibraryPackagePath(path) {
            let (dir, _) = Self.splitDirAndName(path)
            dirs[dir, default: []].append(path)
        }

        var result: [String: FolderPhotoSidecarMatch] = [:]
        for (_, entries) in dirs {
            var xmpByLowerName: [String: String] = [:]
            var stillOrRawByLowerStem: [String: [(relPath: String, ext: String)]] = [:]
            var stillPaths: [(relPath: String, lowerName: String, lowerStem: String)] = []

            for rel in entries.sorted() {
                let (_, name) = Self.splitDirAndName(rel)
                guard let (stem, ext) = Self.splitStemAndExt(name) else { continue }
                if ext == "xmp" {
                    xmpByLowerName[name.lowercased()] = rel
                } else if FolderPhotoMetadataConstants.supportedStillExtensions.contains(ext)
                    || FolderPhotoMetadataConstants.rawSidecarCompanionExtensions.contains(ext)
                {
                    let lowerStem = stem.lowercased()
                    stillOrRawByLowerStem[lowerStem, default: []].append((rel, ext))
                    if FolderPhotoMetadataConstants.supportedStillExtensions.contains(ext) {
                        stillPaths.append((rel, name.lowercased(), lowerStem))
                    }
                }
            }

            for still in stillPaths {
                let exactKey = "\(still.lowerName).xmp"
                if let exactPath = xmpByLowerName[exactKey] {
                    result[still.relPath] = .unique(exactPath)
                    continue
                }
                let stemKey = "\(still.lowerStem).xmp"
                if let stemPath = xmpByLowerName[stemKey] {
                    let companions = stillOrRawByLowerStem[still.lowerStem] ?? []
                    if companions.count == 1 {
                        result[still.relPath] = .unique(stemPath)
                    } else {
                        result[still.relPath] = .ambiguous
                    }
                } else {
                    result[still.relPath] = FolderPhotoSidecarMatch.none
                }
            }
        }
        return result
    }

    /// Detects a Google Takeout Photos export layout without misclassifying arbitrary JSON files.
    public static func detectRecognizedExport(relativePaths: [String]) -> PhotoRecognizedExportHint? {
        var hasArchiveBrowser = false
        var hasGooglePhotosDir = false
        var hasTakeoutSupplementalJSON = false
        var hasGooglePhotosMetadataJSON = false
        var hasPhotoUnderGooglePhotos = false

        for rel in relativePaths {
            let comps = rel.split(separator: "/").map { String($0).lowercased() }
            guard let last = comps.last else { continue }
            if last == "archive_browser.html" {
                hasArchiveBrowser = true
            }
            let inGooglePhotos = comps.dropLast().contains("google photos")
            if inGooglePhotos {
                hasGooglePhotosDir = true
                if last == "metadata.json" {
                    hasGooglePhotosMetadataJSON = true
                } else if last.contains(".supplemental-metadata.") && last.hasSuffix(".json") {
                    hasTakeoutSupplementalJSON = true
                } else if let (_, ext) = Self.splitStemAndExt(last),
                          FolderPhotoMetadataConstants.supportedStillExtensions.contains(ext)
                {
                    hasPhotoUnderGooglePhotos = true
                } else if last.hasSuffix(".json") {
                    let withoutJSON = String(last.dropLast(5))
                    if let (_, innerExt) = Self.splitStemAndExt(withoutJSON),
                       FolderPhotoMetadataConstants.supportedStillExtensions.contains(innerExt)
                    {
                        hasTakeoutSupplementalJSON = true
                    }
                }
            }
        }

        if hasArchiveBrowser && hasGooglePhotosDir {
            return PhotoRecognizedExportHint(
                kind: "google_takeout",
                marker: "archive_browser.html",
                note: "Google Takeout export layout detected; use Takeout import for full sidecar enrichment."
            )
        }
        if hasGooglePhotosDir && (hasTakeoutSupplementalJSON || (hasGooglePhotosMetadataJSON && hasPhotoUnderGooglePhotos)) {
            return PhotoRecognizedExportHint(
                kind: "google_takeout",
                marker: hasTakeoutSupplementalJSON ? "supplemental-metadata.json" : "metadata.json",
                note: "Google Takeout Photos folder detected; ordinary photo scanning uses embedded metadata only."
            )
        }
        return nil
    }

    /// Inspects a still image header and embedded EXIF/XMP using at most `maxBytes` (default `256 KiB`),
    /// seeking past pixel payloads (`SOS`, `IDAT`, `mdat`, TIFF strips). Returns `nil` when bytes do
    /// not represent a valid supported still image.
    public static func inspectStillHeader<R: FolderPhotoSeekableReader>(
        reader: R,
        maxBytes: UInt64 = FolderPhotoMetadataConstants.maxHeaderReadBytes
    ) throws -> ExtractedFolderPhotoMetadata? {
        var r = BoundedReader(inner: reader, limit: maxBytes)
        guard r.fileLength >= 12,
              let magic = try r.readExact(at: 0, count: 12),
              let format = FolderPhotoMetadataConstants.detectFormat(leadingBytes: magic)
        else {
            return nil
        }

        var meta: ExtractedFolderPhotoMetadata?
        switch format {
        case .jpeg:
            meta = try Self.parseJPEG(&r)
        case .png:
            meta = try Self.parsePNG(&r)
        case .webp:
            meta = try Self.parseWebP(&r)
        case .tiff:
            meta = try Self.parseTIFFStream(&r)
        case .heif:
            meta = try Self.parseHEIF(&r)
        case .gif:
            meta = try Self.parseGIF(&r)
        case .bmp:
            meta = try Self.parseBMP(&r)
        }

        guard var parsed = meta else { return nil }
        parsed.headerBytesRead = r.bytesRead
        return parsed
    }

    /// Convenience overload inspecting header metadata from in-memory `Data`.
    public static func inspectStillHeader(
        data: Data,
        maxBytes: UInt64 = FolderPhotoMetadataConstants.maxHeaderReadBytes
    ) -> ExtractedFolderPhotoMetadata? {
        try? Self.inspectStillHeader(reader: FolderPhotoDataReader(data), maxBytes: maxBytes)
    }

    /// Merges an external `.xmp` sidecar into embedded metadata.
    ///
    /// - `.ambiguous` or `.none`: suppresses ALL sidecar fields (including ratings `-1` and positive).
    /// - `.unique`: sidecar `rating`, `label`, `caption`, `keywords` override embedded XMP
    ///   with `.sidecarXmp`; sidecar `captureTime` fills only when embedded `captureTime == .missing`.
    public static func mergeSidecarXMP(
        into meta: inout ExtractedFolderPhotoMetadata,
        sidecarState: PhotoSidecarPairingState,
        sidecarData: Data?
    ) {
        guard sidecarState == .unique, let sidecarData, !sidecarData.isEmpty else { return }
        let bounded = sidecarData.count > Int(FolderPhotoMetadataConstants.maxSidecarBytes)
            ? sidecarData.prefix(Int(FolderPhotoMetadataConstants.maxSidecarBytes))
            : sidecarData[...]
        let parsed = Self.parseXMP(Data(bounded), captureProvenance: .sidecar)
        if let rating = parsed.rating, rating.isFinite {
            meta.rating = PhotoRatedValue(value: rating, provenance: .sidecarXmp)
        }
        if let label = parsed.label {
            meta.label = PhotoTextFieldWithProvenance(value: label, provenance: .sidecarXmp)
        }
        if let caption = parsed.caption {
            meta.caption = PhotoTextFieldWithProvenance(value: caption, provenance: .sidecarXmp)
        }
        if !parsed.keywords.isEmpty {
            meta.keywords = parsed.keywords.map {
                PhotoTextFieldWithProvenance(value: $0, provenance: .sidecarXmp)
            }
        }
        if case .missing = meta.captureTime, parsed.captureTime != .missing {
            meta.captureTime = parsed.captureTime
        }
    }

    // MARK: - Container Parsers

    private static func parseJPEG<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>
    ) throws -> ExtractedFolderPhotoMetadata? {
        var pos: UInt64 = 2
        var meta = ExtractedFolderPhotoMetadata(format: .jpeg)
        var rawDims: (UInt32, UInt32)?
        var exifBlob: [UInt8]?
        var xmpBlob: [UInt8]?
        let exifPrefix: [UInt8] = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00] // Exif\0\0
        let xmpPrefix = Array("http://ns.adobe.com/xap/1.0/\0".utf8)

        for _ in 0..<FolderPhotoMetadataConstants.maxChunksOrBoxes {
            guard pos + 2 <= r.fileLength else { break }
            guard let pair = try r.readExact(at: pos, count: 2) else { break }
            pos += 2
            guard pair[0] == 0xFF else { return nil }
            var marker = pair[1]
            while marker == 0xFF {
                guard pos < r.fileLength, let b = try r.readExact(at: pos, count: 1) else { break }
                pos += 1
                marker = b[0]
            }
            if marker == 0xDA || marker == 0xD9 { break } // SOS or EOI: stop before pixel scan
            if (0xD0...0xD7).contains(marker) || marker == 0x01 || marker == 0x00 { continue }

            guard let lenBuf = try r.readExact(at: pos, count: 2) else { break }
            pos += 2
            let segLen = UInt64(Self.beU16(lenBuf, 0))
            guard segLen >= 2, pos + (segLen - 2) <= r.fileLength else { return nil }
            let payloadLen = segLen - 2
            let payloadStart = pos
            pos += payloadLen

            // SOF0..SOF3 (and extended SOF5..SOF7, SOF9..SOF11)
            if (0xC0...0xC3).contains(marker) || (0xC5...0xC7).contains(marker) || (0xC9...0xCB).contains(marker) {
                if rawDims == nil, payloadLen >= 5, let sof = try r.readExact(at: payloadStart, count: 5) {
                    let h = UInt32(Self.beU16(sof, 1))
                    let w = UInt32(Self.beU16(sof, 3))
                    if w > 0 && h > 0 { rawDims = (w, h) }
                }
            } else if marker == 0xE1, payloadLen >= 6, payloadLen <= 128 * 1024, (exifBlob == nil || xmpBlob == nil) {
                if let payload = try r.readExact(at: payloadStart, count: Int(payloadLen)) {
                    if exifBlob == nil, payload.starts(with: exifPrefix), payload.count > exifPrefix.count {
                        exifBlob = Array(payload.dropFirst(exifPrefix.count))
                    } else if xmpBlob == nil, payload.starts(with: xmpPrefix), payload.count > xmpPrefix.count {
                        xmpBlob = Array(payload.dropFirst(xmpPrefix.count))
                    }
                }
            }
        }

        guard let (rawW, rawH) = rawDims else { return nil }
        if let exifBlob { Self.applyTIFFExifBlob(&meta, bytes: exifBlob) }
        if let xmpBlob { Self.applyEmbeddedXMP(&meta, bytes: xmpBlob) }
        let (w, h) = Self.orientDimensions(rawW, rawH, orientation: meta.orientation)
        meta.width = w
        meta.height = h
        return meta
    }

    private static func parsePNG<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>
    ) throws -> ExtractedFolderPhotoMetadata? {
        var pos: UInt64 = 8
        var meta = ExtractedFolderPhotoMetadata(format: .png)
        var rawDims: (UInt32, UInt32)?
        var exifBlob: [UInt8]?
        var xmpBlob: [UInt8]?

        for _ in 0..<FolderPhotoMetadataConstants.maxChunksOrBoxes {
            guard pos + 12 <= r.fileLength else { break }
            guard let hdr = try r.readExact(at: pos, count: 8) else { break }
            let chunkLen = UInt64(Self.beU32(hdr, 0))
            let typeBytes = Array(hdr[4..<8])
            let payloadStart = pos + 8
            guard let nextPos = Self.checkedAdd(payloadStart, chunkLen + 4), nextPos <= r.fileLength else {
                return nil
            }
            pos = nextPos

            if typeBytes == [0x49, 0x48, 0x44, 0x52] { // IHDR
                guard chunkLen >= 8, let ihdr = try r.readExact(at: payloadStart, count: 8) else { return nil }
                let w = Self.beU32(ihdr, 0)
                let h = Self.beU32(ihdr, 4)
                guard w > 0, h > 0 else { return nil }
                rawDims = (w, h)
            } else if typeBytes == [0x49, 0x44, 0x41, 0x54] { // IDAT: seek past pixels
                continue
            } else if typeBytes == [0x65, 0x58, 0x49, 0x66], chunkLen <= 128 * 1024, exifBlob == nil { // eXIf
                exifBlob = try r.readExact(at: payloadStart, count: Int(chunkLen))
            } else if typeBytes == [0x69, 0x54, 0x58, 0x74], chunkLen <= 128 * 1024 { // iTXt
                if let chunk = try r.readExact(at: payloadStart, count: Int(chunkLen)) {
                    Self.parsePNGITXt(chunk, xmpBlob: &xmpBlob, hasScreenshotMark: &meta.hasScreenshotMark)
                }
            } else if typeBytes == [0x74, 0x45, 0x58, 0x74], chunkLen <= 16 * 1024 { // tEXt
                if let chunk = try r.readExact(at: payloadStart, count: Int(chunkLen)) {
                    Self.parsePNGTEXt(chunk, hasScreenshotMark: &meta.hasScreenshotMark)
                }
            } else if typeBytes == [0x49, 0x45, 0x4E, 0x44] { // IEND
                break
            }
        }

        guard let (rawW, rawH) = rawDims else { return nil }
        if let exifBlob { Self.applyTIFFExifBlob(&meta, bytes: exifBlob) }
        if let xmpBlob { Self.applyEmbeddedXMP(&meta, bytes: xmpBlob) }
        let (w, h) = Self.orientDimensions(rawW, rawH, orientation: meta.orientation)
        meta.width = w
        meta.height = h
        return meta
    }

    private static func parsePNGTEXt(_ bytes: [UInt8], hasScreenshotMark: inout Bool) {
        guard let nul = bytes.firstIndex(of: 0), nul + 1 <= bytes.count else { return }
        let key = String(decoding: bytes[..<nul], as: UTF8.self).lowercased()
        let val = String(decoding: bytes[(nul + 1)...], as: UTF8.self).lowercased()
        if (key == "software" || key == "description" || key == "comment")
            && (val.contains("screenshot") || val.contains("screencapture"))
        {
            hasScreenshotMark = true
        }
    }

    private static func parsePNGITXt(_ bytes: [UInt8], xmpBlob: inout [UInt8]?, hasScreenshotMark: inout Bool) {
        guard let nul1 = bytes.firstIndex(of: 0), nul1 + 3 <= bytes.count else { return }
        let keyword = String(decoding: bytes[..<nul1], as: UTF8.self)
        let compressionFlag = bytes[nul1 + 1]
        guard compressionFlag == 0 else { return }
        var idx = nul1 + 3
        guard let nul2 = bytes[idx...].firstIndex(of: 0) else { return }
        idx = nul2 + 1
        guard idx <= bytes.count, let nul3 = bytes[idx...].firstIndex(of: 0) else { return }
        let textStart = nul3 + 1
        guard textStart <= bytes.count else { return }
        let payload = Array(bytes[textStart...])
        if keyword == "XML:com.adobe.xmp", xmpBlob == nil {
            xmpBlob = payload
        } else {
            let lowerKey = keyword.lowercased()
            let lowerVal = String(decoding: payload, as: UTF8.self).lowercased()
            if (lowerKey == "software" || lowerKey == "description")
                && (lowerVal.contains("screenshot") || lowerVal.contains("screencapture"))
            {
                hasScreenshotMark = true
            }
        }
    }

    private static func parseWebP<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>
    ) throws -> ExtractedFolderPhotoMetadata? {
        var pos: UInt64 = 12
        var meta = ExtractedFolderPhotoMetadata(format: .webp)
        var rawDims: (UInt32, UInt32)?
        var exifBlob: [UInt8]?
        var xmpBlob: [UInt8]?
        let exifPrefix: [UInt8] = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00]

        for _ in 0..<FolderPhotoMetadataConstants.maxChunksOrBoxes {
            guard pos + 8 <= r.fileLength else { break }
            guard let hdr = try r.readExact(at: pos, count: 8) else { break }
            let fourcc = Array(hdr[0..<4])
            let chunkLen = UInt64(Self.leU32(hdr, 4))
            let padded = chunkLen + (chunkLen & 1)
            let payloadStart = pos + 8
            guard let chunkEnd = Self.checkedAdd(payloadStart, chunkLen), chunkEnd <= r.fileLength,
                  let nextPos = Self.checkedAdd(payloadStart, padded)
            else {
                return nil
            }
            pos = nextPos

            if fourcc == [0x56, 0x50, 0x38, 0x58], chunkLen >= 10, rawDims == nil { // VP8X
                if let b = try r.readExact(at: payloadStart, count: 10) {
                    let w = 1 + (UInt32(b[4]) | (UInt32(b[5]) << 8) | (UInt32(b[6]) << 16))
                    let h = 1 + (UInt32(b[7]) | (UInt32(b[8]) << 8) | (UInt32(b[9]) << 16))
                    if w > 0 && h > 0 { rawDims = (w, h) }
                }
            } else if fourcc == [0x56, 0x50, 0x38, 0x20], chunkLen >= 10, rawDims == nil { // VP8
                if let b = try r.readExact(at: payloadStart, count: 10),
                   b[3] == 0x9D && b[4] == 0x01 && b[5] == 0x2A
                {
                    let w = UInt32(Self.leU16(b, 6) & 0x3FFF)
                    let h = UInt32(Self.leU16(b, 8) & 0x3FFF)
                    if w > 0 && h > 0 { rawDims = (w, h) }
                }
            } else if fourcc == [0x56, 0x50, 0x38, 0x4C], chunkLen >= 5, rawDims == nil { // VP8L
                if let b = try r.readExact(at: payloadStart, count: 5), b[0] == 0x2F {
                    let bits = Self.leU32(b, 1)
                    let w = (bits & 0x3FFF) + 1
                    let h = ((bits >> 14) & 0x3FFF) + 1
                    if w > 0 && h > 0 { rawDims = (w, h) }
                }
            } else if fourcc == [0x45, 0x58, 0x49, 0x46], chunkLen <= 128 * 1024, exifBlob == nil { // EXIF
                if let b = try r.readExact(at: payloadStart, count: Int(chunkLen)) {
                    exifBlob = b.starts(with: exifPrefix) ? Array(b.dropFirst(6)) : b
                }
            } else if fourcc == [0x58, 0x4D, 0x50, 0x20], chunkLen <= 128 * 1024, xmpBlob == nil { // XMP
                xmpBlob = try r.readExact(at: payloadStart, count: Int(chunkLen))
            }
        }

        guard let (rawW, rawH) = rawDims else { return nil }
        if let exifBlob { Self.applyTIFFExifBlob(&meta, bytes: exifBlob) }
        if let xmpBlob { Self.applyEmbeddedXMP(&meta, bytes: xmpBlob) }
        let (w, h) = Self.orientDimensions(rawW, rawH, orientation: meta.orientation)
        meta.width = w
        meta.height = h
        return meta
    }

    private struct TIFFEntry {
        let tag: UInt16
        let kind: UInt16
        let count: UInt32
        let value: [UInt8]

        func asU16(little: Bool) -> UInt16? {
            if self.kind == 3, self.value.count >= 2 {
                return little ? FolderPhotoMetadataExtractor.leU16(self.value, 0) : FolderPhotoMetadataExtractor.beU16(self.value, 0)
            }
            if self.kind == 4, self.value.count >= 4 {
                let v = little ? FolderPhotoMetadataExtractor.leU32(self.value, 0) : FolderPhotoMetadataExtractor.beU32(self.value, 0)
                return v <= UInt32(UInt16.max) ? UInt16(v) : nil
            }
            return nil
        }

        func asU32(little: Bool) -> UInt32? {
            if self.kind == 4, self.value.count >= 4 {
                return little ? FolderPhotoMetadataExtractor.leU32(self.value, 0) : FolderPhotoMetadataExtractor.beU32(self.value, 0)
            }
            if self.kind == 3, self.value.count >= 2 {
                return UInt32(little ? FolderPhotoMetadataExtractor.leU16(self.value, 0) : FolderPhotoMetadataExtractor.beU16(self.value, 0))
            }
            return nil
        }

        func asTrimmedString() -> String? {
            var bytes = self.value
            if let nul = bytes.firstIndex(of: 0) { bytes = Array(bytes[..<nul]) }
            let str = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return str.isEmpty ? nil : str
        }

        func asRationals(little: Bool) -> [(Double, Double)]? {
            guard self.kind == 5 || self.kind == 10 else { return nil }
            let n = Int(self.count)
            guard n > 0, self.value.count >= n * 8 else { return nil }
            var out: [(Double, Double)] = []
            out.reserveCapacity(n)
            for i in 0..<n {
                let base = i * 8
                if self.kind == 5 {
                    let num = little ? FolderPhotoMetadataExtractor.leU32(self.value, base) : FolderPhotoMetadataExtractor.beU32(self.value, base)
                    let den = little ? FolderPhotoMetadataExtractor.leU32(self.value, base + 4) : FolderPhotoMetadataExtractor.beU32(self.value, base + 4)
                    guard den != 0 else { return nil }
                    out.append((Double(num), Double(den)))
                } else {
                    let num = Int32(bitPattern: little ? FolderPhotoMetadataExtractor.leU32(self.value, base) : FolderPhotoMetadataExtractor.beU32(self.value, base))
                    let den = Int32(bitPattern: little ? FolderPhotoMetadataExtractor.leU32(self.value, base + 4) : FolderPhotoMetadataExtractor.beU32(self.value, base + 4))
                    guard den != 0 else { return nil }
                    out.append((Double(num), Double(den)))
                }
            }
            return out
        }
    }

    private static func parseTIFFStream<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>
    ) throws -> ExtractedFolderPhotoMetadata? {
        guard let hdr = try r.readExact(at: 0, count: 8) else { return nil }
        let little: Bool
        if hdr[0] == 0x49 && hdr[1] == 0x49 && hdr[2] == 0x2A && hdr[3] == 0x00 {
            little = true
        } else if hdr[0] == 0x4D && hdr[1] == 0x4D && hdr[2] == 0x00 && hdr[3] == 0x2A {
            little = false
        } else {
            return nil
        }
        let ifd0Offset = UInt64(little ? Self.leU32(hdr, 4) : Self.beU32(hdr, 4))
        guard ifd0Offset >= 8, ifd0Offset < r.fileLength else { return nil }

        var meta = ExtractedFolderPhotoMetadata(format: .tiff)
        var visited = Set<UInt64>()
        guard let ifd0 = try Self.readStreamIFD(&r, offset: ifd0Offset, little: little, visited: &visited) else {
            return nil
        }

        var rawW: UInt32?
        var rawH: UInt32?
        var exifIFDOff: UInt64?
        var gpsIFDOff: UInt64?
        var xmpBlob: [UInt8]?

        for entry in ifd0 {
            switch entry.tag {
            case 256: rawW = entry.asU32(little: little)
            case 257: rawH = entry.asU32(little: little)
            case 271: meta.cameraMake = entry.asTrimmedString()
            case 272: meta.cameraModel = entry.asTrimmedString()
            case 274: meta.orientation = entry.asU16(little: little)
            case 305:
                if let sw = entry.asTrimmedString()?.lowercased(),
                   sw.contains("screenshot") || sw.contains("screencapture")
                {
                    meta.hasScreenshotMark = true
                }
            case 700: xmpBlob = entry.value
            case 34_665: exifIFDOff = entry.asU32(little: little).map(UInt64.init)
            case 34_853: gpsIFDOff = entry.asU32(little: little).map(UInt64.init)
            default: break
            }
        }

        if let off = exifIFDOff,
           let exifIFD = try Self.readStreamIFD(&r, offset: off, little: little, visited: &visited)
        {
            Self.applyExifIFDEntries(&meta, entries: exifIFD, little: little)
        }
        if let off = gpsIFDOff,
           let gpsIFD = try Self.readStreamIFD(&r, offset: off, little: little, visited: &visited)
        {
            Self.applyGPSIFDEntries(&meta, entries: gpsIFD, little: little)
        }
        if let xmpBlob { Self.applyEmbeddedXMP(&meta, bytes: xmpBlob) }

        guard let w = rawW, let h = rawH, w > 0, h > 0 else { return nil }
        let (ow, oh) = Self.orientDimensions(w, h, orientation: meta.orientation)
        meta.width = ow
        meta.height = oh
        return meta
    }

    private static func readStreamIFD<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>,
        offset: UInt64,
        little: Bool,
        visited: inout Set<UInt64>
    ) throws -> [TIFFEntry]? {
        guard offset < r.fileLength, visited.insert(offset).inserted else { return nil }
        guard let countBytes = try r.readExact(at: offset, count: 2) else { return nil }
        let count = Int(little ? Self.leU16(countBytes, 0) : Self.beU16(countBytes, 0))
        guard count > 0, count <= FolderPhotoMetadataConstants.maxExifEntries else { return nil }
        let tableLen = count * 12
        guard let table = try r.readExact(at: offset + 2, count: tableLen) else { return nil }

        var entries: [TIFFEntry] = []
        entries.reserveCapacity(count)
        for idx in 0..<count {
            let base = idx * 12
            let tag = little ? Self.leU16(table, base) : Self.beU16(table, base)
            let kind = little ? Self.leU16(table, base + 2) : Self.beU16(table, base + 2)
            let cnt = little ? Self.leU32(table, base + 4) : Self.beU32(table, base + 4)
            guard let unit = Self.tiffTypeSize(kind) else { continue }
            let (byteLen, overflow) = Int(cnt).multipliedReportingOverflow(by: unit)
            guard !overflow else { continue }
            let maxLen = tag == 700 ? Int(FolderPhotoMetadataConstants.maxSidecarBytes) : FolderPhotoMetadataConstants.maxIFDValueBytes
            guard byteLen >= 0, byteLen <= maxLen else { continue }

            let value: [UInt8]
            if byteLen <= 4 {
                value = Array(table[(base + 8)..<(base + 8 + byteLen)])
            } else if Self.isNeededTIFFTag(tag) {
                let valOff = UInt64(little ? Self.leU32(table, base + 8) : Self.beU32(table, base + 8))
                guard let loaded = try r.readExact(at: valOff, count: byteLen) else { continue }
                value = loaded
            } else {
                continue
            }
            entries.append(TIFFEntry(tag: tag, kind: kind, count: cnt, value: value))
        }
        return entries
    }

    private static func isNeededTIFFTag(_ tag: UInt16) -> Bool {
        switch tag {
        case 1, 2, 3, 4, 5, 6, 31, 256, 257, 271, 272, 274, 305, 700, 34_665, 34_853, 36_867, 36_868, 36_881, 36_882, 37_510:
            return true
        default:
            return false
        }
    }

    private static func tiffTypeSize(_ kind: UInt16) -> Int? {
        switch kind {
        case 1, 2, 6, 7: return 1
        case 3, 8: return 2
        case 4, 9, 11: return 4
        case 5, 10, 12: return 8
        default: return nil
        }
    }

    // MARK: - HEIF / HEIC (ISO-BMFF, seeks past mdat)

    private struct HEIFBox {
        let type: [UInt8]
        let payloadStart: UInt64
        let boxEnd: UInt64
    }

    private struct IlocExtent {
        let constructionMethod: UInt8
        let offset: UInt64
        let length: UInt64
    }

    private static func readBMFFBoxHeader<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>,
        at pos: UInt64,
        limitEnd: UInt64
    ) throws -> HEIFBox? {
        guard pos + 8 <= limitEnd, let hdr = try r.readExact(at: pos, count: 8) else { return nil }
        let size32 = UInt64(Self.beU32(hdr, 0))
        let boxType = Array(hdr[4..<8])
        let payloadStart: UInt64
        let boxEnd: UInt64
        if size32 == 0 {
            payloadStart = pos + 8
            boxEnd = limitEnd
        } else if size32 == 1 {
            guard pos + 16 <= limitEnd, let ext = try r.readExact(at: pos + 8, count: 8) else { return nil }
            let size64 = Self.beU64(ext, 0)
            guard size64 >= 16, let end = Self.checkedAdd(pos, size64), end <= limitEnd else { return nil }
            payloadStart = pos + 16
            boxEnd = end
        } else {
            guard size32 >= 8, let end = Self.checkedAdd(pos, size32), end <= limitEnd else { return nil }
            payloadStart = pos + 8
            boxEnd = end
        }
        return HEIFBox(type: boxType, payloadStart: payloadStart, boxEnd: boxEnd)
    }

    private static func parseHEIF<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>
    ) throws -> ExtractedFolderPhotoMetadata? {
        let heifBrands: Set<String> = [
            "heic", "heix", "hevc", "hevx", "mif1", "msf1", "heim", "heis", "hevm", "hevs", "avif", "avis"
        ]
        var pos: UInt64 = 0
        var validBrand = false
        var metaRange: (UInt64, UInt64)?

        for _ in 0..<FolderPhotoMetadataConstants.maxChunksOrBoxes {
            guard pos + 8 <= r.fileLength else { break }
            guard let box = try Self.readBMFFBoxHeader(&r, at: pos, limitEnd: r.fileLength) else {
                return nil
            }
            if box.type == Array("ftyp".utf8) {
                let brandLen = Int(min(256, box.boxEnd - box.payloadStart))
                if brandLen >= 4, let ftyp = try r.readExact(at: box.payloadStart, count: brandLen) {
                    let major = String(decoding: ftyp[0..<4], as: UTF8.self)
                    if heifBrands.contains(major) { validBrand = true }
                    var off = 8
                    while !validBrand && off + 4 <= ftyp.count {
                        let compat = String(decoding: ftyp[off..<(off + 4)], as: UTF8.self)
                        if heifBrands.contains(compat) { validBrand = true }
                        off += 4
                    }
                }
            } else if box.type == Array("meta".utf8), metaRange == nil {
                metaRange = (box.payloadStart, box.boxEnd)
            }
            guard box.boxEnd > pos else { return nil }
            pos = box.boxEnd
        }

        guard validBrand, let (metaStart, metaEnd) = metaRange, metaEnd - metaStart >= 4 else {
            return nil
        }

        // `meta` is a FullBox (4-byte version+flags followed by child boxes).
        var childPos = metaStart + 4
        var rawDims: (UInt32, UInt32)?
        var irotAngle: UInt8?
        var exifItemID: UInt32?
        var xmpItemID: UInt32?
        var ilocMap: [UInt32: IlocExtent] = [:]
        var idatRange: (UInt64, UInt64)?

        for _ in 0..<FolderPhotoMetadataConstants.maxChunksOrBoxes {
            guard childPos + 8 <= metaEnd else { break }
            guard let child = try Self.readBMFFBoxHeader(&r, at: childPos, limitEnd: metaEnd) else { break }
            let len = child.boxEnd - child.payloadStart

            if child.type == Array("iprp".utf8) {
                var p = child.payloadStart
                while p + 8 <= child.boxEnd {
                    guard let sub = try Self.readBMFFBoxHeader(&r, at: p, limitEnd: child.boxEnd) else { break }
                    if sub.type == Array("ipco".utf8) {
                        var q = sub.payloadStart
                        while q + 8 <= sub.boxEnd {
                            guard let prop = try Self.readBMFFBoxHeader(&r, at: q, limitEnd: sub.boxEnd) else { break }
                            let plen = prop.boxEnd - prop.payloadStart
                            if prop.type == Array("ispe".utf8), plen >= 12,
                               let b = try r.readExact(at: prop.payloadStart, count: 12)
                            {
                                let w = Self.beU32(b, 4)
                                let h = Self.beU32(b, 8)
                                if w > 0 && h > 0 {
                                    if let cur = rawDims {
                                        if UInt64(w) * UInt64(h) > UInt64(cur.0) * UInt64(cur.1) {
                                            rawDims = (w, h)
                                        }
                                    } else {
                                        rawDims = (w, h)
                                    }
                                }
                            } else if prop.type == Array("irot".utf8), plen >= 1,
                                      let b = try r.readExact(at: prop.payloadStart, count: 1)
                            {
                                irotAngle = b[0] & 0x03
                            }
                            guard prop.boxEnd > q else { break }
                            q = prop.boxEnd
                        }
                    }
                    guard sub.boxEnd > p else { break }
                    p = sub.boxEnd
                }
            } else if child.type == Array("iinf".utf8), len <= 64 * 1024 {
                if let bytes = try r.readExact(at: child.payloadStart, count: Int(len)) {
                    (exifItemID, xmpItemID) = Self.parseHEIFIinf(bytes)
                }
            } else if child.type == Array("iloc".utf8), len <= 64 * 1024 {
                if let bytes = try r.readExact(at: child.payloadStart, count: Int(len)) {
                    ilocMap = Self.parseHEIFIloc(bytes)
                }
            } else if child.type == Array("idat".utf8) {
                idatRange = (child.payloadStart, child.boxEnd)
            }

            guard child.boxEnd > childPos else { break }
            childPos = child.boxEnd
        }

        guard let (rawW, rawH) = rawDims else { return nil }
        var meta = ExtractedFolderPhotoMetadata(format: .heif)

        if let exifID = exifItemID, let ext = ilocMap[exifID],
           let rawExif = try Self.readHEIFItem(&r, extent: ext, idatRange: idatRange, maxLen: 128 * 1024),
           rawExif.count > 4
        {
            let tiffOffset = Int(Self.beU32(rawExif, 0))
            let start = 4 + tiffOffset
            if start < rawExif.count {
                Self.applyTIFFExifBlob(&meta, bytes: Array(rawExif[start...]))
            }
        }
        if let xmpID = xmpItemID, let ext = ilocMap[xmpID],
           let rawXmp = try Self.readHEIFItem(&r, extent: ext, idatRange: idatRange, maxLen: 128 * 1024)
        {
            Self.applyEmbeddedXMP(&meta, bytes: rawXmp)
        }

        let swaps = (irotAngle == 1 || irotAngle == 3)
            || (irotAngle == nil && (meta.orientation ?? 1) >= 5 && (meta.orientation ?? 1) <= 8)
        meta.width = swaps ? rawH : rawW
        meta.height = swaps ? rawW : rawH
        return meta
    }

    private static func parseHEIFIinf(_ bytes: [UInt8]) -> (exifID: UInt32?, xmpID: UInt32?) {
        guard bytes.count >= 6 else { return (nil, nil) }
        let version = bytes[0]
        var pos = version == 0 ? 6 : 8
        guard pos <= bytes.count else { return (nil, nil) }
        var exifID: UInt32?
        var xmpID: UInt32?
        let rdfMarker = Array("rdf+xml".utf8)

        while pos + 8 <= bytes.count {
            let size = Int(Self.beU32(bytes, pos))
            guard size >= 8, pos + size <= bytes.count else { break }
            let boxType = Array(bytes[(pos + 4)..<(pos + 8)])
            if boxType == Array("infe".utf8), size >= 20 {
                let body = Array(bytes[(pos + 8)..<(pos + size)])
                let infeVer = body[0]
                let itemID: UInt32
                let itemType: [UInt8]
                let rest: ArraySlice<UInt8>
                if infeVer == 2, body.count >= 12 {
                    itemID = UInt32(Self.beU16(body, 4))
                    itemType = Array(body[8..<12])
                    rest = body[12...]
                } else if infeVer >= 3, body.count >= 14 {
                    itemID = Self.beU32(body, 4)
                    itemType = Array(body[10..<14])
                    rest = body[14...]
                } else {
                    pos += size
                    continue
                }
                if itemType == Array("Exif".utf8), exifID == nil {
                    exifID = itemID
                } else if itemType == Array("mime".utf8), xmpID == nil, Self.containsSubsequence(Array(rest), rdfMarker) {
                    xmpID = itemID
                }
            }
            pos += size
        }
        return (exifID, xmpID)
    }

    private static func parseHEIFIloc(_ bytes: [UInt8]) -> [UInt32: IlocExtent] {
        var out: [UInt32: IlocExtent] = [:]
        guard bytes.count >= 8 else { return out }
        let version = bytes[0]
        let offsetSize = Int(bytes[4] >> 4)
        let lengthSize = Int(bytes[4] & 0x0F)
        let baseOffsetSize = Int(bytes[5] >> 4)
        let indexSize = (version == 1 || version == 2) ? Int(bytes[5] & 0x0F) : 0
        let validWidths: Set<Int> = [0, 4, 8]
        guard validWidths.contains(offsetSize),
              validWidths.contains(lengthSize),
              validWidths.contains(baseOffsetSize),
              validWidths.contains(indexSize)
        else { return out }

        let itemCount: UInt32
        var pos: Int
        if version < 2 {
            itemCount = UInt32(Self.beU16(bytes, 6))
            pos = 8
        } else if bytes.count >= 10 {
            itemCount = Self.beU32(bytes, 6)
            pos = 10
        } else {
            return out
        }

        for _ in 0..<min(Int(itemCount), 1_024) {
            let itemID: UInt32
            if version < 2 {
                guard pos + 2 <= bytes.count else { break }
                itemID = UInt32(Self.beU16(bytes, pos))
                pos += 2
            } else {
                guard pos + 4 <= bytes.count else { break }
                itemID = Self.beU32(bytes, pos)
                pos += 4
            }
            let constructionMethod: UInt8
            if version == 1 || version == 2 {
                guard pos + 2 <= bytes.count else { break }
                constructionMethod = bytes[pos + 1] & 0x0F
                pos += 2
            } else {
                constructionMethod = 0
            }
            guard pos + 2 <= bytes.count else { break }
            pos += 2 // data_reference_index
            guard let baseOffset = Self.readBEVar(bytes, pos: &pos, width: baseOffsetSize) else { break }
            guard pos + 2 <= bytes.count else { break }
            let extentCount = Int(Self.beU16(bytes, pos))
            pos += 2
            guard extentCount <= 64 else { break }
            for extIdx in 0..<extentCount {
                if indexSize > 0, Self.readBEVar(bytes, pos: &pos, width: indexSize) == nil { return out }
                guard let extOff = Self.readBEVar(bytes, pos: &pos, width: offsetSize),
                      let extLen = Self.readBEVar(bytes, pos: &pos, width: lengthSize)
                else { return out }
                if extIdx == 0, extLen > 0, let totalOff = Self.checkedAdd(baseOffset, extOff) {
                    out[itemID] = IlocExtent(
                        constructionMethod: constructionMethod,
                        offset: totalOff,
                        length: extLen
                    )
                }
            }
        }
        return out
    }

    private static func readHEIFItem<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>,
        extent: IlocExtent,
        idatRange: (UInt64, UInt64)?,
        maxLen: Int
    ) throws -> [UInt8]? {
        guard extent.length > 0, extent.length <= UInt64(maxLen) else { return nil }
        let absOffset: UInt64
        switch extent.constructionMethod {
        case 0:
            absOffset = extent.offset
        case 1:
            guard let (idatStart, idatEnd) = idatRange,
                  let off = Self.checkedAdd(idatStart, extent.offset),
                  let end = Self.checkedAdd(off, extent.length),
                  end <= idatEnd
            else { return nil }
            absOffset = off
        default:
            return nil
        }
        return try r.readExact(at: absOffset, count: Int(extent.length))
    }

    private static func parseGIF<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>
    ) throws -> ExtractedFolderPhotoMetadata? {
        guard let hdr = try r.readExact(at: 0, count: 10) else { return nil }
        let w = UInt32(Self.leU16(hdr, 6))
        let h = UInt32(Self.leU16(hdr, 8))
        guard w > 0, h > 0 else { return nil }
        return ExtractedFolderPhotoMetadata(format: .gif, width: w, height: h)
    }

    private static func parseBMP<R: FolderPhotoSeekableReader>(
        _ r: inout BoundedReader<R>
    ) throws -> ExtractedFolderPhotoMetadata? {
        guard let hdr = try r.readExact(at: 0, count: 26) else { return nil }
        let dibSize = Self.leU32(hdr, 14)
        let w: UInt32
        let h: UInt32
        if dibSize == 12 {
            w = UInt32(Self.leU16(hdr, 18))
            h = UInt32(Self.leU16(hdr, 20))
        } else if dibSize >= 40 {
            let signedW = Int32(bitPattern: Self.leU32(hdr, 18))
            let signedH = Int32(bitPattern: Self.leU32(hdr, 22))
            guard signedW > 0, signedH != 0, signedH != Int32.min else { return nil }
            w = UInt32(signedW)
            h = UInt32(abs(signedH))
        } else {
            return nil
        }
        guard w > 0, h > 0 else { return nil }
        return ExtractedFolderPhotoMetadata(format: .bmp, width: w, height: h)
    }

    // MARK: - Embedded TIFF/EXIF Blob Parser

    private static func applyTIFFExifBlob(_ meta: inout ExtractedFolderPhotoMetadata, bytes: [UInt8]) {
        guard bytes.count >= 8 else { return }
        let little: Bool
        if bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00 {
            little = true
        } else if bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A {
            little = false
        } else {
            return
        }
        let ifd0Offset = Int(little ? Self.leU32(bytes, 4) : Self.beU32(bytes, 4))
        var visited = Set<Int>()
        guard let ifd0 = Self.readSliceIFD(bytes, offset: ifd0Offset, little: little, visited: &visited) else { return }

        var exifOff: Int?
        var gpsOff: Int?
        for entry in ifd0 {
            switch entry.tag {
            case 271: meta.cameraMake = entry.asTrimmedString()
            case 272: meta.cameraModel = entry.asTrimmedString()
            case 274: meta.orientation = entry.asU16(little: little)
            case 305:
                if let sw = entry.asTrimmedString()?.lowercased(),
                   sw.contains("screenshot") || sw.contains("screencapture")
                {
                    meta.hasScreenshotMark = true
                }
            case 34_665: exifOff = entry.asU32(little: little).map(Int.init)
            case 34_853: gpsOff = entry.asU32(little: little).map(Int.init)
            default: break
            }
        }
        if let exifOff, let exifIFD = Self.readSliceIFD(bytes, offset: exifOff, little: little, visited: &visited) {
            Self.applyExifIFDEntries(&meta, entries: exifIFD, little: little)
        }
        if let gpsOff, let gpsIFD = Self.readSliceIFD(bytes, offset: gpsOff, little: little, visited: &visited) {
            Self.applyGPSIFDEntries(&meta, entries: gpsIFD, little: little)
        }
    }

    private static func readSliceIFD(
        _ bytes: [UInt8],
        offset: Int,
        little: Bool,
        visited: inout Set<Int>
    ) -> [TIFFEntry]? {
        guard offset >= 0, offset + 2 <= bytes.count, visited.insert(offset).inserted else { return nil }
        let count = Int(little ? Self.leU16(bytes, offset) : Self.beU16(bytes, offset))
        guard count > 0, count <= FolderPhotoMetadataConstants.maxExifEntries else { return nil }
        let tableEnd = offset + 2 + count * 12
        guard tableEnd <= bytes.count else { return nil }

        var entries: [TIFFEntry] = []
        entries.reserveCapacity(count)
        for idx in 0..<count {
            let base = offset + 2 + idx * 12
            let tag = little ? Self.leU16(bytes, base) : Self.beU16(bytes, base)
            let kind = little ? Self.leU16(bytes, base + 2) : Self.beU16(bytes, base + 2)
            let cnt = little ? Self.leU32(bytes, base + 4) : Self.beU32(bytes, base + 4)
            guard let unit = Self.tiffTypeSize(kind) else { continue }
            let (byteLen, overflow) = Int(cnt).multipliedReportingOverflow(by: unit)
            guard !overflow, byteLen >= 0, byteLen <= FolderPhotoMetadataConstants.maxIFDValueBytes else { continue }
            let val: [UInt8]
            if byteLen <= 4 {
                val = Array(bytes[(base + 8)..<(base + 8 + byteLen)])
            } else {
                let valOff = Int(little ? Self.leU32(bytes, base + 8) : Self.beU32(bytes, base + 8))
                guard valOff >= 0, valOff + byteLen <= bytes.count else { continue }
                val = Array(bytes[valOff..<(valOff + byteLen)])
            }
            entries.append(TIFFEntry(tag: tag, kind: kind, count: cnt, value: val))
        }
        return entries
    }

    private static func applyExifIFDEntries(
        _ meta: inout ExtractedFolderPhotoMetadata,
        entries: [TIFFEntry],
        little: Bool
    ) {
        var dtOriginal: String?
        var offsetOriginal: String?
        var dtDigitized: String?
        var offsetDigitized: String?

        for entry in entries {
            switch entry.tag {
            case 36_867: dtOriginal = entry.asTrimmedString()
            case 36_881: offsetOriginal = entry.asTrimmedString()
            case 36_868: dtDigitized = entry.asTrimmedString()
            case 36_882: offsetDigitized = entry.asTrimmedString()
            case 37_510:
                if Self.isScreenshotUserComment(entry.value) {
                    meta.hasScreenshotMark = true
                }
            default: break
            }
        }

        if let orig = dtOriginal,
           let parsed = Self.parseEXIFTimestamp(orig, offset: offsetOriginal)
        {
            meta.captureTime = parsed
        } else if let dig = dtDigitized,
                  let parsed = Self.parseEXIFTimestamp(dig, offset: offsetDigitized)
        {
            meta.captureTime = parsed
        }
    }

    private static func applyGPSIFDEntries(
        _ meta: inout ExtractedFolderPhotoMetadata,
        entries: [TIFFEntry],
        little: Bool
    ) {
        var latRef: String?
        var latDMS: [(Double, Double)]?
        var lonRef: String?
        var lonDMS: [(Double, Double)]?
        var altRef: UInt8?
        var altRat: (Double, Double)?
        var hAccRat: (Double, Double)?

        for entry in entries {
            switch entry.tag {
            case 1: latRef = entry.asTrimmedString()?.uppercased()
            case 2: latDMS = entry.asRationals(little: little)
            case 3: lonRef = entry.asTrimmedString()?.uppercased()
            case 4: lonDMS = entry.asRationals(little: little)
            case 5: altRef = entry.value.first
            case 6: altRat = entry.asRationals(little: little)?.first
            case 31: hAccRat = entry.asRationals(little: little)?.first
            default: break
            }
        }

        guard let latDMS, latDMS.count >= 3, let lonDMS, lonDMS.count >= 3 else { return }
        var lat = (latDMS[0].0 / latDMS[0].1)
            + (latDMS[1].0 / latDMS[1].1) / 60.0
            + (latDMS[2].0 / latDMS[2].1) / 3600.0
        var lon = (lonDMS[0].0 / lonDMS[0].1)
            + (lonDMS[1].0 / lonDMS[1].1) / 60.0
            + (lonDMS[2].0 / lonDMS[2].1) / 3600.0

        if latRef == "S" { lat = -abs(lat) } else if latRef == "N" { lat = abs(lat) }
        if lonRef == "W" { lon = -abs(lon) } else if lonRef == "E" { lon = abs(lon) }

        guard lat.isFinite, lon.isFinite, (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon) else {
            return
        }

        var altitude: Double?
        if let altRat {
            var v = altRat.0 / altRat.1
            if altRef == 1 { v = -abs(v) }
            if v.isFinite { altitude = v }
        }
        var accuracy: Double?
        if let hAccRat {
            let v = hAccRat.0 / hAccRat.1
            if v.isFinite && v >= 0 { accuracy = v }
        }
        meta.location = PhotoCandidateLocation(
            latitude: lat,
            longitude: lon,
            altitude: altitude,
            horizontalAccuracyM: accuracy
        )
    }

    private static func isScreenshotUserComment(_ raw: [UInt8]) -> Bool {
        var slice = raw
        if slice.count >= 8 {
            let head = Array(slice[0..<8])
            if head == [0x41, 0x53, 0x43, 0x49, 0x49, 0x00, 0x00, 0x00] { // ASCII\0\0\0
                slice = Array(slice.dropFirst(8))
            } else if head == [0x55, 0x4E, 0x49, 0x43, 0x4F, 0x44, 0x45, 0x00] { // UNICODE\0
                let rest = Array(slice.dropFirst(8))
                if let text = String(bytes: rest, encoding: .utf16BigEndian)
                    ?? String(bytes: rest, encoding: .utf16LittleEndian)
                {
                    let cleaned = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
                    return cleaned.caseInsensitiveCompare("screenshot") == .orderedSame
                }
                return false
            }
        }
        if let nul = slice.firstIndex(of: 0) { slice = Array(slice[..<nul]) }
        let text = String(decoding: slice, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.caseInsensitiveCompare("screenshot") == .orderedSame
    }

    // MARK: - Strict EXIF & XMP Timestamp Parsing

    /// Parses EXIF `"YYYY:MM:DD HH:MM:SS"` with optional `"±HH:MM"` / `"Z"` offset.
    /// Rejects invalid calendar dates (e.g. `2026:02:30` or `0000:00:00`) and never guesses host TZ.
    public static func parseEXIFTimestamp(_ raw: String, offset: String?) -> PhotoCaptureTimeEvidence? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let utf8 = Array(trimmed.utf8)
        guard utf8.count >= 19,
              (utf8[4] == 0x3A || utf8[4] == 0x2D),
              (utf8[7] == 0x3A || utf8[7] == 0x2D),
              (utf8[10] == 0x20 || utf8[10] == 0x54),
              utf8[13] == 0x3A,
              utf8[16] == 0x3A
        else { return nil }

        guard let year = Self.parseDigits(utf8, 0, 4),
              let month = Self.parseDigits(utf8, 5, 2),
              let day = Self.parseDigits(utf8, 8, 2),
              let hour = Self.parseDigits(utf8, 11, 2),
              let minute = Self.parseDigits(utf8, 14, 2),
              let second = Self.parseDigits(utf8, 17, 2),
              Self.isValidCalendarDate(year: year, month: month, day: day),
              (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second)
        else { return nil }

        if let offsetStr = offset?.trimmingCharacters(in: .whitespacesAndNewlines),
           let offsetSec = Self.parseOffsetSeconds(offsetStr)
        {
            let instant = Self.utcInstantRFC3339(
                year: year, month: month, day: day,
                hour: hour, minute: minute, second: second,
                offsetSeconds: offsetSec
            )
            return .exactInstant(
                instant: instant,
                recordedOffsetSeconds: offsetSec,
                precision: .second,
                provenance: .embeddedExif
            )
        }
        let local = String(format: "%04d-%02d-%02dT%02d:%02d:%02d", year, month, day, hour, minute, second)
        return .localWallTime(local: local, precision: .second, provenance: .embeddedExif)
    }

    private static func parseXMPTimestamp(
        _ raw: String,
        provenance: PhotoCaptureTimeProvenance
    ) -> PhotoCaptureTimeEvidence? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let utf8 = Array(s.utf8)
        // YYYY-MM-DD
        guard utf8.count >= 10, utf8[4] == 0x2D, utf8[7] == 0x2D,
              let year = Self.parseDigits(utf8, 0, 4),
              let month = Self.parseDigits(utf8, 5, 2),
              let day = Self.parseDigits(utf8, 8, 2),
              Self.isValidCalendarDate(year: year, month: month, day: day)
        else { return nil }

        if utf8.count == 10 {
            return .localWallTime(
                local: String(format: "%04d-%02d-%02d", year, month, day),
                precision: .day,
                provenance: provenance
            )
        }
        guard utf8.count >= 16, (utf8[10] == 0x54 || utf8[10] == 0x20), utf8[13] == 0x3A,
              let hour = Self.parseDigits(utf8, 11, 2),
              let minute = Self.parseDigits(utf8, 14, 2),
              (0...23).contains(hour), (0...59).contains(minute)
        else { return nil }

        var idx = 16
        var second = 0
        var precision: PhotoCaptureTimePrecision = .minute
        if idx + 3 <= utf8.count, utf8[idx] == 0x3A,
           let sec = Self.parseDigits(utf8, idx + 1, 2),
           (0...59).contains(sec)
        {
            second = sec
            precision = .second
            idx += 3
        }
        if idx < utf8.count, utf8[idx] == 0x2E { // fractional seconds
            idx += 1
            while idx < utf8.count, (0x30...0x39).contains(utf8[idx]) { idx += 1 }
        }
        if idx < utf8.count {
            let suffix = String(decoding: utf8[idx...], as: UTF8.self)
            guard let offsetSec = Self.parseOffsetSeconds(suffix) else { return nil }
            let instant = Self.utcInstantRFC3339(
                year: year, month: month, day: day,
                hour: hour, minute: minute, second: second,
                offsetSeconds: offsetSec
            )
            return .exactInstant(
                instant: instant,
                recordedOffsetSeconds: offsetSec,
                precision: precision,
                provenance: provenance
            )
        }
        let local = precision == .second
            ? String(format: "%04d-%02d-%02dT%02d:%02d:%02d", year, month, day, hour, minute, second)
            : String(format: "%04d-%02d-%02dT%02d:%02d", year, month, day, hour, minute)
        return .localWallTime(local: local, precision: precision, provenance: provenance)
    }

    private static func parseOffsetSeconds(_ raw: String) -> Int? {
        if raw == "Z" || raw == "z" { return 0 }
        let utf8 = Array(raw.utf8)
        guard utf8.count == 6,
              (utf8[0] == 0x2B || utf8[0] == 0x2D),
              utf8[3] == 0x3A,
              let hh = Self.parseDigits(utf8, 1, 2),
              let mm = Self.parseDigits(utf8, 4, 2),
              (0...14).contains(hh), (0...59).contains(mm)
        else { return nil }
        let total = hh * 3_600 + mm * 60
        guard total <= 14 * 3_600 else { return nil }
        return utf8[0] == 0x2D ? -total : total
    }

    private static func utcInstantRFC3339(
        year: Int, month: Int, day: Int,
        hour: Int, minute: Int, second: Int,
        offsetSeconds: Int
    ) -> String {
        let days = FolderPhotoMetadataConstants.daysFromCivil(year: year, month: month, day: day)
        let localSec = days * 86_400 + Int64(hour * 3_600 + minute * 60 + second)
        let utcSec = localSec - Int64(offsetSeconds)
        return FolderPhotoMetadataConstants.formatEpochMillisecondsRFC3339(utcSec * 1_000)
    }

    private static func isValidCalendarDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1900...2100).contains(year), (1...12).contains(month), day >= 1 else { return false }
        let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
        let maxDay: Int
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: maxDay = 31
        case 4, 6, 9, 11: maxDay = 30
        case 2: maxDay = isLeap ? 29 : 28
        default: return false
        }
        return day <= maxDay
    }

    private static func parseDigits(_ bytes: [UInt8], _ start: Int, _ len: Int) -> Int? {
        guard start >= 0, start + len <= bytes.count else { return nil }
        var val = 0
        for i in start..<(start + len) {
            let b = bytes[i]
            guard (0x30...0x39).contains(b) else { return nil }
            val = val * 10 + Int(b - 0x30)
        }
        return val
    }

    // MARK: - Embedded & Sidecar XMP Parser

    private struct ParsedXMP {
        var rating: Double?
        var label: String?
        var caption: String?
        var keywords: [String] = []
        var captureTime: PhotoCaptureTimeEvidence = .missing
        var userCommentScreenshot: Bool = false
    }

    private static func applyEmbeddedXMP(_ meta: inout ExtractedFolderPhotoMetadata, bytes: [UInt8]) {
        let parsed = Self.parseXMP(Data(bytes), captureProvenance: .embeddedXmp)
        if let rating = parsed.rating, rating.isFinite {
            meta.rating = PhotoRatedValue(value: rating, provenance: .embeddedXmp)
        }
        if let label = parsed.label {
            meta.label = PhotoTextFieldWithProvenance(value: label, provenance: .embeddedXmp)
        }
        if let caption = parsed.caption {
            meta.caption = PhotoTextFieldWithProvenance(value: caption, provenance: .embeddedXmp)
        }
        if !parsed.keywords.isEmpty {
            meta.keywords = parsed.keywords.map {
                PhotoTextFieldWithProvenance(value: $0, provenance: .embeddedXmp)
            }
        }
        if case .missing = meta.captureTime, parsed.captureTime != .missing {
            meta.captureTime = parsed.captureTime
        }
        if parsed.userCommentScreenshot && meta.cameraMake == nil && meta.cameraModel == nil {
            meta.hasScreenshotMark = true
        }
    }

    private static func parseXMP(_ data: Data, captureProvenance: PhotoCaptureTimeProvenance) -> ParsedXMP {
        var out = ParsedXMP()
        let xml = String(decoding: data, as: UTF8.self)
        guard !xml.isEmpty else { return out }

        if let ratingStr = Self.extractXMLValue(xml, tag: "xmp:Rating") ?? Self.extractXMLAttr(xml, attr: "xmp:Rating"),
           let num = Double(ratingStr.trimmingCharacters(in: .whitespacesAndNewlines)),
           num.isFinite
        {
            out.rating = num
        }
        if let labelStr = Self.extractXMLValue(xml, tag: "xmp:Label") ?? Self.extractXMLAttr(xml, attr: "xmp:Label") {
            let trimmed = Self.unescapeXML(labelStr).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { out.label = trimmed }
        }
        if let descBlock = Self.extractXMLBlock(xml, tag: "dc:description") {
            let items = Self.extractRDFLiItems(descBlock)
            if let first = items.first, !first.isEmpty {
                out.caption = first
            }
        } else if let cap = Self.extractXMLAttr(xml, attr: "dc:description") {
            let trimmed = Self.unescapeXML(cap).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { out.caption = trimmed }
        }
        if let subjBlock = Self.extractXMLBlock(xml, tag: "dc:subject") {
            out.keywords = Self.extractRDFLiItems(subjBlock)
        }
        let dateCandidates = [
            Self.extractXMLValue(xml, tag: "exif:DateTimeOriginal") ?? Self.extractXMLAttr(xml, attr: "exif:DateTimeOriginal"),
            Self.extractXMLValue(xml, tag: "photoshop:DateCreated") ?? Self.extractXMLAttr(xml, attr: "photoshop:DateCreated"),
            Self.extractXMLValue(xml, tag: "xmp:CreateDate") ?? Self.extractXMLAttr(xml, attr: "xmp:CreateDate"),
        ]
        for cand in dateCandidates.compactMap({ $0 }) {
            if let ts = Self.parseXMPTimestamp(Self.unescapeXML(cand), provenance: captureProvenance) {
                out.captureTime = ts
                break
            }
        }
        if let ucBlock = Self.extractXMLBlock(xml, tag: "exif:UserComment") {
            let items = Self.extractRDFLiItems(ucBlock)
            if items.contains(where: { $0.caseInsensitiveCompare("screenshot") == .orderedSame }) {
                out.userCommentScreenshot = true
            }
        } else if let uc = Self.extractXMLAttr(xml, attr: "exif:UserComment"),
                  Self.unescapeXML(uc).trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("screenshot") == .orderedSame
        {
            out.userCommentScreenshot = true
        }
        return out
    }

    private static func extractXMLAttr(_ xml: String, attr: String) -> String? {
        for quote in ["\"", "'"] {
            let needle = "\(attr)=\(quote)"
            guard let start = xml.range(of: needle)?.upperBound else { continue }
            guard let end = xml[start...].range(of: quote)?.lowerBound else { continue }
            return String(xml[start..<end])
        }
        return nil
    }

    private static func extractXMLBlock(_ xml: String, tag: String) -> String? {
        let openPrefix = "<\(tag)"
        let closeTag = "</\(tag)>"
        guard let openRange = xml.range(of: openPrefix) else { return nil }
        guard let gt = xml[openRange.upperBound...].firstIndex(of: ">") else { return nil }
        let contentStart = xml.index(after: gt)
        guard let closeRange = xml[contentStart...].range(of: closeTag) else { return nil }
        return String(xml[contentStart..<closeRange.lowerBound])
    }

    private static func extractXMLValue(_ xml: String, tag: String) -> String? {
        guard let block = Self.extractXMLBlock(xml, tag: tag) else { return nil }
        if block.contains("<") { return nil }
        return block
    }

    private static func extractRDFLiItems(_ block: String) -> [String] {
        var out: [String] = []
        var cursor = block.startIndex
        while let openRange = block[cursor...].range(of: "<rdf:li") {
            guard let gt = block[openRange.upperBound...].firstIndex(of: ">") else { break }
            let start = block.index(after: gt)
            guard let closeRange = block[start...].range(of: "</rdf:li>") else { break }
            let item = Self.unescapeXML(String(block[start..<closeRange.lowerBound]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !item.isEmpty { out.append(item) }
            cursor = closeRange.upperBound
        }
        return out
    }

    private static func unescapeXML(_ raw: String) -> String {
        // Single-pass entity decoder so `&amp;#65;` decodes to literal `&#65;` without double-unescaping.
        var result = ""
        result.reserveCapacity(raw.count)
        var i = raw.startIndex
        while i < raw.endIndex {
            if raw[i] == "&", let semi = raw[i...].firstIndex(of: ";") {
                let entity = raw[raw.index(after: i)..<semi]
                switch entity {
                case "lt":
                    result.append("<")
                    i = raw.index(after: semi)
                    continue
                case "gt":
                    result.append(">")
                    i = raw.index(after: semi)
                    continue
                case "quot":
                    result.append("\"")
                    i = raw.index(after: semi)
                    continue
                case "apos":
                    result.append("'")
                    i = raw.index(after: semi)
                    continue
                case "amp":
                    result.append("&")
                    i = raw.index(after: semi)
                    continue
                default:
                    if entity.hasPrefix("#") {
                        let token = entity.dropFirst()
                        let scalarVal: UInt32?
                        if token.hasPrefix("x") || token.hasPrefix("X") {
                            scalarVal = UInt32(token.dropFirst(), radix: 16)
                        } else {
                            scalarVal = UInt32(token, radix: 10)
                        }
                        if let val = scalarVal, let scalar = UnicodeScalar(val) {
                            result.append(Character(scalar))
                            i = raw.index(after: semi)
                            continue
                        }
                    }
                }
            }
            result.append(raw[i])
            i = raw.index(after: i)
        }
        return result
    }

    // MARK: - Byte & Path Helpers

    private static func orientDimensions(_ w: UInt32, _ h: UInt32, orientation: UInt16?) -> (UInt32, UInt32) {
        if let o = orientation, (5...8).contains(o) {
            return (h, w)
        }
        return (w, h)
    }

    private static func splitDirAndName(_ path: String) -> (String, String) {
        if let idx = path.lastIndex(of: "/") {
            return (String(path[..<idx]), String(path[path.index(after: idx)...]))
        }
        return ("", path)
    }

    private static func splitStemAndExt(_ name: String) -> (String, String)? {
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return nil }
        let stem = String(name[..<dot])
        let ext = String(name[name.index(after: dot)...]).lowercased()
        guard !stem.isEmpty, !ext.isEmpty else { return nil }
        return (stem, ext)
    }

    private static func checkedAdd(_ a: UInt64, _ b: UInt64) -> UInt64? {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? nil : sum
    }

    private static func beU16(_ b: [UInt8], _ i: Int) -> UInt16 {
        (UInt16(b[i]) << 8) | UInt16(b[i + 1])
    }

    private static func leU16(_ b: [UInt8], _ i: Int) -> UInt16 {
        UInt16(b[i]) | (UInt16(b[i + 1]) << 8)
    }

    private static func beU32(_ b: [UInt8], _ i: Int) -> UInt32 {
        (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
    }

    private static func leU32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }

    private static func beU64(_ b: [UInt8], _ i: Int) -> UInt64 {
        (UInt64(Self.beU32(b, i)) << 32) | UInt64(Self.beU32(b, i + 4))
    }

    private static func readBEVar(_ bytes: [UInt8], pos: inout Int, width: Int) -> UInt64? {
        if width == 0 { return 0 }
        guard pos + width <= bytes.count else { return nil }
        var v: UInt64 = 0
        for i in pos..<(pos + width) {
            v = (v << 8) | UInt64(bytes[i])
        }
        pos += width
        return v
    }

    private static func containsSubsequence(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        let limit = haystack.count - needle.count
        for i in 0...limit {
            if haystack[i..<(i + needle.count)].elementsEqual(needle) {
                return true
            }
        }
        return false
    }
}

/// Errors produced by `FolderPhotoPreviewEncoder`.
public nonisolated enum FolderPhotoPreviewError: Error, Equatable, Sendable {
    case unsupportedOrInvalidImage
    case exceedsMaxBytes
}

/// Shared `ImageIO` + `PhotosImageEncoder` preview generator for watched-folder photo selection.
///
/// Uses subsampled `CGImageSourceCreateThumbnailAtIndex` on the primary image index with
/// `kCGImageSourceCreateThumbnailFromImageAlways: true` (never returning stale embedded EXIF
/// thumbnails) and `kCGImageSourceCreateThumbnailWithTransform: true` (single upright transform),
/// clamps `maxPixelSize` to prevent upscaling small images, and encodes a raster-only JPEG with
/// quality step-down to satisfy `maxBytes`.
public nonisolated enum FolderPhotoPreviewEncoder {
    private static let qualityLadder: [CGFloat] = [0.85, 0.75, 0.65, 0.50, 0.35]

    public static func encodePreview512(
        data: Data,
        maxEdge: Int = PhotoCollectionContract.preview512MaxEdge,
        maxBytes: UInt64 = PhotoCollectionContract.preview512MaxBytes
    ) -> Result<Data, FolderPhotoPreviewError> {
        guard maxEdge > 0, maxBytes > 0, data.count >= 12 else {
            return .failure(.unsupportedOrInvalidImage)
        }
        let leading = [UInt8](data.prefix(12))
        guard FolderPhotoMetadataConstants.detectFormat(leadingBytes: leading) != nil else {
            return .failure(.unsupportedOrInvalidImage)
        }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return .failure(.unsupportedOrInvalidImage)
        }
        return Self.encodeFromSource(source, maxEdge: maxEdge, maxBytes: maxBytes)
    }

    public static func encodePreview512(
        fileURL: URL,
        maxEdge: Int = PhotoCollectionContract.preview512MaxEdge,
        maxBytes: UInt64 = PhotoCollectionContract.preview512MaxBytes
    ) -> Result<Data, FolderPhotoPreviewError> {
        guard maxEdge > 0, maxBytes > 0 else {
            return .failure(.unsupportedOrInvalidImage)
        }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            return .failure(.unsupportedOrInvalidImage)
        }
        let head = (try? handle.read(upToCount: 12)) ?? Data()
        try? handle.close()
        guard head.count >= 12,
              FolderPhotoMetadataConstants.detectFormat(leadingBytes: [UInt8](head)) != nil
        else {
            return .failure(.unsupportedOrInvalidImage)
        }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, sourceOptions as CFDictionary) else {
            return .failure(.unsupportedOrInvalidImage)
        }
        return Self.encodeFromSource(source, maxEdge: maxEdge, maxBytes: maxBytes)
    }

    private static func encodeFromSource(
        _ source: CGImageSource,
        maxEdge: Int,
        maxBytes: UInt64
    ) -> Result<Data, FolderPhotoPreviewError> {
        guard CGImageSourceGetCount(source) > 0 else {
            return .failure(.unsupportedOrInvalidImage)
        }
        let primaryIndex = CGImageSourceGetPrimaryImageIndex(source)
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, primaryIndex, nil) as? [CFString: Any],
              let pixelW = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let pixelH = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              pixelW > 0, pixelH > 0
        else {
            return .failure(.unsupportedOrInvalidImage)
        }

        // Clamp target edge to the source's own long edge so small images are never upscaled.
        let targetMaxEdge = max(1, min(maxEdge, max(pixelW, pixelH)))
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxEdge,
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let uprightCG = CGImageSourceCreateThumbnailAtIndex(source, primaryIndex, thumbOptions as CFDictionary) else {
            return .failure(.unsupportedOrInvalidImage)
        }

        for quality in Self.qualityLadder {
            if let jpeg = PhotosImageEncoder.encodeUprightRasterJPEG(
                cgImage: uprightCG,
                orientation: .up,
                maxEdge: targetMaxEdge,
                quality: quality
            ),
               UInt64(jpeg.count) <= maxBytes,
               PhotosImageEncoder.isRasterOnlyJPEG(jpeg)
            {
                return .success(jpeg)
            }
        }
        return .failure(.exceedsMaxBytes)
    }
}
