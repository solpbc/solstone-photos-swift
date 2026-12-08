// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Authorization state reported by Apple Photos. Full access is required to scan.
public nonisolated enum PhotosAccessState: String, Codable, Equatable, Sendable {
    case notDetermined
    case restricted
    case denied
    case limited
    case full
}

/// Seven-word cross-platform source state shared by iOS and macOS photo views.
public nonisolated enum PhotosSourceState: Codable, Equatable, Sendable {
    case off
    case enrolling
    case readyToSetUp
    case checking
    case active
    case paused
    case needsAttention
}

/// Severity tag for caller-supplied diagnostic log callbacks.
public nonisolated enum PhotosDiagnosticSeverity: Equatable, Sendable {
    case info
    case warning
    case error
}

/// Whether the paired journal lists the source's ingest capability.
/// A failed status read yields `.unknown`, never `.notListed`.
public nonisolated enum PhotosIngestCapability: Equatable, Sendable {
    case unknown
    case listed
    case notListed
}

/// Reason a persisted `PHPersistentChangeToken` could not produce an incremental delta.
public nonisolated enum PhotoKitChangeExpiryReason: String, Equatable, Sendable {
    case missingCursor = "missing"
    case unreadableCursor = "unreadable"
    case tokenExpired = "expired_3105"
    case detailsUnavailable = "details_unavailable_3210"
    case archiveFailed = "archive_failed"
}

/// Non-expiry error reported while reading PhotoKit persistent change history.
public nonisolated struct PhotoKitChangeReadError: Equatable, Sendable {
    public let domain: String
    public let code: Int
    public let summary: String

    public init(domain: String, code: Int, summary: String) {
        self.domain = domain
        self.code = code
        self.summary = summary
    }
}

/// Result of reading PhotoKit persistent change history since a stored cursor.
public nonisolated enum PhotoKitChanges: Equatable, Sendable {
    case expired(PhotoKitChangeExpiryReason)
    case delta(inserted: [String], updated: [String], deleted: [String], token: Data)
    case failed(PhotoKitChangeReadError)

    public static let expired: Self = .expired(.tokenExpired)
}

/// Availability state of the System Photo Library (`PHPhotoLibraryAvailabilityObserver`).
/// On macOS, the library can live on an external volume, move, switch, or sit inside a sync root.
public nonisolated enum PhotosLibraryAvailabilityState: Equatable, Sendable {
    case available
    /// `PHPhotosError` 3114: library volume unmounted/offline.
    case volumeOffline
    /// `PHPhotosError` 3142: library moved, renamed, or deleted.
    case relinquishingBundle
    /// `PHPhotosError` 3143: user switched the System Photo Library.
    case switchingSystemLibrary
    /// `PHPhotosError` 5423: library located inside a File Provider sync root (e.g. iCloud Drive).
    case inFileProviderSyncRoot
    /// Other `PHPhotoLibrary.unavailabilityReason` error code.
    case unavailable(code: Int)
}
