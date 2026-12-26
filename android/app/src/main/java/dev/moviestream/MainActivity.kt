package dev.moviestream

import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.nsd.NsdManager
import android.os.Bundle
import android.os.Build
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ExitToApp
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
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
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.compose.LifecycleResumeEffect
import coil.compose.AsyncImage
import kotlinx.coroutines.*

private val ink = Color(0xff0a101d)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val tv = resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK == Configuration.UI_MODE_TYPE_TELEVISION
        setContent {
            val dark = isSystemInDarkTheme() || tv
            val colors = when {
                tv -> darkColorScheme(primary = Color.White, onPrimary = ink, background = ink, surface = ink,
                    primaryContainer = Color(0xff35465c), onPrimaryContainer = Color.White,
                    surfaceContainer = Color(0xff182233), surfaceContainerHigh = Color(0xff222e42),
                    secondaryContainer = Color(0xff29374d), onSecondaryContainer = Color.White,
                    onSurface = Color.White, onSurfaceVariant = Color(0xffc7cfdd))
                Build.VERSION.SDK_INT >= 31 -> if (dark) dynamicDarkColorScheme(this) else dynamicLightColorScheme(this)
                dark -> darkColorScheme()
                else -> lightColorScheme()
            }
            MaterialTheme(colorScheme = colors) {
                Surface(Modifier.fillMaxSize()) { MovieStream(tv) }
            }
        }
    }
}

@Composable
private fun Modifier.highlight(shape: Shape = CircleShape): Modifier {
    var focused by remember { mutableStateOf(false) }
    val outline = onFocusChanged { focused = it.hasFocus }
    if (!focused) return outline
    // Separate the focus ring from light controls as well as dark backgrounds.
    return outline.border(3.dp, MaterialTheme.colorScheme.primary, shape)
        .border(5.dp, MaterialTheme.colorScheme.surface, shape)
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
    var serverName by remember { mutableStateOf(settings.getString("name", null) ?: "MovieStream") }
    val address = base
    fun connected(api: Library, name: String) {
        settings.edit().putString("base", api.base).putString("name", name).apply()
        serverName = name
        base = api.base
    }
    if (address == null) {
        Connect(tv, connected = ::connected)
    } else {
        key(address) {
            Catalog(remember { Library(address) }, serverName,
                tv, ::connected) {
                settings.edit().clear().apply()
                base = null
            }
        }
    }
}

@Composable
internal fun PrivacyPolicy(compact: Boolean = false) {
    var visible by rememberSaveable { mutableStateOf(false) }
    if (compact) {
        IconButton({ visible = true }, Modifier.highlight()) {
            Icon(Icons.Default.Info, "Privacy policy")
        }
    } else {
        TextButton({ visible = true }, Modifier.highlight()) { Text("Privacy policy") }
    }
    if (!visible) return
    val scroll = rememberScrollState()
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = { visible = false },
        modifier = Modifier.onPreviewKeyEvent { event ->
            val direction = when (event.key) {
                Key.DirectionDown -> 1
                Key.DirectionUp -> -1
                else -> return@onPreviewKeyEvent false
            }
            if (event.type != KeyEventType.KeyDown || scroll.maxValue == 0) return@onPreviewKeyEvent false
            scope.launch { scroll.scrollTo(scroll.value + direction * scroll.viewportSize / 2) }
            true
        },
        title = { Text("Privacy policy") },
        text = {
            Column(Modifier.verticalScroll(scroll), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("MovieStream · Darasus B.V.")
                Text("MovieStream finds computers on your local network and remembers the server name and address on this device. Choose Disconnect to forget them. Use a trusted network because local HTTP streams are unencrypted.")
                Text("Your server receives your network address and playback requests. It stores watch history and resume positions, which other people using the library may see. Ask the server owner to remove that history. Uninstalling this app leaves the server’s records in place.")
                Text("Darasus does not receive your videos, titles or viewing history. The desktop server may send a license key and pseudonymous device and session codes to Darasus to manage device limits. The app has no ads or analytics.")
                Text("The direct APK checks GitHub for updates. Google Play handles updates for the Play edition.")
                Text("Questions or deletion requests: hey@darasus.com\ngetmoviestream.com/privacy.html")
            }
        },
        confirmButton = {
            TextButton({ visible = false }, Modifier.highlight()) { Text("Close") }
        }
    )
}

