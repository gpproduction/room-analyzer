import Foundation

/// Frequency weightings from IEC 61672-1. Z is flat (no filter).
public enum Weighting: String, Codable, CaseIterable, Sendable {
    case A, C, Z
}

/// One second-order IIR section, transposed direct form II, in Double so the low poles
/// (20.6 Hz at 48 kHz sits very close to z = 1) stay accurate.
public struct Biquad: Sendable, Equatable {
    public var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
    var z1 = 0.0, z2 = 0.0

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
    }

    /// A section with two real zeros and two real poles: (1 − z₁q)(1 − z₂q) / (1 − p₁q)(1 − p₂q), q = z⁻¹.
    init(zeros: (Double, Double), poles: (Double, Double)) {
        self.init(b0: 1, b1: -(zeros.0 + zeros.1), b2: zeros.0 * zeros.1,
                  a1: -(poles.0 + poles.1), a2: poles.0 * poles.1)
    }

    @inline(__always)
    public mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    public mutating func reset() { z1 = 0; z2 = 0 }

    /// |H| at a normalised angular frequency ω = 2πf/fs.
    public func magnitude(_ w: Double) -> Double {
        // e^{-jω} and e^{-2jω}
        let c1 = cos(w), s1 = -sin(w), c2 = cos(2 * w), s2 = -sin(2 * w)
        let nr = b0 + b1 * c1 + b2 * c2, ni = b1 * s1 + b2 * s2
        let dr = 1 + a1 * c1 + a2 * c2, di = a1 * s1 + a2 * s2
        return sqrt((nr * nr + ni * ni) / (dr * dr + di * di))
    }
}

/// An A- or C-weighting filter at a given sample rate, built from the IEC 61672-1 analogue
/// poles by the bilinear transform. The low poles are pre-warped to land at their own
/// frequencies; the 12.2 kHz pole is pre-warped at 10 kHz, which keeps the response within
/// 0.4 dB of the analogue curve up to 10 kHz at 44.1 and 48 kHz, and inside class 1
/// tolerance up to 16 kHz. The result is normalised to exactly 0 dB at 1 kHz.
public struct WeightingFilter: Sendable {
    public let weighting: Weighting
    public let sampleRate: Double
    public private(set) var sections: [Biquad]

    /// The analogue pole frequencies of IEC 61672-1 (Annex E), in Hz.
    public static let f1 = 20.598997, f2 = 107.65265, f3 = 737.86223, f4 = 12194.217

    public init(_ weighting: Weighting, sampleRate: Double) {
        self.weighting = weighting
        self.sampleRate = sampleRate
        // A real s-plane pole at −2πf maps to z = (1 − t) / (1 + t), t = (πf/fs)·k, where
        // k = tan(πr/fs) / (πr/fs) pre-warps the transform to be exact at frequency r.
        // Zeros at s = 0 map to z = 1; the bilinear transform puts the extra zeros at z = −1.
        func pole(_ f: Double, warpAt r: Double) -> Double {
            let k = tan(Double.pi * r / sampleRate) / (Double.pi * r / sampleRate)
            let t = Double.pi * f / sampleRate * k
            return (1 - t) / (1 + t)
        }
        let p1 = pole(Self.f1, warpAt: Self.f1), p2 = pole(Self.f2, warpAt: Self.f2), p3 = pole(Self.f3, warpAt: Self.f3)
        let p4 = pole(Self.f4, warpAt: min(10000, sampleRate * 0.4))
        switch weighting {
        case .Z:
            sections = []
        case .A:
            // s⁴ / (s+ω₁)² (s+ω₂) (s+ω₃) (s+ω₄)²
            sections = [Biquad(zeros: (1, 1), poles: (p1, p1)),
                        Biquad(zeros: (1, 1), poles: (p2, p3)),
                        Biquad(zeros: (-1, -1), poles: (p4, p4))]
        case .C:
            // s² / (s+ω₁)² (s+ω₄)²
            sections = [Biquad(zeros: (1, 1), poles: (p1, p1)),
                        Biquad(zeros: (-1, -1), poles: (p4, p4))]
        }
        guard !sections.isEmpty else { return }
        let g = 1 / magnitude(at: 1000)
        sections[0].b0 *= g; sections[0].b1 *= g; sections[0].b2 *= g
    }

    @inline(__always)
    public mutating func process(_ x: Double) -> Double {
        var y = x
        for i in sections.indices { y = sections[i].process(y) }
        return y
    }

    public mutating func reset() { for i in sections.indices { sections[i].reset() } }

    /// The filter's gain at a frequency (linear).
    public func magnitude(at f: Double) -> Double {
        let w = 2 * Double.pi * f / sampleRate
        return sections.reduce(1) { $0 * $1.magnitude(w) }
    }

    /// The exact analogue weighting from IEC 61672-1, in dB (for comparison and tests).
    public static func analog(_ weighting: Weighting, _ f: Double) -> Double {
        let f2sq = f * f
        let k1 = f4 * f4 * f2sq / ((f2sq + f1 * f1) * (f2sq + f4 * f4))
        switch weighting {
        case .Z: return 0
        case .C: return 20 * log10(k1) + 0.0619
        case .A: return 20 * log10(k1 * f2sq / (sqrt(f2sq + f2 * f2) * sqrt(f2sq + f3 * f3))) + 2.0
        }
    }
}
