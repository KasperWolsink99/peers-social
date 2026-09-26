import Foundation
import SQLite

protocol ConnectionRepositoryProtocol {
    func loadConnections(profileId: UUID) throws -> [ProfileConnection]
    func save(_ connection: ProfileConnection) throws
}

final class ConnectionRepository: ConnectionRepositoryProtocol {
    private let database: SQLite.Connection

    init(database: SQLite.Connection) {
        self.database = database
    }

    func loadConnections(profileId: UUID) throws -> [ProfileConnection] {
        let query = DatabaseSchema.Connections.table.filter(
            DatabaseSchema.Connections.profileId == profileId.uuidString
        )

        return try database.prepare(query).map { row in
            guard
                let profileId = UUID(uuidString: row[DatabaseSchema.Connections.profileId]),
                let connectedProfileId = UUID(
                    uuidString: row[DatabaseSchema.Connections.connectedProfileId]
                )
            else {
                throw ConnectionRepositoryError.invalidIdentifier
            }

            return ProfileConnection(
                profileId: profileId,
                connectedProfileId: connectedProfileId
            )
        }
    }

    func save(_ connection: ProfileConnection) throws {
        try database.run(DatabaseSchema.Connections.table.insert(
            or: .ignore,
            DatabaseSchema.Connections.profileId <- connection.profileId.uuidString,
            DatabaseSchema.Connections.connectedProfileId <- connection.connectedProfileId.uuidString
        ))
    }
}

enum ConnectionRepositoryError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? {
        "A saved connection has an invalid identifier."
    }
}