@Composable
private fun Connect(tv: Boolean, cancel: (() -> Unit)? = null, connected: (Library, String) -> Unit) {
    val scope = rememberCoroutineScope()
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    fun connect(target: String) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                val api = Library(serverAddress(target))
                connected(api, api.name())
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                error = "Couldn’t connect. Check the address and make sure sharing is on."
            } finally { busy = false }
        }
    }
    var address by rememberSaveable { mutableStateOf("") }
    var manual by rememberSaveable { mutableStateOf(!tv) }
    var nearby by remember { mutableStateOf(mapOf<String,String>()) }
    val context = LocalContext.current
    LifecycleResumeEffect(Unit) {
        val discovery = Discovery(context.getSystemService(NsdManager::class.java)) { nearby = it }
        discovery.start()
        onPauseOrDispose { discovery.stop() }
    }
    val scheme = MaterialTheme.colorScheme
    Image(painterResource(R.drawable.horizon), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    val backdrop = if (tv) Brush.horizontalGradient(0f to ink, .43f to ink.copy(alpha = .76f), 1f to Color.Transparent)
        else Brush.verticalGradient(0f to scheme.surface.copy(alpha = .28f), .38f to scheme.surface, 1f to scheme.surface)
    Box(Modifier.fillMaxSize().background(backdrop),
        contentAlignment = if (tv) Alignment.CenterStart else Alignment.Center) {
        Column(Modifier.systemBarsPadding().imePadding().verticalScroll(rememberScrollState())
            .padding(horizontal = if (tv) 48.dp else 24.dp, vertical = 32.dp).widthIn(max = 440.dp)
            .then(if (tv) Modifier else Modifier.background(scheme.surfaceContainer, MaterialTheme.shapes.extraLarge).padding(24.dp)),
            verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Image(painterResource(R.drawable.mark), null, Modifier.size(36.dp).clip(RoundedCornerShape(10.dp)))
                Text("MovieStream", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            }
            Text(if (cancel == null) "Connect to your library" else "Switch server", style = MaterialTheme.typography.headlineLarge,
                fontWeight = FontWeight.SemiBold, letterSpacing = (-0.6).sp)
            Text("Choose a computer on your home network or enter its address.", color = scheme.onSurfaceVariant)
            val action = (if (tv) Modifier else Modifier.fillMaxWidth()).heightIn(min = 48.dp)
            nearby.forEach { (name, url) ->
                FilledTonalButton({ connect(url) }, action.highlight(), enabled = !busy) { Text(name) }
            }
            if (!manual) {
                Button({ manual = true }, action.highlight()) { Text("Enter address") }
            } else {
                OutlinedTextField(address, { address = it }, Modifier.fillMaxWidth().remoteInput(tv),
                    shape = MaterialTheme.shapes.medium,
                    keyboardOptions = KeyboardOptions(showKeyboardOnFocus = !tv),
                    label = { Text("Server address") }, placeholder = { Text("192.168.1.20:8765") }, singleLine = true)
                Button({ connect(address) }, action.highlight(), enabled = !busy && address.isNotBlank()) {
                    Text(if (busy) "Connecting…" else "Connect")
                }
            }
            error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            if (cancel == null) PrivacyPolicy()
        }
        if (cancel != null) {
            FilledTonalIconButton(cancel, Modifier.align(Alignment.TopEnd).systemBarsPadding().padding(12.dp)) {
                Icon(Icons.Default.Close, "Cancel server switch")
            }
        }
    }
}

