package com.devndin.muslimads

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import org.json.JSONArray
import org.json.JSONObject

/** Impressions and clicks: sent once, kept and retried when the network fails. */
internal object Tracker {
    private const val IMP_TTL_MS = 60 * 60_000L
    private const val MAX_BATCH = 50
    private const val CLICK_WAIT_MS = 700L
    private const val MAX_CLICKS = 20

    private class Pending(val imp: String, val url: String, val receivedAt: Long, val width: Int?)

    private val lock = Any()
    private val counted = LinkedHashSet<String>()
    private val pending = ArrayList<Pending>()
    private val sending = Mutex()
    private val clicks = ArrayList<String>()

    /** Queues [imp] (once per `imp`, false if already counted) and sends. [width] in dp, null for a sleep `imp`. */
    fun impression(imp: String, url: String, receivedAt: Long, width: Int?): Boolean {
        synchronized(lock) {
            if (imp.isEmpty() || !counted.add(imp)) return false
            if (counted.size > 500) counted.remove(counted.first())
            pending.add(Pending(imp, url, receivedAt, width))
        }
        flush()
        return true
    }

    /** Back on screen: resend what the network lost. */
    fun onResume() {
        flush()
        val urls = synchronized(lock) { clicks.toList() }
        for (url in urls) io.launch { sendClick(url) }
    }

    private fun flush() {
        io.launch {
            if (!sending.tryLock()) return@launch
            var failed = false
            try {
                while (true) {
                    val batch = synchronized(lock) {
                        val limit = System.currentTimeMillis() - IMP_TTL_MS
                        pending.removeAll { it.receivedAt < limit } // an `imp` is worth one hour
                        val url = pending.firstOrNull()?.url ?: return@launch
                        pending.filter { it.url == url }.take(MAX_BATCH).also { pending.removeAll(it) }
                    }
                    val body = JSONObject().put("t", JSONArray(batch.map { p ->
                        JSONObject().put("t", p.imp).apply { if (p.width != null) put("w", p.width) }
                    }))
                    val res = Http.call("POST", batch[0].url, body.toString(), 10_000)
                    // 4xx: refused token, resending changes nothing. 5xx or network: keep for later.
                    if (res == null || res.status >= 500) {
                        synchronized(lock) { pending.addAll(0, batch) }
                        failed = true
                        return@launch
                    }
                }
            } finally {
                sending.unlock()
                // An impression queued while this loop was ending would wait for the next resume.
                if (!failed && synchronized(lock) { pending.isNotEmpty() }) flush()
            }
        }
    }

    /** A tap on the ad (outside the badge). */
    fun click(context: Context, ad: ServedAd) {
        val store = ad.store
        if (store == null || store.kind != "play") {
            open(context, ad.click)
            return
        }
        // Counted with POST first (opening Play pauses the app), but never more than 700 ms of wait.
        synchronized(lock) {
            if (ad.click !in clicks) clicks.add(ad.click)
            if (clicks.size > MAX_CLICKS) clicks.removeAt(0)
        }
        val job = io.launch { sendClick(ad.click) }
        io.launch {
            withTimeoutOrNull(CLICK_WAIT_MS) { job.join() }
            withContext(Dispatchers.Main) { open(context, store.url) }
        }
    }

    private suspend fun sendClick(url: String) {
        val res = Http.call("POST", url, null, 10_000) ?: return
        if (res.status >= 500) return
        synchronized(lock) { clicks.remove(url) } // counted, or refused for good (4xx)
    }

    /** `click`, `info` or a store URL, unchanged: the app's `openUrl`, else the system's handler. */
    fun open(context: Context, url: String) {
        val uri = Uri.parse(url)
        MuslimAds.config?.openUrl?.let { return it(uri) }
        val intent = Intent(Intent.ACTION_VIEW, uri)
        if (context !is Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            context.startActivity(intent)
        } catch (_: ActivityNotFoundException) {
            // No browser (some kiosks): nothing to open.
        }
    }
}
