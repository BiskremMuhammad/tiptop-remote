package com.tiptopremote.android

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import java.net.Inet4Address
import java.net.InetAddress

/** A computer that says on the local network that it can be opened. `id` is only a hint: the engine checks who really answers. */
data class Nearby(val id: String, val name: String, val address: String, val port: Int, val look: String?)

/** Looks for `_tiptop._tcp` while the app is on screen. */
class Finder(private val context: Context, private val found: (List<Nearby>) -> Unit) {
    private val manager = context.getSystemService(NsdManager::class.java)
    private var search: Search? = null

    fun start() { if (search == null && isAllowed(context)) search = Search().also { it.start() } }
    fun stop() { search?.stop(); search = null }

    /** One search, from start to stop. Everything happens on the main thread. */
    private inner class Search : NsdManager.DiscoveryListener {
        private val computers = mutableMapOf<String, Nearby>()   // by the name of the service
        private val watching = mutableMapOf<String, NsdManager.ServiceInfoCallback>()
        private val waiting = ArrayDeque<NsdServiceInfo>()
        private var isResolving = false
        private val main = context.mainExecutor

        fun start() = manager.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, this)

        fun stop() {
            quietly { manager.stopServiceDiscovery(this) }
            if (Build.VERSION.SDK_INT >= 34) for (callback in watching.values) quietly { manager.unregisterServiceInfoCallback(callback) }
            watching.clear()
        }

        /** Android throws when something was already stopped. */
        private fun quietly(work: () -> Unit) { try { work() } catch (_: IllegalArgumentException) {} }

        private val isCurrent get() = search === this

        override fun onServiceFound(service: NsdServiceInfo) = main.execute { if (isCurrent) { if (Build.VERSION.SDK_INT >= 34) watch(service) else { waiting += service; resolveNext() } } }

        override fun onServiceLost(service: NsdServiceInfo) = main.execute {
            if (!isCurrent) return@execute
            if (Build.VERSION.SDK_INT >= 34) watching.remove(service.serviceName)?.let { quietly { manager.unregisterServiceInfoCallback(it) } }
            waiting.removeAll { it.serviceName == service.serviceName }
            if (computers.remove(service.serviceName) != null) report()
        }

        /** Follows it, so a computer that gets a new address stays reachable. */
        @androidx.annotation.RequiresApi(34)
        private fun watch(service: NsdServiceInfo) {
            if (service.serviceName in watching) return
            val callback = object : NsdManager.ServiceInfoCallback {
                override fun onServiceUpdated(info: NsdServiceInfo) { if (isCurrent) add(service.serviceName, info, info.hostAddresses) }
                override fun onServiceLost() {}
                override fun onServiceInfoCallbackRegistrationFailed(code: Int) { watching.remove(service.serviceName) }
                override fun onServiceInfoCallbackUnregistered() {}
            }
            watching[service.serviceName] = callback
            manager.registerServiceInfoCallback(service, main, callback)
        }

        /** Before Android 14 only one at a time can be asked. */
        @Suppress("DEPRECATION")
        private fun resolveNext() {
            if (isResolving) return
            val service = waiting.removeFirstOrNull() ?: return
            isResolving = true
            fun done(info: NsdServiceInfo?) = main.execute {
                isResolving = false
                if (isCurrent) { if (info != null) add(service.serviceName, info, listOfNotNull(info.host)); resolveNext() }
            }
            manager.resolveService(service, object : NsdManager.ResolveListener {
                override fun onServiceResolved(info: NsdServiceInfo) { done(info) }
                override fun onResolveFailed(info: NsdServiceInfo, code: Int) { done(null) }
            })
        }

        private fun add(service: String, info: NsdServiceInfo, addresses: List<InetAddress>) {
            fun text(key: String) = info.attributes[key]?.toString(Charsets.UTF_8)
            val address = best(addresses) ?: return
            val id = text("id")?.takeIf { it.matches(Regex("[0-9a-f]{32}")) } ?: return
            // A strange name can't do harm, but it is shown.
            val name = service.filterNot { it.isISOControl() || Character.getType(it) == Character.FORMAT.toInt() }.take(48).trim()
            computers[service] = Nearby(id, name.ifEmpty { "Unnamed device" }, address, info.port, text("look"))
            report()
        }

        private fun report() = found(computers.values.distinctBy { it.id })

        override fun onStartDiscoveryFailed(type: String, code: Int) = main.execute { if (isCurrent) search = null }
        override fun onStopDiscoveryFailed(type: String, code: Int) {}
        override fun onDiscoveryStarted(type: String) {}
        override fun onDiscoveryStopped(type: String) {}
    }

    companion object {
        const val TYPE = "_tiptop._tcp"

        /** Android 17 asks the person before an app may look around the local network. */
        val PERMISSION: String? = if (Build.VERSION.SDK_INT >= 37) Manifest.permission.ACCESS_LOCAL_NETWORK else null
        fun isAllowed(context: Context) = PERMISSION == null || context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED

        internal fun best(addresses: List<InetAddress>): String? =
            (addresses.find { it is Inet4Address && !it.isLinkLocalAddress } ?: addresses.find { !it.isLinkLocalAddress } ?: addresses.firstOrNull())?.hostAddress
    }
}
