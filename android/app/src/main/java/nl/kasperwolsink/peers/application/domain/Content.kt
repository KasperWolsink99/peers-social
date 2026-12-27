package nl.kasperwolsink.peers.application.domain

import java.util.UUID
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer

class PostImage(val hash: ByteArray) {
    val fileName: String get() = hash.joinToString("") { "%02x".format(it) }
    fun matches(data: ByteArray) = hash.contentEquals(sha256(data))
    override fun equals(other: Any?) = other is PostImage && hash.contentEquals(other.hash)
    override fun hashCode() = hash.contentHashCode()
}

const val MAX_POST_IMAGES = 5
private const val POST_FORMAT_VERSION = 4

data class Post(
    val id: UUID, val posterId: String, val description: String,
    val postVisibility: PostVisibility, val images: List<PostImage>,
    val createdAt: Long, val formatVersion: Int = POST_FORMAT_VERSION,
    val signature: ByteArray,
)

data class Comment(
    val id: UUID, val postId: UUID, val authorId: String, val body: String,
    val createdAt: Long, val formatVersion: Int = 2, val signature: ByteArray,
)

data class Like(
    val postId: UUID, val profileId: String, val isLiked: Boolean, val sequence: Long,
    val formatVersion: Int = 2, val signature: ByteArray, val commentId: UUID? = null,
)

enum class DeletedEntityKind(val value: String) { POST("post"), COMMENT("comment") }

data class DeletionTombstone(
    val entityKind: DeletedEntityKind, val entityId: UUID, val authorId: String,
    val deletedAt: Long, val sequence: Long = 1, val formatVersion: Int = 3,
    val signature: ByteArray,
)

private fun Post.payload(): ByteArray {
    val encoder = CanonicalEncoder("peers:post:v$formatVersion")
        .uuid(id).string(posterId).string(description)
        .integer(postVisibility.value.toLong()).integer(images.size.toLong())
    images.forEach { encoder.bytes(it.hash) }
    return encoder.timestamp(createdAt).finish()
}
private fun Comment.payload() = CanonicalEncoder("peers:comment:v$formatVersion")
    .uuid(id).uuid(postId).string(authorId).string(body).timestamp(createdAt).finish()
private fun Like.payload() = if (commentId != null) {
    CanonicalEncoder("peers:comment-like:v$formatVersion").uuid(postId).uuid(commentId)
        .string(profileId).boolean(isLiked).integer(sequence).finish()
} else CanonicalEncoder("peers:like:v$formatVersion")
    .uuid(postId).string(profileId).boolean(isLiked).integer(sequence).finish()
private fun DeletionTombstone.payload() = CanonicalEncoder("peers:deletion:v$formatVersion")
    .string(entityKind.value).uuid(entityId).string(authorId).integer(sequence)
    .timestamp(deletedAt).finish()

fun SigningIdentity.post(description: String, images: List<ByteArray>, postVisibility: PostVisibility, createdAt: Long): Post {
    require(images.size in 1..MAX_POST_IMAGES) { "Choose between one and five pictures." }
    val unsigned = Post(UUID.randomUUID(), profileId, description, postVisibility,
        images.map { PostImage(sha256(it)) }, createdAt, signature = byteArrayOf())
    return unsigned.copy(signature = sign(unsigned.payload()))
}
fun SigningIdentity.comment(postId: UUID, body: String, createdAt: Long): Comment {
    val unsigned = Comment(UUID.randomUUID(), postId, profileId, body, createdAt, signature = byteArrayOf())
    return unsigned.copy(signature = sign(unsigned.payload()))
}
fun SigningIdentity.like(postId: UUID, isLiked: Boolean, sequence: Long, commentId: UUID? = null): Like {
    val unsigned = Like(postId, profileId, isLiked, sequence, signature = byteArrayOf(), commentId = commentId)
    return unsigned.copy(signature = sign(unsigned.payload()))
}
fun SigningIdentity.deletion(post: Post, deletedAt: Long): DeletionTombstone {
    require(post.posterId == profileId) { "Only the author can delete this post." }
    return deletion(DeletedEntityKind.POST, post.id, deletedAt)
}
fun SigningIdentity.deletion(comment: Comment, deletedAt: Long): DeletionTombstone {
    require(comment.authorId == profileId) { "Only the author can delete this comment." }
    return deletion(DeletedEntityKind.COMMENT, comment.id, deletedAt)
}
private fun SigningIdentity.deletion(kind: DeletedEntityKind, id: UUID, time: Long): DeletionTombstone {
    val unsigned = DeletionTombstone(kind, id, profileId, time, signature = byteArrayOf())
    return unsigned.copy(signature = sign(unsigned.payload()))
}

internal fun verifyEntity(author: Profile, signature: ByteArray, payload: () -> ByteArray): Boolean = try {
    if (!verifyProfile(author) || signature.size != 64) false else {
        val bytes = payload()
        Ed25519Signer().run {
            init(false, Ed25519PublicKeyParameters(author.publicKey, 0))
            update(bytes, 0, bytes.size)
            verifySignature(signature)
        }
    }
} catch (_: Exception) { false }

fun verifyPost(post: Post, author: Profile, images: Map<PostImage, ByteArray>? = null): Boolean =
    TextLimit.DESCRIPTION.acceptsSigned(post.description) && post.images.size in 1..MAX_POST_IMAGES &&
        post.images.all { it.hash.size == 32 } && post.formatVersion == POST_FORMAT_VERSION && post.posterId == author.id &&
        (images == null || post.images.all { image -> images[image]?.let(image::matches) == true }) &&
        verifyEntity(author, post.signature) { post.payload() }
fun verifyComment(comment: Comment, author: Profile): Boolean =
    TextLimit.COMMENT.acceptsSigned(comment.body) && comment.formatVersion == 2 && comment.authorId == author.id &&
        verifyEntity(author, comment.signature) { comment.payload() }
fun verifyLike(like: Like, author: Profile): Boolean =
    like.formatVersion == 2 && like.profileId == author.id &&
        verifyEntity(author, like.signature) { like.payload() }
fun verifyDeletion(deletion: DeletionTombstone, author: Profile): Boolean =
    deletion.formatVersion == 3 && deletion.authorId == author.id &&
        deletion.sequence > 0 && deletion.deletedAt > -1_000_000_000_000_000L &&
        deletion.deletedAt < 1_000_000_000_000_000L &&
        verifyEntity(author, deletion.signature) { deletion.payload() }
