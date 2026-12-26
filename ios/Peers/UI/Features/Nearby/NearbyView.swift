import SwiftUI
import UIKit

struct NearbyView: View {
    @ObservedObject var appState: AppState

    @State private var showDiagnostics = false

    private var report: String {
        let status = RadioService.allCases.map { "\($0.rawValue): \(appState.radioStatus[$0] ?? "Off")" }
        return (status + appState.nearbyEvents).joined(separator: "\n")
    }

    private var connectedPeers: [NearbyPeer] {
        appState.nearbyPeers.filter { appState.isConnected(to: $0.profileId) }
    }

    private var newPeers: [NearbyPeer] {
        appState.nearbyPeers.filter { !appState.isConnected(to: $0.profileId) }
    }

    private var offlineConnections: [Profile] {
        let nearbyIds = Set(connectedPeers.map(\.profileId))
        return appState.connectedProfileIds
            .filter { !nearbyIds.contains($0) }
            .compactMap { appState.profiles[$0] }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(RadioService.allCases, id: \.self) { service in
                    if let status = appState.radioStatus[service], status.hasPrefix("Retrying") {
                        Text("\(service.rawValue.capitalized) · \(status)").foregroundStyle(.secondary)
                    }
                }
                if !connectedPeers.isEmpty || !offlineConnections.isEmpty {
                    Section("Already connected") {
                        ForEach(connectedPeers, id: \.profileId) { peer in
                            connectedRow(peer)
                        }
                        ForEach(offlineConnections, id: \.id) { profile in
                            offlineRow(profile)
                        }
                    }
                }

                Section("Not connected") {
                    let recent = appState.recentPeers.filter { !appState.isConnected(to: $0.profileId) }
                    ForEach(recent) { peer in
                        HStack {
                            Text("@\(peer.username)")
                            Spacer()
                            Text("Recently seen").foregroundStyle(.secondary)
                        }
                    }
                    if newPeers.isEmpty && recent.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text(appState.nearbyErrorMessage == nil
                                 ? (connectedPeers.isEmpty ? "No nearby users" : "No new nearby users")
                                 : "Nearby issue")
                                .font(.headline)
                            Text(appState.nearbyErrorMessage
                                 ?? "Keep this screen open while looking for people nearby.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else {
                        ForEach(newPeers, id: \.profileId) { peer in
                            unconnectedRow(peer)
                        }
                    }
                }
            }
            .navigationTitle("Nearby")
            .onAppear { appState.setNearbyVisible(true) }
            .onDisappear { appState.setNearbyVisible(false) }
            .refreshable { await MainActor.run { appState.refreshNearby() } }
            .toolbar {
                Button { showDiagnostics = true } label: {
                    Label("Nearby diagnostics", systemImage: "waveform.path.ecg")
                }
            }
            .sheet(isPresented: $showDiagnostics) {
                NavigationStack {
                    ScrollView {
                        Text(report).font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                    .navigationTitle("Nearby diagnostics")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showDiagnostics = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Copy logs") { UIPasteboard.general.string = report }
                        }
                    }
                }
            }
            .alert(
                "Connection request",
                isPresented: Binding(
                    get: { appState.incomingNearbyRequest != nil },
                    set: { if !$0 { appState.respondToNearbyRequest(accept: false) } }
                ),
                presenting: appState.incomingNearbyRequest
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

    private func offlineRow(_ profile: Profile) -> some View {
        HStack(spacing: 10) {
            PeerAvatar(name: profile.name, size: 38,
                       imageData: appState.profilePhoto(for: profile.id))
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name).font(.headline)
                Text("@\(profile.username)").foregroundStyle(.secondary)
                if let date = appState.lastSyncDate(for: profile.id) {
                    RelativeTimestamp(date: date, prefix: "Last synced ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(appState.recentPeers.contains { $0.profileId == profile.id } ? "Recently seen" : "Not nearby")
                .font(.caption)
                .foregroundStyle(.secondary)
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
                            if let date = appState.lastSyncDate(for: profile.id) {
                                RelativeTimestamp(date: date, prefix: "Last synced ")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Not synced yet")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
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
            if case let .failed(message) = peer.status {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            switch peer.status {
            case .requesting, .authenticating:
                ProgressView()
                    .accessibilityLabel("Connecting")
            case .syncing:
                ProgressView()
                    .accessibilityLabel("Syncing")
            case .available, .connected, .failed:
                Button("Sync now") { appState.requestNearbyConnection(to: peer) }
                    .buttonStyle(.bordered)
            }
        }
    }

    private func unconnectedRow(_ peer: NearbyPeer) -> some View {
        HStack {
            PeerAvatar(name: peer.username, size: 38)
            Text("@\(peer.username)")
            Spacer()
            if case let .failed(message) = peer.status {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            switch peer.status {
            case .available, .failed:
                Button("Connect") { appState.requestNearbyConnection(to: peer) }
                    .buttonStyle(.borderedProminent)
            case .requesting:
                Text("Requesting…").foregroundStyle(.secondary)
            case .authenticating:
                ProgressView()
            case .syncing:
                Text("Syncing…").foregroundStyle(.secondary)
            case .connected:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        }
    }
}
