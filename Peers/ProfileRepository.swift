import Foundation
import SQLite

protocol ProfileRepositoryProtocol {
    func loadCurrentProfile() throws -> Profile?
    func loadProfiles() throws -> [Profile]
    func save(_ profile: Profile) throws
    func saveCurrent(_ profile: Profile) throws
}

final class ProfileRepository: ProfileRepositoryProtocol {
    private let database: Connection

    init(database: Connection) {
        self.database = database
    }

    func loadCurrentProfile() throws -> Profile? {
        let currentProfileSetting = DatabaseSchema.AppState.table.filter(
            DatabaseSchema.AppState.key == DatabaseSchema.AppState.currentProfileIdKey
        )

        guard let setting = try database.pluck(currentProfileSetting),
              let currentProfileId = UUID(uuidString: setting[DatabaseSchema.AppState.value]) else {
            return nil
        }

        return try loadProfile(id: currentProfileId)
    }

    func loadProfiles() throws -> [Profile] {
        try database.prepare(DatabaseSchema.Profiles.table).map(profile(from:))
    }

    func save(_ profile: Profile) throws {
        try database.run(DatabaseSchema.Profiles.table.insert(
            or: .replace,
            DatabaseSchema.Profiles.id <- profile.id.uuidString,
            DatabaseSchema.Profiles.username <- profile.username,
            DatabaseSchema.Profiles.name <- profile.name,
            DatabaseSchema.Profiles.bio <- profile.bio
        ))
    }

    func saveCurrent(_ profile: Profile) throws {
        try database.transaction {
            try save(profile)
            try database.run(DatabaseSchema.AppState.table.insert(
                or: .replace,
                DatabaseSchema.AppState.key <- DatabaseSchema.AppState.currentProfileIdKey,
                DatabaseSchema.AppState.value <- profile.id.uuidString
            ))
        }
    }

    private func loadProfile(id: UUID) throws -> Profile? {
        let query = DatabaseSchema.Profiles.table.filter(DatabaseSchema.Profiles.id == id.uuidString)
        guard let row = try database.pluck(query) else { return nil }
        return try profile(from: row)
    }

    private func profile(from row: Row) throws -> Profile {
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
}

enum ProfileRepositoryError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? {
        "The saved profile has an invalid identifier."
    }
}
