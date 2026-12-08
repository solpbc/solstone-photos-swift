// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Validation error returned by shared folder-photo contract `.validate()` helpers.
public nonisolated struct PhotoContractError: Error, Equatable, CustomStringConvertible, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { self.message }
}

/// Platform-agnostic HTTP route descriptor built by `FolderPhotoWire`.
/// Native adapters supply host/port, auth, loopback headers, `URLSession`, and timeouts.
public nonisolated struct FolderPhotoWireRequest: Equatable, Sendable {
    public let method: String
    public let path: String
    public let body: Data?
    public let contentType: String?
    public let headers: [String: String]

    public init(
        method: String,
        path: String,
        body: Data? = nil,
        contentType: String? = nil,
        headers: [String: String] = [FolderPhotoWire.headerName: FolderPhotoWire.headerValue]
    ) {
        self.method = method
        self.path = path
        self.body = body
        self.contentType = contentType
        self.headers = headers
    }
}

/// Wire constants, route paths, validators, request builders, and journal deep-link helpers shared by Apple folder adapters.
public nonisolated enum FolderPhotoWire {
    public static let capability = PhotoCollectionContract.folderPhotosCapability
    public static let capabilityV2 = PhotoCollectionContract.folderPhotosV2Capability
    public static let headerName = PhotoCollectionContract.folderPhotosHeaderName
    public static let headerValue = PhotoCollectionContract.folderPhotosHeaderValue

    /// Single shared capability predicate for Apple folder clients (`folder_photos_v2` or legacy `folder_photos`).
    public static func supportsCapability<S: Sequence>(_ capabilities: S) -> Bool where S.Element == String {
        PhotoCollectionContract.supportsFolderPhotos(capabilities: capabilities)
    }
    public static let photosIngestSource = "photos"
    public static let previewSubmittedFilename = "library_photo.jpg"
    public static let originalAcceptedExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]
    public static let maxScanBatchItems = 5_000
    public static let defaultChangesChunkItems = 1_000
    public static let minWantedLimit = 1
    public static let maxWantedLimit = 50
    public static let maxCollectionSlugBytes = 64
    public static let metadataAckKind = "metadata_activity"
    public static let pixelReceiptAckKind = "pixel_receipt"
    public static let metaPhotoVersion = 1

    public static let scanStartPath = "/app/devices/ingest/folder/photos/scan/start"
    public static let scanBatchPath = "/app/devices/ingest/folder/photos/scan/batch"
    public static let scanFinishPath = "/app/devices/ingest/folder/photos/scan/finish"
    public static let scanChangesPath = "/app/devices/ingest/folder/photos/scan/changes"
    public static let statusPath = "/app/devices/ingest/folder/photos/status"
    public static let configurePath = "/app/devices/ingest/folder/photos/configure"
    public static let wantedPath = "/app/devices/ingest/folder/photos/wanted"
    public static let nonCopyPath = "/app/devices/ingest/folder/photos/non-copy"
    public static let ingestPath = "/app/devices/ingest"
    public static let sourcesFallbackPath = "/app/sources/"

    /// Canonical `POST /app/devices/ingest/folder/photos/scan/start` request.
    public static func scanStartRequest(_ payload: FolderPhotoScanStartRequest) throws -> FolderPhotoWireRequest {
        try Self.jsonPostRequest(path: Self.scanStartPath, payload: payload)
    }

    /// Canonical `POST /app/devices/ingest/folder/photos/scan/batch` request.
    public static func scanBatchRequest(_ payload: FolderPhotoScanBatchRequest) throws -> FolderPhotoWireRequest {
        try Self.jsonPostRequest(path: Self.scanBatchPath, payload: payload)
    }

    /// Canonical `POST /app/devices/ingest/folder/photos/scan/finish` request.
    public static func scanFinishRequest(_ payload: FolderPhotoScanFinishRequest) throws -> FolderPhotoWireRequest {
        try Self.jsonPostRequest(path: Self.scanFinishPath, payload: payload)
    }

    /// Canonical `POST /app/devices/ingest/folder/photos/scan/changes` request.
    public static func scanChangesRequest(_ payload: FolderPhotoScanChangesRequest) throws -> FolderPhotoWireRequest {
        try Self.jsonPostRequest(path: Self.scanChangesPath, payload: payload)
    }

    /// Canonical `POST /app/devices/ingest/folder/photos/configure` request.
    public static func configureRequest(_ payload: FolderPhotoConfigureRequest) throws -> FolderPhotoWireRequest {
        try Self.jsonPostRequest(path: Self.configurePath, payload: payload)
    }

    /// Canonical `POST /app/devices/ingest/folder/photos/non-copy` request.
    public static func nonCopyRequest(_ payload: PhotoNonCopyReport) throws -> FolderPhotoWireRequest {
        try Self.jsonPostRequest(path: Self.nonCopyPath, payload: payload)
    }

    /// Canonical `POST /app/devices/ingest/folder/photos/status` request for one watched folder.
    public static func statusRequest(folderID: String) throws -> FolderPhotoWireRequest {
        try Self.statusRequest(FolderPhotoStatusRequest(folderID: folderID))
    }

    /// Canonical `POST /app/devices/ingest/folder/photos/status` request carrying a status update body.
    public static func statusRequest(_ payload: FolderPhotoStatusRequest) throws -> FolderPhotoWireRequest {
        try Self.jsonPostRequest(path: Self.statusPath, payload: payload)
    }

    /// Canonical `GET /app/devices/ingest/folder/photos/wanted?folder_id=...&limit=...` request.
    /// Clamps `limit` to `1...50` and RFC 3986 percent-encodes `folderID`.
    public static func wantedRequest(folderID: String, limit: Int) -> FolderPhotoWireRequest {
        let clampedLimit = max(Self.minWantedLimit, min(limit, Self.maxWantedLimit))
        let encodedID = Self.percentEncodeQueryValue(folderID)
        return FolderPhotoWireRequest(
            method: "GET",
            path: "\(Self.wantedPath)?folder_id=\(encodedID)&limit=\(clampedLimit)"
        )
    }

    private static func jsonPostRequest<Payload: Encodable>(
        path: String,
        payload: Payload
    ) throws -> FolderPhotoWireRequest {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let body = try encoder.encode(payload)
        return FolderPhotoWireRequest(
            method: "POST",
            path: path,
            body: body,
            contentType: "application/json"
        )
    }

    /// Whether `value` is 64 lowercase hexadecimal characters (SHA-256).
    public static func isSHA256Hex(_ value: String) -> Bool {
        let utf8 = Array(value.utf8)
        guard utf8.count == 64 else { return false }
        return utf8.allSatisfy { b in
            (0x30...0x39).contains(b) || (0x61...0x66).contains(b)
        }
    }

    /// Whether `slug` is a valid non-empty lowercase identifier (`[a-z0-9][a-z0-9_-]{0,63}`).
    public static func isValidCollectionSlug(_ slug: String) -> Bool {
        let utf8 = Array(slug.utf8)
        guard !utf8.isEmpty, utf8.count <= Self.maxCollectionSlugBytes else { return false }
        let first = utf8[0]
        guard (0x61...0x7A).contains(first) || (0x30...0x39).contains(first) else { return false }
        return utf8.allSatisfy { b in
            (0x61...0x7A).contains(b) || (0x30...0x39).contains(b) || b == 0x2D || b == 0x5F
        }
    }

    /// Whether `folderID` is a valid watched-folder slug (`[a-z0-9][a-z0-9_-]{0,63}`).
    public static func isValidFolderID(_ folderID: String) -> Bool {
        Self.isValidCollectionSlug(folderID)
    }

    /// Build the submitted multipart filename (`photo_original.<ext>`) for a requested original
    /// upload. Returns `nil` when `extension` is outside the journal's natively decodable
    /// original formats (`jpg|jpeg|png|webp|gif`), signaling `unsupported_original`.
    public static func originalSubmittedFilename(extension rawExt: String) -> String? {
        var norm = rawExt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while norm.hasPrefix(".") { norm.removeFirst() }
        guard Self.originalAcceptedExtensions.contains(norm) else { return nil }
        return "photo_original.\(norm)"
    }

    /// Canonical MIME type for a `source = "photos"` multipart part filename.
    /// Never falls back to an audio/video MIME type.
    public static func mimeType(forSubmittedFilename filename: String) -> String {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        default: return "application/octet-stream"
        }
    }

    /// Build the scoped journal folder-detail destination components (`path` + optional `query`).
    /// Falls back to `("/app/sources/", nil)` when `deviceCID` is absent or `folderID` is invalid.
    /// `openHistory: true` adds `action=history` to focus the journal's estimate review without
    /// committing any history range.
    public static func journalFolderDetailDestination(
        folderID: String,
        deviceCID: String?,
        openHistory: Bool = false
    ) -> (path: String, query: String?) {
        let trimmedCID = deviceCID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard Self.isValidFolderID(folderID), !trimmedCID.isEmpty else {
            return (Self.sourcesFallbackPath, nil)
        }
        let encodedID = Self.percentEncodePathSegment(folderID)
        let encodedCID = Self.percentEncodeQueryValue(trimmedCID)
        let query = openHistory ? "device_cid=\(encodedCID)&action=history" : "device_cid=\(encodedCID)"
        return ("/app/sources/folders/\(encodedID)", query)
    }

    /// Combined relative journal href string for WebView/in-app journal handoff.
    public static func journalFolderDetailPath(
        folderID: String,
        deviceCID: String?,
        openHistory: Bool = false
    ) -> String {
        let dest = Self.journalFolderDetailDestination(
            folderID: folderID,
            deviceCID: deviceCID,
            openHistory: openHistory
        )
        if let query = dest.query, !query.isEmpty {
            return "\(dest.path)?\(query)"
        }
        return dest.path
    }

    /// Suggests a setup-time interpretation from the folder name alone (without reading files).
    /// Always remains an editable owner choice; defaults to `.mixed`.
    public static func suggestedInterpretation(forFolderName name: String) -> FolderPhotoInterpretation {
        let norm = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        let personalNames: Set<String> = [
            "photos", "photo", "pictures", "picture", "camera", "camera roll",
            "camera uploads", "dcim", "my photos", "family photos", "photo library"
        ]
        return personalNames.contains(norm) ? .personalPhotoCollection : .mixed
    }

    private static let pathSegmentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    private static let queryValueAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func percentEncodePathSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? value
    }

    private static func percentEncodeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? value
    }
}

