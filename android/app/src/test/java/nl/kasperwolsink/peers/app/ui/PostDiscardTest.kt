package nl.kasperwolsink.peers.app.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PostDiscardTest {
    @Test fun emptyPostClosesImmediately() {
        assertFalse(needsPostDiscardConfirmation("", false))
    }

    @Test fun captionAloneRequiresConfirmation() {
        assertTrue(needsPostDiscardConfirmation("Hello", false))
    }

    @Test fun picturesRequireConfirmationWithOrWithoutCaption() {
        assertTrue(needsPostDiscardConfirmation("", true))
        assertTrue(needsPostDiscardConfirmation("Hello", true))
    }
}
