import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Shared state of all slots: requests, impressions, clicks. Main-actor bound: the work is tiny and
/// network calls suspend instead of blocking.
@MainActor
final class Engine: ObservableObject {
    static let shared = Engine()

    @Published private(set) var config: Config?
    /// Bumped by every `configure`, so visible slots ask again (new language, late configuration).
    @Published private(set) var revision = 0

    private let serveSession: URLSession
    private let session: URLSession
    private let defaults = UserDefaults.standard
    private var impressionUrl: URL?

    /// `protocolClasses`: lets tests answer requests without a network.
    init(protocolClasses: [AnyClass] = []) {
        let conf = URLSessionConfiguration.default
        conf.timeoutIntervalForRequest = 5
        conf.timeoutIntervalForResource = 5 // the whole request: after 5 s, treated as a network failure
        let other = URLSessionConfiguration.default
        if !protocolClasses.isEmpty {
            conf.protocolClasses = protocolClasses
            other.protocolClasses = protocolClasses
        }
        serveSession = URLSession(configuration: conf)
        session = URLSession(configuration: other)
        #if canImport(UIKit)
        let note = UIApplication.didBecomeActiveNotification
        #else
        let note = NSApplication.didBecomeActiveNotification
        #endif
        NotificationCenter.default.addObserver(forName: note, object: nil, queue: .main) { _ in
            Task { @MainActor in Engine.shared.didBecomeActive() }
        }
    }

    func configure(_ config: Config) {
        self.config = config
        revision += 1
    }

    var isTest: Bool { config?.test ?? false }

    private func didBecomeActive() {
        flushImpressions()
        for url in pendingClicks { Task { await sendClick(url) } }
    }

    // MARK: Requests

    /// Slots asked within ~50 ms leave together, in one `/v1/serve` per language and per 10 slots.
    @MainActor private final class Batch {
        var items: [(slot: ServeRequest.Slot, lang: String)] = []
        var task: Task<[Answer], Never>?
    }

    private var batch: Batch?
    private var failedAt: [String: Date] = [:]

    func fetch(slot: String, format: String, lang: String) async -> Answer {
        #if os(tvOS)
        return .empty("tv") // no ads on a TV: often no browser to open them
        #else
        guard let config, config.enabled else { return .empty("disabled") }
        if let last = failedAt[slot], Date().timeIntervalSince(last) < 60 { return .empty("retry_later") }
        let current: Batch
        if let batch { current = batch } else {
            current = Batch()
            batch = current
            current.task = Task {
                try? await Task.sleep(nanoseconds: 50_000_000)
                if self.batch === current { self.batch = nil }
                return await self.send(current.items, config: config)
            }
        }
        let index = current.items.count
        current.items.append((ServeRequest.Slot(key: slot, format: format), lang))
        let answers = await current.task?.value ?? []
        return index < answers.count ? answers[index] : .empty("empty")
        #endif
    }

    private func send(_ items: [(slot: ServeRequest.Slot, lang: String)], config: Config) async -> [Answer] {
        var groups: [(lang: String, indices: [Int])] = []
        for (i, item) in items.enumerated() {
            if let g = groups.lastIndex(where: { $0.lang == item.lang && $0.indices.count < 10 }) {
                groups[g].indices.append(i)
            } else {
                groups.append((item.lang, [i]))
            }
        }
        // One task per group: they run side by side while waiting on the network.
        let tasks = groups.map { g in
            Task { await self.serve(g.indices.map { items[$0].slot }, lang: g.lang, config: config) }
        }
        var answers = Array(repeating: Answer.empty("empty"), count: items.count)
        for (g, task) in zip(groups, tasks) {
            for (i, answer) in zip(g.indices, await task.value) { answers[i] = answer }
        }
        return answers
    }