@Composable
private fun Catalog(api: Library, name: String, tv: Boolean,
                    connected: (Library, String) -> Unit, disconnect: () -> Unit) {
    var movies by remember { mutableStateOf(emptyList<Movie>()) }
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var loading by remember { mutableStateOf(false) }
    var query by rememberSaveable { mutableStateOf("") }
    var filter by rememberSaveable { mutableStateOf("All") }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var lastRefresh by remember { mutableLongStateOf(0L) }
    var settingsOpen by rememberSaveable { mutableStateOf(false) }
    var switching by rememberSaveable { mutableStateOf(false) }
    var request by remember { mutableStateOf<Deferred<Boolean>?>(null) }
    fun reload(): Deferred<Boolean> {
        request?.takeIf { it.isActive }?.let { return it }
        loading = true
        return scope.async {
            try {
                movies = api.list()
                if (movies.none { it.id == selected }) selected = null
                lastRefresh = System.currentTimeMillis()
                error = null
                true
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                error = "Can’t reach $name. Check your connection."
                false
            } finally { loading = false }
        }.also { request = it }
    }
    LifecycleResumeEffect(api) {
        val task = scope.launch {
            PlayerActivity.awaitLastSave()
            reload()
        }
        onPauseOrDispose { task.cancel() }
    }
    val padding = if (tv) 36.dp else 16.dp
    val grid = rememberLazyGridState()
    val resumeRow = rememberLazyListState()
    var searchOpen by rememberSaveable { mutableStateOf(false) }
    fun play(movie: Movie) {
        context.startActivity(Intent(context, PlayerActivity::class.java)
            .putExtra("base", api.base).putExtra("id", movie.id).putExtra("path", movie.stream)
            .putExtra("start", (movie.position * 1000).toLong()).putExtra("duration", movie.duration))
        selected = null
    }
    LaunchedEffect(query, if (tv) filter else null, searchOpen) { grid.scrollToItem(0) }
    var returnTo by rememberSaveable { mutableStateOf<String?>(null) }
    fun openCard(movie: Movie, wide: Boolean) {
        if (tv) returnTo = if (wide) "continue:" + movie.id else movie.id
        selected = movie.id
    }
    val current = movies.find { it.id == selected }
    if (current != null) {
        BackHandler { selected = null }
        key(current.id) {
            Details(current, api, movies, padding, tv, { selected = it }, { updated ->
                movies = movies.map { if (it.id == updated.id) updated else it }
            }, ::play)
        }
        return
    }

    if (!tv && settingsOpen) {
        BackHandler { settingsOpen = false }
        LibrarySettings(name, api.base, movies.titles("", "All").size, lastRefresh, loading, error,
            back = { settingsOpen = false }, switch = { switching = true },
            disconnect = disconnect, refresh = { reload() })
        if (switching) {
            val cancel = { switching = false }
            Dialog(onDismissRequest = cancel,
                properties = DialogProperties(usePlatformDefaultWidth = false)) {
                Surface(Modifier.fillMaxSize()) {
                    Connect(false, cancel) { next, serverName ->
                        switching = false
                        settingsOpen = false
                        if (next.base == api.base) reload()
                        connected(next, serverName)
                    }
                }
            }
        }
        return
    }

    val continuing = movies.filter { it.position > 0 }.sortedByDescending { it.updated }
    val titles = movies.titles(query, filter)
    val browse = query.isBlank() && filter == "All"
    val showShelves = !searchOpen && (!tv || browse)
    val featured = if (showShelves) {
        val all = if (browse) titles else movies.titles("", "All")
        (continuing.asSequence() + all.asSequence()).distinctBy { it.id }.take(5).toList()
    } else emptyList()
    val scheme = MaterialTheme.colorScheme
    val mainAction = remember { FocusRequester() }
    fun closeSearch() {
        query = ""
        searchOpen = false
    }
    BackHandler(enabled = searchOpen || !browse) {
        if (!searchOpen || tv) filter = "All"
        closeSearch()
    }
    CatalogFrame(tv, refresh = { reload().await() }, header = {
        LibraryHeader(searchOpen, query, onQuery = { query = it }, openSearch = { searchOpen = true },
            closeSearch = ::closeSearch, settings = { settingsOpen = true })
    }) {
        LazyVerticalGrid(GridCells.Adaptive(if (tv) 138.dp else 136.dp), state = grid,
            modifier = if (tv) Modifier.fillMaxSize().systemBarsPadding().imePadding() else Modifier.fillMaxSize(),
            contentPadding = PaddingValues(bottom = padding, start = padding, end = padding),
            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
            if (tv || error != null || featured.isNotEmpty() || (loading && movies.isEmpty())) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Column {
                        if (tv) {
                            TvHeader(name, loading, searchOpen, query, mainAction.takeIf { featured.isNotEmpty() },
                                toggleSearch = { if (searchOpen) closeSearch() else searchOpen = true },
                                onQuery = { query = it }, refresh = { reload() }, disconnect = disconnect)
                        }
                        if (loading && (tv || movies.isEmpty())) LinearProgressIndicator(Modifier.fillMaxWidth())
                        error?.let { Text(it, color = scheme.error) }
                        if (featured.isNotEmpty()) {
                            Spacer(Modifier.height(if (tv) 12.dp else 8.dp))
                            Spotlight(featured, api, tv, mainAction, ::play) { selected = it.id }
                        }
                        if (tv && (!browse || searchOpen)) WatchFilters(filter, tv) { filter = it }
                    }
                }
            }
            if (continuing.isNotEmpty() && showShelves) {
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        SectionTitle("Continue watching")
                        LazyRow(state = resumeRow, horizontalArrangement = Arrangement.spacedBy(12.dp),
                            contentPadding = PaddingValues(vertical = 5.dp, horizontal = if (tv) 5.dp else 0.dp)) {
                            items(continuing, key = { it.id }) { movie ->
                                Poster(movie, api, wide = true, tv, Modifier.width(if (tv) 208.dp else 240.dp),
                                    restore = returnTo == "continue:" + movie.id, restored = { returnTo = null }) {
                                    openCard(movie, wide = true)
                                }
                            }
                        }
                    }
                }
            }
            item(span = { GridItemSpan(maxLineSpan) }) {
                Column {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (tv) 24.dp else 10.dp)) {
                        SectionTitle(when {
                            titles.isEmpty() && !loading -> "No titles found"
                            query.isNotBlank() || (!tv && searchOpen) -> "Search results"
                            else -> "Movies & shows"
                        })
                        if (!tv && titles.isNotEmpty()) Text(titles.size.toString(),
                            style = MaterialTheme.typography.titleMedium, color = scheme.onSurfaceVariant)
                        if (tv && browse && !searchOpen) WatchFilters(filter, tv) { filter = it }
                    }
                    if (!tv) WatchFilters(filter, tv) { filter = it }
                    if (titles.isEmpty() && !loading && error == null) {
                        Text(if (movies.isEmpty()) "Add videos to the shared folder, then refresh your library."
                            else "Try another title or watch status.", color = scheme.onSurfaceVariant)
                    }
                }
            }
            items(titles, key = { it.id }) { m ->
                Poster(m, api, wide = false, tv, restore = returnTo == m.id, restored = { returnTo = null }) {
                    openCard(m, wide = false)
                }
            }
        }
    }
}

