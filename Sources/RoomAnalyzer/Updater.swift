import AppKit
import AnalyzerEngine
import CryptoKit
import Security

/// Looks for a newer release on GitHub at launch and every six hours, and installs it when
/// someone clicks Update. It never installs by itself: that stops the meter for a few seconds,
/// and macOS asks for the microphone again afterwards, so somebody should be at the Mac.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(AppRelease)
        case installing(AppRelease, String)
        /// What went wrong, and the release if it got as far as finding one.
        case failed(String, AppRelease?)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastChecked: Date?

    /// ROOMANALYZER_UPDATE_FEED points a test run at a made-up release (a file:// URL is fine), and
    /// with it ROOMANALYZER_UPDATE_NOW installs that without the click.
    private static let testFeed = Analyzer.env["ROOMANALYZER_UPDATE_FEED"].flatMap(URL.init(string:))
    private static let feed = testFeed ?? URL(string: "https://api.github.com/repos/gpproduction/room-analyzer/releases/latest")!
    static let downloads = URL(string: "https://github.com/gpproduction/room-analyzer/releases/latest")!
    private var timer: Timer?

    /// The newer release, if there is one to install.
    var available: AppRelease? {
        switch state {
        case .available(let r), .installing(let r, _), .failed(_, let r?): return r
        default: return nil
        }
    }

    var busy: Bool {
        switch state { case .checking, .installing: return true; default: return false }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.check(quietly: true) }
        }
        Task {
            await check(quietly: true)
            if Self.testFeed != nil, Analyzer.env["ROOMANALYZER_UPDATE_NOW"] != nil { await install() }
        }
    }

    /// `quietly`: a check nobody asked for doesn't report being offline.
    func check(quietly: Bool = false) async {
        guard !busy else { return }
        let before = state
        state = .checking
        do {
            var req = URLRequest(url: Self.feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw Failure("GitHub answered with an error (\(h.statusCode)). Try again later.") }
            let r = try AppRelease(json: data)
            lastChecked = Date()
            if let mine = AppVersion(Analyzer.version), mine < r.version { state = .available(r) } else { state = .upToDate }
        } catch {
            appLog.notice("update check failed: \(error)")
            if quietly { state = before } else { state = .failed("Couldn't check for updates. \(Self.words(error))", nil) }
        }
    }

    func install() async {
        guard !busy, let r = available else { return }
        guard Analyzer.shared.calibrating == nil else {
            state = .failed("Finish calibrating first, then update.", r)
            return
        }
        let app = Bundle.main.bundleURL
        do {
            try Self.checkCanReplace(app)
            state = .installing(r, "Downloading…")
            guard Self.testFeed != nil || r.zip.scheme == "https" else { throw Failure("The download address isn't secure.") }
            let (file, resp) = try await URLSession.shared.download(from: r.zip)
            defer { try? FileManager.default.removeItem(at: file) }
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw Failure("The download failed (\(h.statusCode)).") }
            state = .installing(r, "Installing…")
            try await Task.detached(priority: .userInitiated) { try Self.replace(app, with: file, release: r) }.value
            appLog.notice("updated \(Analyzer.version) to \(r.version); reopening")
            try Self.reopenAfterQuit(app)
            NSApp.terminate(nil)
        } catch {
            appLog.notice("update to \(r.version) failed: \(error)")
            state = .failed("The update wasn't installed, so this is still \(Analyzer.version). \(Self.words(error))", r)
        }
    }

    // MARK: Steps

    struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private static func words(_ e: Error) -> String {
        if let p = e as? AppRelease.Problem {
            return p == .noDownload ? "The newest release has no download that can be verified." : "GitHub's answer couldn't be read. Try again later."
        }
        return e.localizedDescription
    }

    private static func checkCanReplace(_ app: URL) throws {
        // macOS runs a freshly downloaded app from a hidden read-only copy until it's moved.
        if app.path.contains("/AppTranslocation/") || app.path.hasPrefix("/Volumes/") {
            throw Failure("Quit Room Analyzer, drag it into Applications, open it from there and update again.")
        }
        guard app.pathExtension == "app", FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw Failure("This Mac account can't change apps in \(app.deletingLastPathComponent().lastPathComponent). Use an administrator account, or download it by hand.")
        }
    }

    /// Checks the download is exactly what was published, unpacks it and swaps it in. The old app
    /// stays in place until the new one has passed every check.
    private nonisolated static func replace(_ app: URL, with zip: URL, release: AppRelease) throws {
        let fm = FileManager.default
        let hash = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
        guard hash == release.sha256 else { throw Failure("The download doesn't match what was published. Try again.") }

        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: work) }
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
        let new = work.appendingPathComponent("Room Analyzer.app", isDirectory: true)
        guard let b = Bundle(url: new), b.bundleIdentifier == Bundle.main.bundleIdentifier,
              (b.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init) == release.version else {
            throw Failure("The download isn't Room Analyzer \(release.version).")
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(new as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate), nil) == errSecSuccess else {
            throw Failure("The downloaded app is damaged. Try again.")
        }
        _ = try fm.replaceItemAt(app, withItemAt: new, options: .usingNewMetadataOnly)
    }

    private nonisolated static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure("The download couldn't be unpacked.") }
    }

    /// A small helper waits for this copy to quit, then opens the new one.
    private static func reopenAfterQuit(_ app: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The path and settings are arguments, never part of the script.
        p.arguments = ["-c", "pid=$1; shift; while /bin/kill -0 \"$pid\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$@\"",
                       "reopen", String(ProcessInfo.processInfo.processIdentifier)]
            // A test run stays a test run.
            + Analyzer.env.filter { $0.key.hasPrefix("ROOMANALYZER_") && $0.key != "ROOMANALYZER_UPDATE_NOW" }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
            + [app.path]
        try p.run()
    }
}
