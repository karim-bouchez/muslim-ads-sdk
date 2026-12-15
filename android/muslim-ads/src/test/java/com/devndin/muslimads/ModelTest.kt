package com.devndin.muslimads

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ModelTest {
    private val sample = """
        {"slots":[
          {"key":"accueil","format":"320x50","ad":"a1","img":"https://x/i.webp","w":320,"h":50,"alt":"Alt","click":"https://x/c",
           "imp":"I1","info":"https://x/w","lang":"fr","dir":"ltr","house":false,"radius":8,"future":{"x":1},
           "badge":{"x":0.7665,"y":0,"w":0.2335,"h":0.5},
           "mark":{"x":0.7853,"y":0,"w":0.2147,"h":0.28,"src":"https://x/badge.png","svg":"https://x/badge.svg"},
           "store":{"kind":"play","id":"com.x","url":"https://play.google.com/store/apps/details?id=com.x"}},
          {"key":"loue-1","format":"320x50","sleep":true,"error":"sleep","imp":"S1"},
          {"key":"bas","error":"no_ad"},
          {"key":"house","format":"320x50","ad":null,"img":"https://x/h.webp","w":320,"h":50,"alt":"","click":"https://x/c2",
           "imp":"I2","info":"https://x/w","lang":"fr","radius":8,"badge":{"x":0,"y":0,"w":0.2,"h":0.5},
           "mark":{"x":0,"y":0,"w":0.2,"h":0.28,"src":"https://x/badge.png"}},
          {"key":"broken","format":"320x50","ad":"a2","w":320,"h":50}
        ],"impressionUrl":"https://x/v1/i","newTopLevel":1}
    """.trimIndent()

    @Test
    fun parsesEntriesInOrderIgnoringUnknownFields() {
        val r = parseServe(sample, "https://fallback/v1/i", "fr-FR", 42L)
        assertEquals("https://x/v1/i", r.impressionUrl)
        assertEquals(5, r.entries.size)

        val ad = (r.entries[0] as Entry.Ad).ad
        assertEquals("a1", ad.ad)
        assertEquals(320, ad.w)
        assertEquals(8f, ad.radius)
        assertEquals(0.7853f, ad.mark.x)
        assertEquals("https://x/badge.png", ad.markSrc)
        assertEquals("play", ad.store!!.kind)
        assertEquals(42L, ad.receivedAt)
        assertEquals("fr-FR", ad.requestLang)
        assertEquals("https://x/v1/i", ad.impressionUrl)

        assertEquals("S1", (r.entries[1] as Entry.Sleep).imp)
        assertEquals("no_ad", (r.entries[2] as Entry.Error).code)
        assertNull((r.entries[3] as Entry.Ad).ad.ad) // the default ad
        assertEquals(INVALID, (r.entries[4] as Entry.Error).code)
    }

    @Test
    fun fallsBackToDefaultImpressionUrl() {
        val r = parseServe("""{"slots":[]}""", "https://fallback/v1/i", "fr", 0L)
        assertEquals("https://fallback/v1/i", r.impressionUrl)
        assertTrue(r.entries.isEmpty())
    }

    @Test
    fun bodyHasOnlyWhatIsNeeded() {
        val b = serveBody(
            site = "ms_x", lang = "fr", langs = listOf("fr-FR", "en-GB"), test = false, wake = true,
            sample = listOf("own"), slots = listOf("accueil" to "320x50"), seen = emptyList(), viewsByDay = null,
        )
        assertEquals("android", b.getString("platform"))
        assertEquals("kotlin/" + MuslimAds.VERSION, b.getString("client"))
        assertEquals("accueil", b.getJSONArray("slots").getJSONObject(0).getString("key"))
        assertFalse(b.has("test"))
        assertFalse(b.has("wake")) // test only
        assertFalse(b.has("sample"))
        assertFalse(b.has("seen"))
        assertFalse(b.has("viewsByDay")) // storage did not answer
    }

    @Test
    fun bodyInTest() {
        val b = serveBody(
            site = "ms_x", lang = "ar", langs = (1..12).map { "l$it" }, test = true, wake = true,
            sample = listOf("own", "store"), slots = listOf("a" to "320x50"), seen = listOf("a2", "a1"),
            viewsByDay = JSONObject(),
        )
        assertTrue(b.getBoolean("test"))
        assertTrue(b.getBoolean("wake"))
        assertEquals(2, b.getJSONArray("sample").length())
        assertEquals(10, b.getJSONArray("langs").length())
        assertEquals("a2", b.getJSONArray("seen").getString(0))
        assertEquals("{}", b.getJSONObject("viewsByDay").toString())
    }

    @Test
    fun sizing() {
        assertEquals(360f, adWidth(360f, 320))
        assertEquals(440f, adWidth(800f, 320)) // phone formats grow to 440
        assertEquals(300f, adWidth(800f, 300)) // others stop at w
        assertEquals(240f, adWidth(240f, 320)) // exactly 3/4
        assertNull(adWidth(239f, 320))
        assertEquals(728f, adWidth(Float.POSITIVE_INFINITY, 728))
    }

    @Test
    fun visibility() {
        assertEquals(1f, visibleFraction(0f, 0f, 100f, 50f, 100f, 50f, 400f, 800f))
        assertEquals(0.5f, visibleFraction(0f, 775f, 100f, 825f, 100f, 50f, 400f, 800f))
        // Already clipped by a scrolling parent: only 20 of 50 px left.
        assertEquals(0.4f, visibleFraction(0f, 0f, 100f, 20f, 100f, 50f, 400f, 800f))
        assertEquals(0f, visibleFraction(0f, 900f, 100f, 950f, 100f, 50f, 400f, 800f))
    }

    @Test
    fun labels() {
        assertEquals("Muslim Ads : pourquoi cette pub ?", badgeLabel("fr-FR"))
        assertEquals("Muslim Ads: mengapa iklan ini?", badgeLabel("ms"))
        assertEquals("Muslim Ads: why this ad?", badgeLabel("sv"))
    }

    @Test
    fun httpErrorCode() {
        assertEquals("invalid_site", errorCode("""{"error":"invalid_site"}"""))
        assertNull(errorCode("<html>"))
    }
}
