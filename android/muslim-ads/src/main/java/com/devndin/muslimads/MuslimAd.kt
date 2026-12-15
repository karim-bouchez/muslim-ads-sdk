package com.devndin.muslimads

import android.os.Build
import android.os.SystemClock
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.layout.*
import androidx.compose.ui.platform.*
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.*
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.unit.*
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlinx.coroutines.*
import kotlin.math.roundToInt

private sealed interface AdState {
    object Loading : AdState
    class Asleep(val answer: Answer.Asleep) : AdState
    class Empty(val answered: Boolean) : AdState
    class Pending(val ad: ServedAd) : AdState
    class Ready(val ad: ServedAd, val img: ImageBitmap, val mark: ImageBitmap) : AdState
}

/**
 * A Muslim Ads slot. Asks for an ad each time it is displayed (enters the screen, screen or app back in front,
 * language change), never refreshes while shown, and draws nothing when there is nothing to show.
 *
 * @param slot the slot name (`accueil`, `loue-1`…). Changing the format of a slot needs a new name.
 * @param format `320x50`, `320x100`, `300x250`, `728x90`, `240x400` or `160x600`.
 * @param preload once this ad is counted, ask ahead for the next display (screens opened often and briefly).
 * @param lang the app language, if it differs from [MuslimAds.configure]'s and the app's locale.
 * @param onEmpty called when a display ends with nothing: the server's reason (`no_ad`, `no_language`, `pending`,
 *   `paused`…) or `error` (network, HTTP, image). Lets an app show another network on `no_ad`, `no_language`, `pending`.
 * @param sleeping for a `loue-…` slot: the publisher's own ad, shown while the slot sleeps, never again after.
 */
@Composable
public fun MuslimAd(
    slot: String,
    format: String,
    modifier: Modifier = Modifier,
    preload: Boolean = false,
    lang: String? = null,
    onEmpty: ((String) -> Unit)? = null,
    sleeping: (@Composable () -> Unit)? = null,
) {
    val config = MuslimAds.config ?: return
    if (!config.enabled) return
    val configuration = LocalConfiguration.current
    val appLocale = if (Build.VERSION.SDK_INT >= 24) configuration.locales[0] else @Suppress("DEPRECATION") configuration.locale
    val appLang = lang ?: config.lang ?: appLocale.toLanguageTag()
    val context = LocalContext.current
    val currentOnEmpty by rememberUpdatedState(onEmpty)

    // Each resume (first composition included) is a new display, hence a new request.
    var display by remember(slot, format) { mutableIntStateOf(0) }
    LifecycleResumeEffect(slot, format) {
        display++
        Tracker.onResume()
        onPauseOrDispose {}
    }

    var state by remember(slot, format) { mutableStateOf<AdState>(AdState.Loading) }
    // `null` until read off the main thread: neither the publisher's ad nor ours flashes meanwhile.
    var awake by remember(slot) { mutableStateOf<Boolean?>(null) }
    LaunchedEffect(slot) { awake = withContext(Dispatchers.IO) { Awake.get(slot) } }
    val hasSleeping = sleeping != null
    LaunchedEffect(slot, format, appLang, display) {
        if (display == 0) return@LaunchedEffect
        state = AdState.Loading
        val answer = Serve.display(slot, format, appLang)
        // Any answer for the slot other than `sleep`: the publisher's ad never comes back (kept unless in test).
        if (hasSleeping && !config.test && answer !is Answer.Asleep && (answer !is Answer.Failed || answer.code != null)) {
            Awake.set(slot)
            awake = true
        }
        state = when (answer) {
            is Answer.Asleep -> AdState.Asleep(answer)
            is Answer.Failed -> AdState.Empty(answered = answer.code != null)
            is Answer.Shown -> {
                val ad = answer.ad
                val cached = Images.cached(ad.img) to Images.cached(ad.markSrc)
                if (cached.first == null || cached.second == null) state = AdState.Pending(ad) // reserve the height
                val (img, mark) = coroutineScope {
                    val a = async { cached.first ?: Images.load(ad.img, Images.IMAGE_MAX_AGE) }
                    val b = async { cached.second ?: Images.load(ad.markSrc, Images.MARK_MAX_AGE) }
                    a.await() to b.await()
                }
                // Without its badge an ad is not labelled as one: hide it, send no `imp`.
                if (img == null || mark == null) AdState.Empty(answered = false) else AdState.Ready(ad, img, mark)
            }
        }
        when (answer) {
            is Answer.Failed -> currentOnEmpty?.invoke(answer.code ?: "error")
            is Answer.Shown -> if (state is AdState.Empty) currentOnEmpty?.invoke("error")
            is Answer.Asleep -> Unit
        }
    }

    val s = state
    val showSleeping = sleeping != null && awake == false &&
        (s is AdState.Loading || s is AdState.Asleep || (s is AdState.Empty && !s.answered))

    when {
        showSleeping -> {
            val asleep = (s as? AdState.Asleep)?.answer
            // The sleep `imp` measures what the slot would earn: no viewsByDay, no seen, no width.
            val visible = rememberVisibility(asleep) {
                if (asleep != null) Tracker.impression(asleep.imp, asleep.impressionUrl, asleep.receivedAt, null)
            }
            Box(modifier.then(visible)) { sleeping() }
        }

        s is AdState.Pending -> AdBox(modifier, s.ad) { width, height -> Spacer(Modifier.size(width, height)) }

        s is AdState.Ready -> AdBox(modifier, s.ad) { width, height ->
            val ad = s.ad
            val visible = rememberVisibility(ad) { widthDp ->
                if (Tracker.impression(ad.imp, ad.impressionUrl, ad.receivedAt, widthDp) && ad.ad != null) {
                    if (!config.test) Views.record(ad.ad)
                    Serve.markSeen(ad.ad)
                }
                if (preload) Serve.preload(slot, format, appLang)
            }
            val label = remember(appLang) { badgeLabel(appLang) }
            Box(Modifier.size(width, height).clip(RoundedCornerShape(ad.radius.dp)).then(visible)) {
                Image(
                    bitmap = s.img,
                    contentDescription = null,
                    contentScale = ContentScale.FillBounds,
                    modifier = Modifier
                        .fillMaxSize()
                        .clickable { Tracker.click(context, ad) }
                        .semantics {
                            // `alt`, read in the ad's own language.
                            text = AnnotatedString(ad.alt, SpanStyle(localeList = LocaleList(ad.lang)))
                        },
                )
                // Drawn by the server, never redrawn here; does not take touches.
                Image(
                    bitmap = s.mark,
                    contentDescription = null,
                    contentScale = ContentScale.FillBounds,
                    modifier = Modifier.zone(ad.mark, width, height),
                )
                Box(
                    Modifier
                        .zone(ad.badge, width, height)
                        .clickable { Tracker.open(context, ad.info) }
                        .semantics { contentDescription = label },
                )
            }
        }
    }
}

