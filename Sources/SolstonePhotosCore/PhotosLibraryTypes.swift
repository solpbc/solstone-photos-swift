// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import Foundation

/// Wire-compatible album membership entry sent during metadata-only scan.
public nonisolated struct PhotosAlbumRef: Codable, Equatable, Sendable {
    public let id: String
    /// `"user"` or `"smart"`.
    public let kind: String
    public let subtype: Int
    public let title: String?

    public init(id: String, kind: String, subtype: Int, title: String?) {
        self.id = id
        self.kind = kind
        self.subtype = subtype
        self.title = title
    }
}

/// Wire-compatible smart-album catalog entry sent at scan start.
public nonisolated struct PhotosSmartAlbumEntry: Codable, Equatable, Sendable {
    public let id: String
    public let subtype: Int
    public let title: String?
    public let count: Int

    public init(id: String, subtype: Int, title: String?, count: Int) {
        self.id = id
        self.subtype = subtype
        self.title = title
        self.count = count
    }
}

/// Camera GPS coordinates from PhotoKit metadata (never pixel bytes).
public nonisolated struct PhotosAssetLocation: Codable, Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let horizontalAccuracy: Double?
    public let altitude: Double?

    public init(
        latitude: Double,
        longitude: Double,
        horizontalAccuracy: Double?,
        altitude: Double?
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.altitude = altitude
    }
}

/// Extended optional asset metadata (never pixel bytes).
public nonisolated struct PhotosAssetExtended: Codable, Equatable, Sendable {
    public let caption: String?
    public let keywords: [String]
    public let rating: Double?
    public let uti: String?
    public let originalFilename: String?

    public init(
        caption: String?,
        keywords: [String],
        rating: Double?,
        uti: String?,
        originalFilename: String?
    ) {
        self.caption = caption
        self.keywords = keywords
        self.rating = rating
        self.uti = uti
        self.originalFilename = originalFilename
    }
}

/// One metadata-only scanned library asset row. Never carries pixel bytes.
/// Hidden assets are excluded before row construction.
public nonisolated struct PhotosScanAssetRow: Codable, Equatable, Sendable {
    public let id: String
    public let cloudId: String?
    public let capturedAt: String?
    public let modifiedAt: String?
    public let mediaType: String
    public let width: Int?
    public let height: Int?
    public let duration: Double?
    public let favorite: Bool
    public let hidden: Bool
    public let edited: Bool
    public let screenshot: Bool
    public let livePhoto: Bool
    public let panorama: Bool
    public let hdr: Bool
    public let depth: Bool
    public let burstIdentifier: String?
    public let representsBurst: Bool
    public let burstSelection: UInt
    public let sourceType: String?
    public let location: PhotosAssetLocation?
    public let albums: [PhotosAlbumRef]
    public let extended: PhotosAssetExtended?

    public init(
        id: String,
        cloudId: String?,
        capturedAt: String?,
        modifiedAt: String?,
        mediaType: String,
        width: Int?,
        height: Int?,
        duration: Double?,
        favorite: Bool,
        hidden: Bool,
        edited: Bool,
        screenshot: Bool,
        livePhoto: Bool,
        panorama: Bool,
        hdr: Bool,
        depth: Bool,
        burstIdentifier: String?,
        representsBurst: Bool,
        burstSelection: UInt,
        sourceType: String? = nil,
        location: PhotosAssetLocation?,
        albums: [PhotosAlbumRef],
        extended: PhotosAssetExtended?
    ) {
        self.id = id
        self.cloudId = cloudId
        self.capturedAt = capturedAt
        self.modifiedAt = modifiedAt
        self.mediaType = mediaType
        self.width = width
        self.height = height
        self.duration = duration
        self.favorite = favorite
        self.hidden = hidden
        self.edited = edited
        self.screenshot = screenshot
        self.livePhoto = livePhoto
        self.panorama = panorama
        self.hdr = hdr
        self.depth = depth
        self.burstIdentifier = burstIdentifier
        self.representsBurst = representsBurst
        self.burstSelection = burstSelection
        self.sourceType = sourceType
        self.location = location
        self.albums = albums
        self.extended = extended
    }
}

