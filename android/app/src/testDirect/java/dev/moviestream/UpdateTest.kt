package dev.moviestream

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class UpdateTest {
    @Test fun updatesRequireANewerVersionAndVerifiableApk() {
        val feed = JSONObject("""{"tag_name":"v0.10.0","assets":[{"name":"MovieStream.apk","size":250,"digest":"sha256:${"a".repeat(64)}"}]}""")
        assertEquals("0.10.0", Update.parse(feed, "0.9.9")?.version)
        assertNull(Update.parse(feed, "0.10.0"))
        assertNull(Update.parse(feed, "1.0.0"))
        feed.getJSONArray("assets").getJSONObject(0).put("digest", "invalid")
        assertNull(Update.parse(feed, "0.9.9"))
    }
}
