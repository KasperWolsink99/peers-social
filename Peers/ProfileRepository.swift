import Foundation
import SQLite

protocol ProfileRepositoryProtocol {
    func loadProfile() throws -> Profile?
    func save(_ profile: Profile) throws
}

final class ProfileRepository: ProfileRepositoryProtocol {
    private let database: Connection

    init(database: Connection) {
        self.database = database
    }

    func loadProfile() throws -> Profile? {
        guard let row = try database.pluck(DatabaseSchema.Profiles.table) else {
            return nil
        }

        guard let id = UUID(uuidString: row[DatabaseSchema.Profiles.id]) else {
            throw ProfileRepositoryError.invalidIdentifier
        }

        return Profile(
            id: id,
            username: row[DatabaseSchema.Profiles.username],
            name: row[DatabaseSchema.Profiles.name],
            bio: row[DatabaseSchema.Profiles.bio]
        )
    }

    func save(_ profile: Profile) throws {
        try database.transaction {
            try database.run(DatabaseSchema.Profiles.table.delete())
            try database.run(DatabaseSchema.Profiles.table.insert(
                DatabaseSchema.Profiles.id <- profile.id.uuidString,
                DatabaseSchema.Profiles.username <- profile.username,
                DatabaseSchema.Profiles.name <- profile.name,
                DatabaseSchema.Profiles.bio <- profile.bio
            ))
        }
    }
}

enum ProfileRepositoryError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? {
        "The saved profile has an invalid identifier."
    }
}
