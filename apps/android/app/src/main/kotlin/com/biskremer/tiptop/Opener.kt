package com.biskremer.tiptop

import com.biskremer.tiptop.screen.Computer
import com.biskremer.tiptop.screen.Decoder
import com.biskremer.tiptop.screen.EngineComputer
import com.biskremer.tiptop.screen.EngineEvents
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.engine.Tiptop
import com.biskremer.tiptop.security.PhonePin
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import com.biskremer.tiptop.engine.ViewerPrompts

/** What knows the paired computers and can open one: the engine, or the demo's stand-in. */
interface Opener : PhonePin {
    /** `isFromAccount`: the account's list vouches for it, instead of a pairing code. */
    class Host(val id: String, val name: String, val key: ByteArray, val look: String?, val isFromAccount: Boolean = false, val system: HostSystem? = null)

    val hosts: List<Host>
    /** The person said yes to a new PIN and types it now. Good for one, and only for 5 minutes. */
    interface PinChange {
        /** `EngineException.TimedOut` when it was too late: nothing is saved then. */
        suspend fun save(pin: String)
        /** Call it at the end, whatever happened. */
        fun end()
    }
    /** Asks for the fingerprint, the face or this device's own PIN, for the owner's one PIN. */
    suspend fun changePin(): PinChange
    fun forget(host: Host)
    /** One that was paired by hand. */
    fun rename(host: Host, name: String)
    /** Opens `host`, on this network at `nearby` or else through the account's server. Never pairs. */
    suspend fun open(host: Host, nearby: Nearby?, prompts: ViewerPrompts, listener: Computer.Listener): Computer
    /** Pairs with a new computer. Never opens one of `hosts`, nor one that doesn't fit the id in `nearby`. */
    suspend fun pair(nearby: Nearby, prompts: ViewerPrompts, listener: Computer.Listener): Computer
}

class EngineOpener(private val tiptop: Tiptop, private val saved: (List<String>) -> Unit) : Opener {
    init { tiptop.setCodecs(Decoder.codecs) }

    override val hosts get() = tiptop.hosts().map { Opener.Host(it.id(), it.name, it.key, it.look, it.fromAccount, it.system) }
    override val hasPin get() = tiptop.hasPin()
    override suspend fun changePin(): Opener.PinChange {
        val change = tiptop.changePin()
        return object : Opener.PinChange {
            override suspend fun save(pin: String) = change.save(pin)
            // Cancelled first, so that one that is still being saved is not.
            override fun end() = change.use { it.cancel() }
        }
    }
    override val isPinLocked get() = tiptop.isPinLocked()
    override suspend fun isThePin(typed: String) = tiptop.isThePin(typed)
    override suspend fun forgivePin() = withContext(Dispatchers.IO) { tiptop.forgivePin() }
    override fun forget(host: Opener.Host) = tiptop.forget(host.key)
    override fun rename(host: Opener.Host, name: String) = tiptop.renameHost(host.key, name)

    override suspend fun open(host: Opener.Host, nearby: Nearby?, prompts: ViewerPrompts, listener: Computer.Listener): Computer {
        val events = EngineEvents(saved)
        return EngineComputer(tiptop.openHost(host.key, nearby?.address, (nearby?.port ?: 0).toUShort(), prompts, events), events, listener)
    }

    override suspend fun pair(nearby: Nearby, prompts: ViewerPrompts, listener: Computer.Listener): Computer {
        val events = EngineEvents(saved)
        return EngineComputer(tiptop.pair(nearby.id, nearby.address, nearby.port.toUShort(), prompts, events), events, listener)
    }
}
