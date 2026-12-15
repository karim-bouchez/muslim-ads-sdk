import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'logic.dart';
import 'model.dart';

/// An error worth fixing before publishing: a bad slot name or format, too many
/// slots, an unknown site key, or a request the server refused (HTTP 400, 413).
/// Transient states (`paused`, `pending`, `no_ad`, network…) are never reported.
class MuslimAdsError {
  const MuslimAdsError(this.code, {this.slot, this.status});

  /// `invalid_slot`, `too_many_slots`, `unknown_site`, `http_400` or `http_413`.
  final String code;
  final String? slot;
  final int? status;

  @override
  String toString() => 'MuslimAdsError($code${slot == null ? '' : ', slot: $slot'})';
}

/// Global setup of Muslim Ads. Call [configure] once, in `main()`.
abstract final class MuslimAds {
  /// Sets the site key (`ms_…`, from the Muslim Ads dashboard) and options.
  ///
  /// - [test]: defaults to [kDebugMode]. Test requests show the Muslim Ads
  ///   default ad and count nothing. Never hard-code `true`.
  /// - [apiUrl]: `''` shows no ad at all (store screenshots).
  /// - [lang]: the app's language; otherwise the app's locale, else the device's.
  /// - [wake], [sample]: test builds only (sleeping slots, `own` / `store` samples).
  /// - [onError]: the only errors to send to your crash reporter.
  /// - [openUrl]: for a browser app, opens links in a new tab instead of the system browser.
  static void configure({
    required String site,
    bool? test,
    String? apiUrl,
    String? lang,
    bool wake = false,
    List<String> sample = const [],
    void Function(MuslimAdsError error)? onError,
    Future<void> Function(Uri url)? openUrl,
  }) {
    Engine.instance.configure(Config(
      site: site,
      test: test ?? kDebugMode,
      apiUrl: (apiUrl ?? 'https://muslimads.devndin.com').replaceFirst(RegExp(r'/+$'), ''),
      lang: lang,
      wake: wake,
      sample: sample,
      onError: onError,
      openUrl: openUrl,
    ));
  }

  /// Optional: add to `navigatorObservers` so coming back to a screen (a pushed
  /// route popped) counts as a new display and asks for a new ad.
  static final RouteObserver<ModalRoute<dynamic>> routeObserver = RouteObserver<ModalRoute<dynamic>>();
}

class Config {
  const Config({
    required this.site,
    required this.test,
    required this.apiUrl,
    this.lang,
    this.wake = false,
    this.sample = const [],
    this.onError,
    this.openUrl,
  });

  final String site, apiUrl;
  final bool test, wake;
  final String? lang;
  final List<String> sample;
  final void Function(MuslimAdsError)? onError;
  final Future<void> Function(Uri)? openUrl;
}

class _Ask {
  _Ask(this.slot, this.format, this.lang);
  final String slot, format, lang;
  final completer = Completer<SlotAnswer>();
}

class _Imp {
  _Imp(this.imp, this.receivedAt, this.width);
  final String imp;
  final DateTime receivedAt;
  final double width;
}

/// Shared state of every slot: requests, impressions, clicks, storage.
class Engine with WidgetsBindingObserver {
  Engine._();

  static final instance = Engine._();

  static const serveTimeout = Duration(seconds: 5);
  static const retryAfterError = Duration(minutes: 1);
  static const preloadMaxAge = Duration(minutes: 10);

  Config? config;

  /// Created on first use; replaceable in tests.
  http.Client get client => _client ??= http.Client();
  set client(http.Client c) => _client = c;
  http.Client? _client;

  /// How images are loaded; replaceable in tests.
  ImageProvider Function(String url) image = NetworkImage.new;

  /// Bumps when [configure] is called again, so slots re-read the language.
  final configChanged = ValueNotifier<int>(0);

