import PhotosUI
import SwiftUI
import UIKit

struct EditProfileView: View {
    let profile: Profile
    let currentImageData: Data?
    let errorMessage: String?
    let onSave: (_ bio: String, _ newImageData: Data?) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var bio: String
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var newImageData: Data?
    @State private var imageErrorMessage: String?
    @State private var pendingCrop: PendingCrop?
    @State private var isLoadingPhoto = false

    init(profile: Profile, currentImageData: Data?, errorMessage: String?,
         onSave: @escaping (_ bio: String, _ newImageData: Data?) -> Bool) {
        self.profile = profile
        self.currentImageData = currentImageData
        self.errorMessage = errorMessage
        self.onSave = onSave
        _bio = State(initialValue: profile.bio)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        VStack(spacing: 10) {
                            PeerAvatar(name: profile.name, size: 104,
                                       imageData: newImageData ?? currentImageData)
                            Text("Change photo")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .disabled(selectedPhoto != nil || isLoadingPhoto)
                    if isLoadingPhoto {
                        ProgressView("Preparing photo…")
                    }
                }

                Section("Bio") {
                    TextField("A little about you", text: $bio, axis: .vertical)
                        .lineLimit(3...6)
                        .textCounter(bio, .bio)
                }

                if let message = imageErrorMessage ?? errorMessage {
                    Section {
                        Label(message, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if onSave(bio, newImageData) { dismiss() }
                    }
                    .fontWeight(.semibold)
                    .disabled(selectedPhoto != nil || isLoadingPhoto || pendingCrop != nil || !TextLimit.bio.accepts(bio))
                }
            }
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
        }
        .tint(PeersTheme.accent)
        .fullScreenCover(item: $pendingCrop) { pending in
            CropEditorView(data: pending.data, preview: pending.preview, frame: .profile,
                           title: "Crop profile photo",
                           onCancel: { pendingCrop = nil },
                           onPrepared: { prepared in
                               pendingCrop = nil
                               newImageData = prepared
                               imageErrorMessage = nil
                           })
        }
    }
}
