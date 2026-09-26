import Foundation

struct ProfileConnection {
    let profileId: ProfileID
    let connectedProfileId: ProfileID
    let isConnected: Bool
    let sequence: UInt64
    let formatVersion: Int
    let signature: Data
}
