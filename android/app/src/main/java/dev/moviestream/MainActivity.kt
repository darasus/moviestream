package dev.moviestream

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.nsd.NsdManager
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.SystemBarStyle
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.LifecycleResumeEffect
import coil.compose.AsyncImage
import kotlinx.coroutines.*

private val ocean = Color(0xff67e8fa)
private val ink = Color(0xff0a101d)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT))
        val tv = resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK == Configuration.UI_MODE_TYPE_TELEVISION
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = ocean, background = ink)) {
                Surface(Modifier.fillMaxSize()) { MovieStream(tv) }
            }
        }
    }
}

@Composable
private fun Modifier.highlight(): Modifier {
    var focused by remember { mutableStateOf(false) }
    return onFocusChanged { focused = it.hasFocus }
        .border(if (focused) 3.dp else 0.dp, if (focused) ocean else Color.Transparent, RoundedCornerShape(14.dp))
}

@Composable
private fun Modifier.remoteInput(tv: Boolean): Modifier {
    if (!tv) return this
    val focus = LocalFocusManager.current
    return onPreviewKeyEvent {
        when {
            it.type != KeyEventType.KeyDown -> false
            it.key == Key.DirectionUp -> focus.moveFocus(FocusDirection.Up)
            it.key == Key.DirectionDown -> focus.moveFocus(FocusDirection.Down)
            else -> false
        }
    }
}

@Composable
private fun MovieStream(tv: Boolean) {
    UpdatePrompt()
    val context = LocalContext.current
    val settings = remember { context.getSharedPreferences("library", Context.MODE_PRIVATE) }
    var base by remember { mutableStateOf(settings.getString("base", null)) }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val address = base
    if (address == null) {
        Connect(tv, busy, error) { target ->
            if (!busy) scope.launch {
                busy = true
                error = null
                try {
                    val api = Library(serverAddress(target))
                    val name = api.name()
                    settings.edit().putString("base", api.base).putString("name", name).apply()
                    base = api.base
                } catch (_: Exception) {
                    error = "Couldn’t connect. Check the address and make sure sharing is on."
                } finally { busy = false }
            }
        }
    } else {
        key(address) {
            Catalog(remember { Library(address) }, settings.getString("name", null) ?: "MovieStream", tv) {
                settings.edit().clear().apply()
                base = null
                error = null
            }
        }
    }
}

