// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Thread-safe I/O counters tracking header reads, sidecar reads, full reads, original hashes,
/// remote hydrations, and copy preparations across Apple folder-photo edges.
public nonisolated final class FolderPhotoIOCounters: @unchecked Sendable {
    // why: NSLock serializes all counter increments and snapshot reads across worker tasks.
    private let lock = NSLock()
    private var snapshotValue = FolderPhotoIOSnapshot()

    public init() {}

    public func recordHeaderRead(bytes: UInt64) {
        self.lock.withLock {
            self.snapshotValue.headerReads &+= 1
            self.snapshotValue.headerBytes &+= bytes
        }
    }

    public func recordSidecarRead(bytes: UInt64) {
        self.lock.withLock {
            self.snapshotValue.sidecarReads &+= 1
            self.snapshotValue.sidecarBytes &+= bytes
        }
    }

    public func recordFullRead() {
        self.lock.withLock { self.snapshotValue.fullReads &+= 1 }
    }

    public func recordOriginalHash() {
        self.lock.withLock { self.snapshotValue.originalHashes &+= 1 }
    }

    public func recordRemoteHydration() {
        self.lock.withLock { self.snapshotValue.remoteHydrations &+= 1 }
    }

    public func recordPreviewPreparation() {
        self.lock.withLock { self.snapshotValue.previewPreparations &+= 1 }
    }

    public func recordOriginalPreparation() {
        self.lock.withLock { self.snapshotValue.originalPreparations &+= 1 }
    }

    public func snapshot() -> FolderPhotoIOSnapshot {
        self.lock.withLock { self.snapshotValue }
    }
}

/// Immutable point-in-time snapshot of `FolderPhotoIOCounters`.
public nonisolated struct FolderPhotoIOSnapshot: Equatable, Sendable {
    public var headerReads: UInt64
    public var headerBytes: UInt64
    public var sidecarReads: UInt64
    public var sidecarBytes: UInt64
    public var fullReads: UInt64
    public var originalHashes: UInt64
    public var remoteHydrations: UInt64
    public var previewPreparations: UInt64
    public var originalPreparations: UInt64

    public init(
        headerReads: UInt64 = 0,
        headerBytes: UInt64 = 0,
        sidecarReads: UInt64 = 0,
        sidecarBytes: UInt64 = 0,
        fullReads: UInt64 = 0,
        originalHashes: UInt64 = 0,
        remoteHydrations: UInt64 = 0,
        previewPreparations: UInt64 = 0,
        originalPreparations: UInt64 = 0
    ) {
        self.headerReads = headerReads
        self.headerBytes = headerBytes
        self.sidecarReads = sidecarReads
        self.sidecarBytes = sidecarBytes
        self.fullReads = fullReads
        self.originalHashes = originalHashes
        self.remoteHydrations = remoteHydrations
        self.previewPreparations = previewPreparations
        self.originalPreparations = originalPreparations
    }
}

