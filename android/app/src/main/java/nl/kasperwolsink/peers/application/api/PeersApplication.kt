package nl.kasperwolsink.peers.application.api

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import nl.kasperwolsink.peers.application.domain.IdentityService
import nl.kasperwolsink.peers.application.domain.PostVisibility
import nl.kasperwolsink.peers.application.domain.Profile
import nl.kasperwolsink.peers.application.domain.verifyProfile

sealed interface ProfileState {
    data object Loading : ProfileState
    data class NeedsProfile(val error: String? = null) : ProfileState
    data class Ready(val profile: Profile) : ProfileState
    data class Failed(val error: String) : ProfileState
}

class ProfileAlreadyExists : IllegalStateException("This instance already has a profile.")

/** Application actions are serialized; adapters observe immutable state through StateFlow. */
class PeersApplication(
    private val identityService: IdentityService,
    private val makeRepositories: () -> ApplicationRepositories,
) : AutoCloseable {
    private val mutableState = MutableStateFlow<ProfileState>(ProfileState.Loading)
    val profileState: StateFlow<ProfileState> = mutableState.asStateFlow()
    private var repositories: ApplicationRepositories? = null
    val currentProfile: Profile? get() = (profileState.value as? ProfileState.Ready)?.profile

    init { retryStartup() }

    @Synchronized
    fun retryStartup() {
        mutableState.value = ProfileState.Loading
        try {
            repositories?.close()
            repositories = null
            val storage = makeRepositories().also { repositories = it }
            val profile = storage.profiles.loadCurrent()
            if (profile != null) {
                check(verifyProfile(profile)) { "The saved profile has an invalid signature." }
                check(identityService.load()?.profileId == profile.id) { "The profile signing key is unavailable." }
            }
            mutableState.value = profile?.let { ProfileState.Ready(it) } ?: ProfileState.NeedsProfile()
        } catch (error: Exception) {
            mutableState.value = ProfileState.Failed(error.message ?: "Could not load the profile.")
        }
    }

    @Synchronized
    fun createProfile(
        username: String, name: String, bio: String = "",
        postVisibility: PostVisibility = PostVisibility.FRIENDS, image: ByteArray? = null,
    ): Profile {
        if (currentProfile != null) throw ProfileAlreadyExists()
        check(profileState.value is ProfileState.NeedsProfile) { "The application is unavailable." }
        try {
            val storage = checkNotNull(repositories)
            val identity = identityService.loadOrCreate()
            val profile = identity.profile(username.trimProfileWhitespace(), name.trimProfileWhitespace(),
                bio.trimProfileWhitespace(), postVisibility)
            storage.profiles.saveCurrent(profile)
            if (image != null) storage.photos.save(identity.photo(image), image)
            mutableState.value = ProfileState.Ready(profile)
            return profile
        } catch (error: Exception) {
            mutableState.value = ProfileState.NeedsProfile(error.message ?: "Could not create the profile.")
            throw error
        }
    }

    @Synchronized
    override fun close() { repositories?.close(); repositories = null }
}

// Foundation whitespacesAndNewlines includes Unicode separators and NEXT LINE.
private fun String.trimProfileWhitespace() = trim {
    it.isWhitespace() || Character.isSpaceChar(it) || it == '\u0085'
}
