// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstonePhotosCore
import XCTest

final class FolderPhotoSyncRunnerTests: XCTestCase {

    private final class MockRunnerHost: FolderPhotoSyncHost, @unchecked Sendable {
        private let lock = NSLock()
        var policy: FolderPhotoLivePolicy?
        var persistedState: FolderPhotoSyncState?
        var commitCount = 0
        var prepareCalls = 0
        var releaseCalls: [String] = []
        var disabledMarked = false
        var retryScheduledMs: Int64?
        var onPrepare: (() async -> Void)?

        init(policy: FolderPhotoLivePolicy, state: FolderPhotoSyncState) {
            self.policy = policy
            self.persistedState = state
        }

        func livePolicy() async -> FolderPhotoLivePolicy? {
            self.lock.withLock { self.policy }
        }

        func loadState() async -> FolderPhotoSyncState? {
            self.lock.withLock { self.persistedState }
        }

        func latestStateForMerge() async -> FolderPhotoSyncState? {
            self.lock.withLock { self.persistedState }
        }

        func commitState(_ state: FolderPhotoSyncState, status: PhotoCollectionStatus?) async -> Bool {
            self.lock.withLock {
                guard self.policy?.canSyncMetadata == true, self.persistedState != nil else {
                    return false
                }
                var updated = state
                if let status { updated.hydrateStatus(status) }
                self.persistedState = updated
                self.commitCount += 1
                return true
            }
        }

        func performWalkAndProbes(state: FolderPhotoSyncState) async -> FolderPhotoWalkProbeOutcome? {
            FolderPhotoWalkProbeOutcome(state: state, completeListing: true, changed: false)
        }

        func prepareWanted(
            candidateID: String,
            state: FolderPhotoSyncState,
            allowRemote: Bool
        ) async -> (state: FolderPhotoSyncState, outcome: FolderPhotoWantedPreparationOutcome) {
            let hook = self.lock.withLock { () -> (() async -> Void)? in
                self.prepareCalls += 1
                return self.onPrepare
            }
            if let hook { await hook() }
            let meta = MetaPhotoUpload(
                assetID: candidateID,
                collection: .folder(deviceCID: "cid-1", folderID: "f-1"),
                wantedRevision: "w-1",
                deliveryMode: .preview512,
                renditionKind: .preview
            )
            return (
                state,
                .upload(
                    filename: "library_photo.jpg",
                    bytes: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                    metaPhoto: meta,
                    capturedAt: "2026-07-14T10:00:00Z",
                    relativePath: "a.jpg",
                    sizeBytes: 100,
                    mtimeMs: 1000,
                    downloadedFromCloud: true
                )
            )
        }

        func releaseCloudDownload(relativePath: String, sizeBytes: UInt64, mtimeMs: Int64) async {
            self.lock.withLock { self.releaseCalls.append(relativePath) }
        }

        func markFolderPhotosDisabled() async {
            self.lock.withLock { self.disabledMarked = true }
        }

        func scheduleRetryAfter(milliseconds: Int64) async {
            self.lock.withLock { self.retryScheduledMs = milliseconds }
        }
    }

    private final class MockRunnerTransport: FolderPhotoSyncTransport, @unchecked Sendable {
        private let lock = NSLock()
        var wantedResponse: FolderPhotoWantedResponse
        var onWanted: (() async -> Void)?
        var onConfigure: (() async -> Void)?
        var uploadCount = 0
        var configureRequests: [FolderPhotoConfigureRequest] = []

        init(folderID: String, candidateID: String) {
            self.wantedResponse = FolderPhotoWantedResponse(
                collection: .folder(deviceCID: "cid-1", folderID: folderID),
                wanted: [
                    PhotoWantedContractItem(
                        candidateID: candidateID,
                        capturedAt: "2026-07-14T10:00:00Z",
                        reasonKind: "initial_range",
                        deliveryMode: "preview_512",
                        maxEdge: 512,
                        maxBytes: 262_144,
                        selectionRevision: "s-1",
                        wantedRevision: "w-1",
                        canReportGone: true
                    ),
                ]
            )
        }

        private func status(folderID: String) -> PhotoCollectionStatus {
            PhotoCollectionStatus(
                collection: .folder(deviceCID: "cid-1", folderID: folderID),
                state: "on",
                substate: "steady",
                upgradeState: .sharedPhotoPathActive
            )
        }

