import XCTest
@testable import AnalyzerEngine

final class CalibrationTests: XCTestCase {
    func testOffsetMaths() {
        XCTAssertEqual(CalibrationMath.offset(targetDb: 94, measuredDbfs: -33.4), 127.4, accuracy: 1e-9)
        XCTAssertEqual(CalibrationMath.offset(targetDb: 114, measuredDbfs: -13.4), 127.4, accuracy: 1e-9)
    }

    func testCalibratingWithA94dBToneThenReading() {
        let fs = 48000.0
        let core = AnalyzerCore(sampleRate: fs)
        let amp = 0.03  // −27.4 dBFS sine
        let tone = (0..<Int(fs * 4)).map { Float(amp * sin(2 * Double.pi * 1000 * Double($0) / fs)) }
        core.process(Array(tone[0..<Int(fs)]))         // settle
        core.beginCalibration()
        core.process(Array(tone[Int(fs)...]))         // 3 s
        let r = core.finishCalibration(targetDb: 94)
        XCTAssertEqual(r.problems, [])
        XCTAssertEqual(r.measuredDbfs!, 20 * log10(amp), accuracy: 0.02)
        XCTAssertGreaterThan(r.shareAt1k, 0.99)
        let offset = try! XCTUnwrap(r.offsetDb)
        XCTAssertEqual(offset, 94 - 20 * log10(amp), accuracy: 0.02)

        // The same tone now reads 94 dB SPL, and its band reads 94 too.
        let snap = core.snapshot()
        let f = FrameMessage.make(reading: snap.reading, bandsDbfs: snap.bandsDbfs, bands: snap.bands,
                                  resolution: .third, offsetDb: offset, includeCenters: true)
        XCTAssertEqual(f.spl[.Z]!.slow!, 94, accuracy: 0.11)
        XCTAssertEqual(f.spl[.A]!.slow!, 94, accuracy: 0.11)
        XCTAssertEqual(f.levels[snap.bands.firstIndex { $0.nominal == 1000 }!]!, 94, accuracy: 0.2)
    }

    func testChecks() {
        XCTAssertEqual(CalibrationMath.check(measuredDbfs: nil, peakDbfs: nil, shareAt1k: 0, seconds: 3), [.noSignal])
        XCTAssertEqual(CalibrationMath.check(measuredDbfs: -30, peakDbfs: -27, shareAt1k: 0.95, seconds: 3), [])
        XCTAssertEqual(CalibrationMath.check(measuredDbfs: -3, peakDbfs: -0.1, shareAt1k: 0.95, seconds: 3), [.clipping])
        XCTAssertEqual(CalibrationMath.check(measuredDbfs: -30, peakDbfs: -27, shareAt1k: 0.4, seconds: 3), [.notAt1k(share: 0.4)])
        XCTAssertEqual(CalibrationMath.check(measuredDbfs: -80, peakDbfs: -77, shareAt1k: 0.9, seconds: 3), [.tooQuiet(-80)])
        XCTAssertTrue(CalibrationMath.Problem.clipping.blocking)
        XCTAssertFalse(CalibrationMath.Problem.notAt1k(share: 0.5).blocking)
    }

    func testNoiseInsteadOfACalibratorWarns() {
        let fs = 48000.0
        let core = AnalyzerCore(sampleRate: fs)
        var r = SpectrumTests.Rand()
        let noise = (0..<Int(fs * 4)).map { _ in Float(r.next() * 0.1) }
        core.process(Array(noise[0..<Int(fs)]))
        core.beginCalibration()
        core.process(Array(noise[Int(fs)...]))
        let res = core.finishCalibration(targetDb: 94)
        XCTAssertTrue(res.problems.contains { if case .notAt1k = $0 { return true } else { return false } })
        XCTAssertNotNil(res.offsetDb, "a warning, not a block: the person decides")
    }