  final seen = SeenList();
  final _queue = <_Ask>[];
  Timer? _batch;
  final _failedAt = <String, DateTime>{};
  final _reported = <String>{};
  String? _impressionUrl;
  final _counted = <String>{};
  final _imps = <_Imp>[];
  bool _sendingImps = false;
  final _clicks = <String>[];
  final _preloaded = <String, (ServedAd, String)>{};
  final _preloading = <String>{};
  final _awake = <String, bool>{};
  Future<ViewLog?>? _views;
  bool _observing = false;

  void configure(Config c) {
    config = c;
    configChanged.value++;
  }

  @visibleForTesting
  void reset() {
    config = null;
    _client = null;
    image = NetworkImage.new;
    for (final list in [_queue, _imps]) {
      list.clear();
    }
    _batch?.cancel();
    _failedAt.clear();
    _reported.clear();
    _impressionUrl = null;
    _counted.clear();
    _clicks.clear();
    _preloaded.clear();
    _preloading.clear();
    _awake.clear();
    _views = null;
  }

  String? get platform => platformName(defaultTargetPlatform, isWeb: kIsWeb);

  /// No config, `apiUrl: ''`, web: nothing is asked and nothing is drawn.
  bool get enabled => config != null && config!.apiUrl.isNotEmpty && platform != null;

  void ensureObserving() {
    if (_observing) return;
    _observing = true;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    flushImpressions();
    for (final url in [..._clicks]) {
      _sendClick(url);
    }
  }

  // -------------------------------------------------------------------------
  // POST /v1/serve, batched.

  /// Asks for one slot. Slots asking within ~50 ms share one request.
  Future<SlotAnswer> request(String slot, String format, String lang) {
    final failed = _failedAt[slot];
    if (failed != null && DateTime.now().difference(failed) < retryAfterError) {
      return Future.value(const ErrorAnswer('retry_later', fromServer: false));
    }
    final ask = _Ask(slot, format, lang);
    _queue.add(ask);
    _batch ??= Timer(const Duration(milliseconds: 50), _flushQueue);
    return ask.completer.future;
  }

  void _flushQueue() {
    _batch = null;
    final asks = [..._queue];
    _queue.clear();
    final byLang = <String, List<_Ask>>{};
    for (final a in asks) {
      (byLang[a.lang] ??= []).add(a);
    }
    for (final group in byLang.values) {
      // The server takes 10 slots per request.
      for (var i = 0; i < group.length; i += 10) {
        _serve(group.sublist(i, i + 10 > group.length ? group.length : i + 10));
      }
    }
  }

  Future<void> _serve(List<_Ask> asks) async {
    final c = config!;
    final lang = asks.first.lang;
    final views = await _viewsForServe();
    final seenNow = seen.current(DateTime.now());
    final langs = deviceLanguages(PlatformDispatcher.instance.locales);
    final body = <String, Object>{
      'site': c.site,
      'lang': lang,
      if (langs.isNotEmpty) 'langs': langs,
      'platform': platform!,
      if (c.test) 'test': true,
      'slots': [
        for (final a in asks) {'key': a.slot, 'format': a.format}
      ],
      if (seenNow.isNotEmpty) 'seen': seenNow,
      if (views != null) 'viewsByDay': views,
      'client': clientName,
      if (c.test && c.wake) 'wake': true,
      if (c.test && c.sample.isNotEmpty) 'sample': c.sample,
    };
    List<SlotAnswer> answers;
    try {
      final res = await client
          .post(Uri.parse('${c.apiUrl}/v1/serve'),
              headers: {'Content-Type': 'application/json'}, body: jsonEncode(body))
          .timeout(serveTimeout);
      if (res.statusCode != 200) {
        if (reportedStatuses.contains(res.statusCode)) {
          _report(MuslimAdsError('http_${res.statusCode}', status: res.statusCode));
        }
        answers = [ErrorAnswer('http_${res.statusCode}', fromServer: false)];
      } else {
        final parsed = parseServe(res.body, DateTime.now());
        if (parsed.impressionUrl != null) _impressionUrl = parsed.impressionUrl;
        answers = parsed.slots;
      }
    } catch (_) {
      // Network, timeout or unreadable body: hidden, nothing to report.
      answers = [const ErrorAnswer('network', fromServer: false)];
    }
    final shared = answers.length == 1 && answers.first is ErrorAnswer && !(answers.first as ErrorAnswer).fromServer;
    for (var i = 0; i < asks.length; i++) {
      final ask = asks[i];
      // Answers come in the order the slots were asked.
      final answer = shared
          ? answers.first
          : i < answers.length
              ? answers[i]
              : const ErrorAnswer('missing', fromServer: false);
      // Sleep is not a failure: each display asks again, to count the publisher's own ad.
      if (answer is AdAnswer || answer is SleepAnswer) {
        _failedAt.remove(ask.slot);
      } else {
        _failedAt[ask.slot] = DateTime.now();
      }
      if (answer is ErrorAnswer && reportedSlotErrors.contains(answer.code)) {
        _report(MuslimAdsError(answer.code, slot: ask.slot));
      }
      if (answer is AdAnswer || (answer is ErrorAnswer && answer.fromServer)) markAwake(ask.slot);
      ask.completer.complete(answer);
    }
  }

