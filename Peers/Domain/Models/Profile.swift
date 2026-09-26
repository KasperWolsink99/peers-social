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
    let connectionCount: Int
    let revision: UInt64
    let formatVersion: Int
    let signature: Data

    private enum CodingKeys: String, CodingKey {
        case id, publicKey, username, name, bio, postVisibility, connectionCount
        case revision, formatVersion, signature
    }

    init(id: ProfileID, publicKey: Data, username: String, name: String, bio: String,
         postVisibility: PostVisibility, connectionCount: Int, revision: UInt64,
         formatVersion: Int, signature: Data) {
        self.id = id
        self.publicKey = publicKey
        self.username = username
        self.name = name
        self.bio = bio
        self.postVisibility = postVisibility
        self.connectionCount = connectionCount
        self.revision = revision
        self.formatVersion = formatVersion
        self.signature = signature
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(ProfileID.self, forKey: .id)
        publicKey = try container.decode(Data.self, forKey: .publicKey)
        username = try container.decode(String.self, forKey: .username)
        name = try container.decode(String.self, forKey: .name)
        bio = try container.decode(String.self, forKey: .bio)
        postVisibility = try container.decode(PostVisibility.self, forKey: .postVisibility)
        connectionCount = try container.decodeIfPresent(Int.self, forKey: .connectionCount) ?? 0
        revision = try container.decode(UInt64.self, forKey: .revision)
        formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        signature = try container.decode(Data.self, forKey: .signature)
    }
}