@Composable
private fun TvHeader(name: String, loading: Boolean, searchOpen: Boolean, query: String,
                     mainAction: FocusRequester?, toggleSearch: () -> Unit, onQuery: (String) -> Unit,
                     refresh: () -> Unit, disconnect: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Row(Modifier.fillMaxWidth().padding(top = 8.dp).heightIn(min = 58.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Image(painterResource(R.drawable.mark), null, Modifier.size(32.dp).clip(RoundedCornerShape(8.dp)))
        Column(Modifier.weight(1f).padding(start = 6.dp)) {
            Text("MovieStream", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis, letterSpacing = (-0.4).sp)
            if (name != "MovieStream") Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis,
                style = MaterialTheme.typography.labelMedium, color = scheme.onSurfaceVariant)
        }
        FilledTonalButton(toggleSearch, Modifier.focusProperties {
            if (mainAction != null) down = mainAction
        }.highlight()) {
            Icon(if (searchOpen) Icons.Default.Close else Icons.Default.Search, null)
            Spacer(Modifier.width(8.dp))
            Text(if (searchOpen) "Close search" else "Search")
        }
        IconButton(refresh, Modifier.highlight(), enabled = !loading) {
            Icon(Icons.Default.Refresh, "Refresh library")
        }
        PrivacyPolicy(compact = true)
        IconButton(disconnect, Modifier.highlight()) {
            Icon(Icons.AutoMirrored.Filled.ExitToApp, "Disconnect")
        }
    }
    if (searchOpen) {
        val focusSearch = remember { FocusRequester() }
        TextField(query, onQuery, Modifier.fillMaxWidth().padding(top = 8.dp)
            .focusRequester(focusSearch).remoteInput(true), shape = CircleShape,
            leadingIcon = { Icon(Icons.Default.Search, null) },
            trailingIcon = if (query.isBlank()) null else {{
                IconButton({ onQuery("") }) { Icon(Icons.Default.Close, "Clear search") }
            }},
            colors = TextFieldDefaults.colors(
                focusedContainerColor = scheme.surfaceContainerHigh, unfocusedContainerColor = scheme.surfaceContainer,
                focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent),
            keyboardOptions = KeyboardOptions(showKeyboardOnFocus = false),
            singleLine = true, placeholder = { Text("Search movies, shows or genres", maxLines = 1) })
        LaunchedEffect(Unit) { focusSearch.requestFocus() }
    }
}

