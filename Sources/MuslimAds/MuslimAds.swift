import Foundation

/// Muslim Ads: ads for Muslim apps and sites (https://muslimads.devndin.com).
///
/// Call `MuslimAds.configure(site:)` once at launch, then place a `MuslimAd` view per ad slot.
public enum MuslimAds {
    /// Sent with every request as `client: "swift/<version>"`, so the server knows which integration is up to date.
    public static let version = "1.0.0"

    /// Configures the package. Call it once at launch (again to change the language: slots ask for a new ad).
    ///
    /// - Parameters:
    ///   - site: the app's key, `ms_…`, from the Muslim Ads dashboard.
    ///   - test: shows the default Muslim Ads ad and counts nothing. Defaults to `true` in DEBUG builds.
    ///     Pass your own flag if your app's debug configuration is not named "Debug".
    ///   - apiUrl: defaults to `https://muslimads.devndin.com`.
    ///   - lang: the language the app is displayed in (`fr`, `en`, `ar`…); defaults to the app's, else the phone's.
    ///   - wake: test builds only: slots asleep until a date (`loue-…`) receive the default ad.
    ///   - sample: test builds only: `["own"]`, `["store"]` or both, to see those cases without a real campaign.
    ///   - enabled: `false` shows no ad and sends nothing (store screenshots).
    ///   - onError: the only errors worth reporting (a bug in the integration). Passing states are never reported.
    ///   - openUrl: opens ad and "why this ad" links yourself (a browser app opens them in a new tab).
    @MainActor
    public static func configure(
        site: String,
        test: Bool? = nil,
        apiUrl: URL? = nil,
        lang: String? = nil,
        wake: Bool = false,
        sample: [String] = [],
        enabled: Bool = true,
        onError: ((MuslimAdsError) -> Void)? = nil,
        openUrl: ((URL) -> Void)? = nil
    ) {
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        Engine.shared.configure(Config(
            site: site, test: test ?? debug,
            apiUrl: apiUrl ?? URL(string: "https://muslimads.devndin.com")!,
            lang: lang, wake: wake, sample: sample, enabled: enabled, onError: onError, openUrl: openUrl
        ))
    }
}

/// An error to fix before release. Passing states (`paused`, `pending`, `no_ad`, network…) never arrive here.
public enum MuslimAdsError: Error, Equatable, Sendable {
    /// A slot was refused: `invalid_slot` (empty name or unknown format), `too_many_slots`, or `unknown_site`
    /// (wrong `site` key: open "Add a site" again in the dashboard).
    case slot(code: String, slot: String)
    /// `/v1/serve` answered 400 (malformed request) or 413 (request too large).
    case http(status: Int, body: String)
}

struct Config {
    var site: String
    var test: Bool
    var apiUrl: URL
    var lang: String?
    var wake: Bool
    var sample: [String]
    var enabled: Bool
    var onError: ((MuslimAdsError) -> Void)?
    var openUrl: ((URL) -> Void)?
}
