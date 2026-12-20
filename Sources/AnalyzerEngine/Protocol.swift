import Foundation

/// The Backstage wire protocol, v1 (docs/ROOM-ANALYZER-PLAN.md in gpproduction/backstage).
/// JSON text frames on ws://<backstage>:8080/ws/analyzer with the header x-analyzer-key.
public enum AnalyzerProtocol {
    public static let version = 1
    public static let path = "/ws/analyzer"
    public static let keyHeader = "x-analyzer-key"
    public static let defaultPort = 8080
    /// Hello is re-sent this often (and right after connecting).
    public static let helloInterval = 5.0
    /// Frames per second.
    public static let frameRate = 10.0

    /// Turns what someone typed ("192.168.1.100", "backstage.local:8080", "ws://10.0.0.5:8080")
    /// into the analyzer's WebSocket URL, or nil if it can't be one.
    public static func url(from address: String) -> URL? {
        var s = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("http://") { s = "ws://" + s.dropFirst(7) }
        if s.hasPrefix("https://") { s = "wss://" + s.dropFirst(8) }
        if !s.contains("://") { s = "ws://" + s }
        guard var c = URLComponents(string: s), c.scheme == "ws" || c.scheme == "wss",
              let host = c.host, !host.isEmpty, !host.contains(" ") else { return nil }
        if c.port == nil && c.scheme == "ws" { c.port = defaultPort }
        c.path = path
        c.query = nil
        c.fragment = nil
        return c.url
    }

    /// Rounds to 0.1 dB for the wire.
    static func r1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
}

/// { "type": "hello", "v": 1, "device", "app", "input", "sampleRate", "cal": { offsetDb, at, correctionFile } }
public struct HelloMessage: Encodable, Equatable {
    public struct Cal: Encodable, Equatable {
        public var offsetDb: Double
        public var at: Date
        public var correctionFile: String?

        public init(offsetDb: Double, at: Date, correctionFile: String?) {
            self.offsetDb = offsetDb; self.at = at; self.correctionFile = correctionFile
        }

        enum K: String, CodingKey { case offsetDb, at, correctionFile }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: K.self)
            try c.encode(AnalyzerProtocol.r1(offsetDb), forKey: .offsetDb)
            try c.encode(HelloMessage.iso.string(from: at), forKey: .at)
            try c.encode(correctionFile, forKey: .correctionFile)
        }
    }

    public var device: String
    public var app: String
    public var input: String
    public var sampleRate: Double
    /// nil when the input isn't calibrated.
    public var cal: Cal?

    public init(device: String, app: String, input: String, sampleRate: Double, cal: Cal?) {
        self.device = device; self.app = app; self.input = input; self.sampleRate = sampleRate; self.cal = cal
    }

    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    enum K: String, CodingKey { case type, v, device, app, input, sampleRate, cal }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode("hello", forKey: .type)
        try c.encode(AnalyzerProtocol.version, forKey: .v)
        try c.encode(device, forKey: .device)
        try c.encode(app, forKey: .app)
        try c.encode(input, forKey: .input)
        try c.encode(sampleRate, forKey: .sampleRate)
        try c.encode(cal, forKey: .cal)
    }
}

/// { "type": "frame", "v": 1, "t", "spl": { A|C|Z: { fast, slow } }, "rta": { resolution, weighting, centers?, levels }, "peakDbfs", "peaks": { A|C|Z }, "clip" }
/// `peakDbfs` is the raw sample peak; `peaks` (app 1.2+) are the weighted signals' peaks, also in dBFS (±1.0 is 0).
/// SPL levels are calibrated dB SPL; null means silence, no calibration, or a band too narrow to measure.
/// Band levels are dB SPL too, except before calibration: then they're dBFS and `rta.unit` is "dBFS",
/// so the spectrum's shape still shows (Backstage 0.24+ labels it "not calibrated").
public struct FrameMessage: Encodable, Equatable {
    public var t: Int64
    public var spl: [Weighting: SPLReading.Pair]
    public var resolution: BandResolution
    /// Sent only in the first frame after a hello, and whenever the bands change.
    public var centers: [Double]?
    public var levels: [Double?]
    /// True when `levels` are dBFS (no calibration yet), false when they're dB SPL.
    public var levelsAreDbfs: Bool
    public var peakDbfs: Double?
    public var peaks: [Weighting: Double]
    public var clip: Bool

