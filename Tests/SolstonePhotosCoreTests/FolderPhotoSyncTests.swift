// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstonePhotosCore
import XCTest

private final class MockFolderPhotoEdge: FolderPhotoEdge, @unchecked Sendable {
    let counters = FolderPhotoIOCounters()
    var stats: [String: FolderPhotoFileStat] = [:]
    var secondStats: [String: FolderPhotoFileStat] = [:]
    var statCalls: [String: Int] = [:]
    var metadataResults: [String: FolderPhotoEdgeMetadataResult] = [:]
    var previewPayloads: [String: Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure>] = [:]
    var originalPayloads: [String: Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure>] = [:]

    func statPhoto(relativePath: String) -> FolderPhotoFileStat {
        let count = (self.statCalls[relativePath] ?? 0) + 1
        self.statCalls[relativePath] = count
        if count >= 2, let second = self.secondStats[relativePath] {
            return second
        }
        return self.stats[relativePath] ?? .missing
    }

    func inspectMetadata(
        relativePath: String,
        sidecarPath: String?,
        sidecarState: PhotoSidecarPairingState,
        allowRemote: Bool
    ) -> FolderPhotoEdgeMetadataResult {
        _ = sidecarPath; _ = sidecarState; _ = allowRemote
        let res = self.metadataResults[relativePath] ?? .notSupportedStill
        if case .extracted(let meta) = res {
            self.counters.recordHeaderRead(bytes: meta.headerBytesRead)
        }
        return res
    }

    func preparePreview512(
        relativePath: String,
        maxEdge: Int,
        maxBytes: UInt64,
        allowRemote: Bool
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        _ = maxEdge; _ = maxBytes; _ = allowRemote
        self.counters.recordFullRead()
        self.counters.recordPreviewPreparation()
        return self.previewPayloads[relativePath] ?? .failure(.decodeFailed)
    }

    func readOriginalForUpload(
        relativePath: String,
        maxBytes: UInt64,
        allowRemote: Bool
    ) -> Result<FolderPhotoPreparedPayload, FolderPhotoPrepareFailure> {
        _ = maxBytes; _ = allowRemote
        self.counters.recordFullRead()
        self.counters.recordOriginalHash()
        self.counters.recordOriginalPreparation()
        return self.originalPayloads[relativePath] ?? .failure(.unavailable)
    }
}

final class FolderPhotoSyncTests: XCTestCase {
    private let folderRef = PhotoCollectionRef.folder(deviceCID: "cid-mac-secret", folderID: "photos-1")
    private let shaA = String(repeating: "a", count: 64)
    private let shaB = String(repeating: "b", count: 64)

    private func makeStatus(state: String = "on", substate: String? = "steady") -> PhotoCollectionStatus {
        PhotoCollectionStatus(
            collection: self.folderRef,
            displayName: "Photos",
            state: state,
            substate: substate,
            upgradeState: .sharedPhotoPathActive
        )
    }

    private func makeExtracted(date: String = "2026-07-01T12:00:00Z") -> ExtractedFolderPhotoMetadata {
        ExtractedFolderPhotoMetadata(
            format: .jpeg,
            width: 4000,
            height: 3000,
            captureTime: .exactInstant(instant: date, recordedOffsetSeconds: 0, precision: .second, provenance: .embeddedExif),
            headerBytesRead: 512
        )
    }

    private func makeWanted(
        candidateID: String,
        relPath: String,
        mode: PhotoDeliveryMode = .preview512,
        wrev: String = "wrev-1"
    ) -> PhotoWantedContractItem {
        PhotoWantedContractItem(
            candidateID: candidateID,
            submitterLocalID: candidateID,
            relativePath: relPath,
            capturedAt: "2026-07-01T12:00:00Z",
            reasonKind: "keep",
            deliveryMode: mode.rawValue,
            maxEdge: mode == .preview512 ? 512 : nil,
            maxBytes: mode == .preview512 ? PhotoCollectionContract.preview512MaxBytes : PhotoCollectionContract.originalMaxBytes,
            selectionRevision: "srev-1",
            wantedRevision: wrev,
            canReportGone: true
        )
    }

