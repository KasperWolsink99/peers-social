import XCTest
@testable import Peers

final class ActivityTests: XCTestCase {
    func testOrderingGroupingAndReadBoundary() {
        let post = UUID()
        func event(_ id: Int64, _ kind: String, _ actor: String, batch: Int64 = 0) -> ActivityEvent {
            ActivityEvent(id: id, kind: kind, actor: actor, postID: post, batch: batch,
                          receivedAt: Date(timeIntervalSince1970: 1), comment: nil)
        }
        let events = [
            event(7, "like", "a"), event(6, "comment", "b"), event(5, "post", "a", batch: 3),
            event(4, "comment", "b"), event(3, "post", "a"), event(2, "like", "b"), event(1, "post", "a")
        ]
        let snapshot = ActivitySnapshot(events: events, seen: 6)
        XCTAssertTrue(snapshot.unseen)
        XCTAssertEqual(snapshot.items.map(\.id), [7, 6, 5, 4, 3])
        XCTAssertEqual(snapshot.items.map(\.count), [2, 1, 1, 1, 2])
        XCTAssertEqual(snapshot.items.first?.actors, ["a", "b"])
        XCTAssertEqual(snapshot.items.last?.actors, ["a"])
        XCTAssertFalse(ActivitySnapshot(events: events, seen: 7).unseen)
    }
}
