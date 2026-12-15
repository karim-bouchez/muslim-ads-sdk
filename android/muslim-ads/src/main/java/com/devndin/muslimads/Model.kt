package com.devndin.muslimads

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.max
import kotlin.math.min

// Pure logic (no Android API): the request body, the response, sizing, labels. Unit-tested on the JVM.

internal const val CLIENT = "kotlin/" + MuslimAds.VERSION

/** A rectangle in fractions of the displayed ad, from its top-left corner (already mirrored for Arabic). */
internal class Zone(val x: Float, val y: Float, val w: Float, val h: Float)

internal class StoreLink(val kind: String, val id: String, val url: String)

/** One ad as served. Unknown fields are ignored: the server adds some over time. */
internal class ServedAd(
    val ad: String?, val img: String, val w: Int, val h: Int, val alt: String, val click: String, val imp: String,
    val info: String, val lang: String, val radius: Float, val badge: Zone, val mark: Zone, val markSrc: String,
    val store: StoreLink?, val impressionUrl: String, val receivedAt: Long,
    /** The app language it was asked in: a preloaded ad is only shown in the same one. */
    val requestLang: String,
)

internal sealed interface Entry {
    class Ad(val ad: ServedAd) : Entry
    class Sleep(val imp: String) : Entry
    class Error(val code: String) : Entry
}

internal class ServeResponse(val impressionUrl: String, val entries: List<Entry>)

/** Body of `POST /v1/serve`. Optional fields are left out rather than sent empty. */
internal fun serveBody(
    site: String,
    lang: String,
    langs: List<String>,
    test: Boolean,
    wake: Boolean,
    sample: List<String>,
    slots: List<Pair<String, String>>,
    seen: List<String>,
    viewsByDay: JSONObject?,
): JSONObject = JSONObject().apply {
    put("site", site)
    put("lang", lang)
    if (langs.isNotEmpty()) put("langs", JSONArray(langs.take(10)))
    put("platform", "android")
    if (test) {
        put("test", true)
        if (wake) put("wake", true)
        if (sample.isNotEmpty()) put("sample", JSONArray(sample))
    }
    put("slots", JSONArray(slots.map { (key, format) -> JSONObject().put("key", key).put("format", format) }))
    if (seen.isNotEmpty()) put("seen", JSONArray(seen))
    if (viewsByDay != null) put("viewsByDay", viewsByDay)
    put("client", CLIENT)
}

/** Parses a 2xx answer of `/v1/serve`. Throws [org.json.JSONException] on a body that is not JSON. */
internal fun parseServe(text: String, fallbackImpressionUrl: String, requestLang: String, now: Long): ServeResponse {
    val root = JSONObject(text)
    val impressionUrl = root.str("impressionUrl") ?: fallbackImpressionUrl
    val slots = root.optJSONArray("slots") ?: JSONArray()
    val entries = (0 until slots.length()).map { parseEntry(slots.optJSONObject(it), impressionUrl, requestLang, now) }
    return ServeResponse(impressionUrl, entries)
}

private fun parseEntry(o: JSONObject?, impressionUrl: String, requestLang: String, now: Long): Entry {
    if (o == null) return Entry.Error(INVALID)
    // A sleeping slot also carries `error: "sleep"`: check `sleep` first.
    if (o.optBoolean("sleep")) return Entry.Sleep(o.str("imp").orEmpty())
    o.str("error")?.let { return Entry.Error(it) }
    val bad = Entry.Error(INVALID)
    val markObj = o.optJSONObject("mark")
    val store = o.optJSONObject("store")?.let { st ->
        st.str("url")?.let { StoreLink(st.str("kind").orEmpty(), st.str("id").orEmpty(), it) }
    }
    return Entry.Ad(
        ServedAd(
            ad = o.str("ad"), img = o.str("img") ?: return bad,
            w = o.optInt("w").takeIf { it > 0 } ?: return bad, h = o.optInt("h").takeIf { it > 0 } ?: return bad,
            alt = o.str("alt").orEmpty(), click = o.str("click") ?: return bad, imp = o.str("imp") ?: return bad,
            info = o.str("info") ?: return bad, lang = o.str("lang") ?: requestLang,
            radius = o.optDouble("radius", 0.0).toFloat(), badge = zone(o.optJSONObject("badge")) ?: return bad,
            mark = zone(markObj) ?: return bad, markSrc = markObj?.str("src") ?: return bad, store = store,
            impressionUrl = impressionUrl, receivedAt = now, requestLang = requestLang,
        ),
    )
}

/** Not an answer the library can show (a field missing): treated like `no_ad`, never reported. */
internal const val INVALID = "invalid_answer"

private fun zone(o: JSONObject?): Zone? {
    val (x, y, w, h) = listOf("x", "y", "w", "h").map { o?.optDouble(it, Double.NaN) ?: Double.NaN }
    if (!x.isFinite() || !y.isFinite() || !(w > 0) || !(h > 0)) return null
    return Zone(x.toFloat(), y.toFloat(), w.toFloat(), h.toFloat())
}

/** A non-empty string, or null. (`optString` turns a JSON null into "null" on Android.) */
internal fun JSONObject.str(key: String): String? =
    if (isNull(key)) null else (opt(key) as? String)?.takeIf { it.isNotEmpty() }

/** `error` of an HTTP error body (`{"error":"invalid_site"}`), if any. */
internal fun errorCode(body: String): String? = try {
    JSONObject(body).str("error")
} catch (_: Exception) {
    null
}

/** Slot errors worth reporting: a bug in the app, to fix before release. Everything else is transient. */
internal val REPORTED_SLOT_ERRORS = setOf("invalid_slot", "too_many_slots", "unknown_site")

/**
 * Width (dp) at which to draw an ad of format width [w] in [available] dp: at most `w`
 * (`320` formats grow to 440 to fill a phone), or null when the place is narrower than 3/4 of `w`.
 */
internal fun adWidth(available: Float, w: Int): Float? {
    if (w <= 0 || available.isNaN()) return null
    val width = min(available, if (w == 320) 440f else w.toFloat())
    return if (width < 0.75f * w) null else width
}

/** Share of a [width] x [height] box visible once its window-clipped bounds are clipped to the window too. */
internal fun visibleFraction(
    left: Float, top: Float, right: Float, bottom: Float,
    width: Float, height: Float, windowWidth: Float, windowHeight: Float,
): Float {
    if (width <= 0f || height <= 0f) return 0f
    val w = max(0f, min(right, windowWidth) - max(left, 0f))
    val h = max(0f, min(bottom, windowHeight) - max(top, 0f))
    return (w * h) / (width * height)
}

/** Accessibility label of the badge, in the app language (English otherwise). */
internal fun badgeLabel(lang: String): String = when (lang.substringBefore('-').substringBefore('_').lowercase()) {
    "fr" -> "Muslim Ads : pourquoi cette pub ?"
    "ar" -> "Muslim Ads: لماذا هذا الإعلان؟"
    "es" -> "Muslim Ads: ¿por qué este anuncio?"
    "de" -> "Muslim Ads: Warum diese Werbung?"
    "it" -> "Muslim Ads: perché questo annuncio?"
    "pt" -> "Muslim Ads: por que este anúncio?"
    "nl" -> "Muslim Ads: waarom deze advertentie?"
    "tr" -> "Muslim Ads: Neden bu reklam?"
    "id", "ms", "in" -> "Muslim Ads: mengapa iklan ini?"
    "ur" -> "Muslim Ads: یہ اشتہار کیوں؟"
    else -> "Muslim Ads: why this ad?"
}
