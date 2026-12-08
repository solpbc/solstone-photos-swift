// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import SolstonePhotosCore
import XCTest

final class PhotoCollectionContractTests: XCTestCase {
    private struct DigestCase: Decodable {
        let id: String
        let evidence: PhotoDigestEvidence
        let expectedCrossSourceSuppression: Bool

        enum CodingKeys: String, CodingKey {
            case id, evidence
            case expectedCrossSourceSuppression = "expected_cross_source_suppression"
        }
    }

    private struct StatusSnapshotSlice: Decodable {
        let collection: PhotoCollectionRef
        let contractVersion: Int
        let state: String
        let substate: String
        let deviceAttention: [PhotoPerDeviceAttention]?

        enum CodingKeys: String, CodingKey {
            case collection
            case contractVersion = "contract_version"
            case state
            case substate
            case deviceAttention = "device_attention"
        }
    }

    private struct RenditionCase: Decodable {
        let id: String
        let rendition: PhotoRenditionIdentity
    }

    private struct FixtureBundle: Decodable {
        let schema: String
        let contractVersion: Int
        let collections: [PhotoCollectionRef]
        let inventories: [PhotoInventoryDescriptor]
        let digestEvidenceCases: [DigestCase]
        let metadataAcks: [PhotoMetadataAck]
        let sourceAliases: [String: PhotoSourceAlias]
        let renditions: [RenditionCase]
        let nonCopyReports: [PhotoNonCopyReport]
        let wantedItems: [PhotoWantedContractItem]
        let statusSnapshots: [StatusSnapshotSlice]

        enum CodingKeys: String, CodingKey {
            case schema
            case contractVersion = "contract_version"
            case collections
            case inventories
            case digestEvidenceCases = "digest_evidence_cases"
            case metadataAcks = "metadata_acks"
            case sourceAliases = "source_aliases"
            case renditions
            case nonCopyReports = "non_copy_reports"
            case wantedItems = "wanted_items"
            case statusSnapshots = "status_snapshots"
        }
    }

    private func loadFixtures() throws -> FixtureBundle {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "photo-collections", withExtension: "json"),
            "Bundled photo-collections.json fixture missing"
        )
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(FixtureBundle.self, from: data)
    }

    func testDecodesAllSharedPhotoCollectionsFixtures() throws {
        let fixtures = try self.loadFixtures()
        XCTAssertEqual(fixtures.schema, "solstone.photo-collections-fixtures.v1")
        XCTAssertEqual(fixtures.contractVersion, PhotoCollectionContract.contractVersion)
        XCTAssertEqual(fixtures.collections.count, 5)
        XCTAssertEqual(fixtures.inventories.count, 6)
        XCTAssertEqual(fixtures.digestEvidenceCases.count, 6)
        XCTAssertEqual(fixtures.metadataAcks.count, 1)
        XCTAssertEqual(fixtures.renditions.count, 5)
        XCTAssertEqual(fixtures.nonCopyReports.count, 7)
        XCTAssertEqual(fixtures.wantedItems.count, 3)
        XCTAssertEqual(fixtures.statusSnapshots.count, 3)

        // Every digest evidence case matches cross-source suppression rules.
        for item in fixtures.digestEvidenceCases {
            XCTAssertEqual(
                item.evidence.allowsCrossSourceTrashSuppression,
                item.expectedCrossSourceSuppression,
                "Mismatch on digest case \(item.id)"
            )
        }

        // Round-trip collections, inventories, aliases, non-copy reports, and wanted items.
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode([PhotoCollectionRef].self, from: encoder.encode(fixtures.collections)), fixtures.collections)
        XCTAssertEqual(try decoder.decode([PhotoInventoryDescriptor].self, from: encoder.encode(fixtures.inventories)), fixtures.inventories)
        XCTAssertEqual(try decoder.decode([String: PhotoSourceAlias].self, from: encoder.encode(fixtures.sourceAliases)), fixtures.sourceAliases)
        XCTAssertEqual(try decoder.decode([PhotoNonCopyReport].self, from: encoder.encode(fixtures.nonCopyReports)), fixtures.nonCopyReports)
        XCTAssertEqual(try decoder.decode([PhotoWantedContractItem].self, from: encoder.encode(fixtures.wantedItems)), fixtures.wantedItems)

        // Legacy icloud_waiting aliases canonical cloud_waiting.
        XCTAssertEqual(PhotoWantedNonCopyStatus.icloudWaiting.canonical, .cloudWaiting)
        XCTAssertEqual(PhotoWantedNonCopyStatus.notPresent.canonical, .notPresent)

        // Per-device attention entries present on shared Apple library snapshot.
        let appleSnapshot = try XCTUnwrap(fixtures.statusSnapshots.first)
        let attention = try XCTUnwrap(appleSnapshot.deviceAttention)
        XCTAssertEqual(attention.count, 2)
        XCTAssertEqual(attention[0].deviceKind, "iphone")
        XCTAssertNil(attention[0].attentionCode)
        XCTAssertEqual(attention[1].deviceKind, "mac")
        XCTAssertEqual(attention[1].accessState, "limited")
        XCTAssertEqual(attention[1].attentionCode, "limited_access")
    }

    func testOpaqueCloudIDsAndReusedLocalIDsStayDistinct() throws {
        let fixtures = try self.loadFixtures()
        let iphoneLocalCloud = try XCTUnwrap(fixtures.sourceAliases["apple_local_only_cloud_iphone"])
        let macLocalCloud = try XCTUnwrap(fixtures.sourceAliases["apple_local_only_cloud_mac"])
        XCTAssertNotEqual(iphoneLocalCloud, macLocalCloud, "Opaque <localUUID>:001:<b64> values must never be split or equated")

        let reusedKeys = [
            "apple_reused_local_id",
            "android_reused_local_id",
            "folder_a1_reused_local_id",
            "folder_a2_reused_local_id",
            "folder_b1_reused_local_id",
        ]
        let resolved = try reusedKeys.map { try XCTUnwrap(fixtures.sourceAliases[$0]) }
        XCTAssertEqual(Set(resolved).count, reusedKeys.count)
    }

    func testMetadataAckRejectsReleasesPendingPixelsTrueAndWrongAckKind() {
        let badRelease = Data(#"""
        {
          "ack_kind": "metadata_activity",
          "collection": {"kind": "folder", "device_cid": "cid-a", "folder_id": "photos-1"},
          "events_accepted": 5,
          "pending_pixels_remaining": 2,
          "releases_pending_pixels": true,
          "segment": {"day": "20261207", "stream": "folder_photos", "segment": "120000_01"}
        }
        """#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(PhotoMetadataAck.self, from: badRelease))

        let badKind = Data(#"""
        {
          "ack_kind": "pixel_receipt",
          "collection": {"kind": "folder", "device_cid": "cid-a", "folder_id": "photos-1"},
          "events_accepted": 5,
          "pending_pixels_remaining": 0,
          "releases_pending_pixels": false,
          "segment": {"day": "20261207", "stream": "folder_photos", "segment": "120000_01"}
        }
        """#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(PhotoMetadataAck.self, from: badKind))
    }
}
