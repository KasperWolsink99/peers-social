import Foundation
import SQLite

protocol PostRepositoryProtocol {
    func loadPosts(for profileIds: Set<UUID>) throws -> [Post]
    func save(_ post: Post) throws
    func saveImage(_ data: Data, id: UUID) throws
    func loadImage(id: UUID) throws -> Data?
}

final class PostRepository: PostRepositoryProtocol {
    private let database: Connection

    init(database: Connection) {
        self.database = database
    }

    func loadPosts(for profileIds: Set<UUID>) throws -> [Post] {
        let identifiers = profileIds.map(\.uuidString)
        let query = DatabaseSchema.Posts.table
            .filter(identifiers.contains(DatabaseSchema.Posts.posterId))
            .order(Expression<Int64>("rowid").desc)

        return try database.prepare(query).map { row in
            guard
                let id = UUID(uuidString: row[DatabaseSchema.Posts.id]),
                let posterId = UUID(uuidString: row[DatabaseSchema.Posts.posterId]),
                let imageId = UUID(uuidString: row[DatabaseSchema.Posts.imageId])
            else {
                throw PostRepositoryError.invalidIdentifier
            }

            return Post(
                id: id,
                posterId: posterId,
                description: row[DatabaseSchema.Posts.description],
                imageId: imageId
            )
        }
    }

    func save(_ post: Post) throws {
        try database.run(DatabaseSchema.Posts.table.insert(
            or: .replace,
            DatabaseSchema.Posts.id <- post.id.uuidString,
            DatabaseSchema.Posts.posterId <- post.posterId.uuidString,
            DatabaseSchema.Posts.description <- post.description,
            DatabaseSchema.Posts.imageId <- post.imageId.uuidString
        ))
    }

    func saveImage(_ data: Data, id: UUID) throws {
        let directory = try imageDirectory()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try data.write(to: directory.appendingPathComponent(id.uuidString), options: .atomic)
    }

    func loadImage(id: UUID) throws -> Data? {
        let fileURL = try imageDirectory().appendingPathComponent(id.uuidString)

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }

        return try Data(contentsOf: fileURL)
    }

    private func imageDirectory() throws -> URL {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        return applicationSupport
            .appendingPathComponent("Peers", isDirectory: true)
            .appendingPathComponent("Images", isDirectory: true)
    }
}

enum PostRepositoryError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? {
        "A saved post has an invalid identifier."
    }
}
