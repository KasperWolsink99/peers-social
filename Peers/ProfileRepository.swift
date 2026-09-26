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

        guard let setting = try database.pluck(currentProfileSetting) else {
            return nil
        }

        return try loadProfile(id: setting[DatabaseSchema.AppState.value])
    }

    func loadProfiles() throws -> [Profile] {
        try database.prepare(DatabaseSchema.Profiles.table).map(profile(from:))
    }

    func save(_ profile: Profile) throws {
        try database.run(DatabaseSchema.Profiles.table.insert(
            or: .replace,
            DatabaseSchema.Profiles.id <- profile.id,
            DatabaseSchema.Profiles.username <- profile.username,
            DatabaseSchema.Profiles.name <- profile.name,
            DatabaseSchema.Profiles.bio <- profile.bio,
            DatabaseSchema.Profiles.publicKey <- Blob(bytes: [UInt8](profile.publicKey)),
            DatabaseSchema.Profiles.revision <- Int64(profile.revision),
            DatabaseSchema.Profiles.formatVersion <- Int64(profile.formatVersion),
            DatabaseSchema.Profiles.signature <- Blob(bytes: [UInt8](profile.signature))
        ))
    }

    func saveCurrent(_ profile: Profile) throws {
        try database.transaction {
            try save(profile)
            try database.run(DatabaseSchema.AppState.table.insert(
                or: .replace,
                DatabaseSchema.AppState.key <- DatabaseSchema.AppState.currentProfileIdKey,
                DatabaseSchema.AppState.value <- profile.id
            ))
        }
    }

    private func loadProfile(id: ProfileID) throws -> Profile? {
        let query = DatabaseSchema.Profiles.table.filter(DatabaseSchema.Profiles.id == id)
        guard let row = try database.pluck(query) else { return nil }
        return try profile(from: row)
    }

    private func profile(from row: Row) throws -> Profile {
        return Profile(
            id: row[DatabaseSchema.Profiles.id],
            publicKey: Data(row[DatabaseSchema.Profiles.publicKey].bytes),
            username: row[DatabaseSchema.Profiles.username],
            name: row[DatabaseSchema.Profiles.name],
            bio: row[DatabaseSchema.Profiles.bio],
            revision: UInt64(row[DatabaseSchema.Profiles.revision]),
            formatVersion: Int(row[DatabaseSchema.Profiles.formatVersion]),
            signature: Data(row[DatabaseSchema.Profiles.signature].bytes)
        )
    }
}

enum ProfileRepositoryError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? {
        "The saved profile has an invalid identifier."
    }
}
