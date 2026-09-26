import Foundation

struct ProfilePhoto: Codable {
    let profileId: ProfileID
    let imageHash: Data
    let revision: UInt64
    let formatVersion: Int
    let signature: Data
}
