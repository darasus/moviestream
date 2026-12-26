package dev.moviestream

import android.animation.ValueAnimator
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.*

/** Distances and velocities use dp so the drag and release match across screen densities. */
internal object FilmMotion {
    const val threshold = 98f
    const val rest = 111f
    const val rate = .012f

    fun height(distance: Float) = if (distance <= threshold) distance
        else threshold + 68f * (1f - exp(-(distance - threshold) / 68f))

    // Integral of the release speed easing toward the loop speed, starting on the dragged frame.
    fun playhead(distance: Float, velocity: Float, seconds: Float): Float {
        val speed = velocity.coerceIn(-1100f, 1100f) * rate
        return distance * rate + 1.12f * seconds + (speed - 1.12f) * .135f * (1f - exp(-seconds / .135f))
    }
}

internal class FilmPull(
    private val density: Float,
    private val scope: CoroutineScope,
    private val motion: Boolean,
    private val refresh: suspend () -> Boolean
) : NestedScrollConnection {
    var distance by mutableFloatStateOf(0f)
    var running by mutableStateOf(false)
    var result by mutableStateOf<Boolean?>(null)
    var completion by mutableFloatStateOf(0f)
    var height by mutableFloatStateOf(0f)
    var time by mutableFloatStateOf(0f)

    private fun drag(delta: Float): Offset {
        val before = distance
        distance = max(0f, before + delta / density)
        time = distance * FilmMotion.rate
        height = FilmMotion.height(distance)
        return Offset(0f, (distance - before) * density)
    }

    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
        if (!running && source == NestedScrollSource.UserInput && distance > 0 && available.y < 0)
            return drag(available.y)
        return Offset.Zero
    }

    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
        // Only consume the vertical drag left over after the grid reaches the top.
        if (!running && source == NestedScrollSource.UserInput && available.y > 0)
            return drag(available.y)
        return Offset.Zero
    }

    override suspend fun onPreFling(available: Velocity): Velocity {
        if (running || distance <= 0f) return Velocity.Zero
        running = true
        scope.launch { finish(available.y / density) }
        return Velocity(0f, available.y)
    }

    private suspend fun finish(velocity: Float) {
        try {
            if (distance >= FilmMotion.threshold) {
                val startHeight = height
                val updated = coroutineScope {
                    val request = async { refresh() }
                    if (motion) {
                        val start = withFrameNanos { it }
                        var seconds = 0f
                        while (!request.isCompleted || seconds < .55f) {
                            seconds = withFrameNanos { (it - start) / 1_000_000_000f }
                            time = FilmMotion.playhead(distance, velocity, seconds)
                            height = FilmMotion.rest + (startHeight - FilmMotion.rest) *
                                exp(-14f * seconds) * cos(13f * seconds)
                        }
                    } else height = FilmMotion.rest
                    request.await()
                }
                result = updated
                if (motion) Animatable(0f).animateTo(1f, tween(240)) { completion = value }
                else completion = 1f
                delay(400)
            }
            if (motion) Animatable(height).animateTo(0f, tween(280)) { this@FilmPull.height = value }
        } finally {
            height = 0f
            distance = 0f
            result = null
            completion = 0f
            running = false
        }
    }
}

@Composable
internal fun CatalogFrame(tv: Boolean, refresh: suspend () -> Boolean, header: @Composable () -> Unit,
                          content: @Composable () -> Unit) {
    if (tv) {
        content()
        return
    }
    val density = LocalDensity.current.density
    val scope = rememberCoroutineScope()
    val currentRefresh by rememberUpdatedState(refresh)
    val motion = ValueAnimator.areAnimatorsEnabled()
    val pull = remember(density, motion) {
        FilmPull(density, scope, motion) { currentRefresh() }
    }
    Column(Modifier.fillMaxSize().systemBarsPadding().imePadding()) {
        header()
        Column(Modifier.fillMaxSize().nestedScroll(pull)) {
            RefreshIndicator(pull, motion)
            content()
        }
    }
}

