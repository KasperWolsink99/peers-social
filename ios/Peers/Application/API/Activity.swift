import Foundation

struct ActivityEvent {
    let id: Int64
    let kind: String
    let actor: ProfileID
    let postID: UUID
    let batch: Int64
    let receivedAt: Date
    let comment: String?
}

struct ActivityItem: Identifiable {
    let latest: ActivityEvent
    let actors: [ProfileID]
    let count: Int
    var id: Int64 { latest.id }
}

struct ActivitySnapshot {
    let items: [ActivityItem]
    var seen: Int64
    var latest: Int64 { items.first?.id ?? 0 }
    var unseen: Bool { latest > seen }

    // Receipt IDs order groups even when several records arrived in one millisecond.
    init(events: [ActivityEvent] = [], seen: Int64 = 0) {
        self.seen = seen
        let groups = Dictionary(grouping: events) { event in
            switch event.kind {
            case "post": return "posts:\(event.batch)"
            case "like": return "likes:\(event.postID)"
            default: return "comment:\(event.id)"
            }
        }
        items = groups.values.map { group in
            var actors = Set<ProfileID>()
            return ActivityItem(latest: group[0], actors: group.map(\.actor).filter { actors.insert($0).inserted },
                                count: group.count)
        }.sorted { $0.id > $1.id }
    }
}
