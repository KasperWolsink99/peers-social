import Foundation

struct NearbyPeer: Identifiable {
    enum Status: Equatable {
        case available
        case requesting
        case authenticating
        case syncing
        case connected
        case failed(String)
    }

    let endpointId: PeerEndpointID
    let profileId: ProfileID
    let username: String
    var status: Status

    var id: PeerEndpointID { endpointId }
}

struct IncomingNearbyRequest: Identifiable {
    let endpointId: PeerEndpointID
    let profileId: ProfileID
    let username: String

    var id: PeerEndpointID { endpointId }
}

