import Foundation

struct Profile {
    let id: ProfileID
    let publicKey: Data
    let username: String
    let name: String
    let bio: String
    let revision: UInt64
    let formatVersion: Int
    let signature: Data
}
