package dev.moviestream

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.unit.Velocity
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class FilmstripRefreshTest {
    @Test fun followsFingerThenResistsOverpull() {
        assertEquals(65f, FilmMotion.height(65f), .001f)
        assertEquals(FilmMotion.threshold, FilmMotion.height(FilmMotion.threshold), .001f)
        assertTrue(FilmMotion.height(120f) in FilmMotion.threshold..119f)
        assertTrue(FilmMotion.height(1000f) <= 166f)
    }

    @Test fun releaseKeepsFrameAndVelocityThenSettlesIntoLoop() {
        fun frame(t: Float) = FilmMotion.playhead(130f, 400f, t)
        assertEquals(130f * FilmMotion.rate, frame(0f), .0001f)
        assertEquals(400f * FilmMotion.rate, (frame(.001f) - frame(0f)) / .001f, .02f)
        assertEquals(1.12f, frame(3f) - frame(2f), .001f)
    }

    @Test fun reversingBelowThresholdCancelsWithoutRefreshing() = runBlocking {
        val pull = FilmPull(2f, this, false) { error("Unexpected refresh") }
        val drag = NestedScrollSource.UserInput
        assertEquals(Offset.Zero, pull.onPostScroll(Offset.Zero, Offset(0f, 300f), NestedScrollSource.SideEffect))
        assertEquals(Offset(0f, 260f), pull.onPostScroll(Offset.Zero, Offset(30f, 260f), drag))
        assertEquals(130f, pull.distance, .001f)
        pull.onPreScroll(Offset(0f, -120f), drag)
        assertEquals(70f * FilmMotion.rate, pull.time, .001f)
        pull.onPreFling(Velocity.Zero)
        coroutineContext.job.children.toList().joinAll()
        assertEquals(0f, pull.height, .001f)
        assertFalse(pull.running)
    }

    @Test fun oneRefreshAtThresholdEvenWithRepeatedRelease() = runBlocking {
        var requests = 0
        val pull = FilmPull(2f, this, false) { requests++; true }
        pull.onPostScroll(Offset.Zero, Offset(0f, FilmMotion.threshold * 2f), NestedScrollSource.UserInput)
        assertEquals(0, requests)
        assertEquals(Velocity(0f, 500f), pull.onPreFling(Velocity(120f, 500f)))
        assertEquals(Velocity.Zero, pull.onPreFling(Velocity(0f, 500f)))
        coroutineContext.job.children.toList().joinAll()
        assertEquals(1, requests)
        assertEquals(0f, pull.distance, .001f)
        assertFalse(pull.running)
    }
}
