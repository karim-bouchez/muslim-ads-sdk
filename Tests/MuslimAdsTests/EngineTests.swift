import Foundation
import XCTest
@testable import MuslimAds

/// Answers every request from `Stub.respond`, and keeps what was sent.
final class Stub: URLProtocol {
    static var requests: [(url: URL, body: [String: Any])] = []
    static var respond: (URLRequest) -> (Int, String) = { _ in (200, "{}") }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        Stub.requests.append((request.url!, body))
        let (status, text) = Stub.respond(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class EngineTests: XCTestCase {
    private let ad = """
    {"key":"accueil","format":"320x50","ad":"AD1","img":"https://x/i.webp","w":320,"h":50,"alt":"A","click":"https://x/c",
     "imp":"IMP1","info":"https://x/w","lang":"fr","radius":8,"badge":{"x":0.7,"y":0,"w":0.3,"h":0.5},
     "mark":{"x":0.78,"y":0,"w":0.22,"h":0.28,"src":"https://x/b.png"}}
    """

    private func engine(test: Bool = true, errors: @escaping (MuslimAdsError) -> Void = { _ in }) -> Engine {
        Stub.requests = []
        let engine = Engine(protocolClasses: [Stub.self])
        engine.configure(Config(site: "ms_test", test: test, apiUrl: URL(string: "https://api.test")!, lang: "fr",
                                wake: false, sample: [], enabled: true, onError: errors, openUrl: nil))
        return engine
    }

    func testSlotsAskedTogetherLeaveInOneRequest() async {
        let e = engine()
        Stub.respond = { [ad] _ in (200, "{\"slots\":[\(ad),{\"key\":\"bas\",\"error\":\"no_ad\"}],\"impressionUrl\":\"https://api.test/v1/i\"}") }
        async let first = e.fetch(slot: "accueil", format: "320x50", lang: "fr")
        async let second = e.fetch(slot: "bas", format: "300x250", lang: "fr")
        let (a, b) = await (first, second)

        XCTAssertEqual(Stub.requests.count, 1)
        let body = Stub.requests[0].body
        XCTAssertEqual(Stub.requests[0].url.path, "/v1/serve")
        XCTAssertEqual((body["slots"] as? [[String: String]])?.map { $0["key"]! }, ["accueil", "bas"])
        XCTAssertEqual(body["test"] as? Bool, true)
        XCTAssertEqual(body["client"] as? String, "swift/1.0.0")
        XCTAssertNotNil(body["viewsByDay"])
        guard case .ad = a else { return XCTFail("expected an ad") }
        XCTAssertEqual(b, .empty("no_ad"))

        // The failed slot waits a minute; the other one asks again at once.
        _ = await e.fetch(slot: "bas", format: "300x250", lang: "fr")
        XCTAssertEqual(Stub.requests.count, 1)
        _ = await e.fetch(slot: "accueil", format: "320x50", lang: "fr")
        XCTAssertEqual(Stub.requests.count, 2)
    }

    func testOnlyCodeErrorsAreReported() async {
        var reported: [MuslimAdsError] = []
        let e = engine { reported.append($0) }
        // Answers follow the order the slots were asked in, which two concurrent `fetch` calls do not fix.
        Stub.respond = { _ in
            let keys = (Stub.requests.last?.body["slots"] as? [[String: String]] ?? []).compactMap { $0["key"] }
            let errors = ["a": "paused", "b": "invalid_slot"]
            let slots = keys.map { "{\"key\":\"\($0)\",\"error\":\"\(errors[$0] ?? "no_ad")\"}" }
            return (200, "{\"slots\":[\(slots.joined(separator: ","))]}")
        }
        async let a = e.fetch(slot: "a", format: "320x50", lang: "fr")
        async let b = e.fetch(slot: "b", format: "999x1", lang: "fr")
        _ = await (a, b)
        Stub.respond = { _ in (413, "too_large") }
        _ = await e.fetch(slot: "c", format: "320x50", lang: "fr")
        Stub.respond = { _ in (503, "") }
        _ = await e.fetch(slot: "d", format: "320x50", lang: "fr")
        XCTAssertEqual(reported, [.slot(code: "invalid_slot", slot: "b"), .http(status: 413, body: "too_large")])
    }

    func testImpressionIsSentOnceWithWidthAndSeen() async throws {
        let e = engine()
        Stub.respond = { [ad] _ in (200, "{\"slots\":[\(ad)],\"impressionUrl\":\"https://api.test/v1/i\"}") }
        guard case let .ad(served) = await e.fetch(slot: "accueil", format: "320x50", lang: "fr") else {
            return XCTFail("expected an ad")
        }
        Stub.respond = { _ in (204, "") }
        e.impression(imp: served.imp, ad: served.ad, receivedAt: served.receivedAt, width: 357.6, sleeping: false)
        e.impression(imp: served.imp, ad: served.ad, receivedAt: served.receivedAt, width: 357.6, sleeping: false)
        try await Task.sleep(nanoseconds: 300_000_000)
        let sent = Stub.requests.filter { $0.url.path == "/v1/i" }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.body["t"] as? [[String: AnyHashable]], [["t": "IMP1", "w": 358]])
        XCTAssertEqual(e.seen(), ["AD1"])
    }

    func testSleepThenAwake() async {
        let e = engine()
        Stub.respond = { _ in (200, "{\"slots\":[{\"key\":\"loue-1\",\"format\":\"320x50\",\"sleep\":true,\"error\":\"sleep\",\"imp\":\"S\"}]}") }
        let answer = await e.fetch(slot: "loue-1", format: "320x50", lang: "fr")
        XCTAssertEqual(answer, .sleep(imp: "S"))
        XCTAssertFalse(e.isAwake("loue-1"))
        Stub.respond = { _ in (200, "{\"slots\":[{\"key\":\"loue-2\",\"error\":\"no_ad\"}]}") }
        _ = await e.fetch(slot: "loue-2", format: "320x50", lang: "fr")
        XCTAssertTrue(e.isAwake("loue-2")) // in memory only: test builds keep no flag on disk
        XCTAssertFalse(UserDefaults.standard.bool(forKey: "muslim-ads.awake.loue-2"))
    }
}