public nonisolated extension PhotoCollectionRef {
    /// Returns the runtime `device_cid` when this reference identifies a watched folder.
    var folderDeviceCID: String? {
        if case .folder(let deviceCID, _) = self {
            let trimmed = deviceCID.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    /// Returns the `folder_id` when this reference identifies a watched folder.
    var folderID: String? {
        if case .folder(_, let folderID) = self {
            return folderID
        }
        return nil
    }

    /// Validate identifier invariants matching the journal's collection contract.
    func validate() throws {
        switch self {
        case .library(let collectionID, let provider):
            guard FolderPhotoWire.isValidCollectionSlug(collectionID) else {
                throw PhotoContractError("invalid library collection_id: \(collectionID)")
            }
            guard FolderPhotoWire.isValidCollectionSlug(provider) else {
                throw PhotoContractError("invalid library provider: \(provider)")
            }
        case .folder(let deviceCID, let folderID):
            guard !deviceCID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PhotoContractError("device_cid must not be empty")
            }
            guard FolderPhotoWire.isValidFolderID(folderID) else {
                throw PhotoContractError("invalid folder_id: \(folderID)")
            }
        }
    }
}

/// Owner-confirmed interpretation of a watched photo folder.
public nonisolated enum FolderPhotoInterpretation: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case mixed = "mixed"
    case personalPhotoCollection = "personal_photo_collection"
}

/// Requested pixel delivery mode on a leased wanted item or upload envelope.
public nonisolated enum PhotoDeliveryMode: String, Codable, Equatable, Hashable, Sendable {
    case preview512 = "preview_512"
    case original = "original"
}

/// Optional folder origin signal supplied by a device adapter.
public nonisolated enum PhotoOriginSignal: String, Codable, Equatable, Hashable, Sendable {
    case none = "none"
    case trustedCameraFolder = "trusted_camera_folder"
}

/// Precision of a recorded capture timestamp.
public nonisolated enum PhotoCaptureTimePrecision: String, Codable, Equatable, Hashable, Sendable {
    case second = "second"
    case minute = "minute"
    case day = "day"
}

/// Where a candidate's capture timestamp originated.
public nonisolated enum PhotoCaptureTimeProvenance: String, Codable, Equatable, Hashable, Sendable {
    case embeddedExif = "embedded_exif"
    case embeddedXmp = "embedded_xmp"
    case sidecar = "sidecar"
    case containerMetadata = "container_metadata"
    case libraryCatalog = "library_catalog"
}

/// Capture-time evidence submitted for a watched-folder photo candidate.
/// Filesystem modification time (`mtime`) is never substituted here.
public nonisolated enum PhotoCaptureTimeEvidence: Codable, Equatable, Hashable, Sendable {
    case exactInstant(
        instant: String,
        recordedOffsetSeconds: Int? = nil,
        precision: PhotoCaptureTimePrecision = .second,
        provenance: PhotoCaptureTimeProvenance
    )
    case localWallTime(
        local: String,
        precision: PhotoCaptureTimePrecision = .second,
        provenance: PhotoCaptureTimeProvenance
    )
    case missing

    private enum CodingKeys: String, CodingKey {
        case kind
        case instant
        case recordedOffsetSeconds = "recorded_offset_seconds"
        case local
        case precision
        case provenance
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "exact_instant":
            self = .exactInstant(
                instant: try c.decode(String.self, forKey: .instant),
                recordedOffsetSeconds: try c.decodeIfPresent(Int.self, forKey: .recordedOffsetSeconds),
                precision: try c.decodeIfPresent(PhotoCaptureTimePrecision.self, forKey: .precision) ?? .second,
                provenance: try c.decode(PhotoCaptureTimeProvenance.self, forKey: .provenance)
            )
        case "local_wall_time":
            self = .localWallTime(
                local: try c.decode(String.self, forKey: .local),
                precision: try c.decodeIfPresent(PhotoCaptureTimePrecision.self, forKey: .precision) ?? .second,
                provenance: try c.decode(PhotoCaptureTimeProvenance.self, forKey: .provenance)
            )
        case "missing":
            self = .missing
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: c,
                debugDescription: "Unknown capture_time kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .exactInstant(let instant, let offset, let precision, let provenance):
            try c.encode("exact_instant", forKey: .kind)
            try c.encode(instant, forKey: .instant)
            try c.encodeIfPresent(offset, forKey: .recordedOffsetSeconds)
            try c.encode(precision, forKey: .precision)
            try c.encode(provenance, forKey: .provenance)
        case .localWallTime(let local, let precision, let provenance):
            try c.encode("local_wall_time", forKey: .kind)
            try c.encode(local, forKey: .local)
            try c.encode(precision, forKey: .precision)
            try c.encode(provenance, forKey: .provenance)
        case .missing:
            try c.encode("missing", forKey: .kind)
        }
    }
}

/// Provenance of an individual metadata field (rating, caption, keyword, label).
public nonisolated enum PhotoMetadataProvenance: String, Codable, Equatable, Hashable, Sendable {
    case embeddedExif = "embedded_exif"
    case embeddedXmp = "embedded_xmp"
    case sidecarXmp = "sidecar_xmp"
    case filesystemMetadata = "filesystem_metadata"
    case libraryCatalog = "library_catalog"
}

/// Text metadata item carrying explicit provenance.
public nonisolated struct PhotoTextFieldWithProvenance: Codable, Equatable, Hashable, Sendable {
    public let value: String
    public let provenance: PhotoMetadataProvenance

    public init(value: String, provenance: PhotoMetadataProvenance) {
        self.value = value
        self.provenance = provenance
    }
}

/// Numeric XMP/library rating carrying explicit provenance.
public nonisolated struct PhotoRatedValue: Codable, Equatable, Hashable, Sendable {
    public let value: Double
    public let provenance: PhotoMetadataProvenance

    public init(value: Double, provenance: PhotoMetadataProvenance) {
        self.value = value
        self.provenance = provenance
    }
}

/// Sidecar pairing state for a watched-folder photo candidate.
public nonisolated enum PhotoSidecarPairingState: String, Codable, Equatable, Hashable, Sendable {
    case none = "none"
    case unique = "unique"
    case ambiguous = "ambiguous"
}

/// Local pixel availability of a folder or library candidate at scan time.
public nonisolated enum PhotoCloudAvailability: String, Codable, Equatable, Hashable, Sendable {
    case localAvailable = "local_available"
    case cloudOnly = "cloud_only"
    case offlineReferenced = "offline_referenced"
    case unavailable = "unavailable"
}

/// Optional GPS coordinates carried on a folder photo candidate.
public nonisolated struct PhotoCandidateLocation: Codable, Equatable, Hashable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let altitude: Double?
    public let horizontalAccuracyM: Double?

    public init(
        latitude: Double,
        longitude: Double,
        altitude: Double? = nil,
        horizontalAccuracyM: Double? = nil
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.horizontalAccuracyM = horizontalAccuracyM
    }

    enum CodingKeys: String, CodingKey {
        case latitude
        case longitude
        case altitude
        case horizontalAccuracyM = "horizontal_accuracy_m"
    }
}

/// Recognized third-party archive export hint (e.g. Google Takeout).
public nonisolated struct PhotoRecognizedExportHint: Codable, Equatable, Hashable, Sendable {
    public let kind: String
    public let marker: String?
    public let note: String?

    public init(kind: String, marker: String? = nil, note: String? = nil) {
        self.kind = kind
        self.marker = marker
        self.note = note
    }
}

