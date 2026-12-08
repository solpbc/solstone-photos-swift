// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Shared photo-collection contract constants mirroring `solstone-journal`
/// `core/crates/solstone-core-format/src/photo_collection.rs` (`client_ingest_authority.json` v15.7.0).
public nonisolated enum PhotoCollectionContract {
    public static let contractVersion = 1
    public static let defaultAppleLibraryCollectionID = "photos_library"
    public static let applePhotoKitProvider = "apple_photokit"
    public static let photosLibraryIngestCapability = "photos_library_ingest"
    public static let folderPhotosCapability = "folder_photos"
    public static let folderPhotosV2Capability = "folder_photos_v2"
    public static let folderPhotosHeaderName = "X-Solstone-Folder-Photos"
    public static let folderPhotosHeaderValue = "2"
    public static let photosLibraryMacCapability = "photos_library_mac"
    public static let preview512MaxEdge = 512
    public static let preview512MaxBytes: UInt64 = 2 * 1024 * 1024
    public static let originalMaxBytes: UInt64 = 64 * 1024 * 1024

    /// Whether a journal's `/api/system/status` capabilities list enables the shared folder-photo path.
    /// Accepts either `folder_photos_v2` (journals isolating older folder clients) or legacy
    /// `folder_photos` (existing explicit-test journals).
    public static func supportsFolderPhotos<S: Sequence>(capabilities: S) -> Bool where S.Element == String {
        capabilities.contains { $0 == folderPhotosV2Capability || $0 == folderPhotosCapability }
    }
}

/// Stable identifier of one photo collection in the journal.
public nonisolated enum PhotoCollectionRef: Codable, Equatable, Hashable, Sendable {
    case library(collectionID: String, provider: String)
    case folder(deviceCID: String, folderID: String)

    public static let defaultAppleLibrary: Self = .library(
        collectionID: PhotoCollectionContract.defaultAppleLibraryCollectionID,
        provider: PhotoCollectionContract.applePhotoKitProvider
    )

    private enum CodingKeys: String, CodingKey {
        case kind
        case collectionID = "collection_id"
        case provider
        case deviceCID = "device_cid"
        case folderID = "folder_id"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "library":
            self = .library(
                collectionID: try c.decode(String.self, forKey: .collectionID),
                provider: try c.decode(String.self, forKey: .provider)
            )
        case "folder":
            self = .folder(
                deviceCID: try c.decode(String.self, forKey: .deviceCID),
                folderID: try c.decode(String.self, forKey: .folderID)
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: c,
                debugDescription: "Unknown photo collection kind: \(kind)"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .library(let collectionID, let provider):
            try c.encode("library", forKey: .kind)
            try c.encode(collectionID, forKey: .collectionID)
            try c.encode(provider, forKey: .provider)
        case .folder(let deviceCID, let folderID):
            try c.encode("folder", forKey: .kind)
            try c.encode(deviceCID, forKey: .deviceCID)
            try c.encode(folderID, forKey: .folderID)
        }
    }
}

/// Isolation policy distinguishing shared libraries from per-folder inventories.
public nonisolated enum PhotoInventoryIsolation: String, Codable, Equatable, Sendable {
    case perDeviceScanSharedCollection = "per_device_scan_shared_collection"
    case deviceFolderScoped = "device_folder_scoped"
}

/// One device's submitted inventory within a photo collection.
public nonisolated struct PhotoInventoryDescriptor: Codable, Equatable, Sendable {
    public let collection: PhotoCollectionRef
    public let submitterCID: String
    public let displayName: String?
    public let isolation: PhotoInventoryIsolation

    public init(
        collection: PhotoCollectionRef,
        submitterCID: String,
        displayName: String? = nil,
        isolation: PhotoInventoryIsolation
    ) {
        self.collection = collection
        self.submitterCID = submitterCID
        self.displayName = displayName
        self.isolation = isolation
    }

    enum CodingKeys: String, CodingKey {
        case collection
        case submitterCID = "submitter_cid"
        case displayName = "display_name"
        case isolation
    }
}

/// Trust level attached to a SHA-256 digest in `PhotoDigestEvidence`.
/// Only `.journalVerifiedOriginal` may extend trash suppression across sources.
public nonisolated enum PhotoDigestTrust: String, Codable, Equatable, Sendable {
    case journalVerifiedOriginal = "journal_verified_original"
    case senderReportedOriginal = "sender_reported_original"
    case journalVerifiedRendition = "journal_verified_rendition"
    case journalVerifiedTransformedPayload = "journal_verified_transformed_payload"
    case journalVerifiedPreview = "journal_verified_preview"

    public var mayExtendCrossSourceSuppression: Bool {
        self == .journalVerifiedOriginal
    }
}