    func testMatchesInput() {
        let c = Calibration(offsetDb: 127, at: Date(), targetDb: 94, measuredDbfs: -33, deviceUID: "uid-1",
                            deviceName: "Scarlett", channel: 1)
        XCTAssertTrue(c.matches(deviceUID: "uid-1", channel: 1))
        XCTAssertFalse(c.matches(deviceUID: "uid-1", channel: 2))
        XCTAssertFalse(c.matches(deviceUID: "uid-2", channel: 1))
        XCTAssertFalse(c.matches(deviceUID: nil, channel: 1))
    }

    func testAge() {
        let now = Date()
        XCTAssertEqual(CalibrationMath.age(now, now: now), "today")
        XCTAssertEqual(CalibrationMath.age(now.addingTimeInterval(-86400), now: now), "yesterday")
        XCTAssertEqual(CalibrationMath.age(now.addingTimeInterval(-3 * 86400), now: now), "3 days ago")
    }
}

final class MicCorrectionTests: XCTestCase {
    let sample = """
    "Sens Factor =-1.23dB, SERNO: 12345"
    * Dayton EMM-6 calibration
    Freq(Hz)  dB
    20\t-1.5
    100  0.0  12.3
    1000,0.2
    garbage line
    5000 oops
    10000 2.0
    -5 3
    nan 1

    """

    func testParsesAndSkipsHeadersAndBadLines() throws {
        let c = try MicCorrection.parse(sample, name: "EMM6-12345.txt")
        XCTAssertEqual(c.name, "EMM6-12345.txt")
        XCTAssertEqual(c.points.map(\.f), [20, 100, 1000, 10000])
        XCTAssertEqual(c.points.map(\.db), [-1.5, 0, 0.2, 2.0])
    }

    func testWindowsLineEndingsAndUnsortedInput() throws {
        let c = try MicCorrection.parse("1000 1\r\n100 -1\r\n", name: "x")
        XCTAssertEqual(c.points.map(\.f), [100, 1000])
    }

    func testTooFewPoints() {
        XCTAssertThrowsError(try MicCorrection.parse("\"header\"\n1000 0.5\n", name: "x")) {
            XCTAssertEqual($0 as? MicCorrection.ParseError, .tooFewPoints(1))
        }
        XCTAssertThrowsError(try MicCorrection.parse("", name: "x"))
    }

    func testLogInterpolationAndClamping() throws {
        let c = try MicCorrection.parse("100 0\n10000 4\n", name: "x")
        XCTAssertEqual(c.db(at: 1000), 2, accuracy: 1e-9)   // halfway in log f
        XCTAssertEqual(c.db(at: 316.227766), 1, accuracy: 1e-6)
        XCTAssertEqual(c.db(at: 20), 0)
        XCTAssertEqual(c.db(at: 20000), 4)
    }
}

final class InputWatchTests: XCTestCase {
    let f48 = InputWatch.Format(sampleRate: 48000, channels: 2)

    func testANoticeWhileRunningUnchangedIsIgnored() {
        XCTAssertFalse(InputWatch.needsRestart(running: true, startedWith: f48, now: f48))
    }

    func testRestartWhenStoppedOrChanged() {
        XCTAssertTrue(InputWatch.needsRestart(running: false, startedWith: f48, now: f48))
        XCTAssertTrue(InputWatch.needsRestart(running: true, startedWith: f48, now: .init(sampleRate: 44100, channels: 2)))
        XCTAssertTrue(InputWatch.needsRestart(running: true, startedWith: f48, now: .init(sampleRate: 48000, channels: 4)))
        XCTAssertTrue(InputWatch.needsRestart(running: true, startedWith: f48, now: nil))
        XCTAssertTrue(InputWatch.needsRestart(running: true, startedWith: nil, now: f48))
    }

    func testRestartGuardStopsALoop() {
        var g = RestartGuard(limit: 3, window: 10)
        let t0 = Date()
        XCTAssertTrue(g.allow(now: t0))
        XCTAssertTrue(g.allow(now: t0.addingTimeInterval(1)))
        XCTAssertTrue(g.allow(now: t0.addingTimeInterval(2)))
        XCTAssertFalse(g.allow(now: t0.addingTimeInterval(3)), "a fourth restart within 10 s is a loop")
        XCTAssertTrue(g.allow(now: t0.addingTimeInterval(11.5)), "old restarts age out")
    }
}
