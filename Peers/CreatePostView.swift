import PhotosUI
import SwiftUI
import UIKit

struct CreatePostView: View {
    let errorMessage: String?
    let onSave: (_ description: String, _ imageData: Data) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var description = ""
    @State private var selectedItem: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var isLoadingImage = false
    @State private var imageErrorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Photo") {
                    PhotosPicker(selection: $selectedItem, matching: .images) {
                        if let imageData, let image = UIImage(data: imageData) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 320)
                        } else {
                            Label("Choose a Photo", systemImage: "photo.badge.plus")
                                .frame(maxWidth: .infinity, minHeight: 120)
                        }
                    }

                    if isLoadingImage {
                        ProgressView("Loading photo…")
                    }
                }

                Section("Caption") {
                    TextField("Write a caption…", text: $description, axis: .vertical)
                        .lineLimit(3...8)
                }

                if let message = imageErrorMessage ?? errorMessage {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New Post")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Share") {
                        guard let imageData else { return }
                        if onSave(description, imageData) {
                            dismiss()
                        }
                    }
                    .disabled(imageData == nil || isLoadingImage)
                }
            }
            .onChange(of: selectedItem) { newItem in
                guard let newItem else {
                    imageData = nil
                    return
                }

                isLoadingImage = true
                imageErrorMessage = nil

                Task {
                    do {
                        guard let data = try await newItem.loadTransferable(type: Data.self),
                              UIImage(data: data) != nil else {
                            throw CreatePostError.invalidImage
                        }
                        imageData = data
                    } catch {
                        imageData = nil
                        imageErrorMessage = error.localizedDescription
                    }
                    isLoadingImage = false
                }
            }
        }
    }
}

private enum CreatePostError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "The selected photo could not be loaded."
    }
}
