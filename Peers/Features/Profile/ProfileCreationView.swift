import SwiftUI

struct ProfileCreationView: View {
    let errorMessage: String?
    let onSave: (_ username: String, _ name: String, _ bio: String, _ visibility: PostVisibility) -> Void

    @State private var username = ""
    @State private var name = ""
    @State private var bio = ""
    @State private var visibility: PostVisibility = .friends

    private var canSave: Bool {
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                PeersBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        VStack(alignment: .leading, spacing: 10) {
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(PeersTheme.accent)
                                .frame(width: 58, height: 58)
                                .background(PeersTheme.accentSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            Text("Welcome to Peers")
                                .font(.largeTitle.bold())
                            Text("Create a profile so the people around you know who they're sharing with.")
                                .foregroundStyle(.secondary)
                                .lineSpacing(3)
                        }

                        VStack(spacing: 18) {
                            PeersField(title: "Username", icon: "at") {
                                TextField("yourhandle", text: $username)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            PeersField(title: "Name", icon: "person.fill") {
                                TextField("Your name", text: $name)
                            }
                            PeersField(title: "Bio", icon: "text.alignleft") {
                                TextField("A little about you", text: $bio, axis: .vertical)
                                    .lineLimit(3...5)
                            }
                            PeersField(title: "Who can see your posts", icon: "person.3.fill") {
                                Picker("Post visibility", selection: $visibility) {
                                    ForEach(PostVisibility.allCases) { option in
                                        Text(option.title).tag(option)
                                    }
                                }
                            }
                        }

                        if let errorMessage {
                            Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                        }

                        Button("Create my profile") {
                            onSave(username, name, bio, visibility)
                        }
                        .buttonStyle(PeersPrimaryButtonStyle())
                        .disabled(!canSave)
                        .opacity(canSave ? 1 : 0.45)
                    }
                    .padding(24)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(PeersTheme.accent)
    }
}
