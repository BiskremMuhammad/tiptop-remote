package com.biskremer.tiptop

import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import com.biskremer.tiptop.account.Account
import com.biskremer.tiptop.engine.DenialReason
import com.biskremer.tiptop.engine.EngineException
import com.biskremer.tiptop.engine.PinAnswer
import com.biskremer.tiptop.engine.PinQuestion
import com.biskremer.tiptop.engine.SignReason
import com.biskremer.tiptop.engine.Verdict
import com.biskremer.tiptop.engine.ViewerPrompts
import com.biskremer.tiptop.screen.Computer
import com.biskremer.tiptop.screen.Picked
import com.biskremer.tiptop.screen.RemoteSession
import com.biskremer.tiptop.ui.DeviceLook
import java.lang.reflect.Proxy
import kotlin.coroutines.ContinuationInterceptor
import kotlin.random.Random
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Every opening asks the person, once and always anew, however often and wherever somebody taps. */
class OpeningTest {
    private fun <T> pretend(type: Class<T>, answer: (String, Array<Any?>) -> Any? = { _, _ -> null }): T = type.cast(
        Proxy.newProxyInstance(javaClass.classLoader, arrayOf(type)) { self, method, others ->
            when (method.name) { "equals" -> self === others[0]; "hashCode" -> System.identityHashCode(self); "toString" -> "pretend"; else -> answer(method.name, others ?: emptyArray()) }
        },
    )!!

    /** Asks until `yes`. */
    private inner class Asking : Opener {
        var questions = 0
        var atOnce = 0
        var mostAtOnce = 0
        var yes = CompletableDeferred<Unit>()
        var letGo = 0
        /** What the engine says after the yes, if it doesn't open. */
        var refusal: Exception? = null
        /** What the last one could ask with, also after it was cancelled. */
        var prompts: ViewerPrompts? = null
        /** What a new computer calls itself. Then the codes are compared first. */
        var calls: String? = null
        fun host(id: String, name: String = id) = Opener.Host(id, name, id.toByteArray(), "laptop-slim")
        override var hosts = listOf("a", "b", "gone").map { host(it) }
        /** Which one was asked for, "new" for a pairing. */
        val asked = mutableListOf<String>()
        override val hasPin = true
        override val isPinLocked = false
        override suspend fun isThePin(typed: String) = Verdict.Locked
        override suspend fun forgivePin() {}
        override suspend fun changePin() = error("nobody asks for it here")
        override fun forget(host: Opener.Host) {}
        override fun rename(host: Opener.Host, name: String) { hosts = hosts.map { if (it.id == host.id) host(it.id, name) else it } }
        override suspend fun open(host: Opener.Host, nearby: Nearby?, prompts: ViewerPrompts, listener: Computer.Listener): Computer { this.prompts = prompts; return answer(host.id) { host } }
        override suspend fun pair(nearby: Nearby, prompts: ViewerPrompts, listener: Computer.Listener) : Computer {
            this.prompts = prompts
            calls?.let { if (!prompts.confirmCode(it, "482913")) throw EngineException.CodeRejected() }
            return answer("new") { host(nearby.id, calls ?: nearby.id).also { hosts = hosts + it } }
        }
        private suspend fun answer(what: String, computer: () -> Opener.Host): Computer {
            questions++; atOnce++; asked += what
            mostAtOnce = maxOf(mostAtOnce, atOnce)
            try { yes.await() } finally { atOnce-- }
            refusal?.let { throw it }
            val opened = computer()
            return pretend(Computer::class.java) { name, _ -> if (name == "leave") letGo++; if (name == "getKey") opened.key else null }
        }
    }

    private fun settings(): Settings {
        val empty = pretend(SharedPreferences::class.java) { name, others -> if (name.startsWith("get")) others[1] else null }
        return Settings(object : ContextWrapper(null) {
            override fun getSharedPreferences(name: String?, mode: Int) = empty
            override fun getApplicationContext(): Context = this
        })
    }

