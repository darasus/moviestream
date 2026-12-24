package dev.moviestream

import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper

// Older Android versions permit only one resolve operation at a time.
@Suppress("DEPRECATION")
class Discovery(private val manager: NsdManager, private val changed: (Map<String, String>) -> Unit) :
    NsdManager.DiscoveryListener {
    private val handler = Handler(Looper.getMainLooper())
    private val pending = ArrayDeque<NsdServiceInfo>()
    private val addresses = mutableMapOf<String, String>()
    private val present = mutableSetOf<String>()
    private var busy = false
    private var closed = false

    fun start() { runCatching { manager.discoverServices("_moviestream._tcp", NsdManager.PROTOCOL_DNS_SD, this) } }
    fun stop() {
        closed = true
        runCatching { manager.stopServiceDiscovery(this) }
    }
    override fun onDiscoveryStarted(type: String) {}
    override fun onDiscoveryStopped(type: String) {}
    override fun onStartDiscoveryFailed(type: String, code: Int) {}
    override fun onStopDiscoveryFailed(type: String, code: Int) {}

    override fun onServiceFound(info: NsdServiceInfo) {
        handler.post {
            present.add(info.serviceName)
            pending.add(info)
            next()
        }
    }

    override fun onServiceLost(info: NsdServiceInfo) {
        handler.post {
            present.remove(info.serviceName)
            addresses.remove(info.serviceName)
            if (!closed) changed(addresses.toMap())
        }
    }

    private fun next() {
        if (closed || busy || pending.isEmpty()) return
        busy = true
        manager.resolveService(pending.removeFirst(), object : NsdManager.ResolveListener {
            override fun onResolveFailed(info: NsdServiceInfo, code: Int) {
                handler.post { busy = false; next() }
            }
            override fun onServiceResolved(info: NsdServiceInfo) {
                handler.post {
                    busy = false
                    val ip = info.host?.hostAddress
                    if (!closed && ip != null && info.serviceName in present) {
                        val host = if (':' in ip) "[$ip]" else ip
                        addresses[info.serviceName] = "http://$host:${info.port}"
                        changed(addresses.toMap())
                    }
                    next()
                }
            }
        })
    }
}
