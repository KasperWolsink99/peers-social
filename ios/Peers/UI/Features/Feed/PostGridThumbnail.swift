import SwiftUI
import UIKit

struct PostGridThumbnail: View {
    let imageData: Data?
    let description: String

    var body: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.12))
            .aspectRatio(ImagePolicy.Frame.post.aspectRatio, contentMode: .fit)
            .overlay {
                if let imageData, let image = UIImage(data: imageData) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityLabel(description.isEmpty ? "Post" : description)
    }
}
