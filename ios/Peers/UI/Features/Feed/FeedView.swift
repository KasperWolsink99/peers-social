import SwiftUI

private struct CardFrames: PreferenceKey {
    static var defaultValue: [UUID: CGRect] { [:] }
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct AwayFromTop: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() }
}

struct FeedRetryBanner: View {
    @ObservedObject var appState: AppState

    var body: some View {
        if let message = appState.feedFailureMessage {
            HStack {
                Text(message).font(.subheadline)
                Spacer()
                Button("Try Again") { appState.retryFeed() }
                Button { appState.dismissFeedFailure() } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("Dismiss")
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding()
        }
    }
}

struct FeedView: View {
    @State private var generation = 0
    @State private var previousIDs: [UUID] = []
    @State private var frames: [UUID: CGRect] = [:]
    @State private var lastRequest: UUID?
    @State private var failedTail: UUID?
    @ObservedObject var appState: AppState
    let profile: Profile
    let scrollRequest: Int
    @State private var isCreatingPost = false

    private var timeline: some View {
        GeometryReader { viewport in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("YOUR CIRCLE")
                                .font(.caption2.bold())
                                .tracking(1.2)
                                .foregroundStyle(PeersTheme.accent)
                            Menu {
                                Picker("Sort feed", selection: Binding(
                                    get: { appState.feedSort },
                                    set: { appState.sortFeed($0) }
                                )) {
                                    ForEach(FeedSort.allCases, id: \.self) { Text($0.title).tag($0) }
                                }
                            } label: {
                                Label(appState.feedSort.title, systemImage: "arrow.up.arrow.down")
                                    .font(.headline)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 18)
                        .id("heading")

                        ForEach(appState.feed, id: \.post.id) { row in
                            if let author = appState.profiles[row.post.posterId] {
                                let group = appState.groups[row.post.id]
                                if let group, group.rows.first?.post.id == row.post.id {
                                    batchHeader(group)
                                }
                                PostCard(
                                    post: row.post,
                                    receivedAt: row.receivedAt,
                                    profile: author,
                                    currentProfile: profile,
                                    appState: appState, grouped: group != nil
                                )
                                    .padding(.top, group == nil ? 10 : 0)
                                    .background(GeometryReader { card in
                                        Color.clear.preference(key: CardFrames.self, value: [
                                            row.post.id: card.frame(in: .named("timeline"))
                                        ])
                                    })
                                    .id(row.post.id)
                                if let group, group.count > 3, group.rows.last?.post.id == row.post.id {
                                    batchFooter(group, reader: reader)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 18)
                    .background(GeometryReader { stack in
                        Color.clear.preference(key: AwayFromTop.self,
                            value: stack.frame(in: .named("timeline")).minY < -1)
                    })
                }
                .coordinateSpace(name: "timeline")
                .overlay(alignment: .top) {
                    if appState.hasNewPosts {
                        Button("New posts ↑") { appState.showNewPosts() }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .shadow(radius: 3, y: 2)
                            .padding(.top, 8)
                    }
                }
                .onPreferenceChange(AwayFromTop.self) { appState.setReading($0) }
                .onPreferenceChange(CardFrames.self) { positions in
                    frames = positions
                    requestNext(positions, height: viewport.size.height)
                }
                .onChange(of: appState.postRevision) { _ in
                    if failedTail != appState.posts.last?.id { lastRequest = nil }
                    requestNext(frames, height: viewport.size.height)
                }
                .onAppear {
                    previousIDs = appState.feed.map { $0.post.id }
                    generation = appState.feedGeneration
                }
                .onChange(of: appState.feed.map { $0.post.id }) { ids in
                    let old = previousIDs
                    previousIDs = ids
                    // Restore the first surviving visible card at its previous pixel offset.
                    guard generation == appState.feedGeneration, let first = old.first, (frames[first]?.minY ?? -1) < 0,
                          let anchor = old.first(where: { id in
                              guard let rect = frames[id] else { return false }
                              return rect.maxY > 0 && rect.minY < viewport.size.height && ids.contains(id)
                          }), old.firstIndex(of: anchor) != ids.firstIndex(of: anchor),
                          let rect = frames[anchor] else { return }
                    let space = viewport.size.height - rect.height
                    let fraction = abs(space) < 1 ? 0 : rect.minY / space
                    reader.scrollTo(anchor, anchor: UnitPoint(x: 0.5, y: fraction))
                }
                .onChange(of: scrollRequest) { _ in
                    withAnimation { reader.scrollTo("heading", anchor: .top) }
                }
                .onChange(of: appState.feedGeneration) { value in
                    generation = value
                    frames = [:]
                    failedTail = nil
                    lastRequest = nil
                    reader.scrollTo("heading", anchor: .top)
                }
            }
        }
    }

