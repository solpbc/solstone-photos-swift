// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstonePhotosCore

nonisolated struct TestPhotosVocabulary: PhotosLibraryVocabulary {
    let tileSteady = "up to date"
    let tileScanning = "scanning"
    let tileChoose = "choose what comes in"
    let tilePaused = "paused"
    let scanFinished = "scan finished"
    let unpairedReason = "pair with a journal"
    let limitedAtPrompt = "full access required"
    let declinedAtPrompt = "access declined"
    let restricted = "access restricted"
    let limitedTile = "limited access"
    let limitedLater = "access narrowed to limited"
    let accessOffTile = "access off"
    let accessOffLater = "access turned off"
    let albumCheckTile = "album check needed"
    let albumCheckReason = "smart album check paused selection"
    let checkRetryingTile = "retrying check"
    let checkRetryingLine = "retrying check for new photos"
    let checkFailedTile = "check failed"
    let checkFailedReason = "could not check for new photos"
    let scanFailedTile = "scan failed"
    let scanFailedReason = "initial scan could not finish"

    func scanningProgress(checked: Int, total: Int, locale: Locale) -> String {
        guard total > 0 else { return "starting scan" }
        return "\(checked) of \(total) checked"
    }

    func progress(done: Int, total: Int, onPage: Bool, locale: Locale) -> String {
        onPage ? "\(done) of \(total) photos" : "\(done)/\(total)"
    }

    func transferProgress(transferred: Int, total: Int, locale: Locale) -> String {
        "\(transferred) of \(total) sent"
    }

    func steadyLine(canWiden: Bool) -> String {
        canWiden ? "steady (can widen)" : "steady (all)"
    }
}

final class FakePhotosMedia: PhotosLibraryMediaAccess, @unchecked Sendable {
    var currentAccess: PhotosAccessState = .full
    var promptResult: PhotosAccessState = .full
    var smartAlbums: [PhotosSmartAlbumEntry] = [
        .init(id: "recents", subtype: 209, title: "Recents", count: 2),
        .init(id: "captured", subtype: 1_000_000_220, title: "Captured by Me", count: 2),
        .init(id: "saved", subtype: 1_000_000_218, title: "Recently Saved", count: 0),
    ]
    var scanRows: [PhotosScanAssetRow] = []
    var scanToken: Data? = Data("tok-1".utf8)
    var changeResults: [PhotosMetadataChanges] = []
    var changeFetchTokens: [Data?] = []
    var exportResults: [String: PhotosCopyExportResult] = [:]
    var exportNetworkResults: [String: PhotosCopyExportResult] = [:]
    var exportCalls: [(id: String, allowNetwork: Bool)] = []
    var originalDigestResults: [String: String?] = [:]
    var originalDigestCalls: [String] = []
    var observing = false
    var currentAvailability: PhotosLibraryAvailabilityState = .available

    func photosAccess() -> PhotosAccessState { self.currentAccess }
    func requestPhotosAccess() async -> PhotosAccessState {
        self.currentAccess = self.promptResult
        return self.promptResult
    }

    func fetchSmartAlbumCatalog() async throws -> [PhotosSmartAlbumEntry] {
        self.smartAlbums
    }

    func scanAllVisibleMetadata(
        batchSize: Int,
        onBatch: @escaping @Sendable (Int, [PhotosScanAssetRow], Int) async throws -> Void
    ) async throws -> PhotosFullScanSummary {
        var idx = 0
        var checked = 0
        let step = max(1, batchSize)
        while idx < self.scanRows.count {
            let end = min(idx + step, self.scanRows.count)
            let slice = Array(self.scanRows[idx..<end])
            checked += slice.count
            try await onBatch(idx / step, slice, checked)
            idx = end
        }
        return PhotosFullScanSummary(
            totalItems: self.scanRows.count,
            earliestItemAt: self.scanRows.compactMap(\.capturedAt).min(),
            changeToken: self.scanToken
        )
    }

    func fetchMetadataChanges(since token: Data?) async -> PhotosMetadataChanges {
        self.changeFetchTokens.append(token)
        guard !self.changeResults.isEmpty else {
            return .delta(addedOrUpdated: [], removedIDs: [], token: token)
        }
        return self.changeResults.removeFirst()
    }

    func currentPhotosChangeToken() async -> Data? { self.scanToken }

    func exportPhotoCopy(
        localIdentifier: String,
        cloudID: String?,
        maxEdge: Int,
        allowNetwork: Bool
    ) async -> PhotosCopyExportResult {
        self.exportCalls.append((localIdentifier, allowNetwork))
        if allowNetwork, let net = self.exportNetworkResults[localIdentifier] {
            return net
        }
        return self.exportResults[localIdentifier] ?? .missingOnDevice
    }

    func originalUnmodifiedBytesSHA256(localIdentifier: String, cloudID: String?) async -> String? {
        _ = cloudID
        self.originalDigestCalls.append(localIdentifier)
        return self.originalDigestResults[localIdentifier] ?? nil
    }

