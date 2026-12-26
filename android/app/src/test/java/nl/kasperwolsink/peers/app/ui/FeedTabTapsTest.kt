package nl.kasperwolsink.peers.app.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FeedTabTapsTest {
    private val taps = FeedTabTaps()

    @Test fun quickPairScrollsOnce() {
        assertFalse(taps.record(true, 0))
        assertTrue(taps.record(true, 350))
        assertFalse(taps.record(true, 450))
    }

    @Test fun lateTapStartsAnotherPair() {
        assertFalse(taps.record(true, 0))
        assertFalse(taps.record(true, 351))
        assertTrue(taps.record(true, 500))
    }

    @Test fun anotherTabInterruptsPair() {
        assertFalse(taps.record(true, 0))
        assertFalse(taps.record(false, 100))
        assertFalse(taps.record(true, 200))
        assertTrue(taps.record(true, 300))
    }
}