/// Metadata-only photo candidate scanned from a watched folder (zero pixel bytes).
public nonisolated struct FolderPhotoCandidate: Codable, Equatable, Sendable {
    public var candidateID: String
    public var itemID: String
    public var relativePath: String
    public var mediaType: String
    public var originSignal: PhotoOriginSignal
    public var hidden: Bool
    public var screenshot: Bool
    public var edited: Bool
    public var favorite: Bool
    public var burstIdentifier: String?
    public var representsBurst: Bool
    public var burstSelection: UInt64?
    public var captureTime: PhotoCaptureTimeEvidence
    public var fileModifiedAt: String?
    public var location: PhotoCandidateLocation?
    public var rating: PhotoRatedValue?
    public var caption: PhotoTextFieldWithProvenance?
    public var keywords: [PhotoTextFieldWithProvenance]
    public var label: PhotoTextFieldWithProvenance?
    public var cameraMake: String?
    public var cameraModel: String?
    public var albumIDs: [String]
    public var sidecar: PhotoSidecarPairingState
    public var availability: PhotoCloudAvailability
    public var fileBytes: UInt64?
    public var width: UInt32?
    public var height: UInt32?
    public var revision: String?
    public var senderOriginalSHA256: String?

    public init(
        candidateID: String,
        itemID: String,
        relativePath: String,
        mediaType: String = "photo",
        originSignal: PhotoOriginSignal = .none,
        hidden: Bool = false,
        screenshot: Bool = false,
        edited: Bool = false,
        favorite: Bool = false,
        burstIdentifier: String? = nil,
        representsBurst: Bool = false,
        burstSelection: UInt64? = nil,
        captureTime: PhotoCaptureTimeEvidence = .missing,
        fileModifiedAt: String? = nil,
        location: PhotoCandidateLocation? = nil,
        rating: PhotoRatedValue? = nil,
        caption: PhotoTextFieldWithProvenance? = nil,
        keywords: [PhotoTextFieldWithProvenance] = [],
        label: PhotoTextFieldWithProvenance? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        albumIDs: [String] = [],
        sidecar: PhotoSidecarPairingState = .none,
        availability: PhotoCloudAvailability = .localAvailable,
        fileBytes: UInt64? = nil,
        width: UInt32? = nil,
        height: UInt32? = nil,
        revision: String? = nil,
        senderOriginalSHA256: String? = nil
    ) {
        self.candidateID = candidateID
        self.itemID = itemID
        self.relativePath = relativePath
        self.mediaType = mediaType
        self.originSignal = originSignal
        self.hidden = hidden
        self.screenshot = screenshot
        self.edited = edited
        self.favorite = favorite
        self.burstIdentifier = burstIdentifier
        self.representsBurst = representsBurst
        self.burstSelection = burstSelection
        self.captureTime = captureTime
        self.fileModifiedAt = fileModifiedAt
        self.location = location
        self.rating = rating
        self.caption = caption
        self.keywords = keywords
        self.label = label
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.albumIDs = albumIDs
        self.sidecar = sidecar
        self.availability = availability
        self.fileBytes = fileBytes
        self.width = width
        self.height = height
        self.revision = revision
        self.senderOriginalSHA256 = senderOriginalSHA256
    }

    enum CodingKeys: String, CodingKey {
        case candidateID = "candidate_id"
        case itemID = "item_id"
        case relativePath = "relative_path"
        case mediaType = "media_type"
        case originSignal = "origin_signal"
        case hidden
        case screenshot
        case edited
        case favorite
        case burstIdentifier = "burst_identifier"
        case representsBurst = "represents_burst"
        case burstSelection = "burst_selection"
        case captureTime = "capture_time"
        case fileModifiedAt = "file_modified_at"
        case location
        case rating
        case caption
        case keywords
        case label
        case cameraMake = "camera_make"
        case cameraModel = "camera_model"
        case albumIDs = "album_ids"
        case sidecar
        case availability
        case fileBytes = "file_bytes"
        case width
        case height
        case revision
        case senderOriginalSHA256 = "sender_original_sha256"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.candidateID = try c.decode(String.self, forKey: .candidateID)
        self.itemID = try c.decode(String.self, forKey: .itemID)
        self.relativePath = try c.decode(String.self, forKey: .relativePath)
        self.mediaType = try c.decodeIfPresent(String.self, forKey: .mediaType) ?? "photo"
        self.originSignal = try c.decodeIfPresent(PhotoOriginSignal.self, forKey: .originSignal) ?? .none
        self.hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        self.screenshot = try c.decodeIfPresent(Bool.self, forKey: .screenshot) ?? false
        self.edited = try c.decodeIfPresent(Bool.self, forKey: .edited) ?? false
        self.favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        self.burstIdentifier = try c.decodeIfPresent(String.self, forKey: .burstIdentifier)
        self.representsBurst = try c.decodeIfPresent(Bool.self, forKey: .representsBurst) ?? false
        self.burstSelection = try c.decodeIfPresent(UInt64.self, forKey: .burstSelection)
        self.captureTime = try c.decodeIfPresent(PhotoCaptureTimeEvidence.self, forKey: .captureTime) ?? .missing
        self.fileModifiedAt = try c.decodeIfPresent(String.self, forKey: .fileModifiedAt)
        self.location = try c.decodeIfPresent(PhotoCandidateLocation.self, forKey: .location)
        self.rating = try c.decodeIfPresent(PhotoRatedValue.self, forKey: .rating)
        self.caption = try c.decodeIfPresent(PhotoTextFieldWithProvenance.self, forKey: .caption)
        self.keywords = try c.decodeIfPresent([PhotoTextFieldWithProvenance].self, forKey: .keywords) ?? []
        self.label = try c.decodeIfPresent(PhotoTextFieldWithProvenance.self, forKey: .label)
        self.cameraMake = try c.decodeIfPresent(String.self, forKey: .cameraMake)
        self.cameraModel = try c.decodeIfPresent(String.self, forKey: .cameraModel)
        self.albumIDs = try c.decodeIfPresent([String].self, forKey: .albumIDs) ?? []
        self.sidecar = try c.decodeIfPresent(PhotoSidecarPairingState.self, forKey: .sidecar) ?? .none
        self.availability = try c.decodeIfPresent(PhotoCloudAvailability.self, forKey: .availability) ?? .localAvailable
        self.fileBytes = try c.decodeIfPresent(UInt64.self, forKey: .fileBytes)
        self.width = try c.decodeIfPresent(UInt32.self, forKey: .width)
        self.height = try c.decodeIfPresent(UInt32.self, forKey: .height)
        self.revision = try c.decodeIfPresent(String.self, forKey: .revision)
        self.senderOriginalSHA256 = try c.decodeIfPresent(String.self, forKey: .senderOriginalSHA256)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(self.candidateID, forKey: .candidateID)
        try c.encode(self.itemID, forKey: .itemID)
        try c.encode(self.relativePath, forKey: .relativePath)
        try c.encode(self.mediaType, forKey: .mediaType)
        try c.encode(self.originSignal, forKey: .originSignal)
        try c.encode(self.hidden, forKey: .hidden)
        try c.encode(self.screenshot, forKey: .screenshot)
        try c.encode(self.edited, forKey: .edited)
        try c.encode(self.favorite, forKey: .favorite)
        try c.encodeIfPresent(self.burstIdentifier, forKey: .burstIdentifier)
        try c.encode(self.representsBurst, forKey: .representsBurst)
        try c.encodeIfPresent(self.burstSelection, forKey: .burstSelection)
        try c.encode(self.captureTime, forKey: .captureTime)
        try c.encodeIfPresent(self.fileModifiedAt, forKey: .fileModifiedAt)
        try c.encodeIfPresent(self.location, forKey: .location)
        try c.encodeIfPresent(self.rating, forKey: .rating)
        try c.encodeIfPresent(self.caption, forKey: .caption)
        if !self.keywords.isEmpty { try c.encode(self.keywords, forKey: .keywords) }
        try c.encodeIfPresent(self.label, forKey: .label)
        try c.encodeIfPresent(self.cameraMake, forKey: .cameraMake)
        try c.encodeIfPresent(self.cameraModel, forKey: .cameraModel)
        if !self.albumIDs.isEmpty { try c.encode(self.albumIDs, forKey: .albumIDs) }
        try c.encode(self.sidecar, forKey: .sidecar)
        try c.encode(self.availability, forKey: .availability)
        try c.encodeIfPresent(self.fileBytes, forKey: .fileBytes)
        try c.encodeIfPresent(self.width, forKey: .width)
        try c.encodeIfPresent(self.height, forKey: .height)
        try c.encodeIfPresent(self.revision, forKey: .revision)
        try c.encodeIfPresent(self.senderOriginalSHA256, forKey: .senderOriginalSHA256)
    }

    /// Validates identifiers, relative path safety, media type, numeric bounds, and optional digest.
    public func validate() throws {
        guard !self.candidateID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PhotoContractError("candidate_id must not be empty")
        }
        guard !self.itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PhotoContractError("item_id must not be empty")
        }
        let path = self.relativePath
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !path.hasPrefix("/"),
              !path.contains("\\"),
              !path.contains("\0")
        else {
            throw PhotoContractError("relative_path must be a safe non-empty relative path")
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.contains(".."), !components.contains("."), !components.contains("") else {
            throw PhotoContractError("relative_path must not contain traversal or empty segments")
        }
        let allowedMediaTypes: Set<String> = ["photo", "video", "audio", "unknown"]
        guard allowedMediaTypes.contains(self.mediaType) else {
            throw PhotoContractError("invalid media_type: \(self.mediaType)")
        }
        if let rating = self.rating, !rating.value.isFinite {
            throw PhotoContractError("rating.value must be finite")
        }
        if let loc = self.location {
            guard loc.latitude.isFinite, loc.longitude.isFinite,
                  (-90.0...90.0).contains(loc.latitude),
                  (-180.0...180.0).contains(loc.longitude)
            else {
                throw PhotoContractError("location coordinates must be finite and within WGS84 bounds")
            }
            if let alt = loc.altitude, !alt.isFinite {
                throw PhotoContractError("location.altitude must be finite")
            }
            if let acc = loc.horizontalAccuracyM, !acc.isFinite || acc < 0 {
                throw PhotoContractError("location.horizontal_accuracy_m must be finite and non-negative")
            }
        }
        if let sha = self.senderOriginalSHA256, !FolderPhotoWire.isSHA256Hex(sha) {
            throw PhotoContractError("sender_original_sha256 must be 64 lowercase hexadecimal characters")
        }
    }
}

/// Client-actionable classification carried by `PhotoPixelReceiptAck`.
public nonisolated enum PhotoPixelReceiptClientClass: String, Codable, Equatable, Hashable, Sendable {
    case delivered = "delivered"
    case notWanted = "not_wanted"
    case hold = "hold"
    case attention = "attention"

    /// Only `.delivered` and `.notWanted` may release a pending pixel lease.
    public var releasesPendingPixel: Bool {
        self == .delivered || self == .notWanted
    }
}

