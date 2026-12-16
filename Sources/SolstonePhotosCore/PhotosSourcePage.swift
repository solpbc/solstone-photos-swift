// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// Control shown on the home/deck source tile for Photos Library.
public nonisolated enum PhotosTileControl: Equatable, Sendable {
    case none
    case toggle
}

/// Localized copy supplied by the host app when resolving `PhotosLibraryViewState`.
public nonisolated protocol PhotosLibraryVocabulary: Sendable {
    var tileSteady: String { get }
    var tileScanning: String { get }
    var tileChoose: String { get }
    var tilePaused: String { get }
    var scanFinished: String { get }
    var unpairedReason: String { get }
    var limitedAtPrompt: String { get }
    var declinedAtPrompt: String { get }
    var restricted: String { get }
    var limitedTile: String { get }
    var limitedLater: String { get }
    var accessOffTile: String { get }
    var accessOffLater: String { get }
    var albumCheckTile: String { get }
    var albumCheckReason: String { get }
    var checkRetryingTile: String { get }
    var checkRetryingLine: String { get }
    var checkFailedTile: String { get }
    var checkFailedReason: String { get }
    var scanFailedTile: String { get }
    var scanFailedReason: String { get }

    func scanningProgress(checked: Int, total: Int, locale: Locale) -> String
    func progress(done: Int, total: Int, onPage: Bool, locale: Locale) -> String
    func transferProgress(transferred: Int, total: Int, locale: Locale) -> String
    func steadyLine(canWiden: Bool) -> String
}

/// Lightweight projection of `GET /app/sources/photos/api/state` read by Apple clients.
public nonisolated struct PhotosJournalDashboardSummary: Codable, Equatable, Sendable {
    public struct Choice: Codable, Equatable, Sendable {
        public let range: String?
        public let canWiden: Bool

        public init(range: String?, canWiden: Bool) {
            self.range = range
            self.canWiden = canWiden
        }

        enum CodingKeys: String, CodingKey {
            case range
            case canWiden = "can_widen"
        }
    }

    public struct Progress: Codable, Equatable, Sendable {
        public var chosenTotal: Int
        public var arrived: Int
        public var inJournal: Int
        public var waitingOnPhone: Int
        public var transferred: Int?
        public var pendingAnalysis: Int?

        public init(
            chosenTotal: Int,
            arrived: Int,
            inJournal: Int,
            waitingOnPhone: Int,
            transferred: Int? = nil,
            pendingAnalysis: Int? = nil
        ) {
            self.chosenTotal = chosenTotal
            self.arrived = arrived
            self.inJournal = inJournal
            self.waitingOnPhone = waitingOnPhone
            self.transferred = transferred
            self.pendingAnalysis = pendingAnalysis
        }

        enum CodingKeys: String, CodingKey {
            case chosenTotal = "chosen_total"
            case arrived, transferred
            case pendingAnalysis = "pending_analysis"
            case inJournal = "in_journal"
            case waitingOnPhone = "waiting_on_phone"
        }
    }

    public struct Scan: Codable, Equatable, Sendable {
        public let itemsChecked: Int
        public let itemsTotal: Int
        public let paused: Bool

        public init(itemsChecked: Int, itemsTotal: Int, paused: Bool) {
            self.itemsChecked = itemsChecked
            self.itemsTotal = itemsTotal
            self.paused = paused
        }

        enum CodingKeys: String, CodingKey {
            case itemsChecked = "items_checked"
            case itemsTotal = "items_total"
            case paused
        }
    }

    public let state: String
    public let substate: String
    public let attentionReason: String?
    public let choice: Choice
    public var progress: Progress
    public let scan: Scan

    public init(
        state: String,
        substate: String,
        attentionReason: String?,
        choice: Choice,
        progress: Progress,
        scan: Scan
    ) {
        self.state = state
        self.substate = substate
        self.attentionReason = attentionReason
        self.choice = choice
        self.progress = progress
        self.scan = scan
    }

    enum CodingKeys: String, CodingKey {
        case state
        case substate
        case attentionReason = "attention_reason"
        case choice
        case progress
        case scan
    }

    /// Apply the same keep / staged-face-check rules as the journal's dashboard.
    /// A duplicate has no known delta against our snapshot (another device may
    /// have landed it), so the caller reads the authoritative state in that case.
    public mutating func applyReceipt(_ receipt: PhotosCopyReceipt, reasonKind: String, range: String?) -> Bool {
        guard self.state == "on", self.substate == "bringing_in", self.choice.range == range,
              self.progress.waitingOnPhone > 0 else { return false }
        switch (reasonKind, receipt) {
        case (_, .received):
            guard let transferred = self.progress.transferred,
                  let pending = self.progress.pendingAnalysis else { return false }
            self.progress.transferred = transferred + 1
            self.progress.pendingAnalysis = pending + 1
        case (_, .leftOut) where self.progress.transferred != nil,
             (_, .landed) where self.progress.transferred != nil:
            // A raw-capable journal can return a final disposition on a replay.
            // Its snapshot determines whether this transfer was already counted.
            return false
        case ("keep", .landed), ("others_face_check", .landed):
            self.progress.arrived += 1
            self.progress.inJournal += 1
        case ("keep", .gone), ("keep", .leftOut(reason: "noise")):
            self.progress.arrived += 1
        case ("others_face_check", .gone), ("others_face_check", .leftOut(reason: "others_no_face_match")),
             ("others_face_check", .leftOut(reason: "noise")):
            self.progress.chosenTotal -= 1
        case (_, .icloudWaiting), (_, .deferred):
            return true
        default:
            return false
        }
        self.progress.waitingOnPhone -= 1
        return true
    }

    /// The journal's smart-album guard: it could not confirm which photos the owner took,
    /// so it stopped choosing rather than miss any.
    public var isAlbumCheckHold: Bool {
        self.state == "needs_attention"
            && (self.substate == "album_contract_error" || self.attentionReason == "smart_album_contract_failed")
    }
}