/// Summary returned after completing a full metadata-only scan.
public nonisolated struct PhotosFullScanSummary: Equatable, Sendable {
    public let totalItems: Int
    public let earliestItemAt: String?
    public let changeToken: Data?

    public init(totalItems: Int, earliestItemAt: String?, changeToken: Data?) {
        self.totalItems = totalItems
        self.earliestItemAt = earliestItemAt
        self.changeToken = changeToken
    }
}

/// Result of querying incremental `PHPersistentChangeToken` metadata deltas.
public nonisolated enum PhotosMetadataChanges: Equatable, Sendable {
    /// One page of changes. `more` is true when history continues past `token`, so the
    /// caller should read again once this page is delivered.
    case delta(addedOrUpdated: [PhotosScanAssetRow], removedIDs: [String], token: Data?, more: Bool = false)
    case expired(reason: String)
    /// A single change touches more assets than one request carries.
    case tooLarge(changedCount: Int)
    case cancelled
    case failed(domain: String, code: Int, summary: String)

    public static let expired: Self = .expired(reason: PhotoKitChangeExpiryReason.tokenExpired.rawValue)
}

/// Result of exporting a reduced 512 px JPEG copy for one wanted asset.
public nonisolated enum PhotosCopyExportResult: Equatable, Sendable {
    case jpeg(Data)
    case missingOnDevice
    case icloudWaiting
    case failed
}

/// Journal acknowledgement of a copy or a non-copy status report.
public nonisolated enum PhotosCopyReceipt: Equatable, Sendable {
    case received
    case landed
    case alreadyReceived
    case leftOut(reason: String)
    case acknowledgedGone
    case deferred
    case gone
    case icloudWaiting

    private struct Reply: Decodable, Sendable {
        let status: String?
        let reason: String?
        let ok: Bool?
        let day: String?
        let stream: String?
        let segment: String?
        let receiptID: String?
        let duplicate: Bool?

        enum CodingKeys: String, CodingKey {
            case status, reason, ok, day, stream, segment, duplicate
            case receiptID = "receipt_id"
        }
    }

    public static func decode(_ data: Data, submittedStatus: String) throws -> Self {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        switch (submittedStatus, reply.status) {
        case ("ok", "received"):
            guard reply.day?.isEmpty == false, reply.stream == "photos",
                  reply.segment?.isEmpty == false, reply.receiptID?.isEmpty == false
            else { throw PhotosLibraryTransportError.decodeFailed }
            return reply.duplicate == true ? .alreadyReceived : .received
        case ("ok", "landed"): return .landed
        case ("ok", "already_received"): return .alreadyReceived
        case ("ok", "left_out"):
            guard let reason = reply.reason else { throw PhotosLibraryTransportError.decodeFailed }
            return .leftOut(reason: reason)
        case ("gone", "gone") where reply.ok == true: return .gone
        case ("gone", nil) where reply.ok == true: return .acknowledgedGone
        case ("icloud_waiting", nil), ("icloud_waiting", "icloud_waiting"):
            guard reply.ok == true else { throw PhotosLibraryTransportError.decodeFailed }
            return .icloudWaiting
        case ("gone", "deferred"), ("icloud_waiting", "deferred"):
            guard reply.ok == true else { throw PhotosLibraryTransportError.decodeFailed }
            return .deferred
        default: throw PhotosLibraryTransportError.decodeFailed
        }
    }
}

/// One wanted photo item leased from `/app/devices/photos-library/wanted`.
public nonisolated struct PhotosWantedItem: Codable, Equatable, Sendable {
    public let assetID: String
    public let cloudID: String?
    public let maxEdge: Int
    public let capturedAt: String?
    public let reasonKind: String
    public var canReportGone: Bool?

    public init(
        assetID: String,
        cloudID: String?,
        maxEdge: Int,
        capturedAt: String?,
        reasonKind: String,
        canReportGone: Bool? = nil
    ) {
        self.assetID = assetID
        self.cloudID = cloudID
        self.maxEdge = maxEdge
        self.capturedAt = capturedAt
        self.reasonKind = reasonKind
        self.canReportGone = canReportGone
    }

    enum CodingKeys: String, CodingKey {
        case assetID = "asset_id"
        case cloudID = "cloud_id"
        case maxEdge = "max_edge"
        case capturedAt = "captured_at"
        case reasonKind = "reason_kind"
        case canReportGone = "can_report_gone"
    }
}

