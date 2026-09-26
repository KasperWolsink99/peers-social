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
            ZStack {
                PeersBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        Text("Share something that feels worth remembering.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        PhotosPicker(selection: $selectedItem, matching: .images) {
                            if let imageData, let image = UIImage(data: imageData) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity, maxHeight: 380)
                                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                            } else {
                                VStack(spacing: 14) {
                                    Image(systemName: "photo.badge.plus")
                                        .font(.system(size: 36, weight: .medium))
                                        .foregroundStyle(PeersTheme.accent)
                                    Text("Choose a photo").font(.headline)
                                    Text("Tap to browse your photo library")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, minHeight: 220)
                                .background(PeersTheme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                                        .stroke(PeersTheme.accent.opacity(0.22), style: StrokeStyle(lineWidth: 1.5, dash: [7]))
                                )
                            }
                        }

                        if isLoadingImage {
                            ProgressView("Preparing photo…")
                                .frame(maxWidth: .infinity)
                        }

                        PeersField(title: "Caption", icon: "text.quote") {
                            TextField("What's happening?", text: $description, axis: .vertical)
                                .lineLimit(3...8)
                        }

                        if let message = imageErrorMessage ?? errorMessage {
                            Label(message, systemImage: "exclamationmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                    .padding(20)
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
                    Button {
                        guard let imageData else { return }
                        if onSave(description, imageData) {
                            dismiss()
                        }
                    } label: {
                        Text("Share").fontWeight(.bold)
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
        .tint(PeersTheme.accent)
    }
}

private enum CreatePostError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "The selected photo could not be loaded."
    }
}
