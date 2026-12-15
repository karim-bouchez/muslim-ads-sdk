import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muslim_ads/muslim_ads.dart';
import 'package:muslim_ads/src/engine.dart';
import 'package:muslim_ads/src/model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// A 1×1 transparent PNG.
final _png =
    base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');

const _ad = {
  'key': 'accueil',
  'ad': 'x1',
  'img': 'https://e/i.webp',
  'w': 320,
  'h': 50,
  'alt': 'Alt',
  'click': 'https://e/c',
  'imp': 'imp1',
  'info': 'https://e/why',
  'lang': 'fr',
  'dir': 'ltr',
  'house': false,
  'radius': 8,
  'badge': {'x': 0.77, 'y': 0, 'w': 0.23, 'h': 0.5},
  'mark': {'x': 0.79, 'y': 0, 'w': 0.21, 'h': 0.28, 'src': 'https://e/badge.png'},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<http.Request> requests;
  late List<MuslimAdsError> errors;
  final engine = Engine.instance;

  void serve(http.Response Function(http.Request) handler, {bool test = false}) {
    engine.reset();
    SharedPreferences.setMockInitialValues({});
    requests = [];
    errors = [];
    MuslimAds.configure(site: 'ms_test', test: test, lang: 'fr', onError: errors.add);
    engine.client = MockClient((r) async {
      requests.add(r);
      return handler(r);
    });
  }

  http.Response json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

  test('slots asking together share one request, answers in order', () async {
    serve((r) => json({
          'slots': [
            _ad,
            {'key': 'b', 'error': 'no_ad'},
          ],
          'impressionUrl': 'https://e/v1/i',
        }));
    final a = engine.request('accueil', '320x50', 'fr');
    final b = engine.request('b', '300x250', 'fr');
    final answers = await Future.wait([a, b]);
    expect(requests, hasLength(1));
    final body = jsonDecode(requests.single.body) as Map;
    expect(body['site'], 'ms_test');
    expect(body['client'], 'flutter/1.0.0');
    expect(body['platform'], 'android');
    expect(body['viewsByDay'], <String, Object>{});
    expect(body.containsKey('test'), isFalse);
    expect(body.containsKey('seen'), isFalse);
    expect(body['slots'], [
      {'key': 'accueil', 'format': '320x50'},
      {'key': 'b', 'format': '300x250'},
    ]);
    expect(answers[0], isA<AdAnswer>());
    expect((answers[1] as ErrorAnswer).code, 'no_ad');
    expect(errors, isEmpty);
  });

  test('more than 10 slots, or two languages, make separate requests', () async {
    serve((r) {
      final slots = (jsonDecode(r.body) as Map)['slots'] as List;
      return json({
        'slots': [for (final _ in slots) _ad],
      });
    });
    await Future.wait([
      for (var i = 0; i < 12; i++) engine.request('s$i', '320x50', 'fr'),
      engine.request('en', '320x50', 'en'),
    ]);
    expect(requests.map((r) => ((jsonDecode(r.body) as Map)['slots'] as List).length), [10, 2, 1]);
  });

  test('after a failure the slot waits one minute; sleep is not a failure', () async {
    serve((r) => json({
          'slots': [
            {'key': 'a', 'error': 'paused'},
          ],
        }));
    await engine.request('a', '320x50', 'fr');
    final again = await engine.request('a', '320x50', 'fr');
    expect((again as ErrorAnswer).code, 'retry_later');
    expect(requests, hasLength(1));

    serve((r) => json({
          'slots': [
            {'key': 'loue-1', 'sleep': true, 'error': 'sleep', 'imp': 's1'},
          ],
        }));
    expect(await engine.request('loue-1', '320x50', 'fr'), isA<SleepAnswer>());
    expect(await engine.request('loue-1', '320x50', 'fr'), isA<SleepAnswer>());
    expect(requests, hasLength(2));
  });

  test('reports only code errors, once', () async {
    serve((r) => json({
          'slots': [
            {'key': 'a', 'error': 'invalid_slot'},
            {'key': 'b', 'error': 'pending'},
          ],
        }));
    await Future.wait([engine.request('a', '999x1', 'fr'), engine.request('b', '320x50', 'fr')]);
    expect(errors.map((e) => '${e.code} ${e.slot}'), ['invalid_slot a']);

    serve((r) => json({'error': 'invalid_json'}, 400));
    expect((await engine.request('a', '320x50', 'fr') as ErrorAnswer).fromServer, isFalse);
    expect(errors.single.code, 'http_400');

    serve((r) => json({}, 503));
    await engine.request('a', '320x50', 'fr');
    expect(errors, isEmpty);
  });

  test('impressions: sent once with width, seen and viewsByDay updated', () async {
    serve((r) {
      if (r.url.path == '/v1/i') return http.Response('', 204);
      return json({
        'slots': [_ad],
        'impressionUrl': 'https://e/v1/i',
      });
    });
    final ad = (await engine.request('accueil', '320x50', 'fr') as AdAnswer).ad;
    engine.countImpression(ad.imp, ad.receivedAt, 358.4, ad: ad.ad);
    engine.countImpression(ad.imp, ad.receivedAt, 358.4, ad: ad.ad);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final imps = requests.where((r) => r.url.path == '/v1/i').toList();
    expect(imps.single.body, '{"t":[{"t":"imp1","w":358}]}');

    await engine.request('next', '320x50', 'fr');
    final body = jsonDecode(requests.last.body) as Map;
    expect(body['seen'], ['x1']);
    expect(body['viewsByDay'], {
      'x1': [1],
    });
  });

  test('test builds send test, wake and sample, and count no views', () async {
    serve(
      (r) => r.url.path == '/v1/i'
          ? http.Response('', 204)
          : json({
              'slots': [_ad],
              'impressionUrl': 'https://e/v1/i',
            }),
    );
    MuslimAds.configure(site: 'ms_test', test: true, wake: true, sample: const ['store'], lang: 'fr');
    final ad = (await engine.request('accueil', '320x50', 'fr') as AdAnswer).ad;
    engine.countImpression(ad.imp, ad.receivedAt, 320, ad: ad.ad);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await engine.request('next', '320x50', 'fr');
    final body = jsonDecode(requests.last.body) as Map;
    expect(body['test'], isTrue);
    expect(body['wake'], isTrue);
    expect(body['sample'], ['store']);
    expect(body['viewsByDay'], <String, Object>{});
  });

  group('widget', () {
    setUp(() => VisibilityDetectorController.instance.updateInterval = Duration.zero);

    Widget app(Widget child) => Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(data: const MediaQueryData(size: Size(400, 800)), child: Center(child: child)),
        );

    testWidgets('a sleeping slot keeps the publisher ad and counts its imp', (tester) async {
      serve((r) => r.url.path == '/v1/i'
          ? http.Response('', 204)
          : json({
              'slots': [
                {'key': 'loue-1', 'sleep': true, 'error': 'sleep', 'imp': 's1'},
              ],
              'impressionUrl': 'https://e/v1/i',
            }));
      await tester.pumpWidget(app(const MuslimAd(
        slot: 'loue-1',
        format: '320x50',
        sleeping: SizedBox(width: 320, height: 50, child: Text('Their ad')),
      )));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      expect(find.text('Their ad'), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      expect(requests.where((r) => r.url.path == '/v1/i').single.body, '{"t":[{"t":"s1","w":320}]}');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an ad: width, badge, taps, impression and preload', (tester) async {
      serve((r) => r.url.path == '/v1/i'
          ? http.Response('', 204)
          : json({
              'slots': [
                {..._ad, 'imp': 'imp${requests.length}'},
              ],
              'impressionUrl': 'https://e/v1/i',
            }));
      final opened = <Uri>[];
      MuslimAds.configure(
          site: 'ms_test', test: false, lang: 'fr', openUrl: (u) async => opened.add(u), onError: errors.add);
      engine.image = (_) => MemoryImage(_png);
      await tester.pumpWidget(
          app(const SizedBox(width: 400, child: MuslimAd(slot: 'accueil', format: '320x50', preload: true))));
      await tester.pump(const Duration(milliseconds: 60));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      final box = tester.getSize(find.byType(ClipRRect));
      expect(box, const Size(400, 62.5));
      expect(find.bySemanticsLabel('Muslim Ads : pourquoi cette pub ?'), findsOneWidget);

      await tester.tapAt(tester.getTopLeft(find.byType(ClipRRect)) + const Offset(20, 30));
      await tester.tapAt(tester.getTopRight(find.byType(ClipRRect)) + const Offset(-20, 5));
      expect(opened, [Uri.parse('https://e/c'), Uri.parse('https://e/why')]);

      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      for (var i = 0; i < 2; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(requests.where((r) => r.url.path == '/v1/i').single.body, '{"t":[{"t":"imp1","w":400}]}');
      // The next ad was asked once the first one was counted, with seen up to date.
      final serves = requests.where((r) => r.url.path == '/v1/serve').toList();
      expect(serves, hasLength(2));
      expect((jsonDecode(serves.last.body) as Map)['seen'], ['x1']);

      // Back to the foreground: a new display shows the preloaded ad (same size, same
      // place, so the visibility detector reports nothing new) and still counts it.
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 500));
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      expect(requests.where((r) => r.url.path == '/v1/i').last.body, '{"t":[{"t":"imp3","w":400}]}');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('too narrow: nothing drawn', (tester) async {
      serve((r) => json({
            'slots': [_ad],
            'impressionUrl': 'https://e/v1/i',
          }));
      engine.image = (_) => MemoryImage(_png);
      final reasons = <String>[];
      await tester
          .pumpWidget(app(SizedBox(width: 200, child: MuslimAd(slot: 'a', format: '320x50', onEmpty: reasons.add))));
      await tester.pump(const Duration(milliseconds: 60));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      expect(find.byType(ClipRRect), findsNothing);
      expect(reasons, ['too_narrow']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('nothing is drawn and onEmpty says why', (tester) async {
      serve((r) => json({
            'slots': [
              {'key': 'a', 'error': 'no_ad'},
            ],
          }));
      final reasons = <String>[];
      await tester.pumpWidget(app(MuslimAd(slot: 'a', format: '320x50', onEmpty: reasons.add)));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();
      expect(reasons, ['no_ad']);
      expect(find.byType(Image), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('apiUrl empty: no request at all', (tester) async {
      serve((r) => json({}));
      MuslimAds.configure(site: 'ms_test', apiUrl: '');
      final reasons = <String>[];
      await tester.pumpWidget(app(MuslimAd(slot: 'a', format: '320x50', onEmpty: reasons.add)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(requests, isEmpty);
      expect(reasons, ['disabled']);
    });
  });
}
