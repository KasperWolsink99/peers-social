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
        let table = DatabaseSchema.Profiles.table
        let values: [Setter] = [
            DatabaseSchema.Profiles.username <- profile.username,
            DatabaseSchema.Profiles.name <- profile.name,
            DatabaseSchema.Profiles.bio <- profile.bio,
            DatabaseSchema.Profiles.postVisibility <- Int64(profile.postVisibility.rawValue),
            DatabaseSchema.Profiles.connectionCount <- Int64(profile.connectionCount),
            DatabaseSchema.Profiles.publicKey <- Blob(bytes: [UInt8](profile.publicKey)),
            DatabaseSchema.Profiles.revision <- Int64(profile.revision),
            DatabaseSchema.Profiles.formatVersion <- Int64(profile.formatVersion),
            DatabaseSchema.Profiles.signature <- Blob(bytes: [UInt8](profile.signature))
        ]

        try database.run(table.upsert(
            [DatabaseSchema.Profiles.id <- profile.id] + values,
            onConflictOf: DatabaseSchema.Profiles.id,
            set: values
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
        guard let visibility = PostVisibility(
            rawValue: Int(row[DatabaseSchema.Profiles.postVisibility])
        ) else { throw ProfileRepositoryError.invalidVisibility }

        return Profile(
            id: row[DatabaseSchema.Profiles.id],
            publicKey: Data(row[DatabaseSchema.Profiles.publicKey].bytes),
            username: row[DatabaseSchema.Profiles.username],
            name: row[DatabaseSchema.Profiles.name],
            bio: row[DatabaseSchema.Profiles.bio],
            postVisibility: visibility,
            connectionCount: Int(row[DatabaseSchema.Profiles.connectionCount]),
            revision: UInt64(row[DatabaseSchema.Profiles.revision]),
            formatVersion: Int(row[DatabaseSchema.Profiles.formatVersion]),
            signature: Data(row[DatabaseSchema.Profiles.signature].bytes)
        )
    }
}

enum ProfileRepositoryError: LocalizedError {
    case invalidIdentifier
    case invalidVisibility

    var errorDescription: String? {
        switch self {
        case .invalidIdentifier: "The saved profile has an invalid identifier."
        case .invalidVisibility: "The saved profile has an invalid visibility setting."
        }
    }
}
