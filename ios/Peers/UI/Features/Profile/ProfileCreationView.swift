import PhotosUI
import SwiftUI
import UIKit

struct ProfileCreationView: View {
    let errorMessage: String?
    let onSave: (_ username: String, _ name: String, _ bio: String,
                 _ imageData: Data?, _ visibility: PostVisibility) -> Void

    @State private var username = ""
    @State private var name = ""
    @State private var bio = ""
    @State private var visibility: PostVisibility = .newProfileDefault
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var imageErrorMessage: String?
    @State private var pendingCrop: PendingCrop?
    @State private var isLoadingPhoto = false

    private var canSave: Bool {
        TextLimit.username.accepts(username) && TextLimit.name.accepts(name) && TextLimit.bio.accepts(bio)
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

                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            VStack(spacing: 8) {
                                PeerAvatar(name: name.isEmpty ? "You" : name, size: 96,
                                           imageData: imageData)
                                Text(imageData == nil ? "Add profile photo" : "Change profile photo")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .disabled(selectedPhoto != nil || isLoadingPhoto)
                        .onChange(of: selectedPhoto) { item in
                            guard let item else { return }
                            isLoadingPhoto = true
                            Task { @MainActor in
                                do {
                                    let data = try await item.selectedImageData()
                                    let preview = try await Task.detached(priority: .userInitiated) {
                                        try ImagePolicy.preview(data)
                                    }.value
                                    pendingCrop = PendingCrop(data: data, preview: preview)
                                    imageErrorMessage = nil
                                } catch {
                                    imageErrorMessage = error.localizedDescription
                                }
                                selectedPhoto = nil
                                isLoadingPhoto = false
                            }
                        }

                        if isLoadingPhoto {
                            ProgressView("Preparing photo…")
                                .frame(maxWidth: .infinity)
                        }

                        VStack(spacing: 18) {
                            PeersField(title: "Username", icon: "at") {
                                TextField("yourhandle", text: $username)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .textCounter(username, .username)
                            }
                            PeersField(title: "Name", icon: "person.fill") {
                                TextField("Your name", text: $name)
                                    .textCounter(name, .name)
                            }
                            PeersField(title: "Bio", icon: "text.alignleft") {
                                TextField("A little about you", text: $bio, axis: .vertical)
                                    .lineLimit(3...5)
                                    .textCounter(bio, .bio)
                            }
                            PeersField(title: "Who can see your posts", icon: "person.3.fill") {
                                Picker("Post visibility", selection: $visibility) {
                                    ForEach(PostVisibility.allCases) { option in
                                        Text(option.title).tag(option)
                                    }
                                }
                            }
                        }

                        if let errorMessage = imageErrorMessage ?? errorMessage {
                            Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                        }

                        Button("Create my profile") {
                            onSave(username, name, bio, imageData, visibility)
                        }
                        .buttonStyle(PeersPrimaryButtonStyle())
                        .disabled(!canSave || selectedPhoto != nil || isLoadingPhoto || pendingCrop != nil)
                        .opacity(canSave ? 1 : 0.45)
                    }
                    .padding(24)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(PeersTheme.accent)
        .fullScreenCover(item: $pendingCrop) { pending in
            CropEditorView(data: pending.data, preview: pending.preview, frame: .profile,
                           title: "Crop profile photo",
                           onCancel: { pendingCrop = nil },
                           onPrepared: { prepared in
                               pendingCrop = nil
                               imageData = prepared
                               imageErrorMessage = nil
                           })
        }
    }
}
