import SwiftUI

struct NearbyView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var nearbyService: NearbyService

    private var connectedPeers: [NearbyPeer] {
        nearbyService.peers.filter { appState.isConnected(to: $0.profileId) }
    }

    private var newPeers: [NearbyPeer] {
        nearbyService.peers.filter { !appState.isConnected(to: $0.profileId) }
    }

    var body: some View {
        NavigationStack {
            List {
                if !connectedPeers.isEmpty {
                    Section("Already connected") {
                        ForEach(connectedPeers) { peer in
                            connectedRow(peer)
                        }
                    }
                }

                Section("Not connected") {
                    if newPeers.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text(nearbyService.errorMessage == nil
                                 ? "No nearby users"
                                 : "Nearby unavailable")
                                .font(.headline)
                            Text(nearbyService.errorMessage
                                 ?? "Keep this screen open while looking for people nearby.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        ForEach(newPeers) { peer in
                            unconnectedRow(peer)
                        }
                    }
                }
            }
            .navigationTitle("Nearby")
            .alert(
                "Connection request",
                isPresented: Binding(
                    get: { nearbyService.incomingRequest != nil },
                    set: { if !$0 { appState.respondToNearbyRequest(accept: false) } }
                ),
                presenting: nearbyService.incomingRequest
            ) { _ in
                Button("Decline", role: .cancel) {
                    appState.respondToNearbyRequest(accept: false)
                }
                Button("Accept") {
                    appState.respondToNearbyRequest(accept: true)
                }
            } message: { request in
                Text("@\(request.username) would like to connect with you.")
            }
        }
    }

    @ViewBuilder
    private func connectedRow(_ peer: NearbyPeer) -> some View {
        HStack {
            if let profile = appState.profiles[peer.profileId],
               let currentProfile = appState.currentProfile {
                NavigationLink {
                    ProfileView(profile: profile, currentProfile: currentProfile,
                                appState: appState)
                } label: {
                    HStack(spacing: 10) {
                        PeerAvatar(name: profile.name, size: 38,
                                   imageData: appState.profilePhoto(for: profile.id))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(profile.name).font(.headline)
                            Text("@\(profile.username)").foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    PeerAvatar(name: peer.username, size: 38)
                    Text("@\(peer.username)")
                }
            }
            Spacer()
            if peer.status == .requesting || peer.status == .authenticating {
                ProgressView()
            } else {
                Button("Sync") { appState.requestNearbyConnection(to: peer) }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func unconnectedRow(_ peer: NearbyPeer) -> some View {
        HStack {
            PeerAvatar(name: peer.username, size: 38)
            Text("@\(peer.username)")
            Spacer()
            switch peer.status {
            case .available, .failed:
                Button("Connect") { appState.requestNearbyConnection(to: peer) }
                    .buttonStyle(.borderedProminent)
            case .requesting:
                Text("Requesting…").foregroundStyle(.secondary)
            case .authenticating:
                ProgressView()
            case .connected:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
    }
}
