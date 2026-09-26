#if DEBUG
import UIKit

enum FixtureLoader {
    private struct FixturePost {
        let post: Post
        let colors: [UIColor]
        let symbolName: String
    }

    static func load(
        profileRepository: ProfileRepositoryProtocol,
        postRepository: PostRepositoryProtocol,
        interactionRepository: InteractionRepositoryProtocol,
        connectionRepository: ConnectionRepositoryProtocol,
        currentProfileId: UUID
    ) throws {
        for profile in profiles {
            try profileRepository.save(profile)
            try connectionRepository.save(ProfileConnection(
                profileId: currentProfileId,
                connectedProfileId: profile.id
            ))
        }

        for fixture in posts {
            try postRepository.saveImage(
                makeImage(colors: fixture.colors, symbolName: fixture.symbolName),
                id: fixture.post.imageId
            )
            try postRepository.save(fixture.post)
        }

        for like in likes {
            try interactionRepository.setLiked(
                true,
                postId: like.postId,
                profileId: like.profileId
            )
        }

        for comment in comments {
            try interactionRepository.addComment(comment)
        }
    }

    private static let profiles = [
        Profile(
            id: UUID(uuidString: "A1000000-0000-0000-0000-000000000001")!,
            username: "maya",
            name: "Maya Chen",
            bio: "Coffee, cameras, and long walks."
        ),
        Profile(
            id: UUID(uuidString: "A1000000-0000-0000-0000-000000000002")!,
            username: "noah",
            name: "Noah Williams",
            bio: "Finding the best corners of the city."
        ),
        Profile(
            id: UUID(uuidString: "A1000000-0000-0000-0000-000000000003")!,
            username: "sofia",
            name: "Sofia Martins",
            bio: "Food, friends, and small adventures."
        )
    ]

    private static let posts = [
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000001")!,
                posterId: profiles[0].id,
                description: "Found a quiet spot for coffee this morning.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000001")!
            ),
            colors: [.systemOrange, .systemPink],
            symbolName: "cup.and.saucer.fill"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000002")!,
                posterId: profiles[1].id,
                description: "The park is looking especially good today.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000002")!
            ),
            colors: [.systemGreen, .systemTeal],
            symbolName: "leaf.fill"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000003")!,
                posterId: profiles[2].id,
                description: "Dinner experiment was a success!",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000003")!
            ),
            colors: [.systemIndigo, .systemPurple],
            symbolName: "fork.knife"
        )
    ]

    private static let likes = [
        Like(postId: posts[0].post.id, profileId: profiles[1].id),
        Like(postId: posts[0].post.id, profileId: profiles[2].id),
        Like(postId: posts[1].post.id, profileId: profiles[0].id),
        Like(postId: posts[2].post.id, profileId: profiles[0].id),
        Like(postId: posts[2].post.id, profileId: profiles[1].id)
    ]

    private static let comments = [
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000001")!,
            postId: posts[0].post.id,
            authorId: profiles[1].id,
            body: "That looks like the perfect morning spot.",
            createdAt: Date(timeIntervalSince1970: 1_735_732_800)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000002")!,
            postId: posts[0].post.id,
            authorId: profiles[2].id,
            body: "Adding this place to my list!",
            createdAt: Date(timeIntervalSince1970: 1_735_733_100)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000003")!,
            postId: posts[1].post.id,
            authorId: profiles[2].id,
            body: "The colors are beautiful today.",
            createdAt: Date(timeIntervalSince1970: 1_735_819_200)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000004")!,
            postId: posts[2].post.id,
            authorId: profiles[0].id,
            body: "Save me a plate next time!",
            createdAt: Date(timeIntervalSince1970: 1_735_905_600)
        )
    ]

    private static func makeImage(colors: [UIColor], symbolName: String) -> Data {
        let size = CGSize(width: 1200, height: 900)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let cgColors = colors.map(\.cgColor) as CFArray
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(
                    gradient,
                    start: .zero,
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            }

            let configuration = UIImage.SymbolConfiguration(pointSize: 210, weight: .medium)
            let symbol = UIImage(systemName: symbolName, withConfiguration: configuration)?
                .withTintColor(.white.withAlphaComponent(0.9), renderingMode: .alwaysOriginal)
            symbol?.draw(at: CGPoint(
                x: (size.width - (symbol?.size.width ?? 0)) / 2,
                y: (size.height - (symbol?.size.height ?? 0)) / 2
            ))
        }

        return image.jpegData(compressionQuality: 0.9) ?? Data()
    }
}
#endif
