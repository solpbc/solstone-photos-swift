// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Live authorization and configuration snapshot for one watched photo folder, re-queried
/// before every network effect, disk read, pixel upload, and durable state commit.
public nonisolated struct FolderPhotoLivePolicy: Equatable, Sendable {
    public let folderID: String
    public let displayName: String
    public let interpretation: FolderPhotoInterpretation
    public let keepOriginals: Bool
    public let facet: String?
    public let isPaused: Bool
    /// True while this pass is still authorized to sync metadata/config/status and commit state.
    public let canSyncMetadata: Bool
    /// True while this pass is still authorized to fetch wanted items, read photo pixels, and upload.
    public let canTransferPixels: Bool
    /// True while this pass may hydrate cloud-only placeholders on demand for selected photos.
    public let allowRemoteCloudFetch: Bool
    /// Monotonic configuration generation bumped on owner settings changes (`interpretation`,
    /// `keepOriginals`, `facet`, `paused`) so an in-flight `configure` never clears a newer change.
    public let configGeneration: UInt64

    public init(
        folderID: String,
        displayName: String,
        interpretation: FolderPhotoInterpretation,
        keepOriginals: Bool,
        facet: String?,
        isPaused: Bool,
        canSyncMetadata: Bool,
        canTransferPixels: Bool,
        allowRemoteCloudFetch: Bool,
        configGeneration: UInt64 = 0
    ) {
        self.folderID = folderID
        self.displayName = displayName
        self.interpretation = interpretation
        self.keepOriginals = keepOriginals
        self.facet = facet
        self.isPaused = isPaused
        self.canSyncMetadata = canSyncMetadata
        self.canTransferPixels = canTransferPixels
        self.allowRemoteCloudFetch = allowRemoteCloudFetch
        self.configGeneration = configGeneration
    }
}

/// Normalized pixel-upload reply for `POST /app/devices/ingest` (`source = "photos"`).
public nonisolated enum FolderPhotoPixelUploadOutcome: Sendable {
    case ack(PhotoPixelReceiptAck)
    case disabled
    case scanRestart
    case busy(retryAfterSeconds: TimeInterval?)
    case transient
    case rejected(statusCode: Int, reasonCode: String?)
}

