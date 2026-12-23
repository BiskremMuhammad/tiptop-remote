package com.tiptopremote.android

import com.tiptopremote.android.screen.Computer
import com.tiptopremote.android.screen.EngineComputer
import com.tiptopremote.android.screen.EngineEvents
import com.tiptopremote.engine.Tiptop
import com.tiptopremote.engine.ViewerPrompts

/** What knows the paired computers and can open one: the engine, or the demo's stand-in. */
interface Opener {
    class Host(val id: String, val name: String, val key: ByteArray, val look: String?)

    val hosts: List<Host>
    val hasPin: Boolean
    /** Only after the person showed a fingerprint, a face or this device's own PIN. */
    suspend fun setPin(pin: String)
    fun forget(host: Host)
    /** `expected`: the stored key of a computer that is already paired. */
    suspend fun open(address: String, port: Int, expected: ByteArray?, prompts: ViewerPrompts, listener: Computer.Listener): Computer
}

class EngineOpener(private val tiptop: Tiptop) : Opener {
    override val hosts get() = tiptop.hosts().map { Opener.Host(it.id(), it.name, it.key, it.look) }
    override val hasPin get() = tiptop.hasPin()
    override suspend fun setPin(pin: String) = tiptop.setPin(pin)
    override fun forget(host: Opener.Host) = tiptop.forget(host.key)

    override suspend fun open(address: String, port: Int, expected: ByteArray?, prompts: ViewerPrompts, listener: Computer.Listener): Computer {
        val events = EngineEvents()
        return EngineComputer(tiptop.open(address, port.toUShort(), expected, prompts, events), events, listener)
    }
}
