import Foundation

protocol SyncMetadataStore {
    func lastSyncDate(for profileId: ProfileID) -> Date?
    func setLastSyncDate(_ date: Date, for profileId: ProfileID)
}