/// Pure presentation model for the Photos Library tile and detail page.
public nonisolated struct PhotosLibraryViewState: Equatable, Sendable {
    public enum PrimaryAction: Equatable, Sendable {
        case none
        case turnOn
        case scanLibrary
        case chooseInJournal
        case openSettings
        case checkNow
    }

    public let sourceState: PhotosSourceState
    public let tileSubtext: String?
    public let showsTileSubtext: Bool
    public let tileControl: PhotosTileControl
    public let pageSubline: String?
    public let pageReason: String?
    public let primaryAction: PrimaryAction
    public let showsAlreadyGrantedLine: Bool
    public let showsPauseResume: Bool
    public let isPaused: Bool
    public let showsOpenJournalDoor: Bool
    public let showsWaitingForJournalUpdate: Bool
    public let showsTurnOff: Bool

    public init(
        sourceState: PhotosSourceState,
        tileSubtext: String?,
        showsTileSubtext: Bool,
        tileControl: PhotosTileControl,
        pageSubline: String?,
        pageReason: String?,
        primaryAction: PrimaryAction,
        showsAlreadyGrantedLine: Bool,
        showsPauseResume: Bool,
        isPaused: Bool,
        showsOpenJournalDoor: Bool,
        showsWaitingForJournalUpdate: Bool,
        showsTurnOff: Bool = false
    ) {
        self.sourceState = sourceState
        self.tileSubtext = tileSubtext
        self.showsTileSubtext = showsTileSubtext
        self.tileControl = tileControl
        self.pageSubline = pageSubline
        self.pageReason = pageReason
        self.primaryAction = primaryAction
        self.showsAlreadyGrantedLine = showsAlreadyGrantedLine
        self.showsPauseResume = showsPauseResume
        self.isPaused = isPaused
        self.showsOpenJournalDoor = showsOpenJournalDoor
        self.showsWaitingForJournalUpdate = showsWaitingForJournalUpdate
        self.showsTurnOff = showsTurnOff
    }

    public static func isPersistentDiscoveryFailure(
        document: PhotosLibraryDocument,
        now: Date = Date(),
        failureThreshold: Int = 3,
        ageThreshold: TimeInterval = 24 * 60 * 60
    ) -> Bool {
        guard document.discoveryError != nil else { return false }
        if document.discoveryFailureCount >= failureThreshold { return true }
        // Checks have kept failing for the whole window: measured first failure to latest, so a
        // quiet day with the app closed is not mistaken for a day of failing checks.
        if let since = document.discoveryErrorSince, let last = document.discoveryErrorLastAt,
           last.timeIntervalSince(since) >= ageThreshold {
            return true
        }
        return false
    }

    public static func resolve(
        paired: Bool,
        access: PhotosAccessState,
        capability: PhotosLibraryEngine.CapabilityState,
        document: PhotosLibraryDocument,
        isScanning: Bool,
        scanChecked: Int,
        scanTotal: Int,
        journal: PhotosJournalDashboardSummary?,
        lastPromptResult: PhotosAccessState?,
        vocabulary: any PhotosLibraryVocabulary,
        locale: Locale = .current,
        now: Date = Date(),
        persistentErrorThreshold: Int = 3,
        persistentErrorAgeSeconds: TimeInterval = 24 * 60 * 60
    ) -> Self {
        let everOn = document.everEnabled
        let turnedOff = journal?.state == "off" || document.pendingJournalTurnOff
        let journalTooOld = paired && capability == .notListed

        // 1. Access revoked or narrowed after having been turned on -> needs attention.
        if everOn && !turnedOff && document.enabled {
            if access == .limited {
                return Self(
                    sourceState: .needsAttention,
                    tileSubtext: vocabulary.limitedTile,
                    showsTileSubtext: true,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: vocabulary.limitedLater,
                    primaryAction: .openSettings,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: document.paused,
                    showsOpenJournalDoor: paired && capability == .listed,
                    showsWaitingForJournalUpdate: journalTooOld,
                    showsTurnOff: true
                )
            }
            if access == .restricted {
                return Self(
                    sourceState: .needsAttention,
                    tileSubtext: vocabulary.restricted,
                    showsTileSubtext: true,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: vocabulary.restricted,
                    primaryAction: .none,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: document.paused,
                    showsOpenJournalDoor: paired && capability == .listed,
                    showsWaitingForJournalUpdate: journalTooOld,
                    showsTurnOff: true
                )
            }
            if access == .denied {
                return Self(
                    sourceState: .needsAttention,
                    tileSubtext: vocabulary.accessOffTile,
                    showsTileSubtext: true,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: vocabulary.accessOffLater,
                    primaryAction: .openSettings,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: document.paused,
                    showsOpenJournalDoor: paired && capability == .listed,
                    showsWaitingForJournalUpdate: journalTooOld,
                    showsTurnOff: true
                )
            }
        }

        // 2. Turned off in journal (or turn-off queued locally) -> off state, with journal door and re-entry button.
        if turnedOff {
            let canScanDirectly = paired && !journalTooOld && access == .full
            let action: PrimaryAction = (!paired || journalTooOld) ? .none : (canScanDirectly ? .scanLibrary : .turnOn)
            return Self(
                sourceState: .off,
                tileSubtext: nil,
                showsTileSubtext: false,
                tileControl: .none,
                pageSubline: nil,
                pageReason: paired ? nil : vocabulary.unpairedReason,
                primaryAction: action,
                showsAlreadyGrantedLine: canScanDirectly,
                showsPauseResume: false,
                isPaused: false,
                showsOpenJournalDoor: paired && capability == .listed,
                showsWaitingForJournalUpdate: journalTooOld,
                showsTurnOff: false
            )
        }

        // 3. Never enabled / not yet started -> ready to set up.
        if !document.enabled {
            if !paired {
                return Self(
                    sourceState: .readyToSetUp,
                    tileSubtext: nil,
                    showsTileSubtext: false,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: vocabulary.unpairedReason,
                    primaryAction: .none,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: false,
                    showsOpenJournalDoor: false,
                    showsWaitingForJournalUpdate: false
                )
            }
            if journalTooOld {
                return Self(
                    sourceState: .readyToSetUp,
                    tileSubtext: nil,
                    showsTileSubtext: false,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: nil,
                    primaryAction: .none,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: false,
                    showsOpenJournalDoor: false,
                    showsWaitingForJournalUpdate: true
                )
            }
            if access == .restricted {
                return Self(
                    sourceState: .readyToSetUp,
                    tileSubtext: nil,
                    showsTileSubtext: false,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: vocabulary.restricted,
                    primaryAction: .none,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: false,
                    showsOpenJournalDoor: false,
                    showsWaitingForJournalUpdate: false
                )
            }
            if access == .limited {
                return Self(
                    sourceState: .readyToSetUp,
                    tileSubtext: nil,
                    showsTileSubtext: false,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: vocabulary.limitedAtPrompt,
                    primaryAction: .openSettings,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: false,
                    showsOpenJournalDoor: false,
                    showsWaitingForJournalUpdate: false
                )
            }
            if access == .denied || lastPromptResult == .denied {
                return Self(
                    sourceState: .readyToSetUp,
                    tileSubtext: nil,
                    showsTileSubtext: false,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: vocabulary.declinedAtPrompt,
                    primaryAction: .openSettings,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: false,
                    showsOpenJournalDoor: false,
                    showsWaitingForJournalUpdate: false
                )
            }
            if access == .full {
                return Self(
                    sourceState: .readyToSetUp,
                    tileSubtext: nil,
                    showsTileSubtext: false,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: nil,
                    primaryAction: .scanLibrary,
                    showsAlreadyGrantedLine: true,
                    showsPauseResume: false,
                    isPaused: false,
                    showsOpenJournalDoor: false,
                    showsWaitingForJournalUpdate: false
                )
            }
            return Self(
                sourceState: .readyToSetUp,
                tileSubtext: nil,
                showsTileSubtext: false,
                tileControl: .none,
                pageSubline: nil,
                pageReason: nil,
                primaryAction: .turnOn,
                showsAlreadyGrantedLine: false,
                showsPauseResume: false,
                isPaused: false,
                showsOpenJournalDoor: false,
                showsWaitingForJournalUpdate: false
            )
        }

        // 4. The journal refused the scan because it could not confirm which photos the
        // owner took. It holds selection until a clean scan, so the page says why rather
        // than showing a scan that never ends.
        if !isScanning, let journal, journal.isAlbumCheckHold {
            return Self(
                sourceState: .needsAttention,
                tileSubtext: vocabulary.albumCheckTile,
                showsTileSubtext: true,
                tileControl: .none,
                pageSubline: nil,
                pageReason: vocabulary.albumCheckReason,
                primaryAction: .none,
                showsAlreadyGrantedLine: false,
                showsPauseResume: false,
                isPaused: document.paused,
                showsOpenJournalDoor: paired && capability == .listed,
                showsWaitingForJournalUpdate: false,
                showsTurnOff: true
            )
        }

        // 5. Scanning metadata -> setting up (or honest failure if an initial scan stopped with an error).
        let paused = document.paused || journal?.state == "paused"
        let peerDeferredAndActive = document.peerDeferralUntil.map { now < $0 } == true && journal?.state == "on"
        if isScanning || (!document.scanComplete && !paused && !peerDeferredAndActive && journal?.substate != "choose") {
            if journalTooOld {
                return Self(
                    sourceState: .readyToSetUp,
                    tileSubtext: nil,
                    showsTileSubtext: false,
                    tileControl: .none,
                    pageSubline: nil,
                    pageReason: nil,
                    primaryAction: .none,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: false,
                    showsOpenJournalDoor: false,
                    showsWaitingForJournalUpdate: true,
                    showsTurnOff: false
                )
            }
            if !isScanning && document.discoveryError != nil {
                let persistent = Self.isPersistentDiscoveryFailure(
                    document: document,
                    now: now,
                    failureThreshold: persistentErrorThreshold,
                    ageThreshold: persistentErrorAgeSeconds
                )
                return Self(
                    sourceState: persistent ? .needsAttention : .enrolling,
                    tileSubtext: persistent ? vocabulary.scanFailedTile : vocabulary.tileScanning,
                    showsTileSubtext: true,
                    tileControl: .none,
                    pageSubline: persistent ? nil : vocabulary.scanFailedReason,
                    pageReason: persistent ? vocabulary.scanFailedReason : nil,
                    primaryAction: persistent ? .checkNow : .none,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: false,
                    showsOpenJournalDoor: false,
                    showsWaitingForJournalUpdate: false,
                    showsTurnOff: true
                )
            }
            let checked = max(scanChecked, journal?.scan.itemsChecked ?? document.itemsChecked)
            let total = max(scanTotal, journal?.scan.itemsTotal ?? document.itemsTotal)
            return Self(
                sourceState: .enrolling,
                tileSubtext: vocabulary.tileScanning,
                showsTileSubtext: true,
                tileControl: .none,
                pageSubline: vocabulary.scanningProgress(checked: checked, total: total, locale: locale),
                pageReason: nil,
                primaryAction: .none,
                showsAlreadyGrantedLine: false,
                showsPauseResume: false,
                isPaused: false,
                showsOpenJournalDoor: false,
                showsWaitingForJournalUpdate: false,
                showsTurnOff: true
            )
        }

        // 6. Scan finished, awaiting range choice in journal -> setting up.
        let hasNotChosenRange: Bool = {
            if let journal {
                return journal.substate == "choose" || (journal.state == "setting_up" && journal.choice.range == nil)
            }
            return document.scanComplete && document.sentCount == 0 && !document.paused
        }()
        let abortedPreChoiceScan = hasNotChosenRange
            && document.discoveryError != nil
            && (document.pendingRecoveryScan || journal?.substate == "scanning")
        let awaitingChoice = hasNotChosenRange && !abortedPreChoiceScan
        if awaitingChoice {
            return Self(
                sourceState: journalTooOld ? .readyToSetUp : .enrolling,
                tileSubtext: journalTooOld ? nil : vocabulary.tileChoose,
                showsTileSubtext: !journalTooOld,
                tileControl: .none,
                pageSubline: journalTooOld ? nil : vocabulary.scanFinished,
                pageReason: nil,
                primaryAction: journalTooOld ? .none : .chooseInJournal,
                showsAlreadyGrantedLine: false,
                showsPauseResume: false,
                isPaused: false,
                showsOpenJournalDoor: false,
                showsWaitingForJournalUpdate: journalTooOld,
                showsTurnOff: !journalTooOld
            )
        }

        // 7. Paused (either locally or in journal).
        if paused {
            return Self(
                sourceState: .paused,
                tileSubtext: vocabulary.tilePaused,
                showsTileSubtext: true,
                tileControl: .toggle,
                pageSubline: vocabulary.tilePaused,
                pageReason: nil,
                primaryAction: .none,
                showsAlreadyGrantedLine: false,
                showsPauseResume: true,
                isPaused: true,
                showsOpenJournalDoor: paired && capability == .listed,
                showsWaitingForJournalUpdate: journalTooOld,
                showsTurnOff: true
            )
        }

        let hasDiscoveryError = document.discoveryError != nil
        let persistentFailure = Self.isPersistentDiscoveryFailure(
            document: document,
            now: now,
            failureThreshold: persistentErrorThreshold,
            ageThreshold: persistentErrorAgeSeconds
        )

        // 8. Bringing in chosen photos -> on with progress counts (and honest discovery note if failing).
        if let journal, (journal.substate == "bringing_in" && journal.progress.chosenTotal > 0) || (journal.progress.pendingAnalysis ?? 0) > 0 {
            let tile: String
            let page: String
            if let transferred = journal.progress.transferred {
                let total = transferred + journal.progress.waitingOnPhone
                tile = vocabulary.transferProgress(transferred: transferred, total: total, locale: locale)
                page = tile
            } else {
                let total = journal.progress.chosenTotal
                let done = min(journal.progress.arrived, total)
                tile = vocabulary.progress(done: done, total: total, onPage: false, locale: locale)
                page = vocabulary.progress(done: done, total: total, onPage: true, locale: locale)
            }
            if hasDiscoveryError {
                return Self(
                    sourceState: persistentFailure ? .needsAttention : .active,
                    tileSubtext: persistentFailure ? vocabulary.checkFailedTile : tile,
                    showsTileSubtext: true,
                    tileControl: persistentFailure ? .none : .toggle,
                    pageSubline: page,
                    pageReason: persistentFailure ? vocabulary.checkFailedReason : vocabulary.checkRetryingLine,
                    primaryAction: persistentFailure ? .checkNow : .none,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: true,
                    isPaused: false,
                    showsOpenJournalDoor: paired && capability == .listed,
                    showsWaitingForJournalUpdate: journalTooOld,
                    showsTurnOff: true
                )
            }
            return Self(
                sourceState: .active,
                tileSubtext: tile,
                showsTileSubtext: true,
                tileControl: .toggle,
                pageSubline: page,
                pageReason: nil,
                primaryAction: .none,
                showsAlreadyGrantedLine: false,
                showsPauseResume: true,
                isPaused: false,
                showsOpenJournalDoor: paired && capability == .listed,
                showsWaitingForJournalUpdate: journalTooOld,
                showsTurnOff: true
            )
        }

        // 8a. Discovery failure: never show "up to date" while checking for new photos is failing.
        if hasDiscoveryError {
            if abortedPreChoiceScan {
                return Self(
                    sourceState: persistentFailure ? .needsAttention : .enrolling,
                    tileSubtext: persistentFailure ? vocabulary.scanFailedTile : vocabulary.tileScanning,
                    showsTileSubtext: true,
                    tileControl: .none,
                    pageSubline: persistentFailure ? nil : vocabulary.scanFailedReason,
                    pageReason: persistentFailure ? vocabulary.scanFailedReason : nil,
                    primaryAction: persistentFailure ? .checkNow : .none,
                    showsAlreadyGrantedLine: false,
                    showsPauseResume: false,
                    isPaused: false,
                    showsOpenJournalDoor: paired && capability == .listed,
                    showsWaitingForJournalUpdate: journalTooOld,
                    showsTurnOff: true
                )
            }
            return Self(
                sourceState: persistentFailure ? .needsAttention : .active,
                // The home tile names a failure only when the owner has something to do; the page
                // still says checking is failing, so it never reads "up to date".
                tileSubtext: persistentFailure ? vocabulary.checkFailedTile : vocabulary.tileSteady,
                showsTileSubtext: true,
                tileControl: persistentFailure ? .none : .toggle,
                pageSubline: persistentFailure ? nil : vocabulary.checkRetryingLine,
                pageReason: persistentFailure ? vocabulary.checkFailedReason : nil,
                primaryAction: persistentFailure ? .checkNow : .none,
                showsAlreadyGrantedLine: false,
                showsPauseResume: true,
                isPaused: false,
                showsOpenJournalDoor: paired && capability == .listed,
                showsWaitingForJournalUpdate: journalTooOld,
                showsTurnOff: true
            )
        }

        // 9. Steady on.
        let canWiden = journal?.choice.canWiden ?? true
        return Self(
            sourceState: .active,
            tileSubtext: vocabulary.tileSteady,
            showsTileSubtext: true,
            tileControl: .toggle,
            pageSubline: vocabulary.steadyLine(canWiden: canWiden),
            pageReason: nil,
            primaryAction: .none,
            showsAlreadyGrantedLine: false,
            showsPauseResume: true,
            isPaused: false,
            showsOpenJournalDoor: paired && capability == .listed,
            showsWaitingForJournalUpdate: journalTooOld,
            showsTurnOff: true
        )
    }
}
