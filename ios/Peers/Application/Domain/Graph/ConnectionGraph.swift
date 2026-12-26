import Foundation

enum ConnectionGraph {
    struct Reachability {
        let distances: [ProfileID: Int]
        let introducers: [ProfileID: Set<ProfileID>]

        func introducerProfiles(for profileId: ProfileID, profiles: [ProfileID: Profile]) -> [Profile] {
            guard distances[profileId].map({ $0 > 1 }) == true else { return [] }
            return introducers[profileId, default: []]
                .compactMap { profiles[$0] }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }

    static func distances(from origin: ProfileID, profiles: [ProfileID: Profile],
                          connections: [ProfileConnection]) -> [ProfileID: Int] {
        reachability(from: origin, profiles: profiles, connections: connections).distances
    }

    static func connections(for profileId: ProfileID, profiles: [ProfileID: Profile],
                            connections: [ProfileConnection]) -> Set<ProfileID> {
        adjacency(profiles: profiles, connections: connections)[profileId, default: []]
    }

    static func reachability(from origin: ProfileID, profiles: [ProfileID: Profile],
                             connections: [ProfileConnection]) -> Reachability {
        let adjacency = adjacency(profiles: profiles, connections: connections)

        let friends = adjacency[origin, default: []]
        var distances = [origin: 0]
        var introducers: [ProfileID: Set<ProfileID>] = [:]
        for friend in friends {
            distances[friend] = 1
            introducers[friend] = [friend]
            for other in adjacency[friend, default: []] where other != origin && !friends.contains(other) {
                distances[other] = 2
                introducers[other, default: []].insert(friend)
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
