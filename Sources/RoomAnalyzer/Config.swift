import Foundation
import Combine
import AnalyzerEngine

/// How Room Analyzer is set up, kept as plain JSON so a person can read and edit it:
/// ~/Library/Application Support/RoomAnalyzer/config.json. Every field is optional when
/// written by hand. The Backstage key is not in this file: it's in the Keychain.
///
///     {
///       "backstage": "192.168.1.100:8080",
///       "deviceName": "FOH Mac",
///       "input": { "uid": "AppleUSBAudioEngine:Focusrite:Scarlett 2i2 USB:…", "name": "Scarlett 2i2 USB", "channel": 1 },
///       "rta": { "fftSize": 16384, "averaging": "medium", "resolution": "1/3" },
///       "calibratorDb": 94,
///       "correctionFile": "EMM6-12345.txt",
///       "calibration": { "offsetDb": 127.4, "at": "2026-12-14T14:02:00Z", "targetDb": 94, "measuredDbfs": -33.4,
///                        "deviceUID": "…", "deviceName": "Scarlett 2i2 USB", "channel": 1, "sampleRate": 48000,
///                        "correctionFile": "EMM6-12345.txt" }
///     }
struct AppConfig: Codable, Equatable {
    struct Input: Codable, Equatable {
        var uid: String
        var name: String
        /// Counted from 1, as printed on the interface.
        var channel: Int
    }

    /// Backstage's address: "192.168.1.100:8080". Empty: don't connect.
    var backstage = ""
    /// The name Backstage shows: "Receiving from FOH Mac".
    var deviceName = ""
    var input: Input?
    var rta = RTASettings()
    var calibratorDb = 94.0
    /// A file in the corrections folder beside config.json.
    var correctionFile: String?
    var calibration: Calibration?

    init() {}

    private enum Keys: String, CodingKey { case backstage, deviceName, input, rta, calibratorDb, correctionFile, calibration }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        backstage = try c.decodeIfPresent(String.self, forKey: .backstage) ?? ""
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        input = try c.decodeIfPresent(Input.self, forKey: .input)
        rta = try c.decodeIfPresent(RTASettings.self, forKey: .rta) ?? RTASettings()
        if !Spectrum.sizes.contains(rta.fftSize) { rta.fftSize = 16384 }
        calibratorDb = try c.decodeIfPresent(Double.self, forKey: .calibratorDb) ?? 94
        correctionFile = try c.decodeIfPresent(String.self, forKey: .correctionFile)
        calibration = try c.decodeIfPresent(Calibration.self, forKey: .calibration)
    }

    static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }
}

/// Keeps the config file and the running app in step: edits to the file are picked up
/// within a second, and changes made in the app are written back to the file. Every setup
/// that loads or saves cleanly is copied to config.last-good.json; if config.json has a
/// mistake in it, the app runs on that copy and says so.
final class ConfigStore: ObservableObject {
    @Published private(set) var config = AppConfig()
    /// Why the file couldn't be read, if it couldn't.
    @Published private(set) var fileError: String?

    let folder: URL
    let url: URL
    var lastGoodURL: URL { folder.appendingPathComponent("config.last-good.json") }
    /// Mic correction files live here, copied in by Import.
    var correctionsFolder: URL { folder.appendingPathComponent("corrections", isDirectory: true) }

    private var lastModified: Date?
    private var unreadable = false
    private var timer: Timer?

    init(folder: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.folder = folder ?? support.appendingPathComponent("RoomAnalyzer", isDirectory: true)
        url = self.folder.appendingPathComponent("config.json")
        if let c = read() {
            config = c
        } else if fileError == nil {
            config.deviceName = Host.current().localizedName ?? "FOH Mac"
            write()
        } else if let data = try? Data(contentsOf: lastGoodURL), let c = try? AppConfig.decoder().decode(AppConfig.self, from: data) {
            config = c
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
    }

    /// Change the setup from the app. Writes the file.
    func update(_ change: (inout AppConfig) -> Void) {
        var c = config
        change(&c)
        guard c != config else { return }
        config = c
        write()
    }

    private func poll() {
        let mod = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard mod != lastModified else { return }
        if let c = read(), c != config { config = c }
    }

    private func read() -> AppConfig? {
        lastModified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            let c = try AppConfig.decoder().decode(AppConfig.self, from: data)
            fileError = nil
            unreadable = false
            keepLastGood(c, data)
            return c
        } catch {
            fileError = Self.explain(error)
            unreadable = true
            return nil
        }
    }

    private func write() {
        guard let data = try? AppConfig.encoder().encode(config) else { return }
        if let old = try? Data(contentsOf: url), old == data { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            if unreadable {
                // Keep the broken file under another name before saving over it.
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "yyyyMMdd-HHmmss"
                try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent("config.unreadable-\(f.string(from: Date())).json"))
                unreadable = false
            }
            try data.write(to: url, options: .atomic)
            lastModified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            fileError = nil
            keepLastGood(config, data)
        } catch {
            fileError = "Couldn't save the setup: \(error.localizedDescription)"
        }
    }

    private func keepLastGood(_ c: AppConfig, _ data: Data) {
        guard c != AppConfig() else { return }
        if let old = try? Data(contentsOf: lastGoodURL), old == data { return }
        try? data.write(to: lastGoodURL, options: .atomic)
    }

    private static func explain(_ error: Error) -> String {
        guard let e = error as? DecodingError else { return error.localizedDescription }
        func path(_ p: [CodingKey]) -> String { p.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined() }
        switch e {
        case .dataCorrupted(let ctx): return "Not valid JSON: \(ctx.underlyingError?.localizedDescription ?? ctx.debugDescription)"
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx): return "Wrong value at \(path(ctx.codingPath)): \(ctx.debugDescription)"
        case .keyNotFound(let k, let ctx): return "Missing \(k.stringValue) at \(path(ctx.codingPath))"
        @unknown default: return error.localizedDescription
        }
    }

    // MARK: Mic correction files

    /// Copies a correction file into the app's folder and checks it reads.
    func importCorrection(from source: URL) throws -> MicCorrection {
        let text = try String(contentsOf: source, encoding: .utf8)
        let corr = try MicCorrection.parse(text, name: source.lastPathComponent)
        try FileManager.default.createDirectory(at: correctionsFolder, withIntermediateDirectories: true)
        let dest = correctionsFolder.appendingPathComponent(source.lastPathComponent)
        if dest.standardizedFileURL != source.standardizedFileURL {
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: source, to: dest)
        }
        return corr
    }

    /// The correction file named in the setup, read fresh. Nil if none is set.
    func loadCorrection() -> Result<MicCorrection, Error>? {
        guard let name = config.correctionFile, !name.isEmpty else { return nil }
        let file = correctionsFolder.appendingPathComponent((name as NSString).lastPathComponent)
        return Result {
            try MicCorrection.parse(String(contentsOf: file, encoding: .utf8), name: name)
        }
    }
}

/// The Backstage key, kept in the Keychain rather than the setup file.
enum KeyStore {
    static let service = "com.gpproduction.roomanalyzer"
    static let account = "backstage-key"

    static func read() -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        return String(decoding: d, as: UTF8.self)
    }

    static func write(_ key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}
