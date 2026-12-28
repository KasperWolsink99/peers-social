import XCTest
@testable import Peers

final class PostDiscardTests: XCTestCase {
    func testEmptyPostClosesImmediately() {
        XCTAssertFalse(needsPostDiscardConfirmation(caption: "", hasPictures: false))
    }

    func testCaptionAloneRequiresConfirmation() {
        XCTAssertTrue(needsPostDiscardConfirmation(caption: "Hello", hasPictures: false))
    }

    func testPicturesRequireConfirmationWithOrWithoutCaption() {
        XCTAssertTrue(needsPostDiscardConfirmation(caption: "", hasPictures: true))
        XCTAssertTrue(needsPostDiscardConfirmation(caption: "Hello", hasPictures: true))
    }
}