/// Durable pixel-receipt acknowledgment returned on scoped `POST /app/devices/ingest` (`source = "photos"`).
/// Strict decode enforces `ack_kind == "pixel_receipt"`, valid `collection`, and non-empty IDs.
public nonisolated struct PhotoPixelReceiptAck: Codable, Equatable, Sendable {
    public let ackKind: String
    public let collection: PhotoCollectionRef
    public let candidateID: String
    public let wantedRevision: String
    public let clientClass: PhotoPixelReceiptClientClass
    public let receiptID: String?
    public let coordinate: PhotoSegmentCoordinate?
    public let rendition: PhotoRenditionIdentity?
    public let digests: PhotoDigestEvidence?

    public init(
        collection: PhotoCollectionRef,
        candidateID: String,
        wantedRevision: String,
        clientClass: PhotoPixelReceiptClientClass,
        receiptID: String? = nil,
        coordinate: PhotoSegmentCoordinate? = nil,
        rendition: PhotoRenditionIdentity? = nil,
        digests: PhotoDigestEvidence? = nil
    ) {
        self.ackKind = FolderPhotoWire.pixelReceiptAckKind
        self.collection = collection
        self.candidateID = candidateID
        self.wantedRevision = wantedRevision
        self.clientClass = clientClass
        self.receiptID = receiptID
        self.coordinate = coordinate
        self.rendition = rendition
        self.digests = digests
    }

    enum CodingKeys: String, CodingKey {
        case ackKind = "ack_kind"
        case collection
        case candidateID = "candidate_id"
        case wantedRevision = "wanted_revision"
        case clientClass = "client_class"
        case receiptID = "receipt_id"
        case coordinate
        case rendition
        case digests
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ackKind = try c.decode(String.self, forKey: .ackKind)
        guard ackKind == FolderPhotoWire.pixelReceiptAckKind else {
            throw DecodingError.dataCorruptedError(
                forKey: .ackKind,
                in: c,
                debugDescription: "Expected pixel_receipt ack_kind, got \(ackKind)"
            )
        }
        let collection = try c.decode(PhotoCollectionRef.self, forKey: .collection)
        do {
            try collection.validate()
        } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .collection,
                in: c,
                debugDescription: "Invalid collection in pixel_receipt ACK: \(error)"
            )
        }
        let candidateID = try c.decode(String.self, forKey: .candidateID)
        guard !candidateID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .candidateID,
                in: c,
                debugDescription: "candidate_id must not be empty in pixel_receipt ACK"
            )
        }
        let wantedRevision = try c.decode(String.self, forKey: .wantedRevision)
        guard !wantedRevision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .wantedRevision,
                in: c,
                debugDescription: "wanted_revision must not be empty in pixel_receipt ACK"
            )
        }
        self.ackKind = ackKind
        self.collection = collection
        self.candidateID = candidateID
        self.wantedRevision = wantedRevision
        self.clientClass = try c.decode(PhotoPixelReceiptClientClass.self, forKey: .clientClass)
        self.receiptID = try c.decodeIfPresent(String.self, forKey: .receiptID)
        self.coordinate = try c.decodeIfPresent(PhotoSegmentCoordinate.self, forKey: .coordinate)
        self.rendition = try c.decodeIfPresent(PhotoRenditionIdentity.self, forKey: .rendition)
        self.digests = try c.decodeIfPresent(PhotoDigestEvidence.self, forKey: .digests)
    }
}

/// Canonical per-collection counts shared by journal dashboard and native client status snapshots.
public nonisolated struct PhotoCollectionCounts: Codable, Equatable, Sendable {
    public let scannedTotal: Int
    public let selected: Int
    public let received: Int
    public let inJournal: Int
    public let pendingAnalysis: Int
    public let available: Int
    public let waitingOnDevice: Int
    public let waitingOnPhone: Int?
    public let unavailable: Int
    public let undated: Int
    public let leftOut: Int
    public let leftOutReasons: [String: Int]
    public let selectedOriginals: Int
    public let movedToTrashByOwner: Int

    public init(
        scannedTotal: Int = 0,
        selected: Int = 0,
        received: Int = 0,
        inJournal: Int = 0,
        pendingAnalysis: Int = 0,
        available: Int = 0,
        waitingOnDevice: Int = 0,
        waitingOnPhone: Int? = nil,
        unavailable: Int = 0,
        undated: Int = 0,
        leftOut: Int = 0,
        leftOutReasons: [String: Int] = [:],
        selectedOriginals: Int = 0,
        movedToTrashByOwner: Int = 0
    ) {
        self.scannedTotal = scannedTotal
        self.selected = selected
        self.received = received
        self.inJournal = inJournal
        self.pendingAnalysis = pendingAnalysis
        self.available = available
        self.waitingOnDevice = waitingOnDevice
        self.waitingOnPhone = waitingOnPhone
        self.unavailable = unavailable
        self.undated = undated
        self.leftOut = leftOut
        self.leftOutReasons = leftOutReasons
        self.selectedOriginals = selectedOriginals
        self.movedToTrashByOwner = movedToTrashByOwner
    }

    enum CodingKeys: String, CodingKey {
        case scannedTotal = "scanned_total"
        case selected
        case received
        case inJournal = "in_journal"
        case pendingAnalysis = "pending_analysis"
        case available
        case waitingOnDevice = "waiting_on_device"
        case waitingOnPhone = "waiting_on_phone"
        case unavailable
        case undated
        case leftOut = "left_out"
        case leftOutReasons = "left_out_reasons"
        case selectedOriginals = "selected_originals"
        case movedToTrashByOwner = "moved_to_trash_by_owner"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.scannedTotal = try c.decodeIfPresent(Int.self, forKey: .scannedTotal) ?? 0
        self.selected = try c.decodeIfPresent(Int.self, forKey: .selected) ?? 0
        self.received = try c.decodeIfPresent(Int.self, forKey: .received) ?? 0
        self.inJournal = try c.decodeIfPresent(Int.self, forKey: .inJournal) ?? 0
        self.pendingAnalysis = try c.decodeIfPresent(Int.self, forKey: .pendingAnalysis) ?? 0
        self.available = try c.decodeIfPresent(Int.self, forKey: .available) ?? 0
        self.waitingOnDevice = try c.decodeIfPresent(Int.self, forKey: .waitingOnDevice) ?? 0
        self.waitingOnPhone = try c.decodeIfPresent(Int.self, forKey: .waitingOnPhone)
        self.unavailable = try c.decodeIfPresent(Int.self, forKey: .unavailable) ?? 0
        self.undated = try c.decodeIfPresent(Int.self, forKey: .undated) ?? 0
        self.leftOut = try c.decodeIfPresent(Int.self, forKey: .leftOut) ?? 0
        self.leftOutReasons = try c.decodeIfPresent([String: Int].self, forKey: .leftOutReasons) ?? [:]
        self.selectedOriginals = try c.decodeIfPresent(Int.self, forKey: .selectedOriginals) ?? 0
        self.movedToTrashByOwner = try c.decodeIfPresent(Int.self, forKey: .movedToTrashByOwner) ?? 0
    }
}

/// Non-money history estimate entry for one preset range (`30d`, `6m`, `1y`, `all`, `none`).
public nonisolated struct PhotoCollectionHistoryEstimate: Codable, Equatable, Sendable {
    public let covered: Bool
    public let days: Int
    public let deltaDays: Int
    public let deltaPhotos: Int
    public let deltaSegments: Int
    public let deltaThoughts: Int
    public let earliestDate: String?
    public let leftOut: Int
    public let leftOutReasons: [String: Int]
    public let photos: Int
    public let segments: Int
    public let thoughts: Int

    public init(
        covered: Bool = false,
        days: Int = 0,
        deltaDays: Int = 0,
        deltaPhotos: Int = 0,
        deltaSegments: Int = 0,
        deltaThoughts: Int = 0,
        earliestDate: String? = nil,
        leftOut: Int = 0,
        leftOutReasons: [String: Int] = [:],
        photos: Int = 0,
        segments: Int = 0,
        thoughts: Int = 0
    ) {
        self.covered = covered
        self.days = days
        self.deltaDays = deltaDays
        self.deltaPhotos = deltaPhotos
        self.deltaSegments = deltaSegments
        self.deltaThoughts = deltaThoughts
        self.earliestDate = earliestDate
        self.leftOut = leftOut
        self.leftOutReasons = leftOutReasons
        self.photos = photos
        self.segments = segments
        self.thoughts = thoughts
    }

    enum CodingKeys: String, CodingKey {
        case covered
        case days
        case deltaDays = "delta_days"
        case deltaPhotos = "delta_photos"
        case deltaSegments = "delta_segments"
        case deltaThoughts = "delta_thoughts"
        case earliestDate = "earliest_date"
        case leftOut = "left_out"
        case leftOutReasons = "left_out_reasons"
        case photos
        case segments
        case thoughts
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.covered = try c.decodeIfPresent(Bool.self, forKey: .covered) ?? false
        self.days = try c.decodeIfPresent(Int.self, forKey: .days) ?? 0
        self.deltaDays = try c.decodeIfPresent(Int.self, forKey: .deltaDays) ?? 0
        self.deltaPhotos = try c.decodeIfPresent(Int.self, forKey: .deltaPhotos) ?? 0
        self.deltaSegments = try c.decodeIfPresent(Int.self, forKey: .deltaSegments) ?? 0
        self.deltaThoughts = try c.decodeIfPresent(Int.self, forKey: .deltaThoughts) ?? 0
        self.earliestDate = try c.decodeIfPresent(String.self, forKey: .earliestDate)
        self.leftOut = try c.decodeIfPresent(Int.self, forKey: .leftOut) ?? 0
        self.leftOutReasons = try c.decodeIfPresent([String: Int].self, forKey: .leftOutReasons) ?? [:]
        self.photos = try c.decodeIfPresent(Int.self, forKey: .photos) ?? 0
        self.segments = try c.decodeIfPresent(Int.self, forKey: .segments) ?? 0
        self.thoughts = try c.decodeIfPresent(Int.self, forKey: .thoughts) ?? 0
    }
}

