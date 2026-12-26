import SwiftUI

struct ActivityView: View {
    @ObservedObject var appState: AppState
    let profile: Profile
    let seen: Int64
    @Binding var visible: Bool
    let openFeed: () -> Void

    private struct Destination: Hashable {
        let postID: UUID
        let comments: Bool
    }

    private enum Period: String, CaseIterable {
        case today = "Today", yesterday = "Yesterday", week = "This week", older = "Earlier"

        init(_ date: Date) {
            let calendar = Calendar.current
            if calendar.isDateInToday(date) { self = .today }
            else if calendar.isDateInYesterday(date) { self = .yesterday }
            else if calendar.isDate(date, equalTo: .now, toGranularity: .weekOfYear) { self = .week }
            else { self = .older }
        }
    }

    var body: some View {
        let sections = Dictionary(grouping: appState.activity.items) { Period($0.latest.receivedAt) }
        NavigationStack {
            ZStack {
                PeersBackground()
                if sections.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "bell").font(.largeTitle).foregroundStyle(PeersTheme.accent)
                        Text("No activity yet").font(.title3.bold())
                        Text("New posts, comments and likes on your posts will appear here.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding(32)
                } else {
                    List {
                        ForEach(Period.allCases, id: \.self) { period in
                            if let items = sections[period] {
                                Section {
                                    ForEach(items) { item in
                                        if item.latest.kind == "post" {
                                            Button(action: openFeed) { row(item) }.buttonStyle(.plain)
                                        } else {
                                            NavigationLink(value: Destination(postID: item.latest.postID,
                                                                              comments: item.latest.kind == "comment")) {
                                                row(item)
                                            }
                                        }
                                    }
                                } header: {
                                    Text(period.rawValue).font(.headline).textCase(nil).foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationDestination(for: Destination.self) { destination in
                if let post = appState.activityPost(destination.postID) {
                    if destination.comments {
                        CommentsView(post: post, currentProfile: profile, appState: appState)
                            .onAppear { appState.showDetail(post.id) }
                            .onDisappear { appState.showDetail(nil) }
                    } else {
                        ProfilePostDetail(post: post, receivedAt: post.createdAt, profile: profile,
                                          currentProfile: profile, appState: appState)
                    }
                } else {
                    Text("This post is no longer available.").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Activity")
            .onAppear { visible = true }
            .onDisappear { visible = false }
        }
    }

    private func title(_ item: ActivityItem) -> Text {
        let names = item.actors.prefix(2).map { appState.profiles[$0]?.name ?? "Peer" }
        let remaining = item.actors.count - names.count
        let authors = remaining == 0 ? names.joined(separator: " and ") :
            names.joined(separator: ", ") + (remaining == 1 ? " and 1 other" : " and \(remaining) others")
        switch item.latest.kind {
        case "post":
            let count = item.count == 1 ? "1 new post" : "\(item.count) new posts"
            return Text(count).bold() + Text(" from \(authors)")
        case "like": return Text(authors).bold() + Text(" liked your post")
        default: return Text(authors).bold() + Text(" commented on your post")
        }
    }

    private func row(_ item: ActivityItem) -> some View {
        let event = item.latest
        return HStack(spacing: 12) {
            PeerAvatar(name: appState.profiles[event.actor]?.name ?? "Peer", size: 42,
                       imageData: appState.profilePhoto(for: event.actor))
            VStack(alignment: .leading, spacing: 4) {
                title(item)
                if let comment = event.comment {
                    Text("“\(comment)”").lineLimit(2).foregroundStyle(.secondary)
                }
                RelativeTimestamp(date: event.receivedAt).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if item.id > seen {
                Circle().fill(PeersTheme.accent).frame(width: 8, height: 8).accessibilityLabel("New")
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}
