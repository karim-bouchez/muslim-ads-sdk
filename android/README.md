# Muslim Ads for Android

The official Android library of [Muslim Ads](https://muslimads.devndin.com), the ad network for Muslim apps and sites.
One Jetpack Compose component per ad slot: it asks for the ad, shows it, counts it and opens it. Kotlin, minSdk 23,
no third-party HTTP or image library.

## Install

```kotlin
// build.gradle.kts of your app
dependencies {
    implementation("com.devndin:muslim-ads:1.0.0")
}
```

## Configure once, in `Application.onCreate`

```kotlin
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        MuslimAds.configure(
            this,
            site = "ms_…", // your app key, from the Muslim Ads dashboard
            onError = { Log.e("MuslimAds", it.message, it) }, // or Sentry / Crashlytics
        )
    }
}
```

Optional parameters:

| Parameter | Default | |
|---|---|---|
| `test` | the app is debuggable | Shows the Muslim Ads default ad and counts nothing. Never hard-code `true`. |
| `apiUrl` | `https://muslimads.devndin.com` | `""` shows no ads at all (store screenshots). |
| `lang` | the app's locale | The language the app is displayed in (`fr`, `en`, `ar`, `fr-FR`…). |
| `onError` | none | Only integration bugs, to fix before release: `invalid_slot`, `too_many_slots`, `unknown_site`, HTTP 400 and 413. Transient cases (`no_ad`, `paused`, `pending`, network…) are never reported. |
| `openUrl` | system browser | For an app that is itself a browser: open ad links in a new tab. |
| `wake`, `sample` | off | Test builds only, see below. |

## Place a slot

Compose:

```kotlin
MuslimAd(slot = "home", format = "320x50")
```

Views / XML (the activity must be a `ComponentActivity`, as `AppCompatActivity` is):

```xml
<com.devndin.muslimads.MuslimAdView
    android:layout_width="match_parent"
    android:layout_height="wrap_content"
    app:muslimAdSlot="home"
    app:muslimAdFormat="320x50" />
```

Formats: `320x50`, `320x100`, `300x250`, `728x90`, `240x400`, `160x600`. A slot keeps its first format: to change the
format, change the name too. The ad takes the width of its place, at most the format width (`320x…` up to 440 dp),
centered beyond; it draws nothing in a place narrower than 3/4 of the format, and nothing at all when there is no ad.

The component asks for an ad each time it is displayed (it appears, the screen or the app comes back to the
foreground, the language changes) and never refreshes while shown. Slots shown together share one request.

- `preload = true`: for a screen opened often and briefly, the next ad is fetched once the current one is counted.
- `onEmpty = { reason -> }`: nothing to show this time (`no_ad`, `no_language`, `pending`, `paused`… or `error`).
  If you keep another ad network as a fallback, show it on `no_ad`, `no_language` and `pending`.
- `sleeping = { YourOwnAd() }`: for a slot you were given as `loue-1`, `loue-2`… (an ad you already sell yourself
  until a date). It is shown while the slot sleeps and never again once Muslim Ads takes over.

Not on TVs: on Android TV, Google TV and Fire TV the component makes no request and draws nothing.

## Test builds

Debuggable builds send `test`: you see the Muslim Ads default ad, nothing is counted, and your app and its slots
appear in your dashboard. To check special cases, then remove the parameter:

- `wake = true`: sleeping `loue-…` slots receive the default ad.
- `sample = listOf("store")`: the default ad opens a Google Play listing; `"own"`: it comes as one of your own ads.

## Google Play

Declare ads before releasing the version that contains a slot (Play Console → Policy and programs → App content).
Keep what is already declared for your other services.

- **Ads**: "Yes, my app contains ads".
- **Data safety**: data **collected** and **shared** (with Muslim Ads, the ad network), required, encrypted in transit:
  - App activity → **App interactions** (ads seen and tapped): advertising or marketing; fraud prevention, security
    and compliance.
  - Location → **Approximate location** (the country): advertising or marketing; analytics.
  - No device ID and no advertising ID for Muslim Ads. Deletion on request: this data is not linked to anyone, there is
    nothing to find.
- **Advertising ID**: Muslim Ads does not use it (answer for your other libraries only).

What Muslim Ads receives and keeps: for each ad seen or tapped, the time, slot, ad, language, platform and country
(from the IP address; the address itself is not kept, only a hash that changes every day). On the phone, the library
keeps how many times it showed each ad per day over 30 days (`viewsByDay`). No identifier, no cookie.

**Apps for children** (target audience under 13): do not add Muslim Ads; it is not certified for families yet.

## License

MIT
