// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import Foundation

/// The asset identifiers one persistent change touched, with the token that
/// marks the history position just after it.
public nonisolated struct PhotoChangeRecord<Token> {
    public let inserted: [String]
    public let updated: [String]
    public let deleted: [String]
    public let token: Token

    public init(inserted: [String], updated: [String], deleted: [String], token: Token) {
        self.inserted = inserted
        self.updated = updated
        self.deleted = deleted
        self.token = token
    }

    var isEmpty: Bool { self.inserted.isEmpty && self.updated.isEmpty && self.deleted.isEmpty }
}

/// One page of persistent change history: a contiguous run of changes whose
/// touched identifiers fit one incremental `/scan/changes` request.
///
/// Photo libraries record a great deal of system activity (analysis, iCloud
/// sync) as asset updates, so a reader that has been away can face thousands of
/// changes. Rather than discarding such a backlog for a full rescan, the reader
/// takes it a page at a time and checkpoints after each page.
///
/// A page stores identifiers, not history order. The caller reports each
/// touched identifier's *current* state (a row if visible now, a removal
/// otherwise), so a delete and a later restore land correctly wherever a page
/// boundary falls.
public nonisolated struct PhotoChangePage<Token> {
    public enum Admission: Equatable, Sendable {
        /// The change is part of this page.
        case included
        /// The change does not fit; the page ends before it. Latches.
        case stop
        /// A single change (after any empty ones) exceeds the caps on its own.
        case tooLarge(count: Int)
    }

    public enum Collected {
        case page(PhotoChangePage<Token>, more: Bool)
        case tooLarge(count: Int)
    }

    public let maxChanged: Int
    public let maxDeleted: Int
    /// Inserted or updated identifiers.
    public private(set) var changed: Set<String> = []
    public private(set) var deleted: Set<String> = []
    /// Token of the last admitted change; `nil` when nothing was admitted.
    public private(set) var checkpoint: Token?
    /// Whether any admitted change touched at least one asset.
    public private(set) var counted = false
    public private(set) var stopped = false

    public init(maxChanged: Int, maxDeleted: Int) {
        self.maxChanged = maxChanged
        self.maxDeleted = maxDeleted
    }

    /// Every identifier this page touched, sorted.
    public var touched: [String] { self.changed.union(self.deleted).sorted() }

    /// Splits the touched identifiers by their state now: visible ones are sent
    /// as rows, every other touched identifier as a removal.
    public func partition(visible: Set<String>) -> (rowIDs: [String], removedIDs: [String]) {
        let touched = self.changed.union(self.deleted)
        return (touched.intersection(visible).sorted(), touched.subtracting(visible).sorted())
    }

    public mutating func admit(_ change: PhotoChangeRecord<Token>) -> Admission {
        if self.stopped { return .stop }
        let newChanged = Set(change.inserted).union(change.updated).subtracting(self.changed)
        let newDeleted = Set(change.deleted).subtracting(self.deleted)
        let changedAfter = self.changed.count + newChanged.count
        let deletedAfter = self.deleted.count + newDeleted.count
        if changedAfter > self.maxChanged || deletedAfter > self.maxDeleted {
            guard self.counted else {
                return .tooLarge(count: changedAfter > self.maxChanged ? changedAfter : deletedAfter)
            }
            self.stopped = true
            return .stop
        }
        self.changed.formUnion(newChanged)
        self.deleted.formUnion(newDeleted)
        self.checkpoint = change.token
        if !change.isEmpty { self.counted = true }
        return .included
    }

    /// Reads changes from `next` until one does not fit or history ends.
    /// Never reads past the change that ends the page.
    public static func collect(
        maxChanged: Int,
        maxDeleted: Int,
        next: () throws -> PhotoChangeRecord<Token>?
    ) rethrows -> Collected {
        var page = PhotoChangePage(maxChanged: maxChanged, maxDeleted: maxDeleted)
        while let change = try next() {
            switch page.admit(change) {
            case .included:
                continue
            case .stop:
                return .page(page, more: true)
            case .tooLarge(let count):
                return .tooLarge(count: count)
            }
        }
        return .page(page, more: false)
    }

    /// The same page with its checkpoint converted, e.g. to an archived token.
    public func mapCheckpoint<T>(_ transform: (Token) -> T?) -> PhotoChangePage<T> {
        var out = PhotoChangePage<T>(maxChanged: self.maxChanged, maxDeleted: self.maxDeleted)
        out.changed = self.changed
        out.deleted = self.deleted
        out.checkpoint = self.checkpoint.flatMap(transform)
        out.counted = self.counted
        out.stopped = self.stopped
        return out
    }
}

extension PhotoChangeRecord: Sendable where Token: Sendable {}
extension PhotoChangePage: Sendable where Token: Sendable {}
extension PhotoChangePage.Collected: Sendable where Token: Sendable {}
