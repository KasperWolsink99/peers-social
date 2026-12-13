import Foundation

enum ContentVisibility {
    static func permits(post: Post, distance: Int?) -> Bool {
        distance.map { $0 <= post.postVisibility.rawValue } == true
    }
}
