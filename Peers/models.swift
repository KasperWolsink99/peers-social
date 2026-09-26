import Foundation

struct Profile {
    let id: UUID
    var username: String
    var name: String
    var bio: String

    init(id: UUID = UUID(), username: String, name: String, bio: String) {
        self.id = id
        self.username = username
        self.name = name
        self.bio = bio
    }
}
