# @muslim-ads/react-native

Show [Muslim Ads](https://muslimads.devndin.com) in a React Native or Expo app: halal ads, read one by one by a person
before they run. One component per ad slot. It asks for the ad, shows it at the right size with the Muslim Ads badge,
counts the impression and opens the click. The rules (which ad, how often a person sees it) stay on the server.

## Install

```sh
npx expo install @muslim-ads/react-native @react-native-async-storage/async-storage
# or: npm install @muslim-ads/react-native @react-native-async-storage/async-storage
```

AsyncStorage keeps, on the phone, how many times each ad was shown each day (`viewsByDay`): the server uses it so that
nobody sees an ad more often than its advertiser chose. Nothing else is stored, and no identifier is ever sent.

## Use

Once, when the app starts:

```ts
import { MuslimAds } from "@muslim-ads/react-native";

MuslimAds.configure({ site: "ms_xxxxxxxxxx" }); // your app's key, from your Muslim Ads dashboard
```

Where the ad goes:

```tsx
import { MuslimAd } from "@muslim-ads/react-native";

<MuslimAd slot="home" format="320x50" />
```

- `slot`: a short name, lowercase with dashes. **A slot's format is fixed at its first request**: to change the
  format, change the name too.
- `format`: `320x50`, `320x100`, `728x90`, `300x250`, `240x400` or `160x600`. The ad takes the width of its place, at
  most the format's (`320x50` and `320x100` grow to 440 to fill a phone), and shows nothing under three quarters of it.
- `lang`: the language the app shows now (`fr`, `en`, `ar`…). Defaults to the one given to `configure`, then the
  device's. Change it and the slot asks again.
- `focused`: for a screen that navigation keeps mounted, pass `useIsFocused()` (React Navigation, Expo Router). Coming
  back to the screen shows a new ad, and a hidden screen counts nothing.
- `preload`: for a screen opened often and briefly, the next ad is fetched once this one is counted.
- `onSize(height)`: the height the slot takes, 0 when it shows nothing (to move a floating button above the ad).
- `onPress`: called on a tap on the ad or its badge, before the link opens (a haptic, an analytics event).
- `onEmpty(reason)`: nothing to show this time. If you keep another ad network as a fallback, show it only for
  `no_ad`, `no_language` and `pending`.

The component renders nothing while there is no ad: no empty frame, and the screen never waits for it.

### Development builds

In a development build (`__DEV__`), the slot shows the Muslim Ads default ad and nothing is counted, but your app and
its slots appear in your dashboard. If your preview builds are not `__DEV__` but must not count, pass
`test: true` for them; never hard-code it in a published build. A published build shows nothing until the Muslim Ads
team has accepted your app: that is expected.

### Options of `configure`

| Option | What for |
|---|---|
| `test` | Development build (default `__DEV__`) |
| `apiUrl` | `""` turns every ad off (store screenshots) |
| `lang`, `langs` | The app's language; the device languages, in the user's order |
| `onError` | Only the mistakes in your code (`invalid_slot`, `too_many_slots`, `unknown_site`, HTTP 400 and 413): send them to Sentry or Crashlytics. Pauses, no ad, no network are normal and never reported |
| `onStore` | The ad leads to an App Store or Google Play page: present it in the app and return `true` |
| `openUrl` | Your app is a browser: open the click and the badge in a new tab |
| `wake`, `sample` | Test only: see a sleeping slot awake, or the default ad as `own` or with `store` |

### A slot you rent out yourself

If you already sell a place to an advertiser until a date, put their ad inside the slot your dashboard names
(`loue-1`…). It stays until the date, then Muslim Ads ads take its place, without a new version of the app:

```tsx
<MuslimAd slot="loue-1" format="320x50">
  <YourOwnAd />
</MuslimAd>
```

## Electron, Tauri

A desktop app made with React in a web view uses the same package, from `@muslim-ads/react-native/web` (it draws with
the DOM). Tauri does not open `window.open` in the system browser: pass `openUrl` with its opener plugin.

## Stores

Declare the ads before releasing the version that has the slot:

- **Google Play**, App content: Ads, yes. Data safety: App interactions and Approximate location, collected and
  shared, for advertising (and fraud prevention). No device or advertising ID.
- **App Store**, App Privacy: Advertising Data and Coarse Location, not linked to the user, not used for tracking,
  for third-party advertising. Age rating: Advertising, yes. No tracking prompt for Muslim Ads.
- Your privacy policy names Muslim Ads as the ad network, with a link to https://muslimads.devndin.com.

Full guide: https://muslimads.devndin.com/installer
