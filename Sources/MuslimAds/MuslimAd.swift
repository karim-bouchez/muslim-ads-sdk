import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// One Muslim Ads slot. It asks for an ad at each display, shows it, counts it and opens it.
///
/// Shows nothing while there is nothing to show (no empty frame, no waiting).
/// For a slot you still rent out yourself (`loue-…`), pass your own ad as content: it is shown until the
/// slot's date, then never again.
public struct MuslimAd<Sleeping: View>: View {
    let slot: String
    let format: String
    let preload: Bool
    let lang: String?
    let onEmpty: ((String) -> Void)?
    let sleeping: Sleeping

    @StateObject private var model = SlotModel()
    @ObservedObject private var engine = Engine.shared
    @State private var foregrounds = 0

    /// - Parameters:
    ///   - slot: the slot's name (`accueil`). Its format is fixed by its first request: rename it to change format.
    ///   - format: `320x50`, `320x100`, `300x250`, `728x90`, `240x400` or `160x600`.
    ///   - preload: for a screen opened often and briefly: the next ad is asked ahead, once this one is counted.
    ///   - lang: this slot's language, if it differs from `MuslimAds.configure(lang:)`.
    ///   - onEmpty: called with the reason when nothing is shown. Show another network only for
    ///     `no_ad`, `no_language` and `pending`.
    ///   - sleeping: your own ad, shown while the slot is asleep (`loue-…`).
    public init(slot: String, format: String, preload: Bool = false, lang: String? = nil,
                onEmpty: ((String) -> Void)? = nil, @ViewBuilder sleeping: () -> Sleeping) {
        self.slot = slot
        self.format = format
        self.preload = preload
        self.lang = lang
        self.onEmpty = onEmpty
        self.sleeping = sleeping()
    }

    private var effectiveLang: String { lang ?? engine.config?.lang ?? defaultLanguage() }

    private struct DisplayKey: Equatable {
        let lang: String
        let revision: Int
        let foregrounds: Int
    }

    public var body: some View {
        #if os(tvOS)
        EmptyView()
        #else
        ZStack {
            switch model.state {
            case .waiting, .sleep:
                if engine.config?.enabled == true, !engine.isAwake(slot) {
                    sleeping.background(ProbeView(probe: model.probe))
                }
            case let .ad(ad, image, mark):
                if let size = adSize(container: model.width, w: ad.w, h: ad.h) {
                    banner(ad, image: image, mark: mark, size: size)
                }
            case .empty:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity)
        .background(GeometryReader { geometry in
            Color.clear
                .onAppear { model.width = geometry.size.width }
                .onChange(of: geometry.size.width) { model.width = $0 }
        })
        .onReceive(NotificationCenter.default.publisher(for: foregroundNotification)) { _ in foregrounds += 1 }
        // One request per display: appearing, coming back to the screen or the app, a new language.
        // Cancelled when the view disappears, which also stops counting.
        .task(id: DisplayKey(lang: effectiveLang, revision: engine.revision, foregrounds: foregrounds)) {
            await model.run(slot: slot, format: format, lang: effectiveLang, preload: preload, onEmpty: onEmpty)
        }
        #endif
    }

    private func banner(_ ad: ServedAd, image: PlatformImage, mark: PlatformImage, size: CGSize) -> some View {
        func place<V: View>(_ zone: (x: Double, y: Double, w: Double, h: Double), _ view: V) -> some View {
            view.frame(width: zone.w * size.width, height: zone.h * size.height)
                .padding(.leading, zone.x * size.width)
                .padding(.top, zone.y * size.height)
        }
        var alt = AttributedString(ad.alt)
        alt[AttributeScopes.FoundationAttributes.LanguageIdentifierAttribute.self] = ad.lang
        return ZStack(alignment: .topLeading) {
            Button { Task { await Engine.shared.open(ad) } } label: {
                Image(platformImage: image).resizable().frame(width: size.width, height: size.height)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(alt))
            .accessibilityAddTraits(.isLink)
            // The badge is served, never drawn here: its look and place can change without an app update.
            place((ad.mark.x, ad.mark.y, ad.mark.w, ad.mark.h), Image(platformImage: mark).resizable())
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            place((ad.badge.x, ad.badge.y, ad.badge.w, ad.badge.h),
                  Button { if let info = ad.info { Engine.shared.openInfo(info) } } label: {
                      Color.clear.contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel(badgeLabel(effectiveLang))
                  .accessibilityAddTraits(.isLink))
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: ad.radius, style: .continuous))
        .background(ProbeView(probe: model.probe))
        // Served positions are physical, already mirrored for Arabic: no flip by a right-to-left interface.
        .environment(\.layoutDirection, .leftToRight)
    }

    private var foregroundNotification: Notification.Name {
        #if canImport(UIKit)
        return UIApplication.willEnterForegroundNotification
        #else
        return NSApplication.didBecomeActiveNotification
        #endif
    }
}

extension MuslimAd where Sleeping == EmptyView {
    public init(slot: String, format: String, preload: Bool = false, lang: String? = nil,
                onEmpty: ((String) -> Void)? = nil) {
        self.init(slot: slot, format: format, preload: preload, lang: lang, onEmpty: onEmpty) { EmptyView() }
    }
}

/// State of one slot on screen.
@MainActor
final class SlotModel: ObservableObject {
    enum State {
        case waiting
        case sleep
        case ad(ServedAd, PlatformImage, PlatformImage)
        case empty
    }