/// Stable POSIX `(device, inode)` pair used to track renames without reading file bytes.
public nonisolated struct FolderPhotoInode: Codable, Equatable, Hashable, Sendable {
    public var device: UInt64
    public var inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

/// Platform-neutral stat result for one photo file inside a watched folder.
public nonisolated enum FolderPhotoFileStat: Equatable, Sendable {
    case present(
        inode: FolderPhotoInode?,
        sizeBytes: UInt64,
        mtimeMs: Int64,
        resident: Bool,
        isPlaceholder: Bool
    )
    case missing
    case unmounted
    case unavailable
}

/// Result of bounded header (+ optional sidecar) inspection by the platform edge.
public nonisolated enum FolderPhotoEdgeMetadataResult: Equatable, Sendable {
    case extracted(ExtractedFolderPhotoMetadata)
    case cloudOnly
    case notSupportedStill
    case unavailable
}

/// Failure modes when preparing pixels for a leased wanted item.
public nonisolated enum FolderPhotoPrepareFailure: Error, Equatable, Sendable {
    case missing
    case unmounted
    case cloudWaiting
    case unsupportedOriginal
    case exceedsMaxBytes
    case decodeFailed
    case unavailable
}

/// Prepared pixel payload returned by a platform edge for upload on `source = "photos"`.
public nonisolated struct FolderPhotoPreparedPayload: Equatable, Sendable {
    public let bytes: Data
    public let originalSHA256: String?
    /// True when the edge downloaded this cloud-only file during preparation, signaling the
    /// adapter to release/evict the local download once matching `PixelReceiptAck(.delivered)` lands.
    public let downloadedFromCloud: Bool

    public init(bytes: Data, originalSHA256: String? = nil, downloadedFromCloud: Bool = false) {
        self.bytes = bytes
        self.originalSHA256 = originalSHA256
        self.downloadedFromCloud = downloadedFromCloud
    }
}

/// Platform-specific file edge implemented separately for macOS and iOS/iPadOS (and mocked in tests).
/// Keeps native bookmarks, `SF_DATALESS` handling, `O_NOFOLLOW_ANY`, and iCloud downloads at the edge.
public nonisolated protocol FolderPhotoEdge: Sendable {
    func statPhoto(relativePath: String) -> FolderPhotoFileStat
    func inspectMetadata(
        relativePath: String,
        sidecarPath: String?,
        sidecarState: PhotoSidecarPairingState,
        allowRemote: Bool
    ) -> FolderPhotoEdgeMetadataResult
    func preparePreview512(
        relativePath: String,
        maxEdge: Int,
        maxBytes: UInt64,
        allowRemote: Bool
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure>
    func readOriginalForUpload(
        relativePath: String,
        maxBytes: UInt64,
        allowRemote: Bool
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure>
}

/// One walked file fed into `FolderPhotoSyncState` from the platform's existing folder walk.
public nonisolated struct FolderPhotoWalkedFile: Equatable, Sendable {
    public var relativePath: String
    public var inode: FolderPhotoInode?
    public var sizeBytes: UInt64
    public var mtimeMs: Int64
    public var isPlaceholder: Bool
    public var isScreenshot: Bool

    public init(
        relativePath: String,
        inode: FolderPhotoInode? = nil,
        sizeBytes: UInt64,
        mtimeMs: Int64,
        isPlaceholder: Bool = false,
        isScreenshot: Bool = false
    ) {
        self.relativePath = relativePath
        self.inode = inode
        self.sizeBytes = sizeBytes
        self.mtimeMs = mtimeMs
        self.isPlaceholder = isPlaceholder
        self.isScreenshot = isScreenshot
    }
}

/// One bounded metadata probe planned by `FolderPhotoSyncState.planMetadataProbes`.
public nonisolated struct FolderPhotoMetadataProbeRequest: Equatable, Sendable {
    public var relativePath: String
    public var sidecarPath: String?
    public var sidecarState: PhotoSidecarPairingState

    public init(relativePath: String, sidecarPath: String?, sidecarState: PhotoSidecarPairingState) {
        self.relativePath = relativePath
        self.sidecarPath = sidecarPath
        self.sidecarState = sidecarState
    }
}

/// Output of executing one `FolderPhotoMetadataProbeRequest` on the edge.
public nonisolated struct FolderPhotoMetadataProbeResult: Equatable, Sendable {
    public var relativePath: String
    public var outcome: FolderPhotoEdgeMetadataResult

    public init(relativePath: String, outcome: FolderPhotoEdgeMetadataResult) {
        self.relativePath = relativePath
        self.outcome = outcome
    }
}

/// Pre-existing file held out when an existing folder opts in prospectively without history.
public nonisolated struct FolderPhotoPreOptInEntry: Codable, Equatable, Hashable, Sendable {
    public var relPath: String
    public var inode: FolderPhotoInode?

    public init(relPath: String, inode: FolderPhotoInode? = nil) {
        self.relPath = relPath
        self.inode = inode
    }

    enum CodingKeys: String, CodingKey {
        case relPath = "rel_path"
        case inode
    }
}

/// Cached header-rejection entry `(sizeBytes, mtimeMs)` avoiding repeat reads of corrupt/non-still files.
public nonisolated struct FolderPhotoFileStamp: Codable, Equatable, Hashable, Sendable {
    public var sizeBytes: UInt64
    public var mtimeMs: Int64

    public init(sizeBytes: UInt64, mtimeMs: Int64) {
        self.sizeBytes = sizeBytes
        self.mtimeMs = mtimeMs
    }

    enum CodingKeys: String, CodingKey {
        case sizeBytes = "size_bytes"
        case mtimeMs = "mtime_ms"
    }
}

/// Persisted tracking record for one discovered photo candidate inside a watched folder.
/// Contains zero journal or device identity.
public nonisolated struct FolderPhotoTrackedItem: Codable, Equatable, Sendable {
    public var candidateID: String
    public var relPath: String
    public var inode: FolderPhotoInode?
    public var sizeBytes: UInt64
    public var mtimeMs: Int64
    public var sidecarPath: String?
    public var sidecarSig: String?
    public var revision: String
    public var edited: Bool
    public var candidate: FolderPhotoCandidate
    public var syncedRevision: String?
    public var syncedRelPath: String?
    public var syncedAvailability: PhotoCloudAvailability?
    public var deferredPostOptIn: Bool
    public var reprobeRequired: Bool

    public init(
        candidateID: String,
        relPath: String,
        inode: FolderPhotoInode?,
        sizeBytes: UInt64,
        mtimeMs: Int64,
        sidecarPath: String?,
        sidecarSig: String?,
        revision: String,
        edited: Bool,
        candidate: FolderPhotoCandidate,
        syncedRevision: String? = nil,
        syncedRelPath: String? = nil,
        syncedAvailability: PhotoCloudAvailability? = nil,
        deferredPostOptIn: Bool = false,
        reprobeRequired: Bool = false
    ) {
        self.candidateID = candidateID
        self.relPath = relPath
        self.inode = inode
        self.sizeBytes = sizeBytes
        self.mtimeMs = mtimeMs
        self.sidecarPath = sidecarPath
        self.sidecarSig = sidecarSig
        self.revision = revision
        self.edited = edited
        self.candidate = candidate
        self.syncedRevision = syncedRevision
        self.syncedRelPath = syncedRelPath
        self.syncedAvailability = syncedAvailability
        self.deferredPostOptIn = deferredPostOptIn
        self.reprobeRequired = reprobeRequired
    }

    enum CodingKeys: String, CodingKey {
        case candidateID = "candidate_id"
        case relPath = "rel_path"
        case inode
        case sizeBytes = "size_bytes"
        case mtimeMs = "mtime_ms"
        case sidecarPath = "sidecar_path"
        case sidecarSig = "sidecar_sig"
        case revision
        case edited
        case candidate
        case syncedRevision = "synced_revision"
        case syncedRelPath = "synced_rel_path"
        case syncedAvailability = "synced_availability"
        case deferredPostOptIn = "deferred_post_opt_in"
        case reprobeRequired = "reprobe_required"
    }
}

/// Active leased wanted item bound to the exact acknowledged file revision it was leased against.
public nonisolated struct FolderPhotoPendingWantedLease: Codable, Equatable, Sendable {
    public var item: PhotoWantedContractItem
    public var boundRevision: String?

    public init(item: PhotoWantedContractItem, boundRevision: String?) {
        self.item = item
        self.boundRevision = boundRevision
    }

    enum CodingKeys: String, CodingKey {
        case item
        case boundRevision = "bound_revision"
    }
}

/// Outcome of preparing one leased wanted item for upload or non-copy reporting.
public nonisolated enum FolderPhotoWantedPreparationOutcome: Equatable, Sendable {
    case nothingToDo
    /// Runtime `collection` (`device_cid`) is not hydrated yet after restart; hydrate via `status`/`wanted` first.
    case needsCollectionHydration
    /// Volume or folder is offline/unmounted; hold the lease without touching disk or reporting gone.
    case holdOffline
    /// Ready to upload to `POST /app/devices/ingest` (`source = "photos"`).
    case upload(
        filename: String,
        bytes: Data,
        metaPhoto: MetaPhotoUpload,
        capturedAt: String?,
        relativePath: String,
        sizeBytes: UInt64,
        mtimeMs: Int64,
        downloadedFromCloud: Bool
    )
    /// Cannot supply pixels for this lease; send `POST /app/devices/ingest/folder/photos/non-copy`.
    case nonCopy(PhotoNonCopyReport)
}

/// Canonical revision-bound watched-folder photo sync state machine shared by macOS and iOS.
///
/// Persists strictly zero journal or device identity (`runtimeCollection`, `lastStatus`,
/// `retryAfterMs`, and `lastReportedAccess` are excluded from `CodingKeys`).
public nonisolated struct FolderPhotoSyncState: Codable, Equatable, Sendable {
    public static let currentSchema = 1

    public var schema: Int
    public var nextSeq: UInt64
    public var items: [String: FolderPhotoTrackedItem]
    public var rejectedHeaders: [String: FolderPhotoFileStamp]
    public var preOptInExcluded: [FolderPhotoPreOptInEntry]
    public var scanCompleted: Bool
    public var needsFullScan: Bool
    /// Persisted activation flag distinguishing explicit owner-initiated device enable/re-enable
    /// (`activate: true`) from routine rescans, `scanOlderPhotoHistory`, `409 photos_scan_restart`,
    /// interrupted-scan retries, or worker restarts (`activate: false`, preserving any journal
    /// `turn_off` tombstone).
    public var pendingActivate: Bool
    /// Persisted flag recording whether initial setup fields (`keep_originals`, `interpretation`,
    /// `facet`, `display_name`) have already been spent for `scan/start`, so setup fields are sent
    /// at most once and never overwrite journal-saved settings on retries or repeat rescans.
    public var initialSetupSent: Bool
    /// Persisted companion flag set `true` alongside `initialSetupSent = true` BEFORE the initial
    /// `scan/start` hits the wire, and cleared once `scan/start` returns `.ok` or a read-only
    /// `/photos/status` probe settles whether the request reached the journal (`never_set_up`
    /// re-arms initial seeding; any other status confirms the collection exists and omits initial fields).
    public var initialSeedUnconfirmed: Bool
    /// Persisted gate set by `scanOlderPhotoHistory()` and cleared ONLY after a complete walk
    /// populates `items` with formerly held-out files. Prevents any sync tick or incomplete walk
    /// from finishing a full scan without older files and leaking them into `scan/changes`.
    public var needsWalkBeforeFullScan: Bool
    public var bootstrapZeroScanPending: Bool
    /// Persisted intent set `true` when `scanOlderPhotoHistory()` is invoked on an existing
    /// opted-in folder; cleared when `status.isPhotoHistoryOptedIn` becomes `true`, or on
    /// `optInExistingFolder`, `prepareNewFolderSetup`, or `restartSetup`.
    public var olderPhotoHistoryScanRequested: Bool
    /// Per-field local dirty flags so explicit changes to one setting emit ONLY that field on
    /// `POST .../configure` and never overwrite unrelated settings saved in the journal dashboard.
    public var interpretationDirty: Bool
    public var keepOriginalsDirty: Bool
    public var pausedDirty: Bool
    public var facetDirty: Bool
    public var displayNameDirty: Bool
    /// Convenience view of whether any per-field local setting is dirty. Setting to `false` clears
    /// all five per-field dirty flags; setting to `true` is avoided in favor of the targeted
    /// `mark*Dirty()` helpers so unrelated journal settings are never overwritten.
    public var hasDirtyConfigFields: Bool {
        self.interpretationDirty
            || self.keepOriginalsDirty
            || self.pausedDirty
            || self.facetDirty
            || self.displayNameDirty
    }
    /// Automatic future-only default (`"none"` only), serialized exclusively as `initial_range: "none"`.
    /// Distinct from explicit `pendingRange` so delayed setup or lost-response retries never overwrite
    /// a range already confirmed in the journal dashboard.
    public var pendingInitialRange: PhotoRangeSpec?
    public var pendingRange: PhotoRangeSpec?
    public var pendingWidenRange: PhotoRangeSpec?
    /// Monotonic counter incremented exclusively by `unlockHistory(range:)` so concurrent
    /// merge logic can distinguish a fresh history unlock from a pre-commit bootstrap `pendingInitialRange`.
    public var historyUnlockGeneration: UInt64
    public var pendingRemovedIDs: Set<String>
    public var pendingWanted: [String: FolderPhotoPendingWantedLease]
    public var recognizedExport: PhotoRecognizedExportHint?

    // MARK: - Runtime-only fields (never persisted to disk)

    public var runtimeCollection: PhotoCollectionRef?
    public var lastStatus: PhotoCollectionStatus?
    public var retryAfterMs: Int64?
    public var lastReportedAccess: String?

    /// Derived completion flag: `true` ONLY after an existing folder's older-file metadata scan
    /// has actually completed (`scanCompleted && !needsFullScan && !needsWalkBeforeFullScan &&
    /// !hasHeldOutPhotoHistory && pendingInitialRange == nil && pendingRange == nil`). Interrupted,
    /// pending, or failed scans never report completion; canceling the journal range picker preserves
    /// the completed scan.
    public var olderPhotoHistoryScanned: Bool {
        self.olderPhotoHistoryScanRequested
            && self.scanCompleted
            && !self.needsFullScan
            && !self.needsWalkBeforeFullScan
            && !self.hasHeldOutPhotoHistory
            && self.pendingInitialRange == nil
            && self.pendingRange == nil
    }

    enum CodingKeys: String, CodingKey {
        case schema
        case nextSeq = "next_seq"
        case items
        case rejectedHeaders = "rejected_headers"
        case preOptInExcluded = "pre_opt_in_excluded"
        case scanCompleted = "scan_completed"
        case needsFullScan = "needs_full_scan"
        case pendingActivate = "pending_activate"
        case initialSetupSent = "initial_setup_sent"
        case initialSeedUnconfirmed = "initial_seed_unconfirmed"
        case needsWalkBeforeFullScan = "needs_walk_before_full_scan"
        case bootstrapZeroScanPending = "bootstrap_zero_scan_pending"
        case olderPhotoHistoryScanRequested = "older_photo_history_scan_requested"
        case interpretationDirty = "interpretation_dirty"
        case keepOriginalsDirty = "keep_originals_dirty"
        case pausedDirty = "paused_dirty"
        case facetDirty = "facet_dirty"
        case displayNameDirty = "display_name_dirty"
        case pendingInitialRange = "pending_initial_range"
        case pendingRange = "pending_range"
        case pendingWidenRange = "pending_widen_range"
        case historyUnlockGeneration = "history_unlock_generation"
        case pendingRemovedIDs = "pending_removed_ids"
        case pendingWanted = "pending_wanted"
        case recognizedExport = "recognized_export"
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case olderPhotoHistoryScanned = "older_photo_history_scanned"
    }

    public init() {
        self.schema = Self.currentSchema
        self.nextSeq = 1
        self.items = [:]
        self.rejectedHeaders = [:]
        self.preOptInExcluded = []
        self.scanCompleted = false
        self.needsFullScan = true
        self.pendingActivate = false
        self.initialSetupSent = false
        self.initialSeedUnconfirmed = false
        self.needsWalkBeforeFullScan = false
        self.bootstrapZeroScanPending = false
        self.olderPhotoHistoryScanRequested = false
        self.interpretationDirty = false
        self.keepOriginalsDirty = false
        self.pausedDirty = false
        self.facetDirty = false
        self.displayNameDirty = false
        self.pendingInitialRange = nil
        self.pendingRange = nil
        self.pendingWidenRange = nil
        self.historyUnlockGeneration = 0
        self.pendingRemovedIDs = []
        self.pendingWanted = [:]
        self.recognizedExport = nil
        self.runtimeCollection = nil
        self.lastStatus = nil
        self.retryAfterMs = nil
        self.lastReportedAccess = nil
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        self.schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? Self.currentSchema
        self.nextSeq = try c.decodeIfPresent(UInt64.self, forKey: .nextSeq) ?? 1
        self.items = try c.decodeIfPresent([String: FolderPhotoTrackedItem].self, forKey: .items) ?? [:]
        self.rejectedHeaders = try c.decodeIfPresent([String: FolderPhotoFileStamp].self, forKey: .rejectedHeaders) ?? [:]
        self.preOptInExcluded = try c.decodeIfPresent([FolderPhotoPreOptInEntry].self, forKey: .preOptInExcluded) ?? []
        let decodedScanCompleted = try c.decodeIfPresent(Bool.self, forKey: .scanCompleted) ?? false
        self.scanCompleted = decodedScanCompleted
        self.needsFullScan = try c.decodeIfPresent(Bool.self, forKey: .needsFullScan) ?? true
        // Pre-0.2.9 persisted state without `pending_activate` (including legacy incomplete scans)
        // ALWAYS defaults to `false`: `activate: false` succeeds for new collections and preserves
        // any journal `turn_off` tombstone until an explicit owner re-enable in the app.
        self.pendingActivate = try c.decodeIfPresent(Bool.self, forKey: .pendingActivate) ?? false
        self.initialSetupSent = try c.decodeIfPresent(Bool.self, forKey: .initialSetupSent) ?? decodedScanCompleted
        self.initialSeedUnconfirmed = try c.decodeIfPresent(Bool.self, forKey: .initialSeedUnconfirmed) ?? false
        self.needsWalkBeforeFullScan = try c.decodeIfPresent(Bool.self, forKey: .needsWalkBeforeFullScan) ?? false
        self.bootstrapZeroScanPending = try c.decodeIfPresent(Bool.self, forKey: .bootstrapZeroScanPending) ?? false
        self.olderPhotoHistoryScanRequested = try c.decodeIfPresent(Bool.self, forKey: .olderPhotoHistoryScanRequested)
            ?? (try legacy.decodeIfPresent(Bool.self, forKey: .olderPhotoHistoryScanned) ?? false)
        self.interpretationDirty = try c.decodeIfPresent(Bool.self, forKey: .interpretationDirty) ?? false
        self.keepOriginalsDirty = try c.decodeIfPresent(Bool.self, forKey: .keepOriginalsDirty) ?? false
        self.pausedDirty = try c.decodeIfPresent(Bool.self, forKey: .pausedDirty) ?? false
        self.facetDirty = try c.decodeIfPresent(Bool.self, forKey: .facetDirty) ?? false
        self.displayNameDirty = try c.decodeIfPresent(Bool.self, forKey: .displayNameDirty) ?? false
        let decodedHistoryGen = try c.decodeIfPresent(UInt64.self, forKey: .historyUnlockGeneration) ?? 0
        var decodedInitialRange = try c.decodeIfPresent(PhotoRangeSpec.self, forKey: .pendingInitialRange)
        var decodedRange = try c.decodeIfPresent(PhotoRangeSpec.self, forKey: .pendingRange)
        // Migrate pre-0.2.7 automatic future-only bootstrap (`pending_range: "none"` with
        // `history_unlock_generation == 0`) to conditional `pendingInitialRange = .newOnly` so an
        // upgraded client's delayed retry never overwrites a range or settings confirmed in the journal.
        if decodedInitialRange == nil && decodedRange == .newOnly && decodedHistoryGen == 0 {
            decodedInitialRange = .newOnly
            decodedRange = nil
        }
        self.pendingInitialRange = decodedInitialRange
        self.pendingRange = decodedRange
        self.pendingWidenRange = try c.decodeIfPresent(PhotoRangeSpec.self, forKey: .pendingWidenRange)
        self.historyUnlockGeneration = decodedHistoryGen
        self.pendingRemovedIDs = try c.decodeIfPresent(Set<String>.self, forKey: .pendingRemovedIDs) ?? []
        self.pendingWanted = try c.decodeIfPresent([String: FolderPhotoPendingWantedLease].self, forKey: .pendingWanted) ?? [:]
        self.recognizedExport = try c.decodeIfPresent(PhotoRecognizedExportHint.self, forKey: .recognizedExport)
        self.runtimeCollection = nil
        self.lastStatus = nil
        self.retryAfterMs = nil
        self.lastReportedAccess = nil
    }

    /// Loads persisted state from JSON bytes, falling back cleanly on corruption or schema mismatch.
    /// Clears `boundRevision` on any persisted wanted lease whose item lacks an acknowledged
    /// `syncedRevision` or requires re-probing, so a saved lease can never bypass re-acknowledgement.
    public static func fromJSONData(_ data: Data) -> FolderPhotoSyncState {
        guard var state = try? JSONDecoder().decode(FolderPhotoSyncState.self, from: data),
              state.schema == Self.currentSchema
        else {
            return FolderPhotoSyncState()
        }
        for cid in Array(state.pendingWanted.keys) {
            let hasValidSync = state.items[cid].map { $0.syncedRevision != nil && !$0.reprobeRequired } ?? false
            if !hasValidSync {
                state.pendingWanted[cid]?.boundRevision = nil
            }
        }
        return state
    }

    /// Serializes state for atomic persistence (sorted keys, zero journal/device identity).
    public func toJSONData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// True when pre-opt-in historical files are still held out from the photo catalog.
    public var hasHeldOutPhotoHistory: Bool {
        !self.preOptInExcluded.isEmpty || self.bootstrapZeroScanPending
    }

    /// True when a full scan is needed AND a fresh complete walk has already populated `items`.
    public var canRunFullScan: Bool {
        self.needsFullScan && !self.needsWalkBeforeFullScan
    }

    /// Runtime view-facing status summary (never persisted).
    public var statusSummary: FolderPhotoStatusSummary? {
        self.lastStatus.map(FolderPhotoStatusSummary.init(status:))
    }

    // MARK: - Lifecycle Mutations

    /// Configures a brand-new folder on a `folder_photos`-capable journal.
    /// Runs a metadata-only full scan leaving `chosen_range` unset (`substate == "choose"`),
    /// so zero photo pixels leave the device until the owner reviews journal estimates.
    public mutating func prepareNewFolderSetup() {
        self.preOptInExcluded.removeAll()
        self.bootstrapZeroScanPending = false
        self.olderPhotoHistoryScanRequested = false
        self.needsFullScan = true
        self.pendingActivate = false
        self.initialSetupSent = false
        self.initialSeedUnconfirmed = false
        self.needsWalkBeforeFullScan = false
        self.lastStatus = nil
        self.clearDirtyConfigFields()
        self.pendingInitialRange = nil
        self.pendingRange = nil
        self.pendingWidenRange = nil
    }

    /// Schedules an explicit owner-initiated device re-enable (`scan/start` with `activate: true`).
    /// Use ONLY for explicit device-side re-enable actions (turning the folder back on, turning the
    /// Photos kind back on, or re-opting in), never for routine rescans, `scanOlderPhotoHistory`,
    /// `409 photos_scan_restart`, or worker retries/restarts.
    public mutating func requestExplicitReenable() {
        self.pendingActivate = true
        self.initialSetupSent = false
        self.initialSeedUnconfirmed = false
        self.needsFullScan = true
        self.needsWalkBeforeFullScan = true
        self.lastStatus = nil
    }

    /// Marks the next full scan as an explicit owner-initiated activation (e.g. toggling photo
    /// selection back on for a configured folder) without forcing an extra walk if one is not needed.
    public mutating func markExplicitActivation() {
        self.pendingActivate = true
        self.initialSetupSent = false
        self.initialSeedUnconfirmed = false
        self.lastStatus = nil
    }

    public mutating func markInterpretationDirty() { self.interpretationDirty = true }
    public mutating func markKeepOriginalsDirty() { self.keepOriginalsDirty = true }
    public mutating func markPausedDirty() { self.pausedDirty = true }
    public mutating func markFacetDirty() { self.facetDirty = true }
    public mutating func markDisplayNameDirty() { self.displayNameDirty = true }

    /// Marks `interpretation` dirty for explicit `configure` ONLY after initial setup metadata has
    /// been spent (`initialSetupSent || scanCompleted`); pre-setup choices travel on initial `scan/start`.
    public mutating func markPostSetupInterpretationDirty() {
        if self.initialSetupSent || self.scanCompleted {
            self.interpretationDirty = true
        }
    }

    /// Marks `keep_originals` dirty for explicit `configure` ONLY after initial setup metadata has
    /// been spent (`initialSetupSent || scanCompleted`); pre-setup choices travel on initial `scan/start`.
    public mutating func markPostSetupKeepOriginalsDirty() {
        if self.initialSetupSent || self.scanCompleted {
            self.keepOriginalsDirty = true
        }
    }

    /// Marks `facet` dirty for explicit `configure` ONLY after initial setup metadata has been spent
    /// (`initialSetupSent || scanCompleted`); pre-setup choices travel on initial `scan/start`.
    public mutating func markPostSetupFacetDirty() {
        if self.initialSetupSent || self.scanCompleted {
            self.facetDirty = true
        }
    }

    /// Marks `display_name` dirty for explicit `configure` ONLY after initial setup metadata has been
    /// spent (`initialSetupSent || scanCompleted`); pre-setup choices travel on initial `scan/start`.
    public mutating func markPostSetupDisplayNameDirty() {
        if self.initialSetupSent || self.scanCompleted {
            self.displayNameDirty = true
        }
    }

    public mutating func clearDirtyConfigFields() {
        self.interpretationDirty = false
        self.keepOriginalsDirty = false
        self.pausedDirty = false
        self.facetDirty = false
        self.displayNameDirty = false
    }

    public mutating func mergeDirtyConfigFields(from other: FolderPhotoSyncState) {
        if other.interpretationDirty { self.interpretationDirty = true }
        if other.keepOriginalsDirty { self.keepOriginalsDirty = true }
        if other.pausedDirty { self.pausedDirty = true }
        if other.facetDirty { self.facetDirty = true }
        if other.displayNameDirty { self.displayNameDirty = true }
    }

    /// Opts an existing configured folder into the shared photo path for future arrivals only.
    /// Captures `(relPath, inode)` of every pre-existing file so renames cannot leak excluded
    /// files into `scan/changes`, and schedules a 0-item bootstrap scan + conditional
    /// `configure(initial_range: "none")`.
    public mutating func optInExistingFolder(existing: [(relPath: String, inode: FolderPhotoInode?)]) {
        var seen = Set<String>()
        self.preOptInExcluded.removeAll()
        for entry in existing where seen.insert(entry.relPath).inserted {
            self.preOptInExcluded.append(FolderPhotoPreOptInEntry(relPath: entry.relPath, inode: entry.inode))
        }
        self.items.removeAll()
        self.pendingRemovedIDs.removeAll()
        self.pendingWanted.removeAll()
        self.scanCompleted = false
        self.needsFullScan = true
        self.pendingActivate = false
        self.initialSetupSent = false
        self.initialSeedUnconfirmed = false
        self.needsWalkBeforeFullScan = false
        self.bootstrapZeroScanPending = true
        self.olderPhotoHistoryScanRequested = false
        self.lastStatus = nil
        self.clearDirtyConfigFields()
        self.pendingInitialRange = .newOnly
        self.pendingRange = nil
        self.pendingWidenRange = nil
    }

    /// Clears held-out pre-opt-in exclusions on an existing opted-in folder and triggers a
    /// **metadata-only** full scan while keeping any journal range untouched (zero older photos leased).
    ///
    /// Safe both before and after the initial 0-item bootstrap completes:
    /// - Clears `bootstrapZeroScanPending` and preserves `pendingInitialRange = .newOnly` iff `!scanCompleted`.
    /// - Retains `deferredPostOptIn = true` on unsynced post-opt-in arrivals so they stay queued for
    ///   `scan/changes` after conditional `configure(initial_range: "none")`, while keeping
    ///   already-synced arrivals in `scan/batches` so the journal retains their prospective-arrival status.
    /// - Sets persisted `needsWalkBeforeFullScan = true` so no sync tick or incomplete walk can run
    ///   `buildFullScan` before a complete walk populates `items` with the formerly excluded files.
    public mutating func scanOlderPhotoHistory() {
        self.preOptInExcluded.removeAll()
        self.bootstrapZeroScanPending = false
        self.olderPhotoHistoryScanRequested = true
        if !self.scanCompleted {
            self.pendingInitialRange = .newOnly
        } else {
            self.pendingInitialRange = nil
        }
        self.pendingRange = nil
        self.pendingWidenRange = nil
        for key in Array(self.items.keys) {
            if self.items[key]?.syncedRevision != nil {
                self.items[key]?.deferredPostOptIn = false
            }
        }
        self.needsFullScan = true
        self.needsWalkBeforeFullScan = true
    }

    /// Programmatically unlocks history with an explicit range (retained for programmatic/integration
    /// callers; native UI uses `scanOlderPhotoHistory()` + journal estimate review).
    public mutating func unlockHistory(range: PhotoRangeSpec) {
        self.preOptInExcluded.removeAll()
        self.bootstrapZeroScanPending = false
        for key in Array(self.items.keys) {
            self.items[key]?.deferredPostOptIn = false
        }
        self.needsFullScan = true
        self.needsWalkBeforeFullScan = true
        self.pendingInitialRange = nil
        self.historyUnlockGeneration &+= 1
        if self.scanCompleted {
            self.pendingWidenRange = range
            self.pendingRange = nil
        } else {
            self.pendingRange = range
            self.pendingWidenRange = nil
        }
    }

    /// Resets server-side sync cursors on new pairing while preserving owner opt-in boundaries
    /// and local candidate IDs. Leaves journal-side `keep_originals`, `interpretation`, and `paused`
    /// untouched unless explicitly dirtied locally.
    public mutating func restartSetup() {
        self.scanCompleted = false
        self.needsFullScan = true
        self.pendingActivate = false
        self.initialSeedUnconfirmed = false
        self.needsWalkBeforeFullScan = false
        self.olderPhotoHistoryScanRequested = false
        self.pendingRemovedIDs.removeAll()
        self.pendingWanted.removeAll()
        self.runtimeCollection = nil
        self.lastStatus = nil
        self.retryAfterMs = nil
        self.lastReportedAccess = nil
        for key in Array(self.items.keys) {
            self.items[key]?.syncedRevision = nil
            self.items[key]?.syncedRelPath = nil
            self.items[key]?.syncedAvailability = nil
            self.items[key]?.reprobeRequired = false
        }
    }

    /// Handles `409 photos_scan_restart` on any route by scheduling a fresh routine full scan
    /// (`pendingActivate = false` so a server-driven rescan never clears a journal `turn_off`
    /// tombstone) and clearing stale server-side sync markers.
    public mutating func handleScanRestart() {
        self.scanCompleted = false
        self.needsFullScan = true
        self.pendingActivate = false
        self.initialSeedUnconfirmed = false
        self.pendingWanted.removeAll()
        for key in Array(self.items.keys) {
            self.items[key]?.syncedRevision = nil
            self.items[key]?.syncedRelPath = nil
            self.items[key]?.syncedAvailability = nil
        }
    }

    /// Records a successful `POST .../scan/start`, hydrating runtime collection identity and
    /// consuming `pendingActivate` immediately so a retry after an interrupted batch/finish
    /// cannot later delete a journal `turn_off` tombstone.
    public mutating func markScanStarted(collection: PhotoCollectionRef, activated: Bool) {
        self.hydrateCollection(collection)
        self.initialSetupSent = true
        self.initialSeedUnconfirmed = false
        if activated {
            self.pendingActivate = false
        }
    }

    /// Hydrates runtime `collection` (`device_cid` + `folder_id`) from any server response.
    public mutating func hydrateCollection(_ collection: PhotoCollectionRef) {
        if (try? collection.validate()) != nil {
            self.runtimeCollection = collection
        }
    }

    /// Hydrates runtime `lastStatus` and `runtimeCollection` from a journal status snapshot.
    public mutating func hydrateStatus(_ status: PhotoCollectionStatus) {
        self.hydrateCollection(status.collection)
        self.lastStatus = status
        if status.isPhotoHistoryOptedIn {
            self.olderPhotoHistoryScanRequested = false
        }
    }

    public func isPreOptInExcluded(_ relPath: String) -> Bool {
        self.preOptInExcluded.contains { $0.relPath == relPath }
    }

    // MARK: - Walk & Bounded Metadata Probe Planning

    /// Plans bounded metadata probes for a completed walk without doing disk I/O.
    /// Tracks renames of `preOptInExcluded` entries by inode so renamed pre-existing files
    /// never leak into photo discovery.
    public mutating func planMetadataProbes(
        allWalkedFiles: [FolderPhotoWalkedFile],
        photoFiles: [FolderPhotoWalkedFile],
        allowRemote: Bool
    ) -> [FolderPhotoMetadataProbeRequest] {
        _ = allowRemote
        let presentPaths = Set(allWalkedFiles.map(\.relativePath))
        let trackedPaths = Set(self.items.values.map(\.relPath))
        for idx in self.preOptInExcluded.indices {
            if presentPaths.contains(self.preOptInExcluded[idx].relPath) { continue }
            if let ino = self.preOptInExcluded[idx].inode,
               let renamed = allWalkedFiles.first(where: { $0.inode == ino && !trackedPaths.contains($0.relativePath) })
            {
                self.preOptInExcluded[idx].relPath = renamed.relativePath
            }
        }

        let sidecars = FolderPhotoMetadataExtractor.pairXMPSidecars(
            relativePaths: allWalkedFiles.map(\.relativePath)
        )
        let walkedByPath = Dictionary(uniqueKeysWithValues: allWalkedFiles.map { ($0.relativePath, $0) })
        let itemsByPath = Dictionary(uniqueKeysWithValues: self.items.values.map { ($0.relPath, $0) })
        let itemsByInode: [FolderPhotoInode: FolderPhotoTrackedItem] = Dictionary(
            self.items.values.compactMap { item in item.inode.map { ($0, item) } },
            uniquingKeysWith: { first, _ in first }
        )

        var requests: [FolderPhotoMetadataProbeRequest] = []
        for file in photoFiles {
            guard !FolderPhotoMetadataConstants.isPhotoLibraryPackagePath(file.relativePath) else { continue }
            guard !self.isPreOptInExcluded(file.relativePath) else { continue }
            guard !file.isScreenshot else { continue }

            // Cloud-only placeholders never trigger header probes during scan.
            if file.isPlaceholder { continue }

            if let rejected = self.rejectedHeaders[file.relativePath],
               rejected.sizeBytes == file.sizeBytes,
               rejected.mtimeMs == file.mtimeMs
            {
                continue
            }

            let match = sidecars[file.relativePath] ?? .none
            let sidecarPath = match.uniquePath
            let sidecarSig = Self.sidecarSignature(sidecarPath: sidecarPath, walkedByPath: walkedByPath)

            let existing = itemsByPath[file.relativePath] ?? file.inode.flatMap { itemsByInode[$0] }
            if let existing {
                let samePixels = existing.sizeBytes == file.sizeBytes && existing.mtimeMs == file.mtimeMs
                let sameSidecar = existing.sidecarPath == sidecarPath
                    && existing.sidecarSig == sidecarSig
                    && existing.candidate.sidecar == match.state
                let wasCloudNowLocal = existing.candidate.availability != .localAvailable
                if samePixels && sameSidecar && !wasCloudNowLocal && !existing.reprobeRequired {
                    continue
                }
            }

            requests.append(FolderPhotoMetadataProbeRequest(
                relativePath: file.relativePath,
                sidecarPath: sidecarPath,
                sidecarState: match.state
            ))
        }
        return requests
    }

    /// Folds walked files and executed bounded probe results into `FolderPhotoSyncState`.
    /// Clears `needsWalkBeforeFullScan = false` ONLY when `completeListing == true`.
    /// Returns `true` when any persisted state changed.
    @discardableResult
    public mutating func applyWalkAndProbes(
        allWalkedFiles: [FolderPhotoWalkedFile],
        photoFiles: [FolderPhotoWalkedFile],
        probeResults: [FolderPhotoMetadataProbeResult],
        completeListing: Bool,
        downedSubmounts: [String] = []
    ) -> Bool {
        var changed = false

        let newRecognized = FolderPhotoMetadataExtractor.detectRecognizedExport(
            relativePaths: allWalkedFiles.map(\.relativePath)
        )
        if self.recognizedExport != newRecognized {
            self.recognizedExport = newRecognized
            changed = true
        }

        let sidecars = FolderPhotoMetadataExtractor.pairXMPSidecars(
            relativePaths: allWalkedFiles.map(\.relativePath)
        )
        let walkedByPath = Dictionary(uniqueKeysWithValues: allWalkedFiles.map { ($0.relativePath, $0) })
        let probeByPath = Dictionary(uniqueKeysWithValues: probeResults.map { ($0.relativePath, $0) })

        var candidateIDByPath: [String: String] = [:]
        var candidateIDByInode: [FolderPhotoInode: String] = [:]
        for item in self.items.values {
            candidateIDByPath[item.relPath] = item.candidateID
            if let ino = item.inode { candidateIDByInode[ino] = item.candidateID }
        }

        var seenCandidateIDs = Set<String>()

        for file in photoFiles {
            guard !FolderPhotoMetadataConstants.isPhotoLibraryPackagePath(file.relativePath) else { continue }
            guard !self.isPreOptInExcluded(file.relativePath) else { continue }
            guard !file.isScreenshot else { continue }

            let match = sidecars[file.relativePath] ?? .none
            let sidecarPath = match.uniquePath
            let sidecarSig = Self.sidecarSignature(sidecarPath: sidecarPath, walkedByPath: walkedByPath)
            let revision = Self.makeRevision(sizeBytes: file.sizeBytes, mtimeMs: file.mtimeMs, sidecarSig: sidecarSig)

            let existingCID = candidateIDByPath[file.relativePath]
                ?? file.inode.flatMap { candidateIDByInode[$0] }

            if let cid = existingCID, var tracked = self.items[cid] {
                seenCandidateIDs.insert(cid)

                let pixelsChanged = tracked.sizeBytes != file.sizeBytes || tracked.mtimeMs != file.mtimeMs
                let pathChanged = tracked.relPath != file.relativePath

                if file.isPlaceholder {
                    if pathChanged || pixelsChanged
                        || tracked.candidate.availability != .cloudOnly
                        || tracked.sidecarPath != sidecarPath
                        || tracked.sidecarSig != sidecarSig
                        || tracked.candidate.sidecar != match.state
                    {
                        tracked.relPath = file.relativePath
                        tracked.inode = file.inode
                        tracked.sizeBytes = file.sizeBytes
                        tracked.mtimeMs = file.mtimeMs
                        tracked.sidecarPath = sidecarPath
                        tracked.sidecarSig = sidecarSig
                        tracked.revision = revision
                        if pixelsChanged { tracked.edited = true }
                        tracked.candidate.relativePath = file.relativePath
                        tracked.candidate.availability = .cloudOnly
                        tracked.candidate.sidecar = match.state
                        tracked.candidate.fileBytes = file.sizeBytes
                        tracked.candidate.fileModifiedAt = FolderPhotoMetadataConstants.formatEpochMillisecondsRFC3339(file.mtimeMs)
                        tracked.candidate.revision = revision
                        tracked.candidate.edited = tracked.edited
                        tracked.candidate.albumIDs = []
                        tracked.reprobeRequired = false
                        self.items[cid] = tracked
                        changed = true
                    }
                    continue
                }

                if let probe = probeByPath[file.relativePath] {
                    switch probe.outcome {
                    case .extracted(let extracted):
                        if extracted.hasScreenshotMark {
                            // Newly proven screenshot: retire from photo catalog without stalling siblings.
                            self.items.removeValue(forKey: cid)
                            self.pendingWanted.removeValue(forKey: cid)
                            if tracked.syncedRevision != nil || tracked.syncedRelPath != nil {
                                self.pendingRemovedIDs.insert(cid)
                            }
                            changed = true
                            continue
                        }
                        let isPixelEdit = pixelsChanged
                        if isPixelEdit { tracked.edited = true }
                        tracked.relPath = file.relativePath
                        tracked.inode = file.inode
                        tracked.sizeBytes = file.sizeBytes
                        tracked.mtimeMs = file.mtimeMs
                        tracked.sidecarPath = sidecarPath
                        tracked.sidecarSig = sidecarSig
                        tracked.revision = revision
                        tracked.reprobeRequired = false
                        tracked.candidate.relativePath = file.relativePath
                        tracked.candidate.edited = tracked.edited
                        tracked.candidate.revision = revision
                        Self.applyExtracted(
                            extracted,
                            to: &tracked.candidate,
                            sidecarState: match.state,
                            sizeBytes: file.sizeBytes,
                            mtimeMs: file.mtimeMs,
                            availability: .localAvailable
                        )
                        self.items[cid] = tracked
                        self.rejectedHeaders.removeValue(forKey: file.relativePath)
                        changed = true
                    case .cloudOnly:
                        tracked.relPath = file.relativePath
                        tracked.inode = file.inode
                        tracked.sizeBytes = file.sizeBytes
                        tracked.mtimeMs = file.mtimeMs
                        tracked.sidecarPath = sidecarPath
                        tracked.sidecarSig = sidecarSig
                        tracked.revision = revision
                        if pixelsChanged { tracked.edited = true }
                        tracked.reprobeRequired = false
                        tracked.candidate.relativePath = file.relativePath
                        tracked.candidate.availability = .cloudOnly
                        tracked.candidate.sidecar = match.state
                        tracked.candidate.fileBytes = file.sizeBytes
                        tracked.candidate.fileModifiedAt = FolderPhotoMetadataConstants.formatEpochMillisecondsRFC3339(file.mtimeMs)
                        tracked.candidate.revision = revision
                        tracked.candidate.edited = tracked.edited
                        self.items[cid] = tracked
                        changed = true
                    case .notSupportedStill:
                        self.rejectedHeaders[file.relativePath] = FolderPhotoFileStamp(
                            sizeBytes: file.sizeBytes,
                            mtimeMs: file.mtimeMs
                        )
                        self.items.removeValue(forKey: cid)
                        self.pendingWanted.removeValue(forKey: cid)
                        if tracked.syncedRevision != nil || tracked.syncedRelPath != nil {
                            self.pendingRemovedIDs.insert(cid)
                        }
                        changed = true
                    case .unavailable:
                        break
                    }
                } else if pathChanged {
                    // Unchanged rename: update path in place with zero header reads and zero RevisionChanged.
                    tracked.relPath = file.relativePath
                    tracked.inode = file.inode
                    tracked.candidate.relativePath = file.relativePath
                    self.items[cid] = tracked
                    changed = true
                }
                continue
            }

            // Brand-new candidate
            if file.isPlaceholder {
                let cid = self.allocCandidateID()
                let cand = FolderPhotoCandidate(
                    candidateID: cid,
                    itemID: cid,
                    relativePath: file.relativePath,
                    mediaType: "photo",
                    originSignal: .none,
                    fileModifiedAt: FolderPhotoMetadataConstants.formatEpochMillisecondsRFC3339(file.mtimeMs),
                    albumIDs: [],
                    sidecar: match.state,
                    availability: .cloudOnly,
                    fileBytes: file.sizeBytes,
                    revision: revision
                )
                self.items[cid] = FolderPhotoTrackedItem(
                    candidateID: cid,
                    relPath: file.relativePath,
                    inode: file.inode,
                    sizeBytes: file.sizeBytes,
                    mtimeMs: file.mtimeMs,
                    sidecarPath: sidecarPath,
                    sidecarSig: sidecarSig,
                    revision: revision,
                    edited: false,
                    candidate: cand,
                    deferredPostOptIn: self.bootstrapZeroScanPending
                )
                seenCandidateIDs.insert(cid)
                changed = true
                continue
            }

            guard let probe = probeByPath[file.relativePath] else { continue }
            switch probe.outcome {
            case .extracted(let extracted):
                if extracted.hasScreenshotMark { continue }
                let cid = self.allocCandidateID()
                var cand = FolderPhotoCandidate(
                    candidateID: cid,
                    itemID: cid,
                    relativePath: file.relativePath,
                    mediaType: "photo",
                    originSignal: .none,
                    revision: revision
                )
                Self.applyExtracted(
                    extracted,
                    to: &cand,
                    sidecarState: match.state,
                    sizeBytes: file.sizeBytes,
                    mtimeMs: file.mtimeMs,
                    availability: .localAvailable
                )
                self.items[cid] = FolderPhotoTrackedItem(
                    candidateID: cid,
                    relPath: file.relativePath,
                    inode: file.inode,
                    sizeBytes: file.sizeBytes,
                    mtimeMs: file.mtimeMs,
                    sidecarPath: sidecarPath,
                    sidecarSig: sidecarSig,
                    revision: revision,
                    edited: false,
                    candidate: cand,
                    deferredPostOptIn: self.bootstrapZeroScanPending
                )
                seenCandidateIDs.insert(cid)
                self.rejectedHeaders.removeValue(forKey: file.relativePath)
                changed = true
            case .cloudOnly:
                let cid = self.allocCandidateID()
                let cand = FolderPhotoCandidate(
                    candidateID: cid,
                    itemID: cid,
                    relativePath: file.relativePath,
                    mediaType: "photo",
                    originSignal: .none,
                    fileModifiedAt: FolderPhotoMetadataConstants.formatEpochMillisecondsRFC3339(file.mtimeMs),
                    sidecar: match.state,
                    availability: .cloudOnly,
                    fileBytes: file.sizeBytes,
                    revision: revision
                )
                self.items[cid] = FolderPhotoTrackedItem(
                    candidateID: cid,
                    relPath: file.relativePath,
                    inode: file.inode,
                    sizeBytes: file.sizeBytes,
                    mtimeMs: file.mtimeMs,
                    sidecarPath: sidecarPath,
                    sidecarSig: sidecarSig,
                    revision: revision,
                    edited: false,
                    candidate: cand,
                    deferredPostOptIn: self.bootstrapZeroScanPending
                )
                seenCandidateIDs.insert(cid)
                changed = true
            case .notSupportedStill:
                self.rejectedHeaders[file.relativePath] = FolderPhotoFileStamp(
                    sizeBytes: file.sizeBytes,
                    mtimeMs: file.mtimeMs
                )
                changed = true
            case .unavailable:
                break
            }
        }

        if completeListing {
            let disappeared = self.items.values
                .filter { item in
                    !seenCandidateIDs.contains(item.candidateID)
                        && !downedSubmounts.contains { Self.pathUnderDirectory(item.relPath, directory: $0) }
                }
                .map(\.candidateID)
            for cid in disappeared {
                if let removed = self.items.removeValue(forKey: cid) {
                    self.pendingWanted.removeValue(forKey: cid)
                    if removed.syncedRevision != nil || removed.syncedRelPath != nil {
                        self.pendingRemovedIDs.insert(cid)
                    }
                    changed = true
                }
            }
            let livePaths = Set(allWalkedFiles.map(\.relativePath))
            let beforeRej = self.rejectedHeaders.count
            self.rejectedHeaders = self.rejectedHeaders.filter { livePaths.contains($0.key) }
            if self.rejectedHeaders.count != beforeRej { changed = true }

            if self.needsWalkBeforeFullScan {
                self.needsWalkBeforeFullScan = false
                changed = true
            }
        }

        return changed
    }

    // MARK: - Scan, Changes, Configure Builders

    /// Builds `(start, batches, finish, sentCandidateRevisions)` for a full scan.
    /// Returns `nil` when `canRunFullScan == false` (e.g. awaiting a complete walk after `scanOlderPhotoHistory`).
    public func buildFullScan(
        folderID: String,
        scanID: String,
        displayName: String,
        deviceName: String,
        deviceKind: String,
        interpretation: FolderPhotoInterpretation,
        keepOriginals: Bool,
        facet: String?
    ) -> (
        start: FolderPhotoScanStartRequest,
        batches: [FolderPhotoScanBatchRequest],
        finish: FolderPhotoScanFinishRequest,
        sentRevisions: [String: (revision: String, relPath: String, availability: PhotoCloudAvailability)]
    )? {
        guard self.canRunFullScan else { return nil }

        let candidates: [FolderPhotoCandidate]
        var sentRevisions: [String: (String, String, PhotoCloudAvailability)] = [:]
        if self.bootstrapZeroScanPending {
            candidates = []
        } else {
            let eligible = self.items.values
                .filter { !$0.deferredPostOptIn && !$0.reprobeRequired }
                .sorted { $0.candidateID < $1.candidateID }
            candidates = eligible.map(\.candidate)
            for item in eligible {
                sentRevisions[item.candidateID] = (item.revision, item.relPath, item.candidate.availability)
            }
        }

        let total = UInt64(candidates.count)
        // Seed initial setup fields strictly ONCE on the initial `scan/start` (`!initialSetupSent`),
        // durably spent before the request hits the wire:
        // - Nondefault `keep_originals == true` seeds on initial `scan/start` (omitted when `false` so
        //   fresh collections default `false` without ever overwriting an existing journal's `true`).
        // - `interpretation`, `facet`, and `display_name` seed ONCE on the initial `scan/start` iff
        //   not already dirtied for post-setup `configure`, and are omitted on EVERY subsequent start,
        //   retry, or rescan (`initialSetupSent == true`) so newer Sources settings are never overwritten
        //   even on older 15.9 journals.
        let seedInitial = !self.initialSetupSent
        let start = FolderPhotoScanStartRequest(
            folderID: folderID,
            scanID: scanID,
            activate: self.pendingActivate,
            displayName: (seedInitial && !self.displayNameDirty) ? displayName : nil,
            deviceName: deviceName,
            deviceKind: deviceKind,
            accessState: "authorized",
            totalItems: total,
            interpretation: (seedInitial && !self.interpretationDirty) ? interpretation : nil,
            keepOriginals: (seedInitial && !self.keepOriginalsDirty && keepOriginals) ? true : nil,
            facet: (seedInitial && !self.facetDirty) ? facet : nil,
            recognizedExport: self.recognizedExport
        )

        var batches: [FolderPhotoScanBatchRequest] = []
        var checked: UInt64 = 0
        var idx = 0
        while idx < candidates.count {
            let end = min(candidates.count, idx + FolderPhotoWire.maxScanBatchItems)
            let chunk = Array(candidates[idx..<end])
            checked &+= UInt64(chunk.count)
            batches.append(FolderPhotoScanBatchRequest(
                folderID: folderID,
                scanID: scanID,
                batchIndex: UInt32(batches.count),
                candidates: chunk,
                itemsChecked: checked
            ))
            idx = end
        }

        let earliest = Self.earliestCaptureTimestamp(in: candidates)
        let finish = FolderPhotoScanFinishRequest(
            folderID: folderID,
            scanID: scanID,
            itemsChecked: total,
            earliestItemAt: earliest,
            accessState: "authorized",
            waitingCount: UInt64(self.pendingWanted.count),
            recognizedExport: self.recognizedExport
        )
        return (start, batches, finish, sentRevisions)
    }

    public mutating func markFullScanFinished(
        sentRevisions: [String: (revision: String, relPath: String, availability: PhotoCloudAvailability)],
        status: PhotoCollectionStatus
    ) {
        self.hydrateStatus(status)
        for (cid, sent) in sentRevisions {
            guard var item = self.items[cid] else { continue }
            if item.revision == sent.revision {
                item.syncedRevision = sent.revision
                item.syncedRelPath = sent.relPath
                item.syncedAvailability = sent.availability
                self.items[cid] = item
            }
        }
        self.scanCompleted = true
        self.needsFullScan = false
        self.pendingActivate = false
        self.initialSetupSent = true
        self.initialSeedUnconfirmed = false
        self.bootstrapZeroScanPending = false
        if self.pendingInitialRange == nil && self.pendingRange == nil && self.pendingWidenRange == nil {
            for key in Array(self.items.keys) {
                self.items[key]?.deferredPostOptIn = false
            }
        }
    }

    /// Builds a `POST .../configure` request when any per-field dirty flag is set or any range
    /// transition (`pendingInitialRange`, `pendingRange`, `pendingWidenRange`) is queued.
    /// - Automatic future-only defaults serialize strictly as `initial_range: "none"` and never emit
    ///   `range` or `widen_range`; mutual exclusion ensures at most one range field is ever sent.
    /// - Only explicitly dirtied fields (`interpretation`, `keep_originals`, `paused`, `facet`,
    ///   `display_name`) are serialized, so a delayed bootstrap, retry, restart, or single-field edit
    ///   never overwrites unrelated settings saved in the journal dashboard.
    public func buildConfigure(
        folderID: String,
        displayName: String,
        interpretation: FolderPhotoInterpretation,
        keepOriginals: Bool,
        paused: Bool,
        facet: String?
    ) -> FolderPhotoConfigureRequest? {
        guard self.scanCompleted, !self.needsFullScan else { return nil }
        let explicitRange = self.pendingRange
        let explicitWiden = explicitRange == nil ? self.pendingWidenRange : nil
        let autoInitial: PhotoRangeSpec? = (explicitRange == nil && explicitWiden == nil && self.pendingInitialRange == .newOnly)
            ? .newOnly
            : nil
        guard self.hasDirtyConfigFields || autoInitial != nil || explicitRange != nil || explicitWiden != nil else {
            return nil
        }
        let cleanedFacet = facet?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedFacet = (cleanedFacet?.isEmpty == true) ? nil : cleanedFacet
        return FolderPhotoConfigureRequest(
            folderID: folderID,
            displayName: self.displayNameDirty ? displayName : nil,
            interpretation: self.interpretationDirty ? interpretation : nil,
            keepOriginals: self.keepOriginalsDirty ? keepOriginals : nil,
            initialRange: autoInitial,
            range: explicitRange,
            widenRange: explicitWiden,
            paused: self.pausedDirty ? paused : nil,
            turnOff: false,
            facet: self.facetDirty ? resolvedFacet : nil,
            clearFacet: self.facetDirty && resolvedFacet == nil
        )
    }

    public mutating func markConfigured(
        status: PhotoCollectionStatus,
        sentRequest: FolderPhotoConfigureRequest? = nil
    ) {
        self.hydrateStatus(status)
        if let sentRequest {
            if sentRequest.displayName != nil { self.displayNameDirty = false }
            if sentRequest.interpretation != nil { self.interpretationDirty = false }
            if sentRequest.keepOriginals != nil { self.keepOriginalsDirty = false }
            if sentRequest.paused != nil { self.pausedDirty = false }
            if sentRequest.facet != nil || sentRequest.clearFacet { self.facetDirty = false }
            if sentRequest.initialRange != nil { self.pendingInitialRange = nil }
            if sentRequest.range != nil { self.pendingRange = nil }
            if sentRequest.widenRange != nil { self.pendingWidenRange = nil }
        } else {
            self.clearDirtyConfigFields()
            self.pendingInitialRange = nil
            self.pendingRange = nil
            self.pendingWidenRange = nil
        }
        for key in Array(self.items.keys) {
            self.items[key]?.deferredPostOptIn = false
        }
    }

    /// Builds chunked `POST .../scan/changes` requests for unsynced items and removals.
    /// Returns `[]` while any full scan, walk gate, bootstrap, or pending range commit is still active.
    public func buildChanges(
        folderID: String,
        completeListing: Bool
    ) -> [(
        request: FolderPhotoScanChangesRequest,
        sentRevisions: [String: (revision: String, relPath: String, availability: PhotoCloudAvailability)],
        sentRemovedIDs: [String]
    )] {
        guard self.scanCompleted,
              !self.needsFullScan,
              !self.needsWalkBeforeFullScan,
              !self.bootstrapZeroScanPending,
              self.pendingInitialRange == nil,
              self.pendingRange == nil
        else { return [] }

        let dirtyItems = self.items.values
            .filter { item in
                !item.deferredPostOptIn
                    && !item.reprobeRequired
                    && (item.syncedRevision != item.revision
                        || item.syncedRelPath != item.relPath
                        || item.syncedAvailability != item.candidate.availability)
            }
            .sorted { $0.candidateID < $1.candidateID }

        let removed = completeListing ? self.pendingRemovedIDs.sorted() : []
        guard !dirtyItems.isEmpty || !removed.isEmpty else { return [] }

        var out: [(FolderPhotoScanChangesRequest, [String: (String, String, PhotoCloudAvailability)], [String])] = []
        let chunkSize = FolderPhotoWire.defaultChangesChunkItems
        if dirtyItems.isEmpty {
            let req = FolderPhotoScanChangesRequest(
                folderID: folderID,
                addedOrUpdated: [],
                removedIDs: removed,
                completeListing: completeListing,
                accessState: "authorized",
                waitingCount: UInt64(self.pendingWanted.count),
                recognizedExport: self.recognizedExport
            )
            out.append((req, [:], removed))
            return out
        }

        var idx = 0
        while idx < dirtyItems.count {
            let end = min(dirtyItems.count, idx + chunkSize)
            let slice = Array(dirtyItems[idx..<end])
            let isLast = end == dirtyItems.count
            let chunkRemoved = isLast ? removed : []
            var sentRev: [String: (String, String, PhotoCloudAvailability)] = [:]
            for item in slice {
                sentRev[item.candidateID] = (item.revision, item.relPath, item.candidate.availability)
            }
            let req = FolderPhotoScanChangesRequest(
                folderID: folderID,
                addedOrUpdated: slice.map(\.candidate),
                removedIDs: chunkRemoved,
                completeListing: chunkRemoved.isEmpty ? nil : completeListing,
                accessState: "authorized",
                waitingCount: UInt64(self.pendingWanted.count),
                recognizedExport: self.recognizedExport
            )
            out.append((req, sentRev, chunkRemoved))
            idx = end
        }
        return out
    }

    public mutating func markChangesApplied(
        sentRevisions: [String: (revision: String, relPath: String, availability: PhotoCloudAvailability)],
        sentRemovedIDs: [String],
        status: PhotoCollectionStatus
    ) {
        self.hydrateStatus(status)
        for (cid, sent) in sentRevisions {
            guard var item = self.items[cid] else { continue }
            if item.revision == sent.revision {
                item.syncedRevision = sent.revision
                item.syncedRelPath = sent.relPath
                item.syncedAvailability = sent.availability
                self.items[cid] = item
            }
        }
        for cid in sentRemovedIDs {
            self.pendingRemovedIDs.remove(cid)
        }
    }

    // MARK: - Wanted Leasing, Preparation, and ACKs

    /// Hydrates runtime `collection` and records newly leased wanted items bound to each item's
    /// currently acknowledged `syncedRevision`.
    public mutating func applyWantedResponse(_ response: FolderPhotoWantedResponse) {
        self.hydrateCollection(response.collection)
        for item in response.wanted {
            let boundRev: String? = self.items[item.candidateID].flatMap { tracked in
                tracked.reprobeRequired ? nil : tracked.syncedRevision
            }
            self.pendingWanted[item.candidateID] = FolderPhotoPendingWantedLease(
                item: item,
                boundRevision: boundRev
            )
        }
    }

    /// Marks an item as needing metadata re-probe after a revision mismatch or TOCTOU change.
    public mutating func noteRevisionChanged(candidateID: String) {
        if var tracked = self.items[candidateID] {
            tracked.reprobeRequired = true
            tracked.syncedRevision = nil
            self.items[candidateID] = tracked
        }
        self.pendingWanted[candidateID]?.boundRevision = nil
    }

    /// Prepares one leased wanted item for upload or non-copy reporting, enforcing:
    /// 1. Runtime collection hydration (`needsCollectionHydration` before any disk read).
    /// 2. Strict revision match (`syncedRevision == currentRev && boundRevision == currentRev`)
    ///    before any full read, original hash, or ImageIO decode.
    /// 3. Cloud-only no-read gate when `allowRemote == false`.
    /// 4. Original format/size allowlist (`jpg|jpeg|png|webp|gif`, `<= maxBytes`).
    /// 5. Before/after stat TOCTOU verification on both `preview_512` and `original`.
    public mutating func prepareWantedUpload(
        candidateID: String,
        edge: any FolderPhotoEdge,
        allowRemote: Bool
    ) -> FolderPhotoWantedPreparationOutcome {
        guard let collection = self.runtimeCollection else {
            return self.pendingWanted[candidateID] == nil ? .nothingToDo : .needsCollectionHydration
        }
        guard let lease = self.pendingWanted[candidateID] else {
            return .nothingToDo
        }
        let item = lease.item
        func makeNonCopy(
            _ status: PhotoWantedNonCopyStatus,
            currentRevision: String? = nil,
            detail: String
        ) -> FolderPhotoWantedPreparationOutcome {
            .nonCopy(PhotoNonCopyReport(
                collection: collection,
                candidateID: item.candidateID,
                submitterLocalID: item.submitterLocalID ?? self.items[candidateID]?.candidate.itemID,
                wantedRevision: item.wantedRevision,
                status: status,
                currentRevision: currentRevision,
                detail: detail
            ))
        }

        guard let tracked = self.items[candidateID] else {
            return makeNonCopy(
                item.canReportGone ? .gone : .notPresent,
                detail: "Photo is no longer present in folder"
            )
        }

        let beforeStat = edge.statPhoto(relativePath: tracked.relPath)
        let beforeInode: FolderPhotoInode?
        let beforeSize: UInt64
        let beforeMtime: Int64
        let beforePlaceholder: Bool
        switch beforeStat {
        case .unmounted:
            return .holdOffline
        case .missing:
            return makeNonCopy(
                item.canReportGone ? .gone : .notPresent,
                detail: "Photo disappeared before preparation"
            )
        case .unavailable:
            return makeNonCopy(.unavailable, detail: "Photo could not be inspected")
        case .present(let ino, let size, let mtime, _, let placeholder):
            beforeInode = ino
            beforeSize = size
            beforeMtime = mtime
            beforePlaceholder = placeholder
        }

        let currentRev = Self.makeRevision(
            sizeBytes: beforeSize,
            mtimeMs: beforeMtime,
            sidecarSig: tracked.sidecarSig
        )
        guard !tracked.reprobeRequired,
              tracked.syncedRevision == currentRev,
              lease.boundRevision == currentRev
        else {
            self.noteRevisionChanged(candidateID: candidateID)
            return makeNonCopy(
                .revisionChanged,
                currentRevision: currentRev,
                detail: "Photo changed since metadata was acknowledged"
            )
        }

        if beforePlaceholder && !allowRemote {
            return makeNonCopy(.cloudWaiting, detail: "Photo is cloud-only")
        }

        let deliveryMode = PhotoDeliveryMode(rawValue: item.deliveryMode) ?? .preview512
        let trackedItemID = tracked.candidate.itemID
        let edited = tracked.edited
        let relPath = tracked.relPath

        switch deliveryMode {
        case .preview512:
            let maxEdge = item.maxEdge ?? PhotoCollectionContract.preview512MaxEdge
            let maxBytes = item.maxBytes ?? PhotoCollectionContract.preview512MaxBytes
            switch edge.preparePreview512(
                relativePath: relPath,
                maxEdge: maxEdge,
                maxBytes: maxBytes,
                allowRemote: allowRemote
            ) {
            case .success(let prepared):
                switch edge.statPhoto(relativePath: relPath) {
                case .present(let afterIno, let afterSize, let afterMtime, _, _)
                    where afterIno == beforeInode && afterSize == beforeSize && afterMtime == beforeMtime:
                    break
                case .unmounted:
                    return .holdOffline
                case .missing:
                    return makeNonCopy(
                        item.canReportGone ? .gone : .notPresent,
                        detail: "Photo vanished during preview preparation"
                    )
                case .unavailable:
                    return makeNonCopy(.unavailable, detail: "Photo could not be re-verified after preview preparation")
                case .present:
                    self.noteRevisionChanged(candidateID: candidateID)
                    return makeNonCopy(.revisionChanged, detail: "Photo changed during preview preparation")
                }

                let renditionKind: PhotoRenditionKind = edited ? .edited : .preview
                let safeOrigSHA: String? = (!edited) ? prepared.originalSHA256.flatMap {
                    FolderPhotoWire.isSHA256Hex($0) ? $0 : nil
                } : nil
                let metaPhoto = MetaPhotoUpload(
                    v: FolderPhotoWire.metaPhotoVersion,
                    assetID: item.candidateID,
                    cloudID: item.cloudID,
                    collection: collection,
                    wantedRevision: item.wantedRevision,
                    deliveryMode: .preview512,
                    renditionKind: renditionKind,
                    senderOriginalSHA256: safeOrigSHA,
                    submitterLocalID: trackedItemID,
                    rendition: PhotoRenditionIdentity(
                        renditionKind: renditionKind,
                        revision: currentRev
                    )
                )
                return .upload(
                    filename: FolderPhotoWire.previewSubmittedFilename,
                    bytes: prepared.bytes,
                    metaPhoto: metaPhoto,
                    capturedAt: item.capturedAt,
                    relativePath: relPath,
                    sizeBytes: beforeSize,
                    mtimeMs: beforeMtime,
                    downloadedFromCloud: prepared.downloadedFromCloud
                )
            case .failure(.unmounted):
                return .holdOffline
            case .failure(.missing):
                return makeNonCopy(item.canReportGone ? .gone : .notPresent, detail: "Photo vanished before preview preparation")
            case .failure(.cloudWaiting):
                return makeNonCopy(.cloudWaiting, detail: "Photo is cloud-only")
            case .failure(.unsupportedOriginal):
                return makeNonCopy(.unsupportedOriginal, detail: "Photo format is unsupported")
            case .failure(.exceedsMaxBytes), .failure(.decodeFailed), .failure(.unavailable):
                return makeNonCopy(.unavailable, detail: "Photo preview preparation failed")
            }

        case .original:
            let ext = (relPath as NSString).pathExtension.lowercased()
            guard let filename = FolderPhotoWire.originalSubmittedFilename(extension: ext) else {
                return makeNonCopy(
                    .unsupportedOriginal,
                    currentRevision: currentRev,
                    detail: "Original photo format .\(ext) is not supported for original delivery"
                )
            }
            let maxBytes = item.maxBytes ?? PhotoCollectionContract.originalMaxBytes
            if beforeSize > maxBytes {
                return makeNonCopy(
                    .unsupportedOriginal,
                    currentRevision: currentRev,
                    detail: "Original photo exceeds maximum part size limit"
                )
            }
            switch edge.readOriginalForUpload(
                relativePath: relPath,
                maxBytes: maxBytes,
                allowRemote: allowRemote
            ) {
            case .success(let prepared):
                switch edge.statPhoto(relativePath: relPath) {
                case .present(let afterIno, let afterSize, let afterMtime, _, _)
                    where afterIno == beforeInode
                        && afterSize == beforeSize
                        && afterMtime == beforeMtime
                        && UInt64(prepared.bytes.count) == beforeSize:
                    break
                case .unmounted:
                    return .holdOffline
                case .missing:
                    return makeNonCopy(
                        item.canReportGone ? .gone : .notPresent,
                        detail: "Photo vanished during original read"
                    )
                case .unavailable:
                    return makeNonCopy(.unavailable, detail: "Photo could not be re-verified after original read")
                case .present:
                    self.noteRevisionChanged(candidateID: candidateID)
                    return makeNonCopy(.revisionChanged, detail: "Photo changed during original read")
                }

                let renditionKind: PhotoRenditionKind = edited ? .edited : .original
                let safeOrigSHA: String? = (!edited) ? prepared.originalSHA256.flatMap {
                    FolderPhotoWire.isSHA256Hex($0) ? $0 : nil
                } : nil
                let metaPhoto = MetaPhotoUpload(
                    v: FolderPhotoWire.metaPhotoVersion,
                    assetID: item.candidateID,
                    cloudID: item.cloudID,
                    collection: collection,
                    wantedRevision: item.wantedRevision,
                    deliveryMode: .original,
                    renditionKind: renditionKind,
                    senderOriginalSHA256: safeOrigSHA,
                    submitterLocalID: trackedItemID,
                    rendition: PhotoRenditionIdentity(
                        renditionKind: renditionKind,
                        revision: currentRev
                    )
                )
                return .upload(
                    filename: filename,
                    bytes: prepared.bytes,
                    metaPhoto: metaPhoto,
                    capturedAt: item.capturedAt,
                    relativePath: relPath,
                    sizeBytes: beforeSize,
                    mtimeMs: beforeMtime,
                    downloadedFromCloud: prepared.downloadedFromCloud
                )
            case .failure(.unmounted):
                return .holdOffline
            case .failure(.missing):
                return makeNonCopy(item.canReportGone ? .gone : .notPresent, detail: "Photo vanished during original read")
            case .failure(.cloudWaiting):
                return makeNonCopy(.cloudWaiting, detail: "Photo is cloud-only")
            case .failure(.unsupportedOriginal), .failure(.exceedsMaxBytes):
                return makeNonCopy(.unsupportedOriginal, currentRevision: currentRev, detail: "Original photo unsupported or oversized")
            case .failure(.decodeFailed), .failure(.unavailable):
                return makeNonCopy(.unavailable, detail: "Original photo could not be read")
            }
        }
    }

    /// Validates a `source = "folder"` `metadata_ack` without ever clearing `pendingWanted`.
    public mutating func applyMetadataAck(_ ack: PhotoMetadataAck) throws {
        guard ack.ackKind == FolderPhotoWire.metadataAckKind, !ack.releasesPendingPixels else {
            throw PhotoContractError("metadata_activity ACK must never release pending pixels")
        }
        try ack.collection.validate()
        self.hydrateCollection(ack.collection)
        // Intentionally never removes any entry from `pendingWanted`.
    }

    /// Applies a `PixelReceiptAck`, releasing `pendingWanted[ack.candidateID]` ONLY when:
    /// - `ack.clientClass.releasesPendingPixel == true` (`.delivered` or `.notWanted`),
    /// - `ack.collection` matches `runtimeCollection` (if hydrated), AND
    /// - `ack.wantedRevision` matches the active lease's `wantedRevision`.
    /// Returns `true` iff a pending lease was released.
    /// Applies a validated `PixelReceiptAck`, releasing the matching `pendingWanted` lease ONLY
    /// when `collection`, `candidateID`, and `wantedRevision` match the upload (and `runtimeCollection`
    /// when hydrated) and `clientClass` is `.delivered` or `.notWanted`.
    /// Does not require `ack.rendition` to match the uploaded rendition so journal dedup preserving
    /// an already-retained canonical rendition (e.g. `original` retained when uploading `preview_512`)
    /// still settles cleanly.
    @discardableResult
    public mutating func applyPixelReceiptAck(
        _ ack: PhotoPixelReceiptAck,
        expectedCollection: PhotoCollectionRef? = nil,
        expectedCandidateID: String? = nil,
        expectedWantedRevision: String? = nil
    ) -> Bool {
        if let expectedCollection, ack.collection != expectedCollection {
            return false
        }
        if let runtime = self.runtimeCollection, runtime != ack.collection {
            return false
        }
        if let expectedCandidateID, ack.candidateID != expectedCandidateID {
            return false
        }
        if let expectedWantedRevision, ack.wantedRevision != expectedWantedRevision {
            return false
        }
        guard ack.clientClass.releasesPendingPixel else {
            return false
        }
        guard let lease = self.pendingWanted[ack.candidateID],
              lease.item.wantedRevision == ack.wantedRevision
        else {
            return false
        }
        self.pendingWanted.removeValue(forKey: ack.candidateID)
        return true
    }

    /// Releases a pending lease after the journal accepted `POST .../non-copy` (`200 OK`),
    /// preventing `cloud_waiting` or `revision_changed` from spin-reporting on every tick.
    @discardableResult
    public mutating func releaseWantedAfterNonCopy(candidateID: String, wantedRevision: String) -> Bool {
        guard let lease = self.pendingWanted[candidateID],
              lease.item.wantedRevision == wantedRevision
        else { return false }
        self.pendingWanted.removeValue(forKey: candidateID)
        return true
    }

    // MARK: - Helpers

    private mutating func allocCandidateID() -> String {
        let id = "fp-\(self.nextSeq)"
        self.nextSeq &+= 1
        return id
    }

    public static func makeRevision(sizeBytes: UInt64, mtimeMs: Int64, sidecarSig: String?) -> String {
        if let sidecarSig, !sidecarSig.isEmpty {
            return "s:\(sizeBytes):m:\(mtimeMs):x:\(sidecarSig)"
        }
        return "s:\(sizeBytes):m:\(mtimeMs)"
    }

    private static func sidecarSignature(
        sidecarPath: String?,
        walkedByPath: [String: FolderPhotoWalkedFile]
    ) -> String? {
        guard let sidecarPath, let file = walkedByPath[sidecarPath] else { return nil }
        return "\(file.sizeBytes):\(file.mtimeMs)"
    }

    private static func applyExtracted(
        _ extracted: ExtractedFolderPhotoMetadata,
        to candidate: inout FolderPhotoCandidate,
        sidecarState: PhotoSidecarPairingState,
        sizeBytes: UInt64,
        mtimeMs: Int64,
        availability: PhotoCloudAvailability
    ) {
        candidate.captureTime = extracted.captureTime
        candidate.fileModifiedAt = FolderPhotoMetadataConstants.formatEpochMillisecondsRFC3339(mtimeMs)
        candidate.location = extracted.location
        candidate.rating = extracted.rating
        candidate.caption = extracted.caption
        candidate.keywords = extracted.keywords
        candidate.label = extracted.label
        candidate.cameraMake = extracted.cameraMake
        candidate.cameraModel = extracted.cameraModel
        candidate.albumIDs = [] // Never infer albums or authorship from directory path.
        candidate.sidecar = sidecarState
        candidate.availability = availability
        candidate.fileBytes = sizeBytes
        candidate.width = extracted.width
        candidate.height = extracted.height
        candidate.screenshot = extracted.hasScreenshotMark
    }

    private static func earliestCaptureTimestamp(in candidates: [FolderPhotoCandidate]) -> String? {
        var earliest: String?
        for cand in candidates {
            let ts: String?
            switch cand.captureTime {
            case .exactInstant(let instant, _, _, _): ts = instant
            case .localWallTime(let local, _, _): ts = local
            case .missing: ts = nil
            }
            if let ts {
                if let cur = earliest {
                    if ts < cur { earliest = ts }
                } else {
                    earliest = ts
                }
            }
        }
        return earliest
    }

    private static func pathUnderDirectory(_ relPath: String, directory: String) -> Bool {
        let clean = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !clean.isEmpty else { return false }
        return relPath == clean || relPath.hasPrefix(clean + "/")
    }
}