    private func serve(_ slots: [ServeRequest.Slot], lang: String, config: Config) async -> [Answer] {
        let now = Date()
        let calendar = ViewLog.calendar()
        let body = ServeRequest(
            site: config.site, lang: lang, langs: deviceLanguages(), platform: platformName, test: config.test,
            slots: slots, seen: seen(), viewsByDay: ViewLog.encode(viewLog(), now: now, calendar),
            wake: config.wake, sample: config.sample
        )
        var request = URLRequest(url: config.apiUrl.appendingPathComponent("v1/serve"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)

        var answers: [Answer]
        do {
            let (data, response) = try await serveSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if !(200..<300).contains(status) {
                if reportedStatuses.contains(status) {
                    config.onError?(.http(status: status, body: String(decoding: data.prefix(200), as: UTF8.self)))
                }
                answers = Array(repeating: .empty("http"), count: slots.count)
            } else if let decoded = try? JSONDecoder().decode(ServeResponse.self, from: data) {
                if let url = decoded.impressionUrl.flatMap(URL.init(string:)) { impressionUrl = url }
                let entries = decoded.slots ?? []
                answers = []
                var reported = Set<String>()
                for (i, slot) in slots.enumerated() {
                    let entry = i < entries.count ? entries[i].value : nil
                    let answer = parseAnswer(entry, now: now)
                    if let error = entry?.error, reportedSlotErrors.contains(error), reported.insert(error).inserted {
                        config.onError?(.slot(code: error, slot: slot.key))
                    }
                    // An answer that is not "sleep" (an ad or an error): this slot has left its sleep for good.
                    if let entry, entry.sleep != true { markAwake(slot.key) }
                    answers.append(answer)
                }
            } else {
                answers = Array(repeating: .empty("invalid_answer"), count: slots.count)
            }
        } catch {
            answers = Array(repeating: .empty("network"), count: slots.count)
        }
        for (slot, answer) in zip(slots, answers) {
            if answer.isFailure { failedAt[slot.key] = Date() } else { failedAt[slot.key] = nil }
        }
        return answers
    }

    // MARK: Preload

    private var preloaded: [String: (ad: ServedAd, lang: String)] = [:]
    private var preloading = Set<String>()

    /// The next display's ad, if it is fresh (< 10 min) and in the same language; else a new request.
    func next(slot: String, format: String, lang: String) async -> Answer {
        if let held = preloaded.removeValue(forKey: slot), held.lang == lang,
           Date().timeIntervalSince(held.ad.receivedAt) < 600 {
            return .ad(held.ad)
        }
        return await fetch(slot: slot, format: format, lang: lang)
    }

    func preload(slot: String, format: String, lang: String) {
        guard !preloading.contains(slot) else { return }
        preloading.insert(slot)
        Task {
            defer { preloading.remove(slot) }
            guard case .ad(let ad) = await fetch(slot: slot, format: format, lang: lang) else { return }
            preloaded[slot] = (ad, lang)
            // Images on disk ahead: the ad appears at once on the next display.
            _ = await Images.shared.load(ad.img, immutable: true)
            _ = await Images.shared.load(ad.markSrc, immutable: false)
        }
    }

    // MARK: Sleep

    private var awake = Set<String>()

    func isAwake(_ slot: String) -> Bool {
        awake.contains(slot) || (!isTest && defaults.bool(forKey: "muslim-ads.awake.\(slot)"))
    }

    private func markAwake(_ slot: String) {
        awake.insert(slot)
        // In test the flag is not kept: the publisher must be able to see both cases again.
        if !isTest { defaults.set(true, forKey: "muslim-ads.awake.\(slot)") }
    }

    // MARK: seen and viewsByDay

    /// Ads whose impression left in the last hour, most recent first. Memory only, never on disk.
    private var seenAds: [(ad: String, at: Date)] = []

    func seen() -> [String] {
        seenAds.removeAll { Date().timeIntervalSince($0.at) > 3600 }
        return seenAds.map(\.ad)
    }

    private func viewLog() -> ViewLog.Log {
        defaults.dictionary(forKey: ViewLog.storageKey) as? ViewLog.Log ?? [:]
    }

    // MARK: Impressions

    private var counted = Set<String>()
    private var pendingImpressions: [(imp: String, receivedAt: Date, width: Int)] = []
    private var sendingImpressions = false

    /// Called once the ad has been at least half on screen for one second.
    func impression(imp: String, ad: String?, receivedAt: Date, width: Double, sleeping: Bool) {
        guard counted.insert(imp).inserted else { return }
        if !sleeping, let ad {
            seenAds.removeAll { $0.ad == ad }
            seenAds.insert((ad, Date()), at: 0)
            if seenAds.count > 60 { seenAds.removeLast(seenAds.count - 60) }
            if !isTest {
                let log = ViewLog.record(viewLog(), ad: ad, now: Date(), ViewLog.calendar())
                defaults.set(log, forKey: ViewLog.storageKey)
            }
        }
        pendingImpressions.append((imp, receivedAt, Int(width.rounded())))
        flushImpressions()
    }

    private func flushImpressions() {
        guard !sendingImpressions, let url = impressionUrl else { return }
        // An `imp` is worth one hour after it was received.
        pendingImpressions.removeAll { Date().timeIntervalSince($0.receivedAt) > 3600 }
        guard !pendingImpressions.isEmpty else { return }
        let batch = Array(pendingImpressions.prefix(50))
        pendingImpressions.removeFirst(batch.count)
        sendingImpressions = true
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "t": batch.map { ["t": $0.imp, "w": $0.width] as [String: Any] },
        ])
        Task {
            var retry = false
            do {
                let (_, response) = try await session.data(for: request)
                // 4xx: refused for good, sending it again changes nothing.
                retry = ((response as? HTTPURLResponse)?.statusCode ?? 0) >= 500
            } catch {
                retry = true
            }
            sendingImpressions = false
            if retry {
                pendingImpressions.insert(contentsOf: batch, at: 0) // sent again on return to the app
            } else {
                flushImpressions()
            }
        }
    }

    // MARK: Clicks and links

    /// Clicks whose count was not confirmed yet; sent again when the app becomes active.
    private var pendingClicks: [URL] = []

    func open(_ ad: ServedAd) async {
        guard let store = ad.store else { return openExternal(ad.click) }
        // Count first (wait 700 ms at most): opening a store may suspend the app before the request leaves.
        if !pendingClicks.contains(ad.click) {
            pendingClicks.append(ad.click)
            if pendingClicks.count > 20 { pendingClicks.removeFirst() }
        }
        let click = ad.click
        let track = Task { await self.sendClick(click) }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await track.value }
            group.addTask { try? await Task.sleep(nanoseconds: 700_000_000) }
            await group.next()
            group.cancelAll()
        }
        #if os(iOS)
        if let target = appStoreTarget(store), await Presenter.presentStore(target) { return }
        #endif
        if let url = URL(string: store.url) { openExternal(url) }
    }

    private func sendClick(_ url: URL) async {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        guard let (_, response) = try? await session.data(for: request),
              ((response as? HTTPURLResponse)?.statusCode ?? 500) < 500 else { return }
        pendingClicks.removeAll { $0 == url }
    }

    func openInfo(_ url: URL) {
        if let openUrl = config?.openUrl { return openUrl(url) }
        #if os(iOS)
        if Presenter.presentSafari(url) { return }
        #endif
        openExternal(url)
    }

    func openExternal(_ url: URL) {
        if let openUrl = config?.openUrl { return openUrl(url) }
        #if canImport(UIKit)
        UIApplication.shared.open(url)
        #elseif canImport(AppKit)
        NSWorkspace.shared.open(url)
        #endif
    }
}
