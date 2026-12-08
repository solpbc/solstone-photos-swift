// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstonePhotosCore
import XCTest

@MainActor
final class PhotosLibraryCoreTests: XCTestCase {
    private let vocab = TestPhotosVocabulary()

    private func makeTempStore() -> (URL, PhotosLibraryStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photos-core-\(UUID().uuidString)")
        let store = PhotosLibraryStore(fileURL: dir.appendingPathComponent("state.json"))
        return (dir, store)
    }

    private static func summary(
        state: String = "on",
        substate: String = "bringing_in",
        attentionReason: String? = nil,
        range: String? = "all",
        canWiden: Bool = false,
        total: Int = 20,
        arrived: Int = 3,
        inJournal: Int = 2,
        transferred: Int? = nil,
        pendingAnalysis: Int? = nil
    ) -> PhotosJournalDashboardSummary {
        PhotosJournalDashboardSummary(
            state: state,
            substate: substate,
            attentionReason: attentionReason,
            choice: .init(range: range, canWiden: canWiden),
            progress: .init(
                chosenTotal: total,
                arrived: arrived,
                inJournal: inJournal,
                waitingOnPhone: max(0, total - arrived),
                transferred: transferred,
                pendingAnalysis: pendingAnalysis
            ),
            scan: .init(itemsChecked: 30, itemsTotal: 30, paused: state == "paused")
        )
    }

