package dev.airsub.airsub

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import java.net.Inet4Address

/**
 * One snapshot per discovery attempt. A VPN can advertise Wi-Fi as a transport
 * too, so never send its tunnel address to the LAN discovery code.
 */
@Suppress("DEPRECATION")
internal fun lanInterfaces(context: Context): List<Map<String, Any>> {
    val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
        ?: return emptyList()
    val active = runCatching { cm.activeNetwork }.getOrNull()
    val activeCaps = active?.let { runCatching { cm.getNetworkCapabilities(it) }.getOrNull() }
    val networks = runCatching { cm.allNetworks.toList() }.getOrDefault(emptyList())
    val routes = mutableListOf<Triple<String, Int, Int>>()
    for (network in (listOfNotNull(active) + networks).distinct()) {
        val caps = runCatching { cm.getNetworkCapabilities(network) }.getOrNull() ?: continue
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
        val transports = listOf(NetworkCapabilities.TRANSPORT_WIFI, NetworkCapabilities.TRANSPORT_ETHERNET)
        if (transports.none(caps::hasTransport)) continue
        val link = runCatching { cm.getLinkProperties(network) }.getOrNull() ?: continue
        // Local-only networks are useful even if Android cannot validate internet access.
        val priority = when {
            network == active -> 0
            transports.any { caps.hasTransport(it) && activeCaps?.hasTransport(it) == true } -> 1
            link.routes.any { it.isDefaultRoute } -> 2
            else -> 3
        }
        for (address in link.linkAddresses) {
            val ip = address.address as? Inet4Address ?: continue
            if (ip.isAnyLocalAddress || ip.isLoopbackAddress || ip.isMulticastAddress) continue
            val host = ip.hostAddress ?: continue
            routes.add(Triple(host, address.prefixLength, priority))
        }
    }
    return routes.sortedBy { it.third }.distinctBy { it.first }.mapIndexed { index, route ->
        mapOf("ip" to route.first, "prefix" to route.second, "preferred" to (index == 0))
    }
}
