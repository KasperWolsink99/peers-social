#if DEBUG
import UIKit

enum FixtureLoader {
    private struct Person {
        let factory: SignedEntityFactory
        let profile: Profile
    }

    private struct PostSeed {
        let author: Int
        let description: String
        let colors: [UIColor]
        let symbol: String
    }

    static func load(
        profileRepository: ProfileRepositoryProtocol,
        postRepository: PostRepositoryProtocol,
        interactionRepository: InteractionRepositoryProtocol,
        connectionRepository: ConnectionRepositoryProtocol,
        profilePhotoRepository: ProfilePhotoRepositoryProtocol,
        currentFactory: SignedEntityFactory
    ) throws {
        let people = try makePeople()

        for person in people {
            try profileRepository.save(person.profile)
            let imageData = makeImage(colors: [.systemPurple, .systemBlue], symbolName: "person.fill")
            try profilePhotoRepository.save(
                try person.factory.profilePhoto(imageData: imageData), imageData: imageData
            )
        }

        for person in people.prefix(3) {
            try connectionRepository.save(currentFactory.connection(to: person.profile.id))
            try connectionRepository.save(person.factory.connection(to: currentFactory.profileId))
        }

        try saveConnection(
            between: people[0],
            and: people[3],
            connectionRepository: connectionRepository
        )
        try saveConnection(
            between: people[1],
            and: people[3],
            connectionRepository: connectionRepository
        )
        try saveConnection(
            between: people[3],
            and: people[4],
            connectionRepository: connectionRepository
        )

        var posts: [Post] = []
        for (index, seed) in postSeeds.enumerated() {
            let imageData = makeImage(colors: seed.colors, symbolName: seed.symbol)
            let post = try people[seed.author].factory.post(
                description: seed.description,
                imageData: [imageData], postVisibility: people[seed.author].profile.postVisibility,
                id: fixtureUUID(prefix: "B1", index: index + 1),
                createdAt: Date(timeIntervalSince1970: 1_735_646_400 + Double(index * 86_400))
            )
            try postRepository.saveImage(imageData, for: post.images[0])
            try postRepository.save(post, receivedAt: Date(), batch: nil)
            posts.append(post)
        }

        for (index, post) in posts.enumerated() {
            let firstAuthor = (postSeeds[index].author + 1) % people.count
            let secondAuthor = (postSeeds[index].author + 2) % people.count
            try interactionRepository.save(try people[firstAuthor].factory.like(
                postId: post.id, isLiked: true, sequence: 1
            ))
            if index.isMultiple(of: 2) {
                try interactionRepository.save(try people[secondAuthor].factory.like(
                    postId: post.id, isLiked: true, sequence: 1
                ))
            }
            let comment = try people[firstAuthor].factory.comment(
                postId: post.id,
                body: comments[index],
                id: fixtureUUID(prefix: "D1", index: index + 1),
                createdAt: Date(timeIntervalSince1970: 1_735_732_800 + Double(index * 86_400))
            )
            try interactionRepository.addComment(comment)
        }
    }

    private static func makePeople() throws -> [Person] {
        let values = [
            ("maya", "Maya Chen", "Coffee, cameras, and long walks.", PostVisibility.friends, 2),
            ("noah", "Noah Williams", "Finding the best corners of the city.", .friends, 2),
            ("sofia", "Sofia Martins", "Food, friends, and small adventures.", .friends, 1),
            ("liam", "Liam Dubois", "A friend of Maya and Noah, two hops away.", .friendsOfFriends, 3),
            ("elena", "Elena Rossi", "In your extended network, three hops away.", .friendsOfFriends, 1)
        ]
        return try values.map { username, name, bio, visibility, connectionCount in
            let factory = SignedEntityFactory(identity: try .fixture(username))
            return Person(factory: factory, profile: try factory.profile(
                username: username, name: name, bio: bio, postVisibility: visibility,
                connectionCount: connectionCount
            ))
        }
    }