/** Centers the ad at its width (or measures nothing if the place is under 3/4 of the format). */
@Composable
private fun AdBox(modifier: Modifier, ad: ServedAd, content: @Composable (Dp, Dp) -> Unit) {
    BoxWithConstraints(modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
        val width = adWidth(maxWidth.value, ad.w) ?: return@BoxWithConstraints
        // Served positions are physical (already mirrored for Arabic): no RTL flip.
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            content(width.dp, (width * ad.h / ad.w).dp)
        }
    }
}

private fun Modifier.zone(z: Zone, width: Dp, height: Dp): Modifier =
    absoluteOffset(width * z.x, height * z.y).size(width * z.w, height * z.h)

/**
 * Calls [onSeen] (width in dp) once [key] has been at least half on screen for one second in a row, app and
 * screen resumed; checked every half second. A null [key] tracks nothing.
 */
@Composable
private fun rememberVisibility(key: Any?, onSeen: (Int) -> Unit): Modifier {
    val holder = remember { arrayOfNulls<LayoutCoordinates>(1) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val view = LocalView.current
    val density = LocalDensity.current
    val callback by rememberUpdatedState(onSeen)
    LaunchedEffect(key) {
        if (key == null) return@LaunchedEffect
        var since = -1L
        while (true) {
            val c = holder[0]
            val visible = c != null && c.isAttached && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                c.boundsInWindow().let { b ->
                    val root = view.rootView
                    visibleFraction(
                        b.left, b.top, b.right, b.bottom, c.size.width.toFloat(), c.size.height.toFloat(),
                        root.width.toFloat(), root.height.toFloat(),
                    ) >= 0.5f
                }
            val now = SystemClock.elapsedRealtime()
            if (!visible) {
                since = -1L
            } else {
                if (since < 0) since = now
                if (now - since >= 1000) {
                    callback(with(density) { c!!.size.width.toDp().value }.roundToInt())
                    return@LaunchedEffect
                }
            }
            delay(500)
        }
    }
    return Modifier.onGloballyPositioned { holder[0] = it }
}
