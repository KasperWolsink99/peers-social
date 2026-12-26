import Foundation
import SQLite

final class PostRepository: PostRepositoryProtocol {
    private let database: Connection
    private let imageDirectory: URL

    init(database: Connection, imageDirectory: URL) {
        self.database = database
        self.imageDirectory = imageDirectory
    }

    private(set) var mediaRevision = 0
    var inserted = Set<UUID>()

    func markActivitySeen(_ id: Int64) throws {
        try database.run("UPDATE activity_state SET seen = max(seen, ?)", id)
    }

    func closePostBatch(_ id: Int64) throws {
        try database.run("UPDATE activity_state SET feed_boundary = max(feed_boundary, ?)", id)
    }

    func activity(distances: [ProfileID: Int]) throws -> ActivitySnapshot {
        var seen: Int64 = 0
        var events: [ActivityEvent] = []
        let statement = try database.prepare("""
            SELECT a.id, a.kind, a.actor, a.post_id, a.batch, a.received_ms, c.body,
                   p.posterId, p.postVisibility, s.seen
            FROM activities a JOIN posts p ON p.id = a.post_id
            LEFT JOIN comments c ON c.id = a.comment_id
            CROSS JOIN activity_state s ORDER BY a.id DESC
            """)
        for row in statement {
            guard let id = row[0] as? Int64, let kind = row[1] as? String,
                  let actor = row[2] as? String, let rawID = row[3] as? String,
                  let postID = UUID(uuidString: rawID), let batch = row[4] as? Int64,
                  let received = row[5] as? Int64, let poster = row[7] as? String,
                  let visibility = row[8] as? Int64, let lastSeen = row[9] as? Int64,
                  let distance = distances[poster], distance <= Int(visibility) else { continue }
            seen = lastSeen
            events.append(ActivityEvent(id: id, kind: kind, actor: actor, postID: postID,
                batch: batch, receivedAt: Date(timeIntervalSince1970: Double(received) / 1000),
                comment: row[6] as? String))
        }
        return ActivitySnapshot(events: events, seen: seen)
    }

    func loadSort() throws -> FeedSort {
        let state = DatabaseSchema.AppState.self
        guard let row = try database.pluck(state.table.filter(state.key == "feedSort")) else { return .received }
        return FeedSort(rawValue: row[state.value]) ?? .received
    }

    func saveSort(_ sort: FeedSort) throws {
        let state = DatabaseSchema.AppState.self
        try database.run(state.table.insert(or: .replace, state.key <- "feedSort", state.value <- sort.rawValue))
    }

    func row(_ id: UUID) throws -> FeedRow? {
        try rows(DatabaseSchema.Posts.table.filter(DatabaseSchema.Posts.id == id.uuidString)).first
    }

    func page(sort: FeedSort, after: FeedRow?, limit: Int, author: ProfileID?) throws -> [FeedRow] {
        let posts = DatabaseSchema.Posts.self
        let time = sort == .received ? posts.receivedAt : posts.createdAt
        var query = posts.table
        if let author { query = query.filter(posts.posterId == author) }
        if let after {
            let column = sort == .received ? "receivedAt" : "createdAt"
            query = query.filter(SQLite.Expression<Bool>("(\(column), id) < (?, ?)",
                [after.time(sort).timeIntervalSince1970, after.post.id.uuidString]))
        }
        return try rows(query.order(time.desc, posts.id.desc).limit(limit))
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
        try rows(query).map(\.post)
    }

    private func rows(_ query: Table) throws -> [FeedRow] {
        try database.prepare(query).map { row in
            guard
                let id = UUID(uuidString: row[DatabaseSchema.Posts.id])
            else {
                throw PostRepositoryError.invalidIdentifier
            }

            guard let visibility = PostVisibility(rawValue: Int(row[DatabaseSchema.Posts.postVisibility])) else {
                throw PostRepositoryError.invalidVisibility
            }
            let post = Post(
                id: id,
                posterId: row[DatabaseSchema.Posts.posterId],
                description: row[DatabaseSchema.Posts.description],
                postVisibility: visibility,
                images: try JSONDecoder().decode([PostImage].self, from: Data(row[DatabaseSchema.Posts.images].bytes)),
                createdAt: Date(timeIntervalSince1970: row[DatabaseSchema.Posts.createdAt]),
                formatVersion: Int(row[DatabaseSchema.Posts.formatVersion]),
                signature: Data(row[DatabaseSchema.Posts.signature].bytes)
            )
            return FeedRow(post: post, receivedAt: Date(timeIntervalSince1970: row[DatabaseSchema.Posts.receivedAt]))
        }
    }

    func save(_ post: Post, receivedAt: Date) throws {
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

        try database.transaction {
            try database.run(table.upsert(
                [DatabaseSchema.Posts.id <- postId,
                 DatabaseSchema.Posts.receivedAt <- receivedAt.timeIntervalSince1970] + values,
                onConflictOf: DatabaseSchema.Posts.id, set: values
            ))
            try database.run("DELETE FROM postFiles WHERE postId = ?", postId)
            for image in post.images {
                try database.run("INSERT OR IGNORE INTO postFiles VALUES (?, ?)", postId, image.fileName)
            }
        }
        inserted.insert(post.id)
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
        let used = Set(try database.prepare("SELECT DISTINCT name FROM postFiles").compactMap { $0[0] as? String })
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
        mediaRevision += 1
        let staged = staging.appendingPathComponent(image.fileName)
        if FileManager.default.fileExists(atPath: staged.path) { try FileManager.default.removeItem(at: staged) }
    }

    func loadImage(_ image: PostImage) throws -> Data? {
        try Self.read(image, in: imageDirectory)
    }

    func loadDisplayImage(_ image: PostImage) async throws -> Data? {
        // Only immutable file inputs cross the actor boundary, never the SQLite connection.
        let directory = imageDirectory
        return try await Task.detached(priority: .userInitiated) {
            try Self.read(image, in: directory)
        }.value
    }

    private static func read(_ image: PostImage, in directory: URL) throws -> Data? {
        let fileURL = directory.appendingPathComponent(image.fileName)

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
