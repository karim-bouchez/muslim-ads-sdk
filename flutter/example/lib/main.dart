import 'package:material_ui/material_ui.dart';
import 'package:muslim_ads/muslim_ads.dart';

void main() {
  // Your site key, from "Add a site" in the Muslim Ads dashboard.
  // Debug builds are test builds: the Muslim Ads default ad, nothing counted.
  MuslimAds.configure(
    site: 'ms_xxxxxxxxxx',
    onError: (error) =>
        debugPrint('Muslim Ads: $error'), // Send it to your crash reporter.
  );
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      // Coming back to a screen asks for a new ad.
      navigatorObservers: [MuslimAds.routeObserver],
      home: Scaffold(
        appBar: AppBar(title: const Text('Muslim Ads')),
        body: const Column(
          children: [
            Expanded(child: Center(child: Text('Your screen'))),
            Padding(
              padding: EdgeInsets.all(8),
              child: MuslimAd(slot: 'accueil', format: '320x50'),
            ),
          ],
        ),
      ),
    );
  }
}
