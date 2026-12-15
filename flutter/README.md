# muslim_ads

The official Flutter package of [Muslim Ads](https://muslimads.devndin.com), the ad network for Muslim apps and
sites.

You place a slot; the package asks for the ad, shows it at the right size with its "Muslim Ads" badge, counts it,
and opens its link. No ad identifier, no cookie, no tracking permission.

## Install

```sh
flutter pub add muslim_ads
```

Android, iOS and macOS. On macOS, allow outgoing connections (`com.apple.security.network.client` in
`macos/Runner/*.entitlements`). On the web, use the site script instead (`pub.js`, in your dashboard).

## Configure, once, in `main()`

```dart
import 'package:muslim_ads/muslim_ads.dart';

void main() {
  MuslimAds.configure(
    site: 'ms_xxxxxxxxxx', // your key, from "Add a site" in the Muslim Ads dashboard
    onError: (error) => Sentry.captureMessage('$error'), // or your crash reporter
  );
  runApp(const MyApp());
}
```

| Option | Default | What for |
|---|---|---|
| `test` | `kDebugMode` | Test requests show the Muslim Ads default ad and count nothing. If your preview builds (a profile build, a TestFlight flavor) should be test builds too, pass it, for example from `--dart-define`. Never hard-code `true`. |
| `lang` | the app's locale, else the device's | The language the app is shown in (`fr`, `en`, `ar`…). Pass it if your app does not declare its `supportedLocales`, and call `configure` again when the user changes it: every slot then asks for an ad in the new language. |
| `onError` | none | The only errors to report: a bad slot name or format, too many slots, an unknown site key, a refused request. Transient states (paused, pending review, no ad, no network) are never reported. |
| `apiUrl` | `https://muslimads.devndin.com` | `''` shows no ad at all, for store screenshots. |
| `openUrl` | system browser | For a browser app: open the ad and "Why this ad" in a new tab. |
| `wake`, `sample` | off | Test builds only: see sleeping slots and `sample` below. |

## Place a slot

```dart
const MuslimAd(slot: 'accueil', format: '320x50')
```

Use the slot names and formats chosen in your dashboard. Formats: `320x50`, `320x100`, `300x250`, `728x90`,
`240x400`, `160x600`. The format of a slot is fixed by its first request: to change it, change the name too.

The ad takes the width of its place, up to its format (`320x50` and `320x100` grow to 440 to fill a phone), centered
beyond. A place narrower than three quarters of the format shows nothing: give it more room or pick another format.
Nothing is drawn until the image and the badge are loaded, and nothing when there is no ad: never an empty frame.

| Parameter | What for |
|---|---|
| `preload` | For a screen opened often and briefly: once the ad is counted, the next one is fetched ahead and shown at the next display (if under 10 minutes old). |
| `lang` | This slot's language, if it differs from `configure`. |
| `onEmpty` | Called with the reason when a display ends with nothing shown (`no_ad`, `paused`, `pending`, `network`, `too_narrow`…), if you keep another ad network as a fallback. |
| `sleeping` | Your own ad in a slot you still rent out yourself (`loue-1`…), shown until its end date. After that date Muslim Ads ads take its place with no app update, and yours never comes back. |

## A new ad on each display

A slot asks for an ad when it appears, when the app comes back to the foreground, and when its language changes.
It never refreshes while the screen stays shown. For a screen the navigator keeps in memory, add the route observer,
so coming back to it (a pushed screen popped) asks for a new ad:

```dart
MaterialApp(navigatorObservers: [MuslimAds.routeObserver], …)
```

A slot reused for another item (a sheet reopened for another article) is a new display too: give it a new key,
`MuslimAd(key: ValueKey(article.id), …)`.

## Check it

Run a debug build (`flutter run`): every slot shows the Muslim Ads default ad with its badge, tapping it opens the
Muslim Ads site, and the badge opens "Why this ad". With `sample: ['store']`, the tap opens a store listing; with
`wake: true`, sleeping slots show the default ad. Remove both once checked.

A release build shows no ad until the Muslim Ads team has accepted the app: every slot gets `pending` and stays
hidden. That is expected.

Not on a TV: do not place slots in your Android TV or Google TV build (a TV often has no browser to open the ad).
If the same build runs on TVs, call `configure(apiUrl: '')` there.

## Store forms

Muslim Ads receives, for each ad shown or tapped: the time, the slot, the ad, the language, the platform and the
country (from the IP address; the address itself is not kept). The device keeps how many times it showed each ad per
day over 30 days. No identifier of the device, the user or for advertising.

**Google Play** (App content): Ads: "Yes, my app contains ads". Data safety: collected and shared, required,
encrypted in transit: App activity > App interactions (advertising or marketing; fraud prevention, security and
compliance), Location > Approximate location (advertising or marketing; analytics). Advertising ID: not used by
Muslim Ads.

**App Store** (App Store Connect): Age rating > Advertising: yes. App Privacy: collected, not linked to the user, not
used for tracking: Usage Data > Advertising Data (third-party advertising), Location > Coarse Location
(third-party advertising; analytics). No App Tracking Transparency prompt for Muslim Ads. In `PrivacyInfo.xcprivacy`,
add `NSPrivacyCollectedDataTypeAdvertisingData` and `NSPrivacyCollectedDataTypeCoarseLocation`, not linked, not
tracking, purpose `NSPrivacyCollectedDataTypePurposeThirdPartyAdvertising`.

Name Muslim Ads as your ad network in your privacy policy, with a link to https://muslimads.devndin.com. Apps for
children: ask us first.

## License

MIT