@Composable
private fun Spotlight(movies: List<Movie>, api: Library, tv: Boolean, mainAction: FocusRequester,
                      play: (Movie) -> Unit, details: (Movie) -> Unit) {
    var page by rememberSaveable { mutableIntStateOf(0) }
    val index = page.coerceIn(movies.indices)
    val movie = movies[index]
    val wide = tv || LocalWindowInfo.current.containerSize.width >= with(LocalDensity.current) { 650.dp.roundToPx() }
    val shape = RoundedCornerShape(if (tv) 18.dp else 26.dp)
    Box(Modifier.fillMaxWidth().clip(shape).background(ink).border(1.dp, Color.White.copy(alpha = .12f), shape)) {
        Crossfade(movie.backdrop, Modifier.matchParentSize(), label = "Featured artwork") { path ->
            AsyncImage(api.base + path, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop,
                alignment = if (wide) Alignment.Center else Alignment.CenterEnd)
        }
        if (wide) Box(Modifier.matchParentSize().background(Brush.horizontalGradient(
            0f to ink.copy(alpha = .96f), .46f to ink.copy(alpha = .74f), .82f to Color.Transparent)))
        Box(Modifier.matchParentSize().background(Brush.verticalGradient(
            0f to Color.Transparent, .32f to ink.copy(alpha = if (wide) 0f else .24f), 1f to ink.copy(alpha = .96f))))
        Column(Modifier.align(Alignment.BottomStart).fillMaxWidth(if (wide) .68f else 1f)
            .heightIn(min = if (tv) 234.dp else if (wide) 364.dp else 316.dp)
            .padding(horizontal = if (wide) 26.dp else 18.dp, vertical = if (wide) 20.dp else 16.dp)
            .padding(top = if (tv) 0.dp else 46.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.Bottom)) {
            if (tv) Text(movie.timeLeft ?: movie.label.ifBlank { if (movie.watched) "Watched" else "Featured" },
                color = Color.White, style = MaterialTheme.typography.labelLarge,
                modifier = Modifier.background(Color.Black.copy(alpha = .46f), CircleShape).padding(horizontal = 10.dp, vertical = 4.dp))
            Text(movie.name, color = Color.White, fontWeight = FontWeight.Bold, letterSpacing = (-.8).sp,
                style = if (wide) MaterialTheme.typography.headlineLarge else MaterialTheme.typography.headlineMedium,
                maxLines = if (tv) 1 else 2, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                if (!tv && movie.rating != null) {
                    Icon(Icons.Default.Star, "Rating", Modifier.size(16.dp), tint = Color(0xffffce46))
                    Text("%.1f".format(movie.rating), Modifier.padding(end = 6.dp),
                        style = MaterialTheme.typography.bodyMedium, color = Color.White)
                }
                if (movie.subtitle.isNotBlank()) Text(movie.subtitle, color = Color.White.copy(alpha = .9f),
                    style = MaterialTheme.typography.bodyMedium, maxLines = if (tv) 1 else 2, overflow = TextOverflow.Ellipsis)
            }
            if (wide && movie.overview.isNotBlank()) Text(movie.overview,
                modifier = if (tv) Modifier else Modifier.widthIn(max = 480.dp), color = Color.White.copy(alpha = .8f),
                style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (!tv && movie.timeLeft != null) {
                Row(Modifier.padding(vertical = 4.dp).widthIn(max = 320.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    WatchTrack(movie.fraction ?: 0f, Modifier.weight(1f))
                    Text(movie.timeLeft.orEmpty(), Modifier.padding(start = 12.dp),
                        style = MaterialTheme.typography.labelMedium, color = Color.White)
                }
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.padding(top = 4.dp)) {
                if (movie.ready) Button({ play(movie) }, Modifier.focusRequester(mainAction).highlight()
                    .heightIn(min = if (tv) 40.dp else 48.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = Color.White, contentColor = ink)) {
                    Icon(Icons.Default.PlayArrow, null)
                    Spacer(Modifier.width(6.dp))
                    Text(if (movie.position > 0) "Resume" else "Play")
                }
                FilledTonalButton({ details(movie) },
                    (if (movie.ready) Modifier else Modifier.focusRequester(mainAction)).highlight()
                        .heightIn(min = if (tv) 40.dp else 48.dp),
                    colors = ButtonDefaults.filledTonalButtonColors(containerColor = Color.White.copy(alpha = .18f), contentColor = Color.White)) {
                    Icon(Icons.Default.Info, null, Modifier.size(19.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("More info")
                }
            }
        }
        if (movies.size > 1) {
            Row(Modifier.align(if (tv) Alignment.BottomEnd else Alignment.TopEnd)
                .padding(if (wide) 20.dp else 10.dp).background(Color.Black.copy(alpha = .52f), CircleShape),
                verticalAlignment = Alignment.CenterVertically) {
                IconButton({ page = (index + movies.size - 1) % movies.size }, Modifier.highlight()) {
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, "Previous title", tint = Color.White)
                }
                Text("${index + 1} / ${movies.size}", style = MaterialTheme.typography.labelMedium, color = Color.White)
                IconButton({ page = (index + 1) % movies.size }, Modifier.highlight()) {
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, "Next title", tint = Color.White)
                }
            }
        }
    }
}

@Composable
private fun WatchTrack(fraction: Float, modifier: Modifier = Modifier) {
    Box(modifier.fillMaxWidth().height(4.dp).clip(CircleShape).background(Color.White.copy(alpha = .35f))) {
        Box(Modifier.fillMaxWidth(fraction).fillMaxHeight().background(Color.White, CircleShape))
    }
}

@Composable
private fun WatchFilters(filter: String, tv: Boolean, onChange: (String) -> Unit) {
    val chips: @Composable () -> Unit = {
        listOf("All", "In progress", "Unwatched", "Watched").forEach { option ->
            FilterChip(filter == option, { onChange(option) }, { Text(option) }, Modifier.highlight(CircleShape), shape = CircleShape,
                leadingIcon = if (filter != option) null else {{
                    Icon(Icons.Default.Check, null, Modifier.size(FilterChipDefaults.IconSize))
                }})
        }
    }
    if (tv) {
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) { chips() }
    } else {
        FlowRow(Modifier.padding(top = 6.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) { chips() }
    }
}

@Composable
private fun SectionTitle(title: String) {
    Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold, letterSpacing = (-0.35).sp)
}

@Composable
private fun Poster(m: Movie, api: Library, wide: Boolean, tv: Boolean, modifier: Modifier = Modifier,
                   restore: Boolean, restored: () -> Unit, select: () -> Unit) {
    val focus = remember { FocusRequester() }
    if (restore) LaunchedEffect(Unit) {
        focus.requestFocus()
        restored()
    }
    val colors = MaterialTheme.colorScheme
    val shape = if (tv) MaterialTheme.shapes.medium else MaterialTheme.shapes.large
    var focused by remember { mutableStateOf(false) }
    val scale by animateFloatAsState(if (tv && focused) 1.035f else 1f, label = "Card focus")
    val container = if (focused) colors.primaryContainer else colors.surfaceContainer
    val foreground = if (focused) colors.onPrimaryContainer else colors.onSurface
    Card(onClick = select, shape = shape,
        colors = CardDefaults.cardColors(containerColor = container, contentColor = foreground),
        border = if (focused) BorderStroke(3.dp, colors.primary) else null,
        modifier = modifier.focusRequester(focus).graphicsLayer { scaleX = scale; scaleY = scale }
            .onFocusChanged { focused = it.hasFocus }) {
        Box(Modifier.background(colors.surfaceContainerHigh)) {
            AsyncImage(api.base + (if (wide) m.backdrop else m.poster), null,
                Modifier.fillMaxWidth().aspectRatio(if (wide) 16f / 9f else 2f / 3f),
                contentScale = ContentScale.Crop)
            if (wide && m.timeLeft != null) {
                Row(Modifier.align(Alignment.BottomStart).fillMaxWidth()
                    .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = .86f))))
                    .padding(start = 10.dp, top = 18.dp, bottom = 15.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Default.PlayArrow, null, tint = Color.White, modifier = Modifier.size(19.dp))
                    Text(m.timeLeft.orEmpty(), color = Color.White, style = MaterialTheme.typography.labelMedium)
                }
            }
            val fraction = m.fraction
            if (fraction != null && (wide || m.seriesId.isBlank())) {
                WatchTrack(fraction, Modifier.align(Alignment.BottomCenter).padding(horizontal = 10.dp, vertical = 6.dp))
            } else if (m.watched) {
                Icon(Icons.Default.Check, "Watched", Modifier.align(Alignment.TopEnd).padding(8.dp)
                    .background(colors.primary, CircleShape).padding(4.dp).size(16.dp), tint = colors.onPrimary)
            }
        }
        Column(Modifier.padding(horizontal = if (wide) 14.dp else 10.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(m.name, maxLines = 1, overflow = TextOverflow.Ellipsis,
                style = if (wide) MaterialTheme.typography.titleMedium else MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold)
            val caption = when {
                m.seriesId.isNotBlank() && !wide && m.first -> "Series"
                m.label.isNotBlank() -> m.label
                else -> m.details.split(" · ").take(2).joinToString(" · ")
            }
            Text(caption,
                maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall,
                color = if (focused) colors.onPrimaryContainer else colors.onSurfaceVariant)
        }
    }
}

