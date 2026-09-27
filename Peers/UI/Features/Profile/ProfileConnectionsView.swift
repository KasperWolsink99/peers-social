import SwiftUI

struct ProfileConnectionsView: View {
    let profile: Profile
    let currentProfile: Profile
    @ObservedObject var appState: AppState

    private var availableConnections: [Profile] {
        appState.connections(for: profile.id)
    }

    private var connectedToYou: [Profile] {
        availableConnections.filter {
            $0.id == currentProfile.id || appState.isConnected(to: $0.id)
        }
    }

    private var notConnectedToYou: [Profile] {
        availableConnections.filter {
            $0.id != currentProfile.id && !appState.isConnected(to: $0.id)
        }
    }

    private var unavailableCount: Int {
        max(0, profile.connectionCount - availableConnections.count)
    }

    var body: some View {
        List {
            if !connectedToYou.isEmpty {
                Section("Also connected to you") {
                    ForEach(connectedToYou, id: \.id) { connection in
                        connectionRow(connection)
                    }
                }
            }

            if !notConnectedToYou.isEmpty {
                Section("Not connected to you") {
                    ForEach(notConnectedToYou, id: \.id) { connection in
                        connectionRow(connection)
                    }
                }
            }

            if availableConnections.isEmpty && unavailableCount == 0 {
                VStack(spacing: 12) {
                    Image(systemName: "person.2")
                        .font(.system(size: 36))
                        .foregroundStyle(PeersTheme.accent)
                    Text("No Connections Yet")
                        .font(.headline)
                    Text("@\(profile.username) has no connections yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .listRowBackground(Color.clear)
            } else if unavailableCount > 0 {
                Section {
                    Text("\(unavailableCount) more \(unavailableCount == 1 ? "connection is" : "connections are") not available in your network.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Connections")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func connectionRow(_ connection: Profile) -> some View {
        NavigationLink {
            ProfileView(
                profile: connection,
                currentProfile: currentProfile,
                appState: appState
            )
        } label: {
            HStack(spacing: 12) {
                PeerAvatar(
                    name: connection.name,
                    size: 44,
                    imageData: appState.profilePhoto(for: connection.id)
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(connection.name)
                        .font(.body.weight(.semibold))
                    Text("@\(connection.username)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if connection.id == currentProfile.id {
                    Spacer()
                    Text("You")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
