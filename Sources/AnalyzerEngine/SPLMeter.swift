import Foundation

/// dB helpers. Levels are referenced so a full-scale sine reads 0 dBFS (AES17).
public enum Level {
    /// Mean square of a full-scale sine.
    public static let fullScaleSineMS = 0.5
    /// Below this the input is treated as silence (about −150 dBFS).
    public static let silenceMS = 1e-15

    /// Mean square → dBFS, or nil for silence.
    public static func dbfs(meanSquare ms: Double) -> Double? {
        guard ms.isFinite, ms > silenceMS else { return nil }
        return 10 * log10(ms / fullScaleSineMS)
    }

    /// Sample peak (linear) → dBFS of the peak, where ±1.0 is 0 dBFS.
    public static func peakDbfs(_ peak: Double) -> Double? {
        guard peak.isFinite, peak > 1e-9 else { return nil }
        return 20 * log10(peak)
    }

    /// The sample peak at or above which a clip is flagged.
    public static let clipDbfs = -0.5
}

/// Exponential time weighting on the squared signal (IEC 61672-1): Fast τ = 0.125 s, Slow τ = 1 s.
public struct TimeWeighting: Sendable {
    public static let fastTau = 0.125, slowTau = 1.0

    public private(set) var meanSquare = 0.0
    let alpha: Double

    public init(tau: Double, sampleRate: Double) {
        alpha = 1 - exp(-1 / (tau * sampleRate))
    }

    @inline(__always)
    public mutating func add(_ square: Double) { meanSquare += alpha * (square - meanSquare) }
}

/// A-, C- and Z-weighted Fast and Slow levels and the sample peak, in dBFS.
public struct SPLReading: Sendable, Equatable {
    public struct Pair: Sendable, Equatable {
        public var fast: Double?
        public var slow: Double?
        public init(fast: Double?, slow: Double?) { self.fast = fast; self.slow = slow }
    }
    public var levels: [Weighting: Pair]
    /// The raw sample peak: what the clip light goes by.
    public var peakDbfs: Double?
    /// The peak of each weighted signal (LApeak, LCpeak, LZpeak), in dBFS.
    public var peaks: [Weighting: Double]
    public var clip: Bool { (peakDbfs ?? -.infinity) >= Level.clipDbfs }

    public init(levels: [Weighting: Pair], peakDbfs: Double?, peaks: [Weighting: Double] = [:]) {
        self.levels = levels
        self.peaks = peaks
        self.peakDbfs = peakDbfs
    }
}

/// The sound level meter: weighting filters, then Fast and Slow time weighting, per sample.
/// Not thread-safe: call it from one queue (never the audio thread).
public struct SPLMeter: Sendable {
    public let sampleRate: Double
    var filterA: WeightingFilter, filterC: WeightingFilter
    var fast: [TimeWeighting], slow: [TimeWeighting]   // indexed A, C, Z
    var peak = 0.0, peakA = 0.0, peakC = 0.0
    // Energy sums for a calibration capture (Z, unweighted).
    var captureSum = 0.0, captureCount = 0, capturePeak = 0.0
    public private(set) var capturing = false

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        filterA = WeightingFilter(.A, sampleRate: sampleRate)
        filterC = WeightingFilter(.C, sampleRate: sampleRate)
        fast = Array(repeating: TimeWeighting(tau: TimeWeighting.fastTau, sampleRate: sampleRate), count: 3)
        slow = Array(repeating: TimeWeighting(tau: TimeWeighting.slowTau, sampleRate: sampleRate), count: 3)
    }

    public mutating func process(_ samples: UnsafeBufferPointer<Float>) {
        for s in samples {
            let x = Double(s)
            let ax = abs(x)
            if ax > peak { peak = ax }
            let a = filterA.process(x), c = filterC.process(x)
            peakA = max(peakA, abs(a)); peakC = max(peakC, abs(c))
            let aa = a * a, cc = c * c, zz = x * x
            fast[0].add(aa); slow[0].add(aa)
            fast[1].add(cc); slow[1].add(cc)
            fast[2].add(zz); slow[2].add(zz)
            if capturing {
                captureSum += zz
                captureCount += 1
                if ax > capturePeak { capturePeak = ax }
            }
        }
    }

    public mutating func process(_ samples: [Float]) {
        samples.withUnsafeBufferPointer { process($0) }
    }

    /// The current levels, and the sample peak since the last read (which this resets).
    public mutating func read() -> SPLReading {
        var levels: [Weighting: SPLReading.Pair] = [:]
        for (i, w) in [Weighting.A, .C, .Z].enumerated() {
            levels[w] = .init(fast: Level.dbfs(meanSquare: fast[i].meanSquare), slow: Level.dbfs(meanSquare: slow[i].meanSquare))
        }
        var peaks: [Weighting: Double] = [:]
        peaks[.A] = Level.peakDbfs(peakA); peaks[.C] = Level.peakDbfs(peakC); peaks[.Z] = Level.peakDbfs(peak)
        let r = SPLReading(levels: levels, peakDbfs: Level.peakDbfs(peak), peaks: peaks)
        peak = 0; peakA = 0; peakC = 0
        return r
    }

    /// Start averaging the unweighted level for calibration.
    public mutating func beginCapture() {
        captureSum = 0; captureCount = 0; capturePeak = 0; capturing = true
    }

    /// Stop, and return the Z-weighted energy-average level (dBFS) and peak (dBFS).
    public mutating func endCapture() -> (dbfs: Double?, peakDbfs: Double?, seconds: Double) {
        capturing = false
        let ms = captureCount > 0 ? captureSum / Double(captureCount) : 0
        return (Level.dbfs(meanSquare: ms), Level.peakDbfs(capturePeak), Double(captureCount) / sampleRate)
    }
}