    func testDecodesCopyAndNonCopyAcknowledgementsFromJournal() throws {
        let replies: [(String, String, PhotosCopyReceipt)] = [
            ("ok", #"{"status":"received","receipt_id":"r1","day":"20261129","stream":"photos","segment":"114500_0"}"#, .received),
            ("ok", #"{"status":"received","receipt_id":"r1","day":"20261129","stream":"photos","segment":"114500_0","duplicate":true}"#, .alreadyReceived),
            ("ok", #"{"status":"landed","day":"20261129","stream":"photos","segment":"123"}"#, .landed),
            ("ok", #"{"status":"already_received","day":"20261129","stream":"photos","segment":"123"}"#, .alreadyReceived),
            ("ok", #"{"status":"left_out","reason":"noise"}"#, .leftOut(reason: "noise")),
            ("gone", #"{"ok":true,"status":"gone"}"#, .gone),
            ("gone", #"{"ok":true}"#, .acknowledgedGone),
            ("gone", #"{"ok":true,"status":"deferred"}"#, .deferred),
            ("icloud_waiting", #"{"ok":true}"#, .icloudWaiting),
            ("icloud_waiting", #"{"ok":true,"status":"icloud_waiting"}"#, .icloudWaiting),
        ]
        for (sent, body, expected) in replies {
            XCTAssertEqual(try PhotosCopyReceipt.decode(Data(body.utf8), submittedStatus: sent), expected)
        }
        for (sent, body) in [
            ("ok", #"{"ok":true}"#),
            ("gone", #"{"ok":false}"#),
            ("ok", #"{"status":"left_out"}"#),
            ("ok", #"{"status":"received","receipt_id":"r1"}"#),
            ("ok", #"{"status":"received","day":"20261129","stream":"photos","segment":"114500_0"}"#),
        ] {
            XCTAssertThrowsError(try PhotosCopyReceipt.decode(Data(body.utf8), submittedStatus: sent))
        }
    }

    func testClassifyHTTPFailureSeparatesHigherFidelityPeerActive() {
        let deferralBody = Data(#"{"reason_code":"photos_higher_fidelity_peer_active"}"#.utf8)
        XCTAssertEqual(
            PhotosLibraryTransportError.classifyHTTPFailure(statusCode: 422, data: deferralBody),
            .higherFidelityPeerActive
        )
        let other422 = Data(#"{"reason_code":"smart_album_contract_failed"}"#.utf8)
        XCTAssertEqual(
            PhotosLibraryTransportError.classifyHTTPFailure(statusCode: 422, data: other422),
            .httpStatus(422)
        )
        XCTAssertEqual(
            PhotosLibraryTransportError.classifyHTTPFailure(statusCode: 422, data: Data("not json".utf8)),
            .httpStatus(422)
        )
        XCTAssertEqual(
            PhotosLibraryTransportError.classifyHTTPFailure(statusCode: 500, data: deferralBody),
            .httpStatus(500)
        )
    }

    func testLegacySchemaOneStateDecodesWithoutNewerFields() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photos-legacy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("state.json")
        let legacyJSON = Data(#"""
        {
          "schema": 1,
          "everEnabled": true,
          "enabled": true,
          "paused": false,
          "scanComplete": true,
          "itemsChecked": 420,
          "itemsTotal": 420,
          "sentCount": 19
        }
        """#.utf8)
        try legacyJSON.write(to: url)

        let store = PhotosLibraryStore(fileURL: url)
        XCTAssertEqual(store.document.schema, 1)
        XCTAssertTrue(store.document.everEnabled)
        XCTAssertTrue(store.document.enabled)
        XCTAssertTrue(store.document.scanComplete)
        XCTAssertEqual(store.document.itemsTotal, 420)
        XCTAssertEqual(store.document.sentCount, 19)
        XCTAssertNil(store.document.peerDeferralUntil)
        XCTAssertEqual(store.document.discoveryFailureCount, 0)
        XCTAssertFalse(store.document.pendingRecoveryScan)

        store.resetForNewPairing()
        XCTAssertFalse(store.document.everEnabled)
        XCTAssertFalse(store.document.enabled)
        XCTAssertEqual(store.document.sentCount, 0)
    }

    func testEnableAndScanEmitsPlatformForMacIPadAndIPhone() async {
        for (deviceKind, expectedPlatform) in [("mac", "macos"), ("ipad", "ipados"), ("iphone", "ios")] {
            let (dir, store) = self.makeTempStore()
            defer { try? FileManager.default.removeItem(at: dir) }
            let media = FakePhotosMedia()
            media.scanRows = [makeSampleAssetRow(id: "a1")]
            let transport = FakePhotosTransport()
            transport.dashboardSummary = Self.summary(state: "setting_up", substate: "choose", range: nil)
            let engine = PhotosLibraryEngine(
                media: media,
                store: store,
                transport: transport,
                deviceNameProvider: { "Test Device" },
                deviceKind: deviceKind
            )
            engine.isPaired = { true }

            let ok = await engine.enableAndScan()
            XCTAssertTrue(ok)
            XCTAssertEqual(transport.scanStarts.count, 1)
            XCTAssertEqual(transport.scanStarts[0].deviceKind, deviceKind)
            XCTAssertEqual(transport.scanStarts[0].clientPlatform, expectedPlatform)
            XCTAssertNotNil(transport.scanStarts[0].clientOSMajor)
            XCTAssertEqual(transport.scanBatches.count, 1)
            XCTAssertEqual(transport.scanFinishes.count, 1)
            XCTAssertTrue(engine.document.scanComplete)
            XCTAssertTrue(media.observing)

            // Incremental change upload carries matching client_platform.
            media.changeResults = [.delta(addedOrUpdated: [makeSampleAssetRow(id: "a2")], removedIDs: [], token: Data("tok-2".utf8))]
            await engine.libraryChanged()
            XCTAssertEqual(transport.scanChanges.count, 1)
            XCTAssertEqual(transport.scanChanges[0].clientPlatform, expectedPlatform)
            engine.setForegroundActive(false)
        }
    }

    func testDynamicICloudDownloadPolicyControlsNetworkRetry() async {
        let (dir, store) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let media = FakePhotosMedia()
        media.exportResults["cloud-1"] = .icloudWaiting
        media.exportNetworkResults["cloud-1"] = .jpeg(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let transport = FakePhotosTransport()
        transport.dashboardSummary = Self.summary(total: 1, arrived: 0, inJournal: 0, transferred: 0, pendingAnalysis: 0)
        transport.wantedQueue = [
            .init(paused: false, range: "all", wanted: [.init(assetID: "cloud-1", cloudID: "c1", maxEdge: 512, capturedAt: nil, reasonKind: "keep")], remaining: 0),
        ]

        final class FlagBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func get() -> Bool { self.lock.lock(); defer { self.lock.unlock() }; return self.value }
            func set(_ v: Bool) { self.lock.lock(); defer { self.lock.unlock() }; self.value = v }
        }
        let allowNetwork = FlagBox()
        let engine = PhotosLibraryEngine(
            media: media,
            store: store,
            transport: transport,
            deviceKind: "mac",
            allowICloudDownloadProvider: { allowNetwork.get() }
        )
        engine.isPaired = { true }

        // Policy off: never calls exportPhotoCopy(allowNetwork: true); reports icloud_waiting.
        let handledOff = await engine.pollAndDeliverWantedCopies()
        XCTAssertEqual(handledOff, 1)
        XCTAssertEqual(media.exportCalls.map(\.allowNetwork), [false])
        XCTAssertEqual(transport.copyPayloads.last?.status, "icloud_waiting")

        // Flip policy on and simulate fresh foreground pass.
        allowNetwork.set(true)
        engine.setForegroundActive(false)
        engine.setForegroundActive(true)
        transport.wantedQueue = [
            .init(paused: false, range: "all", wanted: [.init(assetID: "cloud-1", cloudID: "c1", maxEdge: 512, capturedAt: nil, reasonKind: "keep")], remaining: 0),
        ]
        let handledOn = await engine.pollAndDeliverWantedCopies()
        XCTAssertEqual(handledOn, 1)
        XCTAssertEqual(media.exportCalls.suffix(2).map(\.allowNetwork), [false, true])
        XCTAssertEqual(transport.copyPayloads.last?.status, "ok")
        XCTAssertEqual(engine.document.sentCount, 1)
        engine.setForegroundActive(false)
    }

    func testPeerDeferralSkipsAutomaticScanAndClearsOnCheckNow() async {
        let (dir, store) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let baseNow = Date(timeIntervalSince1970: 1_767_225_600)
        let media = FakePhotosMedia()
        media.scanRows = [makeSampleAssetRow(id: "a1")]
        let transport = FakePhotosTransport()
        transport.dashboardSummary = Self.summary(state: "on", substate: "steady", total: 10, arrived: 10, inJournal: 10)
        transport.scanStartError = PhotosLibraryTransportError.higherFidelityPeerActive

        let engine = PhotosLibraryEngine(
            media: media,
            store: store,
            transport: transport,
            deviceKind: "mac",
            discoveryTiming: PhotosDiscoveryTiming(peerDeferralCooldownSeconds: 3600, batchRetryDelays: [], now: { baseNow })
        )
        engine.isPaired = { true }

        let ok = await engine.enableAndScan()
        XCTAssertFalse(ok)
        XCTAssertEqual(engine.document.peerDeferralUntil, baseNow.addingTimeInterval(3600))
        XCTAssertFalse(engine.needsRecoveryScan)
        XCTAssertEqual(engine.viewState(vocabulary: self.vocab).sourceState, .active)

        // Automatic library change respects deferral cooldown.
        let startsBefore = transport.scanStarts.count
        await engine.libraryChanged()
        XCTAssertEqual(transport.scanStarts.count, startsBefore)

        // Manual checkNow clears peer deferral and succeeds once peer stops blocking.
        transport.scanStartError = nil
        await engine.checkNow()
        XCTAssertGreaterThan(transport.scanStarts.count, startsBefore)
        XCTAssertNil(engine.document.peerDeferralUntil)
        XCTAssertTrue(engine.document.scanComplete)
        engine.setForegroundActive(false)
    }

    func testOutboxStagingDeliveryAndBreakerAndGrantRound() async {
        let (dir, store) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let media = FakePhotosMedia()
        media.exportResults["p1"] = .jpeg(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let transport = FakePhotosTransport()
        transport.dashboardSummary = Self.summary()
        transport.wantedQueue = [
            .init(paused: false, range: "all", wanted: [.init(assetID: "p1", cloudID: nil, maxEdge: 512, capturedAt: "2026-05-01T10:00:00Z", reasonKind: "keep")], remaining: 0),
        ]
        let outbox = FakePhotosOutbox()
        var recorded: [String] = []
        let engine = PhotosLibraryEngine(
            media: media,
            store: store,
            transport: transport,
            onPhotoRecorded: { id, _ in recorded.append(id) },
            outbox: outbox
        )
        engine.isPaired = { true }

        let handled = await engine.pollAndDeliverWantedCopies()
        XCTAssertEqual(handled, 1)
        XCTAssertEqual(outbox.staged.count, 1)
        XCTAssertTrue(transport.copyPayloads.isEmpty)

        // removedInJournal does not count as sent or call onPhotoRecorded.
        engine.noteOutboxDelivered(assetID: "p1", outcome: .removedInJournal)
        XCTAssertEqual(engine.document.sentCount, 0)
        XCTAssertTrue(recorded.isEmpty)

        engine.noteOutboxDelivered(assetID: "p1", outcome: .delivered)
        XCTAssertEqual(engine.document.sentCount, 1)
        XCTAssertEqual(recorded, ["p1"])

        // Trip breaker after 3 consecutive attention outcomes.
        for _ in 0..<PhotosOutboxWire.breakerThreshold {
            engine.noteOutboxAttention()
        }
        transport.wantedQueue = [
            .init(paused: false, range: "all", wanted: [.init(assetID: "p2", cloudID: nil, maxEdge: 512, capturedAt: nil, reasonKind: "keep")], remaining: 0),
        ]
        media.exportResults["p2"] = .jpeg(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let trippedHandled = await engine.pollAndDeliverWantedCopies()
        XCTAssertEqual(trippedHandled, 0)

        // Journal change resets breaker.
        engine.noteJournalChanged()
        let resumedHandled = await engine.pollAndDeliverWantedCopies()
        XCTAssertEqual(resumedHandled, 1)
        engine.setForegroundActive(false)

        // Outbox wire helpers & evaluateGrantRound.
        XCTAssertEqual(PhotosOutboxWire.itemID(assetID: "abc"), PhotosOutboxWire.itemID(assetID: "abc"))
        XCTAssertNotEqual(PhotosOutboxWire.itemID(assetID: "abc"), PhotosOutboxWire.itemID(assetID: "def"))
        let now = Date(timeIntervalSince1970: 1_767_225_600)
        XCTAssertEqual(PhotosOutboxWire.createdAt(capturedAt: "2099-01-01T00:00:00Z", now: now), now)

        XCTAssertEqual(
            evaluateGrantRound(
                previousSettled: 2,
                progress: .init(settled: 2, inFlight: 0, photosWaiting: 0, endpointHeld: false, retryDueIn: nil),
                secondsSinceSettle: 5,
                retryHorizon: 30,
                inFlightGrace: 90
            ),
            .photosSent
        )
        XCTAssertEqual(
            evaluateGrantRound(
                previousSettled: 2,
                progress: .init(settled: 3, inFlight: 1, photosWaiting: 4, endpointHeld: false, retryDueIn: nil),
                secondsSinceSettle: 100,
                retryHorizon: 30,
                inFlightGrace: 90
            ),
            .progress
        )
        XCTAssertEqual(
            evaluateGrantRound(
                previousSettled: 2,
                progress: .init(settled: 2, inFlight: 0, photosWaiting: 4, endpointHeld: false, retryDueIn: 10),
                secondsSinceSettle: 50,
                retryHorizon: 30,
                inFlightGrace: 90
            ),
            .waitingOnRetry
        )
        XCTAssertEqual(
            evaluateGrantRound(
                previousSettled: 2,
                progress: .init(settled: 2, inFlight: 0, photosWaiting: 4, endpointHeld: false, retryDueIn: nil, queueStarting: true),
                secondsSinceSettle: 5,
                retryHorizon: 30,
                inFlightGrace: 90
            ),
            .queueStarting
        )
        XCTAssertEqual(
            evaluateGrantRound(
                previousSettled: 2,
                progress: .init(settled: 2, inFlight: 0, photosWaiting: 4, endpointHeld: true, retryDueIn: 5),
                secondsSinceSettle: 100,
                retryHorizon: 30,
                inFlightGrace: 90
            ),
            .stall
        )
    }

    func testMissingOnDeviceRespectsCanReportGoneFlag() async {
        let (dir, store) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let media = FakePhotosMedia()
        let transport = FakePhotosTransport()
        transport.dashboardSummary = Self.summary(total: 2, arrived: 0, inJournal: 0)
        transport.wantedQueue = [
            .init(
                paused: false,
                range: "all",
                wanted: [
                    .init(assetID: "shared", cloudID: "c1", maxEdge: 512, capturedAt: nil, reasonKind: "keep", canReportGone: false),
                    .init(assetID: "sole", cloudID: nil, maxEdge: 512, capturedAt: nil, reasonKind: "keep", canReportGone: true),
                ],
                remaining: 0
            ),
        ]
        let engine = PhotosLibraryEngine(media: media, store: store, transport: transport)
        engine.isPaired = { true }

        let handled = await engine.pollAndDeliverWantedCopies()
        XCTAssertEqual(handled, 1)
        XCTAssertEqual(transport.copyPayloads.map(\.assetID), ["sole"])
        XCTAssertEqual(transport.copyPayloads.first?.status, "gone")
        engine.setForegroundActive(false)
    }

    func testOverlappingSnapshotRaceAndReceiptProjection() async {
        let (dir, store) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let media = FakePhotosMedia()
        let transport = FakePhotosTransport()
        transport.dashboardSummary = Self.summary(transferred: 3, pendingAnalysis: 0)
        let engine = PhotosLibraryEngine(media: media, store: store, transport: transport, deviceNameProvider: { "Mac" }, deviceKind: "mac")
        engine.isPaired = { true }
        await engine.refreshJournalState()

        var wanted: [PhotosWantedItem] = []
        for id in ["first", "second", "third"] {
            media.exportResults[id] = .jpeg(Data([0xFF, 0xD8]))
            wanted.append(.init(assetID: id, cloudID: nil, maxEdge: 512, capturedAt: nil, reasonKind: "keep"))
        }
        transport.wantedQueue = [.init(paused: false, range: "all", wanted: wanted, remaining: 0)]
        transport.copyReply = { payload in
            switch payload.assetID {
            case "first":
                return .received
            case "second":
                await MainActor.run {
                    XCTAssertEqual(engine.journalSummary?.progress.transferred, 4)
                    XCTAssertEqual(engine.journalSummary?.progress.pendingAnalysis, 1)
                    transport.dashboardSummary = Self.summary(arrived: 5, inJournal: 4)
                }
                await engine.refreshJournalState()
                return .landed
            default:
                await MainActor.run {
                    XCTAssertEqual(engine.journalSummary?.progress.arrived, 5)
                }
                return .alreadyReceived
            }
        }
        let handled = await engine.pollAndDeliverWantedCopies()
        XCTAssertEqual(handled, 3)
        XCTAssertEqual(engine.document.sentCount, 2)
        XCTAssertEqual(engine.journalSummary?.progress.arrived, 5)
        engine.setForegroundActive(false)
    }

    func testViewStateCoversKeyStatesWithInjectedVocabulary() {
        let baseDoc = PhotosLibraryDocument()
        let unpaired = PhotosLibraryViewState.resolve(
            paired: false, access: .notDetermined, capability: .unknown, document: baseDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
            vocabulary: self.vocab
        )
        XCTAssertEqual(unpaired.sourceState, .readyToSetUp)
        XCTAssertEqual(unpaired.pageReason, self.vocab.unpairedReason)
        XCTAssertEqual(unpaired.primaryAction, .none)

        let ready = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: baseDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
            vocabulary: self.vocab
        )
        XCTAssertEqual(ready.primaryAction, .scanLibrary)
        XCTAssertTrue(ready.showsAlreadyGrantedLine)

        let enabledDoc = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let hold = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: enabledDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "needs_attention", substate: "album_contract_error"),
            lastPromptResult: nil, vocabulary: self.vocab
        )
        XCTAssertEqual(hold.sourceState, .needsAttention)
        XCTAssertEqual(hold.tileSubtext, self.vocab.albumCheckTile)

        let transferring = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: enabledDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(total: 10, arrived: 3, inJournal: 2, transferred: 4, pendingAnalysis: 1),
            lastPromptResult: nil, vocabulary: self.vocab
        )
        XCTAssertEqual(transferring.sourceState, .active)
        XCTAssertEqual(transferring.tileControl, .toggle)
        XCTAssertEqual(transferring.tileSubtext, "4 of 11 sent")

        let persistentDoc = PhotosLibraryDocument(
            everEnabled: true, enabled: true, scanComplete: true,
            discoveryError: "scan_changes:http_500", discoveryFailureCount: 3
        )
        let failed = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: persistentDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "on", substate: "steady", total: 10, arrived: 10, inJournal: 10),
            lastPromptResult: nil, vocabulary: self.vocab
        )
        XCTAssertEqual(failed.sourceState, .needsAttention)
        XCTAssertEqual(failed.primaryAction, .checkNow)
    }
}
