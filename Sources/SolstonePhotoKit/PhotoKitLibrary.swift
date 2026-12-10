// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os
import Photos
import SolstonePhotosCore

/// Shared `PHPhotoLibrary` wrapper providing authorization, `PHPersistentChangeToken` history
/// reads, multicast change notifications, and System Photo Library availability observation
/// (`PHPhotoLibraryAvailabilityObserver`).
///
/// Nonisolated: PhotoKit invokes change and availability observer callbacks on private queues.
public nonisolated final class PhotoKitLibrary: NSObject, PHPhotoLibraryChangeObserver, PHPhotoLibraryAvailabilityObserver, @unchecked Sendable {
    // why: mutable observer state is strictly synchronized under `lock`; `library` and `log` are thread-safe.
    public let library: PHPhotoLibrary
    private let log: Logger
    private let lock = NSLock()
    private var changeListeners: [@Sendable () -> Void] = []
    private var availabilityListeners: [@Sendable (PhotosLibraryAvailabilityState) -> Void] = []
    private var observationChannels: Set<String> = []
    private var registered = false
    private var availabilityRegistered = false

    public static let batchFetchChunkSize = 500

    public init(
        library: PHPhotoLibrary = .shared(),
        loggerSubsystem: String = "app.solstone.photos"
    ) {
        self.library = library
        self.log = Logger(subsystem: loggerSubsystem, category: "photos-library")
        super.init()
    }

    deinit {
        if self.registered {
            self.library.unregisterChangeObserver(self)
        }
        if self.availabilityRegistered {
            self.library.unregisterAvailabilityObserver(self)
        }
    }

    public static func runOffMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await Task.detached(priority: .utility) {
            work()
        }.value
    }

    public static func runOffMainThrowing<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .utility) {
            try work()
        }.value
    }

    /// Adds a listener called whenever `PHPhotoLibrary` delivers a change notification.
    public func addOnChange(_ listener: @escaping @Sendable () -> Void) {
        self.lock.lock()
        self.changeListeners.append(listener)
        self.lock.unlock()
    }

    /// Adds a listener called when `photoLibraryDidBecomeUnavailable(_:)` fires.
    public func addAvailabilityOnChange(
        _ listener: @escaping @Sendable (PhotosLibraryAvailabilityState) -> Void
    ) {
        self.lock.lock()
        self.availabilityListeners.append(listener)
        let shouldRegister = !self.availabilityRegistered
        if shouldRegister {
            self.availabilityRegistered = true
        }
        self.lock.unlock()
        if shouldRegister {
            self.library.register(self as any PHPhotoLibraryAvailabilityObserver)
        }
    }

    /// Enables or disables observation for a named consumer channel (e.g. `"photos"`, `"screenshots"`).
    /// Registers with `PHPhotoLibrary` while at least one channel is enabled.
    public func setObserving(_ on: Bool, channel: String) {
        self.lock.lock()
        if on {
            self.observationChannels.insert(channel)
        } else {
            self.observationChannels.remove(channel)
        }
        let shouldRegister = !self.observationChannels.isEmpty
        let changed = shouldRegister != self.registered
        if changed {
            self.registered = shouldRegister
        }
        let shouldRegisterAvail = on && !self.availabilityRegistered
        if shouldRegisterAvail {
            self.availabilityRegistered = true
        }
        self.lock.unlock()

        if shouldRegisterAvail {
            self.library.register(self as any PHPhotoLibraryAvailabilityObserver)
        }
        guard changed else { return }
        if shouldRegister {
            self.library.register(self as any PHPhotoLibraryChangeObserver)
        } else {
            self.library.unregisterChangeObserver(self)
        }
    }

    public func access() -> PhotosAccessState {
        Self.mapAuthorizationStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    public func requestAccess() async -> PhotosAccessState {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return Self.mapAuthorizationStatus(status)
    }

    public func availabilityState() -> PhotosLibraryAvailabilityState {
        guard let reason = self.library.unavailabilityReason as NSError? else {
            return .available
        }
        return Self.classifyAvailabilityError(reason)
    }

    public static func mapAuthorizationStatus(_ status: PHAuthorizationStatus) -> PhotosAccessState {
        switch status {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorized: .full
        case .limited: .limited
        @unknown default: .denied
        }
    }

    /// Maps `PHPhotoLibrary.unavailabilityReason` (`PHError.h` error codes) into a cross-platform state.
    public static func classifyAvailabilityError(_ error: NSError) -> PhotosLibraryAvailabilityState {
        if error.domain == PHPhotosErrorDomain {
            switch error.code {
            case 3114:
                return .volumeOffline
            case 3142:
                return .relinquishingBundle
            case 3143:
                return .switchingSystemLibrary
            case 5423:
                return .inFileProviderSyncRoot
            default:
                return .unavailable(code: error.code)
            }
        }
        return .unavailable(code: error.code)
    }

    public static func classifyChangeError(_ error: NSError) -> PhotoKitChanges {
        if error.domain == PHPhotosErrorDomain {
            if error.code == PHPhotosError.persistentChangeTokenExpired.rawValue {
                return .expired(.tokenExpired)
            }
            if error.code == PHPhotosError.persistentChangeDetailsUnavailable.rawValue {
                return .expired(.detailsUnavailable)
            }
        }
        return .failed(PhotoKitChangeReadError(
            domain: error.domain,
            code: error.code,
            summary: error.localizedDescription
        ))
    }

    /// Reads persistent asset change history since `token` off the main thread.
    /// Verified live on macOS 27.2.1: regular-album add/remove/re-add all emit `.asset` updates.
    public func changes(since token: Data?) async -> PhotoKitChanges {
        guard let token else {
            self.log.notice("photokit change history reset: reason=\(PhotoKitChangeExpiryReason.missingCursor.rawValue, privacy: .public)")
            return .expired(.missingCursor)
        }
        let log = self.log
        return await Self.runOffMain {
            guard let stored = try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: token) else {
                log.notice("photokit change history reset: reason=\(PhotoKitChangeExpiryReason.unreadableCursor.rawValue, privacy: .public)")
                return .expired(.unreadableCursor)
            }
            do {
                let result = try self.library.fetchPersistentChanges(since: stored)
                var inserted: [String] = []
                var updated: [String] = []
                var deleted: [String] = []
                var lastRead = stored
                for change in result {
                    let details = try change.changeDetails(for: .asset)
                    inserted.append(contentsOf: details.insertedLocalIdentifiers)
                    updated.append(contentsOf: details.updatedLocalIdentifiers)
                    deleted.append(contentsOf: details.deletedLocalIdentifiers)
                    lastRead = change.changeToken
                }
                // A later change can already exist when enumeration finishes. Only advance
                // past the changes included in this delta.
                guard let current = Self.archiveToken(lastRead) else {
                    log.notice("photokit change history reset: reason=\(PhotoKitChangeExpiryReason.archiveFailed.rawValue, privacy: .public)")
                    return .expired(.archiveFailed)
                }
                return .delta(inserted: inserted, updated: updated, deleted: deleted, token: current)
            } catch let error as NSError {
                let classified = Self.classifyChangeError(error)
                switch classified {
                case .expired(let reason):
                    log.notice("photokit change history reset: reason=\(reason.rawValue, privacy: .public)")
                case .failed(let failure):
                    log.error("photokit change read failed: domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)")
                case .delta:
                    break
                }
                return classified
            }
        }
    }

    /// Reads one page of persistent asset change history since `token` off the main thread:
    /// changes are admitted in order until one would push the page past the caps, and the
    /// returned token is the last admitted change's, so the next read resumes exactly there.
    func pagedChanges(since token: Data?, maxChanged: Int, maxDeleted: Int) async -> PhotoKitPagedChanges {
        guard let token else {
            self.log.notice("photokit change history reset: reason=\(PhotoKitChangeExpiryReason.missingCursor.rawValue, privacy: .public)")
            return .expired(.missingCursor)
        }
        let log = self.log
        return await Self.runOffMain {
            guard let stored = try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: token) else {
                log.notice("photokit change history reset: reason=\(PhotoKitChangeExpiryReason.unreadableCursor.rawValue, privacy: .public)")
                return .expired(.unreadableCursor)
            }
            do {
                // AnyIterator boxes the iterator, so each call advances it whatever its own semantics.
                let history = AnyIterator(try self.library.fetchPersistentChanges(since: stored).makeIterator())
                let collected = try PhotoChangePage<PHPersistentChangeToken>.collect(
                    maxChanged: maxChanged,
                    maxDeleted: maxDeleted
                ) {
                    guard let change = history.next() else { return nil }
                    let details = try change.changeDetails(for: .asset)
                    return PhotoChangeRecord(
                        inserted: Array(details.insertedLocalIdentifiers),
                        updated: Array(details.updatedLocalIdentifiers),
                        deleted: Array(details.deletedLocalIdentifiers),
                        token: change.changeToken
                    )
                }
                switch collected {
                case .tooLarge(let count):
                    return .tooLarge(count: count)
                case .page(let page, let more):
                    let archived = page.mapCheckpoint { Self.archiveToken($0) }
                    if page.checkpoint != nil, archived.checkpoint == nil {
                        log.notice("photokit change history reset: reason=\(PhotoKitChangeExpiryReason.archiveFailed.rawValue, privacy: .public)")
                        return .expired(.archiveFailed)
                    }
                    // Nothing admitted: stay at the stored position.
                    return .page(archived, token: archived.checkpoint ?? token, more: more)
                }
            } catch let error as NSError {
                switch Self.classifyChangeError(error) {
                case .expired(let reason):
                    log.notice("photokit change history reset: reason=\(reason.rawValue, privacy: .public)")
                    return .expired(reason)
                case .failed(let failure):
                    log.error("photokit change read failed: domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)")
                    return .failed(failure)
                case .delta:
                    return .failed(PhotoKitChangeReadError(domain: error.domain, code: error.code, summary: error.localizedDescription))
                }
            }
        }
    }

    public func currentToken() -> Data? {
        Self.archiveToken(self.library.currentChangeToken)
    }

    public func currentTokenAsync() async -> Data? {
        await Self.runOffMain {
            Self.archiveToken(self.library.currentChangeToken)
        }
    }

    public static func archiveToken(_ token: PHPersistentChangeToken) -> Data? {
        try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }

    public func photoLibraryDidChange(_ changeInstance: PHChange) {
        self.lock.lock()
        let listeners = self.changeListeners
        self.lock.unlock()
        for listener in listeners {
            listener()
        }
    }

    public func photoLibraryDidBecomeUnavailable(_ photoLibrary: PHPhotoLibrary) {
        let state: PhotosLibraryAvailabilityState
        if let reason = photoLibrary.unavailabilityReason as NSError? {
            state = Self.classifyAvailabilityError(reason)
        } else {
            state = .unavailable(code: -1)
        }
        self.log.notice("photokit library became unavailable: \(String(describing: state), privacy: .public)")
        self.lock.lock()
        let listeners = self.availabilityListeners
        self.lock.unlock()
        for listener in listeners {
            listener(state)
        }
    }
}

/// Result of reading one page of PhotoKit persistent change history.
nonisolated enum PhotoKitPagedChanges: Sendable {
    case page(PhotoChangePage<Data>, token: Data, more: Bool)
    case tooLarge(count: Int)
    case expired(PhotoKitChangeExpiryReason)
    case failed(PhotoKitChangeReadError)
}
