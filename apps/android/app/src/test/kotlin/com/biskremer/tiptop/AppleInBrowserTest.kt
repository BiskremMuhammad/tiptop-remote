package com.biskremer.tiptop

import android.content.ActivityNotFoundException
import android.content.pm.verify.domain.DomainVerificationUserState
import com.biskremer.tiptop.account.AppleInBrowser
import com.biskremer.tiptop.account.SignIn
import java.io.File
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** What counts as an answer is decided and tested in Rust. Here: what happens with it. */
class AppleInBrowserTest {
    private fun browser(patience: Long = 60_000) = AppleInBrowser(patience) { address, state -> address.endsWith("state=$state") }
    private val opened = AtomicReference<String>()
    private suspend fun isCancelled(asking: Deferred<String>) = try { asking.await(); false } catch (_: CancellationException) { true }

    @Test fun `only its own answer counts, and it goes on waiting for that`() = runBlocking {
        val apple = browser()
        val asking = async { apple.ask(PAGE, "ours", opened::set) }
        yield()
        assertEquals(PAGE, opened.get())
        assertTrue(apple.isAsking)
        for (other in listOf("", "$BACK?state=theirs", "$BACK?code=1&state=theirs", BACK)) apple.came(other, isNew = true)
        yield()
        assertTrue(apple.isAsking && !asking.isCompleted)
        apple.came("$BACK?code=1&state=ours", isNew = true)
        assertEquals("$BACK?code=1&state=ours", asking.await())
        assertFalse(apple.isAsking)
    }

    @Test fun `a no is an answer too`() = runBlocking {
        val apple = browser()
        val asking = async { apple.ask(PAGE, "ours") {} }
        yield()
        apple.came("$BACK?state=ours", isNew = true)
        assertEquals("$BACK?state=ours", asking.await())
    }

    @Test fun `without a sign-in a link does nothing, also one that was used`() = runBlocking {
        val apple = browser()
        apple.came("$BACK?code=1&state=ours", isNew = true)
        assertFalse(apple.isAsking)
        val asking = async { apple.ask(PAGE, "new") {} }
        yield()
        apple.came("$BACK?code=1&state=ours", isNew = true)
        yield()
        assertFalse(asking.isCompleted)
        apple.stop()
        apple.came("$BACK?code=1&state=new", isNew = true)
        assertTrue(isCancelled(asking))
    }

    @Test fun `cancelling, waiting too long and starting again all end it`() = runBlocking {
        supervisorScope {
            val apple = browser()
            val first = async { apple.ask(PAGE, "first") {} }
            yield()
            val second = async { apple.ask(PAGE, "second") {} }
            assertTrue(isCancelled(first))
            assertTrue("The first one's end leaves the second alone", apple.isAsking)
            apple.stop()
            assertTrue(isCancelled(second) && !apple.isAsking)
            val short = browser(patience = 20)
            val late = async { short.ask(PAGE, "late") {} }
            delay(100)
            assertTrue(isCancelled(late) && !short.isAsking)
            assertEquals("That took too long. Try again.", short.problem)
            assertEquals("Who cancels knows why", null, apple.problem)
        }
    }

    @Test fun `a new link that nobody waits for is late, an old one isn't`() = runBlocking {
        val apple = browser()
        apple.came("$BACK?code=1&state=ours", isNew = false)
        assertFalse(apple.isLate)
        apple.came("$BACK?code=1&state=ours", isNew = true)
        assertTrue(apple.isLate && !apple.isAsking)
        val asking = async { apple.ask(PAGE, "new") {} }
        yield()
        assertFalse("A new try forgets it", apple.isLate)
        apple.came("$BACK?code=1&state=ours", isNew = true)
        assertFalse("Somebody waits, for another one", apple.isLate)
        apple.came("$BACK?code=1&state=new", isNew = false)
        assertEquals("$BACK?code=1&state=new", asking.await())
    }

    @Test fun `the page opens again for the same try`() = runBlocking {
        val apple = browser()
        val pages = mutableListOf<String>()
        apple.openAgain(pages::add)
        val asking = async { apple.ask(PAGE, "ours", pages::add) }
        yield()
        apple.openAgain(pages::add)
        assertEquals(listOf(PAGE, PAGE), pages)
        assertFalse(asking.isCompleted)
        apple.came("$BACK?code=1&state=ours", isNew = true)
        assertEquals("$BACK?code=1&state=ours", asking.await())
        apple.openAgain(pages::add)
        assertEquals("Nobody waits any more", 2, pages.size)
    }

