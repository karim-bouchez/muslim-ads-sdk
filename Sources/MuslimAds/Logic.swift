import CoreGraphics
import Foundation

// Pure logic, kept apart from UI and network so it can be unit tested.

// MARK: - The serve request

struct ServeRequest: Encodable, Equatable {
    struct Slot: Encodable, Equatable {
        let key: String
        let format: String
    }

    let site: String
    let lang: String
    let langs: [String]?
    let platform: String
    let test: Bool?           // sent only when true
    let slots: [Slot]
    let seen: [String]?       // sent only when not empty
    let viewsByDay: [String: [Int]]?
    let client: String
    let wake: Bool?           // test builds only
    let sample: [String]?     // test builds only

    init(site: String, lang: String, langs: [String], platform: String, test: Bool, slots: [Slot],
         seen: [String], viewsByDay: [String: [Int]]?, wake: Bool, sample: [String]) {
        self.site = site
        self.lang = lang
        self.langs = langs.isEmpty ? nil : Array(langs.prefix(10))
        self.platform = platform
        self.test = test ? true : nil
        self.slots = slots
        self.seen = seen.isEmpty ? nil : seen
        self.viewsByDay = viewsByDay
        self.client = "swift/\(MuslimAds.version)"
        self.wake = test && wake ? true : nil
        self.sample = test && !sample.isEmpty ? sample : nil
    }
}

// MARK: - The serve response

/// Rectangle in fractions of the displayed ad, from its top-left corner (already mirrored for Arabic).
struct Zone: Decodable, Equatable, Sendable {
    var x, y, w, h: Double
}

struct Mark: Decodable, Equatable, Sendable {
    var x, y, w, h: Double
    var src: String
}

struct StoreLink: Decodable, Equatable, Sendable {
    var kind: String
    var id: String
    var url: String
}

/// One entry of `slots`. Every field is optional and unknown fields are ignored: the server adds fields over time.
struct SlotEntry: Decodable {
    var key: String?
    var error: String?
    var sleep: Bool?
    var ad: String?
    var img: String?
    var w: Double?
    var h: Double?
    var alt: String?
    var click: String?
    var imp: String?
    var info: String?
    var lang: String?
    var radius: Double?
    var badge: Zone?
    var mark: Mark?
    var store: StoreLink?
}

/// Decodes what it can: one malformed entry must not hide the other slots.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

struct ServeResponse: Decodable {
    var slots: [Lossy<SlotEntry>]?
    var impressionUrl: String?
}

struct ServedAd: Equatable, Sendable {
    let ad: String?           // nil for the default ad drawn by Muslim Ads
    let img: URL
    let w: Double
    let h: Double
    let alt: String
    let click: URL
    let imp: String
    let info: URL?
    let lang: String
    let radius: Double
    let badge: Zone
    let mark: Mark
    let markSrc: URL
    let store: StoreLink?
    let receivedAt: Date
}

enum Answer: Equatable, Sendable {
    case ad(ServedAd)
    case sleep(imp: String?)
    /// Nothing to show; the reason is the server's error code or a local one (`network`, `http`, `retry_later`…).
    case empty(String)

    /// Anything but an ad starts the one-minute pause before asking again for this slot.
    var isFailure: Bool {
        if case .ad = self { return false }
        return true
    }
}

func parseAnswer(_ entry: SlotEntry?, now: Date) -> Answer {
    guard let e = entry else { return .empty("empty") }
    if e.sleep == true { return .sleep(imp: e.imp) }
    if let error = e.error { return .empty(error) }
    guard let img = e.img.flatMap(URL.init(string:)), let click = e.click.flatMap(URL.init(string:)),
          let imp = e.imp, let w = e.w, let h = e.h, w > 0, h > 0,
          let badge = e.badge, let mark = e.mark, let markSrc = URL(string: mark.src)
    else { return .empty("invalid_answer") }
    return .ad(ServedAd(ad: e.ad, img: img, w: w, h: h, alt: e.alt ?? "", click: click, imp: imp,
                        info: e.info.flatMap(URL.init(string:)), lang: e.lang ?? "", radius: e.radius ?? 0,
                        badge: badge, mark: mark, markSrc: markSrc, store: e.store, receivedAt: now))
}

/// The only slot errors worth reporting: a bug in the integration, not a passing state.
let reportedSlotErrors: Set<String> = ["invalid_slot", "too_many_slots", "unknown_site"]
let reportedStatuses: Set<Int> = [400, 413]

// MARK: - Sizing and visibility

/// Display size of an ad in a place `container` points wide, or nil when the place is under ¾ of the format.
/// Only the phone formats (w = 320) grow, up to 440 points: advertisers pay for a format, not a surface.
func adSize(container: Double, w: Double, h: Double) -> CGSize? {
    guard container > 0, w > 0, h > 0, container >= w * 0.75 else { return nil }
    let width = min(container, w == 320 ? 440 : w)
    return CGSize(width: width, height: width * h / w)
}

/// Share of `frame` inside `bounds` (0…1).
func visibleFraction(_ frame: CGRect, in bounds: CGRect) -> Double {
    let area = frame.width * frame.height
    guard area > 0 else { return 0 }
    let shown = frame.intersection(bounds)
    return shown.isNull ? 0 : Double(shown.width * shown.height / area)
}