    public init(t: Int64, spl: [Weighting: SPLReading.Pair], resolution: BandResolution, centers: [Double]?,
                levels: [Double?], levelsAreDbfs: Bool = false, peakDbfs: Double?, peaks: [Weighting: Double] = [:], clip: Bool) {
        self.t = t; self.spl = spl; self.resolution = resolution; self.centers = centers
        self.levels = levels; self.levelsAreDbfs = levelsAreDbfs; self.peakDbfs = peakDbfs; self.peaks = peaks; self.clip = clip
    }

    /// Builds a frame from dBFS readings. With no calibration offset every SPL is null (Backstage
    /// must never show an uncalibrated number as dB SPL), and the bands go out as dBFS, marked so.
    public static func make(reading: SPLReading, bandsDbfs: [Double?], bands: [Band], resolution: BandResolution,
                            offsetDb: Double?, includeCenters: Bool, now: Date = Date()) -> FrameMessage {
        func cal(_ v: Double?, lo: Double) -> Double? {
            guard let v, let offsetDb else { return nil }
            let s = AnalyzerProtocol.r1(v + offsetDb)
            return s >= lo && s <= 200 ? s : nil
        }
        var spl: [Weighting: SPLReading.Pair] = [:]
        for w in Weighting.allCases {
            let p = reading.levels[w]
            spl[w] = .init(fast: cal(p?.fast, lo: 0), slow: cal(p?.slow, lo: 0))
        }
        return FrameMessage(
            t: Int64((now.timeIntervalSince1970 * 1000).rounded()),
            spl: spl, resolution: resolution,
            centers: includeCenters ? bands.map(\.nominal) : nil,
            levels: offsetDb == nil
                ? bandsDbfs.map { $0.flatMap { $0 >= -150 ? AnalyzerProtocol.r1(min(0, $0)) : nil } }
                : bandsDbfs.map { cal($0, lo: -50) },
            levelsAreDbfs: offsetDb == nil,
            peakDbfs: reading.peakDbfs.map { max(-200, AnalyzerProtocol.r1($0)) },
            peaks: reading.peaks.mapValues { max(-200, AnalyzerProtocol.r1($0)) },
            clip: reading.clip)
    }

    enum K: String, CodingKey { case type, v, t, spl, rta, peakDbfs, peaks, clip }
    enum PairK: String, CodingKey { case fast, slow }
    enum RtaK: String, CodingKey { case resolution, weighting, unit, centers, levels }
    enum WK: String, CodingKey { case A, C, Z }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode("frame", forKey: .type)
        try c.encode(AnalyzerProtocol.version, forKey: .v)
        try c.encode(t, forKey: .t)
        var s = c.nestedContainer(keyedBy: WK.self, forKey: .spl)
        for (w, k) in [(Weighting.A, WK.A), (.C, .C), (.Z, .Z)] {
            var p = s.nestedContainer(keyedBy: PairK.self, forKey: k)
            try p.encode(spl[w]?.fast, forKey: .fast)   // encode, not encodeIfPresent: null is meaningful
            try p.encode(spl[w]?.slow, forKey: .slow)
        }
        var r = c.nestedContainer(keyedBy: RtaK.self, forKey: .rta)
        try r.encode(resolution.rawValue, forKey: .resolution)
        try r.encode("Z", forKey: .weighting)
        if levelsAreDbfs { try r.encode("dBFS", forKey: .unit) }
        if let centers { try r.encode(centers, forKey: .centers) }
        try r.encode(levels, forKey: .levels)
        try c.encode(peakDbfs, forKey: .peakDbfs)
        var pk = c.nestedContainer(keyedBy: WK.self, forKey: .peaks)
        try pk.encode(peaks[.A], forKey: .A)
        try pk.encode(peaks[.C], forKey: .C)
        try pk.encode(peaks[.Z], forKey: .Z)
        try c.encode(clip, forKey: .clip)
    }

    public func json() -> Data {
        (try? JSONEncoder().encode(self)) ?? Data()
    }
}

extension HelloMessage {
    public func json() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
}
