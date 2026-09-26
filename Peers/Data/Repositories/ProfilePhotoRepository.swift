import Foundation
import SQLite

protocol ProfilePhotoRepositoryProtocol {
    func loadPhotos() throws -> [ProfilePhoto]
    func save(_ photo: ProfilePhoto, imageData: Data) throws
    func loadImage(profileId: ProfileID) throws -> Data?
}

final class ProfilePhotoRepository: ProfilePhotoRepositoryProtocol {
    private let database: Connection

    init(database: Connection) { self.database = database }

    func loadPhotos() throws -> [ProfilePhoto] {
        try database.prepare(DatabaseSchema.ProfilePhotos.table).map { row in
            ProfilePhoto(
                profileId: row[DatabaseSchema.ProfilePhotos.profileId],
                imageHash: Data(row[DatabaseSchema.ProfilePhotos.imageHash].bytes),
                revision: UInt64(row[DatabaseSchema.ProfilePhotos.revision]),
                formatVersion: Int(row[DatabaseSchema.ProfilePhotos.formatVersion]),
                signature: Data(row[DatabaseSchema.ProfilePhotos.signature].bytes)
            )
        }
    }

    func save(_ photo: ProfilePhoto, imageData: Data) throws {
        let directory = try imageDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try imageData.write(to: directory.appendingPathComponent(photo.profileId), options: .atomic)
        try database.run(DatabaseSchema.ProfilePhotos.table.insert(
            or: .replace,
            DatabaseSchema.ProfilePhotos.profileId <- photo.profileId,
            DatabaseSchema.ProfilePhotos.imageHash <- Blob(bytes: [UInt8](photo.imageHash)),
            DatabaseSchema.ProfilePhotos.revision <- Int64(photo.revision),
            DatabaseSchema.ProfilePhotos.formatVersion <- Int64(photo.formatVersion),
            DatabaseSchema.ProfilePhotos.signature <- Blob(bytes: [UInt8](photo.signature))
        ))
    }

    func loadImage(profileId: ProfileID) throws -> Data? {
        let url = try imageDirectory().appendingPathComponent(profileId)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    private func imageDirectory() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("Peers", isDirectory: true)
            .appendingPathComponent("ProfilePhotos", isDirectory: true)
    }
}
