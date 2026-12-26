package dev.moviestream

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class LibraryTest {
    @Test fun updatesRequireANewerVersionAndVerifiableApk() {
        val feed = JSONObject("""{"tag_name":"v0.10.0","assets":[{"name":"MovieStream.apk","size":250,"digest":"sha256:${"a".repeat(64)}"}]}""")
        assertEquals("0.10.0", Update.parse(feed, "0.9.9")?.version)
        assertNull(Update.parse(feed, "0.10.0"))
        assertNull(Update.parse(feed, "1.0.0"))
        feed.getJSONArray("assets").getJSONObject(0).put("digest", "invalid")
        assertNull(Update.parse(feed, "0.9.9"))
    }

    @Test fun addressNormalization() {
        assertEquals("http://server.local:8765", serverAddress(" server.local "))
        assertEquals("http://192.168.1.20:8922", serverAddress("http://192.168.1.20:8922/"))
        assertEquals("http://[::1]:8765", serverAddress("[::1]"))
        assertTrue(runCatching { serverAddress("file:///bad") }.isFailure)
        assertTrue(runCatching { serverAddress("http://host:99999") }.isFailure)
    }

    private fun episode(number: Int): Movie = Movie.parse(JSONObject("""
        {"id":"$number","title":"River $number","streamURL":"/stream/$number","thumbURL":"/thumb/$number",
         "status":"ready","duration":120,"position":${number * 15},"episode":{"seriesID":"abc",
         "series":"River","first":${number == 1},"label":"S01E0$number"}}
    """))

    @Test fun groupsEpisodesWithoutLosingProgress() {
        val movies = listOf(episode(1), episode(2))
        assertEquals(listOf(episode(1)), movies.titles("", "All"))
        assertEquals(2, movies.titles("", "Unwatched").size)
        assertEquals(episode(2), movies.titles("e02", "All").single())
        assertEquals(30.0, episode(2).position, 0.001)
        assertEquals("/thumb/2", episode(2).poster)
    }

    @Test fun progressNeedsAUsableDurationAndNeverOverflows() {
        val movie = episode(1).copy(duration = 7200.0, position = 3600.0)
        assertEquals(0.5f, movie.fraction)
        assertEquals("1h left", movie.timeLeft)
        assertEquals("1 min left", movie.copy(position = 7199.5).timeLeft)
        assertNull(movie.copy(duration = 0.0).fraction)
        assertNull(movie.copy(position = 0.0).timeLeft)
        assertEquals(1f, movie.copy(position = 7300.0).fraction)
        assertNull(movie.copy(position = 7300.0).timeLeft)
    }

    @Test fun inProgressFindsIndividualEpisodes() {
        val movies = listOf(episode(1).copy(position = 0.0), episode(2))
        assertEquals(listOf(episode(2)), movies.titles("", "In progress"))
        assertTrue(movies.titles("missing", "In progress").isEmpty())
    }
}
