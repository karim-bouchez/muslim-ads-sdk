import 'dart:convert';
import 'dart:ui' show Rect, Size;

/// A rectangle in fractions of the displayed ad, from its top-left corner.
/// Positions are physical: the server already mirrors them for Arabic.
class AdZone {
  const AdZone(this.x, this.y, this.w, this.h);

  final double x, y, w, h;

  Rect toRect(Size size) => Rect.fromLTWH(x * size.width, y * size.height, w * size.width, h * size.height);

  static AdZone? parse(Object? json) {
    if (json is! Map) return null;
    final x = _num(json['x']), y = _num(json['y']), w = _num(json['w']), h = _num(json['h']);
    if (x == null || y == null || w == null || h == null) return null;
    return AdZone(x, y, w, h);
  }
}

/// A store listing the click leads to (`ios` and `android` only).
class StoreLink {
  const StoreLink(this.kind, this.id, this.url);

  final String kind, id, url;
}

/// One ad served for a slot. Unknown fields are ignored: the server adds some.
class ServedAd {
  const ServedAd({
    required this.key,
    required this.ad,
    required this.img,
    required this.w,
    required this.h,
    required this.alt,
    required this.click,
    required this.imp,
    required this.info,
    required this.lang,
    required this.rtl,
    required this.house,
    required this.radius,
    required this.badge,
    required this.mark,
    required this.markSrc,
    required this.store,
    required this.receivedAt,
  });

  final String key;

  /// `null` for the Muslim Ads default ad: never sent in `seen` or `viewsByDay`.
  final String? ad;
  final String img, alt, click, imp, info, lang;
  final int w, h;
  final bool rtl, house;
  final double radius;
  final AdZone badge, mark;
  final String markSrc;
  final StoreLink? store;

  /// An `imp` is only worth one hour after the answer.
  final DateTime receivedAt;

  static ServedAd? parse(Map json, DateTime receivedAt) {
    final w = _num(json['w']), h = _num(json['h']);
    final badge = AdZone.parse(json['badge']), mark = AdZone.parse(json['mark']);
    final markJson = json['mark'];
    final markSrc = markJson is Map ? _str(markJson['src']) : null;
    final img = _str(json['img']), click = _str(json['click']), imp = _str(json['imp']);
    final info = _str(json['info']);
    if (w == null || h == null || w <= 0 || h <= 0 || badge == null || mark == null) return null;
    if (markSrc == null || img == null || click == null || imp == null || info == null) return null;
    final store = json['store'];
    final storeUrl = store is Map ? _str(store['url']) : null;
    return ServedAd(
      key: _str(json['key']) ?? '',
      ad: _str(json['ad']),
      img: img,
      w: w.round(),
      h: h.round(),
      alt: _str(json['alt']) ?? '',
      click: click,
      imp: imp,
      info: info,
      lang: _str(json['lang']) ?? 'en',
      rtl: json['dir'] == 'rtl',
      house: json['house'] == true,
      radius: _num(json['radius']) ?? 0,
      badge: badge,
      mark: mark,
      markSrc: markSrc,
      store: storeUrl == null ? null : StoreLink(_str((store as Map)['kind']) ?? '', '${store['id'] ?? ''}', storeUrl),
      receivedAt: receivedAt,
    );
  }
}

/// What the server (or the network) said for one slot.
sealed class SlotAnswer {
  const SlotAnswer();
}

class AdAnswer extends SlotAnswer {
  const AdAnswer(this.ad);
  final ServedAd ad;
}

/// The slot is asleep: the publisher's own ad shows, its `imp` is still counted.
class SleepAnswer extends SlotAnswer {
  const SleepAnswer(this.imp, this.receivedAt);
  final String imp;
  final DateTime receivedAt;
}

/// Nothing to show. [fromServer] is false for network, HTTP, timeout or backoff.
class ErrorAnswer extends SlotAnswer {
  const ErrorAnswer(this.code, {this.fromServer = true});
  final String code;
  final bool fromServer;
}

/// Slot errors that are bugs in the app, worth reporting. Everything else is transient.
const reportedSlotErrors = {'invalid_slot', 'too_many_slots', 'unknown_site'};
const reportedStatuses = {400, 413};

/// Parses a `/v1/serve` body. Throws [FormatException] on a body that is not an object.
({List<SlotAnswer> slots, String? impressionUrl}) parseServe(String body, DateTime now) {
  final json = jsonDecode(body);
  if (json is! Map) throw const FormatException('not an object');
  final raw = json['slots'];
  final slots = <SlotAnswer>[
    if (raw is List)
      for (final entry in raw) parseSlot(entry, now),
  ];
  return (slots: slots, impressionUrl: _str(json['impressionUrl']));
}

SlotAnswer parseSlot(Object? json, DateTime now) {
  if (json is! Map) return const ErrorAnswer('invalid_answer');
  // A sleeping slot also carries `error: "sleep"`: check `sleep` first.
  final imp = _str(json['imp']);
  if (json['sleep'] == true && imp != null) return SleepAnswer(imp, now);
  final error = _str(json['error']);
  if (error != null) return ErrorAnswer(error);
  final ad = ServedAd.parse(json, now);
  return ad == null ? const ErrorAnswer('invalid_answer') : AdAnswer(ad);
}

double? _num(Object? v) => v is num && v.isFinite ? v.toDouble() : null;
String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;