  void _report(MuslimAdsError e) {
    // Once per session and slot: a bug repeated on every display would flood a crash reporter.
    if (_reported.add('${e.code}|${e.slot}')) config?.onError?.call(e);
  }

  // -------------------------------------------------------------------------
  // Preloading: at most one ad ahead per slot.

  void preload(String slot, String format, String lang, void Function(ServedAd) warm) {
    final key = '$slot|$format';
    final held = _preloaded[key];
    if (held != null && held.$2 == lang && _fresh(held.$1)) return;
    if (!_preloading.add(key)) return;
    request(slot, format, lang).then((answer) {
      _preloading.remove(key);
      if (answer is! AdAnswer) return;
      _preloaded[key] = (answer.ad, lang);
      warm(answer.ad);
    });
  }

  /// The preloaded ad if still under 10 minutes old and in this language; consumed.
  ServedAd? takePreloaded(String slot, String format, String lang) {
    final held = _preloaded.remove('$slot|$format');
    if (held == null || held.$2 != lang || !_fresh(held.$1)) return null;
    return held.$1;
  }

  bool _fresh(ServedAd ad) => DateTime.now().difference(ad.receivedAt) < preloadMaxAge;

  // -------------------------------------------------------------------------
  // Impressions.

  bool isCounted(String imp) => _counted.contains(imp);

  /// Once per `imp`. [ad] is null for the default ad and for a sleeping slot.
  void countImpression(String imp, DateTime receivedAt, double width, {String? ad}) {
    if (!_counted.add(imp)) return;
    if (ad != null) {
      seen.add(ad, DateTime.now());
      if (!(config?.test ?? true)) _recordView(ad);
    }
    _imps.add(_Imp(imp, receivedAt, width));
    flushImpressions();
  }

