import XCTest
@testable import AnalyzerEngine

final class ProtocolTests: XCTestCase {
    func object(_ d: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: d) as? [String: Any])
    }

    func reading() -> SPLReading {
        SPLReading(levels: [.A: .init(fast: -39.3, slow: -39.84), .C: .init(fast: -33.4, slow: -34.2), .Z: .init(fast: nil, slow: nil)],
                   peakDbfs: -6.23)
    }

    func testFrameMatchesTheProtocol() throws {
        let bands = Bands.bands(.third)
        var dbfs: [Double?] = bands.map { _ in -60 }
        dbfs[0] = nil
        let f = FrameMessage.make(reading: reading(), bandsDbfs: dbfs, bands: bands, resolution: .third,
                                  offsetDb: 127.4, includeCenters: true, now: Date(timeIntervalSince1970: 1765720000.123))
        let o = try object(f.json())
        XCTAssertEqual(Set(o.keys), ["type", "v", "t", "spl", "rta", "peakDbfs", "peaks", "clip"])
        XCTAssertEqual(o["type"] as? String, "frame")
        XCTAssertEqual(o["v"] as? Int, 1)
        XCTAssertEqual(o["t"] as? Int64, 1765720000123)
        let spl = try XCTUnwrap(o["spl"] as? [String: Any])
        XCTAssertEqual(Set(spl.keys), ["A", "C", "Z"])
        let a = try XCTUnwrap(spl["A"] as? [String: Any])
        XCTAssertEqual(a["fast"] as? Double, 88.1)
        XCTAssertEqual(a["slow"] as? Double, 87.6)
        let z = try XCTUnwrap(spl["Z"] as? [String: Any])
        XCTAssertTrue(z["fast"] is NSNull, "silence is an explicit null")
        let rta = try XCTUnwrap(o["rta"] as? [String: Any])
        XCTAssertEqual(rta["resolution"] as? String, "1/3")
        XCTAssertEqual(rta["weighting"] as? String, "Z")
        XCTAssertEqual((rta["centers"] as? [Double])?.count, 30)
        XCTAssertEqual((rta["centers"] as? [Double])?[1], 31.5)
        let levels = try XCTUnwrap(rta["levels"] as? [Any])
        XCTAssertEqual(levels.count, 30)
        XCTAssertTrue(levels[0] is NSNull)
        XCTAssertEqual(levels[1] as? Double, 67.4)
        XCTAssertEqual(o["peakDbfs"] as? Double, -6.2)
        XCTAssertEqual(o["clip"] as? Bool, false)
        // Numbers go out short: 88.1, not 88.09999999999999.
        let text = String(decoding: f.json(), as: UTF8.self)
        XCTAssertTrue(text.contains("88.1"), text)
        XCTAssertFalse(text.contains("0000000"), text)
    }

    func testCentersOnlyWhenAsked() throws {
        let bands = Bands.bands(.third)
        let f = FrameMessage.make(reading: reading(), bandsDbfs: bands.map { _ in -60 }, bands: bands, resolution: .third,
                                  offsetDb: 127.4, includeCenters: false)
        let rta = try XCTUnwrap(try object(f.json())["rta"] as? [String: Any])
        XCTAssertNil(rta["centers"])
        XCTAssertEqual((rta["levels"] as? [Any])?.count, 30)
    }

    func testUncalibratedSendsNoSPLButTheSpectrumInDbfs() throws {
        let bands = Bands.bands(.third)
        var dbfs: [Double?] = bands.map { _ in -60.04 }
        dbfs[0] = nil; dbfs[1] = -170; dbfs[2] = 0.4
        let f = FrameMessage.make(reading: reading(), bandsDbfs: dbfs, bands: bands, resolution: .third,
                                  offsetDb: nil, includeCenters: true)
        XCTAssertNil(f.spl[.A]!.slow, "never an uncalibrated number as dB SPL")
        XCTAssertTrue(f.levelsAreDbfs)
        XCTAssertEqual(f.levels[3], -60.0)
        XCTAssertNil(f.levels[0]); XCTAssertNil(f.levels[1], "below -150 dBFS is silence")
        XCTAssertEqual(f.levels[2], 0, "never above full scale")
        XCTAssertEqual(f.peakDbfs, -6.2, "headroom is still useful without calibration")
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: f.json()) as? [String: Any])
        let rta = try XCTUnwrap(obj["rta"] as? [String: Any])
        XCTAssertEqual(rta["unit"] as? String, "dBFS")
        // Calibrated frames carry no unit (dB SPL), as before.
        let c = FrameMessage.make(reading: reading(), bandsDbfs: dbfs, bands: bands, resolution: .third, offsetDb: 127, includeCenters: false)
        XCTAssertFalse(c.levelsAreDbfs)
        let cobj = try XCTUnwrap(JSONSerialization.jsonObject(with: c.json()) as? [String: Any])
        XCTAssertNil((cobj["rta"] as? [String: Any])?["unit"])
    }

    func testOutOfRangeLevelsBecomeNull() {
        // Backstage accepts SPL 0…200 and band levels −50…200.
        let bands = Bands.bands(.third)
        let r = SPLReading(levels: [.A: .init(fast: -140, slow: -140)], peakDbfs: nil)
        let f = FrameMessage.make(reading: r, bandsDbfs: bands.map { _ in -190 }, bands: bands, resolution: .third,
                                  offsetDb: 127, includeCenters: false)
        XCTAssertNil(f.spl[.A]!.slow)
        XCTAssertNil(f.levels[0])
    }

    func testHello() throws {
        let h = HelloMessage(device: "FOH Mac", app: "Room Analyzer 1.0", input: "Focusrite Scarlett 2i2 — In 1",
                             sampleRate: 48000,
                             cal: .init(offsetDb: 127.43, at: Date(timeIntervalSince1970: 1765721000), correctionFile: "EMM6-12345.txt"))
        let o = try object(h.json())
        XCTAssertEqual(o["type"] as? String, "hello")
        XCTAssertEqual(o["v"] as? Int, 1)
        XCTAssertEqual(o["device"] as? String, "FOH Mac")
        XCTAssertEqual(o["input"] as? String, "Focusrite Scarlett 2i2 — In 1")
        XCTAssertEqual(o["sampleRate"] as? Double, 48000)
        let cal = try XCTUnwrap(o["cal"] as? [String: Any])
        XCTAssertEqual(cal["offsetDb"] as? Double, 127.4)
        XCTAssertEqual(cal["at"] as? String, "2025-12-14T14:03:20Z")
        XCTAssertEqual(cal["correctionFile"] as? String, "EMM6-12345.txt")

        let bare = try object(HelloMessage(device: "d", app: "a", input: "i", sampleRate: 44100, cal: nil).json())
        XCTAssertTrue(bare["cal"] is NSNull)
    }

    func testAddress() {
        XCTAssertEqual(AnalyzerProtocol.url(from: "192.168.1.100")?.absoluteString, "ws://192.168.1.100:8080/ws/analyzer")
        XCTAssertEqual(AnalyzerProtocol.url(from: " 192.168.1.100:8080 ")?.absoluteString, "ws://192.168.1.100:8080/ws/analyzer")
        XCTAssertEqual(AnalyzerProtocol.url(from: "backstage.local:9000")?.absoluteString, "ws://backstage.local:9000/ws/analyzer")
        XCTAssertEqual(AnalyzerProtocol.url(from: "http://10.0.0.5:8080/sound")?.absoluteString, "ws://10.0.0.5:8080/ws/analyzer")
        XCTAssertEqual(AnalyzerProtocol.url(from: "wss://backstage.example.org")?.absoluteString, "wss://backstage.example.org/ws/analyzer")
        XCTAssertNil(AnalyzerProtocol.url(from: ""))
        XCTAssertNil(AnalyzerProtocol.url(from: "ftp://x"))
    }
}

