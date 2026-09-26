import Foundation

struct Profile {
    let id: UUID
    let username: String
    let name: String
    let bio: String

    init(id: UUID = UUID(), username: String, name: String, bio: String) {
        self.id = id
        self.username = username
        self.name = name
        self.bio = bio
    }
}

struct Post {
    let id: UUID
    let posterId: UUID
    let description: String
    let imageId: UUID

    init(id: UUID = UUID(), posterId: UUID, description: String, imageId: UUID) {
        self.id = id
        self.posterId = posterId
        self.description = description
        self.imageId = imageId
    }
}

struct Like {
    let postId: UUID
    let profileId: UUID
}

struct ProfileConnection {
    let profileId: UUID
    let connectedProfileId: UUID
}

struct Comment: Identifiable {
    let id: UUID
    let postId: UUID
    let authorId: UUID
    let body: String
    let createdAt: Date

    init(
        id: UUID = UUID(),
        postId: UUID,
        authorId: UUID,
        body: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.postId = postId
        self.authorId = authorId
        self.body = body
        self.createdAt = createdAt
    }
}