    private func batchHeader(_ group: FeedGroup) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(PeersTheme.accent)
            RelativeTimestamp(date: group.batch.started, prefix: "Synced ")
            Spacer()
            Text("\(group.count) posts").foregroundStyle(.secondary)
            if group.expanded {
                Button {
                    appState.expandBatch(group.batch.id, limit: 3)
                } label: {
                    Image(systemName: "chevron.up").frame(width: 44, height: 44)
                }.accessibilityLabel("Show less")
            }
        }
        .font(.subheadline.weight(.medium))
        .frame(minHeight: 44)
        .padding(.horizontal, 16)
        .padding(.top, 10)
    }

    @ViewBuilder
    private func batchFooter(_ group: FeedGroup, reader: ScrollViewProxy) -> some View {
        if group.expanded && group.rows.count < group.count {
            ProgressView().frame(maxWidth: .infinity)
                .task(id: group.rows.count) {
                    appState.expandBatch(group.batch.id, limit: group.rows.count + 10)
                }
        } else {
            let other = group.count - 3
            Button {
                if group.expanded, let first = group.rows.first {
                    reader.scrollTo(first.post.id, anchor: .top)
                }
                withAnimation(.easeInOut(duration: 0.2)) {
                    appState.expandBatch(group.batch.id, limit: group.expanded ? 3 : 13)
                }
            } label: {
                HStack(spacing: 10) {
                    HStack(spacing: -8) {
                        ForEach(Array(group.thumbnails.enumerated()), id: \.offset) { _, picture in
                            LazyPostPicture(picture: picture, appState: appState)
                                .frame(width: 32, height: 32).clipShape(Circle()).accessibilityHidden(true)
                        }
                    }
                    Text(group.expanded ? "Show less" : (other == 1 ? "+ 1 other post" : "+ \(other) other posts"))
                    Image(systemName: group.expanded ? "chevron.up" : "chevron.down")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(PeersTheme.accent)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
        }
    }

    private func requestNext(_ positions: [UUID: CGRect], height: CGFloat) {
        guard generation == appState.feedGeneration, appState.posts.count >= 10,
              let tail = appState.posts.last?.id else { return }
        let nearEnd = appState.feed.suffix(2).contains { row in
            guard let frame = positions[row.post.id] else { return false }
            return frame.minY < height && frame.maxY > 0
        }
        guard nearEnd else {
            // Re-arm only after the reader leaves the failed page boundary.
            if failedTail == tail && !positions.isEmpty {
                lastRequest = nil
                failedTail = nil
            }
            return
        }
        guard lastRequest != tail else { return }
        lastRequest = tail
        appState.more()
        failedTail = appState.paginationFailed ? tail : nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PeersBackground()

                if appState.posts.isEmpty {
                    VStack(spacing: 18) {
                        ZStack {
                            Circle()
                                .fill(PeersTheme.accentSoft)
                                .frame(width: 112, height: 112)
                            Image(systemName: "photo.stack.fill")
                                .font(.system(size: 42, weight: .medium))
                                .foregroundStyle(PeersTheme.accent)
                        }

                        Text("Start the conversation")
                            .font(.title2.bold())

                        Text("Share a moment and give your nearby\npeers something to talk about.")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)

                        Button {
                            appState.clearPostError()
                            isCreatingPost = true
                        } label: {
                            Label("Share your first post", systemImage: "plus")
                        }
                        .buttonStyle(PeersPrimaryButtonStyle())
                        .padding(.top, 8)
                    }
                    .padding(28)
                } else {
                    timeline
                }
            }
            .navigationTitle("Peers")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
#if DEBUG
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button {
                            appState.loadSampleData()
                        } label: {
                            Label("Load sample posts", systemImage: "person.3.fill")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Development options")
                }
#endif
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        appState.clearPostError()
                        isCreatingPost = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.body.bold())
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(PeersTheme.accent, in: Circle())
                    }
                    .accessibilityLabel("Create post")
                }
            }
            .overlay(alignment: .bottom) { FeedRetryBanner(appState: appState) }
            .sheet(isPresented: $isCreatingPost) {
                CreatePostView(errorMessage: appState.postErrorMessage) { description, imageData in
                    appState.savePost(
                        description: description,
                        imageData: imageData,
                        posterId: profile.id
                    )
                }
            }
            .alert(
                "Unable to Load Posts",
                isPresented: Binding(
                    get: { appState.postErrorMessage != nil && !isCreatingPost },
                    set: { isPresented in
                        if !isPresented {
                            appState.clearPostError()
                        }
                    }
                )
            ) {
                Button("Try Again") {
                    appState.reloadPosts()
                }
                Button("OK", role: .cancel) {}
            } message: {
                Text(appState.postErrorMessage ?? "An unknown error occurred.")
            }
        }
        .tint(PeersTheme.accent)
    }
}