        func postScanStart(_ request: FolderPhotoScanStartRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanStartResponse> {
            .ok(FolderPhotoScanStartResponse(ok: true, collection: .folder(deviceCID: "cid-1", folderID: request.folderID)))
        }
        func postScanBatch(_ request: FolderPhotoScanBatchRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanBatchResponse> {
            .ok(FolderPhotoScanBatchResponse(ok: true, accepted: request.candidates.count))
        }
        func postScanFinish(_ request: FolderPhotoScanFinishRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanFinishResponse> {
            .ok(FolderPhotoScanFinishResponse(ok: true, selectionRevision: "s-1", status: self.status(folderID: request.folderID)))
        }
        func postScanChanges(_ request: FolderPhotoScanChangesRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanChangesResponse> {
            .ok(FolderPhotoScanChangesResponse(ok: true, selectionRevision: "s-2", status: self.status(folderID: request.folderID)))
        }
        func postConfigure(_ request: FolderPhotoConfigureRequest) async -> FolderPhotoRouteOutcome<PhotoCollectionStatus> {
            self.lock.withLock { self.configureRequests.append(request) }
            let hook = self.lock.withLock { self.onConfigure }
            if let hook { await hook() }
            return .ok(self.status(folderID: request.folderID))
        }
        func fetchStatus(folderID: String) async -> FolderPhotoRouteOutcome<FolderPhotoStatusResponse> {
            .ok(FolderPhotoStatusResponse(ok: true, status: self.status(folderID: folderID)))
        }
        func fetchWanted(folderID: String, limit: Int) async -> FolderPhotoRouteOutcome<FolderPhotoWantedResponse> {
            let hook = self.lock.withLock { self.onWanted }
            if let hook { await hook() }
            return self.lock.withLock { .ok(self.wantedResponse) }
        }
        func postNonCopy(_ request: PhotoNonCopyReport) async -> FolderPhotoRouteOutcome<FolderPhotoNonCopyResponse> {
            .ok(FolderPhotoNonCopyResponse(ok: true, status: request.status.rawValue, candidateID: request.candidateID, wantedRevision: request.wantedRevision))
        }
        func uploadPixels(
            filename: String,
            bytes: Data,
            metaPhoto: MetaPhotoUpload,
            capturedAt: String?,
            isCurrent: @escaping @Sendable () async -> Bool
        ) async -> FolderPhotoPixelUploadOutcome {
            guard await isCurrent() else { return .transient }
            self.lock.withLock { self.uploadCount += 1 }
            return .ack(PhotoPixelReceiptAck(
                collection: metaPhoto.collection,
                candidateID: metaPhoto.assetID,
                wantedRevision: metaPhoto.wantedRevision,
                clientClass: .delivered,
                receiptID: "r-1"
            ))
        }
    }

    private func readyState() -> (FolderPhotoSyncState, String) {
        var state = FolderPhotoSyncState()
        state.scanCompleted = true
        state.needsFullScan = false
        state.configDirty = false
        state.hydrateCollection(.folder(deviceCID: "cid-1", folderID: "f-1"))
        let cid = "cand-1"
        let cand = FolderPhotoCandidate(candidateID: cid, itemID: "item-1", relativePath: "a.jpg")
        state.items[cid] = FolderPhotoTrackedItem(
            candidateID: cid,
            relPath: "a.jpg",
            inode: FolderPhotoInode(device: 1, inode: 1),
            sizeBytes: 100,
            mtimeMs: 1000,
            sidecarPath: nil,
            sidecarSig: nil,
            revision: "rev-1",
            edited: false,
            candidate: cand,
            syncedRevision: "rev-1",
            syncedRelPath: "a.jpg",
            syncedAvailability: .localAvailable
        )
        return (state, cid)
    }

    func testStopDuringWantedPreventsPrepareUploadAndStateRecreation() async {
        let (state, cid) = self.readyState()
        let policy = FolderPhotoLivePolicy(
            folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false
        )
        let host = MockRunnerHost(policy: policy, state: state)
        let transport = MockRunnerTransport(folderID: "f-1", candidateID: cid)
        transport.onWanted = {
            host.policy = nil
            host.persistedState = nil
        }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(host.prepareCalls, 0, "Stopped folder during /wanted must never read or prepare pixels")
        XCTAssertEqual(transport.uploadCount, 0, "Stopped folder during /wanted must never upload pixels")
        XCTAssertNil(host.persistedState, "Deleted state must never be recreated after stop")
    }

    func testStopDuringPreparePreventsUploadAndReleasesCloudDownload() async {
        let (state, cid) = self.readyState()
        let policy = FolderPhotoLivePolicy(
            folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: true
        )
        let host = MockRunnerHost(policy: policy, state: state)
        let transport = MockRunnerTransport(folderID: "f-1", candidateID: cid)
        host.onPrepare = {
            // Pause/stop mid-preparation before upload starts.
            host.policy = FolderPhotoLivePolicy(
                folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
                facet: nil, isPaused: true, canSyncMetadata: true, canTransferPixels: false, allowRemoteCloudFetch: false
            )
        }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(host.prepareCalls, 1)
        XCTAssertEqual(transport.uploadCount, 0, "Paused/stopped folder during prepare must never upload pixels")
        XCTAssertEqual(host.releaseCalls, ["a.jpg"], "Aborted cloud download must be released")
    }

    func testFlushPendingTurnOffsClearsDeliveredAndStopsOnDisabled() async {
        let (state, cid) = self.readyState()
        let transport = MockRunnerTransport(folderID: "f-1", candidateID: cid)
        _ = state
        final class Cleared: @unchecked Sendable {
            private let lock = NSLock()
            var ids: [String] = []
            func add(_ id: String) { self.lock.withLock { self.ids.append(id) } }
        }
        let cleared = Cleared()
        await FolderPhotoSyncRunner.flushPendingTurnOffs(
            folderIDs: ["f-1", "f-2"],
            transport: transport,
            isCurrent: { true },
            onCleared: { cleared.add($0) },
            onDisabled: {}
        )
        XCTAssertEqual(cleared.ids, ["f-1", "f-2"])
        XCTAssertEqual(transport.configureRequests.map(\.turnOff), [true, true])
    }

    func testExistingFolderOptInPreservesHeldOutHistoryAndClearsConfigDirty() async {
        var state = FolderPhotoSyncState()
        state.optInExistingFolder(existing: [(relPath: "old.jpg", inode: FolderPhotoInode(device: 1, inode: 99))])
        let policy = FolderPhotoLivePolicy(
            folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 1
        )
        let host = MockRunnerHost(policy: policy, state: state)
        let transport = MockRunnerTransport(folderID: "f-1", candidateID: "cand-1")
        transport.wantedResponse = FolderPhotoWantedResponse(
            collection: .folder(deviceCID: "cid-1", folderID: "f-1"),
            wanted: []
        )

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.configureRequests.count, 1)
        XCTAssertEqual(transport.configureRequests.first?.range, .newOnly)
        XCTAssertEqual(host.persistedState?.hasHeldOutPhotoHistory, true, "Bootstrap configure(range: none) must keep pre-opt-in files held out")
        XCTAssertEqual(host.persistedState?.olderPhotoHistoryScanned, false)
        XCTAssertEqual(host.persistedState?.configDirty, false, "Clean bootstrap configure must clear configDirty")
        XCTAssertNil(host.persistedState?.pendingRange)

        // Second pass with no owner changes must NOT send a redundant configure.
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.configureRequests.count, 1)
    }

    func testConcurrentSettingsChangeDuringBootstrapConfigurePreservesHeldOutHistory() async {
        var state = FolderPhotoSyncState()
        state.optInExistingFolder(existing: [(relPath: "old.jpg", inode: FolderPhotoInode(device: 1, inode: 99))])
        let initialPolicy = FolderPhotoLivePolicy(
            folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 1
        )
        let host = MockRunnerHost(policy: initialPolicy, state: state)
        let transport = MockRunnerTransport(folderID: "f-1", candidateID: "cand-1")
        transport.wantedResponse = FolderPhotoWantedResponse(
            collection: .folder(deviceCID: "cid-1", folderID: "f-1"),
            wanted: []
        )
        transport.onConfigure = {
            // Owner toggles keepOriginals while bootstrap configure(range: "none") is in flight.
            // Disk still holds the pre-commit pendingRange == .newOnly; this must NOT be mistaken
            // for an unlockHistory() call.
            if var disk = host.persistedState {
                disk.configDirty = true
                host.persistedState = disk
            }
            host.policy = FolderPhotoLivePolicy(
                folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: true,
                facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
                allowRemoteCloudFetch: false, configGeneration: 2
            )
            transport.onConfigure = nil
        }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(host.persistedState?.hasHeldOutPhotoHistory, true)
        XCTAssertEqual(host.persistedState?.configDirty, true, "Concurrent keepOriginals change must remain dirty for next pass")
        XCTAssertNil(host.persistedState?.pendingRange)

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.configureRequests.count, 2)
        XCTAssertEqual(transport.configureRequests.last?.keepOriginals, true)
        XCTAssertNil(transport.configureRequests.last?.range)
        XCTAssertEqual(host.persistedState?.hasHeldOutPhotoHistory, true)
        XCTAssertEqual(host.persistedState?.configDirty, false)
    }

