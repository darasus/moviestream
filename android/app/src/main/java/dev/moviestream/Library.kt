package dev.moviestream

import java.net.HttpURLConnection
import java.net.URI
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

fun serverAddress(input: String): String {
    val value = input.trim()
    val uri = URI(if ("://" in value) value else "http://$value")
    require(uri.scheme in listOf("http", "https") && uri.host != null && uri.userInfo == null)
    val port = if (uri.port == -1 && uri.scheme == "http") 8765 else uri.port
    require(port == -1 || port in 1..65535)
    return URI(uri.scheme, null, uri.host, port, null, null, null).toString()
}

data class Movie(
    val id: String, val title: String, val stream: String, val status: String,
    val poster: String, val backdrop: String, val overview: String, val details: String,
    val series: String, val seriesId: String, val label: String, val first: Boolean,
    val position: Double, val duration: Double, val watched: Boolean, val updated: Long,
    val progress: Double, val error: String, val rating: Double? = null
) {
    val fraction: Float? get() = if (position > 0 && duration > 0)
        (position / duration).toFloat().coerceIn(0f, 1f) else null
    val timeLeft: String? get() {
        if (position <= 0 || duration <= position) return null
        val minutes = kotlin.math.ceil((duration - position) / 60).toInt()
        return when {
            minutes < 60 -> "$minutes min left"
            minutes % 60 == 0 -> "${minutes / 60}h left"
            else -> "${minutes / 60}h ${minutes % 60}m left"
        }
    }
    val name get() = series.ifBlank { title }
    val ready get() = status == "ready"
    val subtitle get() = listOf(label, details).filter(String::isNotEmpty).joinToString(" · ")

    companion object {
        fun parse(json: JSONObject): Movie {
            val ep = json.optJSONObject("episode") ?: JSONObject()
            val seconds = json.optDouble("duration", 0.0)
            val genres = json.optJSONArray("genres") ?: JSONArray()
            val details = listOfNotNull(
                json.optInt("year").takeIf { it > 0 }?.toString(),
                seconds.takeIf { it > 0 }?.let { "${(it / 60).toInt().coerceAtLeast(1)} min" },
                (0 until genres.length()).joinToString(", ") { genres.getString(it) }.ifBlank { null }
            ).joinToString(" · ")
            return Movie(
                json.getString("id"), json.getString("title"), json.getString("streamURL"), json.getString("status"),
                json.optString("posterURL", json.getString("thumbURL")),
                json.optString("backdropURL", json.getString("thumbURL")),
                json.optString("overview"), details, ep.optString("series"), ep.optString("seriesID"),
                ep.optString("label"), ep.optBoolean("first", true), json.optDouble("position", 0.0),
                seconds, json.optBoolean("watched"), json.optLong("watchedAt"),
                json.optDouble("progress", 0.0), json.optString("error"),
                json.optDouble("rating").takeIf { it > 0 && it <= 10 }
            )
        }
    }
}

fun List<Movie>.titles(query: String, filter: String): List<Movie> = filter { m ->
    val match = query.isBlank() || listOf(m.name, m.title, m.details, m.label).any { it.contains(query, true) }
    val visible = when (filter) {
        "In progress" -> m.position > 0
        "Watched" -> m.watched
        "Unwatched" -> !m.watched
        else -> true
    }
    match && visible && (m.first || filter != "All" || (query.isNotBlank() && !m.name.contains(query, true)))
}

class Library(val base: String) {
    private suspend fun request(path: String, method: String = "GET", body: String? = null) =
        withContext(Dispatchers.IO) {
            val connection = URI(base + path).toURL().openConnection() as HttpURLConnection
            try {
                connection.connectTimeout = 5000
                connection.readTimeout = 9000
                connection.requestMethod = method
                if (body != null) {
                    connection.doOutput = true
                    connection.setRequestProperty("Content-Type", "application/json")
                    connection.outputStream.use { it.write(body.toByteArray()) }
                }
                check(connection.responseCode == 200) { "Server returned ${connection.responseCode}" }
                connection.inputStream.bufferedReader().use { it.readText() }
            } finally { connection.disconnect() }
        }

    suspend fun name() = JSONObject(request("/api/info")).getString("name")
    suspend fun list(): List<Movie> {
        val array = JSONArray(request("/api/movies"))
        return (0 until array.length()).map { Movie.parse(array.getJSONObject(it)) }
    }
    suspend fun prepare(id: String) = Movie.parse(JSONObject(request("/api/movies/$id/prepare", "POST")))
    suspend fun movie(id: String) = Movie.parse(JSONObject(request("/api/movies/$id")))
    suspend fun clear(id: String) = request("/api/movies/$id/progress", "DELETE")
    suspend fun save(id: String, position: Double, duration: Double, watched: Boolean = false) =
        request("/api/movies/$id/progress", "PUT",
            JSONObject().put("position", position).put("duration", duration).put("watched", watched).toString())
}