/// Structured attention entry on `PhotoCollectionStatus`.
public nonisolated struct PhotoCollectionAttention: Codable, Equatable, Sendable {
    public let code: String
    public let detail: String?

    public init(code: String, detail: String? = nil) {
        self.code = code
        self.detail = detail
    }
}

/// Upgrade-lifecycle state of a photo collection.
public nonisolated enum PhotoCollectionUpgradeState: String, Codable, Equatable, Hashable, Sendable {
    case notApplicable = "not_applicable"
    case legacyInlineOnly = "legacy_inline_only"
    case pendingChoice = "pending_choice"
    case sharedPhotoPathActive = "shared_photo_path_active"
}

/// Canonical status snapshot returned by the journal for a photo library or watched folder.
/// Never persisted to disk (contains runtime `device_cid` inside `collection` and `deviceAttention`).
public nonisolated struct PhotoCollectionStatus: Codable, Equatable, Sendable {
    public let contractVersion: Int
    public let collection: PhotoCollectionRef
    public let displayName: String?
    public let state: String
    public let substate: String?
    public let interpretation: FolderPhotoInterpretation?
    public let keepOriginals: Bool
    public let upgradeState: PhotoCollectionUpgradeState?
    public let selectionRevision: String?
    public let counts: PhotoCollectionCounts
    public let historyEstimates: [String: PhotoCollectionHistoryEstimate]
    public let deviceAttention: [PhotoPerDeviceAttention]
    public let attention: PhotoCollectionAttention?
    public let recognizedExport: PhotoRecognizedExportHint?

    public init(
        contractVersion: Int = PhotoCollectionContract.contractVersion,
        collection: PhotoCollectionRef,
        displayName: String? = nil,
        state: String,
        substate: String? = nil,
        interpretation: FolderPhotoInterpretation? = nil,
        keepOriginals: Bool = false,
        upgradeState: PhotoCollectionUpgradeState? = nil,
        selectionRevision: String? = nil,
        counts: PhotoCollectionCounts = PhotoCollectionCounts(),
        historyEstimates: [String: PhotoCollectionHistoryEstimate] = [:],
        deviceAttention: [PhotoPerDeviceAttention] = [],
        attention: PhotoCollectionAttention? = nil,
        recognizedExport: PhotoRecognizedExportHint? = nil
    ) {
        self.contractVersion = contractVersion
        self.collection = collection
        self.displayName = displayName
        self.state = state
        self.substate = substate
        self.interpretation = interpretation
        self.keepOriginals = keepOriginals
        self.upgradeState = upgradeState
        self.selectionRevision = selectionRevision
        self.counts = counts
        self.historyEstimates = historyEstimates
        self.deviceAttention = deviceAttention
        self.attention = attention
        self.recognizedExport = recognizedExport
    }

    enum CodingKeys: String, CodingKey {
        case contractVersion = "contract_version"
        case collection
        case displayName = "display_name"
        case state
        case substate
        case interpretation
        case keepOriginals = "keep_originals"
        case upgradeState = "upgrade_state"
        case selectionRevision = "selection_revision"
        case counts
        case historyEstimates = "history_estimates"
        case deviceAttention = "device_attention"
        case attention
        case recognizedExport = "recognized_export"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.contractVersion = try c.decodeIfPresent(Int.self, forKey: .contractVersion) ?? PhotoCollectionContract.contractVersion
        self.collection = try c.decode(PhotoCollectionRef.self, forKey: .collection)
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        self.state = try c.decode(String.self, forKey: .state)
        self.substate = try c.decodeIfPresent(String.self, forKey: .substate)
        self.interpretation = try c.decodeIfPresent(FolderPhotoInterpretation.self, forKey: .interpretation)
        self.keepOriginals = try c.decodeIfPresent(Bool.self, forKey: .keepOriginals) ?? false
        self.upgradeState = try c.decodeIfPresent(PhotoCollectionUpgradeState.self, forKey: .upgradeState)
        self.selectionRevision = try c.decodeIfPresent(String.self, forKey: .selectionRevision)
        self.counts = try c.decodeIfPresent(PhotoCollectionCounts.self, forKey: .counts) ?? PhotoCollectionCounts()
        self.historyEstimates = try c.decodeIfPresent([String: PhotoCollectionHistoryEstimate].self, forKey: .historyEstimates) ?? [:]
        self.deviceAttention = try c.decodeIfPresent([PhotoPerDeviceAttention].self, forKey: .deviceAttention) ?? []
        self.attention = try c.decodeIfPresent(PhotoCollectionAttention.self, forKey: .attention)
        self.recognizedExport = try c.decodeIfPresent(PhotoRecognizedExportHint.self, forKey: .recognizedExport)
    }

    /// True when at least one historical preset (`30d`, `6m`, `1y`, `all`) is not yet covered AND
    /// offers strictly positive additional photos (`deltaPhotos > 0`).
    /// Never uses `photos > 0` alone, so a `range = "none"` folder with only a post-opt-in arrival
    /// does not surface a misleading "+0 photos" older-history prompt.
    public var hasUncoveredPhotoHistory: Bool {
        let historicalPresets = ["30d", "6m", "1y", "all"]
        return historicalPresets.contains { key in
            guard let est = self.historyEstimates[key] else { return false }
            return !est.covered && est.deltaPhotos > 0
        }
    }

    /// Derives whether the journal has an active historical photo range (anything wider than
    /// `"none"`, including both presets and narrow custom ranges where `none.covered == false`).
    public var isPhotoHistoryOptedIn: Bool {
        let historicalPresets = ["30d", "6m", "1y", "all"]
        if historicalPresets.contains(where: { self.historyEstimates[$0]?.covered == true }) {
            return true
        }
        if let noneEstimate = self.historyEstimates["none"] {
            return !noneEstimate.covered && self.upgradeState == .sharedPhotoPathActive
        }
        return false
    }
}

/// View-facing runtime projection of `PhotoCollectionStatus` shared across macOS and iOS views.
/// Transient runtime value only — never persisted to disk.
public nonisolated struct FolderPhotoStatusSummary: Equatable, Sendable {
    public let state: String
    public let substate: String?
    public let counts: PhotoCollectionCounts
    public let upgradeState: PhotoCollectionUpgradeState?
    public let recognizedExport: PhotoRecognizedExportHint?
    public let attentionCode: String?
    /// Runtime `device_cid` extracted from `collection`, used solely to build the journal detail link.
    public let collectionDeviceCID: String?
    /// True when at least one historical preset (`30d`, `6m`, `1y`, `all`) has `!covered && deltaPhotos > 0`.
    public let hasUncoveredPhotoHistory: Bool
    /// True when the journal has confirmed a historical range wider than `"none"`.
    public let isPhotoHistoryOptedIn: Bool
    public let rawStatus: PhotoCollectionStatus

    public init(status: PhotoCollectionStatus) {
        self.state = status.state
        self.substate = status.substate
        self.counts = status.counts
        self.upgradeState = status.upgradeState
        self.recognizedExport = status.recognizedExport
        self.attentionCode = status.attention?.code
        self.collectionDeviceCID = status.collection.folderDeviceCID
        self.hasUncoveredPhotoHistory = status.hasUncoveredPhotoHistory
        self.isPhotoHistoryOptedIn = status.isPhotoHistoryOptedIn
        self.rawStatus = status
    }
}

