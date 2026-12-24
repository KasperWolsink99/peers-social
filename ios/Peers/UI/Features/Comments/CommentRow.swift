import SwiftUI

struct CommentRow: View {
    let comment: Comment
    let profile: Profile?
    let imageData: Data?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            PeerAvatar(name: profile?.name ?? "Peer", size: 36, imageData: imageData)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(profile?.name ?? "Peer")
                        .font(.subheadline.bold())
                    Spacer()
                    RelativeTimestamp(date: comment.createdAt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(comment.body)
                    .font(.subheadline)
            }
        }
        .padding(.vertical, 4)
    }
}
