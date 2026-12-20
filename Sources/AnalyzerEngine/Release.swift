import Foundation

/// "1.10.2", compared number by number (so 1.10 is newer than 1.9, and 1.2 equals 1.2.0).
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let parts: [Int]

    /// Reads "1.2.0" or a tag like "v1.2.0". Nil for anything else, such as "1.3.0-beta".
    public init?(_ s: String) {
        let t = s.hasPrefix("v") ? String(s.dropFirst()) : s
        let p = t.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...4).contains(p.count), p.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        parts = p.compactMap { $0 }
    }

    private func at(_ i: Int) -> Int { i < parts.count ? parts[i] : 0 }
    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) where a.at(i) != b.at(i) { return a.at(i) < b.at(i) }
        return false
    }
    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
    public var description: String { parts.map(String.init).joined(separator: ".") }
}

/// The newest published release, from GitHub's "latest release" answer.
public struct AppRelease: Equatable, Sendable {
    public static let assetName = "Room-Analyzer.zip"

    public var version: AppVersion
    public var zip: URL
    /// The zip's SHA-256 as GitHub recorded it, lowercase hex. Nothing is installed without a match.
    public var sha256: String
    public var page: URL?

    public enum Problem: Error, Equatable { case unreadable, noDownload }

    private struct Answer: Decodable {
        struct Asset: Decodable { var name: String; var browser_download_url: URL; var digest: String? }
        var tag_name: String
        var html_url: URL?
        var assets: [Asset]
    }

    public init(version: AppVersion, zip: URL, sha256: String, page: URL? = nil) {
        self.version = version; self.zip = zip; self.sha256 = sha256; self.page = page
    }

    /// A release without the zip or its fingerprint can't be installed safely, so it's an error.
    public init(json: Data) throws {
        guard let a = try? JSONDecoder().decode(Answer.self, from: json), let v = AppVersion(a.tag_name) else { throw Problem.unreadable }
        guard let z = a.assets.first(where: { $0.name == Self.assetName }), let d = z.digest?.lowercased(), d.hasPrefix("sha256:"),
              d.count == 71, d.dropFirst(7).allSatisfy(\.isHexDigit) else { throw Problem.noDownload }
        self.init(version: v, zip: z.browser_download_url, sha256: String(d.dropFirst(7)), page: a.html_url)
    }
}
