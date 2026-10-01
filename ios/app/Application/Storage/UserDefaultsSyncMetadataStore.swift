import Foundation

final class UserDefaultsSyncMetadataStore: SyncMetadataStore {
    private let defaults: UserDefaults
    private let prefix = "nearby.lastSuccessfulSync."

    init(defaults: UserDefaults) { self.defaults = defaults }

    func lastSyncDate(for profileId: ProfileID) -> Date? {
        defaults.object(forKey: prefix + profileId) as? Date
    }

    func setLastSyncDate(_ date: Date, for profileId: ProfileID) {
        defaults.set(date, forKey: prefix + profileId)
    }
}
