import Foundation
import SQLite

final class PostRepository: PostRepositoryProtocol {
    private let database: Connection
    private let imageDirectory: URL

    init(database: Connection, imageDirectory: URL) {
        self.database = database
        self.imageDirectory = imageDirectory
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
                let id = UUID(uuidString: row[DatabaseSchema.Posts.id])
            else {
                throw PostRepositoryError.invalidIdentifier
            }

            guard let visibility = PostVisibility(rawValue: Int(row[DatabaseSchema.Posts.postVisibility])) else {
                throw PostRepositoryError.invalidVisibility
            }
            return Post(
                id: id,
                posterId: row[DatabaseSchema.Posts.posterId],
                description: row[DatabaseSchema.Posts.description],
                postVisibility: visibility,
                images: try JSONDecoder().decode([PostImage].self, from: Data(row[DatabaseSchema.Posts.images].bytes)),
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
            DatabaseSchema.Posts.postVisibility <- Int64(post.postVisibility.rawValue),
            DatabaseSchema.Posts.images <- Blob(bytes: [UInt8](try JSONEncoder().encode(post.images))),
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

    // Separate from published images: feed refreshes prune unreferenced files.
    private var staging: URL { imageDirectory.appendingPathComponent("incoming") }

    func stagedImage(_ image: PostImage) throws -> Data? {
        let file = staging.appendingPathComponent(image.fileName)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        return image.matches(data) ? data : nil
    }

    func stageImage(_ data: Data, for image: PostImage) throws {
        guard image.matches(data) else { throw PostRepositoryError.invalidImageHash }
        let files = FileManager.default
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        try data.write(to: staging.appendingPathComponent(image.fileName), options: .atomic)
        let entries = try files.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.lastPathComponent.count == 64 }
            .map { ($0, try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) }
        for (file, _) in entries.sorted(by: { $0.1 > $1.1 }).dropFirst(32) {
            try files.removeItem(at: file)
        }
    }

    func removeUnusedImages() throws {
        guard FileManager.default.fileExists(atPath: imageDirectory.path) else { return }
        let used = Set(try loadPosts().flatMap { $0.images.map(\.fileName) })
        for file in try FileManager.default.contentsOfDirectory(at: imageDirectory,
                                                               includingPropertiesForKeys: nil) {
            guard file.lastPathComponent.count == 64, file.lastPathComponent.allSatisfy(\.isHexDigit),
                  !used.contains(file.lastPathComponent) else { continue }
            try FileManager.default.removeItem(at: file)
        }
    }

    func saveImage(_ data: Data, for image: PostImage) throws {
        guard image.matches(data) else { throw PostRepositoryError.invalidImageHash }
        guard try loadImage(image) == nil else { return }
        let directory = imageDirectory
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try data.write(to: directory.appendingPathComponent(image.fileName), options: .atomic)
        let staged = staging.appendingPathComponent(image.fileName)
        if FileManager.default.fileExists(atPath: staged.path) { try FileManager.default.removeItem(at: staged) }
    }

    func loadImage(_ image: PostImage) throws -> Data? {
        let fileURL = imageDirectory.appendingPathComponent(image.fileName)

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }

        let data = try Data(contentsOf: fileURL)
        return image.matches(data) ? data : nil
    }
}

enum PostRepositoryError: LocalizedError {
    case invalidIdentifier
    case invalidVisibility
    case invalidImageHash

    var errorDescription: String? {
        switch self {
        case .invalidIdentifier: return "A saved post has an invalid identifier."
        case .invalidVisibility: return "A saved post has an invalid visibility setting."
        case .invalidImageHash: return "The picture does not match the signed post."
        }
    }
}
