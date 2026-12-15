import 'dart:async';
import 'dart:ui' show LocaleStringAttribute, PlatformDispatcher;

import 'package:flutter/semantics.dart' show AttributedString;
import 'package:flutter/widgets.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'engine.dart';
import 'logic.dart';
import 'model.dart';

/// One Muslim Ads slot. It asks for an ad on each display, shows it once its
/// image and badge are loaded, counts the impression and opens the link.
/// It draws nothing when there is nothing to show: never an empty frame.
class MuslimAd extends StatefulWidget {
  const MuslimAd({
    super.key,
    required this.slot,
    required this.format,
    this.preload = false,
    this.lang,
    this.onEmpty,
    this.sleeping,
  });

  /// The slot name, as chosen with the publisher (`accueil`, `loue-1`…).
  /// The format of a slot is fixed by its first request: rename it to change format.
  final String slot;

  /// `320x50`, `320x100`, `300x250`, `728x90`, `240x400` or `160x600`.
  final String format;

  /// Asks for the next ad once this one is counted, for a screen opened often and briefly.
  final bool preload;

  /// The app's language for this slot; overrides [MuslimAds.configure]'s `lang`.
  final String? lang;

  /// Called when a display ends with nothing shown (`no_ad`, `paused`, `network`…),
  /// for an app that keeps another ad network as a fallback.
  final void Function(String reason)? onEmpty;

  /// The publisher's own ad in a `loue-…` slot, shown while the slot sleeps.
  final Widget? sleeping;

  @override
  State<MuslimAd> createState() => _MuslimAdState();
}

class _MuslimAdState extends State<MuslimAd> with WidgetsBindingObserver, RouteAware {
  static const _threshold = 0.5;

  /// Checked every half second: two checks in a row make one second.
  static const _ticksForOneSecond = 2;

  final _engine = Engine.instance;
  final _detectorKey = UniqueKey();
  int _display = 0;
  String? _lang;
  ModalRoute<dynamic>? _route;
  bool? _awake;

  /// The ad on screen, images loaded. Null otherwise.
  ServedAd? _ad;

  /// The display [_ad] belongs to. An older one stays drawn until the next
  /// answer (no jump on resume), but is not counted again.
  int _adDisplay = -1;

  /// A sleeping slot's `imp`, counted once the publisher's ad was seen one second.
  SleepAnswer? _sleep;

  double _fraction = 0;
  double _sleepWidth = 0;
  double? _shownWidth;
  int _visibleTicks = 0;
  Timer? _ticker;
  bool _narrowReported = false;

  @override
  void initState() {
    super.initState();
    _engine.ensureObserving();
    WidgetsBinding.instance.addObserver(this);
    _engine.configChanged.addListener(_onConfig);
    _readAwake();
  }