// MARK: - viewsByDay

/// How many times each ad was shown, per local day: `{ad: {"YYYY-MM-DD": n}}`.
enum ViewLog {
    typealias Log = [String: [String: Int]]
    static let storageKey = "muslim-ads.views.v2"
    static let days = 30
    static let maxAds = 100

    /// Gregorian on purpose: the phone may use another calendar, the server reads Gregorian days.
    static func calendar(_ timeZone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Days between `key` and the local day of `now` (0 = today). Noon on both sides, so DST never shifts a day.
    static func dayIndex(_ key: String, now: Date, _ calendar: Calendar) -> Int? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3,
              let day = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
        else { return nil }
        var today = calendar.dateComponents([.year, .month, .day], from: now)
        today.hour = 12
        guard let noon = calendar.date(from: today) else { return nil }
        return calendar.dateComponents([.day], from: day, to: noon).day
    }

    static func record(_ log: Log, ad: String, now: Date, _ calendar: Calendar) -> Log {
        var log = log
        log[ad, default: [:]][dayKey(now, calendar), default: 0] += 1
        return prune(log, now: now, calendar)
    }

    /// Forgets what is older than 30 days, and the ads that would never be sent.
    static func prune(_ log: Log, now: Date, _ calendar: Calendar) -> Log {
        var kept = Log()
        for (ad, byDay) in log {
            let recent = byDay.filter { key, n in
                guard n > 0, let i = dayIndex(key, now: now, calendar) else { return false }
                return i < days
            }
            if !recent.isEmpty { kept[ad] = recent }
        }
        let keep = Set(ranked(kept, now: now, calendar).prefix(maxAds).map(\.ad))
        return kept.filter { keep.contains($0.key) }
    }

    /// What `/v1/serve` receives: today first, ≤ 30 days, trailing zeros trimmed, ≤ 100 ads, most recently seen first.
    static func encode(_ log: Log, now: Date, _ calendar: Calendar) -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for row in ranked(log, now: now, calendar).prefix(maxAds) { out[row.ad] = row.counts }
        return out
    }

    private static func ranked(_ log: Log, now: Date, _ calendar: Calendar) -> [(ad: String, counts: [Int])] {
        var rows: [(ad: String, counts: [Int])] = []
        for (ad, byDay) in log {
            var counts = Array(repeating: 0, count: days)
            for (key, n) in byDay {
                if let i = dayIndex(key, now: now, calendar), i >= 0, i < days, n > 0 { counts[i] += n }
            }
            while counts.last == 0 { counts.removeLast() }
            if !counts.isEmpty { rows.append((ad, counts)) }
        }
        func latest(_ c: [Int]) -> Int { c.firstIndex { $0 > 0 } ?? days }
        return rows.sorted { (latest($0.counts), $0.ad) < (latest($1.counts), $1.ad) }
    }
}

// MARK: - Small helpers

/// Accessibility label of the badge, in the app's language (English otherwise).
func badgeLabel(_ lang: String) -> String {
    let labels = [
        "fr": "Muslim Ads : pourquoi cette pub ?", "en": "Muslim Ads: why this ad?",
        "ar": "Muslim Ads: لماذا هذا الإعلان؟", "es": "Muslim Ads: ¿por qué este anuncio?",
        "de": "Muslim Ads: Warum diese Werbung?", "it": "Muslim Ads: perché questo annuncio?",
        "pt": "Muslim Ads: por que este anúncio?", "nl": "Muslim Ads: waarom deze advertentie?",
        "tr": "Muslim Ads: Neden bu reklam?", "id": "Muslim Ads: mengapa iklan ini?",
        "ms": "Muslim Ads: mengapa iklan ini?", "ur": "Muslim Ads: یہ اشتہار کیوں؟",
    ]
    let base = lang.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
    return labels[base] ?? labels["en"]!
}

/// App Store id and Apple campaign tokens (`ct`, `pt`) of a store link, so the in-app sheet attributes the same way.
func appStoreTarget(_ store: StoreLink) -> (id: Int, ct: String?, pt: String?)? {
    guard store.kind == "app_store", let id = Int(store.id) else { return nil }
    let items = URLComponents(string: store.url)?.queryItems ?? []
    func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
    return (id, value("ct"), value("pt"))
}

/// The phone's languages, in the order of its settings, without duplicates.
func deviceLanguages(_ preferred: [String] = Locale.preferredLanguages) -> [String] {
    var seen = Set<String>()
    return Array(preferred.filter { seen.insert($0).inserted }.prefix(10))
}

/// The language the app is displayed in, else the phone's.
func defaultLanguage() -> String {
    Bundle.main.preferredLocalizations.first { $0 != "Base" } ?? Locale.preferredLanguages.first ?? "en"
}

var platformName: String {
    #if os(macOS) || targetEnvironment(macCatalyst)
    return "desktop"
    #else
    return ProcessInfo.processInfo.isiOSAppOnMac ? "desktop" : "ios"
    #endif
}