    @Test fun `it doesn't open again before it was open, and says when there is no browser`() = runBlocking {
        supervisorScope {
            val unlocked = CompletableDeferred<Unit>()
            val apple = browser().apply { untilUnlocked = { unlocked.await() } }
            val asking = async { apple.ask(PAGE, "ours") {} }
            yield()
            apple.openAgain { error("Behind the lock") }
            unlocked.complete(Unit)
            yield()
            assertTrue(apple.isAsking)
            apple.openAgain { throw AppleInBrowser.NoBrowser("No browser") }
            assertTrue(runCatching { asking.await() }.exceptionOrNull() is AppleInBrowser.NoBrowser)
            assertTrue(!apple.isAsking && apple.problem == "No browser")
            apple.problemSeen()
            assertEquals(null, apple.problem)
        }
    }

    @Test fun `the browser only opens when Android gives the link back to us`() {
        assertTrue(SignIn.getsLinks(true, DomainVerificationUserState.DOMAIN_STATE_VERIFIED))
        assertTrue("Chosen by hand", SignIn.getsLinks(true, DomainVerificationUserState.DOMAIN_STATE_SELECTED))
        assertFalse(SignIn.getsLinks(true, DomainVerificationUserState.DOMAIN_STATE_NONE))
        assertFalse("Turned off in Android's settings", SignIn.getsLinks(false, DomainVerificationUserState.DOMAIN_STATE_VERIFIED))
        assertFalse(SignIn.getsLinks(true, null))
    }

    @Test fun `without the page for links the app's own settings open`() {
        val tried = mutableListOf<String>()
        fun open(vararg missing: String) = SignIn.openFirst(listOf("links", "app")) { tried += it; if (it in missing) throw ActivityNotFoundException() }
        assertTrue(open() && tried == listOf("links"))
        tried.clear()
        assertTrue(open("links") && tried == listOf("links", "app"))
        assertFalse("Not even that one, and no crash", open("links", "app"))
    }

    @Test fun `without a browser, or for another kind of address, nothing waits`() {
        val apple = browser()
        assertThrows(IllegalStateException::class.java) { runBlocking { apple.ask(PAGE, "ours") { error("No browser") } } }
        assertFalse(apple.isAsking)
        assertThrows(IllegalArgumentException::class.java) { runBlocking { apple.ask("intent://x", "ours", opened::set) } }
        assertTrue(!apple.isAsking && opened.get() == null)
    }

    @Test fun `behind the lock the page waits for the owner, but not for ever`() = runBlocking {
        supervisorScope {
            val unlocked = CompletableDeferred<Unit>()
            val apple = browser().apply { untilUnlocked = { unlocked.await() } }
            val asking = async { apple.ask(PAGE, "ours", opened::set) }
            yield()
            assertTrue(apple.isAsking && opened.get() == null)
            unlocked.complete(Unit)
            yield()
            assertEquals(PAGE, opened.get())
            apple.came("$BACK?code=1&state=ours", isNew = true)
            assertEquals("$BACK?code=1&state=ours", asking.await())
            opened.set(null)
            val never = browser(patience = 20).apply { untilUnlocked = { awaitCancellation() } }
            assertTrue(isCancelled(async { never.ask(PAGE, "never", opened::set) }) && !never.isAsking && opened.get() == null)
        }
    }

    @Test fun `stopped behind the lock, the page doesn't open later`() = runBlocking {
        supervisorScope {
            val unlocked = CompletableDeferred<Unit>()
            val apple = browser().apply { untilUnlocked = { unlocked.await() } }
            val asking = async { apple.ask(PAGE, "ours", opened::set) }
            yield()
            apple.stop()
            unlocked.complete(Unit)
            assertTrue(isCancelled(asking) && !apple.isAsking && opened.get() == null)
        }
    }

    /** With a wider path the browser would stay on our server's page. */
    @Test fun `the app takes one address, and only when it was built for it`() {
        val alias = File("src/main/AndroidManifest.xml").readText().substringAfter("<activity-alias").substringBefore("</activity-alias>")
        assertTrue("android:enabled=\"\${appleSignIn}\"" in alias && "android:autoVerify=\"true\"" in alias)
        assertEquals(listOf("<data android:scheme=\"https\" android:host=\"\${serverHost}\" android:path=\"/v1/apple/app\" />"), Regex("<data [^>]*>").findAll(alias).map { it.value }.toList())
    }

    private companion object { const val PAGE = "https://appleid.apple.com/auth/authorize?x=1"; const val BACK = "https://api.example.com/v1/apple/app" }
}