    private static func saveConnection(
        between first: Person,
        and second: Person,
        connectionRepository: ConnectionRepositoryProtocol
    ) throws {
        try connectionRepository.save(first.factory.connection(to: second.profile.id))
        try connectionRepository.save(second.factory.connection(to: first.profile.id))
    }

    private static let postSeeds: [PostSeed] = [
        .init(author: 0, description: "Found a quiet spot for coffee this morning.", colors: [.systemOrange, .systemPink], symbol: "cup.and.saucer.fill"),
        .init(author: 1, description: "The park is looking especially good today.", colors: [.systemGreen, .systemTeal], symbol: "leaf.fill"),
        .init(author: 2, description: "Dinner experiment was a success!", colors: [.systemIndigo, .systemPurple], symbol: "fork.knife"),
        .init(author: 0, description: "Taking the camera out for an evening walk.", colors: [.systemBlue, .systemIndigo], symbol: "camera.fill"),
        .init(author: 1, description: "A new favorite piece of architecture.", colors: [.systemGray, .systemBlue], symbol: "building.2.fill"),
        .init(author: 2, description: "Made with love and a little too much spice.", colors: [.systemRed, .systemOrange], symbol: "heart.fill"),
        .init(author: 0, description: "Golden hour never disappoints.", colors: [.systemYellow, .systemOrange], symbol: "sun.max.fill"),
        .init(author: 1, description: "The best way to explore the neighborhood.", colors: [.systemMint, .systemGreen], symbol: "bicycle"),
        .init(author: 2, description: "Already planning the next small adventure.", colors: [.systemTeal, .systemBlue], symbol: "map.fill"),
        .init(author: 0, description: "A slow afternoon with a good book.", colors: [.systemPurple, .systemPink], symbol: "book.fill"),
        .init(author: 1, description: "Found another place worth remembering.", colors: [.systemIndigo, .systemPink], symbol: "star.fill"),
        .init(author: 2, description: "Cozy evening with the best company.", colors: [.systemPink, .systemRed], symbol: "flame.fill"),
        .init(author: 3, description: "Hello from a friend of a friend.", colors: [.systemCyan, .systemBlue], symbol: "person.2.fill"),
        .init(author: 4, description: "A postcard from three hops away.", colors: [.systemPurple, .systemIndigo], symbol: "point.3.connected.trianglepath.dotted")
    ]

    private static let comments = [
        "That looks like the perfect morning spot.", "The colors are beautiful today.",
        "Save me a plate next time!", "Can't wait to see the photos!",
        "That building is stunning.", "The extra spice is the best part!",
        "Such a beautiful shot.", "We should ride together next time.",
        "Where are we going first?", "That sounds like a perfect afternoon.",
        "Adding this one to my list too.", "Cozy nights are the best nights.",
        "Nice to meet someone from Maya's circle!", "What a lovely postcard!"
    ]

    private static func fixtureUUID(prefix: String, index: Int) -> UUID {
        UUID(uuidString: "\(prefix)000000-0000-0000-0000-\(String(format: "%012d", index))")!
    }

    private static func makeImage(colors: [UIColor], symbolName: String) -> Data {
        let size = CGSize(width: 1200, height: 900)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let cgColors = colors.map(\.cgColor) as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: cgColors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero,
                    end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let configuration = UIImage.SymbolConfiguration(pointSize: 210, weight: .medium)
            let symbol = UIImage(systemName: symbolName, withConfiguration: configuration)?
                .withTintColor(.white.withAlphaComponent(0.9), renderingMode: .alwaysOriginal)
            symbol?.draw(at: CGPoint(x: (size.width - (symbol?.size.width ?? 0)) / 2,
                                     y: (size.height - (symbol?.size.height ?? 0)) / 2))
        }
        return image.jpegData(compressionQuality: 0.9) ?? Data()
    }
}
#endif
