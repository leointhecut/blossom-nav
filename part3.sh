#!/usr/bin/env bash
set -e

cat << 'EOF' > app/src/main/java/com/example/blossomnav/service/BlossomAccessibilityService.kt
package com.example.blossomnav.service

import android.accessibilityservice.AccessibilityService
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.PixelFormat
import android.os.Build
import android.view.Gravity
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import androidx.core.content.ContextCompat
import com.example.blossomnav.model.BlossomPrefs
import com.example.blossomnav.model.EdgeSide
import com.example.blossomnav.overlay.BlossomOverlayView
import com.example.blossomnav.overlay.CachedAppInfo
import com.example.blossomnav.util.DeviceController

class BlossomAccessibilityService : AccessibilityService() {

    private lateinit var windowManager: WindowManager
    private lateinit var controller: DeviceController
    private var overlayView: BlossomOverlayView? = null
    private var layoutParams: WindowManager.LayoutParams? = null

    private val prefsReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == BlossomPrefs.ACTION_PREFS_UPDATED) reloadPreferences()
        }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        controller = DeviceController(this).also { it.register() }
        ContextCompat.registerReceiver(this, prefsReceiver, IntentFilter(BlossomPrefs.ACTION_PREFS_UPDATED), ContextCompat.RECEIVER_NOT_EXPORTED)
        attachOverlay()
        reloadPreferences()
    }

    private fun attachOverlay() {
        if (overlayView != null) return
        val view = BlossomOverlayView(
            context = this,
            onExpandWindowRequested = { setWindowExpanded(true) },
            onCollapseWindowRequested = { setWindowExpanded(false) },
            onActionTriggered = { action -> controller.execute(action) },
            isTorchActiveProvider = { controller.isTorchOn }
        )
        val params = createCollapsedParams()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            params.layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        overlayView = view
        layoutParams = params
        windowManager.addView(view, params)
    }

    private fun createCollapsedParams(): WindowManager.LayoutParams {
        val side = BlossomPrefs.getEdgeSide(this)
        val verticalPercent = BlossomPrefs.getVerticalPercent(this)
        val screenHeight = resources.displayMetrics.heightPixels
        val tabWidth = dp(20)
        val tabHeight = dp(132)
        val yPos = ((screenHeight * (verticalPercent / 100f)) - tabHeight / 2f).toInt()
            .coerceIn(dp(48), (screenHeight - tabHeight - dp(48)).coerceAtLeast(dp(48)))

        return WindowManager.LayoutParams(
            tabWidth, tabHeight,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or if (side == EdgeSide.RIGHT) Gravity.END else Gravity.START
            x = 0
            y = yPos
        }
    }

    private fun setWindowExpanded(expanded: Boolean) {
        val view = overlayView ?: return
        val params = layoutParams ?: return
        if (expanded) {
            params.width = WindowManager.LayoutParams.MATCH_PARENT
            params.height = WindowManager.LayoutParams.MATCH_PARENT
            params.gravity = Gravity.TOP or Gravity.START
            params.x = 0
            params.y = 0
            params.flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS
        } else {
            val collapsed = createCollapsedParams()
            params.width = collapsed.width
            params.height = collapsed.height
            params.gravity = collapsed.gravity
            params.x = collapsed.x
            params.y = collapsed.y
            params.flags = collapsed.flags
        }
        try { windowManager.updateViewLayout(view, params) } catch (_: Exception) {}
    }

    private fun reloadPreferences() {
        val view = overlayView ?: return
        view.edgeSide = BlossomPrefs.getEdgeSide(this)
        view.favoriteApps = loadCachedFavorites()
        setWindowExpanded(false)
    }

    private fun loadCachedFavorites(): List<CachedAppInfo> {
        val pm = packageManager
        val iconSizePx = dp(32)
        return BlossomPrefs.getFavoritePackages(this).mapNotNull { pkg ->
            try {
                val appInfo = pm.getApplicationInfo(pkg, 0)
                val label = pm.getApplicationLabel(appInfo).toString()
                val drawable = pm.getApplicationIcon(appInfo)
                val bmp = Bitmap.createBitmap(iconSizePx, iconSizePx, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bmp)
                drawable.setBounds(0, 0, iconSizePx, iconSizePx)
                drawable.draw(canvas)
                CachedAppInfo(pkg, label, bmp)
            } catch (_: Exception) { null }
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        setWindowExpanded(false)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit
    override fun onInterrupt() = Unit

    override fun onDestroy() {
        super.onDestroy()
        try { unregisterReceiver(prefsReceiver) } catch (_: Exception) {}
        controller.unregister()
        overlayView?.let { try { windowManager.removeView(it) } catch (_: Exception) {} }
        overlayView = null
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
EOF

cat << 'EOF' > app/src/main/java/com/example/blossomnav/ui/MainActivity.kt
package com.example.blossomnav.ui

import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.widget.*
import androidx.appcompat.app.AlertDialog
import androidx.appcompat.app.AppCompatActivity
import com.example.blossomnav.R
import com.example.blossomnav.model.BlossomPrefs
import com.example.blossomnav.model.EdgeSide
import com.example.blossomnav.service.BlossomAccessibilityService

class MainActivity : AppCompatActivity() {

    private lateinit var tvAccessibilityStatus: TextView
    private lateinit var tvWriteSettingsStatus: TextView
    private lateinit var tvSelectedApps: TextView
    private lateinit var rgEdgeSide: RadioGroup
    private lateinit var seekTabVertical: SeekBar

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        tvAccessibilityStatus = findViewById(R.id.tvAccessibilityStatus)
        tvWriteSettingsStatus = findViewById(R.id.tvWriteSettingsStatus)
        tvSelectedApps = findViewById(R.id.tvSelectedApps)
        rgEdgeSide = findViewById(R.id.rgEdgeSide)
        seekTabVertical = findViewById(R.id.seekTabVertical)

        findViewById<Button>(R.id.btnEnableAccessibility).setOnClickListener {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        }
        findViewById<Button>(R.id.btnEnableWriteSettings).setOnClickListener {
            startActivity(Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS, Uri.parse("package:$packageName")))
        }
        findViewById<Button>(R.id.btnPickApps).setOnClickListener { showFavoriteAppsDialog() }

        rgEdgeSide.check(if (BlossomPrefs.getEdgeSide(this) == EdgeSide.LEFT) R.id.rbLeftEdge else R.id.rbRightEdge)
        rgEdgeSide.setOnCheckedChangeListener { _, checkedId ->
            BlossomPrefs.setEdgeSide(this, if (checkedId == R.id.rbLeftEdge) EdgeSide.LEFT else EdgeSide.RIGHT)
            notifyServicePrefsUpdated()
        }

        seekTabVertical.progress = (BlossomPrefs.getVerticalPercent(this) - 10).coerceIn(0, 80)
        seekTabVertical.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(seekBar: SeekBar?, progress: Int, fromUser: Boolean) {
                if (fromUser) {
                    BlossomPrefs.setVerticalPercent(this@MainActivity, progress + 10)
                    notifyServicePrefsUpdated()
                }
            }
            override fun onStartTrackingTouch(seekBar: SeekBar?) = Unit
            override fun onStopTrackingTouch(seekBar: SeekBar?) = Unit
        })
        refreshSelectedAppsLabel()
    }

    override fun onResume() {
        super.onResume()
        val expected = ComponentName(this, BlossomAccessibilityService::class.java).flattenToString()
        val enabled = Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES)
            ?.split(':')?.any { it.equals(expected, ignoreCase = true) } == true
        tvAccessibilityStatus.text = if (enabled) "Accessibility Service: Enabled" else "Accessibility Service: Disabled (Required)"
        tvWriteSettingsStatus.text = if (Settings.System.canWrite(this)) "Modify System Settings (Brightness): Enabled" else "Modify System Settings (Brightness): Disabled"
    }

    private fun showFavoriteAppsDialog() {
        val pm = packageManager
        val apps = pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
            .map { it.activityInfo.packageName to it.loadLabel(pm).toString() }
            .distinctBy { it.first }.sortedBy { it.second.lowercase() }

        val currentSelection = BlossomPrefs.getFavoritePackages(this).toMutableSet()
        val labels = apps.map { it.second }.toTypedArray()
        val checked = apps.map { currentSelection.contains(it.first) }.toBooleanArray()

        AlertDialog.Builder(this)
            .setTitle("Select up to 5 Favorite Apps")
            .setMultiChoiceItems(labels, checked) { dialog, which, isChecked ->
                val pkg = apps[which].first
                if (isChecked) {
                    if (currentSelection.size >= 5) {
                        (dialog as AlertDialog).listView.setItemChecked(which, false)
                        checked[which] = false
                        Toast.makeText(this, "Maximum 5 favorite apps", Toast.LENGTH_SHORT).show()
                    } else currentSelection.add(pkg)
                } else currentSelection.remove(pkg)
            }
            .setPositiveButton("Save") { _, _ ->
                BlossomPrefs.setFavoritePackages(this, currentSelection.toList())
                refreshSelectedAppsLabel()
                notifyServicePrefsUpdated()
            }
            .setNegativeButton("Cancel", null)
            .show()
    }

    private fun refreshSelectedAppsLabel() {
        val pm = packageManager
        val names = BlossomPrefs.getFavoritePackages(this).mapNotNull { pkg ->
            try { pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString() } catch (_: Exception) { null }
        }
        tvSelectedApps.text = if (names.isEmpty()) "None selected" else names.joinToString(", ")
    }

    private fun notifyServicePrefsUpdated() = sendBroadcast(Intent(BlossomPrefs.ACTION_PREFS_UPDATED).setPackage(packageName))
}
EOF
