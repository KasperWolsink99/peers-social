import Foundation
import SQLite

enum DatabaseSchema {
    enum Profiles {
        static let table = Table("profiles")
        static let id = SQLite.Expression<String>("id")
        static let username = SQLite.Expression<String>("username")
        static let name = SQLite.Expression<String>("name")
        static let bio = SQLite.Expression<String>("bio")
    }
}

final class DatabaseManager {
    let connection: Connection

    init() throws {
        let fileManager = FileManager.default
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let databaseDirectory = applicationSupport.appendingPathComponent("Peers", isDirectory: true)
        try fileManager.createDirectory(
            at: databaseDirectory,
            withIntermediateDirectories: true
        )

        connection = try Connection(
            databaseDirectory.appendingPathComponent("peers.sqlite3").path
        )
        try migrate()
    }

    private func migrate() throws {
        try connection.run(DatabaseSchema.Profiles.table.create(ifNotExists: true) { table in
            table.column(DatabaseSchema.Profiles.id, primaryKey: true)
            table.column(DatabaseSchema.Profiles.username)
            table.column(DatabaseSchema.Profiles.name)
            table.column(DatabaseSchema.Profiles.bio)
        })
    }
}
