import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
typealias PlatformView = UIView
#elseif canImport(AppKit)
import AppKit
typealias PlatformImage = NSImage
typealias PlatformView = NSView
#endif
#if os(iOS)
import SafariServices
import StoreKit
#endif

extension Image {
    init(platformImage image: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: image)
        #else
        self.init(nsImage: image)
        #endif
    }
}

/// Downloads ad images (WebP, decoded by the system) through a disk cache of their own.
@MainActor
final class Images {
    static let shared = Images()
    private let memory = NSCache<NSURL, PlatformImage>()
    private let session: URLSession

    init() {
        let conf = URLSessionConfiguration.default
        conf.urlCache = URLCache(memoryCapacity: 2 << 20, diskCapacity: 30 << 20, diskPath: "MuslimAds")
        session = URLSession(configuration: conf)
    }

    /// `immutable`: the ad image's address never changes content, so the disk copy is always good.
    /// The badge follows the server's cache headers (it may change).
    func load(_ url: URL, immutable: Bool) async -> PlatformImage? {
        if let image = memory.object(forKey: url as NSURL) { return image }
        let request = URLRequest(url: url, cachePolicy: immutable ? .returnCacheDataElseLoad : .useProtocolCachePolicy,
                                 timeoutInterval: 15)
        guard let (data, response) = try? await session.data(for: request),
              (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0),
              let image = PlatformImage(data: data) else { return nil }
        memory.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// A plain view placed behind the ad, to read where it really is in its window.
@MainActor
final class Probe {
    weak var view: PlatformView?

    /// Width of the ad when at least half of it is on screen, app and window in the foreground; else nil.
    func halfVisibleWidth() -> Double? {
        guard let view, let window = view.window else { return nil }
        #if canImport(UIKit)
        guard !window.isHidden, window.windowScene?.activationState == .foregroundActive else { return nil }
        let frame = view.convert(view.bounds, to: nil)
        let bounds = window.bounds
        #else
        guard NSApp.isActive, window.occlusionState.contains(.visible) else { return nil }
        let frame = view.convert(view.bounds, to: nil)
        let bounds = CGRect(origin: .zero, size: window.frame.size)
        #endif
        return visibleFraction(frame, in: bounds) >= 0.5 ? Double(view.bounds.width) : nil
    }
}

#if canImport(UIKit)
struct ProbeView: UIViewRepresentable {
    let probe: Probe
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        probe.view = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { probe.view = view }
}
#else
struct ProbeView: NSViewRepresentable {
    let probe: Probe
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        probe.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { probe.view = view }
}
#endif

#if os(iOS)
/// Presents Apple sheets over the app's top screen.
@MainActor
enum Presenter {
    private final class StoreDelegate: NSObject, SKStoreProductViewControllerDelegate {
        func productViewControllerDidFinish(_ controller: SKStoreProductViewController) {
            // Called on the main thread; the hop only satisfies strict concurrency on older SDKs.
            Task { @MainActor in controller.dismiss(animated: true) }
        }
    }

    private static let storeDelegate = StoreDelegate()

    static func top() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
        var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    /// The full App Store page inside the app: the person comes back exactly where they were.
    /// false when nothing was shown; the caller then opens `store.url`.
    static func presentStore(_ target: (id: Int, ct: String?, pt: String?)) async -> Bool {
        let controller = SKStoreProductViewController()
        controller.delegate = storeDelegate
        var parameters: [String: Any] = [SKStoreProductParameterITunesItemIdentifier: NSNumber(value: target.id)]
        if let ct = target.ct { parameters[SKStoreProductParameterCampaignToken] = ct }
        if let pt = target.pt { parameters[SKStoreProductParameterProviderToken] = pt }
        do { try await controller.loadProduct(withParameters: parameters) } catch { return false }
        guard let top = top() else { return false }
        top.present(controller, animated: true)
        return true
    }

    static func presentSafari(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased()), let top = top() else { return false }
        top.present(SFSafariViewController(url: url), animated: true)
        return true
    }
}
#endif
