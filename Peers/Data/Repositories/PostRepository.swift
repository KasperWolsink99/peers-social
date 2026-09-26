import Foundation
import SQLite

protocol PostRepositoryProtocol {
    func loadPosts() throws -> [Post]
    func loadPosts(for profileIds: Set<ProfileID>) throws -> [Post]
    func save(_ post: Post) throws
    func saveImage(_ data: Data, id: UUID) throws
    func loadImage(id: UUID) throws -> Data?
}

final class PostRepository: PostRepositoryProtocol {
    private let database: Connection

    init(database: Connection) {
        self.database = database
    }

    func loadPosts() throws -> [Post] {
        try loadPosts(query: DatabaseSchema.Posts.table.order(DatabaseSchema.Posts.createdAt.desc))
    }

    func loadPosts(for profileIds: Set<ProfileID>) throws -> [Post] {
        let identifiers = Array(profileIds)
        let query = DatabaseSchema.Posts.table
            .filter(identifiers.contains(DatabaseSchema.Posts.posterId))
            .order(DatabaseSchema.Posts.createdAt.desc)

        return try loadPosts(query: query)
    }

    private func loadPosts(query: Table) throws -> [Post] {
        try database.prepare(query).map { row in
            guard
                let id = UUID(uuidString: row[DatabaseSchema.Posts.id]),
                let imageId = UUID(uuidString: row[DatabaseSchema.Posts.imageId])
            else {
                throw PostRepositoryError.invalidIdentifier
            }

            return Post(
                id: id,
                posterId: row[DatabaseSchema.Posts.posterId],
                description: row[DatabaseSchema.Posts.description],
                imageId: imageId,
                imageHash: Data(row[DatabaseSchema.Posts.imageHash].bytes),
                createdAt: Date(timeIntervalSince1970: row[DatabaseSchema.Posts.createdAt]),
                formatVersion: Int(row[DatabaseSchema.Posts.formatVersion]),
                signature: Data(row[DatabaseSchema.Posts.signature].bytes)
            )
        }
    }

    func save(_ post: Post) throws {
        let postId = post.id.uuidString
        let table = DatabaseSchema.Posts.table
        let values: [Setter] = [
            DatabaseSchema.Posts.posterId <- post.posterId,
            DatabaseSchema.Posts.description <- post.description,
            DatabaseSchema.Posts.imageId <- post.imageId.uuidString,
            DatabaseSchema.Posts.imageHash <- Blob(bytes: [UInt8](post.imageHash)),
            DatabaseSchema.Posts.createdAt <- post.createdAt.timeIntervalSince1970,
            DatabaseSchema.Posts.formatVersion <- Int64(post.formatVersion),
            DatabaseSchema.Posts.signature <- Blob(bytes: [UInt8](post.signature))
        ]

        try database.run(table.upsert(
            [DatabaseSchema.Posts.id <- postId] + values,
            onConflictOf: DatabaseSchema.Posts.id,
            set: values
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