/// Response from `GET /app/devices/photos-library/wanted`.
public nonisolated struct PhotosWantedResponse: Codable, Equatable, Sendable {
    public let paused: Bool
    public let range: String?
    public let wanted: [PhotosWantedItem]
    public let remaining: Int
    public var backpressured: Bool?

    public init(
        paused: Bool,
        range: String?,
        wanted: [PhotosWantedItem],
        remaining: Int,
        backpressured: Bool? = nil
    ) {
        self.paused = paused
        self.range = range
        self.wanted = wanted
        self.remaining = remaining
        self.backpressured = backpressured
    }
}

/// Request body for `POST /app/devices/photos-library/scan/start`.
public nonisolated struct PhotosScanStartPayload: Encodable, Equatable, Sendable {
    public let scanID: UUID?
    public let activate: Bool
    public let deviceName: String
    public let deviceKind: String
    public let accessState: String
    public let totalItems: Int
    public let smartAlbums: [PhotosSmartAlbumEntry]
    public let clientOSMajor: Int?
    public let clientPlatform: String?

    public init(
        scanID: UUID?,
        activate: Bool,
        deviceName: String,
        deviceKind: String,
        accessState: String,
        totalItems: Int,
        smartAlbums: [PhotosSmartAlbumEntry],
        clientOSMajor: Int? = nil,
        clientPlatform: String? = nil
    ) {
        self.scanID = scanID
        self.activate = activate
        self.deviceName = deviceName
        self.deviceKind = deviceKind
        self.accessState = accessState
        self.totalItems = totalItems
        self.smartAlbums = smartAlbums
        self.clientOSMajor = clientOSMajor
        self.clientPlatform = clientPlatform
    }

    enum CodingKeys: String, CodingKey {
        case scanID = "scan_id"
        case deviceName = "device_name"
        case deviceKind = "device_kind"
        case accessState = "access_state"
        case totalItems = "total_items"
        case activate
        case smartAlbums = "smart_albums"
        case clientOSMajor = "client_os_major"
        case clientPlatform = "client_platform"
    }
}

/// Request body for `POST /app/devices/photos-library/scan/batch`.
public nonisolated struct PhotosScanBatchPayload: Encodable, Equatable, Sendable {
    public let scanID: UUID?
    public let batchIndex: Int
    public let rows: [PhotosScanAssetRow]
    public let itemsChecked: Int

    public init(scanID: UUID?, batchIndex: Int, rows: [PhotosScanAssetRow], itemsChecked: Int) {
        self.scanID = scanID
        self.batchIndex = batchIndex
        self.rows = rows
        self.itemsChecked = itemsChecked
    }

    enum CodingKeys: String, CodingKey {
        case scanID = "scan_id"
        case batchIndex = "batch_index"
        case rows
        case itemsChecked = "items_checked"
    }
}

/// Request body for `POST /app/devices/photos-library/scan/finish`.
public nonisolated struct PhotosScanFinishPayload: Encodable, Equatable, Sendable {
    public let scanID: UUID?
    public let itemsChecked: Int
    public let earliestItemAt: String?
    public let accessState: String
    public let icloudWaitingCount: Int

    public init(
        scanID: UUID?,
        itemsChecked: Int,
        earliestItemAt: String?,
        accessState: String,
        icloudWaitingCount: Int
    ) {
        self.scanID = scanID
        self.itemsChecked = itemsChecked
        self.earliestItemAt = earliestItemAt
        self.accessState = accessState
        self.icloudWaitingCount = icloudWaitingCount
    }

    enum CodingKeys: String, CodingKey {
        case scanID = "scan_id"
        case itemsChecked = "items_checked"
        case earliestItemAt = "earliest_item_at"
        case accessState = "access_state"
        case icloudWaitingCount = "icloud_waiting_count"
    }
}

