import Combine
import Foundation

enum ProfileState {
    case loading
    case needsProfile(errorMessage: String? = nil)
    case ready(Profile)
    case failed(String)
}

@MainActor
final class AppState: ObservableObject {
    @Published private(set) var profileState: ProfileState = .loading
    @Published private(set) var posts: [Post] = []
    @Published private(set) var postImages: [UUID: Data] = [:]
    @Published private(set) var postErrorMessage: String?

    private var profileRepository: ProfileRepositoryProtocol?
    private var postRepository: PostRepositoryProtocol?

    init() {
        bootstrapDatabase()
    }

    func saveProfile(username: String, name: String, bio: String) {
        guard let profileRepository else {
            profileState = .failed("The database is unavailable.")
            return
        }

        let profile = Profile(
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            bio: bio.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        do {
            try profileRepository.save(profile)
            profileState = .ready(profile)
            loadPosts()
        } catch {
            profileState = .needsProfile(errorMessage: error.localizedDescription)
        }
    }

    func retryLoading() {
        if profileRepository == nil {
            bootstrapDatabase()
        } else {
            loadProfile()
        }
    }

    @discardableResult
    func savePost(description: String, imageData: Data, posterId: UUID) -> Bool {
        guard let postRepository else {
            postErrorMessage = "The database is unavailable."
            return false
        }

        let post = Post(
            posterId: posterId,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            imageId: UUID()
        )

        do {
            try postRepository.saveImage(imageData, id: post.imageId)
            try postRepository.save(post)
            postImages[post.imageId] = imageData
            posts.insert(post, at: 0)
            postErrorMessage = nil
            return true
        } catch {
            postErrorMessage = error.localizedDescription
            return false
        }
    }

    func reloadPosts() {
        loadPosts()
    }

    func clearPostError() {
        postErrorMessage = nil
    }

    private func bootstrapDatabase() {
        do {
            let databaseManager = try DatabaseManager()
            profileRepository = ProfileRepository(database: databaseManager.connection)
            postRepository = PostRepository(database: databaseManager.connection)
            loadProfile()
        } catch {
            profileRepository = nil
            postRepository = nil
            profileState = .failed(error.localizedDescription)
        }
    }

    private func loadProfile() {
        guard let profileRepository else {
            profileState = .failed("The database is unavailable.")
            return
        }

        profileState = .loading

        do {
            if let profile = try profileRepository.loadProfile() {
                profileState = .ready(profile)
                loadPosts()
            } else {
                profileState = .needsProfile()
            }
        } catch {
            profileState = .failed(error.localizedDescription)
        }
    }

    private func loadPosts() {
        guard let postRepository else {
            postErrorMessage = "The database is unavailable."
            return
        }

        do {
            let loadedPosts = try postRepository.loadPosts()
            var loadedImages: [UUID: Data] = [:]

            for post in loadedPosts {
                if let data = try postRepository.loadImage(id: post.imageId) {
                    loadedImages[post.imageId] = data
                }
            }

            posts = loadedPosts
            postImages = loadedImages
            postErrorMessage = nil
        } catch {
            postErrorMessage = error.localizedDescription
        }
    }
}
