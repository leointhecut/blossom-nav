#!/usr/bin/env bash
set -e

cat << 'EOF' > app/src/main/java/com/example/blossomnav/overlay/BlossomOverlayView.kt
package com.example.blossomnav.overlay

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.Context
import android.graphics.*
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.animation.DecelerateInterpolator
import android.view.animation.OvershootInterpolator
import androidx.core.animation.doOnEnd
import androidx.core.view.ViewCompat
import com.example.blossomnav.model.*
import kotlin.math.*

data class CachedAppInfo(val packageName: String, val label: String, val iconBitmap: Bitmap?)

class BlossomOverlayView(
    context: Context,
    private val onExpandWindowRequested: () -> Unit,
    private val onCollapseWindowRequested: () -> Unit,
    private val onActionTriggered: (BlossomAction) -> Unit,
    private val isTorchActiveProvider: () -> Boolean
) : View(context) {

    var edgeSide: EdgeSide = EdgeSide.RIGHT
        set(value) { field = value; invalidate() }

    var favoriteApps: List<CachedAppInfo> = emptyList()

    private var isWindowExpanded = false
    private var isBlossomed = false
    private var isClosing = false
    private var downRawX = 0f
    private var downRawY = 0f
    private var anchorX = 0f
    private var anchorY = 0f
    private var currentTouchX = 0f
    private var currentTouchY = 0f
    private var expandProgress = 0f
    private var expandAnimator: ValueAnimator? = null
    private var petals: List<BlossomPetal> = emptyList()
    private var hoveredPetal: BlossomPetal? = null
    private val screenLoc = IntArray(2)

    private val scrimPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK }
    private val tabPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#CC1E222A") }
    private val tabGripPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#E6FFFFFF"); strokeCap = Paint.Cap.ROUND; strokeWidth = dp(3f)
    }
    private val petalBgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val petalStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = dp(2f) }
    private val ringGuidePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE; strokeWidth = dp(1f); color = Color.parseColor("#24FFFFFF")
    }
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE; style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND; strokeWidth = dp(2.2f)
    }
    private val labelPillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#E6161920") }
    private val labelTextPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE; textSize = dp(14f); typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD); textAlign = Paint.Align.CENTER
    }
    private val anchorDotPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#44FFFFFF"); style = Paint.Style.FILL }
    private val connectorPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#55FFFFFF"); strokeWidth = dp(2f); strokeCap = Paint.Cap.ROUND
    }

    private fun dp(value: Float): Float = value * resources.displayMetrics.density

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        if (!isWindowExpanded && width > 0 && height > 0) {
            ViewCompat.setSystemGestureExclusionRects(this, listOf(Rect(0, 0, width, height)))
        } else if (isWindowExpanded) {
            ViewCompat.setSystemGestureExclusionRects(this, emptyList())
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (isClosing) return false
                expandAnimator?.cancel()
                downRawX = event.rawX; downRawY = event.rawY
                isBlossomed = false; hoveredPetal = null; expandProgress = 0f
                isWindowExpanded = true
                onExpandWindowRequested()
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                if (isClosing) return true
                val inwardPull = if (edgeSide == EdgeSide.RIGHT) downRawX - event.rawX else event.rawX - downRawX
                if (!isBlossomed && inwardPull > dp(12f) && width > dp(100f)) openBlossom()
                if (isBlossomed) {
                    getLocationOnScreen(screenLoc)
                    currentTouchX = event.rawX - screenLoc[0]
                    currentTouchY = event.rawY - screenLoc[1]
                    updateHoveredPetal()
                    invalidate()
                }
                return true
            }
            MotionEvent.ACTION_UP -> {
                val chosen = hoveredPetal
                if (isBlossomed && chosen != null) {
                    performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                    onActionTriggered(chosen.action)
                }
                closeAndCollapse()
                return true
            }
            MotionEvent.ACTION_CANCEL -> { closeAndCollapse(); return true }
        }
        return super.onTouchEvent(event)
    }

    private fun openBlossom() {
        isBlossomed = true
        getLocationOnScreen(screenLoc)
        anchorX = if (edgeSide == EdgeSide.RIGHT) width.toFloat() else 0f
        val safeMargin = min(dp(235f), height * 0.40f)
        anchorY = (downRawY - screenLoc[1]).coerceIn(safeMargin, height - safeMargin)
        currentTouchX = downRawX - screenLoc[0]
        currentTouchY = downRawY - screenLoc[1]
        buildPetals()
        performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        expandAnimator?.cancel()
        expandAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 230L
            interpolator = OvershootInterpolator(1.05f)
            addUpdateListener { expandProgress = it.animatedValue as Float; invalidate() }
            start()
        }
    }

    private fun closeAndCollapse() {
        if (!isBlossomed) { finishCollapse(); return }
        isClosing = true; hoveredPetal = null
        expandAnimator?.cancel()
        expandAnimator = ValueAnimator.ofFloat(expandProgress, 0f).apply {
            duration = 140L
            interpolator = DecelerateInterpolator()
            addUpdateListener { expandProgress = it.animatedValue as Float; invalidate() }
            doOnEnd { isClosing = false; isBlossomed = false; petals = emptyList(); finishCollapse() }
            start()
        }
    }

    private fun finishCollapse() {
        isWindowExpanded = false; expandProgress = 0f
        onCollapseWindowRequested()
        invalidate()
    }

    private fun buildPetals() {
        val list = mutableListOf<BlossomPetal>()
        val torchActive = isTorchActiveProvider()

        placeArc(listOf(
            Triple("back", "Back", BlossomAction.Back),
            Triple("home", "Home", BlossomAction.Home),
            Triple("recents", "Recents", BlossomAction.Recents)
        ), dp(86f), -56f, 56f) { id, label, action, x, y ->
            list += BlossomPetal(id, label, PetalRing.NAV, action, x, y, Color.parseColor("#3B82F6"))
        }

        placeArc(listOf(
            Triple("notif", "Notifications", BlossomAction.Notifications),
            Triple("vol_down", "Volume −", BlossomAction.VolumeDown),
            Triple("torch", if (torchActive) "Flashlight: ON" else "Flashlight: OFF", BlossomAction.ToggleTorch),
            Triple("vol_up", "Volume +", BlossomAction.VolumeUp),
            Triple("bright_down", "Brightness −", BlossomAction.BrightnessDown),
            Triple("bright_up", "Brightness +", BlossomAction.BrightnessUp)
        ), dp(156f), -70f, 70f) { id, label, action, x, y ->
            val active = (id == "torch" && torchActive)
            list += BlossomPetal(id, label, PetalRing.TOOLS, action, x, y,
                if (active) Color.parseColor("#F59E0B") else Color.parseColor("#10B981"), isActive = active)
        }

        if (favoriteApps.isNotEmpty()) {
            val r3 = dp(224f)
            val count = favoriteApps.size
            val span = if (count == 1) 0f else (count - 1) * 28f
            favoriteApps.forEachIndexed { idx, app ->
                val deg = if (count == 1) 0f else -span / 2f + span * (idx.toFloat() / (count - 1))
                val (px, py) = polarToXY(r3, deg)
                list += BlossomPetal("app_${app.packageName}", app.label, PetalRing.APPS,
                    BlossomAction.LaunchApp(app.packageName, app.label), px, py,
                    Color.parseColor("#A855F7"), appBitmap = app.iconBitmap)
            }
        }
        petals = list
    }

    private fun placeArc(
        items: List<Triple<String, String, BlossomAction>>, radius: Float, startDeg: Float, endDeg: Float,
        addPetal: (String, String, BlossomAction, Float, Float) -> Unit
    ) {
        val count = items.size
        items.forEachIndexed { idx, (id, label, action) ->
            val deg = if (count == 1) 0f else startDeg + (endDeg - startDeg) * (idx.toFloat() / (count - 1))
            val (px, py) = polarToXY(radius, deg)
            addPetal(id, label, action, px, py)
        }
    }

    private fun polarToXY(radius: Float, offsetDeg: Float): Pair<Float, Float> {
        val rad = Math.toRadians(if (edgeSide == EdgeSide.RIGHT) (180f - offsetDeg).toDouble() else offsetDeg.toDouble())
        return (anchorX + (cos(rad) * radius).toFloat()) to (anchorY + (sin(rad) * radius).toFloat())
    }

    private fun updateHoveredPetal() {
        if (hypot(currentTouchX - anchorX, currentTouchY - anchorY) < dp(42f)) {
            if (hoveredPetal != null) { hoveredPetal = null; performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK) }
            return
        }
        var best: BlossomPetal? = null
        var bestDist = Float.MAX_VALUE
        for (p in petals) {
            val d = hypot(currentTouchX - p.targetX, currentTouchY - p.targetY)
            if (d <= dp(42f) && d < bestDist) { bestDist = d; best = p }
        }
        if (best?.id != hoveredPetal?.id) {
            hoveredPetal = best
            if (best != null) performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        }
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (!isWindowExpanded || !isBlossomed) { drawCollapsedTab(canvas); return }
        val progress = expandProgress.coerceAtLeast(0f)
        scrimPaint.alpha = (115 * progress.coerceAtMost(1f)).toInt()
        canvas.drawRect(0f, 0f, width.toFloat(), height.toFloat(), scrimPaint)

        listOf(dp(86f), dp(156f), dp(224f)).forEachIndexed { idx, r ->
            if (idx == 2 && favoriteApps.isEmpty()) return@forEachIndexed
            canvas.drawCircle(anchorX, anchorY, r * progress, ringGuidePaint)
        }
        canvas.drawCircle(anchorX, anchorY, dp(26f) * progress, anchorDotPaint)

        hoveredPetal?.let {
            canvas.drawLine(anchorX, anchorY, lerp(anchorX, it.targetX, progress), lerp(anchorY, it.targetY, progress), connectorPaint)
        }

        val baseRadius = dp(24f)
        for (petal in petals) {
            val isHovered = petal.id == hoveredPetal?.id
            val px = lerp(anchorX, petal.targetX, progress)
            val py = lerp(anchorY, petal.targetY, progress)
            val r = baseRadius * (if (isHovered) 1.24f else 1.0f) * progress.coerceIn(0f, 1.15f)
            petalBgPaint.color = when {
                isHovered -> petal.accentColor
                petal.isActive -> Color.parseColor("#D9B45309")
                else -> Color.parseColor("#EB1D222B")
            }
            petalStrokePaint.color = if (isHovered) Color.WHITE else petal.accentColor
            canvas.drawCircle(px, py, r, petalBgPaint)
            canvas.drawCircle(px, py, r, petalStrokePaint)
            if (progress > 0.25f) drawPetalIcon(canvas, petal, px, py, r * 0.52f)
        }

        val titleText = hoveredPetal?.label ?: "Slide to option • Release to select"
        val pillY = (anchorY - dp(255f)).coerceAtLeast(dp(56f))
        val pillCenterX = if (edgeSide == EdgeSide.RIGHT) (anchorX - dp(150f)).coerceAtLeast(dp(110f))
        else (anchorX + dp(150f)).coerceAtMost(width - dp(110f))
        val pillHalfW = labelTextPaint.measureText(titleText) / 2f + dp(18f)
        val pillHalfH = dp(18f)
        canvas.drawRoundRect(RectF(pillCenterX - pillHalfW, pillY - pillHalfH, pillCenterX + pillHalfW, pillY + pillHalfH), dp(18f), dp(18f), labelPillPaint)
        canvas.drawText(titleText, pillCenterX, pillY - (labelTextPaint.descent() + labelTextPaint.ascent()) / 2f, labelTextPaint)
    }

    private fun drawCollapsedTab(canvas: Canvas) {
        if (width <= 0 || height <= 0) return
        val w = width.toFloat(); val h = height.toFloat(); val corner = dp(12f)
        val rect = if (edgeSide == EdgeSide.RIGHT) RectF(dp(4f), 0f, w + corner, h) else RectF(-corner, 0f, w - dp(4f), h)
        canvas.drawRoundRect(rect, corner, corner, tabPaint)
        val gripX = if (edgeSide == EdgeSide.RIGHT) w * 0.58f else w * 0.42f
        canvas.drawLine(gripX, h * 0.30f, gripX, h * 0.70f, tabGripPaint)
    }

    private fun drawPetalIcon(canvas: Canvas, petal: BlossomPetal, cx: Float, cy: Float, s: Float) {
        petal.appBitmap?.let {
            val half = s * 1.25f
            canvas.drawBitmap(it, null, RectF(cx - half, cy - half, cx + half, cy + half), null)
            return
        }
        when (petal.action) {
            is BlossomAction.Back -> canvas.drawPath(Path().apply {
                moveTo(cx + s * 0.45f, cy - s * 0.7f); lineTo(cx - s * 0.45f, cy); lineTo(cx + s * 0.45f, cy + s * 0.7f)
            }, iconPaint)
            is BlossomAction.Home -> canvas.drawCircle(cx, cy, s * 0.65f, iconPaint)
            is BlossomAction.Recents -> { val r = s * 0.62f; canvas.drawRoundRect(cx - r, cy - r, cx + r, cy + r, dp(3f), dp(3f), iconPaint) }
            is BlossomAction.Notifications -> {
                canvas.drawLine(cx - s * 0.6f, cy - s * 0.45f, cx + s * 0.6f, cy - s * 0.45f, iconPaint)
                canvas.drawLine(cx, cy - s * 0.45f, cx, cy + s * 0.65f, iconPaint)
                canvas.drawLine(cx - s * 0.4f, cy + s * 0.25f, cx, cy + s * 0.65f, iconPaint)
                canvas.drawLine(cx + s * 0.4f, cy + s * 0.25f, cx, cy + s * 0.65f, iconPaint)
            }
            is BlossomAction.ToggleTorch -> {
                canvas.drawCircle(cx, cy - s * 0.2f, s * 0.45f, iconPaint)
                canvas.drawLine(cx, cy + s * 0.25f, cx, cy + s * 0.75f, iconPaint)
                if (petal.isActive) {
                    canvas.drawLine(cx - s * 0.7f, cy - s * 0.7f, cx - s * 0.45f, cy - s * 0.45f, iconPaint)
                    canvas.drawLine(cx + s * 0.7f, cy - s * 0.7f, cx + s * 0.45f, cy - s * 0.45f, iconPaint)
                }
            }
            is BlossomAction.VolumeUp -> {
                canvas.drawLine(cx - s * 0.7f, cy, cx - s * 0.25f, cy - s * 0.45f, iconPaint)
                canvas.drawLine(cx - s * 0.25f, cy - s * 0.45f, cx - s * 0.25f, cy + s * 0.45f, iconPaint)
                canvas.drawLine(cx - s * 0.25f, cy + s * 0.45f, cx - s * 0.7f, cy, iconPaint)
                canvas.drawLine(cx + s * 0.1f, cy, cx + s * 0.75f, cy, iconPaint)
                canvas.drawLine(cx + s * 0.42f, cy - s * 0.32f, cx + s * 0.42f, cy + s * 0.32f, iconPaint)
            }
            is BlossomAction.VolumeDown -> {
                canvas.drawLine(cx - s * 0.7f, cy, cx - s * 0.25f, cy - s * 0.45f, iconPaint)
                canvas.drawLine(cx - s * 0.25f, cy - s * 0.45f, cx - s * 0.25f, cy + s * 0.45f, iconPaint)
                canvas.drawLine(cx - s * 0.25f, cy + s * 0.45f, cx - s * 0.7f, cy, iconPaint)
                canvas.drawLine(cx + s * 0.1f, cy, cx + s * 0.75f, cy, iconPaint)
            }
            is BlossomAction.BrightnessUp -> {
                canvas.drawCircle(cx, cy, s * 0.35f, iconPaint)
                for (a in 0 until 360 step 60) {
                    val rad = Math.toRadians(a.toDouble())
                    canvas.drawLine(cx + (cos(rad) * s * 0.55f).toFloat(), cy + (sin(rad) * s * 0.55f).toFloat(),
                        cx + (cos(rad) * s * 0.85f).toFloat(), cy + (sin(rad) * s * 0.85f).toFloat(), iconPaint)
                }
            }
            is BlossomAction.BrightnessDown -> {
                canvas.drawCircle(cx, cy, s * 0.35f, iconPaint)
                canvas.drawLine(cx - s * 0.75f, cy + s * 0.75f, cx + s * 0.75f, cy + s * 0.75f, iconPaint)
            }
            is BlossomAction.LaunchApp -> Unit
        }
    }

    private fun lerp(a: Float, b: Float, t: Float): Float = a + (b - a) * t
}
EOF
