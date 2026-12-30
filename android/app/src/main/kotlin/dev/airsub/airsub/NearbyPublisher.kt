package dev.airsub.airsub

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Handler
import android.os.Looper
import java.util.UUID

/** Let Bonjour clients find the AirSub port without broadcasting a profile or pairing material. */
internal class NearbyPublisher(context: Context) {
    private val manager = context.applicationContext.getSystemService(NsdManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private var registration: Registration? = null
    private var requested = 0

    // Calls come from the platform channel on the main thread. A stop may
    // arrive before onServiceRegistered, so defer withdrawal until it completes.
    fun update(port: Int) {
        requested = port
        val current = registration
        if (current != null) {
            if (current.port != port) current.withdraw()
            return
        }
        if (port !in 1..65535 || manager == null) return
        val info = NsdServiceInfo().also {
            it.serviceName = "AirSub-" + UUID.randomUUID()
            it.serviceType = "_airsub._tcp"
            it.port = port
        }
        val next = Registration(port)
        registration = next
        try {
            manager.registerService(info, NsdManager.PROTOCOL_DNS_SD, next)
        } catch (_: RuntimeException) {
            registration = null // Retry on a later discovery tick.
        }
    }

    private inner class Registration(val port: Int) : NsdManager.RegistrationListener {
        private var registered = false

        fun withdraw() {
            if (!registered) return
            registered = false
            try {
                manager?.unregisterService(this)
            } catch (_: RuntimeException) {
                if (registration === this) registration = null
            }
        }

        override fun onServiceRegistered(info: NsdServiceInfo) {
            main.post {
                registered = true
                if (requested != port || registration !== this) withdraw()
            }
        }

        override fun onServiceUnregistered(info: NsdServiceInfo) = clear()
        override fun onRegistrationFailed(info: NsdServiceInfo, code: Int) = clear()
        override fun onUnregistrationFailed(info: NsdServiceInfo, code: Int) = clear()

        private fun clear() {
            main.post { if (registration === this) registration = null }
        }
    }
}