/// Request body for `POST /app/devices/photos-library/scan/changes`.
public nonisolated struct PhotosScanChangesPayload: Encodable, Equatable, Sendable {
    public let addedOrUpdated: [PhotosScanAssetRow]
    public let removedIDs: [String]
    public let smartAlbums: [PhotosSmartAlbumEntry]?
    public let accessState: String
    public let icloudWaitingCount: Int
    public let clientOSMajor: Int?
    public let clientPlatform: String?

    public init(
        addedOrUpdated: [PhotosScanAssetRow],
        removedIDs: [String],
        smartAlbums: [PhotosSmartAlbumEntry]?,
        accessState: String,
        icloudWaitingCount: Int,
        clientOSMajor: Int? = nil,
        clientPlatform: String? = nil
    ) {
        self.addedOrUpdated = addedOrUpdated
        self.removedIDs = removedIDs
        self.smartAlbums = smartAlbums
        self.accessState = accessState
        self.icloudWaitingCount = icloudWaitingCount
        self.clientOSMajor = clientOSMajor
        self.clientPlatform = clientPlatform
    }

    enum CodingKeys: String, CodingKey {
        case addedOrUpdated = "added_or_updated"
        case removedIDs = "removed_ids"
        case smartAlbums = "smart_albums"
        case accessState = "access_state"
        case icloudWaitingCount = "icloud_waiting_count"
        case clientOSMajor = "client_os_major"
        case clientPlatform = "client_platform"
    }
}

/// Request body for `POST /app/devices/photos-library/status`.
public nonisolated struct PhotosDeviceStatusPayload: Encodable, Equatable, Sendable {
    public let deviceName: String
    public let deviceKind: String
    public let accessState: String
    public let icloudWaitingCount: Int
    public let scanPaused: Bool
    public let sourceEnabled: Bool?

    public init(
        deviceName: String,
        deviceKind: String,
        accessState: String,
        icloudWaitingCount: Int,
        scanPaused: Bool,
        sourceEnabled: Bool? = nil
    ) {
        self.deviceName = deviceName
        self.deviceKind = deviceKind
        self.accessState = accessState
        self.icloudWaitingCount = icloudWaitingCount
        self.scanPaused = scanPaused
        self.sourceEnabled = sourceEnabled
    }

    enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case deviceKind = "device_kind"
        case accessState = "access_state"
        case icloudWaitingCount = "icloud_waiting_count"
        case scanPaused = "scan_paused"
        case sourceEnabled = "source_enabled"
    }
}

/// Request body for `POST /app/devices/photos-library/copy`.
public nonisolated struct PhotosCopyUploadPayload: Encodable, Equatable, Sendable {
    public let assetID: String
    public let cloudID: String?
    /// `"ok"`, `"gone"`, or `"icloud_waiting"`.
    public let status: String
    public let jpegBase64: String?
    public let receiptMode: String?

    public init(
        assetID: String,
        cloudID: String?,
        status: String,
        jpegBase64: String?,
        receiptMode: String?
    ) {
        self.assetID = assetID
        self.cloudID = cloudID
        self.status = status
        self.jpegBase64 = jpegBase64
        self.receiptMode = receiptMode
    }

    enum CodingKeys: String, CodingKey {
        case assetID = "asset_id"
        case cloudID = "cloud_id"
        case status
        case jpegBase64 = "jpeg_base64"
        case receiptMode = "receipt_mode"
    }
}

/// Capability and source wire constants for the Photos Library source.
public nonisolated enum PhotosLibraryWire {
    public static let sourceKey = "photos"
    public static let capability = "photos_library"
    public static let macCapability = "photos_library_mac"
    public static let scanBatchSize = 250
    public static let maxDeltaRowsForChanges = 2_000
    public static let maxDeltaDeletedForChanges = 8_000
    public static let maxDeltaBytesForChanges = 4 * 1024 * 1024
    public static let wantedBatchLimit = 20
    public static let copyMaxEdge = 512
    public static let copyJpegQuality: CGFloat = 0.85

    public static func accessString(_ access: PhotosAccessState) -> String {
        switch access {
        case .full: "authorized"
        case .limited: "limited"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "not_determined"
        }
    }
}
