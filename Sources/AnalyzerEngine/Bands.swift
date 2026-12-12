import Foundation

/// How finely the RTA splits the spectrum.
public enum BandResolution: String, Codable, CaseIterable, Sendable {
    case third = "1/3"
    case sixth = "1/6"

    /// Bands per octave (b in IEC 61260).
    public var perOctave: Int { self == .third ? 3 : 6 }
}

/// One fractional-octave band (IEC 61260-1, base-10).
public struct Band: Sendable, Equatable {
    /// The nominal centre, for labels and the protocol: 31.5, 1000, 12500…
    public let nominal: Double
    /// The exact mid-band frequency.
    public let center: Double
    public let lower: Double
    public let upper: Double
}

public enum Bands {
    /// The octave ratio G = 10^(3/10) of IEC 61260-1 (base 10).
    public static let G = pow(10, 0.3)

    /// The standard ⅓-octave nominal centres from 25 Hz to 20 kHz.
    public static let thirdOctaveNominal: [Double] = [25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
                                                      1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000]

    /// The exact mid-band frequency of band x for b bands per octave (IEC 61260-1 eq. 2 and 3).
    public static func midband(_ x: Int, perOctave b: Int) -> Double {
        b % 2 == 1 ? 1000 * pow(G, Double(x) / Double(b)) : 1000 * pow(G, Double(2 * x + 1) / Double(2 * b))
    }

    /// The band edges: fm × G^(∓1/2b).
    public static func edges(center fm: Double, perOctave b: Int) -> (lower: Double, upper: Double) {
        let k = pow(G, 1 / Double(2 * b))
        return (fm / k, fm * k)
    }

    /// The bands covering 25 Hz to 20 kHz.
    public static func bands(_ resolution: BandResolution) -> [Band] {
        let b = resolution.perOctave
        switch resolution {
        case .third:
            // x = −16 (25 Hz) … 13 (20 kHz)
            return (-16...13).enumerated().map { i, x in
                let fm = midband(x, perOctave: b), e = edges(center: fm, perOctave: b)
                return Band(nominal: thirdOctaveNominal[i], center: fm, lower: e.lower, upper: e.upper)
            }
        case .sixth:
            // Every ⅙-octave band that overlaps the ⅓-octave range (22.4 Hz – 22.4 kHz).
            let lo = edges(center: midband(-16, perOctave: 3), perOctave: 3).lower
            let hi = edges(center: midband(13, perOctave: 3), perOctave: 3).upper
            return (-40...40).compactMap { x in
                let fm = midband(x, perOctave: b), e = edges(center: fm, perOctave: b)
                guard e.upper > lo * 1.0001, e.lower < hi / 1.0001 else { return nil }
                return Band(nominal: roundSignificant(fm, 3), center: fm, lower: e.lower, upper: e.upper)
            }
        }
    }

    /// 1059.25 → 1060, 23.71 → 23.7.
    public static func roundSignificant(_ v: Double, _ digits: Int) -> Double {
        guard v > 0 else { return v }
        let scale = pow(10, Double(digits) - ceil(log10(v)))
        return (v * scale).rounded() / scale
    }
}
