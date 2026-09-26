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

    private var profileRepository: ProfileRepositoryProtocol?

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

    private func bootstrapDatabase() {
        do {
            let databaseManager = try DatabaseManager()
            profileRepository = ProfileRepository(database: databaseManager.connection)
            loadProfile()
        } catch {
            profileRepository = nil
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
            } else {
                profileState = .needsProfile()
            }
        } catch {
            profileState = .failed(error.localizedDescription)
        }
    }
}
