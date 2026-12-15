package com.devndin.muslimads

import android.app.UiModeManager
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.ApplicationInfo
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.LocaleList
import java.util.Locale

/** Muslim Ads: call [configure] once, in `Application.onCreate`, then place [MuslimAd] or [MuslimAdView]. */
public object MuslimAds {
    /** Version of this library, sent with every request as `client` (`kotlin/<version>`). */
    public const val VERSION: String = "1.0.0"

    internal const val DEFAULT_API_URL = "https://muslimads.devndin.com"

    @Volatile
    internal var config: Config? = null
        private set

    /**
     * @param site the app key from the Muslim Ads dashboard (`ms_…`).
     * @param test default ads, nothing counted. Defaults to the APP being debuggable: never hard-code `true`.
     * @param apiUrl defaults to `https://muslimads.devndin.com`; `""` shows no ads at all (store screenshots).
     * @param lang the app language (`fr`, `en`, `ar`, `fr-FR`…); defaults to the app's current locale.
     * @param wake test only: sleeping `loue-…` slots receive the default ad.
     * @param sample test only: `"own"` and/or `"store"`, to see those cases without a real campaign.
     * @param onError the only errors to report (bugs to fix before release): `invalid_slot`,
     *   `too_many_slots`, `unknown_site`, HTTP 400 and 413. Called on the main thread.
     * @param openUrl opens ad and badge links instead of the system browser (an app that is a browser).
     */
    @JvmStatic
    @JvmOverloads
    public fun configure(
        context: Context,
        site: String,
        test: Boolean? = null,
        apiUrl: String? = null,
        lang: String? = null,
        wake: Boolean = false,
        sample: List<String> = emptyList(),
        onError: ((MuslimAdsError) -> Unit)? = null,
        openUrl: ((Uri) -> Unit)? = null,
    ) {
        val app = context.applicationContext
        // The app's flag, not this library's BuildConfig (always a release build once published).
        val debuggable = app.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        val uiMode = app.getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        config = Config(
            site = site.trim(),
            test = test ?: debuggable,
            apiUrl = (apiUrl ?: DEFAULT_API_URL).trim().trimEnd('/'),
            lang = lang?.takeIf { it.isNotBlank() },
            wake = wake,
            sample = sample,
            onError = onError,
            openUrl = openUrl,
            tv = uiMode?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION,
            // Starts loading from disk in the background right away.
            prefs = app.getSharedPreferences("muslim-ads", Context.MODE_PRIVATE),
        )
        Views.load()
        Images.init(app)
    }
}

/** An integration error worth reporting (Sentry, Crashlytics…). Transient errors are never reported. */
public class MuslimAdsError internal constructor(
    /** `invalid_slot`, `too_many_slots`, `unknown_site`, or the `error` of an HTTP 400/413 (`http_400` otherwise). */
    public val code: String,
    /** The slot concerned, for slot errors. */
    public val slot: String?,
    /** 400 or 413 for HTTP errors. */
    public val httpStatus: Int?,
) : Exception("Muslim Ads: $code" + (slot?.let { " (slot \"$it\")" } ?: ""))

internal class Config(
    val site: String,
    val test: Boolean,
    val apiUrl: String,
    val lang: String?,
    val wake: Boolean,
    val sample: List<String>,
    val onError: ((MuslimAdsError) -> Unit)?,
    val openUrl: ((Uri) -> Unit)?,
    val tv: Boolean,
    val prefs: SharedPreferences,
) {
    /** No request and nothing drawn on a TV, or with an empty `apiUrl`. */
    val enabled: Boolean get() = !tv && apiUrl.isNotEmpty() && site.isNotEmpty()
}

private val main = Handler(Looper.getMainLooper())

internal fun report(error: MuslimAdsError) {
    val callback = MuslimAds.config?.onError ?: return
    main.post { callback(error) }
}

/** The phone's languages, in settings order (`langs`), at most 10. */
internal fun deviceLanguages(): List<String> {
    val tags = if (Build.VERSION.SDK_INT >= 24) {
        val list = LocaleList.getDefault()
        (0 until list.size()).map { list[it].toLanguageTag() }
    } else {
        listOf(Locale.getDefault().toLanguageTag())
    }
    return tags.filter { it.isNotEmpty() && it != "und" }.distinct().take(10)
}

/** Once a slot has had a non-`sleep` answer, the publisher's own ad never comes back (not kept in test). */
internal object Awake {
    private val cache = java.util.concurrent.ConcurrentHashMap<String, Boolean>()

    /** Reads SharedPreferences: call off the main thread. */
    fun get(slot: String): Boolean = cache.getOrPut(slot) {
        MuslimAds.config?.prefs?.getBoolean("muslim-ads.awake.$slot", false) ?: false
    }

    fun set(slot: String) {
        val c = MuslimAds.config ?: return
        if (c.test || cache[slot] == true) return
        cache[slot] = true
        c.prefs.edit().putBoolean("muslim-ads.awake.$slot", true).apply()
    }
}
