import Foundation

/// This build's version, from the bundle: "0.1.0" and its build number.
enum AppVersion {
    static var short: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?" }
    /// "0.1.0 (build 12)".
    static var text: String { "\(short) (build \(build))" }
}