    func testZeroPreSelectionFullReadsPostRestartHydrationAndUnchangedRename() throws {
        let edge = MockFolderPhotoEdge()
        let ino = FolderPhotoInode(device: 1, inode: 101)
        let walked = [FolderPhotoWalkedFile(relativePath: "trip/IMG_1.JPG", inode: ino, sizeBytes: 4_000_000, mtimeMs: 1_700_000_000_000)]
        edge.metadataResults["trip/IMG_1.JPG"] = .extracted(self.makeExtracted())
        edge.stats["trip/IMG_1.JPG"] = .present(inode: ino, sizeBytes: 4_000_000, mtimeMs: 1_700_000_000_000, resident: true, isPlaceholder: false)
        edge.previewPayloads["trip/IMG_1.JPG"] = .success(FolderPhotoPreparedPayload(bytes: Data([0xFF, 0xD8, 0xFF, 0xD9]), originalSHA256: self.shaA))

        var state = FolderPhotoSyncState()
        state.prepareNewFolderSetup()
        let probes = state.planMetadataProbes(allWalkedFiles: walked, photoFiles: walked, allowRemote: false)
        XCTAssertEqual(probes.count, 1)
        let probeResults = probes.map {
            FolderPhotoMetadataProbeResult(
                relativePath: $0.relativePath,
                outcome: edge.inspectMetadata(relativePath: $0.relativePath, sidecarPath: $0.sidecarPath, sidecarState: $0.sidecarState, allowRemote: false)
            )
        }
        state.applyWalkAndProbes(allWalkedFiles: walked, photoFiles: walked, probeResults: probeResults, completeListing: true)

        // Zero full reads, zero hashes, zero preparations prior to selection.
        let snapBefore = edge.counters.snapshot()
        XCTAssertEqual(snapBefore.headerReads, 1)
        XCTAssertEqual(snapBefore.fullReads, 0)
        XCTAssertEqual(snapBefore.originalHashes, 0)
        XCTAssertEqual(snapBefore.previewPreparations, 0)

        let full = try XCTUnwrap(state.buildFullScan(
            folderID: "photos-1", scanID: "scan-1", displayName: "Photos", deviceName: "Mac",
            deviceKind: "mac", interpretation: .mixed, keepOriginals: false, facet: nil
        ))
        XCTAssertEqual(full.start.totalItems, 1)
        state.markFullScanFinished(sentRevisions: full.sentRevisions, status: self.makeStatus())

        let cid = try XCTUnwrap(state.items.keys.first)
        state.applyWantedResponse(FolderPhotoWantedResponse(
            collection: self.folderRef,
            wanted: [self.makeWanted(candidateID: cid, relPath: "trip/IMG_1.JPG")]
        ))

        // Persist and reload across restart: zero device_cid in JSON, runtimeCollection == nil.
        let savedData = try state.toJSONData()
        let savedString = String(decoding: savedData, as: UTF8.self)
        XCTAssertFalse(savedString.contains("cid-mac-secret"))
        let savedKeys = Set((try XCTUnwrap(JSONSerialization.jsonObject(with: savedData) as? [String: Any])).keys)
        XCTAssertFalse(savedKeys.contains("runtimeCollection"))
        XCTAssertFalse(savedKeys.contains("runtime_collection"))
        XCTAssertFalse(savedKeys.contains("lastStatus"))
        XCTAssertFalse(savedKeys.contains("last_status"))
        XCTAssertFalse(savedKeys.contains("retryAfterMs"))
        XCTAssertFalse(savedKeys.contains("lastReportedAccess"))

        var reloaded = FolderPhotoSyncState.fromJSONData(savedData)
        XCTAssertNil(reloaded.runtimeCollection)
        XCTAssertEqual(reloaded.prepareWantedUpload(candidateID: cid, edge: edge, allowRemote: false), .needsCollectionHydration)
        XCTAssertEqual(edge.counters.snapshot().fullReads, 0)

        // Hydrate collection + unchanged rename incurs 0 header reads and still delivers cleanly.
        reloaded.hydrateCollection(self.folderRef)
        let renamedWalk = [FolderPhotoWalkedFile(relativePath: "trip/IMG_1_RENAMED.JPG", inode: ino, sizeBytes: 4_000_000, mtimeMs: 1_700_000_000_000)]
        let renameProbes = reloaded.planMetadataProbes(allWalkedFiles: renamedWalk, photoFiles: renamedWalk, allowRemote: false)
        XCTAssertTrue(renameProbes.isEmpty, "Unchanged rename must incur 0 header reads")
        reloaded.applyWalkAndProbes(allWalkedFiles: renamedWalk, photoFiles: renamedWalk, probeResults: [], completeListing: true)
        edge.stats["trip/IMG_1_RENAMED.JPG"] = .present(inode: ino, sizeBytes: 4_000_000, mtimeMs: 1_700_000_000_000, resident: true, isPlaceholder: false)
        edge.previewPayloads["trip/IMG_1_RENAMED.JPG"] = .success(FolderPhotoPreparedPayload(bytes: Data([0xFF, 0xD8, 0xFF, 0xD9]), originalSHA256: self.shaA))

        let prepared = reloaded.prepareWantedUpload(candidateID: cid, edge: edge, allowRemote: false)
        guard case .upload(let filename, _, let meta, _, let relPath, _, _, _) = prepared else {
            return XCTFail("Expected .upload after hydration + rename, got \(prepared)")
        }
        XCTAssertEqual(filename, "library_photo.jpg")
        XCTAssertEqual(relPath, "trip/IMG_1_RENAMED.JPG")
        XCTAssertEqual(meta.senderOriginalSHA256, self.shaA)

        // MetadataAck NEVER clears pendingWanted; mismatched/hold PixelReceiptAck keeps lease; matching delivered clears it.
        let metaAck = PhotoMetadataAck(
            collection: self.folderRef, eventsAccepted: 1, pendingPixelsRemaining: 1,
            segment: PhotoSegmentCoordinate(day: "20261208", stream: "folder", segment: "120000_300")
        )
        try reloaded.applyMetadataAck(metaAck)
        XCTAssertNotNil(reloaded.pendingWanted[cid])

        XCTAssertFalse(reloaded.applyPixelReceiptAck(PhotoPixelReceiptAck(
            collection: self.folderRef, candidateID: cid, wantedRevision: "wrev-1", clientClass: .hold
        )))
        XCTAssertFalse(reloaded.applyPixelReceiptAck(PhotoPixelReceiptAck(
            collection: self.folderRef, candidateID: cid, wantedRevision: "wrev-wrong", clientClass: .delivered
        )))
        XCTAssertNotNil(reloaded.pendingWanted[cid])

        XCTAssertTrue(reloaded.applyPixelReceiptAck(PhotoPixelReceiptAck(
            collection: self.folderRef, candidateID: cid, wantedRevision: "wrev-1", clientClass: .delivered
        )))
        XCTAssertNil(reloaded.pendingWanted[cid])
    }

