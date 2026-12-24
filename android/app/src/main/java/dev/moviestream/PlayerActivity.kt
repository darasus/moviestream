package dev.moviestream

import android.os.Bundle
import android.view.WindowManager
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.enableEdgeToEdge
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.lifecycleScope
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.*

class PlayerActivity : ComponentActivity() {
    private lateinit var view: PlayerView
    private var player: ExoPlayer? = null
    private var monitor: Job? = null
    private var position = 0L
    private var play = true
    private var completed = false
    private val api by lazy { Library(requireNotNull(intent.getStringExtra("base"))) }
    private val id by lazy { requireNotNull(intent.getStringExtra("id")) }

    @androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        position = savedInstanceState?.getLong("position") ?: intent.getLongExtra("start", 0)
        view = PlayerView(this)
        view.setShowSubtitleButton(true)
        setContentView(view)
        WindowCompat.getInsetsController(window, view).hide(WindowInsetsCompat.Type.systemBars())
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        view.requestFocus()
    }

    override fun onStart() {
        super.onStart()
        val p = ExoPlayer.Builder(this).build()
        player = p
        view.player = p
        p.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_ENDED && !completed) {
                    completed = true
                    report(p, true)
                    finish()
                }
            }

            override fun onPlayerError(error: PlaybackException) {
                Toast.makeText(this@PlayerActivity, "Playback failed · " + error.errorCodeName, Toast.LENGTH_LONG).show()
                finish()
            }
        })
        p.setMediaItem(MediaItem.fromUri(api.base + intent.getStringExtra("path")), position)
        p.prepare()
        p.playWhenReady = play
        monitor = lifecycleScope.launch {
            while (isActive) {
                delay(5000)
                if (p.isPlaying && write?.isActive != true) report(p)
            }
        }
    }

    private fun report(p: Player, ended: Boolean = false) {
        val seconds = p.currentPosition / 1000.0
        if (!ended && (seconds < 15 || completed)) return
        val duration = (p.duration / 1000.0).takeIf { it > 0 } ?: intent.getDoubleExtra("duration", 0.0)
        val previous = write
        val library = api
        val movie = id
        // The last update must survive dismissal and arrive after earlier position writes.
        write = saves.launch {
            previous?.join()
            runCatching { library.save(movie, seconds, duration, ended) }
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putLong("position", player?.currentPosition ?: position)
        super.onSaveInstanceState(outState)
    }

    override fun onStop() {
        monitor?.cancel()
        player?.let {
            position = it.currentPosition
            play = it.playWhenReady
            report(it)
            view.player = null
            it.release()
        }
        player = null
        super.onStop()
    }

    companion object {
        private var write: Job? = null
        suspend fun awaitLastSave() { write?.join() }
        private val saves = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    }
}