  Future<void> flushImpressions() async {
    final url = _impressionUrl;
    if (url == null || _sendingImps) return;
    final limit = DateTime.now().subtract(const Duration(hours: 1));
    _imps.removeWhere((p) => p.receivedAt.isBefore(limit));
    if (_imps.isEmpty) return;
    final batch = _imps.take(50).toList();
    _imps.removeRange(0, batch.length);
    _sendingImps = true;
    var again = true;
    try {
      final res = await client.post(Uri.parse(url),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            't': [
              for (final p in batch) {'t': p.imp, 'w': p.width.round()}
            ],
          }));
      // 4xx: the token is refused, sending it again changes nothing.
      if (res.statusCode >= 500) {
        _imps.insertAll(0, batch);
        again = false;
      }
    } catch (_) {
      _imps.insertAll(0, batch);
      again = false;
    } finally {
      _sendingImps = false;
    }
    if (again && _imps.isNotEmpty) await flushImpressions();
  }

  // -------------------------------------------------------------------------
  // viewsByDay, in shared_preferences.

  Future<ViewLog?> _loadViews() => _views ??= SharedPreferences.getInstance()
      .then<ViewLog?>((p) => pruneViews(parseViews(p.getString(viewsStorageKey)), DateTime.now()))
      .catchError((Object _) => null);

  /// Null when storage is unreadable or slower than 300 ms: the field is left out.
  Future<Map<String, List<int>>?> _viewsForServe() async {
    try {
      final log = await _loadViews().timeout(const Duration(milliseconds: 300));
      return log == null ? null : encodeViewsByDay(log, DateTime.now());
    } on TimeoutException {
      return null;
    }
  }

  void _recordView(String ad) {
    _loadViews().then((log) async {
      if (log == null) return;
      final next = addView(log, ad, DateTime.now());
      log
        ..clear()
        ..addAll(next);
      try {
        await (await SharedPreferences.getInstance()).setString(viewsStorageKey, jsonEncode(log));
      } catch (_) {}
    });
  }

  // -------------------------------------------------------------------------
  // Sleeping slots (`loue-…`): once a slot answered anything but `sleep`, the
  // publisher's own ad never comes back. Not stored in test builds.

  bool? awakeNow(String slot) => _awake[slot];

  Future<bool> isAwake(String slot) async {
    final known = _awake[slot];
    if (known != null) return known;
    var stored = false;
    if (!(config?.test ?? true)) {
      try {
        stored = (await SharedPreferences.getInstance()).getBool('muslim-ads.awake.$slot') ?? false;
      } catch (_) {}
    }
    return _awake[slot] ??= stored;
  }

  void markAwake(String slot) {
    if (_awake[slot] == true) return;
    _awake[slot] = true;
    if (config?.test ?? true) return;
    SharedPreferences.getInstance()
        .then((p) => p.setBool('muslim-ads.awake.$slot', true))
        .catchError((Object _) => false);
  }

  // -------------------------------------------------------------------------
  // Opening links.

  Future<void> openAd(ServedAd ad) async {
    final store = ad.store;
    if (store == null) return _open(Uri.parse(ad.click), external: true);
    // Count first: opening the store pauses the app and the request may never leave.
    // Never wait more than 700 ms; an unconfirmed click is sent again on resume.
    if (!_clicks.contains(ad.click)) {
      _clicks.add(ad.click);
      if (_clicks.length > 20) _clicks.removeAt(0);
    }
    await Future.any([_sendClick(ad.click), Future<void>.delayed(const Duration(milliseconds: 700))]);
    await _launch(Uri.parse(store.url), LaunchMode.externalApplication);
  }

  Future<void> _sendClick(String url) async {
    try {
      final res = await client.post(Uri.parse(url));
      if (res.statusCode >= 500) return;
    } catch (_) {
      return; // Kept for the next resume.
    }
    _clicks.remove(url);
  }

  /// "Why this ad": an in-app browser where there is one.
  Future<void> openInfo(ServedAd ad) => _open(Uri.parse(ad.info), external: false);

  Future<void> _open(Uri uri, {required bool external}) async {
    final custom = config?.openUrl;
    if (custom != null) {
      try {
        await custom(uri);
      } catch (_) {}
      return;
    }
    final inApp = !external && await supportsLaunchMode(LaunchMode.inAppBrowserView);
    await _launch(uri, inApp ? LaunchMode.inAppBrowserView : LaunchMode.externalApplication);
  }

  Future<void> _launch(Uri uri, LaunchMode mode) async {
    try {
      await launchUrl(uri, mode: mode);
    } catch (_) {
      // No app can open it: nothing else to do.
    }
  }
}
