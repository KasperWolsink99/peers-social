import Foundation

enum PostVisibility: Int, CaseIterable, Identifiable, Codable {
    case friends = 1
    case friendsOfFriends = 2
    case extendedNetwork = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .friends: "Friends only"
        case .friendsOfFriends: "Friends of friends"
        case .extendedNetwork: "Friends of friends of friends"
        }
    }
}

struct Profile: Codable {
    let id: ProfileID
    let publicKey: Data
    let username: String
    let name: String
    let bio: String
    let postVisibility: PostVisibility
    let revision: UInt64
    let formatVersion: Int
    let signature: Data
}
