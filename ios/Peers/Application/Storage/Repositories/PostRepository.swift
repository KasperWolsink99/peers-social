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

    func page(sort: FeedSort, after: FeedRow?, limit: Int, author: ProfileID?, skipBatch: String?) throws -> [FeedRow] {
        let posts = DatabaseSchema.Posts.self
        let time = sort == .received ? posts.receivedAt : posts.createdAt
        var query = posts.table
        if let author { query = query.filter(posts.posterId == author) }
        if let skipBatch {
            query = query.filter(SQLite.Expression<Bool>("id NOT IN (SELECT post FROM sync_members WHERE batch=?)", [skipBatch]))
        }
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
        try rows(query, metadata: false).map(\.post)
    }

    private func rows(_ query: Table, metadata: Bool = true) throws -> [FeedRow] {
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
            // The indexed feed cursor uses the batch start, independently of actual receipt.
            let time = Date(timeIntervalSince1970: row[DatabaseSchema.Posts.receivedAt])
            guard metadata else { return FeedRow(post: post, receivedAt: time) }
            for member in try database.prepare("SELECT batch, receipt FROM sync_members WHERE post=?", id.uuidString) {
                if let batch = member[0] as? String, let receipt = member[1] as? Double {
                    return FeedRow(post: post, receivedAt: Date(timeIntervalSince1970: receipt),
                                   batch: SyncBatch(id: batch, started: time))
                }
            }
            return FeedRow(post: post, receivedAt: time)
        }
    }

    func members(_ id: String, distances: [ProfileID: Int]) throws -> [UUID] {
        let query = try database.prepare("""
            SELECT id, posterId, postVisibility FROM sync_members JOIN posts ON post=id
            WHERE batch=? ORDER BY createdAt DESC, id DESC
            """, id)
        return query.compactMap { row in
            guard let author = row[1] as? String, let distance = distances[author],
                  let visibility = row[2] as? Int64, distance <= visibility,
                  let value = row[0] as? String else { return nil }
            return UUID(uuidString: value)
        }
    }

    func resumeBatch(peer: ProfileID, now: Date) throws -> SyncBatch {
        let time = now.timeIntervalSince1970
        for row in try database.prepare("SELECT id, started, activity FROM sync_batches WHERE peer=? AND completed IS NULL", peer) {
            if let id = row[0] as? String, let start = row[1] as? Double, let activity = row[2] as? Double,
               (0...1800).contains(time - activity) {
                return SyncBatch(id: id, started: Date(timeIntervalSince1970: start))
            }
        }
        try finishBatch(peer: peer, now: now)
        let batch = SyncBatch(id: UUID().uuidString, started: now)
        try database.run("INSERT INTO sync_batches(id, peer, started, activity) VALUES (?, ?, ?, ?)",
                         batch.id, peer, time, time)
        return batch
    }

    func finishBatch(peer: ProfileID, now: Date) throws {
        try database.run("UPDATE sync_batches SET completed=? WHERE peer=? AND completed IS NULL",
                         now.timeIntervalSince1970, peer)
    }

    func progressBatch(id: String, now: Date) throws {
        try database.run("UPDATE sync_batches SET activity=? WHERE id=?", now.timeIntervalSince1970, id)
    }

    func save(_ post: Post, receivedAt: Date, batch: SyncBatch?) throws {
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
                 DatabaseSchema.Posts.receivedAt <- (batch?.started ?? receivedAt).timeIntervalSince1970] + values,
                onConflictOf: DatabaseSchema.Posts.id, set: values
            ))
            if let batch {
                try database.run("INSERT OR IGNORE INTO sync_members VALUES (?, ?, ?)",
                                 postId, batch.id, receivedAt.timeIntervalSince1970)
                try progressBatch(id: batch.id, now: receivedAt)
            }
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
