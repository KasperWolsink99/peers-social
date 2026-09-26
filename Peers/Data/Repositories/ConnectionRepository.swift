import Foundation
import SQLite

protocol ConnectionRepositoryProtocol {
    func loadConnections() throws -> [ProfileConnection]
    func loadConnections(profileId: ProfileID) throws -> [ProfileConnection]
    func save(_ connection: ProfileConnection) throws
}

final class ConnectionRepository: ConnectionRepositoryProtocol {
    private let database: SQLite.Connection

    init(database: SQLite.Connection) {
        self.database = database
    }

    func loadConnections() throws -> [ProfileConnection] {
        try database.prepare(DatabaseSchema.Connections.table).map(connection(from:))
    }

    func loadConnections(profileId: ProfileID) throws -> [ProfileConnection] {
        let query = DatabaseSchema.Connections.table.filter(
            DatabaseSchema.Connections.profileId == profileId &&
            DatabaseSchema.Connections.isConnected == true
        )

        return try database.prepare(query).map(connection(from:))
    }

    private func connection(from row: Row) -> ProfileConnection {
        ProfileConnection(
                profileId: row[DatabaseSchema.Connections.profileId],
                connectedProfileId: row[DatabaseSchema.Connections.connectedProfileId],
                isConnected: row[DatabaseSchema.Connections.isConnected],
                sequence: UInt64(row[DatabaseSchema.Connections.sequence]),
                formatVersion: Int(row[DatabaseSchema.Connections.formatVersion]),
                signature: Data(row[DatabaseSchema.Connections.signature].bytes)
        )
    }

    func save(_ connection: ProfileConnection) throws {
        try database.run(DatabaseSchema.Connections.table.insert(
            or: .replace,
            DatabaseSchema.Connections.profileId <- connection.profileId,
            DatabaseSchema.Connections.connectedProfileId <- connection.connectedProfileId,
            DatabaseSchema.Connections.isConnected <- connection.isConnected,
            DatabaseSchema.Connections.sequence <- Int64(connection.sequence),
            DatabaseSchema.Connections.formatVersion <- Int64(connection.formatVersion),
            DatabaseSchema.Connections.signature <- Blob(bytes: [UInt8](connection.signature))
        ))
    }
}

enum ConnectionRepositoryError: LocalizedError {
    case invalidIdentifier

    var errorDescription: String? {
        "A saved connection has an invalid identifier."
    }
}
