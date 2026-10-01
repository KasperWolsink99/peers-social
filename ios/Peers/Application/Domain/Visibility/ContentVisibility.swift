import Foundation

enum ContentVisibility {
    static func canViewPosts(from author: Profile, viewerId: ProfileID?,
                             distances: [ProfileID: Int]) -> Bool {
        author.id == viewerId || permits(author: author, distance: distances[author.id])
    }

    static func permits(author: Profile, distance: Int?) -> Bool {
        distance.map { $0 <= author.postVisibility.rawValue } == true
    }
}
