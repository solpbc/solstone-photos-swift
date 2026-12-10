// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Photos
import SolstonePhotosCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension PhotoKitLibrary: PhotosLibraryMediaAccess {
    public func photosAccess() -> PhotosAccessState {
        self.access()
    }

    public func requestPhotosAccess() async -> PhotosAccessState {
        await self.requestAccess()
    }

    public func setPhotosLibraryObserving(_ on: Bool) {
        self.setObserving(on, channel: "photos")
    }

    public func addPhotosLibraryOnChange(_ listener: @escaping @Sendable () -> Void) {
        self.addOnChange(listener)
    }

    public func libraryAvailability() -> PhotosLibraryAvailabilityState {
        self.availabilityState()
    }

    public func addPhotosLibraryAvailabilityOnChange(
        _ listener: @escaping @Sendable (PhotosLibraryAvailabilityState) -> Void
    ) {
        self.addAvailabilityOnChange(listener)
    }

    /// Fetch options that strictly exclude hidden assets and include burst/cloud-shared
    /// assets so the journal can apply selection rules identically across devices.
    private static func photosMetadataFetchOptions(extended: Bool = false) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        options.wantsIncrementalChangeDetails = false
        #if compiler(>=6.2)
        if #available(iOS 27, macOS 27, *) {
            options.prefetchAssetExtendedMetadata = extended
        }
        #endif
        return options
    }

    public func fetchSmartAlbumCatalog() async throws -> [PhotosSmartAlbumEntry] {
        try await Self.runOffMainThrowing {
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
                throw PhotosLibraryPhotoKitError.fullAccessRequired
            }
            let avail = self.availabilityState()
            guard avail == .available else {
                throw PhotosLibraryPhotoKitError.libraryUnavailable(avail)
            }
            return Self.collectSmartAlbumCatalog()
        }
    }

    /// Metadata-only scan of all visible library assets. Never touches pixels and
    /// never reads hidden assets or the Hidden smart album.
    public func scanAllVisibleMetadata(
        batchSize: Int,
        onBatch: @escaping @Sendable (Int, [PhotosScanAssetRow], Int) async throws -> Void
    ) async throws -> PhotosFullScanSummary {
        let (rows, earliest, token): ([PhotosScanAssetRow], String?, Data?) = try await Self.runOffMainThrowing {
            try Task.checkCancellation()
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else {
                throw PhotosLibraryPhotoKitError.fullAccessRequired
            }
            let avail = self.availabilityState()
            guard avail == .available else {
                throw PhotosLibraryPhotoKitError.libraryUnavailable(avail)
            }
            let tokenBefore = Self.archiveToken(self.library.currentChangeToken)
            let fetched = PHAsset.fetchAssets(with: Self.photosMetadataFetchOptions(extended: true))
            var visibleAssets: [PHAsset] = []
            visibleAssets.reserveCapacity(fetched.count)
            fetched.enumerateObjects { asset, _, stop in
                if Task.isCancelled { stop.pointee = true; return }
                if !asset.isHidden {
                    visibleAssets.append(asset)
                }
            }
            try Task.checkCancellation()
            visibleAssets.sort { $0.localIdentifier < $1.localIdentifier }
            let visibleIDs = Set(visibleAssets.map(\.localIdentifier))
            let memberships = Self.collectAlbumMemberships(visibleIDs: visibleIDs)
            let cloudIDs = self.resolveCloudIdentifiers(for: visibleAssets.map(\.localIdentifier))

            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

            var rows: [PhotosScanAssetRow] = []
            rows.reserveCapacity(visibleAssets.count)
            var earliest: String?
            for asset in visibleAssets {
                try Task.checkCancellation()
                guard !asset.isHidden else { continue }
                let id = asset.localIdentifier
                let row = Self.makeMetadataRow(
                    asset,
                    cloudID: cloudIDs[id],
                    albums: memberships[id] ?? [],
                    formatter: formatter
                )
                if let cap = row.capturedAt, earliest == nil || cap < earliest! {
                    earliest = cap
                }
                rows.append(row)
            }
            try Task.checkCancellation()
            return (rows, earliest, tokenBefore)
        }

        let effectiveBatch = max(1, batchSize)
        var batchIndex = 0
        var offset = 0
        while offset < rows.count {
            try Task.checkCancellation()
            let end = min(offset + effectiveBatch, rows.count)
            let slice = Array(rows[offset..<end])
            try await onBatch(batchIndex, slice, end)
            batchIndex += 1
            offset = end
        }
        return PhotosFullScanSummary(
            totalItems: rows.count,
            earliestItemAt: earliest,
            changeToken: token
        )
    }

    /// Returns the overflowing count if a delta exceeds wire caps for a single
    /// incremental `/scan/changes` request (guards both row count and deletions,
    /// including mixed deltas).
    public static func deltaOverflowCount(inserted: [String], updated: [String], deleted: [String]) -> Int? {
        let changedCount = Set(inserted + updated).count
        if changedCount > PhotosLibraryWire.maxDeltaRowsForChanges {
            return changedCount
        }
        let deletedCount = Set(deleted).count
        if deletedCount > PhotosLibraryWire.maxDeltaDeletedForChanges {
            return deletedCount
        }
        return nil
    }

    /// Partition fetched assets into visible assets and hidden/gone requested IDs.
    /// Returns `nil` when cancelled mid-enumeration so unvisited IDs are never emitted
    /// as deletions.
    public static func filterVisibleChangedAssets<Asset>(
        requestedIDs: [String],
        fetched: [Asset],
        id: (Asset) -> String,
        isHidden: (Asset) -> Bool,
        isCancelled: () -> Bool
    ) -> (visible: [Asset], hiddenOrGone: [String])? {
        var visible: [Asset] = []
        visible.reserveCapacity(fetched.count)
        var hiddenOrGone = Set(requestedIDs)
        for asset in fetched {
            if isCancelled() { return nil }
            if !isHidden(asset) {
                visible.append(asset)
                hiddenOrGone.remove(id(asset))
            }
        }
        if isCancelled() { return nil }
        return (visible, Array(hiddenOrGone))
    }

    /// Reads the next page of library changes and reports every touched asset's current
    /// state: a row when it is visible now, a removal otherwise. A large backlog arrives as
    /// several pages (`more == true`), each checkpointed on its own, instead of a full rescan;
    /// only a single change too large for one request still asks for one.
    public func fetchMetadataChanges(since token: Data?) async -> PhotosMetadataChanges {
        guard !Task.isCancelled else { return .cancelled }
        let paged = await self.pagedChanges(
            since: token,
            maxChanged: PhotosLibraryWire.maxDeltaRowsForChanges,
            maxDeleted: PhotosLibraryWire.maxDeltaDeletedForChanges
        )
        guard !Task.isCancelled else { return .cancelled }
        switch paged {
        case .expired(let reason):
            return .expired(reason: reason.rawValue)
        case .failed(let failure):
            return .failed(domain: failure.domain, code: failure.code, summary: failure.summary)
        case .tooLarge(let count):
            return .tooLarge(changedCount: count)
        case .page(let page, let nextToken, let more):
            let touched = page.touched
            if touched.isEmpty {
                return .delta(addedOrUpdated: [], removedIDs: [], token: nextToken, more: more)
            }
            return await Self.runOffMain {
                // Deleted identifiers are fetched too: an asset deleted earlier in history
                // may be visible again now, and its current state is what the journal needs.
                let fetched = PHAsset.fetchAssets(
                    withLocalIdentifiers: touched,
                    options: Self.photosMetadataFetchOptions(extended: true)
                )
                var fetchedAssets: [PHAsset] = []
                fetchedAssets.reserveCapacity(fetched.count)
                var stoppedForCancel = false
                fetched.enumerateObjects { asset, _, stop in
                    if Task.isCancelled {
                        stoppedForCancel = true
                        stop.pointee = true
                        return
                    }
                    fetchedAssets.append(asset)
                }
                guard !stoppedForCancel, !Task.isCancelled else { return .cancelled }
                guard let partitioned = Self.filterVisibleChangedAssets(
                    requestedIDs: touched,
                    fetched: fetchedAssets,
                    id: \.localIdentifier,
                    isHidden: \.isHidden,
                    isCancelled: { Task.isCancelled }
                ) else {
                    return .cancelled
                }
                let visibleAssets = partitioned.visible
                let visibleIDs = Set(visibleAssets.map(\.localIdentifier))
                let removed = page.partition(visible: visibleIDs).removedIDs
                let memberships = Self.collectAlbumMemberships(visibleIDs: visibleIDs)
                guard !Task.isCancelled else { return .cancelled }
                let cloudIDs = self.resolveCloudIdentifiers(for: visibleAssets.map(\.localIdentifier))
                guard !Task.isCancelled else { return .cancelled }
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

                var rows: [PhotosScanAssetRow] = []
                rows.reserveCapacity(visibleAssets.count)
                for asset in visibleAssets {
                    if Task.isCancelled { return .cancelled }
                    let id = asset.localIdentifier
                    rows.append(Self.makeMetadataRow(
                        asset,
                        cloudID: cloudIDs[id],
                        albums: memberships[id] ?? [],
                        formatter: formatter
                    ))
                }
                return .delta(addedOrUpdated: rows, removedIDs: removed, token: nextToken, more: more)
            }
        }
    }

    public func currentPhotosChangeToken() async -> Data? {
        await self.currentTokenAsync()
    }

    public func exportPhotoCopy(
        localIdentifier: String,
        cloudID: String?,
        maxEdge: Int,
        allowNetwork: Bool
    ) async -> PhotosCopyExportResult {
        guard !Task.isCancelled else { return .failed }
        guard self.photosAccess() == .full, self.availabilityState() == .available else { return .failed }

        func visibleAsset(_ identifier: String) -> PHAsset? {
            PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: Self.photosMetadataFetchOptions()).firstObject
        }
        // The journal may have selected the asset on a different device. When a cloud ID is
        // present, resolve by cloud identity first (never trusting a colliding local identifier
        // without positive cloud-ID proof). A miss here cannot settle it for every device.
        guard let asset = Self.resolveWantedAsset(
            localIdentifier: localIdentifier,
            cloudID: cloudID,
            find: visibleAsset,
            mapCloudID: { archivedID in
                self.mapLocalIdentifier(forArchivedCloudID: archivedID)
            },
            localCloudID: { localID in
                self.archivedCloudIdentifier(forLocalIdentifier: localID)
            }
        ) else {
            return self.photosAccess() == .full && self.availabilityState() == .available
                ? .missingOnDevice
                : .failed
        }
        guard !asset.isHidden, asset.mediaType == .image, !asset.mediaSubtypes.contains(.photoScreenshot) else {
            return .failed
        }

        let edge = max(64, min(maxEdge, 1024))
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = allowNetwork
        options.version = .current

        let manager = PHImageManager.default()
        let (stream, result) = AsyncStream<(EncodedCandidate?, Bool)>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let request = manager.requestImage(
            for: asset,
            targetSize: CGSize(width: edge, height: edge),
            contentMode: .aspectFit,
            options: options
        ) { @Sendable image, info in
            if info?[PHImageCancelledKey] as? Bool == true {
                result.finish()
                return
            }
            let error = info?[PHImageErrorKey] as? NSError
            // macOS referenced files stored offline fail with PHPhotosError.missingResource (3303):
            // report retryable `.failed`, never `.missingOnDevice` / `"gone"`.
            let isMissingResource = error?.domain == PHPhotosErrorDomain && error?.code == 3303
            let inCloud = !isMissingResource && (
                info?[PHImageResultIsInCloudKey] as? Bool == true ||
                (error?.domain == PHPhotosErrorDomain && error?.code == PHPhotosError.networkAccessRequired.rawValue)
            )
            if error != nil || (image == nil && inCloud) {
                result.yield((nil, inCloud))
            } else {
                guard info?[PHImageResultIsDegradedKey] as? Bool != true else { return }
                let candidate = image.flatMap(Self.extractCGImage)
                result.yield((candidate, inCloud))
            }
            result.finish()
        }
        // PhotoKit can take an unbounded time fetching a cloud original. Leave it
        // eligible for another pass if the export stalls or the running grant expires.
        let timeout = Task {
            try await Task.sleep(for: .seconds(60))
            result.finish()
        }
        defer {
            timeout.cancel()
            manager.cancelImageRequest(request)
        }
        var responses = stream.makeAsyncIterator()
        guard let (candidate, inCloud) = await responses.next(), !Task.isCancelled else { return .failed }
        // The owner may have hidden or removed it during the export.
        guard self.photosAccess() == .full,
              self.availabilityState() == .available,
              Self.isVisibleNonScreenshotPhoto(asset.localIdentifier)
        else {
            return .failed
        }
        guard let candidate else { return inCloud ? .icloudWaiting : .failed }
        guard let jpeg = PhotosImageEncoder.encodeUprightRasterJPEG(
            cgImage: candidate.cgImage,
            orientation: candidate.orientation,
            maxEdge: edge,
            quality: PhotosLibraryWire.copyJpegQuality
        ) else {
            return .failed
        }
        return .jpeg(jpeg)
    }

    /// Eligibility predicate for computing `sender_original_sha256` on a selected library asset:
    /// requires a visible, non-screenshot, unmodified still image (never an edited rendition).
    public static func isEligibleForUnmodifiedOriginalDigest(
        mediaTypeRaw: Int,
        isHidden: Bool,
        isScreenshot: Bool,
        hasAdjustments: Bool
    ) -> Bool {
        mediaTypeRaw == PHAssetMediaType.image.rawValue
            && !isHidden
            && !isScreenshot
            && !hasAdjustments
    }

    /// Selects only the primary unmodified `.photo` resource (never `.alternatePhoto`, which on
    /// RAW+JPEG pairs can represent a different companion stream).
    public static func selectsPrimaryOriginalResource(type: PHAssetResourceType) -> Bool {
        type == .photo
    }

    /// Streams unmodified original still bytes (`isNetworkAccessAllowed = false`) through SHA-256.
    /// Returns `nil` when the asset is missing, edited, hidden, screenshot, cloud-only under
    /// Optimize Storage, or offline (3303).
    public func originalUnmodifiedBytesSHA256(localIdentifier: String, cloudID: String?) async -> String? {
        guard !Task.isCancelled, self.photosAccess() == .full, self.availabilityState() == .available else {
            return nil
        }
        let hasherBox = SHA256Box()
        let (stream, continuation) = AsyncStream<String?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let manager = PHAssetResourceManager.default()
        let reqID: PHAssetResourceDataRequestID? = await Self.runOffMain {
            func visibleAsset(_ identifier: String) -> PHAsset? {
                PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: Self.photosMetadataFetchOptions()).firstObject
            }
            guard let asset = Self.resolveWantedAsset(
                localIdentifier: localIdentifier,
                cloudID: cloudID,
                find: visibleAsset,
                mapCloudID: { archivedID in
                    self.mapLocalIdentifier(forArchivedCloudID: archivedID)
                },
                localCloudID: { localID in
                    self.archivedCloudIdentifier(forLocalIdentifier: localID)
                }
            ) else {
                continuation.finish()
                return nil
            }
            guard Self.isEligibleForUnmodifiedOriginalDigest(
                mediaTypeRaw: asset.mediaType.rawValue,
                isHidden: asset.isHidden,
                isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                hasAdjustments: asset.hasAdjustments
            ) else {
                continuation.finish()
                return nil
            }
            let resources = PHAssetResource.assetResources(for: asset)
            guard let primary = resources.first(where: { Self.selectsPrimaryOriginalResource(type: $0.type) }) else {
                continuation.finish()
                return nil
            }
            let opts = PHAssetResourceRequestOptions()
            opts.isNetworkAccessAllowed = false
            return manager.requestData(
                for: primary,
                options: opts,
                dataReceivedHandler: { chunk in
                    hasherBox.update(chunk)
                },
                completionHandler: { error in
                    hasherBox.finish(failed: error != nil)
                    continuation.yield(hasherBox.hexDigest())
                    continuation.finish()
                }
            )
        }
        guard let reqID, !Task.isCancelled else {
            if let reqID { manager.cancelDataRequest(reqID) }
            return nil
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(30))
            continuation.finish()
        }
        defer {
            timeout.cancel()
            manager.cancelDataRequest(reqID)
        }
        var iterator = stream.makeAsyncIterator()
        guard let digest = await iterator.next(), !Task.isCancelled else { return nil }
        return digest
    }

    private func mapLocalIdentifier(forArchivedCloudID archivedID: String) -> String? {
        guard let identifier = Self.makeCloudIdentifier(archivedString: archivedID) else { return nil }
        if #available(iOS 27, macOS 27, *) {
            return try? self.library.localIdentifierMappings(forSynced: [identifier])[identifier]?.get()
        }
        return try? self.library.localIdentifierMappings(for: [identifier])[identifier]?.get()
    }

    private func archivedCloudIdentifier(forLocalIdentifier localID: String) -> String? {
        guard !localID.isEmpty,
              let cloud = try? self.library.cloudIdentifierMappings(forLocalIdentifiers: [localID])[localID]?.get()
        else { return nil }
        return Self.archiveCloudIdentifier(cloud)
    }

    /// Resolves a journal-wanted asset strictly by positive identity:
    /// - When `cloudID` is non-empty, resolves via `mapCloudID(cloudID)` FIRST so a foreign
    ///   device's colliding `localIdentifier` can never select the wrong photo.
    /// - Only falls back to `find(localIdentifier)` when `localCloudID?(localIdentifier)`
    ///   positively equals that exact `cloudID` (e.g. a non-iCloud local library whose local
    ///   asset owns the archived identifier directly).
    /// - When `cloudID` is absent or empty, resolves `localIdentifier` (rejecting synthetic
    ///   `cloud:` peer wire handles).
    public static func resolveWantedAsset<Asset>(
        localIdentifier: String,
        cloudID: String?,
        find: (String) -> Asset?,
        mapCloudID: (String) -> String?,
        localCloudID: ((String) -> String?)? = nil
    ) -> Asset? {
        if let trimmedCloud = cloudID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmedCloud.isEmpty
        {
            if let mappedID = mapCloudID(trimmedCloud), let mapped = find(mappedID) {
                return mapped
            }
            if !localIdentifier.hasPrefix("cloud:"),
               let actualCloud = localCloudID?(localIdentifier)?.trimmingCharacters(in: .whitespacesAndNewlines),
               actualCloud == trimmedCloud
            {
                return find(localIdentifier)
            }
            return nil
        }
        guard !localIdentifier.hasPrefix("cloud:") else { return nil }
        return find(localIdentifier)
    }

    /// Formats a `PHCloudIdentifier` using `archivalStringValue` on macOS 15.2+ / iOS 18.2+
    /// and falls back to archival-compatible `stringValue` on macOS 15.0–15.1.
    /// Returned strings are opaque and must never be split or parsed.
    public static func archiveCloudIdentifier(_ identifier: PHCloudIdentifier) -> String {
        if #available(iOS 18.2, macOS 15.2, *) {
            return identifier.archivalStringValue
        }
        return identifier.stringValue
    }

    /// Reconstructs a `PHCloudIdentifier` from its opaque archival string on macOS 15.0+ / iOS 26+.
    public static func makeCloudIdentifier(archivedString: String) -> PHCloudIdentifier? {
        guard !archivedString.isEmpty else { return nil }
        if #available(iOS 18.2, macOS 15.2, *) {
            return PHCloudIdentifier(archivalStringValue: archivedString)
        }
        return PHCloudIdentifier(stringValue: archivedString)
    }

    /// Map `PHAssetSourceType` option flags to the journal wire value using
    /// explicit precedence (`cloud_shared` > `itunes_synced` > `user_library`).
    public static func wireSourceType(_ sourceType: PHAssetSourceType) -> String? {
        if sourceType.contains(.typeCloudShared) {
            return "cloud_shared"
        }
        if sourceType.contains(.typeiTunesSynced) {
            return "itunes_synced"
        }
        if sourceType.contains(.typeUserLibrary) {
            return "user_library"
        }
        return nil
    }

    private static func isVisibleNonScreenshotPhoto(_ localIdentifier: String) -> Bool {
        let fetched = PHAsset.fetchAssets(
            withLocalIdentifiers: [localIdentifier],
            options: Self.photosMetadataFetchOptions()
        )
        guard let asset = fetched.firstObject else { return false }
        return !asset.isHidden
            && asset.mediaType == .image
            && !asset.mediaSubtypes.contains(.photoScreenshot)
    }

    private static func collectSmartAlbumCatalog() -> [PhotosSmartAlbumEntry] {
        let fetchOptions = Self.photosMetadataFetchOptions()
        let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil)
        var entries: [PhotosSmartAlbumEntry] = []
        entries.reserveCapacity(collections.count)
        for index in 0..<collections.count {
            let collection = collections.object(at: index)
            if collection.assetCollectionSubtype == .smartAlbumAllHidden { continue }
            let assets = PHAsset.fetchAssets(in: collection, options: fetchOptions)
            entries.append(PhotosSmartAlbumEntry(
                id: collection.localIdentifier,
                subtype: collection.assetCollectionSubtype.rawValue,
                title: collection.localizedTitle,
                count: assets.count
            ))
        }
        entries.sort { $0.subtype != $1.subtype ? $0.subtype < $1.subtype : $0.id < $1.id }
        return entries
    }

    private static func collectAlbumMemberships(visibleIDs: Set<String>) -> [String: [PhotosAlbumRef]] {
        guard !visibleIDs.isEmpty else { return [:] }
        var memberships: [String: [PhotosAlbumRef]] = [:]
        let predicateChunks: [[String]]?
        if visibleIDs.count <= PhotosLibraryWire.maxDeltaRowsForChanges {
            let sortedIDs = visibleIDs.sorted()
            var chunks: [[String]] = []
            var offset = 0
            while offset < sortedIDs.count {
                let end = min(offset + Self.batchFetchChunkSize, sortedIDs.count)
                chunks.append(Array(sortedIDs[offset..<end]))
                offset = end
            }
            predicateChunks = chunks
        } else {
            predicateChunks = nil
        }
        for type in [PHAssetCollectionType.album, .smartAlbum] {
            let collections = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            for index in 0..<collections.count {
                if Task.isCancelled { return [:] }
                let collection = collections.object(at: index)
                if collection.assetCollectionSubtype == .smartAlbumAllHidden { continue }
                let ref = PhotosAlbumRef(
                    id: collection.localIdentifier,
                    kind: type == .album ? "user" : "smart",
                    subtype: collection.assetCollectionSubtype.rawValue,
                    title: collection.localizedTitle
                )
                if let chunks = predicateChunks {
                    for chunk in chunks {
                        if Task.isCancelled { return [:] }
                        let options = Self.photosMetadataFetchOptions()
                        options.predicate = NSPredicate(format: "localIdentifier IN %@", chunk)
                        let members = PHAsset.fetchAssets(in: collection, options: options)
                        for mIndex in 0..<members.count {
                            if Task.isCancelled { return [:] }
                            let member = members.object(at: mIndex)
                            if !member.isHidden && visibleIDs.contains(member.localIdentifier) {
                                memberships[member.localIdentifier, default: []].append(ref)
                            }
                        }
                    }
                } else {
                    let options = Self.photosMetadataFetchOptions()
                    let members = PHAsset.fetchAssets(in: collection, options: options)
                    for mIndex in 0..<members.count {
                        if Task.isCancelled { return [:] }
                        let member = members.object(at: mIndex)
                        if !member.isHidden && visibleIDs.contains(member.localIdentifier) {
                            memberships[member.localIdentifier, default: []].append(ref)
                        }
                    }
                }
            }
        }
        for key in memberships.keys {
            memberships[key]?.sort { $0.id < $1.id }
        }
        return memberships
    }

    private func resolveCloudIdentifiers(for localIdentifiers: [String]) -> [String: String] {
        guard !localIdentifiers.isEmpty else { return [:] }
        var out: [String: String] = [:]
        var offset = 0
        while offset < localIdentifiers.count {
            if Task.isCancelled { return [:] }
            let end = min(offset + Self.batchFetchChunkSize, localIdentifiers.count)
            let chunk = Array(localIdentifiers[offset..<end])
            let mappings = self.library.cloudIdentifierMappings(forLocalIdentifiers: chunk)
            for (localID, result) in mappings {
                if case .success(let cloudID) = result {
                    out[localID] = Self.archiveCloudIdentifier(cloudID)
                }
            }
            offset = end
        }
        return out
    }

    private static func makeMetadataRow(
        _ asset: PHAsset,
        cloudID: String?,
        albums: [PhotosAlbumRef],
        formatter: ISO8601DateFormatter
    ) -> PhotosScanAssetRow {
        let mediaType: String = switch asset.mediaType {
        case .image: "photo"
        case .video: "video"
        case .audio: "audio"
        default: "unknown"
        }
        let location = asset.location.map { loc in
            PhotosAssetLocation(
                latitude: loc.coordinate.latitude,
                longitude: loc.coordinate.longitude,
                horizontalAccuracy: loc.horizontalAccuracy >= 0 ? loc.horizontalAccuracy : nil,
                altitude: loc.verticalAccuracy >= 0 ? loc.altitude : nil
            )
        }
        let edited = asset.hasAdjustments
        var caption: String?
        var keywords: [String] = []
        var rating: Double?
        #if compiler(>=6.2)
        if #available(iOS 27, macOS 27, *) {
            let extMeta = asset.extendedMetadata
            if let cap = extMeta.caption, !cap.isEmpty {
                caption = cap
            }
            keywords = extMeta.keywords
            if asset.rating.rawValue > 0 {
                rating = Double(asset.rating.rawValue)
            }
        }
        #endif

        let hasExtended = caption != nil || !keywords.isEmpty || rating != nil
        let extended = hasExtended
            ? PhotosAssetExtended(
                caption: caption,
                keywords: keywords,
                rating: rating,
                uti: nil,
                originalFilename: nil
            )
            : nil

        return PhotosScanAssetRow(
            id: asset.localIdentifier,
            cloudId: cloudID,
            capturedAt: asset.creationDate.map(formatter.string(from:)),
            modifiedAt: asset.modificationDate.map(formatter.string(from:)),
            mediaType: mediaType,
            width: asset.pixelWidth > 0 ? asset.pixelWidth : nil,
            height: asset.pixelHeight > 0 ? asset.pixelHeight : nil,
            duration: asset.duration > 0 ? asset.duration : nil,
            favorite: asset.isFavorite,
            hidden: false,
            edited: edited,
            screenshot: asset.mediaSubtypes.contains(.photoScreenshot),
            livePhoto: asset.mediaSubtypes.contains(.photoLive),
            panorama: asset.mediaSubtypes.contains(.photoPanorama),
            hdr: asset.mediaSubtypes.contains(.photoHDR),
            depth: asset.mediaSubtypes.contains(.photoDepthEffect),
            burstIdentifier: asset.burstIdentifier,
            representsBurst: asset.representsBurst,
            burstSelection: asset.burstSelectionTypes.rawValue,
            sourceType: Self.wireSourceType(asset.sourceType),
            location: location,
            albums: albums,
            extended: extended
        )
    }

    private struct EncodedCandidate: @unchecked Sendable {
        // why: CGImage is an immutable CoreGraphics value safe to pass across threads.
        let cgImage: CGImage
        let orientation: CGImagePropertyOrientation
    }

    #if canImport(UIKit)
    private static func extractCGImage(_ image: UIImage) -> EncodedCandidate? {
        guard let cg = image.cgImage else { return nil }
        let orientation: CGImagePropertyOrientation = switch image.imageOrientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
        return EncodedCandidate(cgImage: cg, orientation: orientation)
    }
    #elseif canImport(AppKit)
    private static func extractCGImage(_ image: NSImage) -> EncodedCandidate? {
        // Live verified on macOS 27.2.1: PHImageManager returns an already-upright NSImage.
        // Passing nil for proposedDestRect returns the native pixel-backed CGImage without point scaling.
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return EncodedCandidate(cgImage: cg, orientation: .up)
    }
    #endif
}

private nonisolated final class SHA256Box: @unchecked Sendable {
    // why: PHAssetResourceManager invokes data and completion callbacks serially on its queue;
    // lock synchronizes accumulation and final digest extraction across callbacks.
    private let lock = NSLock()
    private var hasher = SHA256()
    private var byteCount = 0
    private var failed = false

    func update(_ data: Data) {
        self.lock.lock()
        self.hasher.update(data: data)
        self.byteCount += data.count
        self.lock.unlock()
    }

    func finish(failed: Bool) {
        self.lock.lock()
        if failed { self.failed = true }
        self.lock.unlock()
    }

    func hexDigest() -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.failed, self.byteCount > 0 else { return nil }
        let digest = self.hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