final class SampleRingTests: XCTestCase {
    func testWriteReadWrapAndOverrun() {
        let ring = SampleRing(capacity: 8)
        let src: [Float] = [1, 2, 3, 4, 5, 6]
        src.withUnsafeBufferPointer { XCTAssertEqual(ring.write($0.baseAddress!, count: 6), 6) }
        var dst = [Float](repeating: 0, count: 4)
        XCTAssertEqual(dst.withUnsafeMutableBufferPointer { ring.read(into: $0) }, 4)
        XCTAssertEqual(dst, [1, 2, 3, 4])
        // Wraps around the end; 6 free, so 2 of 8 are dropped.
        let more: [Float] = (10..<18).map(Float.init)
        more.withUnsafeBufferPointer { XCTAssertEqual(ring.write($0.baseAddress!, count: 8), 6) }
        XCTAssertEqual(ring.overruns, 2)
        var all = [Float](repeating: 0, count: 16)
        let n = all.withUnsafeMutableBufferPointer { ring.read(into: $0) }
        XCTAssertEqual(Array(all[0..<n]), [5, 6, 10, 11, 12, 13, 14, 15])
    }

    func testStridedWritePicksOneChannel() {
        let ring = SampleRing(capacity: 16)
        let interleaved: [Float] = [1, -1, 2, -2, 3, -3]
        interleaved.withUnsafeBufferPointer { ring.write($0.baseAddress! + 1, count: 3, stride: 2) }
        var dst = [Float](repeating: 0, count: 3)
        _ = dst.withUnsafeMutableBufferPointer { ring.read(into: $0) }
        XCTAssertEqual(dst, [-1, -2, -3])
    }
}
