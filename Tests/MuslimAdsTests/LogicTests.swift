import CoreGraphics
import Foundation
import XCTest
@testable import MuslimAds

final class LogicTests: XCTestCase {
    private let calendar = ViewLog.calendar(TimeZone(identifier: "Europe/Paris")!)

    private func date(_ s: String, hour: Int = 10) -> Date {
        let p = s.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: hour))!
    }

    // MARK: viewsByDay

    func testRecordUsesLocalDayAndIncrements() {
        let now = date("2026-12-15", hour: 23)
        var log = ViewLog.record([:], ad: "a1", now: now, calendar)
        log = ViewLog.record(log, ad: "a1", now: now, calendar)
        XCTAssertEqual(log, ["a1": ["2026-12-15": 2]])
        // 23:30 in Paris is still the 15th, even though it is the 15th 22:30 UTC.
        let late = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 23, minute: 30))!
        XCTAssertEqual(ViewLog.dayKey(late, calendar), "2026-12-15")
    }

    func testEncodeTodayFirstTrimmedAndPruned() {
        let log: ViewLog.Log = [
            "a1": ["2026-12-15": 2, "2026-12-13": 1, "2026-11-01": 9], // 44 days ago: dropped
            "a2": ["2026-11-16": 1],                                    // index 29: kept
            "a3": ["2026-11-15": 4],                                    // index 30: gone
        ]
        let sent = ViewLog.encode(log, now: date("2026-12-15"), calendar)
        XCTAssertEqual(sent["a1"], [2, 0, 1])
        XCTAssertEqual(sent["a2"], Array(repeating: 0, count: 29) + [1])
        XCTAssertNil(sent["a3"])
        XCTAssertEqual(ViewLog.encode([:], now: date("2026-12-15"), calendar), [:])
    }

    func testIndexAcrossDaylightSavingAndMonths() {
        XCTAssertEqual(ViewLog.dayIndex("2026-03-28", now: date("2026-03-30"), calendar), 2) // DST on the 29th
        XCTAssertEqual(ViewLog.dayIndex("2026-02-28", now: date("2026-03-01"), calendar), 1)
        XCTAssertNil(ViewLog.dayIndex("garbage", now: date("2026-03-01"), calendar))
    }

    func testPruneForgetsOldDaysOnWrite() {
        let log: ViewLog.Log = ["old": ["2026-10-01": 3], "a": ["2026-10-01": 1, "2026-12-14": 1]]
        let pruned = ViewLog.record(log, ad: "b", now: date("2026-12-15"), calendar)
        XCTAssertEqual(pruned, ["a": ["2026-12-14": 1], "b": ["2026-12-15": 1]])
    }

    func testAtMostHundredAdsMostRecentFirst() {
        var log = ViewLog.Log()
        for i in 0..<120 {
            let day = calendar.date(byAdding: .day, value: -(i % 30), to: date("2026-12-15"))!
            log[String(format: "ad%03d", i)] = [ViewLog.dayKey(day, calendar): 1]
        }
        let sent = ViewLog.encode(log, now: date("2026-12-15"), calendar)
        XCTAssertEqual(sent.count, 100)
        // Ads seen 26 to 29 days ago lose their place to more recent ones (4 days × 4 ads = 16, plus 4 more of day 25).
        XCTAssertNotNil(sent["ad000"])
        XCTAssertNil(sent["ad029"])
        XCTAssertEqual(ViewLog.prune(log, now: date("2026-12-15"), calendar).count, 100)
    }

    // MARK: Sizing and visibility

    func testSizing() {
        XCTAssertEqual(adSize(container: 390, w: 320, h: 50), CGSize(width: 390, height: 60.9375))
        XCTAssertEqual(adSize(container: 1000, w: 320, h: 100), CGSize(width: 440, height: 137.5))
        XCTAssertEqual(adSize(container: 1000, w: 300, h: 250), CGSize(width: 300, height: 250))
        XCTAssertEqual(adSize(container: 240, w: 320, h: 50), CGSize(width: 240, height: 37.5))
        XCTAssertNil(adSize(container: 239, w: 320, h: 50))
        XCTAssertNil(adSize(container: 0, w: 320, h: 50))
    }

    func testVisibleFraction() {
        let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
        XCTAssertEqual(visibleFraction(CGRect(x: 0, y: 100, width: 390, height: 60), in: screen), 1)
        XCTAssertEqual(visibleFraction(CGRect(x: 0, y: 814, width: 390, height: 60), in: screen), 0.5)
        XCTAssertEqual(visibleFraction(CGRect(x: 0, y: 900, width: 390, height: 60), in: screen), 0)
        XCTAssertEqual(visibleFraction(.zero, in: screen), 0)
    }

    // MARK: Request and response

    func testRequestBodyFields() throws {
        let plain = ServeRequest(site: "ms_x", lang: "fr", langs: [], platform: "ios", test: false,
                                 slots: [.init(key: "accueil", format: "320x50")], seen: [], viewsByDay: [:],
                                 wake: true, sample: ["own"])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as! [String: Any]
        XCTAssertEqual(Set(json.keys), ["site", "lang", "platform", "slots", "viewsByDay", "client"])
        XCTAssertEqual(json["client"] as? String, "swift/\(MuslimAds.version)")

        let test = ServeRequest(site: "ms_x", lang: "fr", langs: (0..<12).map { "l\($0)" }, platform: "ios",
                                test: true, slots: [], seen: ["a"], viewsByDay: nil, wake: true, sample: ["store"])
        let t = try JSONSerialization.jsonObject(with: JSONEncoder().encode(test)) as! [String: Any]
        XCTAssertEqual(t["test"] as? Bool, true)
        XCTAssertEqual(t["wake"] as? Bool, true)
        XCTAssertEqual(t["sample"] as? [String], ["store"])
        XCTAssertEqual((t["langs"] as? [String])?.count, 10)
        XCTAssertNil(t["viewsByDay"])
    }

    func testParseResponse() throws {
        let json = """
        {"slots":[
          {"key":"accueil","format":"320x50","ad":null,"img":"https://x/i.webp","w":320,"h":50,"alt":"Alt",
           "click":"https://x/c?a=1","imp":"IMP","info":"https://x/w","lang":"fr","dir":"ltr","house":true,
           "radius":8,"badge":{"x":0.7,"y":0,"w":0.3,"h":0.5},"future":{"a":1},
           "mark":{"x":0.78,"y":0,"w":0.22,"h":0.28,"src":"https://x/b.png","svg":"https://x/b.svg"}},
          {"key":"loue-1","format":"320x50","sleep":true,"error":"sleep","imp":"S"},
          {"key":"b","error":"no_ad"},
          {"key":"c","w":"not a number"}
        ],"impressionUrl":"https://x/v1/i","other":true}
        """
        let response = try JSONDecoder().decode(ServeResponse.self, from: Data(json.utf8))
        let now = Date()
        let answers = (0..<5).map { i in parseAnswer(i < 4 ? response.slots?[i].value : nil, now: now) }
        guard case let .ad(ad) = answers[0] else { return XCTFail("expected an ad") }
        XCTAssertNil(ad.ad)
        XCTAssertEqual(ad.click.absoluteString, "https://x/c?a=1")
        XCTAssertEqual(ad.mark.w, 0.22)
        XCTAssertEqual(answers[1], .sleep(imp: "S"))
        XCTAssertEqual(answers[2], .empty("no_ad"))
        XCTAssertEqual(answers[3], .empty("empty")) // malformed entry: hidden, the others still shown
        XCTAssertEqual(answers[4], .empty("empty"))
        XCTAssertTrue(answers[1].isFailure)
        XCTAssertFalse(answers[0].isFailure)
    }

    // MARK: Helpers

    func testBadgeLabels() {
        XCTAssertEqual(badgeLabel("fr-FR"), "Muslim Ads : pourquoi cette pub ?")
        XCTAssertEqual(badgeLabel("ms"), "Muslim Ads: mengapa iklan ini?")
        XCTAssertEqual(badgeLabel("zh-Hans"), "Muslim Ads: why this ad?")
    }

    func testAppStoreTarget() {
        let store = StoreLink(kind: "app_store", id: "6752709362",
                              url: "https://apps.apple.com/app/id6752709362?ct=muslimads&pt=123")
        let target = appStoreTarget(store)
        XCTAssertEqual(target?.id, 6752709362)
        XCTAssertEqual(target?.ct, "muslimads")
        XCTAssertEqual(target?.pt, "123")
        XCTAssertNil(appStoreTarget(StoreLink(kind: "play", id: "com.x", url: "https://play.google.com")))
    }

    func testDeviceLanguages() {
        XCTAssertEqual(deviceLanguages(["fr-FR", "fr-FR", "ar"]), ["fr-FR", "ar"])
    }
}