    func setPhotosLibraryObserving(_ on: Bool) { self.observing = on }
    func addPhotosLibraryOnChange(_ listener: @escaping @Sendable () -> Void) {}
    func libraryAvailability() -> PhotosLibraryAvailabilityState { self.currentAvailability }
}

final class FakePhotosTransport: PhotosLibraryTransport, @unchecked Sendable {
    var capabilityResult: Bool? = true
    var scanStarts: [PhotosScanStartPayload] = []
    var scanBatches: [PhotosScanBatchPayload] = []
    var scanFinishes: [PhotosScanFinishPayload] = []
    var scanChanges: [PhotosScanChangesPayload] = []
    var statuses: [PhotosDeviceStatusPayload] = []
    var copyPayloads: [PhotosCopyUploadPayload] = []
    var wantedQueue: [PhotosWantedResponse] = []
    var dashboardSummary: PhotosJournalDashboardSummary?
    var dashboardFetchResultOverride: PhotosDashboardFetchResult?
    var dashboardFetchCount = 0
    var scanStartError: (any Error)?
    var scanChangesError: (any Error)?
    var onScanChanges: (@MainActor @Sendable () -> Void)?
    var copyReply: (@Sendable (PhotosCopyUploadPayload) async throws -> PhotosCopyReceipt)?
    var pauseCount = 0
    var resumeCount = 0

    func checkCapability() async -> Bool? { self.capabilityResult }

    func postScanStart(_ payload: PhotosScanStartPayload) async throws {
        self.scanStarts.append(payload)
        if let err = self.scanStartError { throw err }
    }

    func postScanBatch(_ payload: PhotosScanBatchPayload) async throws {
        self.scanBatches.append(payload)
    }

    func postScanFinish(_ payload: PhotosScanFinishPayload) async throws {
        self.scanFinishes.append(payload)
    }

    func postScanChanges(_ payload: PhotosScanChangesPayload) async throws {
        self.scanChanges.append(payload)
        if let hook = self.onScanChanges { await hook() }
        if let err = self.scanChangesError { throw err }
    }

    func postStatus(_ payload: PhotosDeviceStatusPayload) async throws {
        self.statuses.append(payload)
    }

    func fetchWanted(limit: Int) async throws -> PhotosWantedResponse {
        if self.wantedQueue.isEmpty {
            return PhotosWantedResponse(paused: false, range: "all", wanted: [], remaining: 0)
        }
        return self.wantedQueue.removeFirst()
    }

    func postCopy(_ payload: PhotosCopyUploadPayload) async throws -> PhotosCopyReceipt {
        self.copyPayloads.append(payload)
        if let reply = self.copyReply {
            return try await reply(payload)
        }
        switch payload.status {
        case "gone": return .gone
        case "icloud_waiting": return .icloudWaiting
        default: return .received
        }
    }

    func fetchDashboardStateResult() async -> PhotosDashboardFetchResult {
        self.dashboardFetchCount += 1
        if let override = self.dashboardFetchResultOverride {
            return override
        }
        if let summary = self.dashboardSummary {
            return .ok(summary)
        }
        return .failed
    }

    func postPause() async throws { self.pauseCount += 1 }
    func postResume() async throws { self.resumeCount += 1 }
}

final class FakePhotosOutbox: PhotosOutbox, @unchecked Sendable {
    var spoolLoaded = true
    var capability: PhotosIngestCapability = .listed
    var staged: [PhotosOutboxCopy] = []
    var heldIDs: Set<String> = []
    var stageError: (any Error)?
    var kickCount = 0
    var progress = PhotosSendProgress(settled: 0, inFlight: 0, photosWaiting: 0, endpointHeld: false, retryDueIn: nil)

    func awaitSpoolLoaded() async -> Bool { self.spoolLoaded }
    func depth() async -> Int { self.staged.count + self.heldIDs.count }
    func holds(assetID: String) async -> Bool {
        self.heldIDs.contains(assetID) || self.staged.contains(where: { $0.assetID == assetID })
    }

    func stage(_ copy: PhotosOutboxCopy) async throws {
        if let err = self.stageError { throw err }
        self.staged.append(copy)
    }

    func ingestCapability() async -> PhotosIngestCapability { self.capability }
    func kick() async { self.kickCount += 1 }
    func sendProgress() async -> PhotosSendProgress { self.progress }
}

nonisolated func makeSampleAssetRow(
    id: String = "asset-1",
    cloudId: String? = "cloud-1",
    capturedAt: String? = "2026-10-01T12:00:00Z",
    sourceType: String? = "user_library"
) -> PhotosScanAssetRow {
    PhotosScanAssetRow(
        id: id,
        cloudId: cloudId,
        capturedAt: capturedAt,
        modifiedAt: capturedAt,
        mediaType: "photo",
        width: 4032,
        height: 3024,
        duration: nil,
        favorite: false,
        hidden: false,
        edited: false,
        screenshot: false,
        livePhoto: false,
        panorama: false,
        hdr: false,
        depth: false,
        burstIdentifier: nil,
        representsBurst: false,
        burstSelection: 0,
        sourceType: sourceType,
        location: nil,
        albums: [],
        extended: nil
    )
}
