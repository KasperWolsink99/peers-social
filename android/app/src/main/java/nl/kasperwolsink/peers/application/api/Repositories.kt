package nl.kasperwolsink.peers.application.api

import nl.kasperwolsink.peers.application.domain.Profile
import nl.kasperwolsink.peers.application.domain.ProfilePhoto

interface ProfileRepository {
    fun loadCurrent(): Profile?
    fun saveCurrent(profile: Profile)
}

interface ProfilePhotoRepository {
    fun save(photo: ProfilePhoto, image: ByteArray)
    fun loadImage(profileId: String): ByteArray?
}

class ApplicationRepositories(
    val profiles: ProfileRepository,
    val photos: ProfilePhotoRepository,
    private val closeStorage: () -> Unit,
) : AutoCloseable {
    override fun close() = closeStorage()
}