/// Transport contract shared by macOS and iOS folder-photo sync adapters.
public nonisolated protocol FolderPhotoSyncTransport: Sendable {
    func postScanStart(_ request: FolderPhotoScanStartRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanStartResponse>
    func postScanBatch(_ request: FolderPhotoScanBatchRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanBatchResponse>
    func postScanFinish(_ request: FolderPhotoScanFinishRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanFinishResponse>
    func postScanChanges(_ request: FolderPhotoScanChangesRequest) async -> FolderPhotoRouteOutcome<FolderPhotoScanChangesResponse>
    func postConfigure(_ request: FolderPhotoConfigureRequest) async -> FolderPhotoRouteOutcome<PhotoCollectionStatus>
    func fetchStatus(folderID: String) async -> FolderPhotoRouteOutcome<FolderPhotoStatusResponse>
    func fetchWanted(folderID: String, limit: Int) async -> FolderPhotoRouteOutcome<FolderPhotoWantedResponse>
    func postNonCopy(_ request: PhotoNonCopyReport) async -> FolderPhotoRouteOutcome<FolderPhotoNonCopyResponse>
    func uploadPixels(
        filename: String,
        bytes: Data,
        metaPhoto: MetaPhotoUpload,
        capturedAt: String?,
        isCurrent: @escaping @Sendable () async -> Bool
    ) async -> FolderPhotoPixelUploadOutcome
}

/// Result of one off-actor folder walk + bounded (`<= 256 KiB`) header/XMP metadata probe pass.
public nonisolated struct FolderPhotoWalkProbeOutcome: Sendable {
    public let state: FolderPhotoSyncState
    public let completeListing: Bool
    public let changed: Bool

    public init(state: FolderPhotoSyncState, completeListing: Bool, changed: Bool) {
        self.state = state
        self.completeListing = completeListing
        self.changed = changed
    }
}

/// Native platform host boundary for `FolderPhotoSyncRunner`.
/// Platform adapters own scheduling, storage, security-scoped grants, file reads, cloud eviction,
/// and live epoch/folder checks; `FolderPhotoSyncRunner` owns route ordering, outcome handling,
/// retry/disable/restart transitions, concurrent state merging, and per-effect live gating.
public nonisolated protocol FolderPhotoSyncHost: Sendable {
    /// Returns current live policy for this pass's captured epoch, or `nil` if the folder was
    /// removed, turned off, disabled, repointed, unpaired, or bumped to a newer epoch.
    func livePolicy() async -> FolderPhotoLivePolicy?
    /// Loads current persisted state for this pass's epoch; returns `nil` on corrupt state or epoch mismatch.
    func loadState() async -> FolderPhotoSyncState?
    /// Reads latest persisted state (if still on this epoch) to merge concurrent owner mutations
    /// that arrived while an off-actor walk or preparation was in flight.
    func latestStateForMerge() async -> FolderPhotoSyncState?
    /// Durably commits `state` (and optional canonical `status`) ONLY if this pass's epoch and
    /// folder opt-in are still current. Returns `false` if stale (never recreates deleted state).
    func commitState(_ state: FolderPhotoSyncState, status: PhotoCollectionStatus?) async -> Bool
    /// Performs off-actor non-hydrating folder walk and bounded (`<= 256 KiB`) header/XMP probes.
    func performWalkAndProbes(state: FolderPhotoSyncState) async -> FolderPhotoWalkProbeOutcome?
    /// Prepares one journal-selected wanted item (`preview_512` or `original`) off-actor.
    func prepareWanted(
        candidateID: String,
        state: FolderPhotoSyncState,
        allowRemote: Bool
    ) async -> (state: FolderPhotoSyncState, outcome: FolderPhotoWantedPreparationOutcome)
    /// Releases a cloud copy downloaded solely for this photo upload.
    func releaseCloudDownload(relativePath: String, sizeBytes: UInt64, mtimeMs: Int64) async
    /// Records `404 folder_photos_disabled` on the host adapter.
    func markFolderPhotosDisabled() async
    /// Schedules per-folder retry backoff (`423 photos_scan_busy` / `Retry-After`).
    func scheduleRetryAfter(milliseconds: Int64) async
}

/// Shared watched-folder photo sync orchestrator used by both macOS and iOS adapters.
///
/// Enforces:
/// - Canonical route ordering (`scan/start -> scan/batch* -> scan/finish -> configure ->
///   scan/changes* -> status -> wanted -> prepareWanted -> non-copy / upload -> refresh status`).
/// - Live `host.livePolicy()` checks before and after every network/disk suspension point so
///   pausing, turning off, disabling photos, or removing a folder immediately halts reads,
///   uploads, and disk writes without recreating deleted state.
/// - Single shared outcome handling for `404 folder_photos_disabled`, `409 photos_scan_restart`,
///   `423 photos_scan_busy` / `Retry-After`, transient retries, and permanent rejections.
public nonisolated enum FolderPhotoSyncRunner {
    public static let defaultWantedLimit = 16

    /// Flushes queued offline `configure(turn_off: true)` requests for turned-off or removed folders.
    public static func flushPendingTurnOffs(
        folderIDs: [String],
        transport: any FolderPhotoSyncTransport,
        isCurrent: @escaping @Sendable () async -> Bool,
        onCleared: @escaping @Sendable (String) async -> Void,
        onDisabled: @escaping @Sendable () async -> Void
    ) async {
        for folderID in folderIDs {
            guard !Task.isCancelled, await isCurrent() else { return }
            let req = FolderPhotoConfigureRequest(folderID: folderID, turnOff: true)
            switch await transport.postConfigure(req) {
            case .ok:
                await onCleared(folderID)
            case .rejected(let code, _) where code == 404:
                await onCleared(folderID)
            case .disabled:
                await onDisabled()
                return
            case .busy, .scanRestart, .transient, .rejected:
                break
            }
        }
    }

    /// Runs one complete watched-folder photo sync pass with per-effect and per-commit live gating.
    public static func runPass(
        deviceName: String,
        deviceKind: String,
        wantedLimit: Int = defaultWantedLimit,
        host: any FolderPhotoSyncHost,
        transport: any FolderPhotoSyncTransport
    ) async {
        guard !Task.isCancelled,
              let initialPolicy = await host.livePolicy(),
              initialPolicy.canSyncMetadata,
              var state = await host.loadState()
        else { return }
        let folderID = initialPolicy.folderID
        var seenConfigGeneration = initialPolicy.configGeneration
        var seenOlderScanRequested = state.olderPhotoHistoryScanRequested
        var seenHistoryUnlockGeneration = state.historyUnlockGeneration

        // 1. Off-actor walk + bounded header/XMP probes (<= 256 KiB; 0 reads for placeholders).
        var walkComplete = false
        if let walkProbe = await host.performWalkAndProbes(state: state) {
            guard !Task.isCancelled,
                  let postWalkPolicy = await host.livePolicy(),
                  postWalkPolicy.canSyncMetadata
            else { return }
            var merged = walkProbe.state
            guard await Self.mergeConcurrentMutations(
                into: &merged,
                currentPolicy: postWalkPolicy,
                seenConfigGeneration: &seenConfigGeneration,
                seenOlderScanRequested: &seenOlderScanRequested,
                seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                host: host
            ) else { return }
            state = merged
            walkComplete = walkProbe.completeListing
            if walkProbe.changed {
                guard await host.commitState(state, status: nil) else { return }
            }
        }

        // 2. Full scan (`scan/start -> scan/batch* -> scan/finish`).
        // If the journal already reported `.off` and no explicit device re-enable is pending,
        // skip routine scans/configures/changes and only refresh status (read-only on tombstone).
        let turnedOffInactive = state.lastStatus?.state == "off" && !state.pendingActivate
        if !turnedOffInactive && state.canRunFullScan {
            // 2a. If a previous initial `scan/start` durably spent `initialSetupSent` before hitting
            //     the wire and never received a reply (`initialSeedUnconfirmed && !scanCompleted`),
            //     probe read-only `/photos/status`:
            //     - `state == "ready_to_set_up" && substate == "never_set_up" && interpretation == nil`
            //       proves the initial request never reached the journal -> re-arm `initialSetupSent = false`
            //       so initial metadata (`keep_originals`, `facet`, `interpretation`, `display_name`) is seeded.
            //     - Any other status proves the collection already exists (or is turned off) -> confirm
            //       `initialSeedUnconfirmed = false` and omit ALL initial fields on retry so newer Sources
            //       settings can never be overwritten even on 15.9 journals.
            if state.initialSetupSent && state.initialSeedUnconfirmed && !state.scanCompleted {
                switch await transport.fetchStatus(folderID: folderID) {
                case .ok(let probeResp):
                    guard let afterProbe = await host.livePolicy(), afterProbe.canSyncMetadata else { return }
                    state.hydrateStatus(probeResp.status)
                    if probeResp.status.state == "off" && !state.pendingActivate {
                        state.initialSeedUnconfirmed = false
                        guard await Self.mergeConcurrentMutations(
                            into: &state,
                            currentPolicy: afterProbe,
                            seenConfigGeneration: &seenConfigGeneration,
                            seenOlderScanRequested: &seenOlderScanRequested,
                            seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                            host: host
                        ) else { return }
                        _ = await host.commitState(state, status: probeResp.status)
                        return
                    }
                    let neverSetUp = probeResp.status.state == "ready_to_set_up"
                        && probeResp.status.substate == "never_set_up"
                        && probeResp.status.interpretation == nil
                    if neverSetUp {
                        state.initialSetupSent = false
                    } else {
                        state.initialSeedUnconfirmed = false
                        guard await Self.mergeConcurrentMutations(
                            into: &state,
                            currentPolicy: afterProbe,
                            seenConfigGeneration: &seenConfigGeneration,
                            seenOlderScanRequested: &seenOlderScanRequested,
                            seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                            host: host
                        ) else { return }
                        guard await host.commitState(state, status: probeResp.status) else { return }
                    }
                case .disabled:
                    await host.markFolderPhotosDisabled(); return
                case .scanRestart:
                    await Self.handleScanRestart(
                        state: &state,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ); return
                case .busy(let seconds):
                    await Self.scheduleBusy(seconds: seconds, host: host); return
                case .transient:
                    return
                case .rejected:
                    await Self.refreshTurnedOffStatus(
                        folderID: folderID,
                        state: &state,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host,
                        transport: transport
                    )
                    return
                }
            }

            guard !Task.isCancelled,
                  let scanPolicy = await host.livePolicy(),
                  scanPolicy.canSyncMetadata,
                  let full = state.buildFullScan(
                    folderID: folderID,
                    scanID: "scan-\(UUID().uuidString.lowercased())",
                    displayName: scanPolicy.displayName,
                    deviceName: deviceName,
                    deviceKind: deviceKind,
                    interpretation: scanPolicy.interpretation,
                    keepOriginals: scanPolicy.keepOriginals,
                    facet: scanPolicy.facet
                  )
            else { return }

            // 2b. Durably spend BOTH `pendingActivate = false` and initial metadata
            //     (`initialSetupSent = true`, `initialSeedUnconfirmed = true`) BEFORE `scan/start`
            //     hits the wire (fail-closed if disk commit fails -> ZERO `scan/start` sent):
            //     - If the journal accepts `scan/start` and the reply is lost, a retry neither
            //       resurrects a subsequent H `turn_off` tombstone nor replays initial
            //       `keep_originals`/`facet`/`interpretation`/`display_name` (even on 15.9).
            //     - If the request never reached the journal, the next pass recovers initial
            //       metadata via `/photos/status` returning `substate == "never_set_up"`.
            let spendingActivate = full.start.activate && state.pendingActivate
            let spendingInitialSeed = !state.initialSetupSent
            let sentConfigGen = scanPolicy.configGeneration
            if spendingActivate || spendingInitialSeed {
                if spendingActivate {
                    state.pendingActivate = false
                }
                if spendingInitialSeed {
                    state.initialSetupSent = true
                    state.initialSeedUnconfirmed = true
                }
                guard await Self.mergeConcurrentMutations(
                    into: &state,
                    currentPolicy: scanPolicy,
                    seenConfigGeneration: &seenConfigGeneration,
                    seenOlderScanRequested: &seenOlderScanRequested,
                    seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                    host: host
                ) else { return }
                guard await host.commitState(state, status: nil) else { return }

                // Preserve any post-confirm edit that raced between reading `scanPolicy` and
                // durably persisting `initialSetupSent = true`.
                if spendingInitialSeed,
                   let postSpendPolicy = await host.livePolicy(),
                   postSpendPolicy.canSyncMetadata,
                   postSpendPolicy.configGeneration != sentConfigGen
                {
                    if postSpendPolicy.keepOriginals != scanPolicy.keepOriginals {
                        state.markKeepOriginalsDirty()
                    }
                    if postSpendPolicy.facet != scanPolicy.facet {
                        state.markFacetDirty()
                    }
                    if postSpendPolicy.interpretation != scanPolicy.interpretation {
                        state.markInterpretationDirty()
                    }
                    if postSpendPolicy.displayName != scanPolicy.displayName {
                        state.markDisplayNameDirty()
                    }
                    guard await Self.mergeConcurrentMutations(
                        into: &state,
                        currentPolicy: postSpendPolicy,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ) else { return }
                    guard await host.commitState(state, status: nil) else { return }
                }
            }

            switch await transport.postScanStart(full.start) {
            case .ok(let startResp):
                guard let afterStart = await host.livePolicy(), afterStart.canSyncMetadata else { return }
                let wasUnconfirmed = state.initialSeedUnconfirmed || !state.initialSetupSent
                state.markScanStarted(collection: startResp.collection, activated: full.start.activate)
                if wasUnconfirmed {
                    guard await Self.mergeConcurrentMutations(
                        into: &state,
                        currentPolicy: afterStart,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ) else { return }
                    guard await host.commitState(state, status: nil) else { return }
                }
            case .disabled:
                await host.markFolderPhotosDisabled(); return
            case .scanRestart:
                await Self.handleScanRestart(
                    state: &state,
                    seenConfigGeneration: &seenConfigGeneration,
                    seenOlderScanRequested: &seenOlderScanRequested,
                    seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                    host: host
                ); return
            case .busy(let seconds):
                await Self.scheduleBusy(seconds: seconds, host: host); return
            case .transient:
                return
            case .rejected:
                await Self.refreshTurnedOffStatus(
                    folderID: folderID,
                    state: &state,
                    seenConfigGeneration: &seenConfigGeneration,
                    seenOlderScanRequested: &seenOlderScanRequested,
                    seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                    host: host,
                    transport: transport
                )
                return
            }

            for batch in full.batches {
                guard !Task.isCancelled,
                      let batchPolicy = await host.livePolicy(),
                      batchPolicy.canSyncMetadata
                else { return }
                switch await transport.postScanBatch(batch) {
                case .ok:
                    continue
                case .disabled:
                    await host.markFolderPhotosDisabled(); return
                case .scanRestart:
                    await Self.handleScanRestart(
                        state: &state,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ); return
                case .busy(let seconds):
                    await Self.scheduleBusy(seconds: seconds, host: host); return
                case .transient:
                    return
                case .rejected:
                    await Self.refreshTurnedOffStatus(
                        folderID: folderID,
                        state: &state,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host,
                        transport: transport
                    )
                    return
                }
            }

            guard !Task.isCancelled,
                  let finishPolicy = await host.livePolicy(),
                  finishPolicy.canSyncMetadata
            else { return }
            switch await transport.postScanFinish(full.finish) {
            case .ok(let finishResp):
                guard let afterFinish = await host.livePolicy(), afterFinish.canSyncMetadata else { return }
                state.markFullScanFinished(sentRevisions: full.sentRevisions, status: finishResp.status)
                guard await Self.mergeConcurrentMutations(
                    into: &state,
                    currentPolicy: afterFinish,
                    seenConfigGeneration: &seenConfigGeneration,
                    seenOlderScanRequested: &seenOlderScanRequested,
                    seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                    host: host
                ) else { return }
                guard await host.commitState(state, status: finishResp.status) else { return }
            case .disabled:
                await host.markFolderPhotosDisabled(); return
            case .scanRestart:
                await Self.handleScanRestart(
                    state: &state,
                    seenConfigGeneration: &seenConfigGeneration,
                    seenOlderScanRequested: &seenOlderScanRequested,
                    seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                    host: host
                ); return
            case .busy(let seconds):
                await Self.scheduleBusy(seconds: seconds, host: host); return
            case .transient:
                return
            case .rejected:
                await Self.refreshTurnedOffStatus(
                    folderID: folderID,
                    state: &state,
                    seenConfigGeneration: &seenConfigGeneration,
                    seenOlderScanRequested: &seenOlderScanRequested,
                    seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                    host: host,
                    transport: transport
                )
                return
            }
        }

        // 3. Pending configure (`interpretation`, `keep_originals`, `paused`, `facet`, conditional `initial_range = "none"`).
        if !turnedOffInactive {
            if let cfgPolicy = await host.livePolicy(), cfgPolicy.canSyncMetadata {
                guard await Self.mergeConcurrentMutations(
                    into: &state,
                    currentPolicy: cfgPolicy,
                    seenConfigGeneration: &seenConfigGeneration,
                    seenOlderScanRequested: &seenOlderScanRequested,
                    seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                    host: host
                ) else { return }
                if let cfg = state.buildConfigure(
                    folderID: folderID,
                    displayName: cfgPolicy.displayName,
                    interpretation: cfgPolicy.interpretation,
                    keepOriginals: cfgPolicy.keepOriginals,
                    paused: cfgPolicy.isPaused,
                    facet: cfgPolicy.facet
                ) {
                    switch await transport.postConfigure(cfg) {
                    case .ok(let status):
                        guard let afterCfg = await host.livePolicy(), afterCfg.canSyncMetadata else { return }
                        state.markConfigured(status: status, sentRequest: cfg)
                        guard await Self.mergeConcurrentMutations(
                            into: &state,
                            currentPolicy: afterCfg,
                            justConsumedConfig: true,
                            seenConfigGeneration: &seenConfigGeneration,
                            seenOlderScanRequested: &seenOlderScanRequested,
                            seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                            host: host
                        ) else { return }
                        guard await host.commitState(state, status: status) else { return }
                    case .disabled:
                        await host.markFolderPhotosDisabled(); return
                    case .scanRestart:
                        await Self.handleScanRestart(
                            state: &state,
                            seenConfigGeneration: &seenConfigGeneration,
                            seenOlderScanRequested: &seenOlderScanRequested,
                            seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                            host: host
                        ); return
                    case .busy(let seconds):
                        await Self.scheduleBusy(seconds: seconds, host: host); return
                    case .transient:
                        return
                    case .rejected:
                        await Self.refreshTurnedOffStatus(
                            folderID: folderID,
                            state: &state,
                            seenConfigGeneration: &seenConfigGeneration,
                            seenOlderScanRequested: &seenOlderScanRequested,
                            seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                            host: host,
                            transport: transport
                        )
                        return
                    }
                }
            } else {
                return
            }

            // 4. Incremental metadata changes (`scan/changes`).
            for chunk in state.buildChanges(folderID: folderID, completeListing: walkComplete) {
                guard !Task.isCancelled,
                      let changesPolicy = await host.livePolicy(),
                      changesPolicy.canSyncMetadata
                else { return }
                switch await transport.postScanChanges(chunk.request) {
                case .ok(let resp):
                    guard let afterChanges = await host.livePolicy(), afterChanges.canSyncMetadata else { return }
                    state.markChangesApplied(
                        sentRevisions: chunk.sentRevisions,
                        sentRemovedIDs: chunk.sentRemovedIDs,
                        status: resp.status
                    )
                    guard await Self.mergeConcurrentMutations(
                        into: &state,
                        currentPolicy: afterChanges,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ) else { return }
                    guard await host.commitState(state, status: resp.status) else { return }
                case .disabled:
                    await host.markFolderPhotosDisabled(); return
                case .scanRestart:
                    await Self.handleScanRestart(
                        state: &state,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ); return
                case .busy(let seconds):
                    await Self.scheduleBusy(seconds: seconds, host: host); return
                case .transient:
                    return
                case .rejected:
                    await Self.refreshTurnedOffStatus(
                        folderID: folderID,
                        state: &state,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host,
                        transport: transport
                    )
                    return
                }
            }
        }

        // 5. Hydrate canonical status (restores runtime `collection.device_cid` after restart).
        guard !Task.isCancelled,
              let preStatusPolicy = await host.livePolicy(),
              preStatusPolicy.canSyncMetadata
        else { return }
        switch await transport.fetchStatus(folderID: folderID) {
        case .ok(let resp):
            guard let afterStatus = await host.livePolicy(), afterStatus.canSyncMetadata else { return }
            if resp.status.state == "off" {
                state.pendingWanted.removeAll()
            }
            state.hydrateStatus(resp.status)
            guard await Self.mergeConcurrentMutations(
                into: &state,
                currentPolicy: afterStatus,
                seenConfigGeneration: &seenConfigGeneration,
                seenOlderScanRequested: &seenOlderScanRequested,
                seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                host: host
            ) else { return }
            guard await host.commitState(state, status: resp.status) else { return }
            if resp.status.state == "off" {
                return
            }
            if resp.status.state == "paused" {
                // Folder is paused in the journal: retain pending wanted leases for resume and
                // do not prepare, read, or upload them on this pass.
                return
            }
        case .disabled:
            await host.markFolderPhotosDisabled(); return
        case .scanRestart:
            await Self.handleScanRestart(
                state: &state,
                seenConfigGeneration: &seenConfigGeneration,
                seenOlderScanRequested: &seenOlderScanRequested,
                seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                host: host
            ); return
        case .busy(let seconds):
            await Self.scheduleBusy(seconds: seconds, host: host); return
        case .transient, .rejected:
            return
        }

        // 6. Poll wanted list and upload selected copies ONLY while `canTransferPixels == true`.
        guard !Task.isCancelled,
              let preWantedPolicy = await host.livePolicy(),
              preWantedPolicy.canTransferPixels
        else { return }

        var holdRetainedLeases = false
        switch await transport.fetchWanted(folderID: folderID, limit: wantedLimit) {
        case .ok(let wantedResp):
            // Re-check live folder policy BEFORE committing or reading pixels so any pause,
            // turn-off, disable, or removal that occurred while `/wanted` was in flight stops
            // cleanly with zero file reads, zero uploads, and zero recreated state.
            guard !Task.isCancelled,
                  let postWantedPolicy = await host.livePolicy(),
                  postWantedPolicy.canTransferPixels
            else { return }
            state.applyWantedResponse(wantedResp)
            guard await Self.mergeConcurrentMutations(
                into: &state,
                currentPolicy: postWantedPolicy,
                seenConfigGeneration: &seenConfigGeneration,
                seenOlderScanRequested: &seenOlderScanRequested,
                seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                host: host
            ) else { return }
            guard await host.commitState(state, status: nil) else { return }
            holdRetainedLeases = wantedResp.paused || wantedResp.backpressured
        case .disabled:
            await host.markFolderPhotosDisabled(); return
        case .scanRestart:
            await Self.handleScanRestart(
                state: &state,
                seenConfigGeneration: &seenConfigGeneration,
                seenOlderScanRequested: &seenOlderScanRequested,
                seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                host: host
            ); return
        case .busy(let seconds):
            await Self.scheduleBusy(seconds: seconds, host: host); return
        case .transient, .rejected:
            return
        }

        // When the journal reports folder pause (`paused: true`) or backpressure (`backpressured: true`),
        // retain any previously leased items in `pendingWanted` for resume without preparing, reading,
        // or uploading them on this pass.
        if holdRetainedLeases {
            return
        }

        let candidateIDs = state.pendingWanted.keys.sorted()
        var deliveredAny = false
        for cid in candidateIDs {
            guard !Task.isCancelled,
                  let prePrepPolicy = await host.livePolicy(),
                  prePrepPolicy.canTransferPixels
            else { return }

            let (preparedState, outcome) = await host.prepareWanted(
                candidateID: cid,
                state: state,
                allowRemote: prePrepPolicy.allowRemoteCloudFetch
            )

            // Re-check live policy immediately after off-actor preparation before committing or sending!
            guard !Task.isCancelled,
                  let postPrepPolicy = await host.livePolicy(),
                  postPrepPolicy.canTransferPixels
            else {
                if case .upload(_, _, _, _, let relPath, let sizeBytes, let mtimeMs, let downloadedFromCloud) = outcome,
                   downloadedFromCloud
                {
                    await host.releaseCloudDownload(relativePath: relPath, sizeBytes: sizeBytes, mtimeMs: mtimeMs)
                }
                return
            }

            var nextState = preparedState
            guard await Self.mergeConcurrentMutations(
                into: &nextState,
                currentPolicy: postPrepPolicy,
                seenConfigGeneration: &seenConfigGeneration,
                seenOlderScanRequested: &seenOlderScanRequested,
                seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                host: host
            ) else {
                if case .upload(_, _, _, _, let relPath, let sizeBytes, let mtimeMs, let downloadedFromCloud) = outcome,
                   downloadedFromCloud
                {
                    await host.releaseCloudDownload(relativePath: relPath, sizeBytes: sizeBytes, mtimeMs: mtimeMs)
                }
                return
            }
            state = nextState
            guard await host.commitState(state, status: nil) else {
                if case .upload(_, _, _, _, let relPath, let sizeBytes, let mtimeMs, let downloadedFromCloud) = outcome,
                   downloadedFromCloud
                {
                    await host.releaseCloudDownload(relativePath: relPath, sizeBytes: sizeBytes, mtimeMs: mtimeMs)
                }
                return
            }

            switch outcome {
            case .nothingToDo, .holdOffline, .needsCollectionHydration:
                break

            case .nonCopy(let report):
                guard let preNonCopy = await host.livePolicy(), preNonCopy.canTransferPixels else { return }
                switch await transport.postNonCopy(report) {
                case .ok:
                    guard let afterNonCopy = await host.livePolicy(), afterNonCopy.canSyncMetadata else { return }
                    state.releaseWantedAfterNonCopy(candidateID: report.candidateID, wantedRevision: report.wantedRevision)
                    guard await Self.mergeConcurrentMutations(
                        into: &state,
                        currentPolicy: afterNonCopy,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ) else { return }
                    guard await host.commitState(state, status: nil) else { return }
                    deliveredAny = true
                case .disabled:
                    await host.markFolderPhotosDisabled(); return
                case .scanRestart:
                    await Self.handleScanRestart(
                        state: &state,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ); return
                case .busy(let seconds):
                    await Self.scheduleBusy(seconds: seconds, host: host); return
                case .transient:
                    return
                case .rejected:
                    break
                }

            case .upload(let filename, let bytes, let metaPhoto, let capturedAt, let relPath, let sizeBytes, let mtimeMs, let downloadedFromCloud):
                let uploadResult = await transport.uploadPixels(
                    filename: filename,
                    bytes: bytes,
                    metaPhoto: metaPhoto,
                    capturedAt: capturedAt,
                    isCurrent: {
                        guard let current = await host.livePolicy() else { return false }
                        return current.canTransferPixels
                    }
                )
                switch uploadResult {
                case .ack(let ack):
                    let released = (metaPhoto.assetID == cid)
                        && state.applyPixelReceiptAck(
                            ack,
                            expectedCollection: metaPhoto.collection,
                            expectedCandidateID: cid,
                            expectedWantedRevision: metaPhoto.wantedRevision
                        )
                    if released && downloadedFromCloud {
                        await host.releaseCloudDownload(relativePath: relPath, sizeBytes: sizeBytes, mtimeMs: mtimeMs)
                    }
                    guard let afterAck = await host.livePolicy(), afterAck.canSyncMetadata else { return }
                    guard await Self.mergeConcurrentMutations(
                        into: &state,
                        currentPolicy: afterAck,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ) else { return }
                    guard await host.commitState(state, status: nil) else { return }
                    if released {
                        deliveredAny = true
                    }
                case .disabled:
                    if downloadedFromCloud {
                        await host.releaseCloudDownload(relativePath: relPath, sizeBytes: sizeBytes, mtimeMs: mtimeMs)
                    }
                    await host.markFolderPhotosDisabled(); return
                case .scanRestart:
                    if downloadedFromCloud {
                        await host.releaseCloudDownload(relativePath: relPath, sizeBytes: sizeBytes, mtimeMs: mtimeMs)
                    }
                    await Self.handleScanRestart(
                        state: &state,
                        seenConfigGeneration: &seenConfigGeneration,
                        seenOlderScanRequested: &seenOlderScanRequested,
                        seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                        host: host
                    ); return
                case .busy(let seconds):
                    await Self.scheduleBusy(seconds: seconds, host: host); return
                case .transient:
                    return
                case .rejected:
                    if downloadedFromCloud {
                        await host.releaseCloudDownload(relativePath: relPath, sizeBytes: sizeBytes, mtimeMs: mtimeMs)
                    }
                    break
                }
            }
        }

        if deliveredAny,
           let postDeliverPolicy = await host.livePolicy(),
           postDeliverPolicy.canSyncMetadata,
           case .ok(let refreshed) = await transport.fetchStatus(folderID: folderID),
           let afterRefresh = await host.livePolicy(),
           afterRefresh.canSyncMetadata
        {
            state.hydrateStatus(refreshed.status)
            guard await Self.mergeConcurrentMutations(
                into: &state,
                currentPolicy: afterRefresh,
                seenConfigGeneration: &seenConfigGeneration,
                seenOlderScanRequested: &seenOlderScanRequested,
                seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
                host: host
            ) else { return }
            _ = await host.commitState(state, status: refreshed.status)
        }
    }

    private static func mergeConcurrentMutations(
        into state: inout FolderPhotoSyncState,
        currentPolicy: FolderPhotoLivePolicy,
        justConsumedConfig: Bool = false,
        seenConfigGeneration: inout UInt64,
        seenOlderScanRequested: inout Bool,
        seenHistoryUnlockGeneration: inout UInt64,
        host: any FolderPhotoSyncHost
    ) async -> Bool {
        guard let concurrent = await host.latestStateForMerge() else {
            return false
        }
        let configGenChanged = currentPolicy.configGeneration != seenConfigGeneration
        if configGenChanged {
            state.mergeDirtyConfigFields(from: concurrent)
            seenConfigGeneration = currentPolicy.configGeneration
        } else if !justConsumedConfig {
            state.mergeDirtyConfigFields(from: concurrent)
        }
        if concurrent.olderPhotoHistoryScanRequested && !seenOlderScanRequested {
            state.scanOlderPhotoHistory()
            seenOlderScanRequested = true
        }
        if concurrent.historyUnlockGeneration != seenHistoryUnlockGeneration {
            if let pendingRange = concurrent.pendingRange ?? concurrent.pendingWidenRange {
                state.unlockHistory(range: pendingRange)
            }
            state.historyUnlockGeneration = concurrent.historyUnlockGeneration
            seenHistoryUnlockGeneration = concurrent.historyUnlockGeneration
        }
        return true
    }

    private static func handleScanRestart(
        state: inout FolderPhotoSyncState,
        seenConfigGeneration: inout UInt64,
        seenOlderScanRequested: inout Bool,
        seenHistoryUnlockGeneration: inout UInt64,
        host: any FolderPhotoSyncHost
    ) async {
        guard let afterRestart = await host.livePolicy(), afterRestart.canSyncMetadata else { return }
        state.handleScanRestart()
        guard await Self.mergeConcurrentMutations(
            into: &state,
            currentPolicy: afterRestart,
            seenConfigGeneration: &seenConfigGeneration,
            seenOlderScanRequested: &seenOlderScanRequested,
            seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
            host: host
        ) else { return }
        _ = await host.commitState(state, status: nil)
    }

    private static func refreshTurnedOffStatus(
        folderID: String,
        state: inout FolderPhotoSyncState,
        seenConfigGeneration: inout UInt64,
        seenOlderScanRequested: inout Bool,
        seenHistoryUnlockGeneration: inout UInt64,
        host: any FolderPhotoSyncHost,
        transport: any FolderPhotoSyncTransport
    ) async {
        guard !Task.isCancelled,
              let prePolicy = await host.livePolicy(),
              prePolicy.canSyncMetadata,
              case .ok(let resp) = await transport.fetchStatus(folderID: folderID),
              resp.status.state == "off",
              let postPolicy = await host.livePolicy(),
              postPolicy.canSyncMetadata
        else { return }
        state.pendingWanted.removeAll()
        state.hydrateStatus(resp.status)
        guard await Self.mergeConcurrentMutations(
            into: &state,
            currentPolicy: postPolicy,
            seenConfigGeneration: &seenConfigGeneration,
            seenOlderScanRequested: &seenOlderScanRequested,
            seenHistoryUnlockGeneration: &seenHistoryUnlockGeneration,
            host: host
        ) else { return }
        _ = await host.commitState(state, status: resp.status)
    }

    private static func scheduleBusy(
        seconds: TimeInterval?,
        host: any FolderPhotoSyncHost
    ) async {
        let ms = Int64(((seconds ?? 15.0) * 1_000.0).rounded())
        await host.scheduleRetryAfter(milliseconds: max(1_000, ms))
    }
}