/// Single shared visibility and control decision for macOS and iOS native folder-photo views.
/// Eliminates duplicated capability/opt-in/history visibility branches across Apple platforms.
public nonisolated struct FolderPhotoControlsPolicy: Equatable, Sendable {
    /// True when the journal lacks `folder_photos` (`nil` or `false`): hide all folder-photo UI
    /// and preserve the existing `photos` kind switch alone.
    public let showsLegacyPhotosKindOnly: Bool
    /// True when `folder_photos` is advertised and the `photos` kind is enabled.
    public let showsSharedPhotoControls: Bool
    /// True when an existing configured folder (`!isSetup`) has not yet opted into the shared photo path.
    public let showsExistingFolderOptIn: Bool
    /// True when interpretation (`mixed` vs `personal_photo_collection`) and prospective
    /// `keep_originals` controls should be shown.
    public let showsInterpretationAndOriginals: Bool
    /// True when the folder has active photo counts (`selected > 0 || inJournal > 0`)
    /// that must stay visible above any older-history prompt (including on `range = "none"` folders).
    public let showsActiveCounts: Bool
    /// True when an existing opted-in folder still holds pre-opt-in files unscanned (`scan older photos`).
    public let showsScanOlderPhotosAction: Bool
    /// True when a newly scanned folder awaits initial range selection in the journal
    /// (`substate == "choose"` / `"awaiting_range"` -> `choose what comes in`).
    public let showsChooseInitialRangeInJournal: Bool
    /// True ONLY when an existing opted-in folder actually ran `scanOlderPhotoHistory(id:)`,
    /// the scan completed (`!hasHeldOutPhotoHistory`, not currently scanning), no history range
    /// has been chosen yet (`!photoHistoryOptedIn`), and uncovered older photos exist
    /// (`hasUncoveredPhotoHistory`). Never true on a fresh folder explicitly set to new photos only.
    public let showsOlderPhotosScannedPrompt: Bool
    /// True when either the initial-choice CTA or post-scan older-photos CTA should direct the
    /// owner to H's history-estimate review (`&action=history`).
    public let showsReviewOlderPhotosInJournal: Bool
    /// True when steady/active/paused detail should show the quiet `open in your journal` handoff.
    public let showsOpenInJournalAction: Bool
    /// Relative journal href (`/app/sources/folders/<id>?device_cid=<cid>` or `/app/sources/`).
    public let journalDetailPath: String
    /// Relative journal href focused on history estimate review (`&action=history` when device CID is known).
    public let journalHistoryReviewPath: String

    public init(
        folderID: String,
        folderPhotosCapabilityListed: Bool?,
        isSetup: Bool,
        kindsPhotosEnabled: Bool,
        photoPathOptedIn: Bool,
        photoHistoryOptedIn: Bool,
        hasHeldOutPhotoHistory: Bool,
        olderPhotoHistoryScanned: Bool = false,
        photoStatus: FolderPhotoStatusSummary?
    ) {
        let capabilityOn = folderPhotosCapabilityListed == true
        let legacyOnly = !capabilityOn
        let sharedControls = capabilityOn && kindsPhotosEnabled
        let existingOptIn = sharedControls && !isSetup && !photoPathOptedIn
        let showInterpAndOrig = sharedControls && (isSetup || photoPathOptedIn)

        let counts = photoStatus?.counts
        let activeCounts = sharedControls && !isSetup && photoPathOptedIn && (
            (counts?.selected ?? 0) > 0
                || (counts?.inJournal ?? 0) > 0
        )

        let showScanOlder = sharedControls && !isSetup && photoPathOptedIn && hasHeldOutPhotoHistory

        let isScanning = photoStatus?.state == "setting_up" && photoStatus?.substate == "scanning"
        let awaitingChoice = photoStatus?.substate == "choose" || photoStatus?.substate == "awaiting_range"
        let uncoveredHistory = photoStatus?.hasUncoveredPhotoHistory == true

        let showChooseInitial = sharedControls
            && !isSetup
            && photoPathOptedIn
            && awaitingChoice

        let showOlderScanned = sharedControls
            && !isSetup
            && photoPathOptedIn
            && !hasHeldOutPhotoHistory
            && olderPhotoHistoryScanned
            && !photoHistoryOptedIn
            && !isScanning
            && !awaitingChoice
            && uncoveredHistory

        let showReviewOlder = showChooseInitial || showOlderScanned
        let showOpenJournal = sharedControls
            && !isSetup
            && photoPathOptedIn
            && !showReviewOlder
            && !isScanning
            && photoStatus != nil

        let deviceCID = photoStatus?.collectionDeviceCID
        self.showsLegacyPhotosKindOnly = legacyOnly
        self.showsSharedPhotoControls = sharedControls
        self.showsExistingFolderOptIn = existingOptIn
        self.showsInterpretationAndOriginals = showInterpAndOrig
        self.showsActiveCounts = activeCounts
        self.showsScanOlderPhotosAction = showScanOlder
        self.showsChooseInitialRangeInJournal = showChooseInitial
        self.showsOlderPhotosScannedPrompt = showOlderScanned
        self.showsReviewOlderPhotosInJournal = showReviewOlder
        self.showsOpenInJournalAction = showOpenJournal
        self.journalDetailPath = FolderPhotoWire.journalFolderDetailPath(
            folderID: folderID,
            deviceCID: deviceCID,
            openHistory: false
        )
        self.journalHistoryReviewPath = FolderPhotoWire.journalFolderDetailPath(
            folderID: folderID,
            deviceCID: deviceCID,
            openHistory: true
        )
    }
}

/// Range selector accepted by `POST /app/devices/ingest/folder/photos/configure`.
/// Presets serialize as JSON strings (`"none"`, `"30d"`, `"6m"`, `"1y"`, `"all"`);
/// custom date bounds serialize as `{"since": "YYYY-MM-DD", "until": "YYYY-MM-DD"}`.
/// The `"none"` preset is named `.newOnly` in Swift so `Optional<PhotoRangeSpec>` never collides
/// with `Optional.none`.
public nonisolated enum PhotoRangeSpec: Codable, Equatable, Hashable, Sendable {
    case newOnly
    case days30
    case months6
    case year1
    case all
    case custom(since: String?, until: String?)

    private enum CustomCodingKeys: String, CodingKey {
        case since
        case until
    }

    public init(from decoder: any Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self)
        {
            switch raw {
            case "none": self = .newOnly
            case "30d": self = .days30
            case "6m": self = .months6
            case "1y": self = .year1
            case "all": self = .all
            default:
                throw DecodingError.dataCorruptedError(
                    in: single,
                    debugDescription: "Unknown PhotoRangeSpec preset: \(raw)"
                )
            }
            return
        }
        let c = try decoder.container(keyedBy: CustomCodingKeys.self)
        let since = try c.decodeIfPresent(String.self, forKey: .since)
        let until = try c.decodeIfPresent(String.self, forKey: .until)
        guard since != nil || until != nil else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Custom PhotoRangeSpec requires since or until"
                )
            )
        }
        self = .custom(since: since, until: until)
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .newOnly:
            var single = encoder.singleValueContainer()
            try single.encode("none")
        case .days30:
            var single = encoder.singleValueContainer()
            try single.encode("30d")
        case .months6:
            var single = encoder.singleValueContainer()
            try single.encode("6m")
        case .year1:
            var single = encoder.singleValueContainer()
            try single.encode("1y")
        case .all:
            var single = encoder.singleValueContainer()
            try single.encode("all")
        case .custom(let since, let until):
            var c = encoder.container(keyedBy: CustomCodingKeys.self)
            try c.encodeIfPresent(since, forKey: .since)
            try c.encodeIfPresent(until, forKey: .until)
        }
    }
}

// MARK: - Device Route Envelopes (`/app/devices/ingest/folder/photos/*`)

public nonisolated struct FolderPhotoScanStartRequest: Codable, Equatable, Sendable {
    public var folderID: String
    public var scanID: String?
    public var activate: Bool
    public var displayName: String?
    public var deviceName: String?
    public var deviceKind: String?
    public var accessState: String?
    public var totalItems: UInt64
    public var interpretation: FolderPhotoInterpretation?
    public var keepOriginals: Bool?
    public var facet: String?
    public var recognizedExport: PhotoRecognizedExportHint?

    public init(
        folderID: String,
        scanID: String? = nil,
        activate: Bool = true,
        displayName: String? = nil,
        deviceName: String? = nil,
        deviceKind: String? = nil,
        accessState: String? = "authorized",
        totalItems: UInt64 = 0,
        interpretation: FolderPhotoInterpretation? = nil,
        keepOriginals: Bool? = nil,
        facet: String? = nil,
        recognizedExport: PhotoRecognizedExportHint? = nil
    ) {
        self.folderID = folderID
        self.scanID = scanID
        self.activate = activate
        self.displayName = displayName
        self.deviceName = deviceName
        self.deviceKind = deviceKind
        self.accessState = accessState
        self.totalItems = totalItems
        self.interpretation = interpretation
        self.keepOriginals = keepOriginals
        self.facet = facet
        self.recognizedExport = recognizedExport
    }

    enum CodingKeys: String, CodingKey {
        case folderID = "folder_id"
        case scanID = "scan_id"
        case activate
        case displayName = "display_name"
        case deviceName = "device_name"
        case deviceKind = "device_kind"
        case accessState = "access_state"
        case totalItems = "total_items"
        case interpretation
        case keepOriginals = "keep_originals"
        case facet
        case recognizedExport = "recognized_export"
    }
}

public nonisolated struct FolderPhotoScanStartResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let collection: PhotoCollectionRef

    public init(ok: Bool = true, collection: PhotoCollectionRef) {
        self.ok = ok
        self.collection = collection
    }
}

public nonisolated struct FolderPhotoScanBatchRequest: Codable, Equatable, Sendable {
    public var folderID: String
    public var scanID: String?
    public var batchIndex: UInt32
    public var candidates: [FolderPhotoCandidate]
    public var itemsChecked: UInt64?

    public init(
        folderID: String,
        scanID: String? = nil,
        batchIndex: UInt32,
        candidates: [FolderPhotoCandidate],
        itemsChecked: UInt64? = nil
    ) {
        self.folderID = folderID
        self.scanID = scanID
        self.batchIndex = batchIndex
        self.candidates = candidates
        self.itemsChecked = itemsChecked
    }

    enum CodingKeys: String, CodingKey {
        case folderID = "folder_id"
        case scanID = "scan_id"
        case batchIndex = "batch_index"
        case candidates
        case itemsChecked = "items_checked"
    }
}

public nonisolated struct FolderPhotoScanBatchResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let accepted: Int

    public init(ok: Bool = true, accepted: Int) {
        self.ok = ok
        self.accepted = accepted
    }
}

