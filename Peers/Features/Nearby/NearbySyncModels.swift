import Foundation

struct NearbySyncGraph: Codable {
    let profiles: [Profile]
    let connections: [ProfileConnection]
}

struct NearbySyncImage: Codable {
    let id: UUID
    let data: Data
}

struct NearbySyncProfilePhoto: Codable {
    let photo: ProfilePhoto
    let data: Data
}

struct NearbySyncBundle: Codable {
    let profiles: [Profile]
    let posts: [Post]
    let images: [NearbySyncImage]
    let profilePhotos: [NearbySyncProfilePhoto]
    let likes: [Like]
    let comments: [Comment]
    let deletions: [DeletionTombstone]
}

enum ConnectionGraph {
    struct Reachability {
        let distances: [ProfileID: Int]
        let introducers: [ProfileID: Set<ProfileID>]
    }

    static func distances(from origin: ProfileID, profiles: [ProfileID: Profile],
                          connections: [ProfileConnection], limit: Int = 3) -> [ProfileID: Int] {
        reachability(from: origin, profiles: profiles, connections: connections, limit: limit).distances
    }

    static func connections(for profileId: ProfileID, profiles: [ProfileID: Profile],
                            connections: [ProfileConnection]) -> Set<ProfileID> {
        adjacency(profiles: profiles, connections: connections)[profileId, default: []]
    }

    static func reachability(from origin: ProfileID, profiles: [ProfileID: Profile],
                             connections: [ProfileConnection], limit: Int = 3) -> Reachability {
        let adjacency = adjacency(profiles: profiles, connections: connections)

        var distances = [origin: 0]
        var queue = [origin]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            let distance = distances[current] ?? 0
            guard distance < limit else { continue }
            for neighbour in adjacency[current, default: []] where distances[neighbour] == nil {
                distances[neighbour] = distance + 1
                queue.append(neighbour)
            }
        }

        var introducers: [ProfileID: Set<ProfileID>] = [:]
        for profileID in distances.keys where distances[profileID] == 1 {
            introducers[profileID] = [profileID]
        }
        if limit >= 2 {
            for distance in 2...limit {
                for profileID in distances.keys where distances[profileID] == distance {
                    let predecessors = adjacency[profileID, default: []].filter {
                        distances[$0] == distance - 1
                    }
                    introducers[profileID] = predecessors.reduce(into: Set<ProfileID>()) {
                        $0.formUnion(introducers[$1, default: []])
                    }
                }
            }
        }
        return Reachability(distances: distances, introducers: introducers)
    }

    private static func adjacency(profiles: [ProfileID: Profile],
                                  connections: [ProfileConnection]) -> [ProfileID: Set<ProfileID>] {
        let active = connections.filter(\.isConnected)
        let records = Dictionary(grouping: active) {
            EdgeKey($0.profileId, $0.connectedProfileId)
        }
        var adjacency: [ProfileID: Set<ProfileID>] = [:]

        for (key, approvals) in records {
            guard let first = profiles[key.first], let second = profiles[key.second],
                  approvals.contains(where: { approval in
                      approval.profileId == first.id && approval.connectedProfileId == second.id &&
                      SignedEntityVerifier.verify(approval, author: first)
                  }),
                  approvals.contains(where: { approval in
                      approval.profileId == second.id && approval.connectedProfileId == first.id &&
                      SignedEntityVerifier.verify(approval, author: second)
                  })
            else { continue }
            adjacency[first.id, default: []].insert(second.id)
            adjacency[second.id, default: []].insert(first.id)
        }

        return adjacency
    }

    private struct EdgeKey: Hashable {
        let first: ProfileID
        let second: ProfileID

        init(_ lhs: ProfileID, _ rhs: ProfileID) {
            first = min(lhs, rhs)
            second = max(lhs, rhs)
        }
    }
}
