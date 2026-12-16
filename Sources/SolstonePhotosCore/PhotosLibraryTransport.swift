// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Outcome of fetching `GET /app/sources/photos/api/state` from the paired journal.
public nonisolated enum PhotosDashboardFetchResult: Equatable, Sendable {
    case ok(PhotosJournalDashboardSummary)
    case notFound
    case failed
}

/// Client-initiated channel to the paired journal's `/app/devices/photos-library/*` routes.
public nonisolated protocol PhotosLibraryTransport: Sendable {
    func checkCapability() async -> Bool?
    func postScanStart(_ payload: PhotosScanStartPayload) async throws
    func postScanBatch(_ payload: PhotosScanBatchPayload) async throws
    func postScanFinish(_ payload: PhotosScanFinishPayload) async throws
    func postScanChanges(_ payload: PhotosScanChangesPayload) async throws
    func postStatus(_ payload: PhotosDeviceStatusPayload) async throws
    func fetchWanted(limit: Int) async throws -> PhotosWantedResponse
    func postCopy(_ payload: PhotosCopyUploadPayload) async throws -> PhotosCopyReceipt
    func fetchDashboardState() async -> PhotosJournalDashboardSummary?
    func fetchDashboardStateResult() async -> PhotosDashboardFetchResult
    func postPause() async throws
    func postResume() async throws
    func postTurnOff() async throws -> PhotosJournalDashboardSummary?
}

public nonisolated extension PhotosLibraryTransport {
    func fetchDashboardState() async -> PhotosJournalDashboardSummary? { nil }
    func fetchDashboardStateResult() async -> PhotosDashboardFetchResult {
        if let summary = await self.fetchDashboardState() {
            return .ok(summary)
        }
        return .failed
    }
    func postPause() async throws {}
    func postResume() async throws {}
    func postTurnOff() async throws -> PhotosJournalDashboardSummary? { nil }
}

/// Typed transport error surfaced by `PhotosLibraryTransport` implementations.
public nonisolated enum PhotosLibraryTransportError: Error, Equatable, Sendable {
    case unpaired
    case sendNotAdmitted
    case invalidURL
    case payloadTooLarge(bytes: Int, limit: Int)
    case httpStatus(Int)
    case higherFidelityPeerActive
    case decodeFailed

    private struct ErrorEnvelope: Decodable {
        let reasonCode: String?

        enum CodingKeys: String, CodingKey {
            case reasonCode = "reason_code"
        }
    }

    /// Classifies a non-2xx HTTP response from `/app/devices/photos-library/*`.
    public static func classifyHTTPFailure(statusCode: Int, data: Data) -> Self {
        if statusCode == 422,
           let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data),
           envelope.reasonCode == "photos_higher_fidelity_peer_active"
        {
            return .higherFidelityPeerActive
        }
        return .httpStatus(statusCode)
    }
}
