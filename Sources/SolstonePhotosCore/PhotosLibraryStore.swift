// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation
import os

/// Persistent local state for the Photos Library source on this device.
/// Holds no photo pixels and no library metadata rows — only the incremental
/// change token, device-local sent counter, and enable/pause flags.
public nonisolated struct PhotosLibraryDocument: Codable, Equatable, Sendable {
    public var schema: Int = 1
    public var everEnabled = false
    public var enabled = false
    public var paused = false
    public var pendingJournalPause: Bool?
    public var pendingJournalTurnOff = false
    public var scanComplete = false
    public var itemsChecked = 0
    public var itemsTotal = 0
    public var changeToken: Data?
    public var lastScanAt: Date?
    public var lastUploadAt: Date?
    public var sentCount = 0
    public var icloudWaitingCount = 0
    public var lastDashboard: PhotosJournalDashboardSummary?
    public var lastChangeCheckAt: Date?
    public var lastChangeSentAt: Date?
    public var lastFullScanAt: Date?
    public var discoveryError: String?
    public var discoveryErrorSince: Date?
    /// The most recent failed check. With `discoveryErrorSince`, it bounds how long checks have
    /// kept failing, which is not the same as how long ago the first one failed.
    public var discoveryErrorLastAt: Date?
    public var discoveryFailureCount = 0
    public var consecutiveChangeReadFailures = 0
    public var fullRescanFailureCount = 0
    public var nextFullRescanAllowedAt: Date?
    public var pendingRecoveryScan = false
    public var peerDeferralUntil: Date?

    public init(
        schema: Int = 1,
        everEnabled: Bool = false,
        enabled: Bool = false,
        paused: Bool = false,
        pendingJournalPause: Bool? = nil,
        pendingJournalTurnOff: Bool = false,
        scanComplete: Bool = false,
        itemsChecked: Int = 0,
        itemsTotal: Int = 0,
        changeToken: Data? = nil,
        lastScanAt: Date? = nil,
        lastUploadAt: Date? = nil,
        sentCount: Int = 0,
        icloudWaitingCount: Int = 0,
        lastDashboard: PhotosJournalDashboardSummary? = nil,
        lastChangeCheckAt: Date? = nil,
        lastChangeSentAt: Date? = nil,
        lastFullScanAt: Date? = nil,
        discoveryError: String? = nil,
        discoveryErrorSince: Date? = nil,
        discoveryFailureCount: Int = 0,
        consecutiveChangeReadFailures: Int = 0,
        fullRescanFailureCount: Int = 0,
        nextFullRescanAllowedAt: Date? = nil,
        pendingRecoveryScan: Bool = false,
        peerDeferralUntil: Date? = nil
    ) {
        self.schema = schema
        self.everEnabled = everEnabled
        self.enabled = enabled
        self.paused = paused
        self.pendingJournalPause = pendingJournalPause
        self.pendingJournalTurnOff = pendingJournalTurnOff
        self.scanComplete = scanComplete
        self.itemsChecked = itemsChecked
        self.itemsTotal = itemsTotal
        self.changeToken = changeToken
        self.lastScanAt = lastScanAt
        self.lastUploadAt = lastUploadAt
        self.sentCount = sentCount
        self.icloudWaitingCount = icloudWaitingCount
        self.lastDashboard = lastDashboard
        self.lastChangeCheckAt = lastChangeCheckAt
        self.lastChangeSentAt = lastChangeSentAt
        self.lastFullScanAt = lastFullScanAt
        self.discoveryError = discoveryError
        self.discoveryErrorSince = discoveryErrorSince
        self.discoveryFailureCount = discoveryFailureCount
        self.consecutiveChangeReadFailures = consecutiveChangeReadFailures
        self.fullRescanFailureCount = fullRescanFailureCount
        self.nextFullRescanAllowedAt = nextFullRescanAllowedAt
        self.pendingRecoveryScan = pendingRecoveryScan
        self.peerDeferralUntil = peerDeferralUntil
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        self.everEnabled = try c.decodeIfPresent(Bool.self, forKey: .everEnabled) ?? false
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        self.pendingJournalPause = try c.decodeIfPresent(Bool.self, forKey: .pendingJournalPause)
        self.pendingJournalTurnOff = try c.decodeIfPresent(Bool.self, forKey: .pendingJournalTurnOff) ?? false
        self.scanComplete = try c.decodeIfPresent(Bool.self, forKey: .scanComplete) ?? false
        self.itemsChecked = try c.decodeIfPresent(Int.self, forKey: .itemsChecked) ?? 0
        self.itemsTotal = try c.decodeIfPresent(Int.self, forKey: .itemsTotal) ?? 0
        self.changeToken = try c.decodeIfPresent(Data.self, forKey: .changeToken)
        self.lastScanAt = try c.decodeIfPresent(Date.self, forKey: .lastScanAt)
        self.lastUploadAt = try c.decodeIfPresent(Date.self, forKey: .lastUploadAt)
        self.sentCount = try c.decodeIfPresent(Int.self, forKey: .sentCount) ?? 0
        self.icloudWaitingCount = try c.decodeIfPresent(Int.self, forKey: .icloudWaitingCount) ?? 0
        self.lastDashboard = try c.decodeIfPresent(PhotosJournalDashboardSummary.self, forKey: .lastDashboard)
        self.lastChangeCheckAt = try c.decodeIfPresent(Date.self, forKey: .lastChangeCheckAt)
        self.lastChangeSentAt = try c.decodeIfPresent(Date.self, forKey: .lastChangeSentAt)
        self.lastFullScanAt = try c.decodeIfPresent(Date.self, forKey: .lastFullScanAt)
        self.discoveryError = try c.decodeIfPresent(String.self, forKey: .discoveryError)
        self.discoveryErrorSince = try c.decodeIfPresent(Date.self, forKey: .discoveryErrorSince)
        self.discoveryErrorLastAt = try c.decodeIfPresent(Date.self, forKey: .discoveryErrorLastAt)
        self.discoveryFailureCount = try c.decodeIfPresent(Int.self, forKey: .discoveryFailureCount) ?? 0
        self.consecutiveChangeReadFailures = try c.decodeIfPresent(Int.self, forKey: .consecutiveChangeReadFailures) ?? 0
        self.fullRescanFailureCount = try c.decodeIfPresent(Int.self, forKey: .fullRescanFailureCount) ?? 0
        self.nextFullRescanAllowedAt = try c.decodeIfPresent(Date.self, forKey: .nextFullRescanAllowedAt)
        self.pendingRecoveryScan = try c.decodeIfPresent(Bool.self, forKey: .pendingRecoveryScan) ?? false
        self.peerDeferralUntil = try c.decodeIfPresent(Date.self, forKey: .peerDeferralUntil)
    }
}

