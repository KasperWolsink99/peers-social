package nl.kasperwolsink.peers.application.domain

enum class PostVisibility(val value: Int) {
    FRIENDS(1), FRIENDS_OF_FRIENDS(2);
    companion object {
        val NEW_PROFILE_DEFAULT = FRIENDS_OF_FRIENDS

        fun fromValue(value: Int) = entries.single { it.value == value }
    }
}

data class Profile(
    val id: String,
    val publicKey: ByteArray,
    val username: String,
    val name: String,
    val bio: String,
    val postVisibility: PostVisibility,
    val connectionCount: Int = 0,
    val revision: Long = 1,
    val formatVersion: Int = 2,
    val signature: ByteArray,
)

data class ProfilePhoto(
    val profileId: String,
    val imageHash: ByteArray,
    val revision: Long = 1,
    val formatVersion: Int = 2,
    val signature: ByteArray,
)
