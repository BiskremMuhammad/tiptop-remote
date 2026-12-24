package com.tiptopremote.android

import com.tiptopremote.android.screen.Computer
import com.tiptopremote.android.screen.Decoder
import com.tiptopremote.android.screen.EngineComputer
import com.tiptopremote.android.screen.EngineEvents
import com.tiptopremote.engine.Tiptop
import com.tiptopremote.engine.ViewerPrompts

/** What knows the paired computers and can open one: the engine, or the demo's stand-in. */
interface Opener {
    /** `isFromAccount`: the account's list vouches for it, instead of a pairing code. */
    class Host(val id: String, val name: String, val key: ByteArray, val look: String?, val isFromAccount: Boolean = false)

    val hosts: List<Host>
    val hasPin: Boolean
    /** Only after the person showed a fingerprint, a face or this device's own PIN. */
    suspend fun setPin(pin: String)
    fun forget(host: Host)
    /** Opens `host`, on this network at `nearby` or else through the account's server. Without a `host`, pairs with what answers at `nearby`. */
    suspend fun open(host: Host?, nearby: Nearby?, prompts: ViewerPrompts, listener: Computer.Listener): Computer
}

class EngineOpener(private val tiptop: Tiptop, private val saved: (List<String>) -> Unit) : Opener {
    init { tiptop.setCodecs(Decoder.codecs) }

    override val hosts get() = tiptop.hosts().map { Opener.Host(it.id(), it.name, it.key, it.look, it.fromAccount) }
    override val hasPin get() = tiptop.hasPin()
    override suspend fun setPin(pin: String) = tiptop.setPin(pin)
    override fun forget(host: Opener.Host) = tiptop.forget(host.key)

    override suspend fun open(host: Opener.Host?, nearby: Nearby?, prompts: ViewerPrompts, listener: Computer.Listener): Computer {
        val events = EngineEvents(saved)
        val port = (nearby?.port ?: 0).toUShort()
        val session = if (host != null) tiptop.openHost(host.key, nearby?.address, port, prompts, events) else tiptop.open(nearby!!.address, port, null, prompts, events)
        return EngineComputer(session, events, listener)
    }
}