@Composable
private fun RefreshIndicator(pull: FilmPull, motion: Boolean) {
    if (pull.height <= 0f) return
    val armed = pull.distance >= FilmMotion.threshold
    val haptic = LocalHapticFeedback.current
    LaunchedEffect(armed) {
        if (armed && !pull.running) haptic.performHapticFeedback(HapticFeedbackType.GestureThresholdActivate)
    }
    val progress = (pull.distance / FilmMotion.threshold).coerceIn(0f, 1f)
    val colors = MaterialTheme.colorScheme
    val result = pull.result
    Box(Modifier.fillMaxWidth().height(pull.height.dp).clipToBounds(), contentAlignment = Alignment.Center) {
        Box(Modifier.offset(y = (-10 * progress).dp), contentAlignment = Alignment.Center) {
            if (pull.completion < 1f) {
                if (motion) Canvas(Modifier.widthIn(max = 430.dp).fillMaxWidth().height(84.dp).graphicsLayer {
                    alpha = 1f - pull.completion
                    scaleX = 1f - .9f * pull.completion
                }) {
                    val width = size.width / density / 2f
                    val time = pull.time
                    translate(center.x, center.y) {
                        scale(density, density, Offset.Zero) { filmWing(width, time, progress, 1f) }
                        scale(-density, density, Offset.Zero) { filmWing(width, time, progress, -1f) }
                    }
                }
                Image(painterResource(R.drawable.stream_mark), null, Modifier.size((24 + progress * 22).dp)
                    .graphicsLayer { alpha = 1f - pull.completion })
            }
            if (result != null) {
                Icon(if (result) Icons.Default.Check else Icons.Default.Warning, null, Modifier.size(36.dp)
                    .graphicsLayer {
                        alpha = pull.completion
                        scaleX = .65f + .35f * pull.completion
                        scaleY = scaleX
                    },
                    tint = if (result) colors.primary else colors.error)
            }
        }
        if (pull.height > 66f) {
            val label = when {
                result != null -> if (result) "Library updated" else "Refresh failed"
                pull.running && armed -> "Refreshing library…"
                armed -> "Release to refresh"
                else -> "Pull to refresh"
            }
            Text(label, Modifier.align(Alignment.BottomCenter).padding(bottom = 5.dp)
                .semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.labelMedium,
                color = colors.onSurfaceVariant)
        }
    }
}

private fun DrawScope.filmWing(width: Float, time: Float, progress: Float, side: Float) {
    if (width <= 30f) return
    val phase = time * 3.4f
    val start = 22f
    val end = start + (width - start) * (1f - (1f - progress).pow(1.32f))
    val colors = if (side < 0) listOf(Color(0xff9577ff), Color(0xff4286ff), Color(0xff34e5ff))
        else listOf(Color(0xffaf78ff), Color(0xffff5ab5), Color(0xffffad7e))
    val ink = Brush.horizontalGradient(colors + colors.last().copy(alpha = 0f), start, width)
    fun point(x: Float, edge: Float): Offset {
        val taper = ((x - start) / 38f).coerceIn(0f, 1f)
        val wave = 11 * sin((x - 30) * .044f - phase) + 5 * sin(x * .021f + phase * .65f)
        val thickness = 6 + 8 * sin(x / width * PI.toFloat()) + 3 * sin(x * .056f - phase + .9f)
        return Offset(x, (side * wave + edge * thickness) * taper * progress)
    }
    fun band(a: Float, b: Float, edge: Float) = Path().apply {
        moveTo(a, point(a, -edge).y)
        var x = a
        while (x < b) {
            x = min(b, x + 3f)
            lineTo(x, point(x, -edge).y)
        }
        lineTo(b, point(b, edge).y)
        while (x > a) {
            x = max(a, x - 3f)
            lineTo(x, point(x, edge).y)
        }
        close()
    }
    val strip = band(start, end, 1f)
    drawPath(strip, ink, alpha = .3f * progress)
    drawPath(strip, ink, style = Stroke(1.3f), alpha = progress)
    drawPath(band(start, end, 1.3f), ink, style = Stroke(.7f), alpha = .4f * progress)
    var x = (time * side * 62f) % 32f - 32f
    while (x < end) {
        if (x + 30 > start) {
            val frame = band(max(start, x), min(x + 30, end), .62f)
            drawPath(frame, ink, alpha = .36f * progress)
            drawPath(frame, ink, style = Stroke(.8f), alpha = progress)
            repeat(5) { hole ->
                val position = x + hole * 6.4f
                if (position in 32f..(end - 2f)) {
                    val half = Offset(1.5f, .8f)
                    drawRect(ink, point(position, -.82f) - half, Size(3f, 1.6f))
                    drawRect(ink, point(position, .82f) - half, Size(3f, 1.6f))
                }
            }
        }
        x += 32
    }
    for (i in 1..28) {
        val px = 28f + (i * 71.79f + time * side * 28 + 2010) % (width - 28)
        if (px >= end) continue
        val py = sin(i * 342.3f) * 33 + cos(i + phase) * 4
        drawCircle(ink, if (i % 6 == 0) 1.4f else .8f, Offset(px, py),
            alpha = (.6f + .35f * sin(i * 3 + phase)) * progress)
    }
}
