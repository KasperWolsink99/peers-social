import PhotosUI
import SwiftUI
import UIKit

func needsPostDiscardConfirmation(caption: String, hasPictures: Bool) -> Bool {
    hasPictures || !caption.isEmpty
}

struct CreatePostView: View {
    @State private var showingDiscardConfirmation = false
    let errorMessage: String?
    let onSave: (_ description: String, _ imageData: [Data]) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var description = ""
    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var images: [SelectedPostImage] = []
    @State private var pendingItems: [PhotosPickerItem] = []
    @State private var activeCrop: PendingCrop?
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
                            if let image = ImagePolicy.storedImage(selected.data) {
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
                            .disabled(isLoadingImage || activeCrop != nil)
                        }

                        if isLoadingImage {
                            ProgressView("Preparing photo…")
                                .frame(maxWidth: .infinity)
                        }

                        PeersField(title: "Caption", icon: "text.quote") {
                            TextField("What's happening?", text: $description, axis: .vertical)
                                .lineLimit(3...8)
                                .textCounter(description, .description)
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
            .interactiveDismissDisabled()
            .alert("Discard post?", isPresented: $showingDiscardConfirmation) {
                Button("Keep editing", role: .cancel) {}
                Button("Discard", role: .destructive) { dismiss() }
            } message: {
                Text("Your changes will be lost.")
            }
            .navigationTitle("New Post")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if needsPostDiscardConfirmation(caption: description, hasPictures: !images.isEmpty || !pendingItems.isEmpty || isLoadingImage || activeCrop != nil) {
                            showingDiscardConfirmation = true
                        } else {
                            dismiss()
                        }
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
                    .disabled(images.isEmpty || isLoadingImage || activeCrop != nil || !pendingItems.isEmpty || !TextLimit.description.accepts(description))
                }
            }
            .onChange(of: selectedItems) { items in
                guard !items.isEmpty else { return }
                selectedItems = []
                guard images.count + items.count <= Post.maximumImages else {
                    imageErrorMessage = PostValidationError.invalidImageCount.localizedDescription
                    return
                }
                imageErrorMessage = nil
                pendingItems = items
                presentNextCrop()
            }
            .fullScreenCover(item: $activeCrop, onDismiss: { presentNextCrop() }) { pending in
                CropEditorView(data: pending.data, preview: pending.preview, frame: .post,
                               title: "Crop picture",
                               onSkip: pendingItems.isEmpty ? nil : { activeCrop = nil },
                               onCancel: {
                                   pendingItems = []
                                   activeCrop = nil
                               },
                               onPrepared: { prepared in
                                   images.append(SelectedPostImage(data: prepared))
                                   activeCrop = nil
                               })
            }
        }
        .tint(PeersTheme.accent)
    }

    private func presentNextCrop() {
        guard activeCrop == nil, !isLoadingImage, !pendingItems.isEmpty else { return }
        isLoadingImage = true
        Task { @MainActor in
            defer { isLoadingImage = false }
            while !pendingItems.isEmpty {
                let item = pendingItems.removeFirst()
                do {
                    let data = try await item.selectedImageData()
                    let preview = try await Task.detached(priority: .userInitiated) {
                        try ImagePolicy.preview(data)
                    }.value
                    activeCrop = PendingCrop(data: data, preview: preview, frame: .post)
                    return
                } catch {
                    imageErrorMessage = "A picture could not be loaded. " + error.localizedDescription
                }
            }
        }
    }
}

private struct SelectedPostImage: Identifiable {
    let id = UUID()
    let data: Data
}