    func testSameLengthEditStaleLeaseTOCTOUSidecarOnlyAndSavedMissingSyncedRevision() throws {
        let edge = MockFolderPhotoEdge()
        let ino = FolderPhotoInode(device: 1, inode: 202)
        let walked1 = [FolderPhotoWalkedFile(relativePath: "a.jpg", inode: ino, sizeBytes: 2048, mtimeMs: 1000)]
        edge.metadataResults["a.jpg"] = .extracted(self.makeExtracted())
        edge.stats["a.jpg"] = .present(inode: ino, sizeBytes: 2048, mtimeMs: 1000, resident: true, isPlaceholder: false)

        var state = FolderPhotoSyncState()
        state.prepareNewFolderSetup()
        let p1 = state.planMetadataProbes(allWalkedFiles: walked1, photoFiles: walked1, allowRemote: false)
        state.applyWalkAndProbes(allWalkedFiles: walked1, photoFiles: walked1, probeResults: p1.map {
            .init(relativePath: $0.relativePath, outcome: edge.inspectMetadata(relativePath: $0.relativePath, sidecarPath: nil, sidecarState: .none, allowRemote: false))
        }, completeListing: true)
        let full = try XCTUnwrap(state.buildFullScan(
            folderID: "photos-1", scanID: "s1", displayName: "Photos", deviceName: "Mac",
            deviceKind: "mac", interpretation: .personalPhotoCollection, keepOriginals: true, facet: nil
        ))
        state.markFullScanFinished(sentRevisions: full.sentRevisions, status: self.makeStatus())
        let cid = try XCTUnwrap(state.items.keys.first)

        // Lease issued for mtime=1000; file receives same-length edit (size=2048, mtime=2000) before upload!
        for mode in [PhotoDeliveryMode.preview512, PhotoDeliveryMode.original] {
            state.applyWantedResponse(FolderPhotoWantedResponse(
                collection: self.folderRef,
                wanted: [self.makeWanted(candidateID: cid, relPath: "a.jpg", mode: mode, wrev: "wrev-stale")]
            ))
            edge.stats["a.jpg"] = .present(inode: ino, sizeBytes: 2048, mtimeMs: 2000, resident: true, isPlaceholder: false)
            let outcome = state.prepareWantedUpload(candidateID: cid, edge: edge, allowRemote: false)
            guard case .nonCopy(let report) = outcome else {
                return XCTFail("Expected revision_changed non-copy for mode \(mode), got \(outcome)")
            }
            XCTAssertEqual(report.status, .revisionChanged)
            XCTAssertEqual(edge.counters.snapshot().fullReads, 0, "Stale lease must incur 0 full reads")
            XCTAssertEqual(edge.counters.snapshot().originalHashes, 0)
            XCTAssertTrue(state.releaseWantedAfterNonCopy(candidateID: cid, wantedRevision: "wrev-stale"))
            // Restore synced revision for second loop iteration.
            state.items[cid]?.reprobeRequired = false
            state.items[cid]?.syncedRevision = FolderPhotoSyncState.makeRevision(sizeBytes: 2048, mtimeMs: 1000, sidecarSig: nil)
        }

        // Retained lease A after newer metadata B is acknowledged must also reject with 0 reads.
        state.applyWantedResponse(FolderPhotoWantedResponse(
            collection: self.folderRef,
            wanted: [self.makeWanted(candidateID: cid, relPath: "a.jpg", mode: .preview512, wrev: "wrev-old")]
        ))
        let walked2 = [FolderPhotoWalkedFile(relativePath: "a.jpg", inode: ino, sizeBytes: 2048, mtimeMs: 2000)]
        let p2 = state.planMetadataProbes(allWalkedFiles: walked2, photoFiles: walked2, allowRemote: false)
        state.applyWalkAndProbes(allWalkedFiles: walked2, photoFiles: walked2, probeResults: p2.map {
            .init(relativePath: $0.relativePath, outcome: edge.inspectMetadata(relativePath: $0.relativePath, sidecarPath: nil, sidecarState: .none, allowRemote: false))
        }, completeListing: true)
        let changes = state.buildChanges(folderID: "photos-1", completeListing: true)
        XCTAssertEqual(changes.count, 1)
        state.markChangesApplied(sentRevisions: changes[0].sentRevisions, sentRemovedIDs: [], status: self.makeStatus())
        if case .nonCopy(let report) = state.prepareWantedUpload(candidateID: cid, edge: edge, allowRemote: false) {
            XCTAssertEqual(report.status, .revisionChanged)
            XCTAssertEqual(edge.counters.snapshot().fullReads, 0)
        } else {
            XCTFail("Retained lease A after newer metadata B acked must fail closed")
        }

        // Saved pending lease whose item has syncedRevision == nil clears boundRevision on load.
        var badSaved = state
        badSaved.items[cid]?.syncedRevision = nil
        badSaved.pendingWanted[cid] = FolderPhotoPendingWantedLease(
            item: self.makeWanted(candidateID: cid, relPath: "a.jpg", wrev: "wrev-saved"),
            boundRevision: FolderPhotoSyncState.makeRevision(sizeBytes: 2048, mtimeMs: 2000, sidecarSig: nil)
        )
        var loadedBad = FolderPhotoSyncState.fromJSONData(try badSaved.toJSONData())
        XCTAssertNil(loadedBad.pendingWanted[cid]?.boundRevision)
        loadedBad.hydrateCollection(self.folderRef)
        if case .nonCopy(let report) = loadedBad.prepareWantedUpload(candidateID: cid, edge: edge, allowRemote: false) {
            XCTAssertEqual(report.status, .revisionChanged)
        } else {
            XCTFail("Reloaded lease with nil syncedRevision must fail closed")
        }

        // TOCTOU mid-read stat mutation aborts upload and returns revision_changed.
        state.items[cid]?.reprobeRequired = false
        state.items[cid]?.syncedRevision = FolderPhotoSyncState.makeRevision(sizeBytes: 2048, mtimeMs: 2000, sidecarSig: nil)
        state.applyWantedResponse(FolderPhotoWantedResponse(
            collection: self.folderRef,
            wanted: [self.makeWanted(candidateID: cid, relPath: "a.jpg", mode: .original, wrev: "wrev-toctou")]
        ))
        edge.statCalls["a.jpg"] = 0
        edge.stats["a.jpg"] = .present(inode: ino, sizeBytes: 2048, mtimeMs: 2000, resident: true, isPlaceholder: false)
        edge.secondStats["a.jpg"] = .present(inode: ino, sizeBytes: 2048, mtimeMs: 3000, resident: true, isPlaceholder: false)
        edge.originalPayloads["a.jpg"] = .success(FolderPhotoPreparedPayload(bytes: Data(repeating: 1, count: 2048), originalSHA256: self.shaB))
        if case .nonCopy(let report) = state.prepareWantedUpload(candidateID: cid, edge: edge, allowRemote: false) {
            XCTAssertEqual(report.status, .revisionChanged)
        } else {
            XCTFail("TOCTOU mid-read edit must abort upload")
        }

        // Sidecar-only edit (post-sync) keeps edited == false so original uploads stay rendition_kind == .original.
        var sidecarState = FolderPhotoSyncState()
        sidecarState.prepareNewFolderSetup()
        let sidecarEdge = MockFolderPhotoEdge()
        sidecarEdge.metadataResults["b.jpg"] = .extracted(self.makeExtracted())
        let wInitial = [FolderPhotoWalkedFile(relativePath: "b.jpg", inode: ino, sizeBytes: 1000, mtimeMs: 500)]
        sidecarState.applyWalkAndProbes(allWalkedFiles: wInitial, photoFiles: wInitial, probeResults: [.init(relativePath: "b.jpg", outcome: .extracted(self.makeExtracted()))], completeListing: true)
        let scFull = try XCTUnwrap(sidecarState.buildFullScan(
            folderID: "photos-1", scanID: "s-sc", displayName: "Photos", deviceName: "Mac",
            deviceKind: "mac", interpretation: .mixed, keepOriginals: true, facet: nil
        ))
        sidecarState.markFullScanFinished(sentRevisions: scFull.sentRevisions, status: self.makeStatus())
        let wWithSidecar = [
            FolderPhotoWalkedFile(relativePath: "b.jpg", inode: ino, sizeBytes: 1000, mtimeMs: 500),
            FolderPhotoWalkedFile(relativePath: "b.xmp", inode: FolderPhotoInode(device: 1, inode: 203), sizeBytes: 120, mtimeMs: 900),
        ]
        let scProbes = sidecarState.planMetadataProbes(allWalkedFiles: wWithSidecar, photoFiles: [wWithSidecar[0]], allowRemote: false)
        XCTAssertEqual(scProbes.count, 1)
        sidecarState.applyWalkAndProbes(allWalkedFiles: wWithSidecar, photoFiles: [wWithSidecar[0]], probeResults: [.init(relativePath: "b.jpg", outcome: .extracted(self.makeExtracted()))], completeListing: true)
        let bCID = try XCTUnwrap(sidecarState.items.keys.first)
        XCTAssertFalse(try XCTUnwrap(sidecarState.items[bCID]?.edited), "Sidecar-only edit must keep edited == false")
    }

