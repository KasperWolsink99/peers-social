import PhotosUI
import SwiftUI
import UIKit

struct CreatePostView: View {
    let errorMessage: String?
    let onSave: (_ description: String, _ imageData: [Data]) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var description = ""
    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var images: [SelectedPostImage] = []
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

                        Text("\(images.count) of \(Post.maximumImages) pictures")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        ForEach(images) { selected in
                            if let image = UIImage(data: selected.data) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity, maxHeight: 380)
                                    .clipShape(RoundedRectangle(cornerRadius: 22))
                                    .overlay(alignment: .topTrailing) {
                                        Button { images.removeAll { $0.id == selected.id } } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.title)
                                                .symbolRenderingMode(.palette)
                                                .foregroundStyle(.white, .black.opacity(0.7))
                                                .padding(10)
                                        }
                                        .accessibilityLabel("Remove picture \((images.firstIndex { $0.id == selected.id } ?? 0) + 1)")
                                        .disabled(isLoadingImage)
                                    }
                            }
                        }

                        if images.count < Post.maximumImages {
                            PhotosPicker(selection: $selectedItems,
                                         maxSelectionCount: Post.maximumImages - images.count,
                                         selectionBehavior: .ordered, matching: .images) {
                                Label(images.isEmpty ? "Choose pictures" : "Add pictures", systemImage: "photo.badge.plus")
                                    .frame(maxWidth: .infinity, minHeight: images.isEmpty ? 180 : 60)
                                    .background(PeersTheme.accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 24))
                            }
                            .disabled(isLoadingImage)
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
                        guard !images.isEmpty else { return }
                        if onSave(description, images.map(\.data)) {
                            dismiss()
                        }
                    } label: {
                        Text("Share").fontWeight(.bold)
                    }
                    .disabled(images.isEmpty || isLoadingImage)
                }
            }
            .onChange(of: selectedItems) { items in
                guard !items.isEmpty else { return }
                isLoadingImage = true
                imageErrorMessage = nil

                Task { @MainActor in
                    do {
                        var loaded: [Data] = []
                        for item in items {
                            guard let data = try await item.loadTransferable(type: Data.self),
                                  UIImage(data: data) != nil else {
                                throw CreatePostError.invalidImage
                            }
                            loaded.append(data)
                        }
                        guard images.count + loaded.count <= Post.maximumImages else {
                            throw PostValidationError.invalidImageCount
                        }
                        images.append(contentsOf: loaded.map { SelectedPostImage(data: $0) })
                    } catch {
                        imageErrorMessage = error.localizedDescription
                    }
                    selectedItems = []
                    isLoadingImage = false
                }
            }
        }
        .tint(PeersTheme.accent)
    }
}

private struct SelectedPostImage: Identifiable {
    let id = UUID()
    let data: Data
}

private enum CreatePostError: LocalizedError {
    case invalidImage

    var errorDescription: String? {
        "The selected photo could not be loaded."
    }
}
