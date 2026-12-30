package com.tagtrail

import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.tagtrail.core.MapStyleOption
import com.tagtrail.data.MovementNotifier
import com.tagtrail.ui.shell.TagTrailRoot
import com.tagtrail.ui.theme.TagTrailTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT),
        )
        super.onCreate(savedInstanceState)

        val controller = (application as TagTrailApplication).controller
        handleNotificationIntent(intent)

        setContent {
            val uiState by controller.uiState.collectAsStateWithLifecycle()
            val systemDark = isSystemInDarkTheme()
            val darkTheme = when (uiState.mapStyle) {
                MapStyleOption.AUTO -> systemDark
                MapStyleOption.LIGHT -> false
                MapStyleOption.DARK -> true
            }

            DisposableEffect(darkTheme) {
                enableEdgeToEdge(
                    statusBarStyle = if (darkTheme) {
                        SystemBarStyle.dark(Color.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                    },
                    navigationBarStyle = if (darkTheme) {
                        SystemBarStyle.dark(Color.TRANSPARENT)
                    } else {
                        SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
                    },
                )
                onDispose {}
            }

            TagTrailTheme(darkTheme = darkTheme) {
                TagTrailRoot(
                    controller = controller,
                    uiState = uiState,
                    isDarkTheme = darkTheme,
                )
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleNotificationIntent(intent)
    }

    private fun handleNotificationIntent(intent: Intent?) {
        val deviceId = intent?.getStringExtra(MovementNotifier.EXTRA_DEVICE_ID)?.takeIf { it.isNotBlank() }
            ?: return
        val controller = (application as TagTrailApplication).controller
        controller.selectDevice(deviceId)
    }
}
