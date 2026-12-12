import Foundation
import Accelerate

/// How quickly the RTA follows the sound.
public enum Averaging: String, Codable, CaseIterable, Sendable {
    case fast, medium, slow
    /// The exponential power-average time constant, in seconds.
    public var tau: Double { switch self { case .fast: 0.3; case .medium: 1; case .slow: 3 } }
}

/// The real-time analyser: Hann-windowed FFT with 50% overlap, exponential power
/// averaging, the mic correction applied per bin, then summed into fractional-octave bands.
/// Not thread-safe: call it from one queue (never the audio thread).
public final class Spectrum {
    public static let sizes = [8192, 16384, 32768]

    public let sampleRate: Double
    public let size: Int
    public let averaging: Averaging
    public let resolution: BandResolution
    public let bands: [Band]
    public let correctionName: String?
    /// Bins per band. Bands with fewer than 2 bins are reported as nil: too coarse to mean anything.
    public let binCounts: [Int]

    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private let hop: Int
    private var input: [Float]          // the last `size` samples, oldest first
    private var filled = 0              // samples in `input` since the last FFT
    private var total = 0               // samples ever pushed, until the window is first full
    private var windowed: [Float]
    private var real: [Float], imag: [Float]
    /// Per-bin scale: one-sided power normalisation × mic correction.
    private let binScale: [Double]
    /// The averaged one-sided power per bin, in mean-square units (sum over bins ≈ signal mean square).
    public private(set) var power: [Double]
    private let alpha: Double
    private var frames = 0
    private let ranges: [Range<Int>]

    public init(sampleRate: Double, size: Int = 16384, averaging: Averaging = .medium,
                resolution: BandResolution = .third, correction: MicCorrection? = nil) {
        let n = Spectrum.sizes.contains(size) ? size : 16384
        self.sampleRate = sampleRate
        self.size = n
        self.averaging = averaging
        self.resolution = resolution
        self.correctionName = correction?.name
        bands = Bands.bands(resolution)
        log2n = vDSP_Length(log2(Double(n)).rounded())
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        hop = n / 2
        input = [Float](repeating: 0, count: n)
        windowed = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        power = [Double](repeating: 0, count: n / 2)
        alpha = 1 - exp(-(Double(n / 2) / sampleRate) / averaging.tau)

        // Parseval: Σ|X[k]|² = N·Σ(x·w)², and Σ(x·w)² ≈ Σw² · mean square. One-sided doubles
        // bins 1…N/2−1. vDSP's real FFT returns 2·X[k], hence the extra ÷4.
        let sumW2 = window.reduce(0.0) { $0 + Double($1) * Double($1) }
        let base = 2 / (Double(n) * sumW2) / 4
        let df = sampleRate / Double(n)
        binScale = (0..<n / 2).map { k in
            guard k > 0 else { return 0 }   // drop DC
            let corr = correction.map { pow(10, -$0.db(at: Double(k) * df) / 10) } ?? 1
            return base * corr
        }
        ranges = bands.map { b in
            // Bins whose centre frequency is in [lower, upper).
            let lo = Int((b.lower / df).rounded(.up)), hi = Int((b.upper / df).rounded(.up))
            let l = max(1, min(lo, n / 2)), h = max(l, min(hi, n / 2))
            return l..<h
        }
        binCounts = ranges.map(\.count)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// The width of one FFT bin, in Hz.
    public var binWidth: Double { sampleRate / Double(size) }

    /// Feed samples; runs an FFT every half window.
    public func push(_ samples: UnsafeBufferPointer<Float>) {
        var i = 0
        while i < samples.count {
            let take = min(hop - filled, samples.count - i)
            // Slide: keep the newest samples at the end of `input`.
            input.withUnsafeMutableBufferPointer { buf in
                let p = buf.baseAddress!
                memmove(p, p + take, (size - take) * MemoryLayout<Float>.size)
                memcpy(p + size - take, samples.baseAddress! + i, take * MemoryLayout<Float>.size)
            }
            filled += take
            i += take
            if total < size { total += take }
            if filled == hop {
                filled = 0
                // Wait for a full window: a half-empty first one would read 3 dB low.
                if total >= size { transform() }
            }
        }
    }

    public func push(_ samples: [Float]) { samples.withUnsafeBufferPointer { push($0) } }

    private func transform() {
        vDSP.multiply(input, window, result: &windowed)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { w in
                    w.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
            }
        }
        // The first frame fills the average directly so the display doesn't creep up from nothing.
        let a = frames == 0 ? 1 : alpha
        frames += 1
        for k in 1..<size / 2 {
            let r = Double(real[k]), im = Double(imag[k])
            let p = (r * r + im * im) * binScale[k]
            power[k] += a * (p - power[k])
        }
    }

    /// Whether at least one FFT has run.
    public var hasData: Bool { frames > 0 }

    /// Each band's averaged mean square (linear), nil where the band has fewer than 2 bins.
    public func bandPowers() -> [Double?] {
        ranges.map { r in
            guard r.count >= 2 else { return nil }
            var s = 0.0
            for k in r { s += power[k] }
            return s
        }
    }

    /// Each band in dBFS (full-scale sine = 0), nil for silence or a too-narrow band.
    public func bandDbfs() -> [Double?] {
        bandPowers().map { $0.flatMap { Level.dbfs(meanSquare: $0) } }
    }

    /// The averaged power between two frequencies (linear mean square).
    public func power(from lo: Double, to hi: Double) -> Double {
        let df = binWidth
        let a = max(1, Int((lo / df).rounded(.up))), b = min(size / 2, Int((hi / df).rounded(.up)))
        guard b > a else { return 0 }
        return power[a..<b].reduce(0, +)
    }
}
