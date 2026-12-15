package com.devndin.muslimads

import android.content.Context
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.asImageBitmap
import kotlinx.coroutines.*
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Calendar
import java.util.Locale

/** All network and disk work runs here, off the main thread. An ad must never crash the app: failures are dropped. */
internal val io = CoroutineScope(SupervisorJob() + Dispatchers.IO + CoroutineExceptionHandler { _, _ -> })

internal object Http {
    class Response(val status: Int, val bytes: ByteArray) {
        val text: String get() = String(bytes, Charsets.UTF_8)
    }

    /**
     * One exchange under a hard [timeoutMs] (connect + read). Null on network error or timeout.
     * Keeps the system's default User-Agent: a short custom one is taken for a bot.
     */
    suspend fun call(method: String, url: String, json: String?, timeoutMs: Int): Response? {
        val conn = try {
            URL(url).openConnection() as HttpURLConnection
        } catch (_: Exception) {
            return null
        }
        // Not a child: on timeout we return at once and close the socket below.
        val job = io.async { exchange(conn, method, json, timeoutMs) }
        try {
            return withTimeoutOrNull(timeoutMs.toLong()) { job.await() }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            return null
        } finally {
            if (!job.isCompleted) {
                job.cancel()
                conn.disconnect()
            }
        }
    }

    private fun exchange(conn: HttpURLConnection, method: String, json: String?, timeoutMs: Int): Response {
        try {
            conn.connectTimeout = timeoutMs
            conn.readTimeout = timeoutMs
            conn.requestMethod = method
            if (method == "POST") {
                val body = json?.toByteArray(Charsets.UTF_8) ?: ByteArray(0)
                conn.doOutput = true
                conn.setFixedLengthStreamingMode(body.size)
                if (json != null) conn.setRequestProperty("Content-Type", "application/json")
                conn.outputStream.use { it.write(body) }
            }
            val status = conn.responseCode
            val stream = if (status >= 400) conn.errorStream else conn.inputStream
            val out = ByteArrayOutputStream()
            stream?.use { it.copyTo(out) }
            return Response(status, out.toByteArray())
        } finally {
            conn.disconnect()
        }
    }
}

/** `viewsByDay` on the device (SharedPreferences `muslim-ads`, key `muslim-ads.views.v2`). */
internal object Views {
    private const val KEY = "muslim-ads.views.v2"
    private val lock = Any()
    private var log: LinkedHashMap<String, LinkedHashMap<String, Int>>? = null
    private var loading: Deferred<Unit>? = null

    fun load() {
        synchronized(lock) {
            if (loading != null) return
            loading = io.async {
                val raw = try {
                    MuslimAds.config?.prefs?.getString(KEY, null)
                } catch (_: Exception) {
                    return@async // unreadable: the field is never sent this launch
                }
                synchronized(lock) { log = ViewsByDay.prune(ViewsByDay.parse(raw), today()) }
            }
        }
    }

    /** The request field, or null (field left out) if storage did not answer within 300 ms. */
    suspend fun forServe(): org.json.JSONObject? {
        val l = loading ?: return null
        withTimeoutOrNull(300) { l.await() } ?: return null
        return synchronized(lock) { log?.let { ViewsByDay.encode(it, today()) } }
    }

    /** One more view of a real ad whose `imp` was sent. */
    fun record(ad: String) {
        val l = loading ?: return
        io.launch {
            l.await()
            val text = synchronized(lock) {
                val current = log ?: return@launch
                ViewsByDay.record(current, ad, today()).also { log = it }.let(ViewsByDay::serialize)
            }
            MuslimAds.config?.prefs?.edit()?.putString(KEY, text)?.apply()
        }
    }

    /** The device's local day, `YYYY-MM-DD` in ASCII digits. */
    private fun today(): String {
        val c = Calendar.getInstance()
        return String.format(
            Locale.ROOT, "%04d-%02d-%02d",
            c.get(Calendar.YEAR), c.get(Calendar.MONTH) + 1, c.get(Calendar.DAY_OF_MONTH),
        )
    }
}

/** Ad and badge images: a small memory cache over a files cache (an `img` URL never changes content). */
internal object Images {
    private const val DAY_MS = 24 * 60 * 60 * 1000L
    const val IMAGE_MAX_AGE = 30 * DAY_MS
    const val MARK_MAX_AGE = DAY_MS // the badge may change; the server caches it a day

    private val memory = object : LruCache<String, ImageBitmap>(8 * 1024 * 1024) {
        override fun sizeOf(key: String, value: ImageBitmap) = value.asAndroidBitmap().byteCount
    }

    @Volatile
    private var dir: File? = null

    fun init(context: Context) {
        val d = File(context.cacheDir, "muslim-ads")
        dir = d
        io.launch {
            val limit = System.currentTimeMillis() - IMAGE_MAX_AGE
            d.listFiles()?.forEach { if (it.lastModified() < limit) it.delete() }
        }
    }

    fun cached(url: String): ImageBitmap? = memory.get(url)

    suspend fun load(url: String, maxAgeMs: Long): ImageBitmap? {
        memory.get(url)?.let { return it }
        return withContext(Dispatchers.IO) {
            val file = dir?.let { File(it, sha1(url)) }
            val fresh = file != null && file.isFile && System.currentTimeMillis() - file.lastModified() < maxAgeMs
            var bytes = if (fresh) runCatching { file.readBytes() }.getOrNull() else null
            if (bytes == null) {
                val res = Http.call("GET", url, null, 10_000)
                if (res == null || res.status != 200) return@withContext null
                bytes = res.bytes
                if (file != null) runCatching {
                    file.parentFile?.mkdirs()
                    val tmp = File(file.path + ".tmp")
                    tmp.writeBytes(bytes)
                    tmp.renameTo(file)
                }
            }
            val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
            if (bitmap == null) file?.delete() else memory.put(url, bitmap)
            bitmap
        }
    }

    private fun sha1(s: String): String =
        MessageDigest.getInstance("SHA-1").digest(s.toByteArray()).joinToString("") { (it.toInt() and 0xff).toString(16).padStart(2, '0') }
}