public nonisolated struct FolderPhotoScanFinishRequest: Codable, Equatable, Sendable {
    public var folderID: String
    public var scanID: String?
    public var itemsChecked: UInt64?
    public var earliestItemAt: String?
    public var accessState: String?
    public var waitingCount: UInt64?
    public var recognizedExport: PhotoRecognizedExportHint?

    public init(
        folderID: String,
        scanID: String? = nil,
        itemsChecked: UInt64? = nil,
        earliestItemAt: String? = nil,
        accessState: String? = "authorized",
        waitingCount: UInt64? = nil,
        recognizedExport: PhotoRecognizedExportHint? = nil
    ) {
        self.folderID = folderID
        self.scanID = scanID
        self.itemsChecked = itemsChecked
        self.earliestItemAt = earliestItemAt
        self.accessState = accessState
        self.waitingCount = waitingCount
        self.recognizedExport = recognizedExport
    }

    enum CodingKeys: String, CodingKey {
        case folderID = "folder_id"
        case scanID = "scan_id"
        case itemsChecked = "items_checked"
        case earliestItemAt = "earliest_item_at"
        case accessState = "access_state"
        case waitingCount = "waiting_count"
        case recognizedExport = "recognized_export"
    }
}

public nonisolated struct FolderPhotoScanFinishResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let selectionRevision: String
    public let status: PhotoCollectionStatus

    public init(ok: Bool = true, selectionRevision: String, status: PhotoCollectionStatus) {
        self.ok = ok
        self.selectionRevision = selectionRevision
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case selectionRevision = "selection_revision"
        case status
    }
}

public nonisolated struct FolderPhotoScanChangesRequest: Codable, Equatable, Sendable {
    public var folderID: String
    public var addedOrUpdated: [FolderPhotoCandidate]
    public var removedIDs: [String]
    public var completeListing: Bool?
    public var accessState: String?
    public var waitingCount: UInt64?
    public var recognizedExport: PhotoRecognizedExportHint?

    public init(
        folderID: String,
        addedOrUpdated: [FolderPhotoCandidate] = [],
        removedIDs: [String] = [],
        completeListing: Bool? = nil,
        accessState: String? = nil,
        waitingCount: UInt64? = nil,
        recognizedExport: PhotoRecognizedExportHint? = nil
    ) {
        self.folderID = folderID
        self.addedOrUpdated = addedOrUpdated
        self.removedIDs = removedIDs
        self.completeListing = completeListing
        self.accessState = accessState
        self.waitingCount = waitingCount
        self.recognizedExport = recognizedExport
    }

    enum CodingKeys: String, CodingKey {
        case folderID = "folder_id"
        case addedOrUpdated = "added_or_updated"
        case removedIDs = "removed_ids"
        case completeListing = "complete_listing"
        case accessState = "access_state"
        case waitingCount = "waiting_count"
        case recognizedExport = "recognized_export"
    }
}

public nonisolated struct FolderPhotoScanChangesResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let selectionRevision: String
    public let status: PhotoCollectionStatus

    public init(ok: Bool = true, selectionRevision: String, status: PhotoCollectionStatus) {
        self.ok = ok
        self.selectionRevision = selectionRevision
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case selectionRevision = "selection_revision"
        case status
    }
}

public nonisolated struct FolderPhotoStatusRequest: Codable, Equatable, Sendable {
    public var folderID: String
    public var displayName: String?
    public var deviceName: String?
    public var deviceKind: String?
    public var accessState: String?
    public var attentionCode: String?
    public var attentionDetail: String?
    public var waitingCount: UInt64?
    public var scanPaused: Bool?
    public var sourceEnabled: Bool?
    public var recognizedExport: PhotoRecognizedExportHint?

    public init(
        folderID: String,
        displayName: String? = nil,
        deviceName: String? = nil,
        deviceKind: String? = nil,
        accessState: String? = nil,
        attentionCode: String? = nil,
        attentionDetail: String? = nil,
        waitingCount: UInt64? = nil,
        scanPaused: Bool? = nil,
        sourceEnabled: Bool? = nil,
        recognizedExport: PhotoRecognizedExportHint? = nil
    ) {
        self.folderID = folderID
        self.displayName = displayName
        self.deviceName = deviceName
        self.deviceKind = deviceKind
        self.accessState = accessState
        self.attentionCode = attentionCode
        self.attentionDetail = attentionDetail
        self.waitingCount = waitingCount
        self.scanPaused = scanPaused
        self.sourceEnabled = sourceEnabled
        self.recognizedExport = recognizedExport
    }

    enum CodingKeys: String, CodingKey {
        case folderID = "folder_id"
        case displayName = "display_name"
        case deviceName = "device_name"
        case deviceKind = "device_kind"
        case accessState = "access_state"
        case attentionCode = "attention_code"
        case attentionDetail = "attention_detail"
        case waitingCount = "waiting_count"
        case scanPaused = "scan_paused"
        case sourceEnabled = "source_enabled"
        case recognizedExport = "recognized_export"
    }
}

public nonisolated struct FolderPhotoStatusResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let status: PhotoCollectionStatus

    public init(ok: Bool = true, status: PhotoCollectionStatus) {
        self.ok = ok
        self.status = status
    }
}

/// Request payload for `POST /app/devices/ingest/folder/photos/configure`.
/// Note: The server responds with an unwrapped `PhotoCollectionStatus` JSON object directly.
public nonisolated struct FolderPhotoConfigureRequest: Codable, Equatable, Sendable {
    public var folderID: String
    public var displayName: String?
    public var interpretation: FolderPhotoInterpretation?
    public var keepOriginals: Bool?
    /// Automatic future-only setup default (`"none"` only, OpenAPI 15.10.0+).
    /// Under the journal collection lock this sets `"none"` ONLY when no range has been chosen yet
    /// and never overwrites an existing choice or unpauses the collection. Older journals ignore
    /// this field and leave explicit review available.
    public var initialRange: PhotoRangeSpec?
    public var range: PhotoRangeSpec?
    public var widenRange: PhotoRangeSpec?
    public var paused: Bool?
    public var turnOff: Bool
    public var keepCandidateIDs: [String]
    public var dropCandidateIDs: [String]
    public var facet: String?
    /// When `true` and `facet == nil`, explicitly serializes `"facet": null` so a presence-aware
    /// journal clears a previously saved facet; when `false` and `facet == nil`, omits `"facet"`
    /// so the journal preserves its saved facet. Older journals ignore `"facet": null`.
    public var clearFacet: Bool

    public init(
        folderID: String,
        displayName: String? = nil,
        interpretation: FolderPhotoInterpretation? = nil,
        keepOriginals: Bool? = nil,
        initialRange: PhotoRangeSpec? = nil,
        range: PhotoRangeSpec? = nil,
        widenRange: PhotoRangeSpec? = nil,
        paused: Bool? = nil,
        turnOff: Bool = false,
        keepCandidateIDs: [String] = [],
        dropCandidateIDs: [String] = [],
        facet: String? = nil,
        clearFacet: Bool = false
    ) {
        self.folderID = folderID
        self.displayName = displayName
        self.interpretation = interpretation
        self.keepOriginals = keepOriginals
        self.initialRange = initialRange
        self.range = range
        self.widenRange = widenRange
        self.paused = paused
        self.turnOff = turnOff
        self.keepCandidateIDs = keepCandidateIDs
        self.dropCandidateIDs = dropCandidateIDs
        self.facet = facet
        self.clearFacet = facet == nil && clearFacet
    }

    enum CodingKeys: String, CodingKey {
        case folderID = "folder_id"
        case displayName = "display_name"
        case interpretation
        case keepOriginals = "keep_originals"
        case initialRange = "initial_range"
        case range
        case widenRange = "widen_range"
        case paused
        case turnOff = "turn_off"
        case keepCandidateIDs = "keep_candidate_ids"
        case dropCandidateIDs = "drop_candidate_ids"
        case facet
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.folderID = try c.decode(String.self, forKey: .folderID)
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        self.interpretation = try c.decodeIfPresent(FolderPhotoInterpretation.self, forKey: .interpretation)
        self.keepOriginals = try c.decodeIfPresent(Bool.self, forKey: .keepOriginals)
        self.initialRange = try c.decodeIfPresent(PhotoRangeSpec.self, forKey: .initialRange)
        self.range = try c.decodeIfPresent(PhotoRangeSpec.self, forKey: .range)
        self.widenRange = try c.decodeIfPresent(PhotoRangeSpec.self, forKey: .widenRange)
        self.paused = try c.decodeIfPresent(Bool.self, forKey: .paused)
        self.turnOff = try c.decodeIfPresent(Bool.self, forKey: .turnOff) ?? false
        self.keepCandidateIDs = try c.decodeIfPresent([String].self, forKey: .keepCandidateIDs) ?? []
        self.dropCandidateIDs = try c.decodeIfPresent([String].self, forKey: .dropCandidateIDs) ?? []
        if c.contains(.facet) {
            if try c.decodeNil(forKey: .facet) {
                self.facet = nil
                self.clearFacet = true
            } else {
                self.facet = try c.decode(String.self, forKey: .facet)
                self.clearFacet = false
            }
        } else {
            self.facet = nil
            self.clearFacet = false
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(self.folderID, forKey: .folderID)
        try c.encodeIfPresent(self.displayName, forKey: .displayName)
        try c.encodeIfPresent(self.interpretation, forKey: .interpretation)
        try c.encodeIfPresent(self.keepOriginals, forKey: .keepOriginals)
        try c.encodeIfPresent(self.initialRange, forKey: .initialRange)
        try c.encodeIfPresent(self.range, forKey: .range)
        try c.encodeIfPresent(self.widenRange, forKey: .widenRange)
        try c.encodeIfPresent(self.paused, forKey: .paused)
        try c.encode(self.turnOff, forKey: .turnOff)
        try c.encode(self.keepCandidateIDs, forKey: .keepCandidateIDs)
        try c.encode(self.dropCandidateIDs, forKey: .dropCandidateIDs)
        if let facet = self.facet {
            try c.encode(facet, forKey: .facet)
        } else if self.clearFacet {
            try c.encodeNil(forKey: .facet)
        }
    }
}

/// Unwrapped response payload from `GET /app/devices/ingest/folder/photos/wanted`.
public nonisolated struct FolderPhotoWantedResponse: Codable, Equatable, Sendable {
    public let collection: PhotoCollectionRef
    public let selectionRevision: String?
    public let backpressured: Bool
    public let paused: Bool
    public let range: String?
    public let remaining: Int
    public let wanted: [PhotoWantedContractItem]

    public init(
        collection: PhotoCollectionRef,
        selectionRevision: String? = nil,
        backpressured: Bool = false,
        paused: Bool = false,
        range: String? = nil,
        remaining: Int = 0,
        wanted: [PhotoWantedContractItem] = []
    ) {
        self.collection = collection
        self.selectionRevision = selectionRevision
        self.backpressured = backpressured
        self.paused = paused
        self.range = range
        self.remaining = remaining
        self.wanted = wanted
    }

    enum CodingKeys: String, CodingKey {
        case collection
        case selectionRevision = "selection_revision"
        case backpressured
        case paused
        case range
        case remaining
        case wanted
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.collection = try c.decode(PhotoCollectionRef.self, forKey: .collection)
        self.selectionRevision = try c.decodeIfPresent(String.self, forKey: .selectionRevision)
        self.backpressured = try c.decodeIfPresent(Bool.self, forKey: .backpressured) ?? false
        self.paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        self.range = try c.decodeIfPresent(String.self, forKey: .range)
        self.remaining = try c.decodeIfPresent(Int.self, forKey: .remaining) ?? 0
        self.wanted = try c.decodeIfPresent([PhotoWantedContractItem].self, forKey: .wanted) ?? []
    }
}

/// Response payload from `POST /app/devices/ingest/folder/photos/non-copy`.
public nonisolated struct FolderPhotoNonCopyResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let status: String
    public let candidateID: String
    public let wantedRevision: String

    public init(ok: Bool = true, status: String, candidateID: String, wantedRevision: String) {
        self.ok = ok
        self.status = status
        self.candidateID = candidateID
        self.wantedRevision = wantedRevision
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case status
        case candidateID = "candidate_id"
        case wantedRevision = "wanted_revision"
    }
}

