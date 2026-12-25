package com.biskremer.tiptop

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.biskremer.tiptop.engine.EngineException
import com.biskremer.tiptop.engine.HostSystem
import com.biskremer.tiptop.engine.NearHost
import com.biskremer.tiptop.engine.WallpaperEvents
import com.biskremer.tiptop.engine.WallpapersInterface
import com.biskremer.tiptop.ui.Lit
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The wallpapers that the computers on the list really have, and the switches for them. The engine keeps both, and asks for them.
 *
 * `hasScreens`: the devices' pictures have black screens to put them on. `ids`: of the computers that may be opened. Without
 * `make` nobody is ever asked and there are no switches. Make it away from the main thread; after that everything is on it.
 */
class RealWallpapers(private val hasScreens: Boolean, private val scope: CoroutineScope, private val ids: () -> List<String>, make: ((WallpaperEvents) -> WallpapersInterface)?) {
    private class Now(val isOn: Boolean, val off: Set<String>, val kept: Map<String, ByteArray>, val darkBars: Set<String> = emptySet())

    /** One thing after the other, so that the last tap on a switch is the one that counts. */
    private val work: CoroutineDispatcher = Dispatchers.IO.limitedParallelism(1)
    private var latest = 0
    /** One may have come or gone, or a computer said for the first time which system it runs. */
    var whenChanged: () -> Unit = {}
    private var now by mutableStateOf(Now(true, emptySet(), emptyMap()))
    /** Hears which files are here, at once and before anything is drawn with a new one. */
    var whenKept: (Collection<ByteArray>) -> Unit = {}
        set(value) { field = value; value(now.kept.values) }
    // Only after those, because the engine may call before it is even here.
    private val events = object : WallpaperEvents { override fun changed() { scope.launch { whenChanged(); look() } } }
    private val engine = try { make?.invoke(events) } catch (_: EngineException) { null }
    // Before anything is on the screen, so that a wallpaper that is here already doesn't have to fade in.
    init { if (engine != null) { now = read(engine, emptyMap()); scope.launch { look() } } }   // again, for what changed meanwhile

    val hasSwitches get() = engine != null
    val isOn get() = now.isOn
    fun isOnFor(id: String) = id !in now.off
    fun set(on: Boolean) = switch(Now(on, now.off, now.kept, now.darkBars)) { it.setOn(on) }
    fun set(id: String, on: Boolean) = switch(Now(now.isOn, if (on) now.off - id else now.off + id, now.kept, now.darkBars)) { it.setOnFor(id, on) }

    /** Null: the screen is dark. So it is for every computer whose system isn't known, because then its bar isn't either. */
    fun on(id: String, system: HostSystem?): Lit? {
        if (!hasScreens || system == null) return null
        val own = now.kept[id]?.takeIf { isOn && isOnFor(id) }
        return if (own != null || system == HostSystem.MAC) Lit(own, system, id !in now.darkBars) else null
    }

    /** Only while the app is in front and unlocked. On false a visit ends at once. */
    fun inUse(now: Boolean) { engine?.setInUse(now) }

    fun found(computers: List<Nearby>) { engine?.setNear(computers.map { NearHost(it.id, it.address, it.port.toUShort()) }) }

    private fun switch(next: Now, change: (WallpapersInterface) -> Unit) {
        val engine = engine ?: return
        latest++   // what is being read is from before
        now = next
        // Even when it can't be saved it counts until the app ends.
        scope.launch { withContext(work) { try { change(engine) } catch (_: EngineException) {} }; look() }
    }

    private suspend fun look() {
        val engine = engine ?: return
        val own = ++latest
        val before = now.kept
        val found = withContext(work) { read(engine, before) }
        if (own == latest) { whenKept(found.kept.values); now = found }
    }

    private fun read(engine: WallpapersInterface, before: Map<String, ByteArray>): Now {
        val all = ids()
        // The same one stays the same, with everything that was drawn with it.
        val found = all.mapNotNull { id -> engine.wallpaper(id)?.let { id to it } }.toMap()
        val kept = found.mapValues { (id, one) -> before[id]?.takeIf(one.picture::contentEquals) ?: one.picture }
        return Now(engine.isOn(), all.filterNot(engine::isOnFor).toSet(), kept, found.filterValues { !it.hasLightBar }.keys)
    }
}
