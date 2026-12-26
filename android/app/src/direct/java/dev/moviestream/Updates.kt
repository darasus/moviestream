package dev.moviestream

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.FileProvider
import kotlinx.coroutines.*
import org.json.JSONObject
import java.io.File
import java.net.URL
import java.security.MessageDigest
import javax.net.ssl.HttpsURLConnection

private const val repo = "darasus/moviestream"

internal data class Update(val version: String, val size: Long, val digest: String) {
    companion object {
        fun parse(json: JSONObject, installed: String): Update? {
            fun parts(value: String) = value.split('.').map { it.toInt() }
            val version = json.getString("tag_name").removePrefix("v")
            if (!Regex("""\d+\.\d+\.\d+""").matches(version)) return null
            val difference = parts(version).zip(parts(installed)).firstOrNull { it.first != it.second }
            if (difference == null || difference.first < difference.second) return null
            val assets = json.getJSONArray("assets")
            for (i in 0 until assets.length()) {
                val asset = assets.getJSONObject(i)
                if (asset.getString("name") != "MovieStream.apk") continue
                val size = asset.getLong("size")
                val digest = asset.getString("digest")
                if (size in 1..250_000_000L && Regex("sha256:[0-9a-f]{64}").matches(digest))
                    return Update(version, size, digest)
            }
            return null
        }
    }

    fun download(context: Context): File {
        val file = File(File(context.cacheDir, "updates").apply { mkdirs() }, "MovieStream.apk")
        val hash = MessageDigest.getInstance("SHA-256")
        request("https://github.com/$repo/releases/download/v$version/MovieStream.apk").use { input ->
            file.outputStream().use { out ->
                val buffer = ByteArray(65536)
                var total = 0L
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    total += count
                    check(total <= size)
                    hash.update(buffer, 0, count)
                    out.write(buffer, 0, count)
                }
                check(total == size)
            }
        }
        check("sha256:" + hash.digest().joinToString("") { "%02x".format(it) } == digest)
        @Suppress("DEPRECATION")
        check(context.packageManager.getPackageArchiveInfo(file.path, 0)?.let {
            it.packageName == context.packageName && it.versionName == version
        } == true)
        return file
    }
}

private fun request(endpoint: String) = (URL(endpoint).openConnection() as HttpsURLConnection).apply {
    connectTimeout = 10000
    readTimeout = 30000
    setRequestProperty("User-Agent", "MovieStream-Android")
}.inputStream

@Composable
internal fun UpdatePrompt() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var update by remember { mutableStateOf<Update?>(null) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("Download the new version and confirm installation on this device.") }
    LaunchedEffect(Unit) {
        @Suppress("DEPRECATION")
        val current = context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: return@LaunchedEffect
        update = withContext(Dispatchers.IO) {
            runCatching {
                val metadata = request("https://api.github.com/repos/$repo/releases/latest").bufferedReader().use { it.readText() }
                Update.parse(JSONObject(metadata), current)
            }.getOrNull()
        }
    }
    val release = update ?: return
    AlertDialog(
        onDismissRequest = { if (!busy) update = null },
        title = { Text("MovieStream ${release.version} is available") },
        text = { Text(message) },
        dismissButton = { TextButton({ update = null }, enabled = !busy) { Text("Later") } },
        confirmButton = {
            Button(enabled = !busy, onClick = {
                busy = true
                scope.launch {
                    try {
                        if (!context.packageManager.canRequestPackageInstalls()) {
                            message = "Allow updates from MovieStream, then return here and choose Update."
                            context.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:${context.packageName}")))
                        } else {
                            message = "Downloading and verifying…"
                            val file = withContext(Dispatchers.IO) { release.download(context) }
                            val uri = FileProvider.getUriForFile(context, "${context.packageName}.updates", file)
                            context.startActivity(Intent(Intent.ACTION_VIEW)
                                .setDataAndType(uri, "application/vnd.android.package-archive")
                                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
                            update = null
                        }
                    } catch (e: CancellationException) { throw e }
                    catch (_: Exception) { message = "Could not install this update. Try again or install MovieStream.apk from GitHub Releases." }
                    finally { busy = false }
                }
            }) { Text("Update") }
        }
    )
}
