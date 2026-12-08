// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import Photos
import SolstonePhotoKit
import SolstonePhotosCore
import XCTest

final class PhotoKitLibraryTests: XCTestCase {
    func testMapAuthorizationStatus() {
        XCTAssertEqual(PhotoKitLibrary.mapAuthorizationStatus(.notDetermined), .notDetermined)
        XCTAssertEqual(PhotoKitLibrary.mapAuthorizationStatus(.restricted), .restricted)
        XCTAssertEqual(PhotoKitLibrary.mapAuthorizationStatus(.denied), .denied)
        XCTAssertEqual(PhotoKitLibrary.mapAuthorizationStatus(.authorized), .full)
        XCTAssertEqual(PhotoKitLibrary.mapAuthorizationStatus(.limited), .limited)
    }

    func testClassifyAvailabilityErrorCodes() {
        XCTAssertEqual(
            PhotoKitLibrary.classifyAvailabilityError(NSError(domain: PHPhotosErrorDomain, code: 3114)),
            .volumeOffline
        )
        XCTAssertEqual(
            PhotoKitLibrary.classifyAvailabilityError(NSError(domain: PHPhotosErrorDomain, code: 3142)),
            .relinquishingBundle
        )
        XCTAssertEqual(
            PhotoKitLibrary.classifyAvailabilityError(NSError(domain: PHPhotosErrorDomain, code: 3143)),
            .switchingSystemLibrary
        )
        XCTAssertEqual(
            PhotoKitLibrary.classifyAvailabilityError(NSError(domain: PHPhotosErrorDomain, code: 5423)),
            .inFileProviderSyncRoot
        )
        XCTAssertEqual(
            PhotoKitLibrary.classifyAvailabilityError(NSError(domain: PHPhotosErrorDomain, code: 9999)),
            .unavailable(code: 9999)
        )
        XCTAssertEqual(
            PhotoKitLibrary.classifyAvailabilityError(NSError(domain: NSCocoaErrorDomain, code: 42)),
            .unavailable(code: 42)
        )
    }

    func testClassifyChangeErrorAndMissingUnreadableCursors() async {
        let expired = NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.persistentChangeTokenExpired.rawValue)
        XCTAssertEqual(PhotoKitLibrary.classifyChangeError(expired), .expired(.tokenExpired))

