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
                }

                Section("Bio") {
                    TextField("A little about you", text: $bio, axis: .vertical)
                        .lineLimit(3...6)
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
                }
            }
            .onChange(of: selectedPhoto) { item in
                guard let item else { return }
                Task {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self),
                              UIImage(data: data) != nil else {
                            throw EditProfileError.invalidImage
                        }
                        newImageData = data
                        imageErrorMessage = nil
                    } catch {
                        imageErrorMessage = error.localizedDescription
                    }
                    selectedPhoto = nil
                }
            }
        }
        .tint(PeersTheme.accent)
    }
}

private enum EditProfileError: LocalizedError {
    case invalidImage

    var errorDescription: String? { "The selected photo could not be loaded." }
}
