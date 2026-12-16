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
        XCTAssertFalse(store.document.pendingJournalTurnOff)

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

    // A failure the app waits out by itself (link down, journal busy) never counts toward the
    // strike threshold, but every failure still escalates once a day passes with no success.
    private final class ClockBox: @unchecked Sendable {
        // why: test-only clock mutated on the main actor between awaited engine passes.
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func makeChangesEngine(
        clock: ClockBox,
        seed: (inout PhotosLibraryDocument) -> Void = { _ in }
    ) -> (URL, PhotosLibraryEngine, FakePhotosMedia, FakePhotosTransport) {
        let (dir, store) = self.makeTempStore()
        store.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        store.document.changeToken = Data([1])
        seed(&store.document)
        let media = FakePhotosMedia()
        let transport = FakePhotosTransport()
        transport.dashboardSummary = Self.summary(state: "on", substate: "steady", total: 10, arrived: 10, inJournal: 10)
        let engine = PhotosLibraryEngine(
            media: media,
            store: store,
            transport: transport,
            discoveryTiming: PhotosDiscoveryTiming(batchRetryDelays: [], now: { clock.now })
        )
        engine.isPaired = { true }
        return (dir, engine, media, transport)
    }

    private func runChangePass(_ engine: PhotosLibraryEngine, _ media: FakePhotosMedia, id: String) async {
        media.changeResults = [.delta(addedOrUpdated: [makeSampleAssetRow(id: id)], removedIDs: [], token: Data([2]))]
        await engine.libraryChanged()
    }

    // MARK: paging a large change backlog

    private func pagedQueue() -> [PhotosMetadataChanges] {
        [
            .delta(addedOrUpdated: [makeSampleAssetRow(id: "p1")], removedIDs: ["gone-1"], token: Data([11]), more: true),
            .delta(addedOrUpdated: [makeSampleAssetRow(id: "p2")], removedIDs: [], token: Data([12]), more: false),
        ]
    }

    func testABacklogIsDeliveredPageByPageEachCheckpointedBeforeTheNextRead() async {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
        let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock)
        defer { try? FileManager.default.removeItem(at: dir) }
        media.changeResults = self.pagedQueue()

        await engine.libraryChanged()

        XCTAssertEqual(transport.scanChanges.map { $0.addedOrUpdated.map(\.id) }, [["p1"], ["p2"]])
        XCTAssertEqual(transport.scanChanges.first?.removedIDs, ["gone-1"])
        // The second read starts from page 1's checkpoint, so page 1 was saved first.
        XCTAssertEqual(Array(media.changeFetchTokens.prefix(2)), [Data([1]), Data([11])])
        XCTAssertEqual(engine.document.changeToken, Data([12]))
        XCTAssertFalse(engine.document.pendingRecoveryScan)
        XCTAssertNil(engine.document.discoveryError)
    }

    func testAFailedPageKeepsItsPlaceAndDoesNotReadAhead() async {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
        let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock)
        defer { try? FileManager.default.removeItem(at: dir) }
        media.changeResults = self.pagedQueue()
        transport.scanChangesError = URLError(.networkConnectionLost)

        await engine.libraryChanged()

        XCTAssertEqual(media.changeFetchTokens, [Data([1])])
        XCTAssertEqual(media.changeResults.count, 1, "page 2 must not be read after page 1 failed")
        XCTAssertEqual(engine.document.changeToken, Data([1]))
        XCTAssertFalse(engine.document.pendingRecoveryScan)
    }

    func testPausingDuringAPageStopsBeforeTheNextPage() async {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
        let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock)
        defer { try? FileManager.default.removeItem(at: dir) }
        media.changeResults = self.pagedQueue()
        transport.onScanChanges = { engine.pause() }

        await engine.libraryChanged()

        XCTAssertEqual(media.changeFetchTokens.count, 1)
        XCTAssertEqual(media.changeResults.count, 1, "a paused source must not read the next page")
        XCTAssertEqual(transport.scanChanges.count, 1)
    }

    func testALastPageEndsTheReadAsBefore() async {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
        let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock)
        defer { try? FileManager.default.removeItem(at: dir) }
        media.changeResults = [
            .delta(addedOrUpdated: [makeSampleAssetRow(id: "only")], removedIDs: [], token: Data([21])),
            .delta(addedOrUpdated: [makeSampleAssetRow(id: "never")], removedIDs: [], token: Data([22])),
        ]

        await engine.libraryChanged()

        XCTAssertEqual(media.changeFetchTokens, [Data([1])])
        XCTAssertEqual(transport.scanChanges.count, 1)
        XCTAssertEqual(engine.document.changeToken, Data([21]))
    }

    func testSelfResolvingFailuresNeverCountButEscalateAfterADayWithoutSuccess() async {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
        let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock)
        defer { try? FileManager.default.removeItem(at: dir) }
        let failures: [any Error] = [
            PhotosLibraryTransportError.unpaired,
            URLError(.networkConnectionLost),
            URLError(.notConnectedToInternet),
            URLError(.cannotFindHost),
            URLError(.dnsLookupFailed),
            URLError(.dataNotAllowed),
            URLError(.internationalRoamingOff),
            URLError(.callIsActive),
            PhotosLibraryTransportError.httpStatus(423),
            PhotosLibraryTransportError.httpStatus(422),
            PhotosLibraryTransportError.httpStatus(429),
            PhotosLibraryTransportError.httpStatus(502),
            PhotosLibraryTransportError.httpStatus(503),
            PhotosLibraryTransportError.httpStatus(504),
            URLError(.cancelled),
            CancellationError(),
            URLError(.cannotConnectToHost),
        ]
        for (i, failure) in failures.enumerated() {
            transport.scanChangesError = failure
            await self.runChangePass(engine, media, id: "burst-\(i)")
            XCTAssertNotNil(engine.document.discoveryError, "pass \(i) should record its error")
        }
        XCTAssertEqual(transport.scanChanges.count, failures.count)
        XCTAssertEqual(engine.document.discoveryFailureCount, 0)
        XCTAssertNotNil(engine.document.discoveryErrorSince)

        let calm = engine.viewState(vocabulary: self.vocab)
        XCTAssertEqual(calm.sourceState, .active)
        XCTAssertEqual(calm.tileControl, .toggle)
        XCTAssertEqual(calm.tileSubtext, self.vocab.tileSteady)
        XCTAssertEqual(calm.pageSubline, self.vocab.checkRetryingLine)

        // Checks that keep failing for a whole day, with no success between them, do escalate.
        for hour in stride(from: 6, through: 24, by: 6) {
            clock.now = clock.now.addingTimeInterval(6 * 60 * 60)
            await self.runChangePass(engine, media, id: "hour-\(hour)")
        }
        XCTAssertEqual(engine.document.discoveryFailureCount, 0)
        let stuck = engine.viewState(vocabulary: self.vocab)
        XCTAssertEqual(stuck.sourceState, .needsAttention)
        XCTAssertEqual(stuck.tileSubtext, self.vocab.checkFailedTile)
        XCTAssertEqual(stuck.primaryAction, .checkNow)

        // One successful check clears the clock, so a link that recovers never reaches it.
        transport.scanChangesError = nil
        await self.runChangePass(engine, media, id: "recovered")
        XCTAssertNil(engine.document.discoveryError)
        XCTAssertNil(engine.document.discoveryErrorSince)
        XCTAssertEqual(engine.viewState(vocabulary: self.vocab).sourceState, .active)
        engine.setForegroundActive(false)
    }

    func testFailuresARetryWontFixStillEscalateAfterThreeStrikes() async {
        for failure: any Error in [
            PhotosLibraryTransportError.httpStatus(500),
            PhotosLibraryTransportError.httpStatus(408),
            URLError(.timedOut),
        ] {
            let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
            let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock)
            defer { try? FileManager.default.removeItem(at: dir) }
            transport.scanChangesError = failure
            for i in 0..<2 {
                await self.runChangePass(engine, media, id: "fail-\(i)")
            }
            XCTAssertEqual(engine.document.discoveryFailureCount, 2, "\(failure)")
            XCTAssertEqual(engine.viewState(vocabulary: self.vocab).sourceState, .active, "\(failure)")
            await self.runChangePass(engine, media, id: "fail-2")
            XCTAssertEqual(engine.document.discoveryFailureCount, 3, "\(failure)")
            let failed = engine.viewState(vocabulary: self.vocab)
            XCTAssertEqual(failed.sourceState, .needsAttention, "\(failure)")
            XCTAssertEqual(failed.primaryAction, .checkNow, "\(failure)")
            engine.setForegroundActive(false)
        }
    }

    func testAQuietDayWithTheAppClosedIsNotADayOfFailingChecks() async {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
        let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock)
        defer { try? FileManager.default.removeItem(at: dir) }
        transport.scanChangesError = PhotosLibraryTransportError.unpaired
        await self.runChangePass(engine, media, id: "blip")
        let firstSince = engine.document.discoveryErrorSince

        clock.now = clock.now.addingTimeInterval(30 * 60 * 60)
        XCTAssertEqual(engine.viewState(vocabulary: self.vocab).sourceState, .active)
        await self.runChangePass(engine, media, id: "warm-up")
        XCTAssertNotEqual(engine.document.discoveryErrorSince, firstSince)
        XCTAssertEqual(engine.document.discoveryErrorSince, clock.now)
        XCTAssertEqual(engine.viewState(vocabulary: self.vocab).sourceState, .active)
        engine.setForegroundActive(false)
    }

    func testAnOlderBuildsErrorClockDoesNotEscalateOnTheFirstFailureAfterUpgrade() async {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
        let threeDaysAgo = clock.now.addingTimeInterval(-3 * 24 * 60 * 60)
        let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock) { doc in
            doc.discoveryError = "scan_changes:disconnected"
            doc.discoveryErrorSince = threeDaysAgo
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertNil(engine.document.discoveryErrorLastAt)
        transport.scanChangesError = PhotosLibraryTransportError.unpaired
        await self.runChangePass(engine, media, id: "after-upgrade")
        XCTAssertEqual(engine.document.discoveryErrorSince, clock.now)
        XCTAssertEqual(engine.viewState(vocabulary: self.vocab).sourceState, .active)
        engine.setForegroundActive(false)
    }

    func testFullScanPathClassifiesJournalBusyLikeTheChangesPath() async {
        let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
        for (status, counted) in [(423, false), (422, false), (429, false), (502, false), (503, false), (504, false), (408, true), (500, true)] {
            let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock)
            defer { try? FileManager.default.removeItem(at: dir) }
            media.scanRows = [makeSampleAssetRow(id: "a1")]
            transport.scanStartError = PhotosLibraryTransportError.httpStatus(status)
            // An expired change history routes the pass into a recovery full scan.
            media.changeResults = [.expired]
            await engine.libraryChanged()
            XCTAssertFalse(transport.scanStarts.isEmpty, "full scan \(status) should reach scan/start")
            XCTAssertNotNil(engine.document.discoveryError, "full scan \(status) should record its error")
            XCTAssertEqual(engine.document.discoveryFailureCount > 0, counted, "full scan \(status)")
            XCTAssertNotNil(engine.document.discoveryErrorSince, "full scan \(status) should start the clock")
            engine.setForegroundActive(false)
        }
    }

    func testRecoveryCooldownAloneIsNotAFault() {
        let now = Date(timeIntervalSince1970: 1_796_600_000)
        var doc = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        doc.discoveryError = "full_scan:interrupted"
        doc.discoveryErrorSince = now
        doc.pendingRecoveryScan = true
        doc.nextFullRescanAllowedAt = now.addingTimeInterval(1800)
        XCTAssertFalse(PhotosLibraryViewState.isPersistentDiscoveryFailure(document: doc, now: now))
        let view = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: doc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "on", substate: "steady", total: 10, arrived: 10, inJournal: 10),
            lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(view.sourceState, .active)
        XCTAssertEqual(view.tileSubtext, self.vocab.tileSteady)
        XCTAssertNotEqual(view.pageSubline, self.vocab.steadyLine(canWiden: false))
        doc.discoveryErrorLastAt = now.addingTimeInterval(24 * 60 * 60)
        XCTAssertTrue(PhotosLibraryViewState.isPersistentDiscoveryFailure(document: doc, now: now))
    }

    func testNonPersistentInitialAndPreChoiceScanFailuresStayEnrollingOnHome() {
        let now = Date(timeIntervalSince1970: 1_796_600_000)
        // Step 5: initial scan not yet complete, non-persistent error stays `.enrolling` + `tileScanning`
        // while the page honestly explains the retry.
        var initialDoc = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: false)
        initialDoc.discoveryError = "full_scan:http_503"
        initialDoc.discoveryErrorSince = now
        initialDoc.discoveryErrorLastAt = now
        let calmInitial = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: initialDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(calmInitial.sourceState, .enrolling)
        XCTAssertEqual(calmInitial.tileSubtext, self.vocab.tileScanning)
        XCTAssertEqual(calmInitial.pageSubline, self.vocab.scanFailedReason)
        XCTAssertNil(calmInitial.pageReason)
        XCTAssertEqual(calmInitial.primaryAction, .none)

        // Persistent initial scan failure still escalates to `.needsAttention` + `scanFailedTile` + `.checkNow`.
        initialDoc.discoveryFailureCount = 3
        let persistentInitial = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: initialDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(persistentInitial.sourceState, .needsAttention)
        XCTAssertEqual(persistentInitial.tileSubtext, self.vocab.scanFailedTile)
        XCTAssertNil(persistentInitial.pageSubline)
        XCTAssertEqual(persistentInitial.pageReason, self.vocab.scanFailedReason)
        XCTAssertEqual(persistentInitial.primaryAction, .checkNow)

        // Step 8a: aborted pre-choice scan (`pendingRecoveryScan` while no range has been chosen yet).
        var preChoiceDoc = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        preChoiceDoc.discoveryError = "full_scan:http_503"
        preChoiceDoc.discoveryErrorSince = now
        preChoiceDoc.discoveryErrorLastAt = now
        preChoiceDoc.pendingRecoveryScan = true
        let calmPreChoice = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: preChoiceDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(calmPreChoice.sourceState, .enrolling)
        XCTAssertEqual(calmPreChoice.tileSubtext, self.vocab.tileScanning)
        XCTAssertEqual(calmPreChoice.pageSubline, self.vocab.scanFailedReason)
        XCTAssertNil(calmPreChoice.pageReason)
        XCTAssertEqual(calmPreChoice.primaryAction, .none)

        preChoiceDoc.discoveryFailureCount = 3
        let persistentPreChoice = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: preChoiceDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: nil, lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(persistentPreChoice.sourceState, .needsAttention)
        XCTAssertEqual(persistentPreChoice.tileSubtext, self.vocab.scanFailedTile)
        XCTAssertNil(persistentPreChoice.pageSubline)
        XCTAssertEqual(persistentPreChoice.pageReason, self.vocab.scanFailedReason)
        XCTAssertEqual(persistentPreChoice.primaryAction, .checkNow)
    }

    // MARK: Turn-off lifecycle, view state, and concurrency

    private final class AsyncGate: @unchecked Sendable {
        private let lock = NSLock()
        private var entered = false
        private var released = false
        private var enterWaiters: [CheckedContinuation<Void, Never>] = []
        private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

        func enterAndWait() async {
            let waiters: [CheckedContinuation<Void, Never>] = self.lock.withLock {
                self.entered = true
                let w = self.enterWaiters
                self.enterWaiters.removeAll()
                return w
            }
            for w in waiters { w.resume() }
            let alreadyReleased = self.lock.withLock { self.released }
            if alreadyReleased { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let shouldResumeNow: Bool = self.lock.withLock {
                    if self.released { return true }
                    self.releaseWaiters.append(c)
                    return false
                }
                if shouldResumeNow { c.resume() }
            }
        }

        func waitUntilEntered() async {
            let already = self.lock.withLock { self.entered }
            if already { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                let shouldResumeNow: Bool = self.lock.withLock {
                    if self.entered { return true }
                    self.enterWaiters.append(c)
                    return false
                }
                if shouldResumeNow { c.resume() }
            }
        }

        func release() {
            let waiters: [CheckedContinuation<Void, Never>] = self.lock.withLock {
                self.released = true
                let w = self.releaseWaiters
                self.releaseWaiters.removeAll()
                return w
            }
            for w in waiters { w.resume() }
        }
    }

    func testShowsTurnOffMatrixAcrossAllResolvedStates() {
        let now = Date(timeIntervalSince1970: 1_796_600_000)

        // Ready to set up -> false
        let ready = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: PhotosLibraryDocument(),
            isScanning: false, scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
            vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(ready.sourceState, .readyToSetUp)
        XCTAssertFalse(ready.showsTurnOff)

        // Turned off in journal -> false
        let offJournal = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed,
            document: PhotosLibraryDocument(everEnabled: true, enabled: false),
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "off", substate: "off", range: nil),
            lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(offJournal.sourceState, .off)
        XCTAssertFalse(offJournal.showsTurnOff)

        // Offline pending turn-off -> .off & false (even before journal summary updates)
        let pendingOff = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed,
            document: PhotosLibraryDocument(everEnabled: true, enabled: false, pendingJournalTurnOff: true),
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "on", substate: "steady"),
            lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(pendingOff.sourceState, .off)
        XCTAssertFalse(pendingOff.showsTurnOff)

        let enabledDoc = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let scanningDoc = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: false)

        // Scanning -> true
        let scanning = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: scanningDoc,
            isScanning: true, scanChecked: 100, scanTotal: 500, journal: nil, lastPromptResult: nil,
            vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(scanning.sourceState, .enrolling)
        XCTAssertTrue(scanning.showsTurnOff)

        // Scan failed (retrying + persistent) -> true
        var scanFailDoc = scanningDoc
        scanFailDoc.discoveryError = "full_scan:http_503"
        scanFailDoc.discoveryErrorSince = now
        let retryingScan = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: scanFailDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
            vocabulary: self.vocab, now: now
        )
        XCTAssertTrue(retryingScan.showsTurnOff)
        scanFailDoc.discoveryFailureCount = 3
        let persistentScan = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: scanFailDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
            vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(persistentScan.sourceState, .needsAttention)
        XCTAssertTrue(persistentScan.showsTurnOff)

        // Choose -> true
        let choose = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: enabledDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "setting_up", substate: "choose", range: nil),
            lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(choose.primaryAction, .chooseInJournal)
        XCTAssertTrue(choose.showsTurnOff)

        // Bringing in, steady, paused -> true
        let bringing = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: enabledDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "on", substate: "bringing_in", total: 10, arrived: 2, inJournal: 2),
            lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertTrue(bringing.showsTurnOff)

        let steady = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: enabledDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "on", substate: "steady", total: 10, arrived: 10, inJournal: 10),
            lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertTrue(steady.showsTurnOff)

        let paused = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed,
            document: PhotosLibraryDocument(everEnabled: true, enabled: true, paused: true, scanComplete: true),
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "paused", substate: "paused"),
            lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(paused.sourceState, .paused)
        XCTAssertTrue(paused.showsTurnOff)

        // Needs attention (limited, denied, restricted, album check) -> true
        for access in [PhotosAccessState.limited, .denied, .restricted] {
            let attn = PhotosLibraryViewState.resolve(
                paired: true, access: access, capability: .listed, document: enabledDoc,
                isScanning: false, scanChecked: 0, scanTotal: 0, journal: nil, lastPromptResult: nil,
                vocabulary: self.vocab, now: now
            )
            XCTAssertEqual(attn.sourceState, .needsAttention)
            XCTAssertTrue(attn.showsTurnOff, "access=\(access)")
        }
        let albumHold = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .listed, document: enabledDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "needs_attention", substate: "album_contract_error"),
            lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertTrue(albumHold.showsTurnOff)

        // Journal too old on scanning/choose forces .readyToSetUp -> showsTurnOff MUST be false
        let scanTooOld = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .notListed, document: scanningDoc,
            isScanning: true, scanChecked: 10, scanTotal: 50, journal: nil, lastPromptResult: nil,
            vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(scanTooOld.sourceState, .readyToSetUp)
        XCTAssertFalse(scanTooOld.showsTurnOff)

        let chooseTooOld = PhotosLibraryViewState.resolve(
            paired: true, access: .full, capability: .notListed, document: enabledDoc,
            isScanning: false, scanChecked: 0, scanTotal: 0,
            journal: Self.summary(state: "setting_up", substate: "choose", range: nil),
            lastPromptResult: nil, vocabulary: self.vocab, now: now
        )
        XCTAssertEqual(chooseTooOld.sourceState, .readyToSetUp)
        XCTAssertFalse(chooseTooOld.showsTurnOff)
    }

    func testTurnOffMidScanUnwindsStrictlyBeforeTurnOffAndBlocksConcurrentForeground() async {
        let (dir, store) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let media = FakePhotosMedia()
        media.scanRows = [makeSampleAssetRow(id: "a1")]
        let transport = FakePhotosTransport()
        let offSummary = Self.summary(state: "off", substate: "off", range: nil, total: 0, arrived: 0, inJournal: 0)
        transport.dashboardSummary = offSummary
        transport.turnOffSummary = offSummary
        let scanGate = AsyncGate()
        transport.onScanStart = { _ in
            await scanGate.enterAndWait()
            transport.eventLog.append("scan_start_done")
        }
        let outbox = FakePhotosOutbox()
        outbox.heldIDs = ["staged-1"]

        let engine = PhotosLibraryEngine(
            media: media, store: store, transport: transport, outbox: outbox,
            discoveryTiming: PhotosDiscoveryTiming(batchRetryDelays: [])
        )
        engine.isPaired = { true }

        let scanTask = Task { await engine.enableAndScan() }
        await scanGate.waitUntilEntered()
        XCTAssertTrue(engine.isScanning)

        // Start turnOff while postScanStart is in flight on the wire.
        let turnOffTask = Task { await engine.turnOffWithJournalSync() }
        for _ in 0..<50 where outbox.clearQueuedCount == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }

        // Local state flips immediately, outbox is cleared, and postTurnOff waits for scan unwind.
        XCTAssertFalse(engine.document.enabled)
        XCTAssertTrue(engine.document.pendingJournalTurnOff)
        XCTAssertEqual(engine.viewState(vocabulary: self.vocab).sourceState, .off)
        XCTAssertFalse(engine.viewState(vocabulary: self.vocab).showsTurnOff)
        XCTAssertGreaterThanOrEqual(outbox.clearQueuedCount, 1)
        XCTAssertEqual(transport.turnOffCount, 0)

        // Concurrent foreground() and refreshJournalState() returning "off" must NOT bypass the
        // unwind barrier or clear pendingJournalTurnOff before postScanStart completes.
        await engine.foreground()
        _ = await engine.refreshJournalState()
        XCTAssertEqual(transport.turnOffCount, 0)
        XCTAssertTrue(engine.document.pendingJournalTurnOff)

        scanGate.release()
        let scanOK = await scanTask.value
        await turnOffTask.value

        XCTAssertFalse(scanOK)
        XCTAssertEqual(transport.turnOffCount, 1)
        XCTAssertTrue(transport.scanBatches.isEmpty)
        XCTAssertTrue(transport.scanFinishes.isEmpty)
        XCTAssertFalse(engine.document.pendingJournalTurnOff)
        XCTAssertEqual(engine.journalSummary?.state, "off")
        let doneIdx = transport.eventLog.firstIndex(of: "scan_start_done")
        let offIdx = transport.eventLog.firstIndex(of: "turn_off")
        XCTAssertNotNil(doneIdx)
        XCTAssertNotNil(offIdx)
        if let doneIdx, let offIdx {
            XCTAssertLessThan(doneIdx, offIdx, "postTurnOff must execute strictly after scan/start finishes")
        }
        engine.setForegroundActive(false)
    }

    func testBackgroundRefreshRunsNormalSyncReplaysTurnOffAndUnwindsForTurnOff() async {
        // (a) Normal enabled backgroundRefresh executes status, dashboard, and change sync.
        let (dir1, store1) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir1) }
        store1.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        store1.document.changeToken = Data([1])
        let media1 = FakePhotosMedia()
        media1.changeResults = [.delta(addedOrUpdated: [makeSampleAssetRow(id: "bg-1")], removedIDs: [], token: Data([2]))]
        let transport1 = FakePhotosTransport()
        transport1.dashboardSummary = Self.summary(state: "on", substate: "steady", total: 5, arrived: 5, inJournal: 5)
        let engine1 = PhotosLibraryEngine(
            media: media1, store: store1, transport: transport1,
            discoveryTiming: PhotosDiscoveryTiming(batchRetryDelays: [])
        )
        engine1.isPaired = { true }
        engine1.setForegroundActive(false)
        XCTAssertTrue(engine1.wantsBackgroundRefresh)
        let normalOK = await engine1.backgroundRefresh()
        XCTAssertTrue(normalOK)
        XCTAssertEqual(transport1.statuses.count, 1)
        XCTAssertGreaterThanOrEqual(transport1.dashboardFetchCount, 1)
        XCTAssertEqual(transport1.scanChanges.count, 1)

        // (b) Disabled with pendingJournalTurnOff: offline fails (returns false), online succeeds (returns true).
        let (dir2, store2) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir2) }
        store2.document = PhotosLibraryDocument(everEnabled: true, enabled: false, pendingJournalTurnOff: true)
        let media2 = FakePhotosMedia()
        let transport2 = FakePhotosTransport()
        transport2.turnOffError = URLError(.notConnectedToInternet)
        let engine2 = PhotosLibraryEngine(
            media: media2, store: store2, transport: transport2,
            discoveryTiming: PhotosDiscoveryTiming(batchRetryDelays: [])
        )
        engine2.isPaired = { true }
        engine2.setForegroundActive(false)
        XCTAssertTrue(engine2.wantsBackgroundRefresh)
        let offlineGrantOK = await engine2.backgroundRefresh()
        XCTAssertFalse(offlineGrantOK)
        XCTAssertTrue(engine2.document.pendingJournalTurnOff)

        transport2.turnOffError = nil
        transport2.turnOffSummary = Self.summary(state: "off", substate: "off", range: nil, total: 0, arrived: 0, inJournal: 0)
        let onlineGrantOK = await engine2.backgroundRefresh()
        XCTAssertTrue(onlineGrantOK)
        XCTAssertFalse(engine2.document.pendingJournalTurnOff)
        XCTAssertFalse(engine2.wantsBackgroundRefresh)

        // (c) turnOffWithJournalSync waits for an in-flight backgroundRefresh grant to finish before postTurnOff.
        let (dir3, store3) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir3) }
        store3.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let media3 = FakePhotosMedia()
        let transport3 = FakePhotosTransport()
        let grantGate = AsyncGate()
        let steady = Self.summary(state: "on", substate: "steady", total: 5, arrived: 5, inJournal: 5)
        transport3.onDashboardFetch = {
            await grantGate.enterAndWait()
            transport3.eventLog.append("grant_dashboard_done")
            return .ok(steady)
        }
        transport3.turnOffSummary = Self.summary(state: "off", substate: "off", range: nil, total: 0, arrived: 0, inJournal: 0)
        let engine3 = PhotosLibraryEngine(media: media3, store: store3, transport: transport3)
        engine3.isPaired = { true }
        engine3.setForegroundActive(false)

        let grantTask = Task { await engine3.backgroundRefresh() }
        await grantGate.waitUntilEntered()
        let turnOffTask = Task { await engine3.turnOffWithJournalSync() }
        await Task.yield()
        XCTAssertEqual(transport3.turnOffCount, 0, "must wait for grantRunning to exit")

        grantGate.release()
        _ = await grantTask.value
        await turnOffTask.value
        XCTAssertEqual(transport3.turnOffCount, 1)
        let grantDoneIdx = transport3.eventLog.firstIndex(of: "grant_dashboard_done")
        let offIdx = transport3.eventLog.firstIndex(of: "turn_off")
        if let grantDoneIdx, let offIdx {
            XCTAssertLessThan(grantDoneIdx, offIdx)
        }
    }

    func testCancelledTurnOffReturnsPromptlyWithoutStrandingAndPauseSendsDuringCopyPass() async {
        let (dir, store) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        let media = FakePhotosMedia()
        media.scanRows = [makeSampleAssetRow(id: "a1")]
        let transport = FakePhotosTransport()
        let scanGate = AsyncGate()
        transport.onScanStart = { _ in await scanGate.enterAndWait() }
        transport.turnOffSummary = Self.summary(state: "off", substate: "off", range: nil, total: 0, arrived: 0, inJournal: 0)
        let engine = PhotosLibraryEngine(
            media: media, store: store, transport: transport,
            discoveryTiming: PhotosDiscoveryTiming(batchRetryDelays: [])
        )
        engine.isPaired = { true }

        let scanTask = Task { await engine.enableAndScan() }
        await scanGate.waitUntilEntered()

        let turnOffTask = Task { await engine.turnOffWithJournalSync() }
        await Task.yield()
        turnOffTask.cancel()
        await turnOffTask.value
        // Returned promptly BEFORE scanGate was released, preserving pendingJournalTurnOff.
        XCTAssertTrue(engine.isScanning)
        XCTAssertTrue(engine.document.pendingJournalTurnOff)
        XCTAssertEqual(transport.turnOffCount, 0)

        // A foreground() call while isScanning is still true must schedule a retry rather than strand.
        await engine.foreground()
        XCTAssertNotNil(engine.lastScheduledDelay)
        XCTAssertEqual(transport.turnOffCount, 0)

        scanGate.release()
        _ = await scanTask.value
        await engine.foreground()
        XCTAssertEqual(transport.turnOffCount, 1)
        XCTAssertFalse(engine.document.pendingJournalTurnOff)
        engine.setForegroundActive(false)

        // Pause during an active copy pass still sends postPause immediately.
        let (dir2, store2) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir2) }
        store2.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let media2 = FakePhotosMedia()
        media2.exportResults["c1"] = .jpeg(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let transport2 = FakePhotosTransport()
        transport2.dashboardSummary = Self.summary(state: "on", substate: "bringing_in", total: 1, arrived: 0, inJournal: 0)
        transport2.wantedQueue = [
            .init(paused: false, range: "all", wanted: [.init(assetID: "c1", cloudID: nil, maxEdge: 512, capturedAt: nil, reasonKind: "keep")], remaining: 0),
        ]
        let copyGate = AsyncGate()
        transport2.copyReply = { _ in
            await copyGate.enterAndWait()
            return .received
        }
        let engine2 = PhotosLibraryEngine(media: media2, store: store2, transport: transport2)
        engine2.isPaired = { true }

        let copyTask = Task { await engine2.pollAndDeliverWantedCopies() }
        await copyGate.waitUntilEntered()
        XCTAssertTrue(engine2.isSyncingCopies)

        await engine2.pauseWithJournalSync()
        XCTAssertEqual(transport2.pauseCount, 1)

        copyGate.release()
        _ = await copyTask.value
        engine2.setForegroundActive(false)
    }

    func testColdLaunchOfflineTurnOffReplayNotListedHttp400404AndRestartEpoch() async {
        // Persist pendingJournalTurnOff on disk, then open a fresh engine (capability == .unknown).
        let (dir, seedStore) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        seedStore.document = PhotosLibraryDocument(everEnabled: true, enabled: false, pendingJournalTurnOff: true)
        seedStore.save()

        let store = PhotosLibraryStore(fileURL: seedStore.fileURL)
        let media = FakePhotosMedia()
        let transport = FakePhotosTransport()
        transport.capabilityResult = nil
        let engine = PhotosLibraryEngine(media: media, store: store, transport: transport)
        engine.isPaired = { true }
        XCTAssertEqual(engine.capability, .unknown)

        // Offline on cold launch -> schedules retry rather than stranding.
        await engine.foreground()
        XCTAssertTrue(engine.document.pendingJournalTurnOff)
        XCTAssertNotNil(engine.lastScheduledDelay)

        // Journal reports .notListed -> clears pendingJournalTurnOff and persists.
        transport.capabilityResult = false
        await engine.foreground()
        XCTAssertEqual(engine.capability, .notListed)
        XCTAssertFalse(engine.document.pendingJournalTurnOff)
        XCTAssertFalse(engine.wantsBackgroundRefresh)
        let reloaded = PhotosLibraryStore(fileURL: seedStore.fileURL)
        XCTAssertFalse(reloaded.document.pendingJournalTurnOff)
        engine.setForegroundActive(false)

        // Fresh engine online replay -> postTurnOff runs before status/dashboard and arms no 60s timer.
        let (dir2, seedStore2) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir2) }
        seedStore2.document = PhotosLibraryDocument(everEnabled: true, enabled: false, pendingJournalTurnOff: true)
        seedStore2.save()
        let store2 = PhotosLibraryStore(fileURL: seedStore2.fileURL)
        let transport2 = FakePhotosTransport()
        transport2.turnOffSummary = Self.summary(state: "off", substate: "off", range: nil, total: 0, arrived: 0, inJournal: 0)
        transport2.dashboardSummary = transport2.turnOffSummary
        let engine2 = PhotosLibraryEngine(media: FakePhotosMedia(), store: store2, transport: transport2)
        engine2.isPaired = { true }
        await engine2.foreground()
        XCTAssertFalse(engine2.document.pendingJournalTurnOff)
        XCTAssertNil(engine2.lastScheduledDelay, "disabled engine after turn-off must not arm 60s idle poll")
        let offIdx = transport2.eventLog.firstIndex(of: "turn_off")
        let statusIdx = transport2.eventLog.firstIndex(of: "status")
        XCTAssertNotNil(offIdx)
        XCTAssertNotNil(statusIdx)
        if let offIdx, let statusIdx { XCTAssertLessThan(offIdx, statusIdx) }
        engine2.setForegroundActive(false)

        // HTTP 400 (not set up / already off) clears pendingJournalTurnOff cleanly.
        let (dir3, store3) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir3) }
        store3.document = PhotosLibraryDocument(everEnabled: true, enabled: false, pendingJournalTurnOff: true)
        let transport3 = FakePhotosTransport()
        transport3.turnOffError = PhotosLibraryTransportError.httpStatus(400)
        transport3.dashboardSummary = Self.summary(state: "ready_to_set_up", substate: "ready", range: nil, total: 0, arrived: 0, inJournal: 0)
        let engine3 = PhotosLibraryEngine(media: FakePhotosMedia(), store: store3, transport: transport3)
        engine3.isPaired = { true }
        await engine3.foreground()
        XCTAssertFalse(engine3.document.pendingJournalTurnOff)
        XCTAssertNil(engine3.lastError)
        engine3.setForegroundActive(false)

        // HTTP 404 clears pendingJournalTurnOff, marks .notListed, and stops before postStatus.
        let (dir4, store4) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir4) }
        store4.document = PhotosLibraryDocument(everEnabled: true, enabled: false, pendingJournalTurnOff: true)
        let transport4 = FakePhotosTransport()
        transport4.turnOffError = PhotosLibraryTransportError.httpStatus(404)
        let engine4 = PhotosLibraryEngine(media: FakePhotosMedia(), store: store4, transport: transport4)
        engine4.isPaired = { true }
        await engine4.foreground()
        XCTAssertFalse(engine4.document.pendingJournalTurnOff)
        XCTAssertEqual(engine4.capability, .notListed)
        XCTAssertTrue(transport4.statuses.isEmpty)
        engine4.setForegroundActive(false)

        // restartFirstSetup while postTurnOff is in flight and returns 404 must not corrupt new pairing.
        let (dir5, store5) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir5) }
        store5.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let transport5 = FakePhotosTransport()
        let offGate = AsyncGate()
        transport5.onTurnOff = {
            await offGate.enterAndWait()
            throw PhotosLibraryTransportError.httpStatus(404)
        }
        let engine5 = PhotosLibraryEngine(media: FakePhotosMedia(), store: store5, transport: transport5)
        engine5.isPaired = { true }
        let offTask = Task { await engine5.turnOffWithJournalSync() }
        await offGate.waitUntilEntered()
        engine5.restartFirstSetup()
        offGate.release()
        await offTask.value
        XCTAssertEqual(engine5.capability, .unknown)
        XCTAssertNil(engine5.lastError)
        engine5.setForegroundActive(false)
    }

    func testReEnableClearsCachedOffFlushesPendingTurnOffAndRespectsCancelAndAccessRace() async {
        // (a) Cached journalSummary "off" + overlapping refreshJournalState("off") stays .enrolling & showsTurnOff during scan.
        let (dir1, store1) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir1) }
        let offSummary = Self.summary(state: "off", substate: "off", range: nil, total: 0, arrived: 0, inJournal: 0)
        store1.document = PhotosLibraryDocument(everEnabled: true, enabled: false, lastDashboard: offSummary)
        let media1 = FakePhotosMedia()
        media1.scanRows = [makeSampleAssetRow(id: "a1")]
        let transport1 = FakePhotosTransport()
        transport1.dashboardSummary = offSummary
        let chooseSummary = Self.summary(state: "setting_up", substate: "choose", range: nil)
        let startGate = AsyncGate()
        transport1.onScanStart = { _ in
            await startGate.enterAndWait()
            transport1.dashboardSummary = chooseSummary
        }
        let engine1 = PhotosLibraryEngine(
            media: media1, store: store1, transport: transport1,
            discoveryTiming: PhotosDiscoveryTiming(batchRetryDelays: [])
        )
        engine1.isPaired = { true }
        XCTAssertEqual(engine1.viewState(vocabulary: self.vocab).sourceState, .off)

        let reEnableTask = Task { await engine1.enableAndScan() }
        await startGate.waitUntilEntered()
        let midScanView = engine1.viewState(vocabulary: self.vocab)
        XCTAssertEqual(midScanView.sourceState, .enrolling)
        XCTAssertTrue(midScanView.showsTurnOff)

        // Overlapping refreshJournalState returning stale "off" must not revert view or abort scan.
        _ = await engine1.refreshJournalState()
        let afterRefreshView = engine1.viewState(vocabulary: self.vocab)
        XCTAssertEqual(afterRefreshView.sourceState, .enrolling)
        XCTAssertTrue(afterRefreshView.showsTurnOff)
        XCTAssertTrue(engine1.document.enabled)

        startGate.release()
        let reEnableOK = await reEnableTask.value
        XCTAssertTrue(reEnableOK)
        XCTAssertTrue(engine1.document.enabled)
        XCTAssertTrue(engine1.document.scanComplete)
        engine1.setForegroundActive(false)

        // (b) Re-enable after offline turn-off flushes postTurnOff strictly BEFORE postScanStart(activate: true).
        let (dir2, store2) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir2) }
        store2.document = PhotosLibraryDocument(everEnabled: true, enabled: false, pendingJournalTurnOff: true)
        let media2 = FakePhotosMedia()
        media2.scanRows = [makeSampleAssetRow(id: "a1")]
        let transport2 = FakePhotosTransport()
        transport2.turnOffSummary = offSummary
        transport2.dashboardSummary = Self.summary(state: "setting_up", substate: "choose", range: nil)
        let engine2 = PhotosLibraryEngine(media: media2, store: store2, transport: transport2)
        engine2.isPaired = { true }
        let ok2 = await engine2.enableAndScan()
        XCTAssertTrue(ok2)
        let offIdx2 = transport2.eventLog.firstIndex(of: "turn_off")
        let startIdx2 = transport2.eventLog.firstIndex(of: "scan_start")
        XCTAssertNotNil(offIdx2)
        XCTAssertNotNil(startIdx2)
        if let offIdx2, let startIdx2 { XCTAssertLessThan(offIdx2, startIdx2) }
        engine2.setForegroundActive(false)

        // (c) Cancelling enableAndScan while waiting on unwinding turnOffWithJournalSync never drops postTurnOff.
        let (dir3, store3) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir3) }
        let media3 = FakePhotosMedia()
        media3.scanRows = [makeSampleAssetRow(id: "a1")]
        let transport3 = FakePhotosTransport()
        let gate3 = AsyncGate()
        transport3.onScanStart = { _ in await gate3.enterAndWait() }
        transport3.turnOffSummary = offSummary
        let engine3 = PhotosLibraryEngine(
            media: media3, store: store3, transport: transport3,
            discoveryTiming: PhotosDiscoveryTiming(batchRetryDelays: [])
        )
        engine3.isPaired = { true }
        let scan3 = Task { await engine3.enableAndScan() }
        await gate3.waitUntilEntered()
        let off3 = Task { await engine3.turnOffWithJournalSync() }
        await Task.yield()
        let checksBefore = transport3.capabilityCheckCount
        let enable3 = Task { await engine3.enableAndScan() }
        for _ in 0..<50 where transport3.capabilityCheckCount == checksBefore {
            try? await Task.sleep(for: .milliseconds(5))
        }
        await Task.yield()
        enable3.cancel()
        let enable3Res = await enable3.value
        XCTAssertFalse(enable3Res)
        gate3.release()
        _ = await scan3.value
        await off3.value
        XCTAssertEqual(transport3.turnOffCount, 1)
        XCTAssertFalse(engine3.document.enabled)
        engine3.setForegroundActive(false)

        // (d) turnOffWithJournalSync during requestPhotosAccess aborts enableAndScan.
        let (dir4, store4) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir4) }
        let media4 = FakePhotosMedia()
        media4.currentAccess = .notDetermined
        let accessGate = AsyncGate()
        media4.requestAccessHook = {
            await accessGate.enterAndWait()
            return .full
        }
        let transport4 = FakePhotosTransport()
        transport4.turnOffSummary = offSummary
        let engine4 = PhotosLibraryEngine(media: media4, store: store4, transport: transport4)
        engine4.isPaired = { true }
        let enable4 = Task { await engine4.enableAndScan() }
        await accessGate.waitUntilEntered()
        await engine4.turnOffWithJournalSync()
        accessGate.release()
        let ok4 = await enable4.value
        XCTAssertFalse(ok4)
        XCTAssertFalse(engine4.document.enabled)
        XCTAssertTrue(transport4.scanStarts.isEmpty)
        engine4.setForegroundActive(false)
    }

    func testJournalSideTurnOffMidScanAndDeltaDisablesCleanlyWhileReal400RecordsError() async {
        let offSummary = Self.summary(state: "off", substate: "off", range: nil, total: 0, arrived: 0, inJournal: 0)
        let onSummary = Self.summary(state: "on", substate: "steady", total: 5, arrived: 5, inJournal: 5)

        // 1. scan/batch HTTP 400 when journal is off -> clean disable, zero errors, clears outbox.
        let (dir1, store1) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir1) }
        let media1 = FakePhotosMedia()
        media1.scanRows = [makeSampleAssetRow(id: "a1")]
        let transport1 = FakePhotosTransport()
        transport1.scanBatchError = PhotosLibraryTransportError.httpStatus(400)
        transport1.dashboardSummary = offSummary
        let outbox1 = FakePhotosOutbox()
        outbox1.heldIDs = ["q1"]
        let engine1 = PhotosLibraryEngine(
            media: media1, store: store1, transport: transport1, outbox: outbox1,
            discoveryTiming: PhotosDiscoveryTiming(batchRetryDelays: [])
        )
        engine1.isPaired = { true }
        let ok1 = await engine1.enableAndScan()
        XCTAssertFalse(ok1)
        XCTAssertFalse(engine1.document.enabled)
        XCTAssertNil(engine1.document.discoveryError)
        XCTAssertEqual(engine1.document.discoveryFailureCount, 0)
        XCTAssertGreaterThanOrEqual(outbox1.clearQueuedCount, 1)
        engine1.setForegroundActive(false)

        // 2. scan/finish HTTP 400 when journal is off -> clean disable, zero errors.
        let (dir2, store2) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir2) }
        let media2 = FakePhotosMedia()
        media2.scanRows = [makeSampleAssetRow(id: "a1")]
        let transport2 = FakePhotosTransport()
        transport2.scanFinishError = PhotosLibraryTransportError.httpStatus(400)
        transport2.dashboardSummary = offSummary
        let engine2 = PhotosLibraryEngine(
            media: media2, store: store2, transport: transport2,
            discoveryTiming: PhotosDiscoveryTiming(batchRetryDelays: [])
        )
        engine2.isPaired = { true }
        let ok2 = await engine2.enableAndScan()
        XCTAssertFalse(ok2)
        XCTAssertFalse(engine2.document.enabled)
        XCTAssertNil(engine2.document.discoveryError)
        engine2.setForegroundActive(false)

        // 3. scan/changes HTTP 400 and 409 when journal is off -> clean disable, zero recovery scan.
        for status in [400, 409] {
            let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
            let (dir, engine, media, transport) = self.makeChangesEngine(clock: clock)
            defer { try? FileManager.default.removeItem(at: dir) }
            transport.scanChangesError = PhotosLibraryTransportError.httpStatus(status)
            transport.dashboardSummary = offSummary
            await self.runChangePass(engine, media, id: "chg-\(status)")
            XCTAssertFalse(engine.document.enabled, "status=\(status)")
            XCTAssertNil(engine.document.discoveryError, "status=\(status)")
            XCTAssertTrue(transport.scanStarts.isEmpty, "status=\(status) must not trigger recovery scan")
            engine.setForegroundActive(false)
        }

        // 4. Negative twin: HTTP 400 while journal stays "on" MUST still record discoveryError.
        let clock = ClockBox(Date(timeIntervalSince1970: 1_796_600_000))
        let (dirNeg, engineNeg, mediaNeg, transportNeg) = self.makeChangesEngine(clock: clock)
        defer { try? FileManager.default.removeItem(at: dirNeg) }
        transportNeg.scanChangesError = PhotosLibraryTransportError.httpStatus(400)
        transportNeg.dashboardSummary = onSummary
        await self.runChangePass(engineNeg, mediaNeg, id: "real-400")
        XCTAssertTrue(engineNeg.document.enabled)
        XCTAssertEqual(engineNeg.document.discoveryError, "scan_changes:http_400")
        XCTAssertEqual(engineNeg.document.discoveryFailureCount, 1)
        engineNeg.setForegroundActive(false)
    }

    func testOverlappingTurnOffWhilePostTurnOffInFlightWaitsAndDoesNotStrand() async {
        let (dir, store) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        let offSummary = Self.summary(state: "off", substate: "off", range: nil, total: 0, arrived: 0, inJournal: 0)
        let transport = FakePhotosTransport()
        let firstTurnOffGate = AsyncGate()
        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func next() -> Int { self.lock.withLock { self.value += 1; return self.value } }
        }
        let callCounter = CounterBox()
        transport.onTurnOff = {
            if callCounter.next() == 1 {
                await firstTurnOffGate.enterAndWait()
                return offSummary
            }
            return offSummary
        }
        let engine = PhotosLibraryEngine(media: FakePhotosMedia(), store: store, transport: transport)
        engine.isPaired = { true }

        let first = Task { await engine.turnOffWithJournalSync() }
        await firstTurnOffGate.waitUntilEntered()
        XCTAssertEqual(transport.turnOffCount, 1)

        // Second overlapping turnOff bumps pairingEpoch while first postTurnOff is in flight;
        // it must wait for sendingTurnOff to exit and then deliver rather than stranding pendingJournalTurnOff.
        let second = Task { await engine.turnOffWithJournalSync() }
        await Task.yield()
        XCTAssertEqual(transport.turnOffCount, 1)

        firstTurnOffGate.release()
        await first.value
        await second.value

        XCTAssertEqual(transport.turnOffCount, 2)
        XCTAssertFalse(engine.document.pendingJournalTurnOff)
        XCTAssertEqual(engine.journalSummary?.state, "off")
        engine.setForegroundActive(false)
    }

    func testTurnOffWaitsForInlineSyncOnceChangePassAndSupersededEnableDoesNotScheduleOrWipeActivation() async {
        // 1. turnOffWithJournalSync waits for syncOnce(inlineChanges: true) while postScanChanges
        // is in flight (isHandlingLibraryChange == true, isSyncingCopies == false, changeLoopTask == nil).
        let (dir1, store1) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir1) }
        store1.document = PhotosLibraryDocument(everEnabled: true, enabled: true, scanComplete: true)
        store1.document.changeToken = Data([1])
        let media1 = FakePhotosMedia()
        media1.changeResults = [.delta(addedOrUpdated: [makeSampleAssetRow(id: "inline-1")], removedIDs: [], token: Data([2]))]
        let transport1 = FakePhotosTransport()
        let offSummary = Self.summary(state: "off", substate: "off", range: nil, total: 0, arrived: 0, inJournal: 0)
        transport1.turnOffSummary = offSummary
        let changeGate = AsyncGate()
        transport1.onScanChangesAsync = {
            await changeGate.enterAndWait()
            transport1.eventLog.append("inline_changes_done")
        }
        let engine1 = PhotosLibraryEngine(media: media1, store: store1, transport: transport1)
        engine1.isPaired = { true }

        let inlineTask = Task { await engine1.syncOnce(inlineChanges: true) }
        await changeGate.waitUntilEntered()

        let offTask = Task { await engine1.turnOffWithJournalSync() }
        await Task.yield()
        XCTAssertEqual(transport1.turnOffCount, 0)

        changeGate.release()
        await inlineTask.value
        await offTask.value
        XCTAssertEqual(transport1.turnOffCount, 1)
        XCTAssertFalse(engine1.document.pendingJournalTurnOff)
        if let doneIdx = transport1.eventLog.firstIndex(of: "inline_changes_done"),
           let offIdx = transport1.eventLog.firstIndex(of: "turn_off")
        {
            XCTAssertLessThan(doneIdx, offIdx)
        }
        engine1.setForegroundActive(false)

        // 2. If turnOff runs while enableAndScan is suspended inside post-scan refreshJournalState(),
        // enableAndScan must return false and not arm a 5s timer.
        let (dir2, store2) = self.makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir2) }
        let media2 = FakePhotosMedia()
        media2.scanRows = [makeSampleAssetRow(id: "a1")]
        let transport2 = FakePhotosTransport()
        transport2.turnOffSummary = offSummary
        let chooseSummary = Self.summary(state: "setting_up", substate: "choose", range: nil)
        let refreshGate = AsyncGate()
        transport2.onDashboardFetch = {
            await refreshGate.enterAndWait()
            return .ok(chooseSummary)
        }
        let engine2 = PhotosLibraryEngine(media: media2, store: store2, transport: transport2)
        engine2.isPaired = { true }

        let enableTask = Task { await engine2.enableAndScan() }
        await refreshGate.waitUntilEntered()
        // Scan already finished; turnOff runs while post-scan refreshJournalState is suspended.
        await engine2.turnOffWithJournalSync()
        refreshGate.release()
        let enableRes = await enableTask.value
        XCTAssertFalse(enableRes)
        XCTAssertNil(engine2.lastScheduledDelay)
        engine2.setForegroundActive(false)
    }

}
