import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart' show TargetPlatform;

/// Package version, sent as `client` so the publisher's dashboard knows the app is up to date.
const packageVersion = '1.0.0';
const clientName = 'flutter/$packageVersion';

// ---------------------------------------------------------------------------
// viewsByDay: how many times this device showed each ad, per local day.

/// `{ad: {"YYYY-MM-DD": n}}`, the most recently seen ad first.
typedef ViewLog = Map<String, Map<String, int>>;

const viewsStorageKey = 'muslim-ads.views.v2';
const viewsDays = 30;
const viewsMaxAds = 100;

String dayKey(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

String _two(int n) => n.toString().padLeft(2, '0');

/// Days between [now]'s local day and [key]; null if [key] is not a date.
/// Computed on UTC dates so a daylight saving change never skews it.
int? daysAgo(String key, DateTime now) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(key);
  if (m == null) return null;
  final day = DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
  return DateTime.utc(now.year, now.month, now.day).difference(day).inDays;
}

/// Reads the stored log; anything unreadable starts again from nothing.
ViewLog parseViews(String? raw) {
  final log = <String, Map<String, int>>{};
  if (raw == null) return log;
  try {
    final data = jsonDecode(raw);
    if (data is! Map) return log;
    for (final MapEntry(:key, :value) in data.entries) {
      if (key is! String || value is! Map) continue;
      final days = <String, int>{
        for (final e in value.entries)
          if (e.key is String && e.value is int) e.key as String: e.value as int,
      };
      if (days.isNotEmpty) log[key] = days;
    }
  } on FormatException {
    // Damaged storage: start again.
  }
  return log;
}

/// Forgets days older than 30 (or in the future, after a clock change) and keeps 100 ads.
ViewLog pruneViews(ViewLog log, DateTime now) {
  final kept = <String, Map<String, int>>{};
  for (final MapEntry(key: ad, value: days) in log.entries) {
    if (kept.length >= viewsMaxAds) break;
    final recent = <String, int>{
      for (final e in days.entries)
        if (e.value > 0 && (daysAgo(e.key, now) ?? -1) >= 0 && daysAgo(e.key, now)! < viewsDays) e.key: e.value,
    };
    if (recent.isNotEmpty) kept[ad] = recent;
  }
  return kept;
}

/// One more view of [ad] today; [ad] moves first (most recent).
ViewLog addView(ViewLog log, String ad, DateTime now) {
  final today = dayKey(now);
  final days = Map<String, int>.of(log[ad] ?? const {});
  days[today] = (days[today] ?? 0) + 1;
  return pruneViews({
    ad: days,
    for (final e in log.entries)
      if (e.key != ad) e.key: e.value
  }, now);
}

/// The request field: `{ad: [today, yesterday, …]}`, trailing zeros trimmed.
Map<String, List<int>> encodeViewsByDay(ViewLog log, DateTime now) {
  final out = <String, List<int>>{};
  for (final MapEntry(key: ad, value: days) in pruneViews(log, now).entries) {
    final counts = List<int>.filled(viewsDays, 0);
    days.forEach((day, n) => counts[daysAgo(day, now)!] += n);
    var end = counts.length;
    while (end > 0 && counts[end - 1] == 0) {
      end--;
    }
    if (end > 0) out[ad] = counts.sublist(0, end);
  }
  return out;
}

// ---------------------------------------------------------------------------
// seen: ads whose impression left in the last hour, in memory only.

class SeenList {
  final _items = <(String, DateTime)>[];

  void add(String ad, DateTime now) {
    _items.removeWhere((e) => e.$1 == ad);
    _items.insert(0, (ad, now));
    if (_items.length > 60) _items.removeLast();
  }

  List<String> current(DateTime now) {
    _items.removeWhere((e) => now.difference(e.$2) > const Duration(hours: 1));
    return [for (final e in _items) e.$1];
  }
}

// ---------------------------------------------------------------------------
// Sizing.

/// Phone formats (`320x50`, `320x100`) may grow to 440 to fill a phone screen.
double maxAdWidth(int w) => w == 320 ? 440 : w.toDouble();

/// Width to draw the ad at, or null when the place is under three quarters of the format.
double? adWidth(double available, int w) {
  if (available.isInfinite) return maxAdWidth(w);
  if (available < w * 0.75) return null;
  return math.min(available, maxAdWidth(w));
}

// ---------------------------------------------------------------------------
// Request fields.

/// `platform`: null where the package shows no ad (web, Fuchsia).
String? platformName(TargetPlatform p, {required bool isWeb}) {
  if (isWeb) return null;
  return switch (p) {
    TargetPlatform.iOS => 'ios',
    TargetPlatform.android => 'android',
    TargetPlatform.macOS || TargetPlatform.windows || TargetPlatform.linux => 'desktop',
    _ => null,
  };
}

/// `langs`: the device languages in settings order, 10 at most.
List<String> deviceLanguages(List<Locale> locales) =>
    {for (final l in locales) l.toLanguageTag()}.where((t) => t != 'und').take(10).toList();

// ---------------------------------------------------------------------------
// Accessibility label of the badge, in the app's language (English otherwise).

const _badgeLabels = {
  'fr': 'Muslim Ads : pourquoi cette pub ?',
  'en': 'Muslim Ads: why this ad?',
  'ar': 'Muslim Ads: لماذا هذا الإعلان؟',
  'es': 'Muslim Ads: ¿por qué este anuncio?',
  'de': 'Muslim Ads: Warum diese Werbung?',
  'it': 'Muslim Ads: perché questo annuncio?',
  'pt': 'Muslim Ads: por que este anúncio?',
  'nl': 'Muslim Ads: waarom deze advertentie?',
  'tr': 'Muslim Ads: Neden bu reklam?',
  'id': 'Muslim Ads: mengapa iklan ini?',
  'ms': 'Muslim Ads: mengapa iklan ini?',
  'ur': 'Muslim Ads: یہ اشتہار کیوں؟',
};

String badgeLabel(String lang) => _badgeLabels[lang.toLowerCase().split(RegExp('[-_]')).first] ?? _badgeLabels['en']!;
