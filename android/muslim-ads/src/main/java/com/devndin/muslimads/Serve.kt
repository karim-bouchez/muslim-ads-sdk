package com.devndin.muslimads

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONException

/** What one display of a slot gets. */
internal sealed interface Answer {
    class Shown(val ad: ServedAd) : Answer
    class Asleep(val imp: String, val impressionUrl: String, val receivedAt: Long) : Answer

    /** [code]: the slot's `error` from the server, or null when there was no answer for it (network, HTTP, backoff). */
    class Failed(val code: String?) : Answer
}

/** `POST /v1/serve`: batching, backoff, `seen` and preloading. */
internal object Serve {
    private const val BATCH_WINDOW_MS = 50L
    private const val MAX_SLOTS = 10
    private const val TIMEOUT_MS = 5000
    private const val RETRY_AFTER_MS = 60_000L
    private const val PRELOAD_MAX_AGE_MS = 10 * 60_000L
    private const val SEEN_MS = 60 * 60_000L
    private const val MAX_SEEN = 60

    private class Ask(val slot: String, val format: String, val lang: String) {
        val done = CompletableDeferred<Answer>()
    }

    private val lock = Any()
    private var queue = ArrayList<Ask>()
    private val failedAt = HashMap<String, Long>()
    private val preloaded = HashMap<String, ServedAd>()
    private val preloading = HashSet<String>()
    private var seen = listOf<Pair<String, Long>>()

    /** One display: the preloaded ad if still good, otherwise a request. */
    suspend fun display(slot: String, format: String, lang: String): Answer {
        synchronized(lock) { preloaded.remove(slot) }?.let { if (isFresh(it, lang)) return Answer.Shown(it) }
        return request(slot, format, lang)
    }

    /** Asks ahead for the next display of [slot] (at most one per slot), images included. */
    fun preload(slot: String, format: String, lang: String) {
        synchronized(lock) {
            val held = preloaded[slot]
            if (held != null && isFresh(held, lang)) return
            if (!preloading.add(slot)) return
        }
        io.launch {
            try {
                val answer = request(slot, format, lang)
                if (answer is Answer.Shown) {
                    synchronized(lock) { preloaded[slot] = answer.ad }
                    Images.load(answer.ad.img, Images.IMAGE_MAX_AGE)
                    Images.load(answer.ad.markSrc, Images.MARK_MAX_AGE)
                }
            } finally {
                synchronized(lock) { preloading.remove(slot) }
            }
        }
    }

    private fun isFresh(ad: ServedAd, lang: String) =
        ad.requestLang == lang && System.currentTimeMillis() - ad.receivedAt < PRELOAD_MAX_AGE_MS

    /** Joins the batch being formed (~50 ms), unless the slot failed less than a minute ago. */
    private suspend fun request(slot: String, format: String, lang: String): Answer {
        val ask = Ask(slot, format, lang)
        synchronized(lock) {
            val failed = failedAt[slot]
            if (failed != null && System.currentTimeMillis() - failed < RETRY_AFTER_MS) return Answer.Failed(null)
            queue.add(ask)
            if (queue.size == 1) io.launch { delay(BATCH_WINDOW_MS); flush() }
        }
        val answer = ask.done.await()
        synchronized(lock) {
            // A sleeping slot is not a failure: each display asks again, to count the publisher's ad.
            if (answer is Answer.Failed) failedAt[slot] = System.currentTimeMillis() else failedAt.remove(slot)
        }
        return answer
    }

    private fun flush() {
        val asks = synchronized(lock) { queue.also { queue = ArrayList() } }
        // One request has one `lang`, and the server takes 10 slots at most.
        for (group in asks.groupBy { it.lang }.values) {
            for (chunk in group.chunked(MAX_SLOTS)) io.launch { send(chunk) }
        }
    }

    private suspend fun send(asks: List<Ask>) {
        val answers = try {
            exchange(asks)
        } catch (e: Exception) {
            null
        } ?: List(asks.size) { Answer.Failed(null) }
        asks.forEachIndexed { i, ask -> ask.done.complete(answers[i]) }
    }

    private suspend fun exchange(asks: List<Ask>): List<Answer>? {
        val c = MuslimAds.config ?: return null
        val lang = asks.first().lang
        val body = serveBody(
            site = c.site, lang = lang, langs = deviceLanguages(), test = c.test, wake = c.wake, sample = c.sample,
            slots = asks.map { it.slot to it.format }, seen = recentlySeen(), viewsByDay = Views.forServe(),
        )
        val res = Http.call("POST", "${c.apiUrl}/v1/serve", body.toString(), TIMEOUT_MS) ?: return null
        if (res.status !in 200..299) {
            if (res.status == 400 || res.status == 413) {
                report(MuslimAdsError(errorCode(res.text) ?: "http_${res.status}", null, res.status))
            }
            return null
        }
        val now = System.currentTimeMillis()
        val parsed = try {
            parseServe(res.text, "${c.apiUrl}/v1/i", lang, now)
        } catch (_: JSONException) {
            return null
        }
        // Answers come in the order of the slots asked.
        return asks.mapIndexed { i, ask ->
            when (val e = parsed.entries.getOrNull(i)) {
                null -> Answer.Failed(null)
                is Entry.Ad -> Answer.Shown(e.ad)
                is Entry.Sleep -> Answer.Asleep(e.imp, parsed.impressionUrl, now)
                is Entry.Error -> {
                    if (e.code in REPORTED_SLOT_ERRORS) report(MuslimAdsError(e.code, ask.slot, null))
                    Answer.Failed(e.code)
                }
            }
        }
    }

    /** An ad whose `imp` was just sent: the server picks another one while it can. Memory only. */
    fun markSeen(ad: String) {
        synchronized(lock) {
            seen = (listOf(ad to System.currentTimeMillis()) + seen.filter { it.first != ad }).take(MAX_SEEN)
        }
    }

    private fun recentlySeen(): List<String> = synchronized(lock) {
        val limit = System.currentTimeMillis() - SEEN_MS
        seen = seen.filter { it.second >= limit }
        seen.map { it.first }
    }
}
