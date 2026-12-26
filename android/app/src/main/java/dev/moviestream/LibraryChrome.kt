package dev.moviestream

import android.text.format.DateUtils
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ExitToApp
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay

@Composable
internal fun LibraryHeader(searching: Boolean, query: String, onQuery: (String) -> Unit,
                           openSearch: () -> Unit, closeSearch: () -> Unit, settings: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val buttons = IconButtonDefaults.filledTonalIconButtonColors(
        containerColor = colors.surfaceContainerHigh, contentColor = colors.onSurface)
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp).heightIn(min = 52.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (searching) {
            val request = remember { FocusRequester() }
            val focus = LocalFocusManager.current
            TextField(query, onQuery, Modifier.weight(1f).focusRequester(request), shape = CircleShape,
                leadingIcon = { Icon(Icons.Default.Search, null) },
                trailingIcon = if (query.isEmpty()) null else {{
                    IconButton({ onQuery("") }) { Icon(Icons.Default.Close, "Clear search") }
                }},
                singleLine = true,
                placeholder = { Text("Movies, shows or genres", maxLines = 1, overflow = TextOverflow.Ellipsis) },
                colors = TextFieldDefaults.colors(focusedContainerColor = colors.surfaceContainerHigh,
                    unfocusedContainerColor = colors.surfaceContainer,
                    focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { focus.clearFocus() }))
            FilledTonalIconButton(closeSearch, colors = buttons) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, "Close search")
            }
            LaunchedEffect(Unit) { request.requestFocus() }
        } else {
            Image(painterResource(R.drawable.stream_mark), null, Modifier.size(36.dp))
            Text("MovieStream", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis, letterSpacing = (-0.5).sp)
            FilledTonalIconButton(openSearch, colors = buttons) { Icon(Icons.Default.Search, "Search") }
            FilledTonalIconButton(settings, colors = buttons) { Icon(Icons.Default.Settings, "Settings") }
        }
    }
}

@Composable
internal fun LibrarySettings(name: String, address: String, count: Int, lastRefresh: Long,
                             loading: Boolean, error: String?, back: () -> Unit, switch: () -> Unit,
                             disconnect: () -> Unit, refresh: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val context = LocalContext.current
    val version = remember { context.packageManager.getPackageInfo(context.packageName, 0).versionName.orEmpty() }
    Column(Modifier.fillMaxSize().systemBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            FilledTonalIconButton(back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back to library") }
            Text("Settings", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
        }
        Column(Modifier.align(Alignment.CenterHorizontally).widthIn(max = 600.dp).fillMaxWidth()
            .verticalScroll(rememberScrollState()).padding(start = 16.dp, end = 16.dp, bottom = 28.dp),
            verticalArrangement = Arrangement.spacedBy(22.dp)) {
            SettingsGroup("Server") {
                Row(Modifier.fillMaxWidth().background(Brush.horizontalGradient(
                    listOf(colors.primary.copy(alpha = .12f), colors.tertiary.copy(alpha = .09f))))
                    .padding(18.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Image(painterResource(R.drawable.horizon), null, Modifier
                            .background(Color.Black, RoundedCornerShape(5.dp)).padding(2.dp)
                            .size(58.dp, 37.dp).clip(RoundedCornerShape(3.dp)),
                            contentScale = ContentScale.Crop, alignment = Alignment.CenterEnd)
                        Box(Modifier.size(72.dp, 3.dp).background(colors.onSurfaceVariant, CircleShape))
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(name, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            val status = when {
                                error != null -> "Unreachable"
                                lastRefresh == 0L -> "Connecting…"
                                else -> "Connected"
                            }
                            Box(Modifier.size(8.dp).background(when {
                                error != null -> colors.error
                                lastRefresh == 0L -> colors.primary
                                else -> Color(0xff29af72)
                            }, CircleShape))
                            Text(status, style = MaterialTheme.typography.bodyMedium)
                        }
                    }
                }
                SettingsRow("Address") {
                    SelectionContainer { Text(address.removePrefix("http://")) }
                }
                FlowRow(Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, bottom = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    FilledTonalButton(switch, Modifier.weight(1f).heightIn(min = 48.dp), contentPadding = PaddingValues(10.dp)) {
                        Text("Switch server")
                    }
                    FilledTonalButton(disconnect, Modifier.weight(1f).heightIn(min = 48.dp),
                        colors = ButtonDefaults.filledTonalButtonColors(containerColor = colors.errorContainer,
                            contentColor = colors.onErrorContainer), contentPadding = PaddingValues(10.dp)) {
                        Icon(Icons.AutoMirrored.Filled.ExitToApp, null, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Disconnect")
                    }
                }
            }
            SettingsGroup("Library") {
                SettingsRow("Movies & shows") { Text(count.toString()) }
                HorizontalDivider(Modifier.padding(horizontal = 18.dp))
                SettingsRow("Last refreshed") {
                    val now by produceState(System.currentTimeMillis(), lastRefresh) {
                        while (true) {
                            value = System.currentTimeMillis()
                            delay(15_000)
                        }
                    }
                    Text(when {
                        lastRefresh == 0L -> "Never"
                        now - lastRefresh < DateUtils.MINUTE_IN_MILLIS -> "Just now"
                        else -> DateUtils.getRelativeTimeSpanString(lastRefresh, now, DateUtils.MINUTE_IN_MILLIS).toString()
                    })
                }
                error?.let { Text(it, Modifier.padding(horizontal = 18.dp, vertical = 8.dp), color = colors.error) }
                Button(refresh, Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, bottom = 12.dp)
                    .heightIn(min = 48.dp), enabled = !loading) {
                    Icon(Icons.Default.Refresh, null)
                    Spacer(Modifier.width(8.dp))
                    Text(if (loading) "Refreshing…" else "Refresh library")
                }
            }
            SettingsGroup("About") {
                Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Image(painterResource(R.drawable.stream_mark), null, Modifier.size(24.dp))
                    Text("MovieStream", Modifier.weight(1f).padding(start = 8.dp))
                    Text(version, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
                }
                HorizontalDivider(Modifier.padding(horizontal = 18.dp))
                Box(Modifier.padding(horizontal = 6.dp)) { PrivacyPolicy() }
            }
        }
    }
}

@Composable
private fun SettingsGroup(title: String, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, Modifier.padding(start = 14.dp), style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        Column(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.extraLarge)
            .background(MaterialTheme.colorScheme.surfaceContainer), content = content)
    }
}

@Composable
private fun SettingsRow(title: String, value: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, style = MaterialTheme.typography.bodyLarge)
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
            CompositionLocalProvider(LocalContentColor provides MaterialTheme.colorScheme.onSurfaceVariant) {
                ProvideTextStyle(MaterialTheme.typography.bodyMedium, value)
            }
        }
    }
}
