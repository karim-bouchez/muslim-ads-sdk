# Muslim Ads for iOS and macOS (Swift)

Show [Muslim Ads](https://muslimads.devndin.com) in a SwiftUI or UIKit app. iOS 15+, macOS 12+, no dependencies.
On tvOS it compiles but shows nothing and asks for nothing: no ads on a TV.

## Install

In Xcode: File → Add Package Dependencies…, enter `https://github.com/karim-bouchez/muslim-ads-sdk`, rule
"Up to Next Major Version" from `1.0.0`, and add the `MuslimAds` product to your app target.

Or in `Package.swift`:

```swift
.package(url: "https://github.com/karim-bouchez/muslim-ads-sdk", from: "1.0.0"),
// and in your target:
.product(name: "MuslimAds", package: "muslim-ads-sdk"),
```

## Configure, once at launch

```swift
import MuslimAds

@main
struct MyApp: App {
    init() {
        MuslimAds.configure(site: "ms_…") // your key, from the Muslim Ads dashboard
    }
    var body: some Scene { WindowGroup { ContentView() } }
}
```

Options: `lang` (the language your app is displayed in; defaults to the app's, else the phone's; call `configure`
again when the user changes it), `onError` (see below), `openUrl` (a browser app opens ad links in a new tab),
`enabled: false` (no ads at all, for store screenshots).

`onError` only receives mistakes to fix before release: `invalid_slot`, `too_many_slots`, `unknown_site` (check
your `site` key), HTTP 400 and 413. Send them to your crash reporter. Passing states (`paused`, `pending`,
`no_ad`, network…) never reach it.

## Place a slot

```swift
MuslimAd(slot: "accueil", format: "320x50")
```

Formats: `320x50`, `320x100`, `300x250`, `728x90`, `240x400`, `160x600`. A slot's format is fixed by its first
request: to change format, change the name too.

The view takes the width of its place, up to the format's width (phone banners, `320x50` and `320x100`, grow up to
440 points), and shows nothing when the place is narrower than ¾ of the format. It asks for an ad at each display
(appearing, coming back to the screen or the app, a new language), never refreshes while shown, counts the ad once
half of it has been on screen for one second, and opens it on tap. Use `.id(item.id)` when the same view is reused
for another item, so it counts as a new display.

- `preload: true`: for a screen opened often and briefly; the next ad is asked ahead and shown at once.
- `onEmpty: { reason in … }`: nothing is shown. If you keep another network as a fallback, show it only for
  `no_ad`, `no_language` and `pending`.
- A slot you still rent out yourself (`loue-1`…): pass your ad as content. It is shown until the slot's date, then
  never again:

```swift
MuslimAd(slot: "loue-1", format: "320x50") {
    MyCurrentSponsorBanner()
}
```

## UIKit

```swift
let ad = MuslimAdUIView(slot: "accueil", format: "320x50")
stackView.addArrangedSubview(ad)
```

Pin its leading and trailing edges; its height follows the ad on iOS 16+ (on iOS 15, give it a height). Pass
`sleeping:` with your own view for a `loue-…` slot.

## Test builds

In DEBUG builds, `test` is on: the slot shows the default Muslim Ads ad, nothing is counted, and your app and
slots still appear in your dashboard. If your debug configuration is not named "Debug", pass it yourself:

```swift
#if DEBUG
let test = true
#else
let test = false
#endif
MuslimAds.configure(site: "ms_…", test: test)
```

Never ship a release build with `test: true`. A release build shows no ad until the Muslim Ads team accepts your
app: every slot gets `pending` and stays empty. That is expected.

In test builds only: `wake: true` shows the default ad in slots that are asleep (`loue-…`), and
`sample: ["own", "store"]` shows the default ad as one of your own products, or opening an App Store page. Check,
then remove them.

## App Store Connect

Declare ads before releasing the version that contains a slot:

- **Age rating** → app capabilities: **Advertising**: yes.
- **App Privacy**: data collected, **not linked** to the user's identity, **not used for tracking**:
  - Usage Data → **Advertising Data**: third-party advertising.
  - Location → **Coarse Location** (the country, from the IP address): third-party advertising; analytics.
- **No App Tracking Transparency prompt** for Muslim Ads: no identifier, no cookie, nothing links the user to other
  apps or sites.
- **Privacy manifest** (`PrivacyInfo.xcprivacy`), if your app has one: add `NSPrivacyCollectedDataTypeAdvertisingData`
  and `NSPrivacyCollectedDataTypeCoarseLocation` to `NSPrivacyCollectedDataTypes`, each with
  `NSPrivacyCollectedDataTypeLinked` and `NSPrivacyCollectedDataTypeTracking` set to `false` and the purpose
  `NSPrivacyCollectedDataTypePurposeThirdPartyAdvertising`.
- Slots go in the app only: never in a widget, a notification, an extension or a keyboard (guideline 2.5.18).
- Your privacy policy names Muslim Ads as ad network, with a link to https://muslimads.devndin.com.
- An app for children (Kids category): do not install it; Muslim Ads is not certified for that yet.

What Muslim Ads receives: for each ad seen or tapped, the time, slot, ad, language, platform and country. The IP
address is not kept. The phone keeps how many times it showed each ad per day over 30 days, to respect each
advertiser's frequency limit.
