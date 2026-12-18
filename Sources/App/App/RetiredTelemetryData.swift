import Foundation

/// Glyvox 0.13.0 through 0.26.x could share anonymous usage data through the
/// PostHog SDK. The SDK and the choice are gone; this removes what an earlier
/// official build may have left on disk: the SDK's event queue and anonymous
/// ID (a `phc_`-named folder under this bundle's Application Support folder)
/// and a pending crash report. Nothing else in those folders is touched.
enum RetiredTelemetryData {
    static func remove(bundleID: String? = Bundle.main.bundleIdentifier,
                       support: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                       caches: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
                       fileManager: FileManager = .default) {
        guard let bundleID, !bundleID.isEmpty, !bundleID.contains("/"), !bundleID.hasPrefix(".") else { return }
        var targets: [URL] = []
        if let folder = support?.appendingPathComponent(bundleID, isDirectory: true),
           let names = try? fileManager.contentsOfDirectory(atPath: folder.path) {
            targets += names.filter { $0.range(of: #"^phc_[A-Za-z0-9]+$"#, options: .regularExpression) != nil }
                .map { folder.appendingPathComponent($0, isDirectory: true) }
        }
        if let caches {
            targets.append(caches.appendingPathComponent("com.plausiblelabs.crashreporter.data", isDirectory: true)
                .appendingPathComponent(bundleID, isDirectory: true))
        }
        for url in targets where fileManager.fileExists(atPath: url.path) {
            try? fileManager.removeItem(at: url)
        }
    }
}
