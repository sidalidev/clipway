package dev.sidali.clipway

import android.content.Intent
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** What an app that starts Clipway's exported share and text activities can make it send. */
class ShareGateTest {
    private val own = { a: String -> a == "dev.sidali.clipway.clips" || a.startsWith("dev.sidali.clipway.") }

    @Test
    fun onlyContentAddressesOfAnotherApp() {
        assertTrue(ShareGate.uriAllowed("content", "com.android.providers.media.documents", own))
        assertTrue(ShareGate.uriAllowed("CONTENT", "media", own))
        assertFalse(ShareGate.uriAllowed("file", "", own))
        assertFalse(ShareGate.uriAllowed("file", null, own))
        assertFalse(ShareGate.uriAllowed(null, "media", own))
        assertFalse(ShareGate.uriAllowed("android.resource", "dev.sidali.clipway", own))
        assertFalse(ShareGate.uriAllowed("content", "dev.sidali.clipway.clips", own))
        assertFalse(ShareGate.uriAllowed("content", "dev.sidali.clipway.androidx-startup", own))
        assertFalse(ShareGate.uriAllowed("content", "media;dev.sidali.clipway.clips", own))
        assertFalse(ShareGate.uriAllowed("content", "", own))
        assertFalse(ShareGate.uriAllowed("content", null, own))
    }

    @Test
    fun theShareSheetSendsAtOnceAnythingElseAsks() {
        val sheet = Intent.FLAG_ACTIVITY_FORWARD_RESULT or Intent.FLAG_ACTIVITY_PREVIOUS_IS_TOP
        assertTrue(ShareGate.fromShareSheet(sheet))
        assertTrue(ShareGate.fromShareSheet(sheet or Intent.FLAG_ACTIVITY_NEW_TASK))
        assertFalse(ShareGate.fromShareSheet(0))
        assertFalse(ShareGate.fromShareSheet(Intent.FLAG_ACTIVITY_NEW_TASK))
        assertFalse(ShareGate.fromShareSheet(Intent.FLAG_ACTIVITY_FORWARD_RESULT))
    }
}
