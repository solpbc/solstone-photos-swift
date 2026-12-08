// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Testable PhotoKit boundary for the Photos Library source, implemented by `PhotoKitLibrary`
/// in `SolstonePhotoKit` and mocked in offline tests.
public nonisolated protocol PhotosLibraryMediaAccess: Sendable {
    func photosAccess() -> PhotosAccessState
    func requestPhotosAccess() async -> PhotosAccessState
    func fetchSmartAlbumCatalog() async throws -> [PhotosSmartAlbumEntry]
    func scanAllVisibleMetadata(
        batchSize: Int,
        onBatch: @escaping @Sendable (Int, [PhotosScanAssetRow], Int) async throws -> Void
    ) async throws -> PhotosFullScanSummary
    func fetchMetadataChanges(since token: Data?) async -> PhotosMetadataChanges
    func currentPhotosChangeToken() async -> Data?
    func exportPhotoCopy(
        localIdentifier: String,
        cloudID: String?,
        maxEdge: Int,
        allowNetwork: Bool
    ) async -> PhotosCopyExportResult
    func setPhotosLibraryObserving(_ on: Bool)
    func addPhotosLibraryOnChange(_ listener: @escaping @Sendable () -> Void)
    /// Current System Photo Library availability state (`PHPhotoLibraryAvailabilityObserver`).
    func libraryAvailability() -> PhotosLibraryAvailabilityState
    /// Registers a callback invoked when `PHPhotoLibrary.photoLibraryDidBecomeUnavailable` fires.
    func addPhotosLibraryAvailabilityOnChange(
        _ listener: @escaping @Sendable (PhotosLibraryAvailabilityState) -> Void
    )
    /// Computes lowercase SHA-256 of the asset's unmodified original still bytes when already
    /// present locally. Never triggers a network/iCloud download (`isNetworkAccessAllowed = false`).
    func originalUnmodifiedBytesSHA256(localIdentifier: String, cloudID: String?) async -> String?
}

public nonisolated extension PhotosLibraryMediaAccess {
    func libraryAvailability() -> PhotosLibraryAvailabilityState { .available }
    func addPhotosLibraryAvailabilityOnChange(
        _ listener: @escaping @Sendable (PhotosLibraryAvailabilityState) -> Void
    ) {}
    func originalUnmodifiedBytesSHA256(localIdentifier: String, cloudID: String?) async -> String? { nil }
}

/// Errors thrown by PhotoKit metadata-scan helpers.
public nonisolated enum PhotosLibraryPhotoKitError: Error, Equatable, Sendable {
    case fullAccessRequired
    case libraryUnavailable(PhotosLibraryAvailabilityState)
}