    func testScanOlderPhotoHistoryPreBootstrapAndWalkGatePreventScanChangesLeak() throws {
        let edge = MockFolderPhotoEdge()
        let oldIno = FolderPhotoInode(device: 1, inode: 10)
        let newIno = FolderPhotoInode(device: 1, inode: 20)
        edge.metadataResults["old.jpg"] = .extracted(self.makeExtracted(date: "2025-01-10T10:00:00Z"))
        edge.metadataResults["old_renamed.jpg"] = .extracted(self.makeExtracted(date: "2025-01-10T10:00:00Z"))
        edge.metadataResults["new.jpg"] = .extracted(self.makeExtracted(date: "2026-12-08T10:00:00Z"))

        // Race 1: Existing folder opts in without history -> pre-existing file renamed by inode stays excluded ->
        // post-opt-in arrival appears BEFORE bootstrap completes -> owner calls scanOlderPhotoHistory() BEFORE bootstrap completes!
        var state = FolderPhotoSyncState()
        state.optInExistingFolder(existing: [(relPath: "old.jpg", inode: oldIno)])
        XCTAssertTrue(state.hasHeldOutPhotoHistory)

        let walkWithRenameAndNew = [
            FolderPhotoWalkedFile(relativePath: "old_renamed.jpg", inode: oldIno, sizeBytes: 1000, mtimeMs: 100),
            FolderPhotoWalkedFile(relativePath: "new.jpg", inode: newIno, sizeBytes: 2000, mtimeMs: 200),
        ]
        let probes1 = state.planMetadataProbes(allWalkedFiles: walkWithRenameAndNew, photoFiles: walkWithRenameAndNew, allowRemote: false)
        XCTAssertEqual(probes1.map(\.relativePath), ["new.jpg"], "Renamed pre-opt-in file must stay excluded")
        state.applyWalkAndProbes(allWalkedFiles: walkWithRenameAndNew, photoFiles: walkWithRenameAndNew, probeResults: [
            .init(relativePath: "new.jpg", outcome: .extracted(self.makeExtracted(date: "2026-12-08T10:00:00Z")))
        ], completeListing: true)
        XCTAssertEqual(state.items.count, 1)
        XCTAssertTrue(state.items.values.first?.deferredPostOptIn == true)

        // Now trigger scanOlderPhotoHistory BEFORE 0-item bootstrap finishes:
        // Interrupted/pending scan MUST NOT report olderPhotoHistoryScanned == true until completed!
        state.scanOlderPhotoHistory()
        XCTAssertFalse(state.hasHeldOutPhotoHistory)
        XCTAssertFalse(state.bootstrapZeroScanPending)
        XCTAssertTrue(state.olderPhotoHistoryScanRequested)
        XCTAssertFalse(state.olderPhotoHistoryScanned, "Pending/interrupted older-history scan must not report completion")
        XCTAssertEqual(state.pendingInitialRange, PhotoRangeSpec.newOnly, "Must preserve pendingInitialRange=.newOnly when !scanCompleted")
        XCTAssertNil(state.pendingRange, "Automatic future-only default must never set explicit pendingRange")
        XCTAssertTrue(state.needsWalkBeforeFullScan)
        XCTAssertFalse(state.canRunFullScan, "Must NOT run buildFullScan before a complete walk populates old photos")
        XCTAssertTrue(state.buildChanges(folderID: "photos-1", completeListing: true).isEmpty, "Must emit 0 scan/changes while walk-gated")

        let uncoveredStatus = PhotoCollectionStatus(
            collection: self.folderRef,
            state: "on",
            substate: "steady",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(scannedTotal: 1, selected: 0, inJournal: 0, available: 1),
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: true),
                "all": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 1, photos: 1),
            ]
        )
        let pendingPolicy = FolderPhotoControlsPolicy(
            folderID: "photos-1",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: state.hasHeldOutPhotoHistory,
            olderPhotoHistoryScanned: state.olderPhotoHistoryScanned,
            photoStatus: FolderPhotoStatusSummary(status: uncoveredStatus)
        )
        XCTAssertFalse(pendingPolicy.showsOlderPhotosScannedPrompt, "Interrupted/pending scan must not show scanned prompt")

        // Race 2: Incomplete walk MUST NOT clear needsWalkBeforeFullScan or report completion!
        state.applyWalkAndProbes(allWalkedFiles: walkWithRenameAndNew, photoFiles: walkWithRenameAndNew, probeResults: [], completeListing: false)
        XCTAssertTrue(state.needsWalkBeforeFullScan)
        XCTAssertFalse(state.canRunFullScan)
        XCTAssertFalse(state.olderPhotoHistoryScanned)

        // Complete walk probes old_renamed.jpg and clears needsWalkBeforeFullScan (still not scanned until full scan finishes!):
        let probes2 = state.planMetadataProbes(allWalkedFiles: walkWithRenameAndNew, photoFiles: walkWithRenameAndNew, allowRemote: false)
        XCTAssertEqual(probes2.map(\.relativePath), ["old_renamed.jpg"])
        state.applyWalkAndProbes(allWalkedFiles: walkWithRenameAndNew, photoFiles: walkWithRenameAndNew, probeResults: [
            .init(relativePath: "old_renamed.jpg", outcome: .extracted(self.makeExtracted(date: "2025-01-10T10:00:00Z")))
        ], completeListing: true)
        XCTAssertFalse(state.needsWalkBeforeFullScan)
        XCTAssertTrue(state.canRunFullScan)
        XCTAssertFalse(state.olderPhotoHistoryScanned, "Must stay false until full scan completes on the journal")

        // Full scan includes ONLY old_renamed.jpg (NOT deferred post-opt-in new.jpg); configure keeps range="none";
        // THEN scan/changes emits ONLY new.jpg as prospective arrival!
        let full = try XCTUnwrap(state.buildFullScan(
            folderID: "photos-1", scanID: "s-older", displayName: "Photos", deviceName: "iPhone",
            deviceKind: "iphone", interpretation: .mixed, keepOriginals: false, facet: nil
        ))
        XCTAssertEqual(full.batches.flatMap(\.candidates).map(\.relativePath), ["old_renamed.jpg"])
        state.markFullScanFinished(sentRevisions: full.sentRevisions, status: self.makeStatus())

        let cfg = try XCTUnwrap(state.buildConfigure(
            folderID: "photos-1", displayName: "Photos", interpretation: .mixed,
            keepOriginals: false, paused: false, facet: nil
        ))
        XCTAssertEqual(cfg.initialRange, PhotoRangeSpec.newOnly)
        XCTAssertNil(cfg.range)
        XCTAssertNil(cfg.widenRange)
        XCTAssertNil(cfg.paused)
        state.markConfigured(status: uncoveredStatus)
        XCTAssertTrue(state.olderPhotoHistoryScanned, "Derived true once older-file metadata scan + initial_range=none completes")

        // Canceling the journal range picker preserves the completed scan result and leaves older pixels on device.
        state.hydrateStatus(uncoveredStatus)
        XCTAssertTrue(state.olderPhotoHistoryScanned, "Canceling journal range picker must preserve completed scan")
        XCTAssertTrue(state.pendingWanted.isEmpty, "Zero older pixels may be leased when picker is cancelled")
        let afterCancelPolicy = FolderPhotoControlsPolicy(
            folderID: "photos-1",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: state.hasHeldOutPhotoHistory,
            olderPhotoHistoryScanned: state.olderPhotoHistoryScanned,
            photoStatus: FolderPhotoStatusSummary(status: uncoveredStatus)
        )
        XCTAssertTrue(afterCancelPolicy.showsOlderPhotosScannedPrompt)

        let changes = state.buildChanges(folderID: "photos-1", completeListing: true)
        XCTAssertEqual(changes.flatMap(\.request.addedOrUpdated).map(\.relativePath), ["new.jpg"])

        // A 409 scan restart interrupts completion until the rescan finishes again.
        state.handleScanRestart()
        XCTAssertFalse(state.olderPhotoHistoryScanned, "409 scan restart must not report completion until rescan finishes")
        let rescan = try XCTUnwrap(state.buildFullScan(
            folderID: "photos-1", scanID: "s-older-2", displayName: "Photos", deviceName: "iPhone",
            deviceKind: "iphone", interpretation: .mixed, keepOriginals: false, facet: nil
        ))
        state.markFullScanFinished(sentRevisions: rescan.sentRevisions, status: uncoveredStatus)
        XCTAssertTrue(state.olderPhotoHistoryScanned, "Completion restores once restart rescan finishes")

        // Once journal reports an active history range (isPhotoHistoryOptedIn == true), olderPhotoHistoryScanned clears.
        let optedHistoryStatus = PhotoCollectionStatus(
            collection: self.folderRef,
            state: "on",
            substate: "bringing_in",
            upgradeState: .sharedPhotoPathActive,
            historyEstimates: ["30d": PhotoCollectionHistoryEstimate(covered: true, photos: 2)]
        )
        state.hydrateStatus(optedHistoryStatus)
        XCTAssertFalse(state.olderPhotoHistoryScanned)
        XCTAssertFalse(state.olderPhotoHistoryScanRequested)
    }

    func testUnsupportedOriginalCloudWaitingOfflineAndDownedSubmount() throws {
        let edge = MockFolderPhotoEdge()
        let heicIno = FolderPhotoInode(device: 1, inode: 301)
        let cloudIno = FolderPhotoInode(device: 1, inode: 302)
        let walked = [
            FolderPhotoWalkedFile(relativePath: "sub/a.heic", inode: heicIno, sizeBytes: 1_000, mtimeMs: 100),
            FolderPhotoWalkedFile(relativePath: "cloud.jpg", inode: cloudIno, sizeBytes: 5_000, mtimeMs: 100, isPlaceholder: true),
        ]
        var state = FolderPhotoSyncState()
        state.prepareNewFolderSetup()
        let probes = state.planMetadataProbes(allWalkedFiles: walked, photoFiles: walked, allowRemote: false)
        XCTAssertEqual(probes.map(\.relativePath), ["sub/a.heic"], "Cloud-only placeholder must incur 0 metadata probes")
        state.applyWalkAndProbes(allWalkedFiles: walked, photoFiles: walked, probeResults: [
            .init(relativePath: "sub/a.heic", outcome: .extracted(self.makeExtracted()))
        ], completeListing: true)
        let full = try XCTUnwrap(state.buildFullScan(
            folderID: "photos-1", scanID: "s1", displayName: "Photos", deviceName: "Mac",
            deviceKind: "mac", interpretation: .mixed, keepOriginals: true, facet: nil
        ))
        state.markFullScanFinished(sentRevisions: full.sentRevisions, status: self.makeStatus())

        let heicCID = try XCTUnwrap(state.items.values.first(where: { $0.relPath == "sub/a.heic" })?.candidateID)
        let cloudCID = try XCTUnwrap(state.items.values.first(where: { $0.relPath == "cloud.jpg" })?.candidateID)
        state.applyWantedResponse(FolderPhotoWantedResponse(
            collection: self.folderRef,
            wanted: [
                self.makeWanted(candidateID: heicCID, relPath: "sub/a.heic", mode: .original, wrev: "w1"),
                self.makeWanted(candidateID: cloudCID, relPath: "cloud.jpg", mode: .preview512, wrev: "w2"),
            ]
        ))

        // HEIC original -> unsupported_original with 0 full reads.
        edge.stats["sub/a.heic"] = .present(inode: heicIno, sizeBytes: 1_000, mtimeMs: 100, resident: true, isPlaceholder: false)
        if case .nonCopy(let report) = state.prepareWantedUpload(candidateID: heicCID, edge: edge, allowRemote: false) {
            XCTAssertEqual(report.status, .unsupportedOriginal)
        } else {
            XCTFail("Expected unsupported_original for HEIC")
        }

        // Cloud-only with allowRemote=false -> cloud_waiting with 0 full reads.
        edge.stats["cloud.jpg"] = .present(inode: cloudIno, sizeBytes: 5_000, mtimeMs: 100, resident: false, isPlaceholder: true)
        if case .nonCopy(let report) = state.prepareWantedUpload(candidateID: cloudCID, edge: edge, allowRemote: false) {
            XCTAssertEqual(report.status, .cloudWaiting)
        } else {
            XCTFail("Expected cloud_waiting")
        }
        XCTAssertEqual(edge.counters.snapshot().fullReads, 0)

        // Unmounted volume -> holdOffline.
        edge.stats["cloud.jpg"] = .unmounted
        XCTAssertEqual(state.prepareWantedUpload(candidateID: cloudCID, edge: edge, allowRemote: true), .holdOffline)

        // Downed submount "sub" prevents removing "sub/a.heic" during walk; incomplete listing never emits removed_ids.
        state.applyWalkAndProbes(allWalkedFiles: [walked[1]], photoFiles: [walked[1]], probeResults: [], completeListing: true, downedSubmounts: ["sub"])
        XCTAssertNotNil(state.items[heicCID])
        XCTAssertTrue(state.pendingRemovedIDs.isEmpty)
    }

    // MARK: - A5: PhotosLibraryEngine selected original digest staging

    @MainActor
    func testPhotosLibraryEngineStagesValidOriginalDigestAndSkipsMalformedOrCloudOnly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photos-orig-sha-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let media = FakePhotosMedia()
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])
        media.exportResults = [
            "local-ok": .jpeg(fakeJPEG),
            "cloud-only": .jpeg(fakeJPEG),
            "bad-hex": .jpeg(fakeJPEG),
        ]
        media.originalDigestResults = [
            "local-ok": self.shaA,
            "cloud-only": nil,
            "bad-hex": "NOT-VALID-HEX",
        ]

        let transport = FakePhotosTransport()
        transport.wantedQueue = [
            PhotosWantedResponse(
                paused: false,
                range: "30d",
                wanted: [
                    PhotosWantedItem(assetID: "local-ok", cloudID: "c1", maxEdge: 512, capturedAt: "2026-07-01T10:00:00Z", reasonKind: "keep", canReportGone: true),
                    PhotosWantedItem(assetID: "cloud-only", cloudID: "c2", maxEdge: 512, capturedAt: "2026-07-01T10:05:00Z", reasonKind: "keep", canReportGone: true),
                    PhotosWantedItem(assetID: "bad-hex", cloudID: nil, maxEdge: 512, capturedAt: "2026-07-01T10:10:00Z", reasonKind: "keep", canReportGone: true),
                ],
                remaining: 0
            )
        ]

        let outbox = FakePhotosOutbox()
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("photos.json"))
        store.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)

        let engine = PhotosLibraryEngine(
            media: media,
            store: store,
            transport: transport,
            outbox: outbox
        )
        engine.isPaired = { true }
        let handled = await engine.pollAndDeliverWantedCopies()
        engine.setForegroundActive(false)

        XCTAssertEqual(handled, 3)
        XCTAssertEqual(outbox.staged.count, 3)
        XCTAssertEqual(outbox.staged.first(where: { $0.assetID == "local-ok" })?.senderOriginalSHA256, self.shaA)
        XCTAssertNil(outbox.staged.first(where: { $0.assetID == "cloud-only" })?.senderOriginalSHA256)
        XCTAssertNil(outbox.staged.first(where: { $0.assetID == "bad-hex" })?.senderOriginalSHA256)
        XCTAssertEqual(media.originalDigestCalls, ["local-ok", "cloud-only", "bad-hex"])
    }

    func testPre027PendingRangeNoneMigratesToInitialRangeWhileExplicitRangeStaysExplicit() throws {
        // Pre-0.2.7 persisted automatic bootstrap (`pending_range: "none"`, `history_unlock_generation: 0`)
        // must migrate to conditional `pendingInitialRange = .newOnly` so upgrade retries never overwrite
        // a range already saved in the journal.
        let legacyAutoJSON = Data("""
        {
          "schema": 1,
          "next_seq": 2,
          "items": {},
          "rejected_headers": {},
          "pre_opt_in_excluded": [{"rel_path": "old.jpg"}],
          "scan_completed": true,
          "needs_full_scan": false,
          "needs_walk_before_full_scan": false,
          "bootstrap_zero_scan_pending": false,
          "older_photo_history_scan_requested": false,
          "config_dirty": true,
          "pending_range": "none",
          "history_unlock_generation": 0,
          "pending_removed_ids": [],
          "pending_wanted": {}
        }
        """.utf8)
        let migrated = FolderPhotoSyncState.fromJSONData(legacyAutoJSON)
        XCTAssertEqual(migrated.pendingInitialRange, .newOnly)
        XCTAssertNil(migrated.pendingRange)
        let migratedCfg = try XCTUnwrap(migrated.buildConfigure(
            folderID: "f-legacy", displayName: "Legacy", interpretation: .mixed,
            keepOriginals: false, paused: false, facet: nil
        ))
        XCTAssertEqual(migratedCfg.initialRange, .newOnly)
        XCTAssertNil(migratedCfg.range)
        XCTAssertNil(migratedCfg.paused)
        XCTAssertNil(migratedCfg.keepOriginals)
        XCTAssertNil(migratedCfg.interpretation)

        // Explicit programmatic `unlockHistory(range: .all)` (`history_unlock_generation > 0`) stays explicit.
        let explicitJSON = Data("""
        {
          "schema": 1,
          "next_seq": 2,
          "items": {},
          "rejected_headers": {},
          "pre_opt_in_excluded": [],
          "scan_completed": true,
          "needs_full_scan": false,
          "needs_walk_before_full_scan": false,
          "bootstrap_zero_scan_pending": false,
          "older_photo_history_scan_requested": false,
          "config_dirty": true,
          "pending_range": "all",
          "history_unlock_generation": 1,
          "pending_removed_ids": [],
          "pending_wanted": {}
        }
        """.utf8)
        let explicit = FolderPhotoSyncState.fromJSONData(explicitJSON)
        XCTAssertNil(explicit.pendingInitialRange)
        XCTAssertEqual(explicit.pendingRange, .all)
        let explicitCfg = try XCTUnwrap(explicit.buildConfigure(
            folderID: "f-explicit", displayName: "Explicit", interpretation: .mixed,
            keepOriginals: false, paused: false, facet: nil
        ))
        XCTAssertNil(explicitCfg.initialRange)
        XCTAssertEqual(explicitCfg.range, .all)
    }
}