    @Published var state = State.waiting
    @Published var width: Double = 0
    let probe = Probe()

    func run(slot: String, format: String, lang: String, preload: Bool, onEmpty: ((String) -> Void)?) async {
        if case .sleep = state {} else { state = .waiting } // never keep one display's ad for the next
        let answer = await Engine.shared.next(slot: slot, format: format, lang: lang)
        guard !Task.isCancelled else { return }
        switch answer {
        case let .empty(reason):
            state = .empty
            onEmpty?(reason)
        case let .sleep(imp):
            state = .sleep
            let received = Date()
            // Counted like ours (nothing billed): it tells the publisher what the slot would earn.
            if let imp, let width = await visibleWidth(of: nil) {
                Engine.shared.impression(imp: imp, ad: nil, receivedAt: received, width: width, sleeping: true)
            }
        case let .ad(ad):
            // Shown only once the image AND the badge are loaded: without its badge, an ad is not labelled.
            let markTask = Task { await Images.shared.load(ad.markSrc, immutable: false) != nil }
            let image = await Images.shared.load(ad.img, immutable: true)
            let markLoaded = await markTask.value
            let mark = markLoaded ? await Images.shared.load(ad.markSrc, immutable: false) : nil
            guard !Task.isCancelled else { return }
            guard let image, let mark else {
                state = .empty
                onEmpty?("image")
                return
            }
            state = .ad(ad, image, mark)
            guard let width = await visibleWidth(of: ad) else { return }
            Engine.shared.impression(imp: ad.imp, ad: ad.ad, receivedAt: ad.receivedAt, width: width, sleeping: false)
            if preload { Engine.shared.preload(slot: slot, format: format, lang: lang) }
        }
    }

    /// Waits until at least half of the ad has been on screen for one second in a row, checked every half second.
    /// nil when the display ends first.
    private func visibleWidth(of ad: ServedAd?) async -> Double? {
        var since: Date?
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return nil }
            let fits = ad.map { adSize(container: width, w: $0.w, h: $0.h) != nil } ?? true
            guard fits, let shown = probe.halfVisibleWidth() else {
                since = nil
                continue
            }
            let start = since ?? Date()
            since = start
            if Date().timeIntervalSince(start) >= 0.999 { return shown }
        }
        return nil
    }
}