  void _readAwake() {
    _awake = _engine.awakeNow(widget.slot);
    if (_awake == null) {
      _engine.isAwake(widget.slot).then((v) {
        if (mounted) setState(() => _awake = v);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route) {
      if (_route != null) MuslimAds.routeObserver.unsubscribe(this);
      _route = route;
      if (route != null) MuslimAds.routeObserver.subscribe(this, route);
    }
    _checkLang(rebuild: false);
  }

  @override
  void didUpdateWidget(MuslimAd old) {
    super.didUpdateWidget(old);
    if (old.slot != widget.slot || old.format != widget.format) {
      _readAwake();
      _lang = _effectiveLang();
      _newDisplay(rebuild: false);
    } else {
      _checkLang(rebuild: false);
    }
  }

  void _onConfig() => _engine.enabled ? _checkLang(rebuild: true) : _newDisplay(rebuild: true);

  /// A new language is a new display, in that language.
  void _checkLang({required bool rebuild}) {
    final lang = _effectiveLang();
    if (lang == _lang) return;
    _lang = lang;
    _newDisplay(rebuild: rebuild);
  }

  String _effectiveLang() =>
      widget.lang ??
      _engine.config?.lang ??
      Localizations.maybeLocaleOf(context)?.toLanguageTag() ??
      PlatformDispatcher.instance.locale.toLanguageTag();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A screen hidden under another one asks again when it comes back (didPopNext).
    if (state == AppLifecycleState.resumed && (_route?.isCurrent ?? true)) _newDisplay(rebuild: true);
  }

  @override
  void didPopNext() => _newDisplay(rebuild: true);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    MuslimAds.routeObserver.unsubscribe(this);
    _engine.configChanged.removeListener(_onConfig);
    _ticker?.cancel();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // One request per display; never a refresh while the screen stays shown.

  void _newDisplay({required bool rebuild}) {
    final display = ++_display;
    _sleep = null;
    _stopWatching();
    _narrowReported = false;
    if (rebuild && mounted) setState(() {});
    if (!_engine.enabled) {
      _ad = null;
      _empty('disabled');
      return;
    }
    final lang = _lang!;
    final ready = _engine.takePreloaded(widget.slot, widget.format, lang);
    if (ready != null) {
      _show(ready, display);
      return;
    }
    _engine.request(widget.slot, widget.format, lang).then((answer) {
      if (!mounted || display != _display) return;
      switch (answer) {
        case AdAnswer(:final ad):
          _awake = true;
          _show(ad, display);
        case SleepAnswer():
          setState(() {
            _ad = null;
            _sleep = answer;
          });
          _watch();
          if (widget.sleeping == null) _empty('sleep');
        case ErrorAnswer(:final code, :final fromServer):
          setState(() {
            _ad = null;
            if (fromServer) _awake = true;
          });
          _empty(code);
      }
    });
  }

  /// Shows [ad] only once its image and its badge are loaded; either failing hides the slot.
  Future<void> _show(ServedAd ad, int display) async {
    final ok = await _precache(ad);
    if (!mounted || display != _display) return;
    setState(() {
      _ad = ok ? ad : null;
      if (ok) _awake = true;
      _adDisplay = display;
      _narrowReported = false;
    });
    ok ? _watch() : _empty('image');
  }

  Future<bool> _precache(ServedAd ad) async {
    if (!mounted) return false;
    var ok = true;
    void fail(Object e, StackTrace? s) => ok = false;
    await Future.wait([
      precacheImage(_engine.image(ad.img), context, onError: fail),
      precacheImage(_engine.image(ad.markSrc), context, onError: fail),
    ]);
    return ok;
  }

  /// Never during a build: the callback may set state in the app.
  void _empty(String reason) => scheduleMicrotask(() => widget.onEmpty?.call(reason));

  // -------------------------------------------------------------------------
  // Impression: at least half on screen for one second in a row, app and route in front.

  void _onVisibility(VisibilityInfo info) {
    if (!mounted) return;
    _fraction = info.visibleFraction;
    if (_ad == null) _sleepWidth = info.size.width;
    _fraction >= _threshold ? _watch() : _stopWatching();
  }

  /// Also called when a new ad or sleep `imp` arrives: the detector only reports
  /// changes, and a new ad of the same size in the same place changes nothing.
  void _watch() {
    if (_fraction >= _threshold) _ticker ??= Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
  }

  void _stopWatching() {
    _ticker?.cancel();
    _ticker = null;
    _visibleTicks = 0;
  }

  void _tick() {
    final ad = _adDisplay == _display ? _ad : null;
    final sleep = _ad == null && _showsSleeping ? _sleep : null;
    final imp = ad?.imp ?? sleep?.imp;
    final width = ad != null ? _shownWidth : _sleepWidth;
    if (imp == null || width == null || width <= 0 || _engine.isCounted(imp)) return _stopWatching();
    final state = WidgetsBinding.instance.lifecycleState;
    final inFront = (state == null || state == AppLifecycleState.resumed) && (_route?.isCurrent ?? true);
    if (!inFront || _fraction < _threshold) {
      _visibleTicks = 0;
      return;
    }
    if (++_visibleTicks < _ticksForOneSecond) return;
    _stopWatching();
    if (ad != null) {
      _engine.countImpression(ad.imp, ad.receivedAt, width, ad: ad.ad);
      if (widget.preload) {
        _engine.preload(widget.slot, widget.format, _lang!, (next) {
          if (mounted) _precache(next);
        });
      }
    } else {
      _engine.countImpression(sleep!.imp, sleep.receivedAt, width);
    }
  }

  // -------------------------------------------------------------------------
  // Drawing.

  /// Before any non-sleep answer, the publisher's own ad keeps its place.
  bool get _showsSleeping => widget.sleeping != null && _awake == false && _engine.enabled;

  @override
  Widget build(BuildContext context) {
    final ad = _ad;
    if (ad != null) return LayoutBuilder(builder: (context, c) => _buildAd(ad, c.maxWidth));
    if (_showsSleeping) {
      return VisibilityDetector(key: _detectorKey, onVisibilityChanged: _onVisibility, child: widget.sleeping!);
    }
    return const SizedBox.shrink();
  }

  Widget _buildAd(ServedAd ad, double available) {
    final width = adWidth(available, ad.w);
    _shownWidth = width;
    if (width == null) {
      // Too narrow: nothing drawn, nothing counted; measured again when the place changes.
      if (!_narrowReported) {
        _narrowReported = true;
        WidgetsBinding.instance.addPostFrameCallback((_) => _empty('too_narrow'));
      }
      return const SizedBox.shrink();
    }
    final size = Size(width, width * ad.h / ad.w);
    final badge = ad.badge.toRect(size), mark = ad.mark.toRect(size);
    return Align(
      alignment: Alignment.topCenter,
      heightFactor: 1,
      child: VisibilityDetector(
        key: _detectorKey,
        onVisibilityChanged: _onVisibility,
        // Served positions are physical and already mirrored for Arabic: no RTL flip.
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(ad.radius),
            child: SizedBox.fromSize(
              size: size,
              child: Stack(children: [
                Positioned.fill(
                  child: Semantics(
                    link: true,
                    attributedLabel: AttributedString(ad.alt, attributes: [
                      if (ad.alt.isNotEmpty)
                        LocaleStringAttribute(range: TextRange(start: 0, end: ad.alt.length), locale: Locale(ad.lang)),
                    ]),
                    textDirection: ad.rtl ? TextDirection.rtl : TextDirection.ltr,
                    child: GestureDetector(
                      onTap: () => _engine.openAd(ad),
                      child: Image(image: _engine.image(ad.img), fit: BoxFit.fill, excludeFromSemantics: true),
                    ),
                  ),
                ),
                Positioned.fromRect(
                  rect: mark,
                  child: IgnorePointer(
                    child: Image(image: _engine.image(ad.markSrc), fit: BoxFit.fill, excludeFromSemantics: true),
                  ),
                ),
                Positioned.fromRect(
                  rect: badge,
                  child: Semantics(
                    link: true,
                    label: badgeLabel(_lang ?? 'en'),
                    child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => _engine.openInfo(ad)),
                  ),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
