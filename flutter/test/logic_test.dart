import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale, Size;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muslim_ads/src/logic.dart';
import 'package:muslim_ads/src/model.dart';

void main() {
  final now = DateTime(2026, 12, 15, 10);

  group('viewsByDay', () {
    test('counts per local day, today first, trailing zeros trimmed', () {
      final log = <String, Map<String, int>>{
        'a': {'2026-12-15': 2, '2026-12-13': 1},
        'b': {'2026-12-14': 3},
      };
      expect(encodeViewsByDay(log, now), {
        'a': [2, 0, 1],
        'b': [0, 3],
      });
    });

    test('is {} when nothing was seen', () {
      expect(encodeViewsByDay({}, now), isEmpty);
    });

    test('forgets what is 30 days old or more, and future days', () {
      final log = <String, Map<String, int>>{
        'old': {'2026-11-15': 4},
        'edge': {'2026-11-16': 1},
        'future': {'2026-12-16': 1},
      };
      expect(encodeViewsByDay(log, now), {
        'edge': [...List.filled(29, 0), 1],
      });
    });

    test('addView moves the ad first and keeps 100 ads', () {
      var log = <String, Map<String, int>>{};
      for (var i = 0; i < 105; i++) {
        log = addView(log, 'ad$i', now);
      }
      log = addView(log, 'ad10', now);
      expect(log.length, 100);
      expect(log.keys.first, 'ad10');
      expect(log['ad10'], {'2026-12-15': 2});
      expect(log.containsKey('ad0'), isFalse);
      expect(encodeViewsByDay(log, now).keys.first, 'ad10');
    });

    test('a day across a daylight saving change is still one day', () {
      final log = <String, Map<String, int>>{
        'a': {'2026-03-28': 1},
      };
      expect(encodeViewsByDay(log, DateTime(2026, 3, 30, 1)), {
        'a': [0, 0, 1],
      });
    });

    test('damaged storage starts again', () {
      expect(parseViews('not json'), isEmpty);
      expect(parseViews('[1,2]'), isEmpty);
      expect(parseViews('{"a":{"2026-12-15":"x","2026-12-14":2},"b":3}'), {
        'a': {'2026-12-14': 2},
      });
      expect(parseViews(null), isEmpty);
    });
  });

  test('seen keeps one hour, 60 ads, most recent first', () {
    final seen = SeenList();
    seen.add('old', now.subtract(const Duration(minutes: 61)));
    for (var i = 0; i < 65; i++) {
      seen.add('ad$i', now);
    }
    seen.add('ad30', now);
    final list = seen.current(now);
    expect(list.length, 60);
    expect(list.first, 'ad30');
    expect(list, isNot(contains('old')));
  });

  group('sizing', () {
    test('phone formats grow to 440, others stop at their width', () {
      expect(adWidth(400, 320), 400);
      expect(adWidth(600, 320), 440);
      expect(adWidth(1000, 728), 728);
      expect(adWidth(double.infinity, 300), 300);
    });

    test('nothing under three quarters of the format', () {
      expect(adWidth(239, 320), isNull);
      expect(adWidth(240, 320), 240);
    });

    test('zones are fractions of the drawn ad', () {
      expect(const AdZone(0.5, 0, 0.25, 0.5).toRect(const Size(400, 62.5)).width, 100);
    });
  });

  test('badge label follows the app language, English otherwise', () {
    expect(badgeLabel('fr-FR'), 'Muslim Ads : pourquoi cette pub ?');
    expect(badgeLabel('ms'), 'Muslim Ads: mengapa iklan ini?');
    expect(badgeLabel('ja'), 'Muslim Ads: why this ad?');
  });

  test('platform and languages', () {
    expect(platformName(TargetPlatform.iOS, isWeb: false), 'ios');
    expect(platformName(TargetPlatform.windows, isWeb: false), 'desktop');
    expect(platformName(TargetPlatform.android, isWeb: true), isNull);
    final many = [for (var i = 0; i < 12; i++) Locale('l$i')];
    expect(deviceLanguages([const Locale('fr', 'FR'), const Locale('fr', 'FR'), ...many]).length, 10);
    expect(deviceLanguages([const Locale('fr', 'FR')]), ['fr-FR']);
  });

  group('serve response', () {
    const ad = {
      'key': 'accueil',
      'format': '320x50',
      'ad': 'x1',
      'img': 'https://e/i.webp',
      'w': 320,
      'h': 50,
      'alt': 'Alt',
      'click': 'https://e/c',
      'imp': 'imp1',
      'info': 'https://e/why',
      'lang': 'ar',
      'dir': 'rtl',
      'house': false,
      'radius': 8,
      'badge': {'x': 0, 'y': 0, 'w': 0.23, 'h': 0.5},
      'mark': {'x': 0, 'y': 0, 'w': 0.21, 'h': 0.28, 'src': 'https://e/badge.png', 'svg': 'https://e/b.svg'},
      'store': {'kind': 'play', 'id': 'com.x', 'url': 'https://play/x'},
      'somethingNew': {'a': 1},
    };

    test('reads ads, sleep, errors, and ignores unknown fields', () {
      final body = '{"slots":[${_json(ad)},'
          '{"key":"loue-1","format":"320x50","sleep":true,"error":"sleep","imp":"s1"},'
          '{"key":"x","error":"no_ad"},{"key":"y","img":"only"}],'
          '"impressionUrl":"https://e/v1/i","extra":true}';
      final r = parseServe(body, now);
      expect(r.impressionUrl, 'https://e/v1/i');
      final served = (r.slots[0] as AdAnswer).ad;
      expect(served.ad, 'x1');
      expect(served.rtl, isTrue);
      expect(served.store!.url, 'https://play/x');
      expect(served.markSrc, 'https://e/badge.png');
      expect((r.slots[1] as SleepAnswer).imp, 's1');
      expect((r.slots[2] as ErrorAnswer).code, 'no_ad');
      expect((r.slots[3] as ErrorAnswer).code, 'invalid_answer');
    });

    test('a default ad has a null ad id', () {
      final r = parseServe('{"slots":[${_json({...ad, 'ad': null, 'house': true})}]}', now);
      expect((r.slots.single as AdAnswer).ad.ad, isNull);
    });

    test('a body that is not an object throws', () {
      expect(() => parseServe('[]', now), throwsFormatException);
    });
  });

  test('client matches the pubspec version', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('\nversion: $packageVersion\n'));
    expect(clientName, 'flutter/$packageVersion');
  });
}

String _json(Map<String, Object?> m) => jsonEncode(m);