@Composable
private fun Details(m: Movie, api: Library, movies: List<Movie>, inset: Dp, tv: Boolean,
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
    val playFocus = remember { FocusRequester() }
    var focusOnOpen by remember { mutableStateOf(tv) }
    LazyColumn(Modifier.systemBarsPadding(), contentPadding = PaddingValues(horizontal = inset, vertical = 16.dp),
               verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item {
            TextButton({ select(null) }, Modifier.highlight()) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, null)
                Spacer(Modifier.width(8.dp))
                Text("Library")
            }
        }
        item {
            Box(Modifier.fillMaxWidth().clip(if (tv) MaterialTheme.shapes.large else MaterialTheme.shapes.extraLarge)
                .background(ink)) {
                Spacer(if (tv) Modifier.height(220.dp) else Modifier.fillMaxWidth().heightIn(max = 420.dp).aspectRatio(1.48f))
                AsyncImage(api.base + m.backdrop, null, Modifier.matchParentSize(), contentScale = ContentScale.Crop)
                Box(Modifier.matchParentSize().background(Brush.verticalGradient(
                    .15f to Color.Transparent, .58f to Color.Black.copy(alpha = .36f), 1f to Color.Black.copy(alpha = .94f))))
                Column(Modifier.align(Alignment.BottomStart).padding(if (tv) 26.dp else 20.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(m.name, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold,
                        color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Text(m.subtitle, style = MaterialTheme.typography.bodyMedium, color = Color.White.copy(alpha = .88f))
                    m.timeLeft?.let { left ->
                        Row(Modifier.padding(top = 10.dp).widthIn(max = 350.dp), verticalAlignment = Alignment.CenterVertically) {
                            WatchTrack(m.fraction ?: 0f, Modifier.weight(1f))
                            Text(left, Modifier.padding(start = 12.dp), style = MaterialTheme.typography.labelMedium, color = Color.White)
                        }
                    }
                }
            }
        }
        item {
            if (focusOnOpen) LaunchedEffect(Unit) {
                playFocus.requestFocus()
                focusOnOpen = false
            }
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Button({
                    error = null
                    if (m.ready) play(m) else pending = !pending
                }, Modifier.focusRequester(playFocus).highlight()) {
                    Icon(Icons.Default.PlayArrow, null)
                    Spacer(Modifier.width(6.dp))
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
                if (m.position > 0 && m.ready) TextButton({
                    scope.launch {
                        try { api.clear(m.id); play(m.copy(position = 0.0)) }
                        catch (_: Exception) { error = "Couldn’t clear progress." }
                    }
                }, Modifier.highlight()) { Text("Start Over") }
            }
            if (m.status in listOf("preparing", "queued")) Text("${m.status} · ${(m.progress * 100).toInt()}%")
            (error ?: m.error).takeIf { it.isNotBlank() }?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
        if (m.overview.isNotBlank()) item {
            Text(m.overview, Modifier.widthIn(max = 640.dp), style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (m.seriesId.isNotEmpty()) {
            item { SectionTitle("Episodes") }
            items(movies.filter { it.seriesId == m.seriesId }.sortedBy { it.label }) { episode ->
                OutlinedButton({ select(episode.id) }, Modifier.fillMaxWidth().highlight(),
                    enabled = episode.id != m.id) { Text(episode.label + if (episode.watched) " ✓" else "") }
            }
        }
    }
}
