import Foundation

struct NearbySyncGraph: Codable {
    let profiles: [Profile]
    let connections: [ProfileConnection]
}

struct NearbySyncImage: Codable {
    let id: UUID
    let data: Data
}

struct NearbySyncBundle: Codable {
    let profiles: [Profile]
    let posts: [Post]
    let images: [NearbySyncImage]
    let likes: [Like]
    let comments: [Comment]
    let deletions: [DeletionTombstone]
}

enum ConnectionGraph {
    static func distances(from origin: ProfileID, profiles: [ProfileID: Profile],
                          connections: [ProfileConnection], limit: Int = 3) -> [ProfileID: Int] {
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

        var result = [origin: 0]
        var queue = [origin]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            let distance = result[current] ?? 0
            guard distance < limit else { continue }
            for neighbour in adjacency[current, default: []] where result[neighbour] == nil {
                result[neighbour] = distance + 1
                queue.append(neighbour)
            }
        }
        return result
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
