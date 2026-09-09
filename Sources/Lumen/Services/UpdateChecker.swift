import Foundation

/// A newer release than the running build, discovered via the GitHub Releases
/// API. `isBrewInstall` decides whether we point the user at `brew upgrade` or a
/// direct download — Lumen is distributed both ways.
struct UpdateInfo: Equatable, Sendable {
    let version: String          // e.g. "0.3.0"
    let releaseURL: URL
    let isBrewInstall: Bool

    /// The one-liner a Homebrew user runs to upgrade.
    static let brewUpgradeCommand = "brew upgrade --cask lumen-photos"
}

/// Checks GitHub Releases for a newer version. Notify-only: it never downloads
/// or installs (that would fight Homebrew's own version tracking) — it just
/// tells the user an update exists and how to get it.
enum UpdateChecker {
    private static let repo = "rescenedev/lumen"
    private static let latestAPI = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!

    /// The running app's marketing version (CFBundleShortVersionString).
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// True when this copy is managed by a Homebrew cask (Apple Silicon or Intel
    /// Caskroom). Determines which upgrade path we suggest.
    static var isBrewInstall: Bool {
        ["/opt/homebrew/Caskroom/lumen-photos", "/usr/local/Caskroom/lumen-photos"]
            .contains { FileManager.default.fileExists(atPath: $0) }
    }

    enum CheckResult: Equatable {
        case update(UpdateInfo), current, failed(String)
    }

    static func check() async -> CheckResult {
        var request = URLRequest(url: latestAPI, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return parse(data: data, statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0,
                         current: currentVersion, brew: isBrewInstall)
        } catch { return .failed(error.localizedDescription) }
    }

    static func parse(data: Data, statusCode: Int, current: String, brew: Bool) -> CheckResult {
        guard statusCode == 200 else { return .failed("The update server returned HTTP \(statusCode). Try again later.") }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              tag.contains(where: \.isNumber) else { return .failed("The update response was invalid.") }
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard isNewer(latest, than: current) else { return .current }
        let releaseURL = (json["html_url"] as? String).flatMap(URL.init)
            .flatMap { $0.scheme == "https" && $0.host == "github.com" ? $0 : nil }
            ?? URL(string: "https://github.com/\(repo)/releases/latest")!
        return .update(UpdateInfo(version: latest, releaseURL: releaseURL, isBrewInstall: brew))
    }

    /// Numeric, component-wise version comparison ("0.10.0" > "0.9.0").
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        // Take each component's leading digits so a pre-release suffix doesn't
        // zero out the number ("1.2.3-beta" → [1,2,3], not [1,2,0]).
        func parts(_ v: String) -> [Int] {
            v.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = parts(candidate)
        let b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