/// Atomic JSON store for `PhotosLibraryDocument`.
@MainActor
public final class PhotosLibraryStore {
    public let fileURL: URL
    private let fileManager: FileManager
    private let log: Logger
    public var document = PhotosLibraryDocument()
    private var persisted: PhotosLibraryDocument?

    public init(
        fileURL: URL,
        fileManager: FileManager = .default,
        loggerSubsystem: String = "app.solstone.photos"
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.log = Logger(subsystem: loggerSubsystem, category: "photos-library")
        self.load()
    }

    public static func defaultFileURL(
        appSubdirectory: String? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let root = appSubdirectory.map { base.appendingPathComponent($0, isDirectory: true) } ?? base
        return root
            .appendingPathComponent("PhotosLibrary", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    public func load() {
        guard self.fileManager.fileExists(atPath: self.fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: self.fileURL)
            let decoded = try JSONDecoder().decode(PhotosLibraryDocument.self, from: data)
            guard decoded.schema == 1 else {
                self.log.error("photos library state unsupported schema: \(decoded.schema, privacy: .public)")
                return
            }
            self.document = decoded
            self.persisted = decoded
        } catch {
            self.log.error("photos library state decode failed")
        }
    }

    public func save() {
        if self.persisted == self.document { return }
        do {
            try self.fileManager.createDirectory(
                at: self.fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(self.document)
            try data.write(to: self.fileURL, options: .atomic)
            self.persisted = self.document
            try? self.fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: self.fileURL.path
            )
            var written = self.fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? written.setResourceValues(values)
        } catch {
            self.log.error("photos library state save failed")
        }
    }

    /// Clear device-local sync state when pairing to a new journal while preserving OS PhotoKit
    /// permission.
    public func resetForNewPairing() {
        self.document = PhotosLibraryDocument()
        self.save()
    }
}