    private fun test(patience: Long = 5_000, check: suspend CoroutineScope.(ViewerService, Asking, ViewerService.Device, ViewerService.Device) -> Unit) = runBlocking {
        val asking = Asking()
        val viewer = ViewerService(asking, settings(), this, patience, coroutineContext[ContinuationInterceptor]!!)
        viewer.found(listOf(Nearby("a", "a", "", 1, "laptop-slim"), Nearby("b", "b", "", 2, "laptop-slim")))
        val (a, b) = viewer.devices.filter { it.isReachable }
        check(viewer, asking, a, b)
        coroutineContext.cancelChildren()
    }
    private suspend fun settle() = delay(20)

    @Test fun `nothing closes by itself until the person chooses it`() = assertEquals(0, settings().idleMinutes)

    private val opens = SignReason.Open("a")

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun `the screen hears that it closes while it is still there, whatever ends it`() = test { viewer, asking, a, _ ->
        // A lost connection says so there.
        Dispatchers.setMain(Dispatchers.Unconfined)
        asking.yes.complete(Unit)
        val ways = listOf<(RemoteSession) -> Unit>({ it.leave() }, { it.ended(OpeningProblem.Ended) }, { viewer.closeAll() })
        for ((i, end) in ways.withIndex()) {
            viewer.open(a); settle()
            val session = viewer.session!!
            var heard = 0
            session.closing = { heard++; assertSame(session, viewer.session) }
            end(session); session.leave(); settle()
            assertEquals("way $i", 1, heard); assertNull(viewer.session)
        }
        Dispatchers.resetMain()
        assertEquals("Each time it asked", ways.size, asking.questions)
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun `the weekly report hears how each opening went, and not of a pairing`() = test { viewer, asking, a, _ ->
        Dispatchers.setMain(Dispatchers.Unconfined)
        try {
            val device = ReportDevice()
            device.report.set(true)
            viewer.report = device.report
            suspend fun press(ends: suspend () -> Unit) { viewer.open(a); settle(); ends(); settle(); assertNull(viewer.session); assertNull(viewer.opening) }
            press { viewer.cancel() }
            press { viewer.refused(OpeningProblem.CannotAsk, opens); asking.refusal = EngineException.Cancelled(); asking.yes.complete(Unit) }
            for (error in listOf(EngineException.Denied(DenialReason.UNKNOWN_DEVICE), EngineException.Platform("NoInternet: "), EngineException.Cancelled())) { asking.refusal = error; press {} }
            asking.refusal = null
            press { viewer.session!!.leave() }
            press { viewer.session!!.ended(OpeningProblem.Ended) }
            press { viewer.session!!.run { shown(); shown(); used?.invoke(WeeklyNote.Use.Zoom); ended(OpeningProblem.StoppedAnswering) } }
            press { viewer.session!!.shown(); viewer.closeAll() }
            viewer.found(listOf(Nearby("c", "c", "", 3, "laptop-slim")))
            viewer.open(viewer.devices.first { it.id == "c" }); settle()
            viewer.session!!.run { shown(); leave() }
            device.goOut(0)
            val note = device.sent.single()
            assertEquals(listOf(6, 2, 1), listOf(note.opened, note.worked, note.lost))
            assertEquals(mapOf(WeeklyNote.Reason.Pin to 1, WeeklyNote.Reason.NotAllowed to 1, WeeklyNote.Reason.Line to 2), note.failed.filterValues { it > 0 })
            assertEquals(setOf(WeeklyNote.Use.Zoom), note.used.filterValues { it }.keys)
        } finally { Dispatchers.resetMain() }
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Test fun `a fault in the weekly report touches no opening`() = test { viewer, asking, a, _ ->
        Dispatchers.setMain(Dispatchers.Unconfined)
        try {
            val device = ReportDevice()
            device.report.set(true)
            viewer.report = device.report
            device.breaks = true
            asking.yes.complete(Unit)
            viewer.open(a); settle()
            viewer.asks(false, opens); settle()
            val session = viewer.session!!
            session.shown(); session.used?.invoke(WeeklyNote.Use.Files)
            assertTrue(session.hasPicture)
            session.leave(); settle()
            assertNull(viewer.session); assertEquals(1, asking.questions)
            asking.refusal = EngineException.Denied(DenialReason.DECLINED)
            viewer.open(a); settle()
            assertEquals(OpeningProblem.SaidNo.words, viewer.problem?.words)
        } finally { Dispatchers.resetMain() }
    }

    @Test fun `many taps are one question`() = test { viewer, asking, a, b ->
        repeat(5) { viewer.open(a) }
        viewer.open(b); yield()
        viewer.open(a); yield()
        assertEquals(1, asking.questions)
        // Cancelled, but not gone yet.
        viewer.cancel(); viewer.open(a)
        assertEquals(1, asking.questions)
        settle()
        assertNull(viewer.opening); assertNull(viewer.session)
        assertEquals(0, asking.atOnce)
    }

    @Test fun `the card has the name that was pressed and the one the computer gives itself, and only yes saves it`() = test { viewer, asking, _, _ ->
        asking.calls = "Studio Mac"; asking.yes.complete(Unit)
        val before = asking.hosts
        suspend fun press() {
            viewer.found(listOf(Nearby("c", "Office PC", "", 3, "laptop-slim")))
            viewer.open(viewer.devices.first { it.id == "c" }); settle()
            assertEquals(ViewerService.CodeCheck("Office PC", "Studio Mac", "482913"), viewer.codeCheck)
            assertEquals("Nothing is paired before the answer", before, asking.hosts); assertEquals(0, asking.questions)
        }
        press(); viewer.answerCode(false); settle()
        assertNull(viewer.codeCheck); assertNull(viewer.session); assertEquals(before, asking.hosts); assertEquals(0, asking.questions)
        press(); viewer.cancel(); settle()
        assertNull(viewer.codeCheck); assertNull(viewer.session); assertEquals(before, asking.hosts); assertEquals(0, asking.questions)
        press(); viewer.answerCode(true); settle()
        assertNull(viewer.codeCheck); assertNotNull(viewer.session)
        assertEquals(listOf("c" to "Studio Mac"), (asking.hosts - before.toSet()).map { it.id to it.name })
        assertEquals("Studio Mac", viewer.devices.first { it.id == "c" }.name)
    }

    @Test fun `after the yes it has the name it gives itself, on the page and in a message`() = test { viewer, asking, _, _ ->
        asking.calls = "Studio Mac"
        fun names() = listOf(viewer.opening?.name, viewer.last?.name, viewer.onStage(null, busy = true).device?.name)
        suspend fun press() { viewer.found(listOf(Nearby("c", "Office PC", "", 3, "laptop-slim"))); viewer.open(viewer.devices.first { it.id == "c" }); settle() }
        press()
        assertEquals("Before the answer", List(3) { "Office PC" }, names())
        viewer.answerCode(false); settle()
        assertEquals("No changes nothing", listOf(null, "Office PC", "Office PC"), names())
        press(); viewer.cancel(); viewer.answerCode(true); settle()
        assertEquals("Nor does Cancel, also with a yes right after it", listOf(null, "Office PC", "Office PC"), names())
        press(); viewer.answerCode(true); settle()
        assertEquals("The system asks now", 1, asking.questions)
        assertEquals(List(3) { "Studio Mac" }, names())
        asking.refusal = EngineException.Denied(DenialReason.UNKNOWN_DEVICE); asking.yes.complete(Unit); settle()
        assertEquals("\u2068Studio Mac\u2069 is no longer paired. Pair it again.", viewer.problem?.words)
    }

    @Test fun `a question that comes after Cancel is a no, and the next try asks as always`() = test { viewer, asking, a, _ ->
        suspend fun ViewerPrompts.areRefused(what: String) {
            assertEquals(what, PinAnswer.Cancel, withTimeoutOrNull(500) { askPin("a", PinQuestion.First) })
            assertEquals(what, false, withTimeoutOrNull(500) { confirmCode("a", "482913") })
            assertNull(what, viewer.codeCheck); assertTrue(what, viewer.stage !is ViewerService.Stage.Pin); assertNull(what, viewer.session)
        }
        val before = asking.hosts
        viewer.open(a); val late = asking.prompts!!
        viewer.cancel()
        late.areRefused("Just cancelled")
        settle(); assertNull(viewer.opening)
        late.areRefused("Nothing is being opened")
        viewer.open(a); val next = asking.prompts!!
        late.areRefused("Another try goes on")
        assertEquals(before, asking.hosts); assertEquals(2, asking.questions)
        val typed = async { next.askPin("a", PinQuestion.First) }; settle()
        assertEquals(ViewerService.Stage.Pin(PinQuestion.First), viewer.stage)
        viewer.answerPin(PinAnswer.Pin("246810"))
        assertEquals(PinAnswer.Pin("246810"), typed.await())
        asking.yes.complete(Unit); settle()
        assertNotNull(viewer.session)
    }

    @Test fun `with a computer open no other one is asked for`() = test { viewer, asking, a, b ->
        viewer.open(a)
        asking.yes.complete(Unit); settle()
        assertNotNull(viewer.session)
        viewer.open(b); viewer.open(a); settle()
        assertEquals(1, asking.questions)
    }

    @Test fun `it says that the system asks only while it does, and then who has to say yes`() = test { viewer, asking, a, _ ->
        viewer.open(a); settle()
        assertEquals(ViewerService.Stage.Reaching, viewer.stage)
        viewer.asks(true, opens); settle(); assertEquals(ViewerService.Stage.Biometric, viewer.stage)
        viewer.asks(false, opens); settle(); assertEquals(ViewerService.Stage.Reaching, viewer.stage)
        viewer.cancel(); settle()
        asking.calls = "c"
        viewer.found(listOf(Nearby("c", "c", "", 3, "laptop-slim")))
        viewer.open(viewer.devices.first { it.id == "c" }); settle(); viewer.answerCode(true); settle()
        viewer.asks(true, opens); settle(); assertEquals(ViewerService.Stage.Biometric, viewer.stage)
        viewer.asks(false, opens); settle(); assertEquals(ViewerService.Stage.TheirYes, viewer.stage)
        viewer.cancel(); settle()
        viewer.found(listOf(Nearby("a", "a", "", 1, "laptop-slim")))
        viewer.open(a); viewer.asks(false, opens); settle()
        assertEquals("The next one begins anew", ViewerService.Stage.Reaching, viewer.stage)
    }

    @Test fun `another way than the PIN doesn't say yet that the system asks`() = test { viewer, asking, a, _ ->
        viewer.open(a); settle()
        val typed = async { asking.prompts!!.askPin("a", PinQuestion.First) }; settle()
        viewer.answerPin(PinAnswer.Biometric)
        assertEquals(PinAnswer.Biometric, typed.await())
        assertEquals(ViewerService.Stage.Reaching, viewer.stage)
    }

    @Test fun `adding a device meanwhile leaves the PIN page alone, and a no to it is not about this computer`() = test { viewer, asking, a, _ ->
        viewer.open(a); settle()
        val typed = async { asking.prompts!!.askPin("a", PinQuestion.First) }; settle()
        for (other in listOf(SignReason.AddDevice("b"), SignReason.ChangePin)) {
            viewer.asks(true, other); settle(); assertEquals(ViewerService.Stage.Pin(PinQuestion.First), viewer.stage)
            viewer.refused(OpeningProblem.TooManyTries, other)
            viewer.asks(false, other); settle(); assertEquals(ViewerService.Stage.Pin(PinQuestion.First), viewer.stage)
        }
        viewer.answerPin(PinAnswer.Pin("246810"))
        assertEquals("The page still takes the PIN", PinAnswer.Pin("246810"), typed.await())
        asking.refusal = EngineException.Cancelled(); asking.yes.complete(Unit); settle()
        assertNull(viewer.problem)
    }

    @Test fun `who changed their mind hears nothing, unless this device couldn't ask`() = test { viewer, asking, a, _ ->
        asking.refusal = EngineException.Cancelled(); asking.yes.complete(Unit)
        viewer.open(a); settle()
        assertNull(viewer.opening); assertNull(viewer.problem)
        asking.yes = CompletableDeferred()
        viewer.open(a); viewer.refused(OpeningProblem.TooManyTries, opens); settle(); asking.yes.complete(Unit); settle()
        assertEquals(OpeningProblem.TooManyTries.words, viewer.problemOf(a)?.words)
        viewer.open(a); settle()
        assertNull("Not again", viewer.problem)
    }

    @Test fun `the computer that was pressed is the one that is named, also when its name changes`() = test { viewer, asking, a, _ ->
        viewer.open(a)
        asking.hosts = listOf(asking.host("a", "z"), asking.host("b"), asking.host("gone"))
        viewer.refresh()
        assertEquals("a", viewer.opening?.name)
        assertEquals("a", viewer.onStage("b", busy = true).device?.name)
        assertEquals("It doesn't move either", 0, viewer.onStage("b", busy = true).index)
        assertEquals(listOf("a"), asking.asked)
        viewer.cancel(); settle()
        assertEquals("z", viewer.onStage("a", busy = false).device?.name)
    }

    @Test fun `the computer that was pressed stays in front, also when it is gone`() = test { viewer, asking, _, b ->
        viewer.open(b)
        asking.hosts = listOf(asking.host("a"))
        viewer.found(listOf(Nearby("a", "a", "", 1, "laptop-slim")))
        assertEquals("b", viewer.opening?.name)
        assertEquals("b", viewer.onStage("a", busy = true).device?.id)
        asking.yes.complete(Unit); settle()
        assertEquals("While it is open too", "b", viewer.onStage("a", busy = true).device?.id)
        viewer.closeAll()
        assertEquals("a", viewer.onStage("b", busy = false).device?.id)
    }

    @Test fun `a paired computer that was removed is not paired anew by itself`() = test { viewer, asking, a, _ ->
        asking.hosts = listOf(asking.host("b"))
        viewer.open(a); settle()
        assertEquals(emptyList<String>(), asking.asked)
        assertNull(viewer.opening)
        assertEquals("\u2068a\u2069 is no longer paired. Pair it again.", viewer.problem?.words)
        // It is here as a new one now, and may be paired by pressing that.
        viewer.open(viewer.devices.first { it.id == "a" })
        assertEquals(listOf("new"), asking.asked)
    }

    @Test fun `one that was pressed as new is only paired, also if it is on the list by then`() = test { viewer, asking, _, _ ->
        viewer.open(ViewerService.Device("b", "b", Nearby("b", "b", "", 2, "laptop-slim"), false, DeviceLook.fallback))
        assertEquals(listOf("new"), asking.asked)
        asking.refusal = EngineException.AlreadyKnown()
        asking.yes.complete(Unit); settle()
        assertNull(viewer.session)
        assertEquals(ViewerService.Problem("Already on your list. Open it there.", "b", "b", canTryAgain = false), viewer.problem)
        asking.refusal = EngineException.OtherHost()
        viewer.open(ViewerService.Device("c", "c", Nearby("c", "c", "", 3, "laptop-slim"), false, DeviceLook.fallback)); settle()
        assertEquals(listOf("new", "new"), asking.asked)
        assertEquals(OpeningProblem.OtherAnswered.words, viewer.problem?.words)
        assertEquals("Its computer is on no page", viewer.problem, viewer.looseProblem)
    }

    @Test fun `one that was removed while it opens says so, and another one in its place too`() = test { viewer, asking, a, _ ->
        asking.refusal = EngineException.HostChanged()
        asking.yes.complete(Unit)
        viewer.open(a); settle()
        assertEquals(OpeningProblem.OtherOne.words, viewer.problemOf(a)?.words)
        assertTrue(viewer.problem!!.canTryAgain); assertNull(viewer.looseProblem)
        viewer.remove(a)
        assertNull("It is gone, and so is what was said about it", viewer.problem)
        asking.yes = CompletableDeferred()
        viewer.open(a)
        asking.hosts = listOf(asking.host("b"))
        asking.yes.complete(Unit); settle()
        assertEquals("\u2068a\u2069 is no longer paired. Pair it again.", viewer.problem?.words)
    }

    /** Opens `device`, and the person goes to pick files for it. */
    private suspend fun pickFor(device: ViewerService.Device, viewer: ViewerService, asking: Asking) {
        viewer.open(device)
        asking.yes.complete(Unit); settle()
        assertNotNull(viewer.session)
        viewer.willPick(); viewer.closeAll()
        asking.yes = CompletableDeferred(); asking.asked.clear()
    }
    private val files = object : AbstractList<Picked>() { override val size = 1; override fun get(index: Int) = error("Nobody may read it yet") }

    @Test fun `one that was paired by hand is renamed only here, whatever it calls itself`() = test { viewer, _, a, _ ->
        val asked = mutableListOf<String>()
        viewer.account = pretend(Account::class.java) { name, _ -> asked += name; if (name == "getDevices") emptyList<Account.Device>() else null }
        viewer.rename(a, "Desk"); settle()
        viewer.found(listOf(Nearby("a", "Its own name", "", 1, "laptop-slim")))
        assertEquals("Desk", viewer.devices.single { it.id == "a" }.name)
        assertEquals("The account doesn't hear of it", listOf("getDevices"), asked.distinct())
    }

    @Test fun `picked files open the same computer again, by its new name`() = test { viewer, asking, a, _ ->
        pickFor(a, viewer, asking)
        asking.hosts = listOf(asking.host("a", "z"), asking.host("b"))
        viewer.send(files); settle()
        assertEquals(listOf("a"), asking.asked)
        assertEquals("z", viewer.opening?.name)
    }

    @Test fun `files for a computer that was removed go nowhere`() = test { viewer, asking, a, _ ->
        pickFor(a, viewer, asking)
        asking.hosts = listOf(asking.host("b"))
        viewer.send(files); settle()
        assertEquals(emptyList<String>(), asking.asked)
        assertNull(viewer.opening)
        assertEquals("\u2068a\u2069 is no longer paired. Pair it again.", viewer.problem?.words)
        assertNull("It says the name itself", viewer.problem?.name)
        viewer.forgetProblem()
        viewer.send(files)
        assertNull("They are gone", viewer.problem)
    }

    @Test fun `it is the same with one that was paired only just now`() = test { viewer, asking, _, _ ->
        val new = ViewerService.Device("c", "c", Nearby("c", "c", "", 3, "laptop-slim"), false, DeviceLook.fallback)
        pickFor(new, viewer, asking)
        assertTrue(asking.hosts.any { it.id == "c" })
        asking.hosts = asking.hosts.filter { it.id != "c" }
        viewer.send(files); settle()
        assertEquals(emptyList<String>(), asking.asked)
        assertNull(viewer.opening)
        assertEquals("\u2068c\u2069 is no longer paired. Pair it again.", viewer.problem?.words)
    }

    @Test fun `one that was paired only just now opens again by its key`() = test { viewer, asking, _, _ ->
        pickFor(ViewerService.Device("c", "c", Nearby("c", "c", "", 3, "laptop-slim"), false, DeviceLook.fallback), viewer, asking)
        viewer.send(files); settle()
        assertEquals(listOf("c"), asking.asked)
    }

    /** A computer that is only on the account, and whose account goes away while files are picked. */
    private inner class Far(private val viewer: ViewerService) {
        private var online = emptyList<Account.Device>()
        var isConnected = true
        init { viewer.account = pretend(Account::class.java) { name, _ -> when (name) { "getDevices" -> online; "isConnected" -> isConnected; else -> null } } }
        fun comes(isThere: Boolean) {
            online = if (isThere) listOf(Account.Device("gone", "gone", "gone", "windows", null, isThis = false, isOnline = true, isHosting = true, lastSeen = null)) else emptyList()
            viewer.refresh()
        }
        val device get() = viewer.devices.first { it.id == "gone" }
    }
    private fun testFar(patience: Long = 5_000, isFromAccount: Boolean = true, check: suspend (ViewerService, Asking, Far) -> Unit) = test(patience) { viewer, asking, _, _ ->
        asking.hosts = asking.hosts.filter { it.id != "gone" } + Opener.Host("gone", "gone", "gone".toByteArray(), null, isFromAccount)
        val far = Far(viewer)
        far.comes(true)
        pickFor(far.device, viewer, asking)
        far.comes(false)
        viewer.send(files); settle()
        assertEquals("Nobody is asked before it is there", emptyList<String>(), asking.asked)
        check(viewer, asking, far)
    }

    @Test fun `picked files wait until the account is there again`() = testFar { viewer, asking, far ->
        assertEquals("gone", viewer.opening?.name)
        far.comes(true); delay(300)
        assertEquals("And then it asks as always", listOf("gone"), asking.asked)
        assertNull(viewer.session)
    }

    @Test fun `if it doesn't come back the person is told`() {
        for ((isFromAccount, isConnected, what) in listOf(Triple(true, true, OpeningProblem.NoAnswer), Triple(true, false, OpeningProblem.NoInternet), Triple(false, true, OpeningProblem.NoAnswer))) testFar(200, isFromAccount) { viewer, asking, far ->
            far.isConnected = isConnected
            delay(500)
            assertNull(viewer.opening)
            assertEquals(ViewerService.Problem(what.words, "gone", "gone", canTryAgain = true), viewer.problem)
            viewer.forgetProblem()
            far.comes(true); delay(300)
            assertEquals("Later is too late", emptyList<String>(), asking.asked)
        }
    }

    @Test fun `waiting for it can be cancelled`() = testFar { viewer, asking, far ->
        viewer.cancel(); settle()
        assertNull(viewer.opening); assertNull(viewer.problem)
        far.comes(true); delay(300)
        assertEquals(emptyList<String>(), asking.asked)
    }

    @Test fun `one that was removed meanwhile isn't waited for`() = testFar { viewer, asking, far ->
        asking.hosts = asking.hosts.filter { it.id != "gone" }
        far.comes(true); delay(300)
        assertNull(viewer.opening)
        assertEquals("\u2068gone\u2069 is no longer paired. Pair it again.", viewer.problem?.words)
        assertEquals(emptyList<String>(), asking.asked)
    }

    @Test fun `opening it again asks again`() = test { viewer, asking, a, _ ->
        viewer.open(a)
        asking.yes.complete(Unit); settle()
        viewer.closeAll()
        assertNull(viewer.session)
        assertEquals("While it holds on, no wallpaper is asked for", 1, asking.letGo)
        asking.yes = CompletableDeferred()
        viewer.open(a); settle()
        assertEquals(2, asking.questions)
        assertNull(viewer.session)
    }

    @Test fun `cancelled in the moment of the yes, it stays closed`() = test { viewer, asking, a, _ ->
        viewer.open(a); settle()
        asking.yes.complete(Unit); viewer.cancel(); settle()
        assertNull(viewer.session)
    }

    @Test fun `cancelled in the moment of the tap, the next tap works`() = test { viewer, asking, a, _ ->
        viewer.open(a); viewer.cancel(); settle()
        assertNull(viewer.opening)
        viewer.open(a); settle()
        assertEquals(1, asking.atOnce)
    }

    @Test fun `one that is away is not asked for`() = test { viewer, asking, _, _ ->
        viewer.open(viewer.devices.first { !it.isReachable }); settle()
        assertEquals(0, asking.questions)
        assertNull(viewer.opening)
    }

    @Test fun `in any order there is never more than one question, and nothing opens without a yes`() = test { viewer, asking, a, b ->
        val random = Random(1)
        repeat(3000) {
            when (random.nextInt(5)) { 0, 1 -> viewer.open(a); 2 -> viewer.open(b); 3 -> viewer.cancel(); else -> yield() }
            assertNull(viewer.session)
        }
        viewer.cancel(); settle()
        assertTrue(asking.questions > 1)
        assertEquals(1, asking.mostAtOnce)
        assertEquals(0, asking.atOnce)
    }
}