/// One typed SHA-256 digest entry paired with its optional byte count and provenance trust level.
public nonisolated struct PhotoDigestEntry: Codable, Equatable, Sendable {
    public let sha256: String
    public let bytes: UInt64?
    public let trust: PhotoDigestTrust

    public init(sha256: String, bytes: UInt64? = nil, trust: PhotoDigestTrust) {
        self.sha256 = sha256
        self.bytes = bytes
        self.trust = trust
    }
}

/// Resolution state describing how an item's cross-source identity is established.
public nonisolated enum PhotoDigestResolutionState: String, Codable, Equatable, Sendable {
    case resolvedByOriginal = "resolved_by_original"
    case resolvedBySourceAlias = "resolved_by_source_alias"
    case unresolvedPreviewOnly = "unresolved_preview_only"
    case unresolvedTransformedPayload = "unresolved_transformed_payload"
}

/// Kind of image bytes carried or described by a photo rendition.
public nonisolated enum PhotoRenditionKind: String, Codable, Equatable, Sendable {
    case original
    case edited
    case providerTransformed = "provider_transformed"
    case preview
}

/// Identity of a delivered or described photo rendition.
public nonisolated struct PhotoRenditionIdentity: Codable, Equatable, Hashable, Sendable {
    public let renditionKind: PhotoRenditionKind
    public let revision: String?
    public let editID: String?
    public let parentOriginalSHA256: String?
    public let transformReason: String?

    public init(
        renditionKind: PhotoRenditionKind,
        revision: String? = nil,
        editID: String? = nil,
        parentOriginalSHA256: String? = nil,
        transformReason: String? = nil
    ) {
        self.renditionKind = renditionKind
        self.revision = revision
        self.editID = editID
        self.parentOriginalSHA256 = parentOriginalSHA256
        self.transformReason = transformReason
    }

    enum CodingKeys: String, CodingKey {
        case renditionKind = "rendition_kind"
        case revision
        case editID = "edit_id"
        case parentOriginalSHA256 = "parent_original_sha256"
        case transformReason = "transform_reason"
    }
}

/// Cross-source digest evidence bundle attached to photo receipts.
public nonisolated struct PhotoDigestEvidence: Codable, Equatable, Sendable {
    public let original: PhotoDigestEntry?
    public let rendition: PhotoDigestEntry?
    public let preview: PhotoDigestEntry?
    public let resolutionState: PhotoDigestResolutionState

    public init(
        original: PhotoDigestEntry? = nil,
        rendition: PhotoDigestEntry? = nil,
        preview: PhotoDigestEntry? = nil,
        resolutionState: PhotoDigestResolutionState
    ) {
        self.original = original
        self.rendition = rendition
        self.preview = preview
        self.resolutionState = resolutionState
    }

    /// Only a journal-verified digest of unmodified original bytes can extend erase suppression
    /// across independent sources.
    public var allowsCrossSourceTrashSuppression: Bool {
        self.original?.trust == .journalVerifiedOriginal
    }

    enum CodingKeys: String, CodingKey {
        case original
        case rendition
        case preview
        case resolutionState = "resolution_state"
    }
}

/// Durable segment coordinate recorded by photo acknowledgments.
public nonisolated struct PhotoSegmentCoordinate: Codable, Equatable, Sendable {
    public let day: String
    public let stream: String
    public let segment: String

    public init(day: String, stream: String, segment: String) {
        self.day = day
        self.stream = stream
        self.segment = segment
    }
}

