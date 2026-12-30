package com.tagtrail.data

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Tracks network connectivity using [ConnectivityManager.NetworkCallback].
 */
class ConnectivityMonitor(context: Context) {
    private val connectivityManager =
        context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
    private val availableNetworks = mutableSetOf<Network>()
    private val _isConnected = MutableStateFlow(checkCurrentConnectivity())
    val isConnected: StateFlow<Boolean> = _isConnected.asStateFlow()

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            synchronized(availableNetworks) {
                availableNetworks.add(network)
                _isConnected.value = true
            }
        }

        override fun onLost(network: Network) {
            synchronized(availableNetworks) {
                availableNetworks.remove(network)
                _isConnected.value = availableNetworks.isNotEmpty() || checkCurrentConnectivity()
            }
        }

        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            val usable = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            synchronized(availableNetworks) {
                if (usable) availableNetworks.add(network) else availableNetworks.remove(network)
                _isConnected.value = availableNetworks.isNotEmpty() || checkCurrentConnectivity()
            }
        }
    }

    private var registered = false

    init {
        register()
    }

    fun register() {
        if (registered) return
        val cm = connectivityManager ?: return
        runCatching {
            cm.registerDefaultNetworkCallback(callback)
            registered = true
        }
    }

    fun unregister() {
        if (!registered) return
        val cm = connectivityManager ?: return
        runCatching {
            cm.unregisterNetworkCallback(callback)
        }
        registered = false
    }

    private fun checkCurrentConnectivity(): Boolean {
        val cm = connectivityManager ?: return true
        return runCatching {
            val active = cm.activeNetwork ?: return@runCatching false
            val caps = cm.getNetworkCapabilities(active) ?: return@runCatching false
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        }.getOrDefault(true)
    }
}
