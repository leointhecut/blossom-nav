#!/usr/bin/env bash
set -e

cat << 'EOF' > app/src/main/java/com/example/blossomnav/model/BlossomModels.kt
package com.example.blossomnav.model

import android.content.Context
import android.graphics.Bitmap

enum class EdgeSide { LEFT, RIGHT }
enum class PetalRing { NAV, TOOLS, APPS }

sealed class BlossomAction {
    data object Back : BlossomAction()
    data object Home : BlossomAction()
    data object Recents : BlossomAction()
    data object Notifications : BlossomAction()
    data object ToggleTorch : BlossomAction()
    data object VolumeUp : BlossomAction()
    data object VolumeDown : BlossomAction()
    data object BrightnessUp : BlossomAction()
    data object BrightnessDown : BlossomAction()
    data class LaunchApp(val packageName: String, val appName: String) : BlossomAction()
}

data class BlossomPetal(
    val id: String,
    val label: String,
    val ring: PetalRing,
    val action: BlossomAction,
    val targetX: Float,
    val targetY: Float,
    val accentColor: Int,
    val appBitmap: Bitmap? = null,
    val isActive: Boolean = false
)

object BlossomPrefs {
    private const val PREFS_NAME = "blossom_prefs"
    private const val KEY_EDGE_SIDE = "edge_side"
    private const val KEY_VERTICAL_PERCENT = "vertical_percent"
    private const val KEY_FAVORITE_APPS = "favorite_apps"
    const val ACTION_PREFS_UPDATED = "com.example.blossomnav.PREFS_UPDATED"

    fun getEdgeSide(context: Context): EdgeSide {
        val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_EDGE_SIDE, EdgeSide.RIGHT.name)
        return if (raw == EdgeSide.LEFT.name) EdgeSide.LEFT else EdgeSide.RIGHT
    }

    fun setEdgeSide(context: Context, side: EdgeSide) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit().putString(KEY_EDGE_SIDE, side.name).apply()
    }

    fun getVerticalPercent(context: Context): Int {
        return context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getInt(KEY_VERTICAL_PERCENT, 55).coerceIn(10, 90)
    }

    fun setVerticalPercent(context: Context, percent: Int) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit().putInt(KEY_VERTICAL_PERCENT, percent.coerceIn(10, 90)).apply()
    }

    fun getFavoritePackages(context: Context): List<String> {
        val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_FAVORITE_APPS, "") ?: ""
        return raw.split(",").map { it.trim() }.filter { it.isNotEmpty() }.take(5)
    }

    fun setFavoritePackages(context: Context, packages: List<String>) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit().putString(KEY_FAVORITE_APPS, packages.take(5).joinToString(",")).apply()
    }
}
EOF

cat << 'EOF' > app/src/main/java/com/example/blossomnav/util/DeviceController.kt
package com.example.blossomnav.util

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.widget.Toast
import com.example.blossomnav.model.BlossomAction
import kotlin.math.roundToInt

class DeviceController(private val service: AccessibilityService) {
    private val cameraManager = service.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    private val audioManager = service.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    @Volatile
    var isTorchOn: Boolean = false
        private set

    private var torchCameraId: String? = findFlashCameraId()

    private val torchCallback = object : CameraManager.TorchCallback() {
        override fun onTorchModeChanged(cameraId: String, enabled: Boolean) {
            if (cameraId == torchCameraId) isTorchOn = enabled
        }
    }

    fun register() {
        try { cameraManager.registerTorchCallback(torchCallback, Handler(Looper.getMainLooper())) } catch (_: Exception) {}
    }

    fun unregister() {
        try { cameraManager.unregisterTorchCallback(torchCallback) } catch (_: Exception) {}
    }

    fun execute(action: BlossomAction) {
        when (action) {
            is BlossomAction.Back -> service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)
            is BlossomAction.Home -> service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
            is BlossomAction.Recents -> service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_RECENTS)
            is BlossomAction.Notifications -> service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS)
            is BlossomAction.ToggleTorch -> toggleTorch()
            is BlossomAction.VolumeUp -> adjustVolume(AudioManager.ADJUST_RAISE)
            is BlossomAction.VolumeDown -> adjustVolume(AudioManager.ADJUST_LOWER)
            is BlossomAction.BrightnessUp -> adjustBrightness(+40)
            is BlossomAction.BrightnessDown -> adjustBrightness(-40)
            is BlossomAction.LaunchApp -> launchApp(action.packageName)
        }
    }

    private fun findFlashCameraId(): String? {
        if (!service.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_FLASH)) return null
        return try {
            cameraManager.cameraIdList.firstOrNull { id ->
                val chars = cameraManager.getCameraCharacteristics(id)
                chars.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true &&
                    chars.get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK
            } ?: cameraManager.cameraIdList.firstOrNull { id ->
                cameraManager.getCameraCharacteristics(id).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            }
        } catch (_: Exception) { null }
    }

    private fun toggleTorch() {
        val id = torchCameraId ?: findFlashCameraId()?.also { torchCameraId = it }
        if (id == null) { showToast("No flashlight available"); return }
        try { cameraManager.setTorchMode(id, !isTorchOn) } catch (_: Exception) { showToast("Unable to toggle flashlight") }
    }

    private fun adjustVolume(direction: Int) {
        audioManager.adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, AudioManager.FLAG_SHOW_UI)
    }

    private fun adjustBrightness(delta: Int) {
        if (!Settings.System.canWrite(service)) {
            showToast("Enable 'Modify system settings' in Blossom Nav")
            return
        }
        try {
            val resolver = service.contentResolver
            Settings.System.putInt(resolver, Settings.System.SCREEN_BRIGHTNESS_MODE, Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL)
            val current = Settings.System.getInt(resolver, Settings.System.SCREEN_BRIGHTNESS, 128)
            val updated = (current + delta).coerceIn(10, 255)
            Settings.System.putInt(resolver, Settings.System.SCREEN_BRIGHTNESS, updated)
            showToast("Brightness: ${((updated / 255f) * 100f).roundToInt()}%")
        } catch (_: Exception) { showToast("Failed to update brightness") }
    }

    private fun launchApp(packageName: String) {
        val intent = service.packageManager.getLaunchIntentForPackage(packageName)
        if (intent != null) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            service.startActivity(intent)
        } else { showToast("App not found") }
    }

    private fun showToast(msg: String) = Toast.makeText(service, msg, Toast.LENGTH_SHORT).show()
}
EOF
