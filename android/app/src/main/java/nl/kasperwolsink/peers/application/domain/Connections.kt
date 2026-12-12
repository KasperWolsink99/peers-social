package nl.kasperwolsink.peers.application.domain

data class ProfileConnection(
    val profileId: String, val connectedProfileId: String, val isConnected: Boolean = true,
    val sequence: Long = 1, val formatVersion: Int = 2, val signature: ByteArray,
)

private fun ProfileConnection.payload() = CanonicalEncoder("peers:connection:v$formatVersion")
    .string(profileId).string(connectedProfileId).boolean(isConnected).integer(sequence).finish()

fun SigningIdentity.connection(to: String, isConnected: Boolean = true, sequence: Long = 1): ProfileConnection {
    val unsigned = ProfileConnection(profileId, to, isConnected, sequence, signature = byteArrayOf())
    return unsigned.copy(signature = sign(unsigned.payload()))
}

fun verifyConnection(connection: ProfileConnection, author: Profile): Boolean =
    connection.formatVersion == 2 && connection.profileId == author.id &&
        verifyEntity(author, connection.signature) { connection.payload() }

private fun proofPayload(challenge: ByteArray, challengerId: String, responderId: String) =
    CanonicalEncoder("peers:nearby-proof:v1").bytes(challenge).string(challengerId).string(responderId).finish()

fun SigningIdentity.nearbyProof(challenge: ByteArray, challengerId: String): ByteArray =
    sign(proofPayload(challenge, challengerId, profileId))

fun verifyNearbyProof(signature: ByteArray, challenge: ByteArray, challengerId: String, responder: Profile): Boolean =
    verifyEntity(responder, signature) { proofPayload(challenge, challengerId, responder.id) }

fun verifyPhoto(photo: ProfilePhoto, author: Profile, image: ByteArray): Boolean =
    photo.formatVersion == 2 && photo.profileId == author.id && photo.imageHash.contentEquals(sha256(image)) &&
        verifyEntity(author, photo.signature) {
            CanonicalEncoder("peers:profile-photo:v${photo.formatVersion}")
                .string(photo.profileId).bytes(photo.imageHash).integer(photo.revision).finish()
        }

object ConnectionGraph {
    data class Reachability(val distances: Map<String, Int>, val introducers: Map<String, Set<String>>)

    fun adjacency(profiles: Map<String, Profile>, connections: List<ProfileConnection>): Map<String, Set<String>> {
        val approvals = connections.filter { it.isConnected && profiles[it.profileId]?.let { author ->
            verifyConnection(it, author)
        } == true }.map { it.profileId to it.connectedProfileId }.toSet()
        val result = mutableMapOf<String, MutableSet<String>>()
        for ((from, to) in approvals) {
            if (to in profiles && (to to from) in approvals) result.getOrPut(from) { mutableSetOf() }.add(to)
        }
        return result.mapValues { it.value.toSet() }
    }

    fun reachability(origin: String, profiles: Map<String, Profile>, connections: List<ProfileConnection>): Reachability {
        val adjacency = adjacency(profiles, connections)
        val friends = adjacency[origin].orEmpty()
        val distances = mutableMapOf(origin to 0)
        val introducers = mutableMapOf<String, MutableSet<String>>()
        for (friend in friends) {
            distances[friend] = 1
            introducers[friend] = mutableSetOf(friend)
            for (other in adjacency[friend].orEmpty()) {
                if (other == origin || other in friends) continue
                distances[other] = 2
                introducers.getOrPut(other) { mutableSetOf() }.add(friend)
            }
        }
        return Reachability(distances.toMap(), introducers.mapValues { it.value.toSet() })
    }
}

object ContentVisibility {
    fun permits(author: Profile, distance: Int?): Boolean = distance != null && distance <= author.postVisibility.value
    fun canView(author: Profile, viewerId: String?, distances: Map<String, Int>): Boolean =
        author.id == viewerId || permits(author, distances[author.id])
}