@Composable
private fun Connect(tv: Boolean, busy: Boolean, error: String?, connect: (String) -> Unit) {
    var address by rememberSaveable { mutableStateOf("") }
    var manual by rememberSaveable { mutableStateOf(!tv) }
    var nearby by remember { mutableStateOf(mapOf<String,String>()) }
    val context = LocalContext.current
    LifecycleResumeEffect(Unit) {
        val discovery = Discovery(context.getSystemService(NsdManager::class.java)) { nearby = it }
        discovery.start()
        onPauseOrDispose { discovery.stop() }
    }
    Image(painterResource(R.drawable.horizon), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    Box(Modifier.fillMaxSize().background(Brush.horizontalGradient(listOf(ink, ink.copy(alpha = 0.62f))))) {
        Column(Modifier.systemBarsPadding().imePadding().verticalScroll(rememberScrollState())
            .padding(if (tv) 40.dp else 24.dp).widthIn(max = 440.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text("▶  MovieStream", style = MaterialTheme.typography.titleLarge, color = ocean)
            Text("Connect to your library", style = MaterialTheme.typography.headlineLarge)
            Text("Choose a computer on your home network or enter its address.")
            nearby.forEach { (name, url) ->
                Button({ connect(url) }, Modifier.highlight(), enabled = !busy) { Text(name) }
            }
            if (!manual) {
                Button({ manual = true }, Modifier.highlight()) { Text("Enter address") }
            } else {
                OutlinedTextField(address, { address = it }, Modifier.fillMaxWidth().highlight().remoteInput(tv),
                    keyboardOptions = KeyboardOptions(showKeyboardOnFocus = !tv),
                    label = { Text("Server address") }, placeholder = { Text("192.168.1.20:8765") }, singleLine = true)
                Button({ connect(address) }, Modifier.highlight(), enabled = !busy && address.isNotBlank()) {
                    Text(if (busy) "Connecting…" else "Connect")
                }
            }
            if (error != null) Text(error, color = MaterialTheme.colorScheme.error)
        }
    }
}

@Composable
private fun Catalog(api: Library, name: String, tv: Boolean, disconnect: () -> Unit) {
    var movies by remember { mutableStateOf(emptyList<Movie>()) }
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var loading by remember { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    var filter by rememberSaveable { mutableStateOf("All") }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    fun reload() = scope.launch {
        loading = true
        try {
            movies = api.list()
            if (movies.none { it.id == selected }) selected = null
            error = null
        } catch (_: Exception) { error = "Can’t reach $name. Check your connection." }
        finally { loading = false }
    }
    LifecycleResumeEffect(api) {
        val task = scope.launch {
            PlayerActivity.awaitLastSave()
            reload()
        }
        onPauseOrDispose { task.cancel() }
    }
    val current = movies.find { it.id == selected }
    val padding = if (tv) 30.dp else 16.dp
    if (current != null) {
        BackHandler { selected = null }
        key(current.id) {
            Details(current, api, movies, padding, { selected = it }, { updated ->
                movies = movies.map { if (it.id == updated.id) updated else it }
            }) { movie ->
                context.startActivity(Intent(context, PlayerActivity::class.java)
                    .putExtra("base", api.base).putExtra("id", movie.id).putExtra("path", movie.stream)
                    .putExtra("start", (movie.position * 1000).toLong()).putExtra("duration", movie.duration))
                selected = null
            }
        }
        return
    }

    val continuing = movies.filter { it.position > 0 }.sortedByDescending { it.updated }
    val titles = movies.titles(query, filter)
    LazyVerticalGrid(GridCells.Adaptive(if (tv) 139.dp else 135.dp),
        Modifier.systemBarsPadding().imePadding(), contentPadding = PaddingValues(padding),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item(span = { GridItemSpan(maxLineSpan) }) {
            Column {
                Text(name, style = MaterialTheme.typography.headlineMedium)
                Row {
                    TextButton({ reload() }, Modifier.highlight(), enabled = !loading) { Text("Refresh") }
                    TextButton(disconnect, Modifier.highlight()) { Text("Disconnect") }
                }
                OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth().highlight().remoteInput(tv),
                    keyboardOptions = KeyboardOptions(showKeyboardOnFocus = !tv),
                    singleLine = true, placeholder = { Text("Search movies, shows or genres") })
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf("All", "Unwatched", "Watched").forEach { option ->
                        FilterChip(filter == option, { filter = option }, { Text(option) }, Modifier.highlight())
                    }
                }
                if (loading) LinearProgressIndicator()
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        }
        if (continuing.isNotEmpty() && query.isBlank() && filter == "All") {
            item(span = { GridItemSpan(maxLineSpan) }) { Text("Continue Watching", style = MaterialTheme.typography.titleLarge) }
            items(continuing, key = { "resume:" + it.id }) { m -> Poster(m, api, true) { selected = m.id } }
        }
        item(span = { GridItemSpan(maxLineSpan) }) {
            Text(if (titles.isEmpty() && !loading) "No titles found" else "Movies & Shows", style = MaterialTheme.typography.titleLarge)
        }
        items(titles, key = { it.id }) { m -> Poster(m, api, false) { selected = m.id } }
    }
}

@Composable
private fun Poster(m: Movie, api: Library, wide: Boolean, select: () -> Unit) {
    Column(Modifier.highlight().clip(RoundedCornerShape(14.dp)).clickable(onClick = select)
        .background(Color(0xff182336)).padding(6.dp)) {
        AsyncImage(api.base + (if (wide) m.backdrop else m.poster), null,
            Modifier.fillMaxWidth().aspectRatio(if (wide) 1.78f else 0.67f).clip(RoundedCornerShape(10.dp)),
            contentScale = ContentScale.Crop)
        if (wide && m.duration > 0) LinearProgressIndicator({ (m.position / m.duration).toFloat() })
        Text(m.name, Modifier.padding(top = 6.dp), maxLines = 1, style = MaterialTheme.typography.titleMedium)
        Text(if (m.seriesId.isNotBlank() && !wide && m.first) "Series" else m.subtitle,
            maxLines = 1, style = MaterialTheme.typography.bodySmall, color = Color.LightGray)
    }
}

@Composable
private fun Details(m: Movie, api: Library, movies: List<Movie>, inset: androidx.compose.ui.unit.Dp,
                    select: (String?) -> Unit, update: (Movie) -> Unit, play: (Movie) -> Unit) {
    var pending by rememberSaveable { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    var active by remember { mutableStateOf(false) }
    LifecycleResumeEffect(Unit) {
        active = true
        onPauseOrDispose { active = false }
    }
    LaunchedEffect(pending, active) {
        if (!pending || !active) return@LaunchedEffect
        try {
            var next = api.prepare(m.id)
            while (isActive) {
                update(next)
                if (next.ready) { pending = false; play(next); break }
                if (next.status == "failed") { pending = false; break }
                delay(2000)
                next = api.movie(m.id)
            }
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { pending = false; error = "Unable to prepare this title." }
    }
    LazyColumn(Modifier.systemBarsPadding(), contentPadding = PaddingValues(inset),
               verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item { TextButton({ select(null) }, Modifier.highlight()) { Text("‹  Library") } }
        item {
            Text(m.name, style = MaterialTheme.typography.headlineMedium)
            Text(m.subtitle, color = Color.LightGray)
        }
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button({
                    error = null
                    if (m.ready) play(m) else pending = !pending
                }, Modifier.highlight()) {
                    Text(when {
                        pending -> "Cancel Autoplay"
                        !m.ready -> "Play When Ready"
                        m.position > 0 -> "Resume"
                        else -> "Play"
                    })
                }
                TextButton({
                    scope.launch {
                        try {
                            if (m.watched) api.clear(m.id) else api.save(m.id, 0.0, m.duration, true)
                            update(api.movie(m.id))
                        } catch (_: Exception) { error = "Couldn’t update watch history." }
                    }
                }, Modifier.highlight()) { Text(if (m.watched) "Mark Unwatched" else "Mark Watched") }
            }
            if (m.position > 0 && m.ready) TextButton({
                scope.launch {
                    try { api.clear(m.id); play(m.copy(position = 0.0)) }
                    catch (_: Exception) { error = "Couldn’t clear progress." }
                }
            }, Modifier.highlight()) { Text("Start Over") }
            if (m.status in listOf("preparing", "queued")) Text("${m.status} · ${(m.progress * 100).toInt()}%")
            (error ?: m.error).takeIf { it.isNotBlank() }?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
        if (m.seriesId.isNotEmpty()) {
            items(movies.filter { it.seriesId == m.seriesId }.sortedBy { it.label }) { episode ->
                OutlinedButton({ select(episode.id) }, Modifier.fillMaxWidth().highlight(),
                    enabled = episode.id != m.id) { Text(episode.label + if (episode.watched) " ✓" else "") }
            }
        }
        item {
            AsyncImage(api.base + m.backdrop, null, Modifier.fillMaxWidth().aspectRatio(1.78f)
                .clip(RoundedCornerShape(16.dp)), contentScale = ContentScale.Crop)
        }
        if (m.overview.isNotEmpty()) item { Text(m.overview) }
    }
}
