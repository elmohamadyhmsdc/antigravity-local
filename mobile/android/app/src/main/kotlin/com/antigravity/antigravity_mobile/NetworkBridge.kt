package com.antigravity.antigravity_mobile

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.ArrayDeque
import java.util.Collections
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Inspects local LAN/hotspot interfaces, manages WifiManager.MulticastLock for
 * reliable LAN broadcast/mDNS reception, and discovers `_antigravity._tcp.` via
 * Android's built-in NsdManager — with no extra permissions or dependencies.
 */
class NetworkBridge(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val wifiManager by lazy {
        context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    }
    private val nsdManager by lazy {
        context.applicationContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
    }

    private var multicastLock: WifiManager.MulticastLock? = null
    private var multicastLockCount = 0

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "interfaces" -> handleInterfaces(result)
            "acquireMulticastLock" -> {
                acquireMulticastLock()
                result.success(true)
            }
            "releaseMulticastLock" -> {
                releaseMulticastLock()
                result.success(true)
            }
            "discoverMdns" -> {
                val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong() ?: 1500L)
                    .coerceIn(400L, 5000L)
                val targetServerId = call.argument<String>("serverId")
                discoverMdns(timeoutMs, targetServerId, result)
            }
            else -> result.notImplemented()
        }
    }

    private fun handleInterfaces(result: MethodChannel.Result) {
        try {
            val rows = mutableListOf<Map<String, Any>>()
            for (network in Collections.list(NetworkInterface.getNetworkInterfaces())) {
                if (!network.isUp || network.isLoopback) continue
                val name = network.name.lowercase()
                // Cellular/VPN addresses can also be 10.x. They are never LAN sources.
                if (!(name.startsWith("wlan") || name.startsWith("swlan") || name.startsWith("ap") ||
                    name.startsWith("eth") || name.startsWith("rndis") || name.startsWith("usb") ||
                    name.startsWith("ncm") || name.startsWith("softap") || name.startsWith("br") || name.startsWith("bt-pan"))) continue
                for (local in network.interfaceAddresses) {
                    val address = local.address
                    if (address !is Inet4Address || address.isLoopbackAddress) continue
                    val host = address.hostAddress ?: continue
                    rows.add(
                        mapOf(
                            "name" to network.name,
                            "address" to host,
                            "prefix" to local.networkPrefixLength.toInt()
                        )
                    )
                }
            }
            result.success(rows)
        } catch (_: Exception) {
            result.error("network_inspection", "Could not inspect local network interfaces.", null)
        }
    }

    @Synchronized
    private fun acquireMulticastLock() {
        multicastLockCount++
        if (multicastLockCount == 1) {
            try {
                if (multicastLock == null) {
                    multicastLock = wifiManager?.createMulticastLock("antigravity:lan_discovery")?.apply {
                        setReferenceCounted(false)
                    }
                }
                multicastLock?.let {
                    if (!it.isHeld) it.acquire()
                }
            } catch (_: Exception) {
                // Non-fatal: continue discovery even if multicast lock is unavailable.
            }
        }
    }

    @Synchronized
    private fun releaseMulticastLock() {
        if (multicastLockCount > 0) multicastLockCount--
        if (multicastLockCount == 0) {
            try {
                if (multicastLock?.isHeld == true) multicastLock?.release()
            } catch (_: Exception) {
                // Non-fatal
            }
        }
    }

    private fun discoverMdns(
        timeoutMs: Long,
        targetServerId: String?,
        result: MethodChannel.Result
    ) {
        val manager = nsdManager
        if (manager == null) {
            result.success(emptyList<Map<String, Any>>())
            return
        }

        val serviceType = "_antigravity._tcp."
        val completed = AtomicBoolean(false)
        val lock = Any()
        val found = LinkedHashMap<String, Map<String, Any>>()
        val pendingResolves = ArrayDeque<NsdServiceInfo>()
        var resolving = false
        var discoveryStarted = false
        lateinit var discoveryListener: NsdManager.DiscoveryListener
        lateinit var timeoutRunnable: Runnable

        fun finish() {
            if (!completed.compareAndSet(false, true)) return
            mainHandler.removeCallbacks(timeoutRunnable)
            if (discoveryStarted) {
                try {
                    manager.stopServiceDiscovery(discoveryListener)
                } catch (_: Exception) {}
            }
            releaseMulticastLock()
            val snapshot = synchronized(lock) { found.values.toList() }
            mainHandler.post {
                result.success(snapshot)
            }
        }

        timeoutRunnable = Runnable { finish() }

        @Suppress("DEPRECATION")
        fun drainResolves() {
            val next: NsdServiceInfo = synchronized(lock) {
                if (resolving || completed.get() || pendingResolves.isEmpty()) return
                resolving = true
                pendingResolves.removeFirst()
            }
            try {
                manager.resolveService(
                    next,
                    object : NsdManager.ResolveListener {
                        override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                            synchronized(lock) { resolving = false }
                            drainResolves()
                        }

                        override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                            var matchedTarget = false
                            try {
                                val hostAddr = serviceInfo.host
                                val port = serviceInfo.port
                                if (hostAddr is Inet4Address && !hostAddr.isLoopbackAddress && port in 1..65535) {
                                    val host = hostAddr.hostAddress
                                    if (host != null) {
                                        val attrs = serviceInfo.attributes
                                        val serverId = attrs["server_id"]?.let { String(it, Charsets.UTF_8) }
                                        val name = attrs["name"]?.let { String(it, Charsets.UTF_8) }
                                            ?: serviceInfo.serviceName
                                        if (targetServerId == null || serverId == null || serverId == targetServerId) {
                                            val entry = mutableMapOf<String, Any>(
                                                "host" to host,
                                                "port" to port,
                                                "name" to name
                                            )
                                            if (serverId != null) entry["serverId"] = serverId
                                            synchronized(lock) {
                                                found["$host:$port"] = entry
                                            }
                                            if (targetServerId != null && serverId == targetServerId) {
                                                matchedTarget = true
                                            }
                                        }
                                    }
                                }
                            } catch (_: Exception) {
                                // Ignore malformed service records.
                            } finally {
                                synchronized(lock) { resolving = false }
                            }
                            if (matchedTarget) {
                                // Give any second interface a tiny grace window, then return fast.
                                mainHandler.removeCallbacks(timeoutRunnable)
                                mainHandler.postDelayed(timeoutRunnable, 150L)
                            }
                            drainResolves()
                        }
                    }
                )
            } catch (_: Exception) {
                synchronized(lock) { resolving = false }
                drainResolves()
            }
        }

        discoveryListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {
                discoveryStarted = true
            }

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (completed.get()) return
                synchronized(lock) {
                    if (pendingResolves.size < 16) {
                        pendingResolves.addLast(serviceInfo)
                    }
                }
                drainResolves()
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}

            override fun onDiscoveryStopped(serviceType: String) {
                discoveryStarted = false
            }

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                discoveryStarted = false
                finish()
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                discoveryStarted = false
            }
        }

        acquireMulticastLock()
        mainHandler.postDelayed(timeoutRunnable, timeoutMs)
        try {
            manager.discoverServices(serviceType, NsdManager.PROTOCOL_DNS_SD, discoveryListener)
        } catch (_: Exception) {
            finish()
        }
    }
}