        let detailsUnavailable = NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.persistentChangeDetailsUnavailable.rawValue)
        XCTAssertEqual(PhotoKitLibrary.classifyChangeError(detailsUnavailable), .expired(.detailsUnavailable))

        let transient = NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.internalError.rawValue)
        if case .failed(let info) = PhotoKitLibrary.classifyChangeError(transient) {
            XCTAssertEqual(info.domain, PHPhotosErrorDomain)
            XCTAssertEqual(info.code, PHPhotosError.internalError.rawValue)
        } else {
            XCTFail("Expected .failed for transient PHPhotosError")
        }

        let library = PhotoKitLibrary()
        let missing = await library.changes(since: nil)
        XCTAssertEqual(missing, .expired(.missingCursor))
        let unreadable = await library.changes(since: Data("not-an-archive".utf8))
        XCTAssertEqual(unreadable, .expired(.unreadableCursor))
    }

    func testDeltaOverflowCountBoundaries() {
        let twoThousand = (0..<2_000).map { "id-\($0)" }
        XCTAssertNil(PhotoKitLibrary.deltaOverflowCount(inserted: twoThousand, updated: ["id-0"], deleted: []))
        XCTAssertEqual(PhotoKitLibrary.deltaOverflowCount(inserted: twoThousand, updated: ["id-2000"], deleted: []), 2_001)

        let eightThousand = (0..<8_000).map { "del-\($0)" }
        XCTAssertNil(PhotoKitLibrary.deltaOverflowCount(inserted: ["one"], updated: [], deleted: eightThousand + ["del-0"]))
        XCTAssertEqual(PhotoKitLibrary.deltaOverflowCount(inserted: ["one"], updated: [], deleted: eightThousand + ["del-8000"]), 8_001)
    }

    func testFilterVisibleChangedAssets() {
        let aborted = PhotoKitLibrary.filterVisibleChangedAssets(
            requestedIDs: ["a", "b", "c"],
            fetched: ["a", "b"],
            id: { $0 },
            isHidden: { _ in false },
            isCancelled: { true }
        )
        XCTAssertNil(aborted)

        let kept = PhotoKitLibrary.filterVisibleChangedAssets(
            requestedIDs: ["a", "hidden", "b", "gone"],
            fetched: ["a", "hidden", "b"],
            id: { $0 },
            isHidden: { $0 == "hidden" },
            isCancelled: { false }
        )
        XCTAssertEqual(kept?.visible, ["a", "b"])
        XCTAssertEqual(kept?.hiddenOrGone.sorted(), ["gone", "hidden"])
    }

    func testResolveWantedAssetPrefersCloudIdentityOverCollidingLocalID() {
        let assets = ["local": 1, "mapped": 2, "colliding": 3, "same-device-local": 4]
        let localClouds = [
            "colliding": "different-cloud-id",
            "same-device-local": "unsynced-local-cloud-id",
        ]
        func resolve(local: String, cloud: String?) -> Int? {
            PhotoKitLibrary.resolveWantedAsset(
                localIdentifier: local,
                cloudID: cloud,
                find: { assets[$0] },
                mapCloudID: { ["known-cloud-id": "mapped"][$0] },
                localCloudID: { localClouds[$0] }
            )
        }
        // Without cloud_id, resolves local identifier directly (rejecting synthetic `cloud:` handles).
        XCTAssertEqual(resolve(local: "local", cloud: nil), 1)
        XCTAssertNil(resolve(local: "foreign", cloud: nil))
        XCTAssertNil(resolve(local: "cloud:abc", cloud: nil))

        // With cloud_id, resolves mapped cloud asset FIRST even when localIdentifier collides!
        XCTAssertEqual(resolve(local: "foreign", cloud: "known-cloud-id"), 2)
        XCTAssertEqual(resolve(local: "colliding", cloud: "known-cloud-id"), 2)
        XCTAssertEqual(resolve(local: "cloud:abc", cloud: "known-cloud-id"), 2)

        // With unmapped cloud_id, NEVER falls back to an unverified or mismatched local asset.
        XCTAssertNil(resolve(local: "foreign", cloud: "unmapped"))
        XCTAssertNil(resolve(local: "colliding", cloud: "unmapped"))
        XCTAssertNil(resolve(local: "local", cloud: "unmapped"))

        // With unmapped cloud_id, accepts local asset ONLY when its own archived cloud ID matches.
        XCTAssertEqual(resolve(local: "same-device-local", cloud: "unsynced-local-cloud-id"), 4)
        XCTAssertNil(resolve(local: "same-device-local", cloud: "other-cloud-id"))

        // Backwards-compatible 4-argument overload (no localCloudID) also fails closed on unmapped cloud_id.
        XCTAssertNil(
            PhotoKitLibrary.resolveWantedAsset(
                localIdentifier: "local",
                cloudID: "unmapped",
                find: { assets[$0] },
                mapCloudID: { _ in nil }
            )
        )
    }

    func testWireSourceTypePrecedence() {
        XCTAssertNil(PhotoKitLibrary.wireSourceType([]))
        XCTAssertEqual(PhotoKitLibrary.wireSourceType(.typeUserLibrary), "user_library")
        XCTAssertEqual(PhotoKitLibrary.wireSourceType(.typeiTunesSynced), "itunes_synced")
        XCTAssertEqual(PhotoKitLibrary.wireSourceType(.typeCloudShared), "cloud_shared")
        XCTAssertEqual(PhotoKitLibrary.wireSourceType([.typeUserLibrary, .typeCloudShared]), "cloud_shared")
        XCTAssertEqual(PhotoKitLibrary.wireSourceType([.typeUserLibrary, .typeiTunesSynced]), "itunes_synced")
    }

    func testOpaqueCloudIdentifierRoundTrip() throws {
        let raw = "A1B2C3D4-0001:001:b3BhcXVl"
        let id = try XCTUnwrap(PhotoKitLibrary.makeCloudIdentifier(archivedString: raw))
        let archived = PhotoKitLibrary.archiveCloudIdentifier(id)
        XCTAssertFalse(archived.isEmpty)
        let roundTripped = try XCTUnwrap(PhotoKitLibrary.makeCloudIdentifier(archivedString: archived))
        XCTAssertEqual(id.stringValue, roundTripped.stringValue)
    }

    func testUnmodifiedOriginalDigestEligibilityAndPrimaryResourceSelection() {
        XCTAssertTrue(PhotoKitLibrary.isEligibleForUnmodifiedOriginalDigest(
            mediaTypeRaw: PHAssetMediaType.image.rawValue,
            isHidden: false,
            isScreenshot: false,
            hasAdjustments: false
        ))
        XCTAssertFalse(PhotoKitLibrary.isEligibleForUnmodifiedOriginalDigest(
            mediaTypeRaw: PHAssetMediaType.image.rawValue,
            isHidden: false,
            isScreenshot: false,
            hasAdjustments: true
        ))
        XCTAssertFalse(PhotoKitLibrary.isEligibleForUnmodifiedOriginalDigest(
            mediaTypeRaw: PHAssetMediaType.image.rawValue,
            isHidden: true,
            isScreenshot: false,
            hasAdjustments: false
        ))
        XCTAssertFalse(PhotoKitLibrary.isEligibleForUnmodifiedOriginalDigest(
            mediaTypeRaw: PHAssetMediaType.image.rawValue,
            isHidden: false,
            isScreenshot: true,
            hasAdjustments: false
        ))
        XCTAssertFalse(PhotoKitLibrary.isEligibleForUnmodifiedOriginalDigest(
            mediaTypeRaw: PHAssetMediaType.video.rawValue,
            isHidden: false,
            isScreenshot: false,
            hasAdjustments: false
        ))

        XCTAssertTrue(PhotoKitLibrary.selectsPrimaryOriginalResource(type: .photo))
        XCTAssertFalse(PhotoKitLibrary.selectsPrimaryOriginalResource(type: .alternatePhoto))
        XCTAssertFalse(PhotoKitLibrary.selectsPrimaryOriginalResource(type: .fullSizePhoto))
        XCTAssertFalse(PhotoKitLibrary.selectsPrimaryOriginalResource(type: .adjustmentData))
    }
}