/// Metadata activity acknowledgment. Enforces the invariant that `releases_pending_pixels` is
/// always `false` at decode time so a metadata ACK can never release pending pixel work.
public nonisolated struct PhotoMetadataAck: Codable, Equatable, Sendable {
    public let ackKind: String
    public let collection: PhotoCollectionRef
    public let eventsAccepted: Int
    public let pendingPixelsRemaining: Int
    public let releasesPendingPixels: Bool
    public let segment: PhotoSegmentCoordinate

    public init(
        collection: PhotoCollectionRef,
        eventsAccepted: Int,
        pendingPixelsRemaining: Int,
        segment: PhotoSegmentCoordinate
    ) {
        self.ackKind = "metadata_activity"
        self.collection = collection
        self.eventsAccepted = eventsAccepted
        self.pendingPixelsRemaining = pendingPixelsRemaining
        self.releasesPendingPixels = false
        self.segment = segment
    }

    enum CodingKeys: String, CodingKey {
        case ackKind = "ack_kind"
        case collection
        case eventsAccepted = "events_accepted"
        case pendingPixelsRemaining = "pending_pixels_remaining"
        case releasesPendingPixels = "releases_pending_pixels"
        case segment
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ackKind = try c.decode(String.self, forKey: .ackKind)
        guard ackKind == "metadata_activity" else {
            throw DecodingError.dataCorruptedError(
                forKey: .ackKind,
                in: c,
                debugDescription: "Expected metadata_activity ack_kind, got \(ackKind)"
            )
        }
        let releases = try c.decode(Bool.self, forKey: .releasesPendingPixels)
        guard !releases else {
            throw DecodingError.dataCorruptedError(
                forKey: .releasesPendingPixels,
                in: c,
                debugDescription: "metadata_activity ACK must never set releases_pending_pixels = true"
            )
        }
        self.ackKind = ackKind
        self.collection = try c.decode(PhotoCollectionRef.self, forKey: .collection)
        self.eventsAccepted = try c.decode(Int.self, forKey: .eventsAccepted)
        self.pendingPixelsRemaining = try c.decode(Int.self, forKey: .pendingPixelsRemaining)
        self.releasesPendingPixels = false
        self.segment = try c.decode(PhotoSegmentCoordinate.self, forKey: .segment)
    }
}

/// Source-native identifier alias. Provider cloud identifiers (such as `PHCloudIdentifier`) are
/// opaque strings and are never split or parsed.
public nonisolated enum PhotoSourceAlias: Codable, Equatable, Hashable, Sendable {
    case libraryAsset(collectionID: String, submitterCID: String, localID: String)
    case appleCloud(cloudID: String)
    case folderItem(deviceCID: String, folderID: String, itemID: String)
    case importRecord(importID: String, memberPath: String)
    case other(kind: String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case collectionID = "collection_id"
        case submitterCID = "submitter_cid"
        case localID = "local_id"
        case cloudID = "cloud_id"
        case deviceCID = "device_cid"
        case folderID = "folder_id"
        case itemID = "item_id"
        case importID = "import_id"
        case memberPath = "member_path"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "library_asset":
            self = .libraryAsset(
                collectionID: try c.decode(String.self, forKey: .collectionID),
                submitterCID: try c.decode(String.self, forKey: .submitterCID),
                localID: try c.decode(String.self, forKey: .localID)
            )
        case "apple_cloud":
            self = .appleCloud(cloudID: try c.decode(String.self, forKey: .cloudID))
        case "folder_item":
            self = .folderItem(
                deviceCID: try c.decode(String.self, forKey: .deviceCID),
                folderID: try c.decode(String.self, forKey: .folderID),
                itemID: try c.decode(String.self, forKey: .itemID)
            )
        case "import_record":
            self = .importRecord(
                importID: try c.decode(String.self, forKey: .importID),
                memberPath: try c.decode(String.self, forKey: .memberPath)
            )
        default:
            self = .other(kind: kind)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .libraryAsset(let collectionID, let submitterCID, let localID):
            try c.encode("library_asset", forKey: .kind)
            try c.encode(collectionID, forKey: .collectionID)
            try c.encode(submitterCID, forKey: .submitterCID)
            try c.encode(localID, forKey: .localID)
        case .appleCloud(let cloudID):
            try c.encode("apple_cloud", forKey: .kind)
            try c.encode(cloudID, forKey: .cloudID)
        case .folderItem(let deviceCID, let folderID, let itemID):
            try c.encode("folder_item", forKey: .kind)
            try c.encode(deviceCID, forKey: .deviceCID)
            try c.encode(folderID, forKey: .folderID)
            try c.encode(itemID, forKey: .itemID)
        case .importRecord(let importID, let memberPath):
            try c.encode("import_record", forKey: .kind)
            try c.encode(importID, forKey: .importID)
            try c.encode(memberPath, forKey: .memberPath)
        case .other(let kind):
            try c.encode(kind, forKey: .kind)
        }
    }
}

/// Non-copy outcome reported when a device cannot upload pixels for a leased wanted item.
public nonisolated enum PhotoWantedNonCopyStatus: String, Codable, Equatable, Sendable {
    case gone
    case notPresent = "not_present"
    case cloudWaiting = "cloud_waiting"
    case icloudWaiting = "icloud_waiting"
    case revisionChanged = "revision_changed"
    case unavailable
    case unsupportedOriginal = "unsupported_original"

    /// Canonical status normalizing legacy `icloud_waiting` to `cloud_waiting`.
    public var canonical: Self {
        self == .icloudWaiting ? .cloudWaiting : self
    }
}

