import XCTest
@testable import AnalyzerEngine

final class BandTests: XCTestCase {
    func testThirdOctaveCentresAndEdges() {
        let b = Bands.bands(.third)
        XCTAssertEqual(b.count, 30)
        XCTAssertEqual(b.map(\.nominal), Bands.thirdOctaveNominal)
        let k = b.first { $0.nominal == 1000 }!
        XCTAssertEqual(k.center, 1000, accuracy: 1e-9)
        XCTAssertEqual(k.lower, 891.25, accuracy: 0.01)   // 1000 / 10^(1/20)
        XCTAssertEqual(k.upper, 1122.02, accuracy: 0.01)  // 1000 × 10^(1/20)
        XCTAssertEqual(b[0].center, 25.119, accuracy: 0.001)
        XCTAssertEqual(b.last!.center, 19952.6, accuracy: 0.1)
        // Bands touch: each upper edge is the next lower edge.
        for i in 1..<b.count { XCTAssertEqual(b[i].lower, b[i - 1].upper, accuracy: 1e-6 * b[i].lower) }
        // Every nominal is within 2% of its exact centre.
        for x in b { XCTAssertEqual(x.nominal / x.center, 1, accuracy: 0.02, "\(x.nominal)") }
    }

    func testSixthOctave() {
        let b = Bands.bands(.sixth)
        XCTAssertEqual(b.count, 60)
        // Even b: mid-bands sit between the third-octave centres, with 1000 Hz on an edge.
        XCTAssertTrue(b.contains { abs($0.lower - 1000) < 1e-9 })
        for i in 1..<b.count { XCTAssertEqual(b[i].upper / b[i].lower, pow(10, 0.05), accuracy: 1e-9) }
        XCTAssertEqual(Bands.roundSignificant(1059.25, 3), 1060)
        XCTAssertEqual(Bands.roundSignificant(23.71, 3), 23.7)
        // Rising nominal centres, as Backstage requires.
        for i in 1..<b.count { XCTAssertGreaterThan(b[i].nominal, b[i - 1].nominal) }
    }

    func testNarrowLowBandsAreSkipped() {
        let s8k = Spectrum(sampleRate: 48000, size: 8192)   // 5.9 Hz bins
        XCTAssertLessThan(s8k.binCounts[0], 2)
        XCTAssertNil(s8k.bandPowers()[0])
        let s32k = Spectrum(sampleRate: 48000, size: 32768)  // 1.5 Hz bins
        XCTAssertGreaterThanOrEqual(s32k.binCounts[0], 2)
    }
}

final class SpectrumTests: XCTestCase {
    /// A repeatable noise source.
    struct Rand {
        var s: UInt64 = 0x9E3779B97F4A7C15
        mutating func next() -> Double {
            s ^= s << 13; s ^= s >> 7; s ^= s << 17
            return Double(s >> 11) / Double(1 << 53) * 2 - 1
        }
    }

    func white(_ n: Int, amp: Double) -> [Float] {
        var r = Rand()
        return (0..<n).map { _ in Float(r.next() * amp) }
    }

    /// Pink noise by Paul Kellett's filter on white noise.
    func pink(_ n: Int) -> [Float] {
        var r = Rand()
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, b3 = 0.0, b4 = 0.0, b5 = 0.0, b6 = 0.0
        return (0..<n).map { _ in
            let w = r.next()
            b0 = 0.99886 * b0 + w * 0.0555179; b1 = 0.99332 * b1 + w * 0.0750759
            b2 = 0.96900 * b2 + w * 0.1538520; b3 = 0.86650 * b3 + w * 0.3104856
            b4 = 0.55000 * b4 + w * 0.5329522; b5 = -0.7616 * b5 - w * 0.0168980
            let p = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362
            b6 = w * 0.115926
            return Float(p * 0.05)
        }
    }

    func testSineLandsInItsBandAtTheRightLevel() {
        let fs = 48000.0
        let s = Spectrum(sampleRate: fs, size: 16384, averaging: .fast)
        let x = (0..<Int(fs * 3)).map { Float(0.5 * sin(2 * Double.pi * 1000 * Double($0) / fs)) }
        s.push(x)
        let db = s.bandDbfs()
        let i = s.bands.firstIndex { $0.nominal == 1000 }!
        XCTAssertEqual(db[i]!, 20 * log10(0.5), accuracy: 0.1)  // −6.02 dBFS
        // Neighbouring bands are far below.
        XCTAssertLessThan(db[i - 2] ?? -200, db[i]! - 40)
        XCTAssertLessThan(db[i + 2] ?? -200, db[i]! - 40)
    }

    func testBandsSumToTheBroadbandLevel() {
        let fs = 48000.0
        let s = Spectrum(sampleRate: fs, size: 16384, averaging: .slow)
        let x = white(Int(fs * 6), amp: 0.3)
        s.push(x)
        let ms = x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)
        let total = s.power(from: 1, to: fs / 2)
        XCTAssertEqual(10 * log10(total / ms), 0, accuracy: 0.3)
    }

    func testWhiteNoiseRisesThreeDbPerOctave() {
        let fs = 48000.0
        let s = Spectrum(sampleRate: fs, size: 16384, averaging: .slow)
        s.push(white(Int(fs * 10), amp: 0.3))
        let b = s.bands, db = s.bandDbfs()
        func at(_ f: Double) -> Double { db[b.firstIndex { $0.nominal == f }!]! }
        // Band power ∝ bandwidth ∝ centre: +3 dB per octave, +10 dB per decade.
        XCTAssertEqual(at(2000) - at(1000), 3.01, accuracy: 0.6)
        XCTAssertEqual(at(10000) - at(1000), 10, accuracy: 0.6)
        XCTAssertEqual(at(1000) - at(100), 10, accuracy: 1.0)
    }

    func testPinkNoiseIsFlat() {
        let fs = 48000.0
        let s = Spectrum(sampleRate: fs, size: 16384, averaging: .slow)
        s.push(pink(Int(fs * 12)))
        let db = s.bandDbfs()
        let ref = db[s.bands.firstIndex { $0.nominal == 1000 }!]!
        for (band, v) in zip(s.bands, db) where band.nominal >= 50 && band.nominal <= 16000 {
            XCTAssertEqual(v!, ref, accuracy: 1.5, "pink at \(band.nominal) Hz")
        }
    }

    func testMicCorrectionIsSubtracted() {
        let fs = 48000.0
        // A mic that reads 3 dB hot everywhere.
        let corr = MicCorrection(name: "hot.txt", points: [(10, 3), (30000, 3)])
        let plain = Spectrum(sampleRate: fs, size: 8192, averaging: .fast)
        let fixed = Spectrum(sampleRate: fs, size: 8192, averaging: .fast, correction: corr)
        let x = white(Int(fs * 2), amp: 0.2)
        plain.push(x); fixed.push(x)
        let i = plain.bands.firstIndex { $0.nominal == 1000 }!
        XCTAssertEqual(plain.bandDbfs()[i]! - fixed.bandDbfs()[i]!, 3, accuracy: 1e-6)
    }
}
