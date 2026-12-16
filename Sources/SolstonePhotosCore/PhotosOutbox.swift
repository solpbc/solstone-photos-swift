// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// One library photo copy, exported and ready to stage in the send queue.
public nonisolated struct PhotosOutboxCopy: Equatable, Sendable {
    public var assetID: String
    public var cloudID: String?
    public var jpeg: Data
    /// The wanted item's capture time, as the journal sent it.
    public var capturedAt: String?
    /// Optional 64-lowercase-hex SHA-256 of the unmodified original still bytes when already
    /// present locally on device (never hydrated from iCloud solely for hashing).
    public var senderOriginalSHA256: String?

    public init(
        assetID: String,
        cloudID: String?,
        jpeg: Data,
        capturedAt: String?,
        senderOriginalSHA256: String? = nil
    ) {
        self.assetID = assetID
        self.cloudID = cloudID
        self.jpeg = jpeg
        self.capturedAt = capturedAt
        self.senderOriginalSHA256 = senderOriginalSHA256
    }
}

/// Wire constants and deterministic ID/timestamp helpers for `/app/devices/ingest` photo items.
public nonisolated enum PhotosOutboxWire {
    public static let capability = "photos_library_ingest"
    public static let partID = "photo"
    public static let filename = "library_photo.jpg"
    public static let contentType = "image/jpeg"
    /// Photos items queued, in flight or in attention, at most. An item the journal refused for
    /// its own envelope, waiting out its pacing in attention, does not count.
    public static let depthLimit = 32
    /// A delivery in the foreground asks for more only while the queue is at or below this.
    public static let refillDepth = 16
    /// Attention outcomes in a row, with no photos delivery between them, that stop leasing.
    public static let breakerThreshold = 3

    /// The send-queue item for an asset: one per asset, so a queued copy is never staged twice.
    public static func itemID(assetID: String) -> UUID {
        PhotosHashing.itemID(forHash: PhotosHashing.sha256Hex(Data("photos-library-asset\u{0}\(assetID)".utf8)))
    }

    /// A capture time later than `now` is taken as `now`.
    public static func createdAt(capturedAt: String?, now: Date) -> Date {
        guard let capturedAt, let captured = Self.date(capturedAt) else { return now }
        return min(captured, now)
    }

    private static func date(_ value: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: value) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value)
    }
}

/// What the send queue has done, read once per round of a background grant.
public nonisolated struct PhotosSendProgress: Equatable, Sendable {
    /// Items of every source the queue has delivered or dropped since launch. Only ever rises.
    public var settled: Int
    /// Items of every source being sent now.
    public var inFlight: Int
    /// Photos items queued, in flight or in attention, leaving out paced refusals (`depth()`).
    public var photosWaiting: Int
    public var endpointHeld: Bool
    /// Seconds until the soonest retry of any source, on the queue's own clock. `nil` when none.
    public var retryDueIn: TimeInterval?
    /// The queue has read its spool but this launch has not let it send yet: a cold launch is
    /// still settling what the last one left.
    public var queueStarting: Bool

    public init(
        settled: Int,
        inFlight: Int,
        photosWaiting: Int,
        endpointHeld: Bool,
        retryDueIn: TimeInterval?,
        queueStarting: Bool = false
    ) {
        self.settled = settled
        self.inFlight = inFlight
        self.photosWaiting = photosWaiting
        self.endpointHeld = endpointHeld
        self.retryDueIn = retryDueIn
        self.queueStarting = queueStarting
    }
}

/// What one round of a background grant's wait on the send queue found.
public nonisolated enum PhotosGrantRound: Equatable, Sendable {
    /// No photos are waiting and nothing is being sent.
    case photosSent
    /// Something settled, or something is being sent and has not run past its grace.
    case progress
    /// Nothing moved, but a retry is due soon on an endpoint the queue can use.
    case waitingOnRetry
    /// Nothing moved because the queue has not started sending yet this launch.
    case queueStarting
    case stall
}

/// Decides one round of a grant's wait. Progress is counted by what the queue settles, never by
/// a total against a baseline, so a refill or another source's new items never read as a stall.
public nonisolated func evaluateGrantRound(
    previousSettled: Int,
    progress: PhotosSendProgress,
    secondsSinceSettle: TimeInterval,
    retryHorizon: TimeInterval,
    inFlightGrace: TimeInterval
) -> PhotosGrantRound {
    if progress.photosWaiting == 0 && progress.inFlight == 0 { return .photosSent }
    if progress.settled > previousSettled { return .progress }
    if progress.inFlight > 0 && secondsSinceSettle < inFlightGrace { return .progress }
    // Bounded by the same grace, so a launch that never starts sending does not hold the grant.
    if progress.queueStarting && secondsSinceSettle < inFlightGrace { return .queueStarting }
    // An overdue retry that a kick did not start is not about to move.
    if !progress.endpointHeld, let due = progress.retryDueIn, due > 0, due <= retryHorizon {
        return .waitingOnRetry
    }
    return .stall
}

/// Outcome reported back when an outbox-queued photo copy finishes leaving the send queue.
public nonisolated enum PhotosOutboxDeliveryOutcome: Equatable, Sendable {
    /// The journal accepted the copy (new or duplicate receipt).
    case delivered
    /// The journal no longer wants this asset; the item was removed without counting as sent.
    case removedInJournal
}

/// The send queue as the photos source sees it.
public nonisolated protocol PhotosOutbox: Sendable {
    /// Whether the send queue has read its spool, waiting a bounded time for it.
    func awaitSpoolLoaded() async -> Bool
    /// Photos items queued, in flight or in attention, leaving out paced refusals.
    func depth() async -> Int
    /// Whether the send queue holds an item for this asset.
    func holds(assetID: String) async -> Bool
    func stage(_ copy: PhotosOutboxCopy) async throws
    /// What the paired journal said about `photos_library_ingest`, starting one read while unknown.
    func ingestCapability() async -> PhotosIngestCapability
    /// Asks the send queue to look for work now.
    func kick() async
    func sendProgress() async -> PhotosSendProgress
    /// Drops all queued or attention-held photo copies when Photos is turned off.
    func clearQueued() async
}

public nonisolated extension PhotosOutbox {
    func clearQueued() async {}
}
