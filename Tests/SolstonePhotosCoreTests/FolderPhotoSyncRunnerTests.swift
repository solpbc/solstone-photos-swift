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
        var failCommits = false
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
                guard !self.failCommits, self.policy?.canSyncMetadata == true, self.persistedState != nil else {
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
            let wantedRev = state.pendingWanted[candidateID]?.item.wantedRevision ?? "w-1"
            let relPath = state.items[candidateID]?.relPath ?? "a.jpg"
            let meta = MetaPhotoUpload(
                assetID: candidateID,
                collection: state.runtimeCollection ?? .folder(deviceCID: "cid-1", folderID: "f-1"),
                wantedRevision: wantedRev,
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
                    relativePath: relPath,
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
        var onWanted: (@Sendable () async -> Void)?
        var onConfigure: (@Sendable () async -> Void)?
        var scanStartResponder: (@Sendable (FolderPhotoScanStartRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanStartResponse>)?
        var scanBatchResponder: (@Sendable (FolderPhotoScanBatchRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanBatchResponse>)?
        var scanFinishResponder: (@Sendable (FolderPhotoScanFinishRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanFinishResponse>)?
        var configureResponder: (@Sendable (FolderPhotoConfigureRequest) async -> FolderPhotoRouteOutcome<PhotoCollectionStatus>)?
        var statusResponder: (@Sendable (String) async -> FolderPhotoRouteOutcome<FolderPhotoStatusResponse>)?
        var wantedResponder: (@Sendable (String, Int) async -> FolderPhotoRouteOutcome<FolderPhotoWantedResponse>)?
        var uploadResponder: (@Sendable (MetaPhotoUpload) async -> FolderPhotoPixelUploadOutcome)?
        var uploadCount = 0
        var scanStartRequests: [FolderPhotoScanStartRequest] = []
        var scanBatchCount = 0
        var scanFinishCount = 0
        var wantedFetchCount = 0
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
            let responder = self.lock.withLock { () -> (@Sendable (FolderPhotoScanStartRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanStartResponse>)? in
                self.scanStartRequests.append(request)
                return self.scanStartResponder
            }
            if let responder { return await responder(request) }
            return .ok(FolderPhotoScanStartResponse(ok: true, collection: .folder(deviceCID: "cid-1", folderID: request.folderID)))
        }
        func postScanBatch(_ request: FolderPhotoScanBatchRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanBatchResponse> {
            let responder = self.lock.withLock { () -> (@Sendable (FolderPhotoScanBatchRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanBatchResponse>)? in
                self.scanBatchCount += 1
                return self.scanBatchResponder
            }
            if let responder { return await responder(request) }
            return .ok(FolderPhotoScanBatchResponse(ok: true, accepted: request.candidates.count))
        }
        func postScanFinish(_ request: FolderPhotoScanFinishRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanFinishResponse> {
            let responder = self.lock.withLock { () -> (@Sendable (FolderPhotoScanFinishRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanFinishResponse>)? in
                self.scanFinishCount += 1
                return self.scanFinishResponder
            }
            if let responder { return await responder(request) }
            return .ok(FolderPhotoScanFinishResponse(ok: true, selectionRevision: "s-1", status: self.status(folderID: request.folderID)))
        }
        func postScanChanges(_ request: FolderPhotoScanChangesRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanChangesResponse> {
            .ok(FolderPhotoScanChangesResponse(ok: true, selectionRevision: "s-2", status: self.status(folderID: request.folderID)))
        }
        func postConfigure(_ request: FolderPhotoConfigureRequest) async -> FolderPhotoRouteOutcome<PhotoCollectionStatus> {
            self.lock.withLock { self.configureRequests.append(request) }
            let hook = self.lock.withLock { self.onConfigure }
            if let hook { await hook() }
            let responder = self.lock.withLock { self.configureResponder }
            if let responder { return await responder(request) }
            return .ok(self.status(folderID: request.folderID))
        }
        func fetchStatus(folderID: String) async -> FolderPhotoRouteOutcome<FolderPhotoStatusResponse> {
            let responder = self.lock.withLock { self.statusResponder }
            if let responder { return await responder(folderID) }
            return .ok(FolderPhotoStatusResponse(ok: true, status: self.status(folderID: folderID)))
        }
        func fetchWanted(folderID: String, limit: Int) async -> FolderPhotoRouteOutcome<FolderPhotoWantedResponse> {
            let (hook, responder) = self.lock.withLock { () -> ((@Sendable () async -> Void)?, (@Sendable (String, Int) async -> FolderPhotoRouteOutcome<FolderPhotoWantedResponse>)?) in
                self.wantedFetchCount += 1
                return (self.onWanted, self.wantedResponder)
            }
            if let hook { await hook() }
            if let responder { return await responder(folderID, limit) }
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
            let responder = self.lock.withLock { self.uploadResponder }
            if let responder { return await responder(metaPhoto) }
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
        state.clearDirtyConfigFields()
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
        XCTAssertEqual(transport.configureRequests.first?.initialRange, .newOnly)
        XCTAssertNil(transport.configureRequests.first?.range, "Automatic future-only setup must never serialize as range=none")
        XCTAssertNil(transport.configureRequests.first?.widenRange)
        XCTAssertNil(transport.configureRequests.first?.paused, "Automatic future-only setup must never send paused: false")
        XCTAssertEqual(host.persistedState?.hasHeldOutPhotoHistory, true, "Bootstrap configure(initial_range: none) must keep pre-opt-in files held out")
        XCTAssertEqual(host.persistedState?.olderPhotoHistoryScanned, false)
        XCTAssertEqual(host.persistedState?.hasDirtyConfigFields, false, "Clean bootstrap configure must keep dirty config flags clear")
        XCTAssertNil(host.persistedState?.pendingInitialRange)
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
            // Owner toggles keepOriginals while bootstrap configure(initial_range: "none") is in flight.
            // Disk still holds the pre-commit pendingInitialRange == .newOnly; this must NOT be mistaken
            // for an unlockHistory() call.
            if var disk = host.persistedState {
                disk.markKeepOriginalsDirty()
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
        XCTAssertEqual(host.persistedState?.keepOriginalsDirty, true, "Concurrent keepOriginals change must remain dirty for next pass")
        XCTAssertEqual(host.persistedState?.interpretationDirty, false)
        XCTAssertEqual(host.persistedState?.pausedDirty, false)
        XCTAssertNil(host.persistedState?.pendingInitialRange)
        XCTAssertNil(host.persistedState?.pendingRange)

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.configureRequests.count, 2)
        XCTAssertEqual(transport.configureRequests.last?.keepOriginals, true)
        XCTAssertNil(transport.configureRequests.last?.interpretation, "Single-field keepOriginals edit must omit unrelated interpretation")
        XCTAssertNil(transport.configureRequests.last?.paused, "Single-field keepOriginals edit must omit unrelated paused")
        XCTAssertNil(transport.configureRequests.last?.initialRange)
        XCTAssertNil(transport.configureRequests.last?.range)
        XCTAssertEqual(host.persistedState?.hasHeldOutPhotoHistory, true)
        XCTAssertEqual(host.persistedState?.hasDirtyConfigFields, false)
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

    func testAutomaticInitialRangeHFirstAndLostResponseRetryPreserveSavedRange() async throws {
        // Stateful 15.10.0 journal simulator enforcing lock-atomic conditional `initial_range: "none"`
        // AND journal `folder_scan_start` / `folder_configure` semantics for keep_originals, interpretation, and paused.
        final class FakeJournal1510: @unchecked Sendable {
            private let lock = NSLock()
            var chosenRange: String? = nil
            var chosenAtTick: Int? = nil
            var paused = false
            var keepOriginals = false
            var interpretation: FolderPhotoInterpretation? = nil
            var tick = 0
            var dropNextConfigureReply = false

            func hChoose(
                range: String,
                pause: Bool,
                keepOriginals: Bool = false,
                interpretation: FolderPhotoInterpretation? = nil
            ) {
                self.lock.withLock {
                    self.tick += 1
                    self.chosenRange = range
                    self.chosenAtTick = self.tick
                    self.paused = pause
                    self.keepOriginals = keepOriginals
                    if let interpretation { self.interpretation = interpretation }
                }
            }

            func applyScanStart(_ req: FolderPhotoScanStartRequest) {
                self.lock.withLock {
                    if self.interpretation == nil, let interp = req.interpretation {
                        self.interpretation = interp
                    }
                    if let ko = req.keepOriginals {
                        self.keepOriginals = ko
                    }
                }
            }

            func status(folderID: String) -> PhotoCollectionStatus {
                self.lock.withLock {
                    self.statusUnlocked(folderID: folderID)
                }
            }

            func applyConfigure(_ req: FolderPhotoConfigureRequest) -> FolderPhotoRouteOutcome<PhotoCollectionStatus> {
                let (shouldDrop, status) = self.lock.withLock { () -> (Bool, PhotoCollectionStatus) in
                    if let interp = req.interpretation {
                        self.interpretation = interp
                    }
                    if let ko = req.keepOriginals {
                        self.keepOriginals = ko
                    }
                    if let explicit = req.range {
                        self.tick += 1
                        switch explicit {
                        case .newOnly: self.chosenRange = "none"
                        case .days30: self.chosenRange = "30d"
                        case .months6: self.chosenRange = "6m"
                        case .year1: self.chosenRange = "1y"
                        case .all: self.chosenRange = "all"
                        case .custom: self.chosenRange = "custom"
                        }
                        self.chosenAtTick = self.tick
                    } else if req.initialRange == .newOnly {
                        if self.chosenRange == nil {
                            self.tick += 1
                            self.chosenRange = "none"
                            self.chosenAtTick = self.tick
                        }
                    }
                    if let p = req.paused {
                        self.paused = p
                    }
                    let drop = self.dropNextConfigureReply
                    self.dropNextConfigureReply = false
                    return (drop, self.statusUnlocked(folderID: req.folderID))
                }
                return shouldDrop ? .transient : .ok(status)
            }

            private func statusUnlocked(folderID: String) -> PhotoCollectionStatus {
                let estimates: [String: PhotoCollectionHistoryEstimate]
                switch self.chosenRange {
                case "30d":
                    estimates = [
                        "none": PhotoCollectionHistoryEstimate(covered: false),
                        "30d": PhotoCollectionHistoryEstimate(covered: true, photos: 4),
                        "all": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 6, photos: 10),
                    ]
                case "none":
                    estimates = [
                        "none": PhotoCollectionHistoryEstimate(covered: true),
                        "30d": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 4, photos: 4),
                    ]
                default:
                    estimates = [:]
                }
                return PhotoCollectionStatus(
                    collection: .folder(deviceCID: "cid-1", folderID: folderID),
                    state: self.paused ? "paused" : (self.chosenRange == nil ? "setting_up" : "on"),
                    substate: self.chosenRange == nil ? "choose" : "steady",
                    upgradeState: .sharedPhotoPathActive,
                    historyEstimates: estimates
                )
            }
        }

        // Case A: H confirms "30d" + paused=true + keep_originals=true + personal_photo_collection
        // BEFORE delayed automatic scan/start + configure(initial_range="none") arrives!
        let journalA = FakeJournal1510()
        journalA.hChoose(range: "30d", pause: true, keepOriginals: true, interpretation: .personalPhotoCollection)
        var stateA = FolderPhotoSyncState()
        stateA.optInExistingFolder(existing: [(relPath: "old.jpg", inode: FolderPhotoInode(device: 1, inode: 10))])
        let policyA = FolderPhotoLivePolicy(
            folderID: "f-hfirst", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 1
        )
        let hostA = MockRunnerHost(policy: policyA, state: stateA)
        let transportA = MockRunnerTransport(folderID: "f-hfirst", candidateID: "c-1")
        transportA.wantedResponse = FolderPhotoWantedResponse(collection: .folder(deviceCID: "cid-1", folderID: "f-hfirst"), wanted: [])
        transportA.configureResponder = { req in journalA.applyConfigure(req) }
        transportA.statusResponder = { fid in .ok(FolderPhotoStatusResponse(ok: true, status: journalA.status(folderID: fid))) }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: hostA, transport: transportA)
        let startA = try XCTUnwrap(transportA.scanStartRequests.first)
        journalA.applyScanStart(startA)
        let startAJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(try FolderPhotoWire.scanStartRequest(startA).body)) as? [String: Any])
        XCTAssertNil(startAJSON["keep_originals"], "scan/start JSON must omit keep_originals so it never overwrites H")
        XCTAssertNil(startAJSON["paused"])

        XCTAssertEqual(transportA.configureRequests.count, 1)
        let cfgA = try XCTUnwrap(transportA.configureRequests.first)
        let cfgAJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(try FolderPhotoWire.configureRequest(cfgA).body)) as? [String: Any])
        XCTAssertEqual(cfgAJSON["initial_range"] as? String, "none")
        XCTAssertNil(cfgAJSON["range"])
        XCTAssertNil(cfgAJSON["widen_range"])
        XCTAssertNil(cfgAJSON["paused"], "Automatic bootstrap configure JSON must omit paused")
        XCTAssertNil(cfgAJSON["keep_originals"], "Automatic bootstrap configure JSON must omit keep_originals")
        XCTAssertNil(cfgAJSON["interpretation"], "Automatic bootstrap configure JSON must omit interpretation")
        XCTAssertNil(cfgAJSON["display_name"])
        XCTAssertNil(cfgAJSON["facet"])

        XCTAssertEqual(journalA.chosenRange, "30d", "Delayed initial_range=none must preserve H's saved 30d range")
        XCTAssertEqual(journalA.paused, true, "Delayed initial_range=none must never unpause H's paused collection")
        XCTAssertEqual(journalA.keepOriginals, true, "Delayed bootstrap scan/start + configure must preserve H's keep_originals=true")
        XCTAssertEqual(journalA.interpretation, .personalPhotoCollection, "Delayed bootstrap must preserve H's interpretation")
        XCTAssertNil(hostA.persistedState?.pendingInitialRange)
        XCTAssertEqual(hostA.persistedState?.lastStatus?.isPhotoHistoryOptedIn, true)
        XCTAssertEqual(hostA.persistedState?.lastStatus?.state, "paused")

        // Restart (`restartSetup`) must ALSO preserve H's range, paused, keep_originals, and interpretation!
        if var disk = hostA.persistedState {
            disk.restartSetup()
            hostA.persistedState = disk
        }
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: hostA, transport: transportA)
        let restartStart = try XCTUnwrap(transportA.scanStartRequests.last)
        journalA.applyScanStart(restartStart)
        let restartStartJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(try FolderPhotoWire.scanStartRequest(restartStart).body)) as? [String: Any])
        XCTAssertNil(restartStartJSON["keep_originals"], "restartSetup scan/start JSON must omit keep_originals")
        XCTAssertEqual(transportA.configureRequests.count, 1, "restartSetup must not emit a configure that clobbers H settings")
        XCTAssertEqual(journalA.chosenRange, "30d")
        XCTAssertEqual(journalA.paused, true)
        XCTAssertEqual(journalA.keepOriginals, true)
        XCTAssertEqual(journalA.interpretation, .personalPhotoCollection)

        // Case B: Lost reply on initial_range="none" + retry preserves saved T1 anchor AND H-intervened settings.
        let journalB = FakeJournal1510()
        journalB.dropNextConfigureReply = true
        var stateB = FolderPhotoSyncState()
        stateB.optInExistingFolder(existing: [(relPath: "old.jpg", inode: FolderPhotoInode(device: 1, inode: 11))])
        let policyB = FolderPhotoLivePolicy(
            folderID: "f-retry", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 1
        )
        let hostB = MockRunnerHost(policy: policyB, state: stateB)
        let transportB = MockRunnerTransport(folderID: "f-retry", candidateID: "c-1")
        transportB.wantedResponse = FolderPhotoWantedResponse(collection: .folder(deviceCID: "cid-1", folderID: "f-retry"), wanted: [])
        transportB.configureResponder = { req in journalB.applyConfigure(req) }
        transportB.statusResponder = { fid in .ok(FolderPhotoStatusResponse(ok: true, status: journalB.status(folderID: fid))) }

        // Pass 1 commits "none" at T1 on journal, then reply is lost (.transient).
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: hostB, transport: transportB)
        XCTAssertEqual(journalB.chosenRange, "none")
        let t1 = journalB.chosenAtTick
        XCTAssertEqual(hostB.persistedState?.pendingInitialRange, .newOnly, "Lost reply must retain pendingInitialRange for retry")

        // Retry with no H change must preserve T1 anchor without re-anchoring.
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: hostB, transport: transportB)
        XCTAssertEqual(transportB.configureRequests.count, 2)
        XCTAssertEqual(transportB.configureRequests[1].initialRange, .newOnly)
        XCTAssertNil(transportB.configureRequests[1].range)
        XCTAssertEqual(journalB.chosenRange, "none")
        XCTAssertEqual(journalB.chosenAtTick, t1, "Retry of initial_range=none must not re-anchor T1")
        XCTAssertNil(hostB.persistedState?.pendingInitialRange)

        // Repeat lost-reply where H chooses "30d" + pauses + enables keep_originals BEFORE retry lands.
        let journalC = FakeJournal1510()
        journalC.dropNextConfigureReply = true
        var stateC = FolderPhotoSyncState()
        stateC.optInExistingFolder(existing: [(relPath: "old.jpg", inode: FolderPhotoInode(device: 1, inode: 12))])
        let hostC = MockRunnerHost(policy: policyB, state: stateC)
        let transportC = MockRunnerTransport(folderID: "f-retry", candidateID: "c-1")
        transportC.wantedResponse = FolderPhotoWantedResponse(collection: .folder(deviceCID: "cid-1", folderID: "f-retry"), wanted: [])
        transportC.configureResponder = { req in journalC.applyConfigure(req) }
        transportC.statusResponder = { fid in .ok(FolderPhotoStatusResponse(ok: true, status: journalC.status(folderID: fid))) }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: hostC, transport: transportC)
        XCTAssertEqual(hostC.persistedState?.pendingInitialRange, .newOnly)
        journalC.hChoose(range: "30d", pause: true, keepOriginals: true, interpretation: .personalPhotoCollection)
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: hostC, transport: transportC)
        XCTAssertEqual(journalC.chosenRange, "30d", "Lost-reply retry must preserve H choice made before retry")
        XCTAssertEqual(journalC.paused, true)
        XCTAssertEqual(journalC.keepOriginals, true)
        XCTAssertEqual(journalC.interpretation, .personalPhotoCollection)
        XCTAssertNil(hostC.persistedState?.pendingInitialRange)
    }

    func testOlderPre1510JournalIgnoresInitialRangeFailsClosedAndLeavesExplicitReviewOpen() async {
        // Older journal (<15.10.0) ignores unknown `initial_range`, leaves chosen_range unset,
        // and returns 200 OK with `substate: "choose"`. Client must fail closed (no `range: "none"`
        // fallback) and leave explicit journal review available.
        let chooseStatus = PhotoCollectionStatus(
            collection: .folder(deviceCID: "cid-old", folderID: "f-old"),
            state: "setting_up",
            substate: "choose",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(scannedTotal: 0, selected: 0, inJournal: 0, available: 0),
            historyEstimates: [:]
        )
        var state = FolderPhotoSyncState()
        state.optInExistingFolder(existing: [(relPath: "old.jpg", inode: FolderPhotoInode(device: 1, inode: 20))])
        let policy = FolderPhotoLivePolicy(
            folderID: "f-old", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 1
        )
        let host = MockRunnerHost(policy: policy, state: state)
        let transport = MockRunnerTransport(folderID: "f-old", candidateID: "c-1")
        transport.wantedResponse = FolderPhotoWantedResponse(collection: .folder(deviceCID: "cid-old", folderID: "f-old"), wanted: [])
        transport.configureResponder = { req in
            XCTAssertNil(req.range, "Client must never fall back to unconditional range=none on older journals")
            return .ok(chooseStatus)
        }
        transport.statusResponder = { _ in .ok(FolderPhotoStatusResponse(ok: true, status: chooseStatus)) }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.configureRequests.count, 1)
        XCTAssertEqual(transport.configureRequests.first?.initialRange, .newOnly)
        XCTAssertNil(transport.configureRequests.first?.range)
        XCTAssertNil(host.persistedState?.pendingInitialRange, "Older-journal 200 OK must clear pendingInitialRange without retry loop")

        // Second pass must NOT re-send configure or fall back to range="none".
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.configureRequests.count, 1)

        let controls = FolderPhotoControlsPolicy(
            folderID: "f-old",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: host.persistedState?.hasHeldOutPhotoHistory ?? false,
            olderPhotoHistoryScanned: host.persistedState?.olderPhotoHistoryScanned ?? false,
            photoStatus: host.persistedState?.lastStatus.map(FolderPhotoStatusSummary.init)
        )
        XCTAssertTrue(controls.showsChooseInitialRangeInJournal, "Explicit review CTA must remain available on pre-15.10.0 journals")
        XCTAssertTrue(controls.showsReviewOlderPhotosInJournal)
        XCTAssertTrue(controls.showsScanOlderPhotosAction)
    }

    func testExplicitSettingsPauseResumeAndScanOnlyPathsRemainIntact() async throws {
        // 1. Brand-new folder setup is pure scan-only (zero configure calls, scan/start omits keep_originals).
        var newState = FolderPhotoSyncState()
        newState.prepareNewFolderSetup()
        let basePolicy = FolderPhotoLivePolicy(
            folderID: "f-new", displayName: "Photos", interpretation: .personalPhotoCollection, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 1
        )
        let host = MockRunnerHost(policy: basePolicy, state: newState)
        let transport = MockRunnerTransport(folderID: "f-new", candidateID: "c-1")
        transport.wantedResponse = FolderPhotoWantedResponse(collection: .folder(deviceCID: "cid-1", folderID: "f-new"), wanted: [])
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.configureRequests.count, 0, "Brand-new folder scan-only setup must not send configure")
        let initialScanStart = try XCTUnwrap(transport.scanStartRequests.first)
        XCTAssertEqual(initialScanStart.interpretation, .personalPhotoCollection)
        XCTAssertNil(initialScanStart.keepOriginals)

        // 2. Explicit single-field change to keepOriginals emits ONLY keep_originals (omits interpretation, paused, range).
        if var disk = host.persistedState {
            disk.markKeepOriginalsDirty()
            host.persistedState = disk
        }
        host.policy = FolderPhotoLivePolicy(
            folderID: "f-new", displayName: "Photos", interpretation: .personalPhotoCollection, keepOriginals: true,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 2
        )
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.configureRequests.count, 1)
        let koJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(try FolderPhotoWire.configureRequest(try XCTUnwrap(transport.configureRequests.last)).body)) as? [String: Any])
        XCTAssertEqual(koJSON["keep_originals"] as? Bool, true)
        XCTAssertNil(koJSON["interpretation"])
        XCTAssertNil(koJSON["paused"])
        XCTAssertNil(koJSON["initial_range"])
        XCTAssertNil(koJSON["range"])

        // 3. Explicit single-field change to interpretation emits ONLY interpretation (omits keep_originals, paused).
        if var disk = host.persistedState {
            disk.markInterpretationDirty()
            host.persistedState = disk
        }
        host.policy = FolderPhotoLivePolicy(
            folderID: "f-new", displayName: "Photos", interpretation: .mixed, keepOriginals: true,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 3
        )
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        let interpJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(try FolderPhotoWire.configureRequest(try XCTUnwrap(transport.configureRequests.last)).body)) as? [String: Any])
        XCTAssertEqual(interpJSON["interpretation"] as? String, "mixed")
        XCTAssertNil(interpJSON["keep_originals"])
        XCTAssertNil(interpJSON["paused"])

        // 4. Explicit single-field pause emits ONLY paused: true; explicit resume emits ONLY paused: false.
        if var disk = host.persistedState {
            disk.markPausedDirty()
            host.persistedState = disk
        }
        host.policy = FolderPhotoLivePolicy(
            folderID: "f-new", displayName: "Photos", interpretation: .mixed, keepOriginals: true,
            facet: nil, isPaused: true, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 4
        )
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        let pauseJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(try FolderPhotoWire.configureRequest(try XCTUnwrap(transport.configureRequests.last)).body)) as? [String: Any])
        XCTAssertEqual(pauseJSON["paused"] as? Bool, true)
        XCTAssertNil(pauseJSON["keep_originals"])
        XCTAssertNil(pauseJSON["interpretation"])

        if var disk = host.persistedState {
            disk.markPausedDirty()
            host.persistedState = disk
        }
        host.policy = FolderPhotoLivePolicy(
            folderID: "f-new", displayName: "Photos", interpretation: .mixed, keepOriginals: true,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 5
        )
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        let resumeJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(try FolderPhotoWire.configureRequest(try XCTUnwrap(transport.configureRequests.last)).body)) as? [String: Any])
        XCTAssertEqual(resumeJSON["paused"] as? Bool, false)
        XCTAssertNil(resumeJSON["keep_originals"])
        XCTAssertNil(resumeJSON["interpretation"])

        // 5. Post-bootstrap scanOlderPhotoHistory is pure scan-only (zero extra configure call, scan/start omits keep_originals).
        let beforeScanCount = transport.configureRequests.count
        if var disk = host.persistedState {
            disk.scanOlderPhotoHistory()
            disk.needsWalkBeforeFullScan = false
            host.persistedState = disk
        }
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.configureRequests.count, beforeScanCount, "Post-bootstrap scanOlderPhotoHistory must remain scan-only")
        XCTAssertNil(transport.scanStartRequests.last?.keepOriginals, "scanOlderPhotoHistory scan/start must omit keep_originals")
    }

    func testTwoPendingItemsMismatchedAckLeavesBothPendingWithoutEvictionThenValidRetryDeliversWithDedupRendition() async {
        // Two pending wanted items A and B with cloud-downloaded local copies.
        let col = PhotoCollectionRef.folder(deviceCID: "cid-1", folderID: "f-1")
        let wrongCol = PhotoCollectionRef.folder(deviceCID: "cid-1", folderID: "f-other")
        var state = FolderPhotoSyncState()
        state.scanCompleted = true
        state.needsFullScan = false
        state.clearDirtyConfigFields()
        state.hydrateCollection(col)

        let cidA = "cand-a"
        let cidB = "cand-b"
        let itemA = FolderPhotoTrackedItem(
            candidateID: cidA,
            relPath: "a.jpg",
            inode: FolderPhotoInode(device: 1, inode: 101),
            sizeBytes: 100,
            mtimeMs: 1000,
            sidecarPath: nil,
            sidecarSig: nil,
            revision: "s:100:m:1000",
            edited: false,
            candidate: FolderPhotoCandidate(candidateID: cidA, itemID: "item-a", relativePath: "a.jpg"),
            syncedRevision: "s:100:m:1000",
            syncedRelPath: "a.jpg",
            syncedAvailability: .localAvailable
        )
        let itemB = FolderPhotoTrackedItem(
            candidateID: cidB,
            relPath: "b.jpg",
            inode: FolderPhotoInode(device: 1, inode: 102),
            sizeBytes: 100,
            mtimeMs: 1000,
            sidecarPath: nil,
            sidecarSig: nil,
            revision: "s:100:m:1000",
            edited: false,
            candidate: FolderPhotoCandidate(candidateID: cidB, itemID: "item-b", relativePath: "b.jpg"),
            syncedRevision: "s:100:m:1000",
            syncedRelPath: "b.jpg",
            syncedAvailability: .localAvailable
        )
        state.items[cidA] = itemA
        state.items[cidB] = itemB

        let wantedA = PhotoWantedContractItem(
            candidateID: cidA, capturedAt: "2026-07-14T10:00:00Z", reasonKind: "initial_range",
            deliveryMode: "preview_512", maxEdge: 512, maxBytes: 262_144,
            selectionRevision: "s-1", wantedRevision: "w-a", canReportGone: true
        )
        let wantedB = PhotoWantedContractItem(
            candidateID: cidB, capturedAt: "2026-07-14T10:05:00Z", reasonKind: "initial_range",
            deliveryMode: "preview_512", maxEdge: 512, maxBytes: 262_144,
            selectionRevision: "s-1", wantedRevision: "w-b", canReportGone: true
        )
        state.applyWantedResponse(FolderPhotoWantedResponse(collection: col, wanted: [wantedA, wantedB]))

        let policy = FolderPhotoLivePolicy(
            folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: true, configGeneration: 1
        )
        let host = MockRunnerHost(policy: policy, state: state)
        let transport = MockRunnerTransport(folderID: "f-1", candidateID: cidA)
        transport.wantedResponse = FolderPhotoWantedResponse(collection: col, wanted: [wantedA, wantedB])

        // Pass 1: Upload A receives a mismatched ACK naming sibling pending item B, and upload B
        // receives a wrong-collection ACK for B (then a wrong-wanted-revision check). Neither A nor B
        // may be released, and NEITHER cloud download may be evicted.
        transport.uploadResponder = { meta in
            if meta.assetID == cidA {
                return .ack(PhotoPixelReceiptAck(
                    collection: col,
                    candidateID: cidB,
                    wantedRevision: "w-b",
                    clientClass: .delivered,
                    receiptID: "rcpt-cross-b"
                ))
            }
            return .ack(PhotoPixelReceiptAck(
                collection: wrongCol,
                candidateID: cidB,
                wantedRevision: "w-b",
                clientClass: .delivered,
                receiptID: "rcpt-wrong-col"
            ))
        }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(Set(Array(host.persistedState?.pendingWanted.keys ?? [:].keys)), Set([cidA, cidB]), "Mismatched ACKs must leave both A and B pending")
        XCTAssertTrue(host.releaseCalls.isEmpty, "Mismatched ACK for A must NOT evict A's cloud download")

        // Pass 2: Upload A receives a wrong wanted_revision for A; upload B holds (.transient).
        // Still zero releases and zero evictions.
        transport.uploadResponder = { meta in
            if meta.assetID == cidA {
                return .ack(PhotoPixelReceiptAck(
                    collection: col,
                    candidateID: cidA,
                    wantedRevision: "w-stale",
                    clientClass: .delivered,
                    receiptID: "rcpt-stale-rev"
                ))
            }
            return .transient
        }
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(Set(Array(host.persistedState?.pendingWanted.keys ?? [:].keys)), Set([cidA, cidB]), "Stale wanted_revision ACK must leave A and B pending")
        XCTAssertTrue(host.releaseCalls.isEmpty, "Stale wanted_revision ACK must NOT evict A's cloud download")

        // Pass 3 (valid retry): Upload A (preview_512) returns a valid ACK bound to A whose rendition
        // reports the journal's canonical retained `.original` rendition on dedup; Upload B returns
        // a valid ACK bound to B. Both must release and evict cleanly.
        let canonicalDedupRendition = PhotoRenditionIdentity(renditionKind: .original, revision: "rev-canon-orig")
        transport.uploadResponder = { meta in
            if meta.assetID == cidA {
                return .ack(PhotoPixelReceiptAck(
                    collection: col,
                    candidateID: cidA,
                    wantedRevision: "w-a",
                    clientClass: .delivered,
                    receiptID: "rcpt-a-dedup",
                    rendition: canonicalDedupRendition
                ))
            }
            return .ack(PhotoPixelReceiptAck(
                collection: col,
                candidateID: cidB,
                wantedRevision: "w-b",
                clientClass: .delivered,
                receiptID: "rcpt-b"
            ))
        }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertTrue(host.persistedState?.pendingWanted.isEmpty ?? false, "Valid bound retry ACKs must settle both A and B")
        XCTAssertEqual(host.releaseCalls, ["a.jpg", "b.jpg"], "Cloud downloads must evict only after matching bound ACKs")
    }

    func testTurnOffTombstoneSurvivesRoutineQueuedRestartedFullScanAndResumesOnExplicitReenable() async throws {
        // Stateful journal tombstone model matching collections.rs (`folder_scan_start`, `folder_update_status`, `lease_folder_wanted`).
        final class TombstoneJournal: @unchecked Sendable {
            private let lock = NSLock()
            var tombstone = false
            var failNextBatch = false
            var dropNextScanStartReply = false
            var collectionActive = false

            func hTurnOff() {
                self.lock.withLock {
                    self.tombstone = true
                    self.collectionActive = false
                }
            }

            func isTurnedOff() -> Bool {
                self.lock.withLock { self.tombstone }
            }

            func scanStart(_ req: FolderPhotoScanStartRequest) -> FolderPhotoRouteOutcome<FolderPhotoScanStartResponse> {
                self.lock.withLock {
                    if !req.activate && self.tombstone {
                        return .rejected(statusCode: 400, reasonCode: "photo collection is turned off")
                    }
                    if req.activate {
                        self.tombstone = false
                    }
                    self.collectionActive = true
                    if self.dropNextScanStartReply {
                        self.dropNextScanStartReply = false
                        // Server accepted scan/start (cleared tombstone), but reply was lost on the wire!
                        return .transient
                    }
                    return .ok(FolderPhotoScanStartResponse(ok: true, collection: .folder(deviceCID: "cid-1", folderID: req.folderID)))
                }
            }

            func scanBatch(_ req: FolderPhotoScanBatchRequest) -> FolderPhotoRouteOutcome<FolderPhotoScanBatchResponse> {
                self.lock.withLock {
                    if self.tombstone {
                        return .rejected(statusCode: 400, reasonCode: "photo collection is turned off")
                    }
                    if self.failNextBatch {
                        self.failNextBatch = false
                        return .transient
                    }
                    return .ok(FolderPhotoScanBatchResponse(ok: true, accepted: req.candidates.count))
                }
            }

            func scanFinish(_ req: FolderPhotoScanFinishRequest) -> FolderPhotoRouteOutcome<FolderPhotoScanFinishResponse> {
                self.lock.withLock {
                    if self.tombstone {
                        return .rejected(statusCode: 400, reasonCode: "photo collection is turned off")
                    }
                    let st = PhotoCollectionStatus(
                        collection: .folder(deviceCID: "cid-1", folderID: req.folderID),
                        state: "on",
                        substate: "steady",
                        upgradeState: .sharedPhotoPathActive
                    )
                    return .ok(FolderPhotoScanFinishResponse(ok: true, selectionRevision: "s-1", status: st))
                }
            }

            func status(folderID: String) -> FolderPhotoRouteOutcome<FolderPhotoStatusResponse> {
                self.lock.withLock {
                    let st = PhotoCollectionStatus(
                        collection: .folder(deviceCID: "cid-1", folderID: folderID),
                        state: self.tombstone ? "off" : "on",
                        substate: self.tombstone ? "turned_off" : "steady",
                        upgradeState: .sharedPhotoPathActive
                    )
                    return .ok(FolderPhotoStatusResponse(ok: true, status: st))
                }
            }

            func wanted(folderID: String, cid: String) -> FolderPhotoRouteOutcome<FolderPhotoWantedResponse> {
                self.lock.withLock {
                    if self.tombstone {
                        return .rejected(statusCode: 400, reasonCode: "photo collection is turned off")
                    }
                    return .ok(FolderPhotoWantedResponse(
                        collection: .folder(deviceCID: "cid-1", folderID: folderID),
                        wanted: [
                            PhotoWantedContractItem(
                                candidateID: cid,
                                capturedAt: "2026-07-14T10:00:00Z",
                                reasonKind: "initial_range",
                                deliveryMode: "preview_512",
                                maxEdge: 512,
                                maxBytes: 262_144,
                                selectionRevision: "s-1",
                                wantedRevision: "w-resume-1",
                                canReportGone: true
                            ),
                        ]
                    ))
                }
            }
        }

        // 1. Brand-new folder setup uses `activate: false` (succeeds for new collections without ever
        //    clearing a tombstone). Even an interrupted batch retry sends `activate: false`.
        let ready = self.readyState()
        var initialState = ready.0
        let cid = ready.1
        initialState.prepareNewFolderSetup()
        initialState.scanCompleted = false
        initialState.items[cid]?.syncedRevision = nil
        initialState.items[cid]?.syncedRelPath = nil
        initialState.items[cid]?.syncedAvailability = nil
        XCTAssertEqual(initialState.pendingActivate, false, "New folder setup must not set pendingActivate")

        let policy = FolderPhotoLivePolicy(
            folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 1
        )
        let journal = TombstoneJournal()
        journal.failNextBatch = true
        let host = MockRunnerHost(policy: policy, state: initialState)
        let transport = MockRunnerTransport(folderID: "f-1", candidateID: cid)
        transport.scanStartResponder = { journal.scanStart($0) }
        transport.scanBatchResponder = { journal.scanBatch($0) }
        transport.scanFinishResponder = { journal.scanFinish($0) }
        transport.statusResponder = { journal.status(folderID: $0) }
        transport.wantedResponder = { fid, _ in journal.wanted(folderID: fid, cid: cid) }

        // Pass 1: New collection `scan/start` succeeds with `activate: false`, then `scan/batch` fails transiently.
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.scanStartRequests.map(\.activate), [false])
        XCTAssertEqual(host.persistedState?.pendingActivate, false)
        XCTAssertEqual(host.persistedState?.needsFullScan, true)
        XCTAssertEqual(transport.uploadCount, 0)

        // H clicks Sources -> Turn off BEFORE the interrupted full scan retries.
        journal.hTurnOff()

        // Pass 2 (queued retry of interrupted full scan): sends `activate: false`, leaves tombstone intact,
        // uploads 0 pixels, and refreshes status -> "off".
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(transport.scanStartRequests.map(\.activate), [false, false])
        XCTAssertTrue(journal.isTurnedOff(), "Queued full scan retry must leave H turn_off tombstone intact")
        XCTAssertEqual(host.persistedState?.lastStatus?.state, "off")
        XCTAssertEqual(transport.uploadCount, 0)
        XCTAssertEqual(transport.wantedFetchCount, 0)

        // Pass 3 (simulated app restart reloading persisted JSON + routine `handleScanRestart` / `restartSetup` / ordinary repoint):
        let reloadedData = try XCTUnwrap(host.persistedState).toJSONData()
        var restartedState = FolderPhotoSyncState.fromJSONData(reloadedData)
        XCTAssertEqual(restartedState.pendingActivate, false, "Persisted pendingActivate=false must survive restart")
        restartedState.handleScanRestart()
        XCTAssertEqual(restartedState.pendingActivate, false)
        restartedState.restartSetup()
        XCTAssertEqual(restartedState.pendingActivate, false)
        let restartedHost = MockRunnerHost(policy: policy, state: restartedState)
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: restartedHost, transport: transport)
        XCTAssertEqual(transport.scanStartRequests.map(\.activate), [false, false, false])
        XCTAssertTrue(journal.isTurnedOff(), "Restarted full scan must leave H turn_off tombstone intact")
        XCTAssertEqual(restartedHost.persistedState?.lastStatus?.state, "off")
        XCTAssertEqual(transport.uploadCount, 0)
        XCTAssertEqual(transport.wantedFetchCount, 0)

        // Pass 4 (CRITICAL RACE: start accepted + reply lost + H clicks Turn off + durable retry):
        // Explicit re-enable consumes & persists `pendingActivate = false` BEFORE sending `activate: true`.
        // Journal accepts `scan/start(activate: true)` and clears old tombstone, but the reply is LOST (`.transient`).
        // H then clicks Turn off again BEFORE retry -> retry MUST send `activate: false` and NOT resurrect the tombstone!
        var lostReplyReenable = try XCTUnwrap(restartedHost.persistedState)
        lostReplyReenable.requestExplicitReenable()
        lostReplyReenable.needsWalkBeforeFullScan = false
        restartedHost.persistedState = lostReplyReenable
        journal.dropNextScanStartReply = true

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: restartedHost, transport: transport)
        XCTAssertEqual(transport.scanStartRequests.last?.activate, true, "First attempt of explicit re-enable sends activate: true")
        XCTAssertEqual(restartedHost.persistedState?.pendingActivate, false, "pendingActivate MUST already be persisted false before send so lost-reply retry cannot resurrect")
        XCTAssertFalse(journal.isTurnedOff(), "Journal accepted the first scan/start before the reply was lost")

        // H turns off AGAIN before the client's durable retry runs (even across a restart from disk!).
        journal.hTurnOff()
        let startsBeforePass4Retry = transport.scanStartRequests.count
        let afterLostReplyData = try XCTUnwrap(restartedHost.persistedState).toJSONData()
        let afterLostReplyHost = MockRunnerHost(policy: policy, state: FolderPhotoSyncState.fromJSONData(afterLostReplyData))
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: afterLostReplyHost, transport: transport)
        XCTAssertEqual(transport.scanStartRequests.count, startsBeforePass4Retry, "Lost-reply retry seeing status=off must send 0 scan/start and never resurrect tombstone")
        XCTAssertTrue(journal.isTurnedOff(), "Lost-reply retry MUST NOT resurrect a tombstone created by H after start was accepted")
        XCTAssertEqual(afterLostReplyHost.persistedState?.lastStatus?.state, "off")
        XCTAssertEqual(transport.uploadCount, 0)
        XCTAssertEqual(transport.wantedFetchCount, 0)

        // Pass 5 (start accepted + reply lost + H does NOT turn off + retry):
        // Explicit re-enable sends `activate: true` -> journal clears tombstone -> reply lost -> retry sends
        // `activate: false` -> succeeds cleanly because tombstone is already gone, and resumes pixel delivery!
        var normalReenable = try XCTUnwrap(afterLostReplyHost.persistedState)
        normalReenable.requestExplicitReenable()
        normalReenable.needsWalkBeforeFullScan = false
        afterLostReplyHost.persistedState = normalReenable
        journal.dropNextScanStartReply = true
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: afterLostReplyHost, transport: transport)
        XCTAssertEqual(transport.scanStartRequests.last?.activate, true)
        XCTAssertEqual(afterLostReplyHost.persistedState?.pendingActivate, false)
        XCTAssertFalse(journal.isTurnedOff())

        // Retry after lost reply with H NOT turning off completes with `activate: false` and resumes delivery.
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: afterLostReplyHost, transport: transport)
        XCTAssertEqual(transport.scanStartRequests.last?.activate, false)
        XCTAssertFalse(journal.isTurnedOff())
        XCTAssertEqual(afterLostReplyHost.persistedState?.scanCompleted, true)
        XCTAssertEqual(transport.uploadCount, 1, "Explicit device re-enable must resume pixel delivery even after a lost scan/start reply")

        // Verify pre-0.2.9 persisted JSON without `pending_activate` (BOTH active and legacy incomplete scans)
        // NEVER sets `pendingActivate = true`.
        let legacyRescanJSON = Data("""
        {"schema":1,"scan_completed":true,"needs_full_scan":true,"items":{}}
        """.utf8)
        let legacyRescan = FolderPhotoSyncState.fromJSONData(legacyRescanJSON)
        XCTAssertEqual(legacyRescan.pendingActivate, false, "Pre-0.2.9 active folder rescan must default pendingActivate=false")

        let legacyIncompleteJSON = Data("""
        {"schema":1,"scan_completed":false,"needs_full_scan":true,"items":{}}
        """.utf8)
        let legacyIncomplete = FolderPhotoSyncState.fromJSONData(legacyIncompleteJSON)
        XCTAssertEqual(legacyIncomplete.pendingActivate, false, "Legacy incomplete scan must NOT set pendingActivate=true")
    }

    func testRetainedWantedLeaseNotPreparedOrSentWhenJournalFolderPausedThenResumes() async throws {
        let ready = self.readyState()
        let initialState = ready.0
        let cid = ready.1
        let col = PhotoCollectionRef.folder(deviceCID: "cid-1", folderID: "f-1")
        let lease = PhotoWantedContractItem(
            candidateID: cid,
            capturedAt: "2026-07-14T10:00:00Z",
            reasonKind: "initial_range",
            deliveryMode: "preview_512",
            maxEdge: 512,
            maxBytes: 262_144,
            selectionRevision: "s-1",
            wantedRevision: "w-pause-1",
            canReportGone: true
        )

        let policy = FolderPhotoLivePolicy(
            folderID: "f-1", displayName: "Photos", interpretation: .mixed, keepOriginals: false,
            facet: nil, isPaused: false, canSyncMetadata: true, canTransferPixels: true,
            allowRemoteCloudFetch: false, configGeneration: 1
        )
        let host = MockRunnerHost(policy: policy, state: initialState)
        let transport = MockRunnerTransport(folderID: "f-1", candidateID: cid)

        // Pass 1: /wanted leases item A, upload hits transient network failure -> lease is RETAINED in pendingWanted.
        transport.wantedResponder = { _, _ in
            .ok(FolderPhotoWantedResponse(collection: col, paused: false, wanted: [lease]))
        }
        transport.uploadResponder = { _ in .transient }
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(host.prepareCalls, 1)
        XCTAssertEqual(transport.uploadCount, 1)
        XCTAssertEqual(host.persistedState?.pendingWanted[cid]?.item.wantedRevision, "w-pause-1", "Transient upload must retain lease in pendingWanted")

        // Pass 2 (race: H pauses folder AFTER fetchStatus returns "on", so /wanted returns paused:true, wanted:[]):
        // Must NOT prepare, read, or send the retained lease, and MUST keep it in pendingWanted for resume!
        transport.statusResponder = { _ in
            .ok(FolderPhotoStatusResponse(
                ok: true,
                status: PhotoCollectionStatus(collection: col, state: "on", substate: "steady", upgradeState: .sharedPhotoPathActive)
            ))
        }
        transport.wantedResponder = { _, _ in
            .ok(FolderPhotoWantedResponse(collection: col, backpressured: false, paused: true, wanted: []))
        }
        transport.uploadResponder = { meta in
            .ack(PhotoPixelReceiptAck(collection: meta.collection, candidateID: meta.assetID, wantedRevision: meta.wantedRevision, clientClass: .delivered, receiptID: "rcpt-resumed"))
        }
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(host.prepareCalls, 1, "Folder pause on /wanted (paused:true, wanted:[]) must NOT prepare/read retained lease")
        XCTAssertEqual(transport.uploadCount, 1, "Folder pause on /wanted must NOT send retained lease")
        XCTAssertEqual(host.persistedState?.pendingWanted[cid]?.item.wantedRevision, "w-pause-1", "Retained lease must be kept for resume")

        // Pass 3 (steady paused: fetchStatus itself returns state:"paused"):
        // Still zero prepare/read/send, and retained lease stays preserved for resume.
        transport.statusResponder = { _ in
            .ok(FolderPhotoStatusResponse(
                ok: true,
                status: PhotoCollectionStatus(collection: col, state: "paused", substate: "paused", upgradeState: .sharedPhotoPathActive)
            ))
        }
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(host.prepareCalls, 1, "Journal status state=paused must NOT prepare/read retained lease")
        XCTAssertEqual(transport.uploadCount, 1, "Journal status state=paused must NOT send retained lease")
        XCTAssertEqual(host.persistedState?.pendingWanted[cid]?.item.wantedRevision, "w-pause-1")

        // Pass 4 (H resumes folder: status:"on", /wanted returns paused:false, wanted:[] — lease still retained locally):
        // Retained lease now prepares, uploads, and settles cleanly on bound ACK!
        transport.statusResponder = { _ in
            .ok(FolderPhotoStatusResponse(
                ok: true,
                status: PhotoCollectionStatus(collection: col, state: "on", substate: "steady", upgradeState: .sharedPhotoPathActive)
            ))
        }
        transport.wantedResponder = { _, _ in
            .ok(FolderPhotoWantedResponse(collection: col, backpressured: false, paused: false, wanted: []))
        }
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: transport)
        XCTAssertEqual(host.prepareCalls, 2, "Resumed folder must prepare retained lease")
        XCTAssertEqual(transport.uploadCount, 2, "Resumed folder must upload retained lease")
        XCTAssertTrue(host.persistedState?.pendingWanted.isEmpty ?? false, "Resumed retained lease must settle on bound ACK")
    }

    func testSetupFieldsSentAtMostOnceAcrossScanStartAndConfigure() async throws {
        // Case A: Default initial setup (no dirty flags) seeds displayName, interpretation, facet ONCE
        // in scan/start, omits keep_originals, emits ZERO configures, and omits all setup fields on repeat rescan.
        var stateA = FolderPhotoSyncState()
        stateA.prepareNewFolderSetup()
        let policyA = FolderPhotoLivePolicy(
            folderID: "f-setup-a", displayName: "Trips", interpretation: .personalPhotoCollection,
            keepOriginals: false, facet: "travel", isPaused: false,
            canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false, configGeneration: 1
        )
        let hostA = MockRunnerHost(policy: policyA, state: stateA)
        let transportA = MockRunnerTransport(folderID: "f-setup-a", candidateID: "c-1")
        transportA.wantedResponse = FolderPhotoWantedResponse(collection: .folder(deviceCID: "cid-1", folderID: "f-setup-a"), wanted: [])

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: hostA, transport: transportA)
        XCTAssertEqual(transportA.scanStartRequests.count, 1)
        XCTAssertEqual(transportA.configureRequests.count, 0)
        XCTAssertEqual(transportA.scanStartRequests[0].displayName, "Trips")
        XCTAssertEqual(transportA.scanStartRequests[0].interpretation, .personalPhotoCollection)
        XCTAssertNil(transportA.scanStartRequests[0].keepOriginals)
        XCTAssertEqual(transportA.scanStartRequests[0].facet, "travel")
        XCTAssertEqual(hostA.persistedState?.initialSetupSent, true)

        // Repeat rescan (e.g. scanOlderPhotoHistory or 409 scan_restart) omits ALL setup fields!
        var rescanA = try XCTUnwrap(hostA.persistedState)
        rescanA.handleScanRestart()
        hostA.persistedState = rescanA
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: hostA, transport: transportA)
        XCTAssertEqual(transportA.scanStartRequests.count, 2)
        XCTAssertNil(transportA.scanStartRequests[1].displayName)
        XCTAssertNil(transportA.scanStartRequests[1].interpretation)
        XCTAssertNil(transportA.scanStartRequests[1].keepOriginals)
        XCTAssertNil(transportA.scanStartRequests[1].facet, "Repeat rescan must NOT resend facet (which would overwrite H facet)")
        XCTAssertEqual(transportA.configureRequests.count, 0)

        // Case B: Nondefault initial choices set BEFORE first scan (`markPostSetup*Dirty()` is a no-op
        // while `!initialSetupSent`) travel strictly ONCE in initial `scan/start` with ZERO `configure`!
        var stateB = FolderPhotoSyncState()
        stateB.prepareNewFolderSetup()
        stateB.markPostSetupInterpretationDirty()
        stateB.markPostSetupKeepOriginalsDirty()
        stateB.markPostSetupFacetDirty()
        let policyB = FolderPhotoLivePolicy(
            folderID: "f-setup-b", displayName: "Archive", interpretation: .personalPhotoCollection,
            keepOriginals: true, facet: "family", isPaused: false,
            canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false, configGeneration: 2
        )
        let hostB = MockRunnerHost(policy: policyB, state: stateB)
        let transportB = MockRunnerTransport(folderID: "f-setup-b", candidateID: "c-2")
        transportB.wantedResponse = FolderPhotoWantedResponse(collection: .folder(deviceCID: "cid-1", folderID: "f-setup-b"), wanted: [])

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: hostB, transport: transportB)
        XCTAssertEqual(transportB.scanStartRequests.count, 1)
        XCTAssertEqual(transportB.configureRequests.count, 0, "Nondefault initial choices must travel on initial scan/start, not automatic configure")
        let sB = transportB.scanStartRequests[0]
        XCTAssertEqual(sB.displayName, "Archive")
        XCTAssertEqual(sB.interpretation, .personalPhotoCollection)
        XCTAssertEqual(sB.keepOriginals, true)
        XCTAssertEqual(sB.facet, "family")
    }

    func testNondefaultInitialOriginalsAndFacetLostScanStartNeverReplaysOn159RecoversOnNeverSetUpAndKeepsPostConfirmEdits() async throws {
        // Simulated 15.9-style journal where scan/start applies `keep_originals` and `facet`
        // unconditionally (proving client-side pre-send spend alone protects H even on 15.9!).
        final class FakeJournal159: @unchecked Sendable {
            private let lock = NSLock()
            var created = false
            var displayName = "Photos"
            var interpretation: FolderPhotoInterpretation? = nil
            var keepOriginals = false
            var facet: String? = nil
            var paused = false
            var chosenRange: String? = nil
            var dropNextScanStartReply = false
            var failNextScanStartOffline = false
            var failNextScanFinish = false

            func applyScanStart(_ req: FolderPhotoScanStartRequest) -> FolderPhotoRouteOutcome<FolderPhotoScanStartResponse> {
                self.lock.withLock {
                    if self.failNextScanStartOffline {
                        self.failNextScanStartOffline = false
                        return .transient
                    }
                    self.created = true
                    if let n = req.displayName { self.displayName = n }
                    if self.interpretation == nil, let i = req.interpretation { self.interpretation = i }
                    // 15.9 unconditional overwrites on scan/start if the client ever replays them!
                    if let ko = req.keepOriginals { self.keepOriginals = ko }
                    if let f = req.facet { self.facet = f }
                    if self.dropNextScanStartReply {
                        self.dropNextScanStartReply = false
                        return .transient
                    }
                    return .ok(FolderPhotoScanStartResponse(ok: true, collection: .folder(deviceCID: "cid-159", folderID: req.folderID)))
                }
            }

            func applyScanFinish(_ req: FolderPhotoScanFinishRequest) -> FolderPhotoRouteOutcome<FolderPhotoScanFinishResponse> {
                self.lock.withLock {
                    if self.failNextScanFinish {
                        self.failNextScanFinish = false
                        return .transient
                    }
                    return .ok(FolderPhotoScanFinishResponse(ok: true, selectionRevision: "s-1", status: self.unlockedStatus(folderID: req.folderID)))
                }
            }

            func applyConfigure(_ req: FolderPhotoConfigureRequest) -> FolderPhotoRouteOutcome<PhotoCollectionStatus> {
                self.lock.withLock {
                    if let ko = req.keepOriginals { self.keepOriginals = ko }
                    if let f = req.facet { self.facet = f }
                    if let i = req.interpretation { self.interpretation = i }
                    if let p = req.paused { self.paused = p }
                    if req.initialRange == .newOnly, self.chosenRange == nil { self.chosenRange = "none" }
                    return .ok(self.unlockedStatus(folderID: req.folderID))
                }
            }

            func hEdit(keepOriginals: Bool, facet: String?, interpretation: FolderPhotoInterpretation, paused: Bool, range: String) {
                self.lock.withLock {
                    self.keepOriginals = keepOriginals
                    self.facet = facet
                    self.interpretation = interpretation
                    self.paused = paused
                    self.chosenRange = range
                }
            }

            func status(folderID: String) -> PhotoCollectionStatus {
                self.lock.withLock { self.unlockedStatus(folderID: folderID) }
            }

            private func unlockedStatus(folderID: String) -> PhotoCollectionStatus {
                if !self.created {
                    return PhotoCollectionStatus(
                        collection: .folder(deviceCID: "cid-159", folderID: folderID),
                        state: "ready_to_set_up",
                        substate: "never_set_up",
                        interpretation: nil,
                        keepOriginals: false,
                        upgradeState: .legacyInlineOnly,
                        counts: PhotoCollectionCounts(),
                        historyEstimates: [:]
                    )
                }
                return PhotoCollectionStatus(
                    collection: .folder(deviceCID: "cid-159", folderID: folderID),
                    state: self.paused ? "paused" : "setting_up",
                    substate: self.paused ? "paused" : "scanning",
                    interpretation: self.interpretation,
                    keepOriginals: self.keepOriginals,
                    upgradeState: .sharedPhotoPathActive,
                    counts: PhotoCollectionCounts(),
                    historyEstimates: self.chosenRange.map { [$0: PhotoCollectionHistoryEstimate(covered: true)] } ?? [:]
                )
            }
        }

        // 1. Nondefault initial `keep_originals=true`, `facet="work"`, `interpretation=.personalPhotoCollection`:
        //    scan/start accepted by 15.9 journal, reply LOST -> H edits to `keep_originals=false`,
        //    `facet="family"`, `interpretation=.mixed`, `paused=true`, `range="30d"` -> client restarts
        //    from disk and retries -> ZERO replay of initial fields; automatic configure sends ONLY `initial_range:"none"`.
        let j1 = FakeJournal159()
        j1.dropNextScanStartReply = true
        var st1 = FolderPhotoSyncState()
        st1.optInExistingFolder(existing: [(relPath: "old.jpg", inode: FolderPhotoInode(device: 1, inode: 1))])
        st1.markPostSetupKeepOriginalsDirty()
        st1.markPostSetupFacetDirty()
        st1.markPostSetupInterpretationDirty()
        let pol1 = FolderPhotoLivePolicy(
            folderID: "f-nondef", displayName: "Studio", interpretation: .personalPhotoCollection,
            keepOriginals: true, facet: "work", isPaused: false,
            canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false, configGeneration: 1
        )
        let host1 = MockRunnerHost(policy: pol1, state: st1)
        let tr1 = MockRunnerTransport(folderID: "f-nondef", candidateID: "c-1")
        tr1.scanStartResponder = { j1.applyScanStart($0) }
        tr1.scanFinishResponder = { j1.applyScanFinish($0) }
        tr1.configureResponder = { j1.applyConfigure($0) }
        tr1.statusResponder = { .ok(FolderPhotoStatusResponse(ok: true, status: j1.status(folderID: $0))) }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host1, transport: tr1)
        XCTAssertEqual(tr1.scanStartRequests.count, 1)
        XCTAssertEqual(tr1.scanStartRequests[0].keepOriginals, true)
        XCTAssertEqual(tr1.scanStartRequests[0].facet, "work")
        XCTAssertEqual(tr1.scanStartRequests[0].interpretation, .personalPhotoCollection)
        XCTAssertEqual(host1.persistedState?.initialSetupSent, true, "Initial metadata must be durably spent before send")
        XCTAssertEqual(host1.persistedState?.initialSeedUnconfirmed, true)

        // H changes everything on the 15.9 journal before retry!
        j1.hEdit(keepOriginals: false, facet: "family", interpretation: .mixed, paused: true, range: "30d")

        // Simulated process restart reloading persisted JSON, then retry pass!
        let reloaded1 = FolderPhotoSyncState.fromJSONData(try XCTUnwrap(host1.persistedState).toJSONData())
        XCTAssertTrue(reloaded1.initialSetupSent)
        XCTAssertTrue(reloaded1.initialSeedUnconfirmed)
        let host1Retry = MockRunnerHost(policy: pol1, state: reloaded1)
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host1Retry, transport: tr1)

        XCTAssertEqual(tr1.scanStartRequests.count, 2)
        XCTAssertNil(tr1.scanStartRequests[1].keepOriginals, "Lost-reply retry must omit keep_originals even on 15.9")
        XCTAssertNil(tr1.scanStartRequests[1].facet, "Lost-reply retry must omit facet even on 15.9")
        XCTAssertNil(tr1.scanStartRequests[1].interpretation, "Lost-reply retry must omit interpretation")
        XCTAssertNil(tr1.scanStartRequests[1].displayName, "Lost-reply retry must omit display_name")
        XCTAssertEqual(tr1.configureRequests.count, 1)
        let autoCfg = tr1.configureRequests[0]
        XCTAssertEqual(autoCfg.initialRange, .newOnly)
        XCTAssertNil(autoCfg.keepOriginals)
        XCTAssertNil(autoCfg.facet)
        XCTAssertNil(autoCfg.interpretation)
        XCTAssertNil(autoCfg.paused)
        XCTAssertNil(autoCfg.displayName)
        // Newer Sources (H) settings survived 100% intact on 15.9!
        XCTAssertEqual(j1.keepOriginals, false)
        XCTAssertEqual(j1.facet, "family")
        XCTAssertEqual(j1.interpretation, .mixed)
        XCTAssertEqual(j1.paused, true)
        XCTAssertEqual(j1.chosenRange, "30d")
        XCTAssertEqual(host1Retry.persistedState?.initialSeedUnconfirmed, false)

        // 2. Offline initial scan/start (NEVER reached journal): status returns `never_set_up`,
        //    re-arms initial seed, and delivers nondefault `keep_originals=true`, `facet="work"`,
        //    `interpretation=.personalPhotoCollection` cleanly on recovery!
        let j2 = FakeJournal159()
        j2.failNextScanStartOffline = true
        var st2 = FolderPhotoSyncState()
        st2.prepareNewFolderSetup()
        let host2 = MockRunnerHost(policy: pol1, state: st2)
        let tr2 = MockRunnerTransport(folderID: "f-nondef", candidateID: "c-2")
        tr2.scanStartResponder = { j2.applyScanStart($0) }
        tr2.scanFinishResponder = { j2.applyScanFinish($0) }
        tr2.configureResponder = { j2.applyConfigure($0) }
        tr2.statusResponder = { .ok(FolderPhotoStatusResponse(ok: true, status: j2.status(folderID: $0))) }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host2, transport: tr2)
        XCTAssertFalse(j2.created, "Offline initial scan/start never reached journal")
        XCTAssertEqual(host2.persistedState?.initialSetupSent, true)
        XCTAssertEqual(host2.persistedState?.initialSeedUnconfirmed, true)

        let reloaded2 = FolderPhotoSyncState.fromJSONData(try XCTUnwrap(host2.persistedState).toJSONData())
        let host2Retry = MockRunnerHost(policy: pol1, state: reloaded2)
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host2Retry, transport: tr2)
        XCTAssertTrue(j2.created)
        XCTAssertEqual(j2.keepOriginals, true, "status=never_set_up recovery must re-seed initial keep_originals=true")
        XCTAssertEqual(j2.facet, "work", "status=never_set_up recovery must re-seed initial facet")
        XCTAssertEqual(j2.interpretation, .personalPhotoCollection)
        XCTAssertEqual(tr2.configureRequests.count, 0)
        XCTAssertEqual(host2Retry.persistedState?.initialSeedUnconfirmed, false)

        // 3. Post-confirm edit DURING interrupted setup (scan/start succeeded, scan/finish failed):
        //    owner toggles keep_originals=true and facet="travel" via `markPostSetup*Dirty()` ->
        //    because `initialSetupSent` is already true on disk, post-confirm edit is kept and sent
        //    as single-field configure once the interrupted scan finishes!
        let j3 = FakeJournal159()
        j3.failNextScanFinish = true
        var st3 = FolderPhotoSyncState()
        st3.prepareNewFolderSetup()
        let pol3Init = FolderPhotoLivePolicy(
            folderID: "f-interrupted", displayName: "Trips", interpretation: .mixed,
            keepOriginals: false, facet: nil, isPaused: false,
            canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false, configGeneration: 1
        )
        let host3 = MockRunnerHost(policy: pol3Init, state: st3)
        let tr3 = MockRunnerTransport(folderID: "f-interrupted", candidateID: "c-3")
        tr3.scanStartResponder = { j3.applyScanStart($0) }
        tr3.scanFinishResponder = { j3.applyScanFinish($0) }
        tr3.configureResponder = { j3.applyConfigure($0) }
        tr3.statusResponder = { .ok(FolderPhotoStatusResponse(ok: true, status: j3.status(folderID: $0))) }

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host3, transport: tr3)
        XCTAssertEqual(host3.persistedState?.scanCompleted, false)
        XCTAssertEqual(host3.persistedState?.initialSetupSent, true)

        // Owner edits keep_originals=true and facet="travel" while setup is interrupted!
        var midSetupState = try XCTUnwrap(host3.persistedState)
        midSetupState.markPostSetupKeepOriginalsDirty()
        midSetupState.markPostSetupFacetDirty()
        host3.persistedState = midSetupState
        host3.policy = FolderPhotoLivePolicy(
            folderID: "f-interrupted", displayName: "Trips", interpretation: .mixed,
            keepOriginals: true, facet: "travel", isPaused: false,
            canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false, configGeneration: 2
        )

        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host3, transport: tr3)
        XCTAssertEqual(host3.persistedState?.scanCompleted, true)
        XCTAssertEqual(tr3.configureRequests.count, 1)
        XCTAssertEqual(tr3.configureRequests[0].keepOriginals, true)
        XCTAssertEqual(tr3.configureRequests[0].facet, "travel")
        XCTAssertNil(tr3.configureRequests[0].interpretation)
        XCTAssertNil(tr3.configureRequests[0].paused)
        XCTAssertEqual(j3.keepOriginals, true)
        XCTAssertEqual(j3.facet, "travel")

        // 4. Fail-closed pre-send save failure for initial seed sends ZERO scan/start!
        var st4 = FolderPhotoSyncState()
        st4.prepareNewFolderSetup()
        let host4 = MockRunnerHost(policy: pol1, state: st4)
        host4.failCommits = true
        let tr4 = MockRunnerTransport(folderID: "f-fail", candidateID: "c-4")
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host4, transport: tr4)
        XCTAssertEqual(tr4.scanStartRequests.count, 0, "Failed durable pre-send spend must send 0 scan/start")
        XCTAssertEqual(host4.persistedState?.initialSetupSent, false)
    }

    func testNamedToNoneFacetClearEmitsExplicitNullWhileUnchangedFacetOmitsKey() async throws {
        // Presence-aware journal stub: omits facet -> preserve; facet: null -> clear; facet: "x" -> set.
        final class PresenceAwareFacetJournal: @unchecked Sendable {
            private let lock = NSLock()
            var facet: String? = "work"
            var rawConfigureBodies: [[String: Any]] = []

            func applyConfigure(_ req: FolderPhotoConfigureRequest) -> FolderPhotoRouteOutcome<PhotoCollectionStatus> {
                self.lock.withLock {
                    if let body = try? FolderPhotoWire.configureRequest(req).body,
                       let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                    {
                        self.rawConfigureBodies.append(obj)
                        if let raw = obj["facet"] {
                            if raw is NSNull {
                                self.facet = nil
                            } else if let str = raw as? String {
                                self.facet = str
                            }
                        }
                    }
                    return .ok(PhotoCollectionStatus(
                        collection: .folder(deviceCID: "cid-1", folderID: req.folderID),
                        state: "on",
                        substate: "steady",
                        upgradeState: .sharedPhotoPathActive,
                        counts: PhotoCollectionCounts()
                    ))
                }
            }
        }

        let journal = PresenceAwareFacetJournal()
        var st = FolderPhotoSyncState()
        st.prepareNewFolderSetup()
        let polInit = FolderPhotoLivePolicy(
            folderID: "f-facet", displayName: "Work", interpretation: .mixed,
            keepOriginals: false, facet: "work", isPaused: false,
            canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false, configGeneration: 1
        )
        let host = MockRunnerHost(policy: polInit, state: st)
        let tr = MockRunnerTransport(folderID: "f-facet", candidateID: "c-1")
        tr.configureResponder = { journal.applyConfigure($0) }

        // Initial setup completes with facet "work" on scan/start (0 configures).
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: tr)
        XCTAssertEqual(tr.configureRequests.count, 0)
        XCTAssertEqual(journal.facet, "work")

        // 1. Unrelated single-field edit (keep_originals=true) with unchanged facet MUST omit `"facet"` key -> journal keeps "work".
        var afterInit = try XCTUnwrap(host.persistedState)
        afterInit.markPostSetupKeepOriginalsDirty()
        host.persistedState = afterInit
        host.policy = FolderPhotoLivePolicy(
            folderID: "f-facet", displayName: "Work", interpretation: .mixed,
            keepOriginals: true, facet: "work", isPaused: false,
            canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false, configGeneration: 2
        )
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: tr)
        XCTAssertEqual(journal.rawConfigureBodies.count, 1)
        XCTAssertNil(journal.rawConfigureBodies[0]["facet"], "Unchanged facet must omit `facet` key")
        XCTAssertEqual(journal.facet, "work")

        // 2. Deliberate named->none facet clear (`work -> nil`) marks `facetDirty`, emits explicit `"facet": null` (NSNull) -> clears journal facet!
        var beforeClear = try XCTUnwrap(host.persistedState)
        beforeClear.markPostSetupFacetDirty()
        host.persistedState = beforeClear
        host.policy = FolderPhotoLivePolicy(
            folderID: "f-facet", displayName: "Work", interpretation: .mixed,
            keepOriginals: true, facet: nil, isPaused: false,
            canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false, configGeneration: 3
        )
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: tr)
        XCTAssertEqual(journal.rawConfigureBodies.count, 2)
        XCTAssertTrue(journal.rawConfigureBodies[1]["facet"] is NSNull, "Deliberate work->none clear must emit JSON null (NSNull)")
        XCTAssertNil(journal.rawConfigureBodies[1]["keep_originals"])
        XCTAssertNil(journal.rawConfigureBodies[1]["interpretation"])
        XCTAssertNil(journal.rawConfigureBodies[1]["paused"])
        XCTAssertNil(journal.facet, "Presence-aware journal must clear facet to nil on explicit null")
        XCTAssertEqual(host.persistedState?.facetDirty, false)

        // 3. Subsequent unrelated edit (keep_originals=false) while facet stays nil MUST omit `"facet"` (not resend null).
        var afterClear = try XCTUnwrap(host.persistedState)
        afterClear.markPostSetupKeepOriginalsDirty()
        host.persistedState = afterClear
        host.policy = FolderPhotoLivePolicy(
            folderID: "f-facet", displayName: "Work", interpretation: .mixed,
            keepOriginals: false, facet: nil, isPaused: false,
            canSyncMetadata: true, canTransferPixels: true, allowRemoteCloudFetch: false, configGeneration: 4
        )
        await FolderPhotoSyncRunner.runPass(deviceName: "Mac", deviceKind: "mac", host: host, transport: tr)
        XCTAssertEqual(journal.rawConfigureBodies.count, 3)
        XCTAssertNil(journal.rawConfigureBodies[2]["facet"], "Unchanged nil facet must omit `facet` key, never resend null")
    }
}
