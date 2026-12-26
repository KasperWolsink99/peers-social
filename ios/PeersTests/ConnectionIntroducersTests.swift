import SwiftUI
import UIKit
import XCTest
@testable import Peers

final class ConnectionIntroducersTests: XCTestCase {
    private func profile(_ id: String, _ name: String) -> Profile {
        Profile(id: id, publicKey: Data(), username: id, name: name, bio: "",
                postVisibility: .friendsOfFriends, connectionCount: 0, revision: 1,
                formatVersion: EntityFormat.currentVersion, signature: Data())
    }

    private func connectors(_ friends: [Profile]) -> [Profile] {
        let graph = ConnectionGraph.Reachability(
            distances: ["author": 2], introducers: ["author": Set(friends.map(\.id))]
        )
        return graph.introducerProfiles(for: "author", profiles: Dictionary(uniqueKeysWithValues: friends.map { ($0.id, $0) }))
    }

    @MainActor
    private func render(_ row: ConnectionIntroducersView) throws -> Data {
        let renderer = ImageRenderer(content: row.fixedSize())
        return try XCTUnwrap(renderer.uiImage?.pngData())
    }

    func testDirectFriendListedAsOwnIntroducerHasNoConnectors() {
        let graph = ConnectionGraph.Reachability(distances: ["a": 1], introducers: ["a": ["a"]])
        let result = graph.introducerProfiles(for: "a", profiles: ["a": profile("a", "Alice Adams")])
        XCTAssertTrue(result.isEmpty)
    }

    @MainActor
    func testIndirectConnectionShowsConnectorPhotoAndName() async throws {
        let profiles = connectors([profile("a", "Alice Adams")])
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let row = ConnectionIntroducersView(profiles: profiles, photoData: ["a": photo])
        let fallback = ConnectionIntroducersView(profiles: profiles, photoData: ["author": photo])
        XCTAssertEqual(row.label, "Connected through Alice")
        XCTAssertNotEqual(try render(row), try render(fallback))
    }

    @MainActor
    func testTwoConnectorsShowBothInitialsInNameOrder() async throws {
        func row(_ alice: String, _ ben: String) -> ConnectionIntroducersView {
            ConnectionIntroducersView(profiles: connectors([profile("b", ben), profile("a", alice)]), photoData: [:])
        }
        let original = row("Alice Adams", "Ben Bell")
        XCTAssertEqual(original.label, "Connected through Alice and Ben")
        // Only the initials change when a surname changes. The label uses first names.
        let image = try render(original)
        XCTAssertNotEqual(image, try render(row("Alice Smith", "Ben Bell")))
        XCTAssertNotEqual(image, try render(row("Alice Adams", "Ben Smith")))
    }

    @MainActor
    func testAdditionalConnectorsAreCountedWithoutRenderingAnotherAvatar() async throws {
        let profiles = connectors([profile("c", "Cara Cole"), profile("b", "Ben Bell"), profile("a", "Alice Adams")])
        let row = ConnectionIntroducersView(profiles: profiles, photoData: [:])
        let changedThird = ConnectionIntroducersView(
            profiles: Array(profiles.prefix(2)) + [profile("c", "Cara Smith")], photoData: [:]
        )
        XCTAssertEqual(row.label, "Connected through Alice, Ben +1")
        XCTAssertEqual(try render(row), try render(changedThird))
    }
}