    func testConcurrentUnlockHistoryDuringConfigurePropagatesUnlockGeneration() async {
        var state = FolderPhotoSyncState()
        state.optInExistingFolder(existing: [(relPath: "old.jpg", inode: FolderPhotoInode(device: 1, inode: 99))])
        let initialPolicy = FolderPhotoLivePolicy(
            folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 1
        )
        let host = MockRunnerHost(policy: initialPolicy, state: state)
        let transport = MockRunnerTransport(folderID: "f-1", candidateID: "cand-1")
        transport.wantedResponse = FolderPhotoWantedResponse(
            collection: .folder(deviceCID: "cid-1", folderID: "f-1"),
            wanted: []
        )
        transport.onConfigure = {
            if var disk = host.persistedState {
                disk.unlockHistory(range: .all)
                host.persistedState = disk
            }
            host.policy = FolderPhotoLivePolicy(
                folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
                facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
                allowRemoteCloudFetch: false, configGeneration: 2
            )
            transport.onConfigure = nil
        }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(host.persistedState?.hasHeldOutPhotoHistory, false)
        XCTAssertEqual(host.persistedState?.pendingWidenRange, .all)
        XCTAssertEqual(host.persistedState?.needsFullScan, true)
        XCTAssertEqual(host.persistedState?.needsWalkBeforeFullScan, true)
    }
}
