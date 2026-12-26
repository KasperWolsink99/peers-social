package nl.kasperwolsink.peers.app.ui

import android.app.Application
import android.graphics.Bitmap
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import java.io.ByteArrayOutputStream
import nl.kasperwolsink.peers.application.api.GraphState
import nl.kasperwolsink.peers.application.domain.PostVisibility
import nl.kasperwolsink.peers.application.domain.Profile
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class, sdk = [35])
class ConnectionIntroducersTest {
    @get:Rule val compose = createComposeRule()

    private fun profile(id: String, name: String) = Profile(
        id = id, publicKey = byteArrayOf(), username = id, name = name, bio = "",
        postVisibility = PostVisibility.FRIENDS_OF_FRIENDS, signature = byteArrayOf(),
    )

    private val graph = GraphState(
        profiles = listOf(profile("a", "Alice Adams"), profile("b", "Ben Bell"),
            profile("c", "Cara Cole"), profile("author", "Dan Dale")).associateBy { it.id },
        distances = mapOf("a" to 1, "b" to 1, "c" to 1, "author" to 2),
        introducers = mapOf("a" to setOf("a"), "author" to setOf("a")),
    )

    @Test
    fun directFriendListedAsOwnIntroducerShowsNeitherLabelNorAvatar() {
        compose.setContent { ConnectionIntroducers(graph, "a") }

        compose.onNodeWithText("Connected through", substring = true).assertDoesNotExist()
        compose.onNodeWithText("AA").assertDoesNotExist()
    }

    @Test
    fun indirectConnectionShowsConnectorsPhotoAndName() {
        val photo = ByteArrayOutputStream().use { output ->
            Bitmap.createBitmap(2, 2, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, output)
            output.toByteArray()
        }
        val withPhoto = graph.copy(profilePhotos = mapOf("a" to photo))
        compose.setContent { ConnectionIntroducers(withPhoto, "author") }

        compose.onNodeWithText("Connected through Alice").assertIsDisplayed()
        val description = "Alice Adams's profile"
        compose.waitUntil(timeoutMillis = 5_000) {
            compose.onAllNodesWithContentDescription(description).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithContentDescription(description).assertIsDisplayed()
    }

    @Test
    fun twoConnectorsWithoutPhotosShowBothInitialsInNameOrder() {
        val two = graph.copy(introducers = mapOf("author" to setOf("b", "a")))
        compose.setContent { ConnectionIntroducers(two, "author") }

        compose.onNodeWithText("Connected through Alice and Ben").assertIsDisplayed()
        compose.onNodeWithText("AA").assertIsDisplayed()
        compose.onNodeWithText("BB").assertIsDisplayed()
    }

    @Test
    fun additionalConnectorsAreCountedAfterTwoAvatars() {
        val three = graph.copy(introducers = mapOf("author" to setOf("c", "b", "a")))
        compose.setContent { ConnectionIntroducers(three, "author") }

        compose.onNodeWithText("Connected through Alice, Ben +1").assertIsDisplayed()
        compose.onNodeWithText("AA").assertIsDisplayed()
        compose.onNodeWithText("BB").assertIsDisplayed()
        compose.onNodeWithText("CC").assertDoesNotExist()
    }
}
