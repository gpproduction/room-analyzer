import XCTest
@testable import AnalyzerEngine

/// Sine tones through the A and C filters, checked against IEC 61672-1:2013 Table 3
/// (nominal weightings) within class 1 tolerance, at the common sample rates.
final class WeightingTests: XCTestCase {
    /// (frequency, nominal dB, class 1 lower and upper tolerance)
    static let aTable: [(Double, Double, Double, Double)] = [
        (31.5, -39.4, 1.5, 1.5), (63, -26.2, 1.0, 1.0), (100, -19.1, 1.0, 1.0), (125, -16.1, 1.0, 1.0),
        (250, -8.6, 1.0, 1.0), (500, -3.2, 1.0, 1.0), (1000, 0.0, 0.7, 0.7), (2000, 1.2, 1.0, 1.0),
        (4000, 1.0, 1.0, 1.0), (8000, -1.1, 2.5, 1.5), (10000, -2.5, 3.0, 2.0), (12500, -4.3, 5.0, 2.0),
        (16000, -6.6, 16.0, 2.5),
    ]
    static let cTable: [(Double, Double, Double, Double)] = [
        (31.5, -3.0, 1.5, 1.5), (63, -0.8, 1.0, 1.0), (125, -0.2, 1.0, 1.0), (1000, 0.0, 0.7, 0.7),
        (4000, -0.8, 1.0, 1.0), (8000, -3.0, 2.5, 1.5), (10000, -4.4, 3.0, 2.0), (16000, -8.5, 16.0, 2.5),
    ]

    /// Runs a sine through a fresh filter and returns the gain in dB from the steady state.
    func sineGain(_ w: Weighting, _ f: Double, _ fs: Double) -> Double {
        var filter = WeightingFilter(w, sampleRate: fs)
        let settle = Int(fs * 1.0), measure = Int(fs * 1.0)
        var inSum = 0.0, outSum = 0.0
        for n in 0..<(settle + measure) {
            let x = sin(2 * Double.pi * f * Double(n) / fs)
            let y = filter.process(x)
            if n >= settle { inSum += x * x; outSum += y * y }
        }
        return 10 * log10(outSum / inSum)
    }

    func check(_ w: Weighting, _ table: [(Double, Double, Double, Double)], fs: Double) {
        for (f, nominal, lo, hi) in table {
            let g = sineGain(w, f, fs)
            XCTAssert(g >= nominal - lo && g <= nominal + hi,
                      "\(w) at \(f) Hz, \(Int(fs)) Hz: \(String(format: "%.2f", g)) dB, want \(nominal) −\(lo)/+\(hi)")
            // Well inside class 1 through 10 kHz: the filter should track the analogue curve closely.
            let tight = f <= 2000 ? 0.1 : f <= 10000 ? 0.45 : nil
            if let tight {
                XCTAssertEqual(g, WeightingFilter.analog(w, f), accuracy: tight, "\(w) at \(f) Hz vs the analogue curve")
            }
        }
    }

    func testAWeighting48k() { check(.A, Self.aTable, fs: 48000) }
    func testAWeighting44k() { check(.A, Self.aTable, fs: 44100) }
    func testAWeighting96k() { check(.A, Self.aTable, fs: 96000) }
    func testCWeighting48k() { check(.C, Self.cTable, fs: 48000) }
    func testCWeighting44k() { check(.C, Self.cTable, fs: 44100) }

    func testOneKilohertzIsExactlyZero() {
        for fs in [44100.0, 48000, 96000] {
            for w in [Weighting.A, .C] {
                XCTAssertEqual(20 * log10(WeightingFilter(w, sampleRate: fs).magnitude(at: 1000)), 0, accuracy: 1e-9)
            }
        }
    }

    func testAnalogueCurveMatchesTheStandard() {
        XCTAssertEqual(WeightingFilter.analog(.A, 1000), 0, accuracy: 0.01)
        XCTAssertEqual(WeightingFilter.analog(.A, 100), -19.1, accuracy: 0.05)
        XCTAssertEqual(WeightingFilter.analog(.A, 10000), -2.5, accuracy: 0.05)
        XCTAssertEqual(WeightingFilter.analog(.C, 31.5), -3.0, accuracy: 0.05)
        XCTAssertEqual(WeightingFilter.analog(.C, 1000), 0, accuracy: 0.01)
    }

