import Foundation

/// A measurement mic's correction file: the common two-column "frequency dB" text that mic
/// makers and calibration labs supply (a third column, usually phase, is ignored). Header
/// lines such as `"Sens Factor =-1.2dB"` or `* Serial 12345` are skipped.
///
/// The dB values are how far the mic reads above true at that frequency, so they are
/// subtracted from the measurement.
public struct MicCorrection: Sendable, Equatable {
    public let name: String
    /// (Hz, dB), rising in frequency, at least two points.
    public let points: [(f: Double, db: Double)]

    public static func == (a: Self, b: Self) -> Bool {
        a.name == b.name && a.points.count == b.points.count && zip(a.points, b.points).allSatisfy { $0.f == $1.f && $0.db == $1.db }
    }

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case tooFewPoints(Int)
        public var description: String {
            switch self {
            case .tooFewPoints(let n): return "Found \(n) usable line\(n == 1 ? "" : "s") of \"frequency dB\"; a correction file needs at least 2."
            }
        }
    }

    public init(name: String, points: [(f: Double, db: Double)]) {
        self.name = name
        self.points = points
    }

    /// Reads the file's text. Lines that don't start with two numbers are skipped.
    public static func parse(_ text: String, name: String) throws -> MicCorrection {
        var pts: [Double: Double] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let first = line.first, first != "\"", first != "*", first != "#", first != ";" else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == ";" })
            guard parts.count >= 2, let f = Double(parts[0]), let db = Double(parts[1]),
                  f.isFinite, db.isFinite, f > 0, abs(db) < 60 else { continue }
            pts[f] = db
        }
        guard pts.count >= 2 else { throw ParseError.tooFewPoints(pts.count) }
        return MicCorrection(name: name, points: pts.sorted { $0.key < $1.key }.map { (f: $0.key, db: $0.value) })
    }

    /// The correction at a frequency, interpolated on a log-frequency axis. Outside the
    /// file's range it holds the nearest end value.
    public func db(at f: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if f <= first.f { return first.db }
        if f >= last.f { return last.db }
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if points[mid].f <= f { lo = mid } else { hi = mid }
        }
        let a = points[lo], b = points[hi]
        let t = log(f / a.f) / log(b.f / a.f)
        return a.db + t * (b.db - a.db)
    }
}
