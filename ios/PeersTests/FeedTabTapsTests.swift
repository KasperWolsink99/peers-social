import XCTest
@testable import Peers

final class FeedTabTapsTests: XCTestCase {
    private var taps = FeedTabTaps()

    func testQuickPairScrollsOnce() {
        XCTAssertFalse(taps.record(isFeed: true, now: 0))
        XCTAssertTrue(taps.record(isFeed: true, now: 0.35))
        XCTAssertFalse(taps.record(isFeed: true, now: 0.45))
    }

    func testLateTapStartsAnotherPair() {
        XCTAssertFalse(taps.record(isFeed: true, now: 0))
        XCTAssertFalse(taps.record(isFeed: true, now: 0.351))
        XCTAssertTrue(taps.record(isFeed: true, now: 0.5))
    }

    func testAnotherTabInterruptsPair() {
        XCTAssertFalse(taps.record(isFeed: true, now: 0))
        XCTAssertFalse(taps.record(isFeed: false, now: 0.1))
        XCTAssertFalse(taps.record(isFeed: true, now: 0.2))
        XCTAssertTrue(taps.record(isFeed: true, now: 0.3))
    }
}
