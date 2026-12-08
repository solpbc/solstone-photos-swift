// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstonePhotosCore
import XCTest

final class FolderPhotoContractTests: XCTestCase {
    private struct FolderFixtureSection: Decodable {
        let candidates: [FolderPhotoCandidate]
    }

    private struct FullFixtureBundle: Decodable {
        let folderSelectionFixtures: [String: FolderFixtureSection]
        let pixelReceiptAcks: [PhotoPixelReceiptAck]
        let statusSnapshots: [PhotoCollectionStatus]
        let metadataAcks: [PhotoMetadataAck]
        let nonCopyReports: [PhotoNonCopyReport]
        let wantedItems: [PhotoWantedContractItem]

        enum CodingKeys: String, CodingKey {
            case folderSelectionFixtures = "folder_selection_fixtures"
            case pixelReceiptAcks = "pixel_receipt_acks"
            case statusSnapshots = "status_snapshots"
            case metadataAcks = "metadata_acks"
            case nonCopyReports = "non_copy_reports"
            case wantedItems = "wanted_items"
        }
    }

    private func loadFullFixtures() throws -> FullFixtureBundle {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "photo-collections", withExtension: "json"))
        return try JSONDecoder().decode(FullFixtureBundle.self, from: Data(contentsOf: url))
    }

    func testRoundTripsAllFolderSectionsFromPhotoCollectionsFixture() throws {
        let bundle = try self.loadFullFixtures()
        XCTAssertEqual(bundle.folderSelectionFixtures.count, 2)
        XCTAssertEqual(bundle.pixelReceiptAcks.count, 5)
        XCTAssertEqual(bundle.statusSnapshots.count, 3)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for (name, section) in bundle.folderSelectionFixtures {
            XCTAssertFalse(section.candidates.isEmpty, "Empty section \(name)")
            for cand in section.candidates {
                try cand.validate()
            }
            let rt = try decoder.decode([FolderPhotoCandidate].self, from: encoder.encode(section.candidates))
            XCTAssertEqual(rt, section.candidates, "Candidate round-trip mismatch in \(name)")
        }

        let rtAcks = try decoder.decode([PhotoPixelReceiptAck].self, from: encoder.encode(bundle.pixelReceiptAcks))
        XCTAssertEqual(rtAcks, bundle.pixelReceiptAcks)
        XCTAssertEqual(rtAcks.map(\.clientClass), [.delivered, .delivered, .notWanted, .hold, .attention])
        XCTAssertTrue(rtAcks[0].clientClass.releasesPendingPixel)
        XCTAssertTrue(rtAcks[2].clientClass.releasesPendingPixel)
        XCTAssertFalse(rtAcks[3].clientClass.releasesPendingPixel)
        XCTAssertFalse(rtAcks[4].clientClass.releasesPendingPixel)

        let rtStatuses = try decoder.decode([PhotoCollectionStatus].self, from: encoder.encode(bundle.statusSnapshots))
        XCTAssertEqual(rtStatuses, bundle.statusSnapshots)

        // Snapshot 1: folder awaiting range with 17 uncovered historical photos.
        let folder1 = FolderPhotoStatusSummary(status: rtStatuses[1])
        XCTAssertEqual(folder1.collectionDeviceCID, "cid-linux-a")
        XCTAssertEqual(folder1.state, "ready_to_set_up")
        XCTAssertEqual(folder1.substate, "awaiting_range")
        XCTAssertTrue(folder1.hasUncoveredPhotoHistory)
        XCTAssertFalse(folder1.isPhotoHistoryOptedIn)

        // Snapshot 2: mixed folder with recognized Google Takeout export & offline volume attention.
        let folder2 = FolderPhotoStatusSummary(status: rtStatuses[2])
        XCTAssertEqual(folder2.collectionDeviceCID, "cid-linux-a")
        XCTAssertEqual(folder2.attentionCode, "folder_unavailable")
        XCTAssertEqual(folder2.recognizedExport?.kind, "google_takeout")
        XCTAssertEqual(folder2.counts.selectedOriginals, 4)
        XCTAssertTrue(folder2.hasUncoveredPhotoHistory)
    }

    func testRouteEnvelopesConfigureUnwrappedVsScanFinishWrappedAndRangeSpec() throws {
        let bundle = try self.loadFullFixtures()
        let status = bundle.statusSnapshots[1]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        // Configure returns unwrapped PhotoCollectionStatus directly.
        let bareData = try encoder.encode(status)
        let bareObj = try XCTUnwrap(JSONSerialization.jsonObject(with: bareData) as? [String: Any])
        XCTAssertNil(bareObj["ok"])
        XCTAssertEqual(try decoder.decode(PhotoCollectionStatus.self, from: bareData), status)

        // scan/finish, scan/changes, and status wrap under {ok, status}.
        let finishResp = FolderPhotoScanFinishResponse(ok: true, selectionRevision: "srev-1", status: status)
        let finishData = try encoder.encode(finishResp)
        let finishObj = try XCTUnwrap(JSONSerialization.jsonObject(with: finishData) as? [String: Any])
        XCTAssertEqual(finishObj["ok"] as? Bool, true)
        XCTAssertNotNil(finishObj["status"])
        XCTAssertEqual(try decoder.decode(FolderPhotoScanFinishResponse.self, from: finishData), finishResp)

        // RangeSpec presets serialize as strings; custom serializes as object.
        XCTAssertEqual(String(decoding: try encoder.encode(PhotoRangeSpec.newOnly), as: UTF8.self), "\"none\"")
        XCTAssertEqual(String(decoding: try encoder.encode(PhotoRangeSpec.days30), as: UTF8.self), "\"30d\"")
        XCTAssertEqual(String(decoding: try encoder.encode(PhotoRangeSpec.year1), as: UTF8.self), "\"1y\"")
        let custom = PhotoRangeSpec.custom(since: "2026-12-08", until: nil)
        let customData = try encoder.encode(custom)
        let customObj = try XCTUnwrap(JSONSerialization.jsonObject(with: customData) as? [String: Any])
        XCTAssertEqual(customObj["since"] as? String, "2026-12-08")
        XCTAssertNil(customObj["until"])
        XCTAssertEqual(try decoder.decode(PhotoRangeSpec.self, from: customData), custom)
    }

    func testNegativeGuardsRejectMalformedAcksCandidatesAndExtensions() throws {
        let decoder = JSONDecoder()

        // MetadataAck rejecting releases_pending_pixels = true or wrong ack_kind.
        let badMetaReleases = Data("""
        {"ack_kind":"metadata_activity","collection":{"kind":"folder","device_cid":"cid-1","folder_id":"photos-1"},"events_accepted":1,"pending_pixels_remaining":2,"releases_pending_pixels":true,"segment":{"day":"20261208","stream":"folder","segment":"120000_300"}}
        """.utf8)
        XCTAssertThrowsError(try decoder.decode(PhotoMetadataAck.self, from: badMetaReleases))

        let badMetaWrapped = Data("""
        {"status":"ok","metadata_ack":{"ack_kind":"metadata_activity","collection":{"kind":"folder","device_cid":"cid-1","folder_id":"photos-1"},"events_accepted":1,"pending_pixels_remaining":2,"releases_pending_pixels":true,"segment":{"day":"20261208","stream":"folder","segment":"120000_300"}}}
        """.utf8)
        XCTAssertThrowsError(try FolderPhotoIngestAckParser.parseMetadataAck(from: badMetaWrapped))

        // PixelReceiptAck negative twins: wrong ack_kind, empty candidate_id, empty wanted_revision, invalid collection.
        for badJSON in [
            """
            {"ack_kind":"wrong","collection":{"kind":"folder","device_cid":"cid-1","folder_id":"photos-1"},"candidate_id":"fp-1","wanted_revision":"wrev-1","client_class":"delivered"}
            """,
            """
            {"ack_kind":"pixel_receipt","collection":{"kind":"folder","device_cid":"cid-1","folder_id":"photos-1"},"candidate_id":"  ","wanted_revision":"wrev-1","client_class":"delivered"}
            """,
            """
            {"ack_kind":"pixel_receipt","collection":{"kind":"folder","device_cid":"cid-1","folder_id":"photos-1"},"candidate_id":"fp-1","wanted_revision":"","client_class":"delivered"}
            """,
            """
            {"ack_kind":"pixel_receipt","collection":{"kind":"folder","device_cid":"","folder_id":"photos-1"},"candidate_id":"fp-1","wanted_revision":"wrev-1","client_class":"delivered"}
            """,
            """
            {"ack_kind":"pixel_receipt","collection":{"kind":"folder","device_cid":"cid-1","folder_id":"photos-1"},"candidate_id":"fp-1","wanted_revision":"wrev-1","client_class":"unknown_class"}
            """,
        ] {
            XCTAssertThrowsError(try decoder.decode(PhotoPixelReceiptAck.self, from: Data(badJSON.utf8)), "Should reject \(badJSON)")
        }

        // Candidate validation negative twins.
        let base = FolderPhotoCandidate(candidateID: "fp-1", itemID: "fp-1", relativePath: "a/b.jpg")
        try base.validate()

        var badSHA = base; badSHA.senderOriginalSHA256 = "ABCDEF"
        XCTAssertThrowsError(try badSHA.validate())

        var badTraversal = base; badTraversal.relativePath = "../secret.jpg"
        XCTAssertThrowsError(try badTraversal.validate())

        var badLeadingSlash = base; badLeadingSlash.relativePath = "/abs/a.jpg"
        XCTAssertThrowsError(try badLeadingSlash.validate())

        var badMedia = base; badMedia.mediaType = "pdf"
        XCTAssertThrowsError(try badMedia.validate())

        var badLat = base; badLat.location = PhotoCandidateLocation(latitude: 91.0, longitude: 0)
        XCTAssertThrowsError(try badLat.validate())

        var badNaN = base; badNaN.location = PhotoCandidateLocation(latitude: .nan, longitude: 0)
        XCTAssertThrowsError(try badNaN.validate())

        // Original submitted filename & MIME mapping.
        for (ext, expected) in [
            ("jpg", "photo_original.jpg"),
            (".JPEG", "photo_original.jpeg"),
            ("png", "photo_original.png"),
            ("webp", "photo_original.webp"),
            ("GIF", "photo_original.gif"),
        ] {
            XCTAssertEqual(FolderPhotoWire.originalSubmittedFilename(extension: ext), expected)
        }
        for rejected in ["heic", "heif", "tif", "tiff", "bmp", "cr2", "pdf", ""] {
            XCTAssertNil(FolderPhotoWire.originalSubmittedFilename(extension: rejected), "Must reject \(rejected)")
        }
        XCTAssertEqual(FolderPhotoWire.mimeType(forSubmittedFilename: "library_photo.jpg"), "image/jpeg")
        XCTAssertEqual(FolderPhotoWire.mimeType(forSubmittedFilename: "photo_original.png"), "image/png")
        XCTAssertEqual(FolderPhotoWire.mimeType(forSubmittedFilename: "photo_original.webp"), "image/webp")
        XCTAssertEqual(FolderPhotoWire.mimeType(forSubmittedFilename: "photo_original.gif"), "image/gif")
        XCTAssertEqual(FolderPhotoWire.mimeType(forSubmittedFilename: "photo_original.heic"), "application/octet-stream")
    }

    func testHasUncoveredHistoryPhotoHistoryOptedInAndControlsPolicyMatrix() {
        let folderRef = PhotoCollectionRef.folder(deviceCID: "cid-apple-1", folderID: "trips-1")

        // 1. range=none with 1 post-opt-in photo and 0 older photos: covered=false, deltaPhotos=0, photos=1.
        // Must NOT trigger hasUncoveredPhotoHistory (no misleading "+0 photos" CTA).
        let postOptInOnlyStatus = PhotoCollectionStatus(
            collection: folderRef,
            state: "on",
            substate: "steady",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(scannedTotal: 1, selected: 1, received: 1, inJournal: 1),
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: true, photos: 0),
                "30d": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 0, photos: 1),
                "all": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 0, photos: 1),
            ]
        )
        let postOptInSummary = FolderPhotoStatusSummary(status: postOptInOnlyStatus)
        XCTAssertFalse(postOptInSummary.hasUncoveredPhotoHistory)
        XCTAssertFalse(postOptInSummary.isPhotoHistoryOptedIn)

        // Fresh folder explicitly set to new-photos-only (range="none") EVEN WITH older uncovered
        // photos present in historyEstimates: olderPhotoHistoryScanned == false MUST prevent claiming
        // "older photos scanned" for BOTH zero selected and later nonzero counts.
        let freshZeroWithOlder = FolderPhotoStatusSummary(status: PhotoCollectionStatus(
            collection: folderRef,
            state: "on",
            substate: "steady",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(scannedTotal: 10, selected: 0, received: 0, inJournal: 0),
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: true),
                "30d": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 6, photos: 6),
            ]
        ))
        XCTAssertTrue(freshZeroWithOlder.hasUncoveredPhotoHistory)
        let freshZeroPolicy = FolderPhotoControlsPolicy(
            folderID: "trips-1",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: false,
            photoStatus: freshZeroWithOlder
        )
        XCTAssertFalse(freshZeroPolicy.showsActiveCounts)
        XCTAssertFalse(freshZeroPolicy.showsScanOlderPhotosAction)
        XCTAssertFalse(freshZeroPolicy.showsOlderPhotosScannedPrompt)
        XCTAssertFalse(freshZeroPolicy.showsReviewOlderPhotosInJournal)
        XCTAssertTrue(freshZeroPolicy.showsOpenInJournalAction)

        let freshNonzeroWithOlder = FolderPhotoStatusSummary(status: PhotoCollectionStatus(
            collection: folderRef,
            state: "on",
            substate: "steady",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(scannedTotal: 11, selected: 1, received: 1, inJournal: 1),
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: true),
                "30d": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 6, photos: 7),
            ]
        ))
        let freshNonzeroPolicy = FolderPhotoControlsPolicy(
            folderID: "trips-1",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: false,
            photoStatus: freshNonzeroWithOlder
        )
        XCTAssertTrue(freshNonzeroPolicy.showsActiveCounts)
        XCTAssertFalse(freshNonzeroPolicy.showsOlderPhotosScannedPrompt)
        XCTAssertFalse(freshNonzeroPolicy.showsReviewOlderPhotosInJournal)
        XCTAssertTrue(freshNonzeroPolicy.showsOpenInJournalAction)

        // 2. Actual scanOlderPhotoHistory on an existing opted-in folder (olderPhotoHistoryScanned == true):
        // Zero selected -> prompt shown; later nonzero arrival -> BOTH showsActiveCounts and prompt shown!
        let scannedZeroPolicy = FolderPhotoControlsPolicy(
            folderID: "trips-1",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: true,
            photoStatus: freshZeroWithOlder
        )
        XCTAssertFalse(scannedZeroPolicy.showsActiveCounts)
        XCTAssertFalse(scannedZeroPolicy.showsScanOlderPhotosAction)
        XCTAssertTrue(scannedZeroPolicy.showsOlderPhotosScannedPrompt)
        XCTAssertTrue(scannedZeroPolicy.showsReviewOlderPhotosInJournal)
        XCTAssertFalse(scannedZeroPolicy.showsOpenInJournalAction)
        XCTAssertEqual(scannedZeroPolicy.journalDetailPath, "/app/sources/folders/trips-1?device_cid=cid-apple-1")
        XCTAssertEqual(scannedZeroPolicy.journalHistoryReviewPath, "/app/sources/folders/trips-1?device_cid=cid-apple-1&action=history")

        let scannedNonzeroPolicy = FolderPhotoControlsPolicy(
            folderID: "trips-1",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: true,
            photoStatus: freshNonzeroWithOlder
        )
        XCTAssertTrue(scannedNonzeroPolicy.showsActiveCounts)
        XCTAssertTrue(scannedNonzeroPolicy.showsOlderPhotosScannedPrompt)
        XCTAssertTrue(scannedNonzeroPolicy.showsReviewOlderPhotosInJournal)

        // Initial choose state (substate == "choose") triggers showsChooseInitialRangeInJournal, NOT showsOlderPhotosScannedPrompt.
        let chooseStatus = FolderPhotoStatusSummary(status: PhotoCollectionStatus(
            collection: folderRef,
            state: "setting_up",
            substate: "choose",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(scannedTotal: 10, selected: 0, received: 0, inJournal: 0)
        ))
        let choosePolicy = FolderPhotoControlsPolicy(
            folderID: "trips-1",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            olderPhotoHistoryScanned: false,
            photoStatus: chooseStatus
        )
        XCTAssertTrue(choosePolicy.showsChooseInitialRangeInJournal)
        XCTAssertFalse(choosePolicy.showsOlderPhotosScannedPrompt)
        XCTAssertTrue(choosePolicy.showsReviewOlderPhotosInJournal)

        // 3. Narrow custom range (30d not covered, none not covered, shared_photo_path_active): isPhotoHistoryOptedIn == true.
        let narrowCustom = FolderPhotoStatusSummary(status: PhotoCollectionStatus(
            collection: folderRef,
            state: "on",
            substate: "steady",
            upgradeState: .sharedPhotoPathActive,
            historyEstimates: [
                "none": PhotoCollectionHistoryEstimate(covered: false),
                "30d": PhotoCollectionHistoryEstimate(covered: false, deltaPhotos: 4, photos: 5),
            ]
        ))
        XCTAssertTrue(narrowCustom.isPhotoHistoryOptedIn)

        // 4. Legacy journal (folder_photos absent/false) + fallback deep link when unhydrated.
        let legacyPolicy = FolderPhotoControlsPolicy(
            folderID: "trips-1",
            folderPhotosCapabilityListed: false,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: false,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: false,
            photoStatus: nil
        )
        XCTAssertTrue(legacyPolicy.showsLegacyPhotosKindOnly)
        XCTAssertFalse(legacyPolicy.showsSharedPhotoControls)
        XCTAssertEqual(legacyPolicy.journalDetailPath, "/app/sources/")
        XCTAssertEqual(legacyPolicy.journalHistoryReviewPath, "/app/sources/")

        // 5. Suggested interpretation from folder name only.
        XCTAssertEqual(FolderPhotoWire.suggestedInterpretation(forFolderName: "Camera Roll"), .personalPhotoCollection)
        XCTAssertEqual(FolderPhotoWire.suggestedInterpretation(forFolderName: "DCIM"), .personalPhotoCollection)
        XCTAssertEqual(FolderPhotoWire.suggestedInterpretation(forFolderName: "Project Notes"), .mixed)
    }

    func testSharedWireRequestBuildersEnforceMethodsPathsAndClamping() throws {
        // Status MUST be POST JSON with FolderPhotoStatusRequest (never GET query).
        let statusReq = try FolderPhotoWire.statusRequest(folderID: "photos-1")
        XCTAssertEqual(statusReq.method, "POST")
        XCTAssertEqual(statusReq.path, FolderPhotoWire.statusPath)
        XCTAssertEqual(statusReq.contentType, "application/json")
        let statusBody = try XCTUnwrap(statusReq.body)
        XCTAssertEqual(String(decoding: statusBody, as: UTF8.self), "{\"folder_id\":\"photos-1\"}")
        let decodedStatusReq = try JSONDecoder().decode(FolderPhotoStatusRequest.self, from: statusBody)
        XCTAssertEqual(decodedStatusReq.folderID, "photos-1")

        // Wanted MUST be GET query with limit clamped to 1...50 and percent-encoded folder_id.
        let wantedNormal = FolderPhotoWire.wantedRequest(folderID: "photos-1", limit: 12)
        XCTAssertEqual(wantedNormal.method, "GET")
        XCTAssertEqual(wantedNormal.path, "/app/devices/ingest/folder/photos/wanted?folder_id=photos-1&limit=12")
        XCTAssertNil(wantedNormal.body)
        XCTAssertNil(wantedNormal.contentType)

        XCTAssertEqual(
            FolderPhotoWire.wantedRequest(folderID: "photos-1", limit: 0).path,
            "/app/devices/ingest/folder/photos/wanted?folder_id=photos-1&limit=1"
        )
        XCTAssertEqual(
            FolderPhotoWire.wantedRequest(folderID: "photos-1", limit: 999).path,
            "/app/devices/ingest/folder/photos/wanted?folder_id=photos-1&limit=50"
        )
        XCTAssertEqual(
            FolderPhotoWire.wantedRequest(folderID: "a&b=c", limit: 5).path,
            "/app/devices/ingest/folder/photos/wanted?folder_id=a%26b%3Dc&limit=5"
        )

        // All remaining JSON routes use POST + application/json + canonical path.
        let startReq = try FolderPhotoWire.scanStartRequest(FolderPhotoScanStartRequest(folderID: "photos-1"))
        XCTAssertEqual(startReq.method, "POST")
        XCTAssertEqual(startReq.path, FolderPhotoWire.scanStartPath)
        XCTAssertEqual(startReq.contentType, "application/json")

        let batchReq = try FolderPhotoWire.scanBatchRequest(FolderPhotoScanBatchRequest(folderID: "photos-1", batchIndex: 0, candidates: []))
        XCTAssertEqual(batchReq.method, "POST")
        XCTAssertEqual(batchReq.path, FolderPhotoWire.scanBatchPath)

        let finishReq = try FolderPhotoWire.scanFinishRequest(FolderPhotoScanFinishRequest(folderID: "photos-1"))
        XCTAssertEqual(finishReq.method, "POST")
        XCTAssertEqual(finishReq.path, FolderPhotoWire.scanFinishPath)

        let changesReq = try FolderPhotoWire.scanChangesRequest(FolderPhotoScanChangesRequest(folderID: "photos-1"))
        XCTAssertEqual(changesReq.method, "POST")
        XCTAssertEqual(changesReq.path, FolderPhotoWire.scanChangesPath)

        let cfgReq = try FolderPhotoWire.configureRequest(FolderPhotoConfigureRequest(folderID: "photos-1", turnOff: true))
        XCTAssertEqual(cfgReq.method, "POST")
        XCTAssertEqual(cfgReq.path, FolderPhotoWire.configurePath)

        // Automatic conditional initial_range="none" serializes strictly as "initial_range" and omits
        // range, widen_range, and paused.
        let initialReq = try FolderPhotoWire.configureRequest(FolderPhotoConfigureRequest(
            folderID: "photos-1",
            initialRange: .newOnly
        ))
        let initialObj = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(initialReq.body)) as? [String: Any])
        XCTAssertEqual(initialObj["folder_id"] as? String, "photos-1")
        XCTAssertEqual(initialObj["initial_range"] as? String, "none")
        XCTAssertNil(initialObj["range"])
        XCTAssertNil(initialObj["widen_range"])
        XCTAssertNil(initialObj["paused"])

        // Older pre-15.10.0 journal fallback: when `initial_range: "none"` is ignored on an existing
        // opted-in folder with held-out history, `substate == "choose"` must keep explicit journal
        // review open (`showsChooseInitialRangeInJournal == true`) alongside `showsScanOlderPhotosAction`.
        let olderChooseStatus = FolderPhotoStatusSummary(status: PhotoCollectionStatus(
            collection: .folder(deviceCID: "cid-apple-1", folderID: "photos-1"),
            state: "setting_up",
            substate: "choose",
            upgradeState: .sharedPhotoPathActive,
            counts: PhotoCollectionCounts(scannedTotal: 0, selected: 0, inJournal: 0, available: 0),
            historyEstimates: [:]
        ))
        let olderChoosePolicy = FolderPhotoControlsPolicy(
            folderID: "photos-1",
            folderPhotosCapabilityListed: true,
            isSetup: false,
            kindsPhotosEnabled: true,
            photoPathOptedIn: true,
            photoHistoryOptedIn: false,
            hasHeldOutPhotoHistory: true,
            olderPhotoHistoryScanned: false,
            photoStatus: olderChooseStatus
        )
        XCTAssertTrue(olderChoosePolicy.showsChooseInitialRangeInJournal)
        XCTAssertTrue(olderChoosePolicy.showsReviewOlderPhotosInJournal)
        XCTAssertTrue(olderChoosePolicy.showsScanOlderPhotosAction)

        let ncReq = try FolderPhotoWire.nonCopyRequest(PhotoNonCopyReport(
            collection: .folder(deviceCID: "cid-1", folderID: "photos-1"),
            candidateID: "cand-1",
            wantedRevision: "w-1",
            status: .cloudWaiting
        ))
        XCTAssertEqual(ncReq.method, "POST")
        XCTAssertEqual(ncReq.path, FolderPhotoWire.nonCopyPath)
    }

    func testFolderPhotosCapabilityPredicateAcceptsOldOnlyNewOnlyOrBothAndRejectsNeither() throws {
        // Old-only explicit-test journals stay usable.
        XCTAssertTrue(PhotoCollectionContract.supportsFolderPhotos(capabilities: ["folder", "folder_photos"]))
        XCTAssertTrue(FolderPhotoWire.supportsCapability(["folder_photos"]))

        // New-only journals advertising only `folder_photos_v2` are accepted.
        XCTAssertTrue(PhotoCollectionContract.supportsFolderPhotos(capabilities: ["folder", "folder_photos_v2"]))
        XCTAssertTrue(FolderPhotoWire.supportsCapability(["folder_photos_v2"]))

        // Both markers advertised together.
        XCTAssertTrue(PhotoCollectionContract.supportsFolderPhotos(capabilities: ["folder", "folder_photos", "folder_photos_v2"]))
        XCTAssertTrue(FolderPhotoWire.supportsCapability(["folder_photos", "folder_photos_v2"]))

        // Neither marker (empty, unrelated capabilities, or near-miss names) is rejected.
        XCTAssertFalse(PhotoCollectionContract.supportsFolderPhotos(capabilities: []))
        XCTAssertFalse(FolderPhotoWire.supportsCapability(["folder", "photos_library_ingest", "photos_library_mac"]))
        XCTAssertFalse(FolderPhotoWire.supportsCapability(["folder_photos_v3", "folder_photos ", "folder_photo"]))

        // All scoped `/app/devices/ingest/folder/photos/*` wire requests carry `X-Solstone-Folder-Photos: 2`.
        let scopedRequests: [FolderPhotoWireRequest] = try [
            FolderPhotoWire.scanStartRequest(FolderPhotoScanStartRequest(folderID: "f1")),
            FolderPhotoWire.scanBatchRequest(FolderPhotoScanBatchRequest(folderID: "f1", scanID: "s1", batchIndex: 0, candidates: [])),
            FolderPhotoWire.scanFinishRequest(FolderPhotoScanFinishRequest(folderID: "f1", scanID: "s1")),
            FolderPhotoWire.scanChangesRequest(FolderPhotoScanChangesRequest(folderID: "f1")),
            FolderPhotoWire.statusRequest(folderID: "f1"),
            FolderPhotoWire.configureRequest(FolderPhotoConfigureRequest(folderID: "f1", initialRange: .newOnly)),
            FolderPhotoWire.wantedRequest(folderID: "f1", limit: 10),
            FolderPhotoWire.nonCopyRequest(PhotoNonCopyReport(
                collection: .folder(deviceCID: "cid-1", folderID: "f1"),
                candidateID: "cand-1",
                wantedRevision: "w-1",
                status: .cloudWaiting
            )),
        ]
        XCTAssertEqual(scopedRequests.count, 8)
        for req in scopedRequests {
            XCTAssertTrue(req.path.hasPrefix("/app/devices/ingest/folder/photos/"), "Unexpected path \(req.path)")
            XCTAssertEqual(req.headers["X-Solstone-Folder-Photos"], "2", "Missing v2 header on \(req.path)")
            XCTAssertEqual(req.headers[FolderPhotoWire.headerName], FolderPhotoWire.headerValue)
        }
    }

    func testConfigurePresenceAwareFacetEncodingDistinguishesOmittedNamedAndExplicitNull() throws {
        let decoder = JSONDecoder()

        // 1. Unchanged (facet == nil, clearFacet == false): JSON omits `"facet"` completely -> preserve.
        let omittedReq = try FolderPhotoWire.configureRequest(FolderPhotoConfigureRequest(
            folderID: "f1",
            keepOriginals: true
        ))
        let omittedBody = try XCTUnwrap(omittedReq.body)
        let omittedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: omittedBody) as? [String: Any])
        XCTAssertNil(omittedObj["facet"], "Unchanged facet must omit the `facet` key so journal preserves it")
        let decodedOmitted = try decoder.decode(FolderPhotoConfigureRequest.self, from: omittedBody)
        XCTAssertNil(decodedOmitted.facet)
        XCTAssertFalse(decodedOmitted.clearFacet)

        // 2. Named (`facet: "work"`): JSON encodes `"facet": "work"`.
        let namedReq = try FolderPhotoWire.configureRequest(FolderPhotoConfigureRequest(
            folderID: "f1",
            facet: "work"
        ))
        let namedBody = try XCTUnwrap(namedReq.body)
        let namedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: namedBody) as? [String: Any])
        XCTAssertEqual(namedObj["facet"] as? String, "work")
        let decodedNamed = try decoder.decode(FolderPhotoConfigureRequest.self, from: namedBody)
        XCTAssertEqual(decodedNamed.facet, "work")
        XCTAssertFalse(decodedNamed.clearFacet)

        // 3. Deliberate dirty-nil clear (`facet: nil, clearFacet: true`): JSON explicitly encodes `"facet": null` (NSNull).
        let clearReq = try FolderPhotoWire.configureRequest(FolderPhotoConfigureRequest(
            folderID: "f1",
            facet: nil,
            clearFacet: true
        ))
        let clearBody = try XCTUnwrap(clearReq.body)
        let clearObj = try XCTUnwrap(JSONSerialization.jsonObject(with: clearBody) as? [String: Any])
        XCTAssertTrue(clearObj["facet"] is NSNull, "Deliberate facet clear must serialize explicit JSON null (NSNull), got \(String(describing: clearObj["facet"]))")
        let decodedClear = try decoder.decode(FolderPhotoConfigureRequest.self, from: clearBody)
        XCTAssertNil(decodedClear.facet)
        XCTAssertTrue(decodedClear.clearFacet)
    }
}
