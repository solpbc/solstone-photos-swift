// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (c) 2026 sol pbc

import XCTest
@testable import SolstonePhotosCore

final class PhotoChangePageTests: XCTestCase {
    private typealias Page = PhotoChangePage<Int>
    private typealias Record = PhotoChangeRecord<Int>

    private let maxChanged = PhotosLibraryWire.maxDeltaRowsForChanges
    private let maxDeleted = PhotosLibraryWire.maxDeltaDeletedForChanges

    private func ids(_ prefix: String, _ count: Int) -> [String] {
        (0..<count).map { "\(prefix)-\($0)" }
    }

    private func collect(_ records: [Record]) -> Page.Collected {
        var iterator = records.makeIterator()
        return Page.collect(maxChanged: self.maxChanged, maxDeleted: self.maxDeleted) { iterator.next() }
    }

    func testAHistoryWithinTheCapsIsOnePageEndingAtItsLastChange() {
        let records = [
            Record(inserted: ["a"], updated: [], deleted: [], token: 1),
            Record(inserted: [], updated: ["b"], deleted: ["c"], token: 2),
            Record(inserted: [], updated: [], deleted: [], token: 3),
        ]
        guard case .page(let page, let more) = self.collect(records) else { return XCTFail("expected a page") }
        XCTAssertFalse(more)
        XCTAssertEqual(page.checkpoint, 3)
        XCTAssertEqual(page.touched, ["a", "b", "c"])
    }

    func testThePageEndsBeforeTheChangeThatWouldOverflowAndNeverReadsPastIt() {
        let records = [
            Record(inserted: self.ids("first", self.maxChanged - 1), updated: [], deleted: [], token: 1),
            Record(inserted: [], updated: ["x"], deleted: [], token: 2),
            Record(inserted: self.ids("third", 2), updated: [], deleted: [], token: 3),
            Record(inserted: ["after"], updated: [], deleted: [], token: 4),
        ]
        var reads = 0
        var iterator = records.makeIterator()
        let collected = Page.collect(maxChanged: self.maxChanged, maxDeleted: self.maxDeleted) {
            reads += 1
            return iterator.next()
        }
        guard case .page(let page, let more) = collected else { return XCTFail("expected a page") }
        XCTAssertTrue(more)
        XCTAssertEqual(page.checkpoint, 2, "the checkpoint is the last change in the page, never the one that ended it")
        XCTAssertEqual(page.changed.count, self.maxChanged)
        XCTAssertFalse(page.changed.contains("third-0"))
        XCTAssertEqual(reads, 3, "reading stops at the change that ends the page")
    }

    func testAStoppedPageStaysStopped() {
        var page = Page(maxChanged: 2, maxDeleted: 2)
        XCTAssertEqual(page.admit(Record(inserted: ["a", "b"], updated: [], deleted: [], token: 1)), .included)
        XCTAssertEqual(page.admit(Record(inserted: ["c"], updated: [], deleted: [], token: 2)), .stop)
        XCTAssertEqual(page.admit(Record(inserted: [], updated: [], deleted: [], token: 3)), .stop)
        XCTAssertEqual(page.admit(Record(inserted: ["a"], updated: [], deleted: [], token: 4)), .stop)
        XCTAssertEqual(page.checkpoint, 1)
    }

    func testIdentifiersRepeatedAcrossChangesCountOnce() {
        let records = (1...5).map { Record(inserted: [], updated: self.ids("same", self.maxChanged), deleted: [], token: $0) }
        guard case .page(let page, let more) = self.collect(records) else { return XCTFail("expected a page") }
        XCTAssertFalse(more)
        XCTAssertEqual(page.checkpoint, 5)
        XCTAssertEqual(page.changed.count, self.maxChanged)
    }

    func testOnlyASingleOversizedChangeAsksForAFullScanEvenAfterEmptyChanges() {
        let records = [
            Record(inserted: [], updated: [], deleted: [], token: 1),
            Record(inserted: [], updated: [], deleted: [], token: 2),
            Record(inserted: self.ids("big", self.maxChanged + 1), updated: [], deleted: [], token: 3),
        ]
        guard case .tooLarge(let count) = self.collect(records) else { return XCTFail("expected tooLarge") }
        XCTAssertEqual(count, self.maxChanged + 1)
    }

    func testDeletionsHaveTheirOwnCap() {
        let fits = [Record(inserted: ["a"], updated: [], deleted: self.ids("del", self.maxDeleted), token: 1)]
        guard case .page(_, let more) = self.collect(fits) else { return XCTFail("expected a page") }
        XCTAssertFalse(more)

        let split = [
            Record(inserted: [], updated: [], deleted: self.ids("del", self.maxDeleted), token: 1),
            Record(inserted: [], updated: [], deleted: ["one-more"], token: 2),
        ]
        guard case .page(let page, let more2) = self.collect(split) else { return XCTFail("expected a page") }
        XCTAssertTrue(more2)
        XCTAssertEqual(page.checkpoint, 1)

        let single = [Record(inserted: [], updated: [], deleted: self.ids("del", self.maxDeleted + 1), token: 1)]
        guard case .tooLarge(let count) = self.collect(single) else { return XCTFail("expected tooLarge") }
        XCTAssertEqual(count, self.maxDeleted + 1)
    }

    func testEveryTouchedIdentifierIsReportedByItsStateNow() {
        var page = Page(maxChanged: 10, maxDeleted: 10)
        _ = page.admit(Record(inserted: ["x"], updated: ["hidden-now"], deleted: ["restored", "really-gone"], token: 1))
        let split = page.partition(visible: ["x", "restored"])
        XCTAssertEqual(split.rowIDs, ["restored", "x"], "a deleted asset that is visible again is a row")
        XCTAssertEqual(split.removedIDs, ["hidden-now", "really-gone"], "a changed asset that is not visible now is a removal")
    }

    func testMappingTheCheckpointKeepsThePage() {
        var page = Page(maxChanged: 10, maxDeleted: 10)
        _ = page.admit(Record(inserted: ["a"], updated: [], deleted: ["b"], token: 7))
        let mapped = page.mapCheckpoint { "tok-\($0)" }
        XCTAssertEqual(mapped.checkpoint, "tok-7")
        XCTAssertEqual(mapped.touched, ["a", "b"])
        let empty = Page(maxChanged: 10, maxDeleted: 10).mapCheckpoint { "tok-\($0)" }
        XCTAssertNil(empty.checkpoint)
    }
}
