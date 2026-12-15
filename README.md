# Muslim Ads SDK

Les paquets officiels de [Muslim Ads](https://muslimads.devndin.com) pour les applis : des pubs halal, relues une à une
par une personne avant d'être affichées. Un composant par espace pub : il demande la pub, l'affiche à la bonne taille
avec le badge « Muslim Ads », compte l'impression et ouvre le clic. Les règles (quelle pub, combien de fois une même
personne la voit) restent sur le serveur : une mise à jour du paquet suffit quand elles changent.

The official [Muslim Ads](https://muslimads.devndin.com) packages for apps: halal ads, read one by one by a person before
they run. One component per ad slot. It asks for the ad, shows it at the right size with the Muslim Ads badge, counts the
impression and opens the click. The rules stay on the server.

| | Install | Docs |
|---|---|---|
| React Native, Expo | `npx expo install @muslim-ads/react-native @react-native-async-storage/async-storage` | [react-native/](react-native/README.md) |
| Electron, Tauri (React) | the same package, `@muslim-ads/react-native/web` | [react-native/](react-native/README.md#electron-tauri) |
| Flutter | `flutter pub add muslim_ads` | [flutter/](flutter/README.md) |
| iOS, macOS (Swift) | Swift Package Manager: `https://github.com/karim-bouchez/muslim-ads-sdk`, product `MuslimAds` | [swift/](swift/README.md) |
| Android (Kotlin) | `implementation("com.devndin:muslim-ads:1.0.0")` | [android/](android/README.md) |

Your app's key (`ms_…`) is in your Muslim Ads dashboard, on your app's page. Another stack (Unity, .NET MAUI…): the HTTP
guide at https://muslimads.devndin.com/installer does the same with three calls.

MIT License.
