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
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000004")!,
                posterId: profiles[0].id,
                description: "Taking the camera out for an evening walk.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000004")!
            ),
            colors: [.systemBlue, .systemIndigo],
            symbolName: "camera.fill"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000005")!,
                posterId: profiles[1].id,
                description: "A new favorite piece of architecture.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000005")!
            ),
            colors: [.systemGray, .systemBlue],
            symbolName: "building.2.fill"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000006")!,
                posterId: profiles[2].id,
                description: "Made with love and a little too much spice.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000006")!
            ),
            colors: [.systemRed, .systemOrange],
            symbolName: "heart.fill"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000007")!,
                posterId: profiles[0].id,
                description: "Golden hour never disappoints.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000007")!
            ),
            colors: [.systemYellow, .systemOrange],
            symbolName: "sun.max.fill"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000008")!,
                posterId: profiles[1].id,
                description: "The best way to explore the neighborhood.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000008")!
            ),
            colors: [.systemMint, .systemGreen],
            symbolName: "bicycle"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000009")!,
                posterId: profiles[2].id,
                description: "Already planning the next small adventure.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000009")!
            ),
            colors: [.systemTeal, .systemBlue],
            symbolName: "map.fill"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000010")!,
                posterId: profiles[0].id,
                description: "A slow afternoon with a good book.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000010")!
            ),
            colors: [.systemPurple, .systemPink],
            symbolName: "book.fill"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000011")!,
                posterId: profiles[1].id,
                description: "Found another place worth remembering.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000011")!
            ),
            colors: [.systemIndigo, .systemPink],
            symbolName: "star.fill"
        ),
        FixturePost(
            post: Post(
                id: UUID(uuidString: "B1000000-0000-0000-0000-000000000012")!,
                posterId: profiles[2].id,
                description: "Cozy evening with the best company.",
                imageId: UUID(uuidString: "C1000000-0000-0000-0000-000000000012")!
            ),
            colors: [.systemPink, .systemRed],
            symbolName: "flame.fill"
        )
    ]

    private static let likes = [
        Like(postId: posts[0].post.id, profileId: profiles[1].id),
        Like(postId: posts[0].post.id, profileId: profiles[2].id),
        Like(postId: posts[1].post.id, profileId: profiles[0].id),
        Like(postId: posts[2].post.id, profileId: profiles[0].id),
        Like(postId: posts[2].post.id, profileId: profiles[1].id),
        Like(postId: posts[3].post.id, profileId: profiles[1].id),
        Like(postId: posts[3].post.id, profileId: profiles[2].id),
        Like(postId: posts[4].post.id, profileId: profiles[0].id),
        Like(postId: posts[5].post.id, profileId: profiles[0].id),
        Like(postId: posts[5].post.id, profileId: profiles[1].id),
        Like(postId: posts[6].post.id, profileId: profiles[2].id),
        Like(postId: posts[7].post.id, profileId: profiles[0].id),
        Like(postId: posts[7].post.id, profileId: profiles[2].id),
        Like(postId: posts[8].post.id, profileId: profiles[0].id),
        Like(postId: posts[8].post.id, profileId: profiles[1].id),
        Like(postId: posts[9].post.id, profileId: profiles[1].id),
        Like(postId: posts[10].post.id, profileId: profiles[0].id),
        Like(postId: posts[10].post.id, profileId: profiles[2].id),
        Like(postId: posts[11].post.id, profileId: profiles[0].id),
        Like(postId: posts[11].post.id, profileId: profiles[1].id)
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
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000005")!,
            postId: posts[3].post.id,
            authorId: profiles[1].id,
            body: "Can't wait to see the photos!",
            createdAt: Date(timeIntervalSince1970: 1_735_991_700)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000006")!,
            postId: posts[4].post.id,
            authorId: profiles[2].id,
            body: "That building is stunning.",
            createdAt: Date(timeIntervalSince1970: 1_736_078_100)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000007")!,
            postId: posts[5].post.id,
            authorId: profiles[0].id,
            body: "The extra spice is the best part!",
            createdAt: Date(timeIntervalSince1970: 1_736_164_500)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000008")!,
            postId: posts[6].post.id,
            authorId: profiles[2].id,
            body: "Such a beautiful shot.",
            createdAt: Date(timeIntervalSince1970: 1_736_250_900)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000009")!,
            postId: posts[7].post.id,
            authorId: profiles[0].id,
            body: "We should ride together next time.",
            createdAt: Date(timeIntervalSince1970: 1_736_337_300)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000010")!,
            postId: posts[8].post.id,
            authorId: profiles[1].id,
            body: "Where are we going first?",
            createdAt: Date(timeIntervalSince1970: 1_736_423_700)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000011")!,
            postId: posts[9].post.id,
            authorId: profiles[2].id,
            body: "That sounds like a perfect afternoon.",
            createdAt: Date(timeIntervalSince1970: 1_736_510_100)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000012")!,
            postId: posts[10].post.id,
            authorId: profiles[0].id,
            body: "Adding this one to my list too.",
            createdAt: Date(timeIntervalSince1970: 1_736_596_500)
        ),
        Comment(
            id: UUID(uuidString: "D1000000-0000-0000-0000-000000000013")!,
            postId: posts[11].post.id,
            authorId: profiles[1].id,
            body: "Cozy nights are the best nights.",
            createdAt: Date(timeIntervalSince1970: 1_736_682_900)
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
