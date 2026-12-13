package nl.kasperwolsink.peers.application.domain

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer

interface PrivateKeyStore {
    fun load(): ByteArray?
    fun save(seed: ByteArray)
}

class IdentityService(private val keyStore: PrivateKeyStore) {
    fun load(): SigningIdentity? = keyStore.load()?.let(::SigningIdentity)
    fun loadOrCreate(): SigningIdentity = load() ?: run {
        val seed = ByteArray(32).also { SecureRandom().nextBytes(it) }
        keyStore.save(seed)
        SigningIdentity(seed)
    }
}

class SigningIdentity(seed: ByteArray) {
    private val key = Ed25519PrivateKeyParameters(seed.also { require(it.size == 32) }, 0)
    val publicKey: ByteArray get() = key.generatePublicKey().encoded
    val profileId: String get() = sha256(publicKey).joinToString("") { "%02x".format(it) }

    fun sign(payload: ByteArray): ByteArray = Ed25519Signer().run {
        init(true, key)
        update(payload, 0, payload.size)
        generateSignature()
    }

    fun profile(username: String, name: String, bio: String, visibility: PostVisibility,
                connectionCount: Int = 0, revision: Long = 1): Profile {
        val unsigned = Profile(profileId, publicKey, username, name, bio, visibility,
            connectionCount = connectionCount, revision = revision, signature = byteArrayOf())
        return unsigned.copy(signature = sign(profilePayload(unsigned)))
    }

    fun photo(image: ByteArray, revision: Long = 1): ProfilePhoto {
        val hash = sha256(image)
        val payload = CanonicalEncoder("peers:profile-photo:v2")
            .bytes(profileId.toByteArray(Charsets.UTF_8)).bytes(hash).integer(revision).finish()
        return ProfilePhoto(profileId, hash, revision = revision, signature = sign(payload))
    }
}

fun sha256(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)

fun verifyProfile(profile: Profile): Boolean = try {
    verifyProfilePayload(profile)
} catch (_: Exception) { false }

private fun verifyProfilePayload(profile: Profile): Boolean {
    if (!TextLimit.USERNAME.acceptsSigned(profile.username) || !TextLimit.NAME.acceptsSigned(profile.name) ||
        !TextLimit.BIO.acceptsSigned(profile.bio)) return false
    if (profile.formatVersion != 2 || profile.publicKey.size != 32 || profile.signature.size != 64) return false
    if (profile.id != sha256(profile.publicKey).joinToString("") { "%02x".format(it) }) return false
    val payload = profilePayload(profile)
    return Ed25519Signer().run {
        init(false, Ed25519PublicKeyParameters(profile.publicKey, 0))
        update(payload, 0, payload.size)
        verifySignature(profile.signature)
    }
}

private fun profilePayload(profile: Profile): ByteArray = with(profile) {
    CanonicalEncoder("peers:profile:v$formatVersion")
        .bytes(id.toByteArray(Charsets.UTF_8)).bytes(publicKey)
        .bytes(username.toByteArray(Charsets.UTF_8)).bytes(name.toByteArray(Charsets.UTF_8))
        .bytes(bio.toByteArray(Charsets.UTF_8)).integer(postVisibility.value.toLong())
        .integer(connectionCount.toLong()).integer(revision).finish()
}

// Matches Swift SignedEntityPayload: length-prefixed UTF-8/bytes and big-endian uint64.
internal class CanonicalEncoder(domain: String) {
    private val buffer = ByteArrayOutputStream()
    private val output = DataOutputStream(buffer)
    init { bytes(domain.toByteArray(Charsets.UTF_8)) }
    fun bytes(value: ByteArray) = apply { output.writeLong(value.size.toLong()); output.write(value) }
    fun integer(value: Long) = apply { require(value >= 0); output.writeLong(value) }
    fun timestamp(value: Long) = apply { output.writeLong(value) }
    fun string(value: String) = bytes(value.toByteArray(Charsets.UTF_8))
    fun uuid(value: java.util.UUID) = bytes(java.nio.ByteBuffer.allocate(16)
        .putLong(value.mostSignificantBits).putLong(value.leastSignificantBits).array())
    fun boolean(value: Boolean) = bytes(byteArrayOf(if (value) 1 else 0))
    fun finish(): ByteArray = buffer.toByteArray()
}
