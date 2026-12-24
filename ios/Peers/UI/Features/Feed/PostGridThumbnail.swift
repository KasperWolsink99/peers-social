import SwiftUI
import UIKit

struct PostGridThumbnail: View {
    let picture: PostImage
    let appState: AppState
    let description: String

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.12))
            .aspectRatio(ImagePolicy.Frame.post.aspectRatio, contentMode: .fit)
            .overlay {
                LazyPostPicture(picture: picture, appState: appState)
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityLabel(description.isEmpty ? "Post" : description)
    }
}

// SwiftUI can retain state for off-screen lazy cells. Drop the decoded image
// on disappearance and leave only the bounded, shared encoded-data cache.
struct LazyPostPicture: View {
    let picture: PostImage
    @ObservedObject var appState: AppState
    @State private var decoded: UIImage?

    var body: some View {
        ZStack {
            if let decoded {
                Image(uiImage: decoded).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
            }
        }
        .id(picture.hash)
        .task(id: appState.mediaRevision) {
            guard decoded == nil, let data = await appState.image(picture), !Task.isCancelled else { return }
            decoded = ImagePolicy.storedImage(data)
        }
        .onDisappear { decoded = nil }
    }
}