/// Scoped `meta.photo` payload attached to `POST /app/devices/ingest` (`source = "photos"`).
public nonisolated struct MetaPhotoUpload: Codable, Equatable, Sendable {
    public let v: Int
    public let assetID: String
    public let cloudID: String?
    public let collection: PhotoCollectionRef
    public let wantedRevision: String
    public let deliveryMode: PhotoDeliveryMode
    public let renditionKind: PhotoRenditionKind
    public let senderOriginalSHA256: String?
    public let submitterLocalID: String?
    public let rendition: PhotoRenditionIdentity?

    public init(
        v: Int = FolderPhotoWire.metaPhotoVersion,
        assetID: String,
        cloudID: String? = nil,
        collection: PhotoCollectionRef,
        wantedRevision: String,
        deliveryMode: PhotoDeliveryMode,
        renditionKind: PhotoRenditionKind,
        senderOriginalSHA256: String? = nil,
        submitterLocalID: String? = nil,
        rendition: PhotoRenditionIdentity? = nil
    ) {
        self.v = v
        self.assetID = assetID
        self.cloudID = cloudID
        self.collection = collection
        self.wantedRevision = wantedRevision
        self.deliveryMode = deliveryMode
        self.renditionKind = renditionKind
        self.senderOriginalSHA256 = senderOriginalSHA256
        self.submitterLocalID = submitterLocalID
        self.rendition = rendition
    }

    enum CodingKeys: String, CodingKey {
        case v
        case assetID = "asset_id"
        case cloudID = "cloud_id"
        case collection
        case wantedRevision = "wanted_revision"
        case deliveryMode = "delivery_mode"
        case renditionKind = "rendition_kind"
        case senderOriginalSHA256 = "sender_original_sha256"
        case submitterLocalID = "submitter_local_id"
        case rendition
    }

    public func validate() throws {
        guard self.v == FolderPhotoWire.metaPhotoVersion else {
            throw PhotoContractError("meta.photo.v must be \(FolderPhotoWire.metaPhotoVersion)")
        }
        guard !self.assetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PhotoContractError("meta.photo.asset_id must not be empty")
        }
        try self.collection.validate()
        guard !self.wantedRevision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PhotoContractError("meta.photo.wanted_revision must not be empty")
        }
        if self.deliveryMode == .original && self.renditionKind == .preview {
            throw PhotoContractError("delivery_mode=original cannot use rendition_kind=preview")
        }
        if let sha = self.senderOriginalSHA256, !FolderPhotoWire.isSHA256Hex(sha) {
            throw PhotoContractError("meta.photo.sender_original_sha256 must be 64 lowercase hex")
        }
        if let rend = self.rendition, rend.renditionKind != self.renditionKind {
            throw PhotoContractError("meta.photo.rendition.rendition_kind must match rendition_kind")
        }
    }
}

/// Parsed acknowledgment envelope extracted from `POST /app/devices/ingest` responses.
public nonisolated enum FolderPhotoIngestAckParser {
    private struct MetadataAckEnvelope: Decodable {
        let metadataAck: PhotoMetadataAck?
        enum CodingKeys: String, CodingKey { case metadataAck = "metadata_ack" }
    }

    private struct PixelAckEnvelope: Decodable {
        let pixelReceiptAck: PhotoPixelReceiptAck?
        enum CodingKeys: String, CodingKey { case pixelReceiptAck = "pixel_receipt_ack" }
    }

    private struct ErrorEnvelope: Decodable {
        let status: String?
        let reasonCode: String?
        enum CodingKeys: String, CodingKey {
            case status
            case reasonCode = "reason_code"
        }
    }

    /// Parses and validates an optional `"metadata_ack"` object on `source = "folder"` replies.
    /// Throws when `"metadata_ack"` is present in the JSON but fails strict validation
    /// (for example `releases_pending_pixels == true` or wrong `ack_kind`).
    public static func parseMetadataAck(from body: Data) throws -> PhotoMetadataAck? {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let rawAck = root["metadata_ack"],
              !(rawAck is NSNull)
        else {
            return nil
        }
        let ackData = try JSONSerialization.data(withJSONObject: rawAck)
        return try JSONDecoder().decode(PhotoMetadataAck.self, from: ackData)
    }

    /// Parses and validates an optional `"pixel_receipt_ack"` object on `source = "photos"` replies
    /// (including non-2xx responses such as `409`, `503`, `400`, `403`).
    public static func parsePixelReceiptAck(from body: Data) throws -> PhotoPixelReceiptAck? {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let rawAck = root["pixel_receipt_ack"],
              !(rawAck is NSNull)
        else {
            return nil
        }
        let ackData = try JSONSerialization.data(withJSONObject: rawAck)
        return try JSONDecoder().decode(PhotoPixelReceiptAck.self, from: ackData)
    }

    /// Extracts optional `reason_code` from an error JSON envelope.
    public static func parseReasonCode(from body: Data) -> String? {
        (try? JSONDecoder().decode(ErrorEnvelope.self, from: body))?.reasonCode
    }
}

/// Normalized route outcome shared by macOS and iOS folder-photo HTTP clients.
public nonisolated enum FolderPhotoRouteOutcome<Value: Sendable>: Sendable {
    case ok(Value)
    /// `404 folder_photos_disabled` — older or default-configured journal.
    case disabled
    /// `423 photos_scan_busy` or `429` with optional server retry delay (seconds).
    case busy(retryAfterSeconds: TimeInterval?)
    /// `409 photos_scan_restart` — server requires a fresh full scan.
    case scanRestart
    /// Transient transport, offline, or `5xx` / restore-pending hold.
    case transient
    /// Permanent client rejection (`400`, `403`, undecodable body).
    case rejected(statusCode: Int, reasonCode: String?)
}

/// Shared classifier mapping raw HTTP `(statusCode, body, retryAfterHeader)` onto
/// `FolderPhotoRouteOutcome<T>` for `/app/devices/ingest/folder/photos/*` routes.
public nonisolated enum FolderPhotoHTTPClassifier {
    public static func classify<T: Decodable & Sendable>(
        statusCode: Int,
        body: Data,
        retryAfterHeader: String? = nil,
        as type: T.Type = T.self
    ) -> FolderPhotoRouteOutcome<T> {
        if (200...299).contains(statusCode) {
            do {
                let decoded = try JSONDecoder().decode(T.self, from: body)
                return .ok(decoded)
            } catch {
                return .rejected(statusCode: statusCode, reasonCode: "invalid_response")
            }
        }
        let reason = FolderPhotoIngestAckParser.parseReasonCode(from: body)
        if statusCode == 404 && reason == "folder_photos_disabled" {
            return .disabled
        }
        if statusCode == 423 || reason == "photos_scan_busy" || statusCode == 429 {
            let retry = retryAfterHeader.flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return .busy(retryAfterSeconds: retry)
        }
        if statusCode == 409 && reason == "photos_scan_restart" {
            return .scanRestart
        }
        if statusCode == 409 && reason == "journal_write_failed" {
            return .transient
        }
        if statusCode == 408 || statusCode >= 500 {
            return .transient
        }
        return .rejected(statusCode: statusCode, reasonCode: reason)
    }
}
