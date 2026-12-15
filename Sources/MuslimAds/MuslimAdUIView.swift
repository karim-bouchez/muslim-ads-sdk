#if canImport(UIKit)
import SwiftUI
import UIKit

/// `MuslimAd` for UIKit screens. Pin its leading and trailing edges; its height follows the ad (iOS 16+;
/// on iOS 15, give it a height constraint).
public final class MuslimAdUIView: UIView {
    private let host: UIHostingController<AnyView>

    /// - Parameter sleeping: your own ad, shown while the slot is asleep (`loue-…`).
    public init(slot: String, format: String, preload: Bool = false, lang: String? = nil,
                sleeping: UIView? = nil, onEmpty: ((String) -> Void)? = nil) {
        let ad = MuslimAd(slot: slot, format: format, preload: preload, lang: lang, onEmpty: onEmpty) {
            if let sleeping { Wrapped(view: sleeping) }
        }
        host = UIHostingController(rootView: AnyView(ad))
        super.init(frame: .zero)
        if #available(iOS 16.0, tvOS 16.0, *) { host.sizingOptions = .intrinsicContentSize }
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: topAnchor),
            host.view.bottomAnchor.constraint(equalTo: bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    private struct Wrapped: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ view: UIView, context: Context) {}
    }
}
#endif