    func testZIsFlat() {
        var z = WeightingFilter(.Z, sampleRate: 48000)
        XCTAssertEqual(z.process(0.37), 0.37)
        XCTAssertEqual(sineGain(.Z, 50, 48000), 0, accuracy: 0.01)
    }
}

final class SPLMeterTests: XCTestCase {
    func sine(_ f: Double, amp: Double, seconds: Double, fs: Double = 48000) -> [Float] {
        (0..<Int(seconds * fs)).map { Float(amp * sin(2 * Double.pi * f * Double($0) / fs)) }
    }

    func testFullScaleSineReadsZeroDbfs() {
        var m = SPLMeter(sampleRate: 48000)
        m.process(sine(1000, amp: 1, seconds: 8))
        let r = m.read()
        XCTAssertEqual(r.levels[.Z]!.slow!, 0, accuracy: 0.05)
        XCTAssertEqual(r.levels[.A]!.slow!, 0, accuracy: 0.05)
        XCTAssertEqual(r.levels[.C]!.fast!, 0, accuracy: 0.2)
        XCTAssertEqual(r.peakDbfs!, 0, accuracy: 0.01)
        XCTAssertTrue(r.clip)
    }

    func testLowTonePullsADownNotC() {
        var m = SPLMeter(sampleRate: 48000)
        m.process(sine(63, amp: 0.1, seconds: 8))
        let r = m.read()
        XCTAssertEqual(r.levels[.Z]!.slow!, -20, accuracy: 0.1)
        XCTAssertEqual(r.levels[.A]!.slow!, -20 - 26.2, accuracy: 0.3)
        XCTAssertEqual(r.levels[.C]!.slow!, -20 - 0.8, accuracy: 0.3)
        XCTAssertFalse(r.clip)
    }

    func testFastAndSlowTimeConstants() {
        // After a step on, the exponential average reaches 1 − e^(−t/τ) of the final mean square.
        let fs = 48000.0
        var fast = TimeWeighting(tau: TimeWeighting.fastTau, sampleRate: fs)
        var slow = TimeWeighting(tau: TimeWeighting.slowTau, sampleRate: fs)
        for _ in 0..<Int(fs * 0.125) { fast.add(1) }
        for _ in 0..<Int(fs * 1.0) { slow.add(1) }
        XCTAssertEqual(fast.meanSquare, 1 - exp(-1), accuracy: 1e-3)
        XCTAssertEqual(slow.meanSquare, 1 - exp(-1), accuracy: 1e-3)
    }

    func testSilenceIsNil() {
        var m = SPLMeter(sampleRate: 48000)
        m.process([Float](repeating: 0, count: 48000))
        let r = m.read()
        XCTAssertNil(r.levels[.A]!.slow)
        XCTAssertNil(r.peakDbfs)
        XCTAssertFalse(r.clip)
    }

    func testClipThreshold() {
        XCTAssertTrue(SPLReading(levels: [:], peakDbfs: -0.5).clip)
        XCTAssertFalse(SPLReading(levels: [:], peakDbfs: -0.6).clip)
    }

    func testPeaksFollowTheWeighting() {
        var m = SPLMeter(sampleRate: 48000)
        m.process(sine(63, amp: 0.1, seconds: 2))
        _ = m.read()                                  // drop the filters' start-up
        m.process(sine(63, amp: 0.1, seconds: 1))     // 63 whole cycles: carries straight on
        let low = m.read()
        XCTAssertEqual(low.peaks[.Z]!, -20, accuracy: 0.05)
        XCTAssertEqual(low.peaks[.C]!, -20.8, accuracy: 0.3)
        XCTAssertEqual(low.peaks[.A]!, -46.2, accuracy: 0.3, "a low thump barely moves the A peak")

        var k = SPLMeter(sampleRate: 48000)
        k.process(sine(1000, amp: 0.1, seconds: 2))
        _ = k.read()
        k.process(sine(1000, amp: 0.1, seconds: 1))
        let mid = k.read()
        for w in Weighting.allCases { XCTAssertEqual(mid.peaks[w]!, -20, accuracy: 0.05) }
        XCTAssertNil(k.read().peaks[.A], "read() resets the peaks")
    }

    func testPeakResetsOnRead() {
        var m = SPLMeter(sampleRate: 48000)
        m.process([0.5, -0.9, 0.2])
        XCTAssertEqual(m.read().peakDbfs!, 20 * log10(0.9), accuracy: 1e-6)
        m.process([0.1])
        XCTAssertEqual(m.read().peakDbfs!, -20, accuracy: 1e-4)
    }
}