/// Non-copy report emitted for an unavailable, cloud-waiting, or deleted wanted item.
public nonisolated struct PhotoNonCopyReport: Codable, Equatable, Sendable {
    public let collection: PhotoCollectionRef
    public let candidateID: String
    public let submitterLocalID: String?
    public let wantedRevision: String
    public let status: PhotoWantedNonCopyStatus
    public let currentRevision: String?
    public let detail: String?

    public init(
        collection: PhotoCollectionRef,
        candidateID: String,
        submitterLocalID: String? = nil,
        wantedRevision: String,
        status: PhotoWantedNonCopyStatus,
        currentRevision: String? = nil,
        detail: String? = nil
    ) {
        self.collection = collection
        self.candidateID = candidateID
        self.submitterLocalID = submitterLocalID
        self.wantedRevision = wantedRevision
        self.status = status
        self.currentRevision = currentRevision
        self.detail = detail
    }

    enum CodingKeys: String, CodingKey {
        case collection
        case candidateID = "candidate_id"
        case submitterLocalID = "submitter_local_id"
        case wantedRevision = "wanted_revision"
        case status
        case currentRevision = "current_revision"
        case detail
    }
}

/// Wanted item shape from the shared photo-collection contract (`v15.7.0`).
public nonisolated struct PhotoWantedContractItem: Codable, Equatable, Sendable {
    public let candidateID: String
    public let submitterLocalID: String?
    public let cloudID: String?
    public let relativePath: String?
    public let capturedAt: String?
    public let reasonKind: String
    public let deliveryMode: String
    public let maxEdge: Int?
    public let maxBytes: UInt64?
    public let selectionRevision: String
    public let wantedRevision: String
    public let leaseExpiresAt: String?
    public let canReportGone: Bool

    public init(
        candidateID: String,
        submitterLocalID: String? = nil,
        cloudID: String? = nil,
        relativePath: String? = nil,
        capturedAt: String? = nil,
        reasonKind: String,
        deliveryMode: String,
        maxEdge: Int? = nil,
        maxBytes: UInt64? = nil,
        selectionRevision: String,
        wantedRevision: String,
        leaseExpiresAt: String? = nil,
        canReportGone: Bool
    ) {
        self.candidateID = candidateID
        self.submitterLocalID = submitterLocalID
        self.cloudID = cloudID
        self.relativePath = relativePath
        self.capturedAt = capturedAt
        self.reasonKind = reasonKind
        self.deliveryMode = deliveryMode
        self.maxEdge = maxEdge
        self.maxBytes = maxBytes
        self.selectionRevision = selectionRevision
        self.wantedRevision = wantedRevision
        self.leaseExpiresAt = leaseExpiresAt
        self.canReportGone = canReportGone
    }

    enum CodingKeys: String, CodingKey {
        case candidateID = "candidate_id"
        case submitterLocalID = "submitter_local_id"
        case cloudID = "cloud_id"
        case relativePath = "relative_path"
        case capturedAt = "captured_at"
        case reasonKind = "reason_kind"
        case deliveryMode = "delivery_mode"
        case maxEdge = "max_edge"
        case maxBytes = "max_bytes"
        case selectionRevision = "selection_revision"
        case wantedRevision = "wanted_revision"
        case leaseExpiresAt = "lease_expires_at"
        case canReportGone = "can_report_gone"
    }
}

/// Per-device attention entry carried on shared Apple library status snapshots.
public nonisolated struct PhotoPerDeviceAttention: Codable, Equatable, Sendable {
    public let cid: String
    public let name: String?
    public let deviceKind: String
    public let accessState: String
    public let connected: Bool?
    public let waitingOnDevice: Int?
    public let attentionCode: String?

    public init(
        cid: String,
        name: String? = nil,
        deviceKind: String,
        accessState: String,
        connected: Bool? = nil,
        waitingOnDevice: Int? = nil,
        attentionCode: String? = nil
    ) {
        self.cid = cid
        self.name = name
        self.deviceKind = deviceKind
        self.accessState = accessState
        self.connected = connected
        self.waitingOnDevice = waitingOnDevice
        self.attentionCode = attentionCode
    }

    enum CodingKeys: String, CodingKey {
        case cid
        case name
        case deviceKind = "device_kind"
        case accessState = "access_state"
        case connected
        case waitingOnDevice = "waiting_on_device"
        case attentionCode = "attention_code"
    }
}
