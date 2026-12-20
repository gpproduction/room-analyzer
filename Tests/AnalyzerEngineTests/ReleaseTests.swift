import XCTest
@testable import AnalyzerEngine

final class ReleaseTests: XCTestCase {
    func testVersionsCompareByNumber() {
        XCTAssertLessThan(AppVersion("1.9.0")!, AppVersion("1.10.0")!)
        XCTAssertLessThan(AppVersion("1.2")!, AppVersion("v1.2.1")!)
        XCTAssertEqual(AppVersion("v1.2")!, AppVersion("1.2.0")!)
        XCTAssertFalse(AppVersion("1.2.0")! < AppVersion("1.2.0")!)
        for bad in ["", "dev", "1.3.0-beta", "1..2", "-1.0", "1.2.3.4.5"] { XCTAssertNil(AppVersion(bad), bad) }
    }

    func json(tag: String = "v1.3.0", name: String = "Room-Analyzer.zip", digest: String) -> Data {
        Data("""
        {"tag_name":"\(tag)","html_url":"https://github.com/o/r/releases/tag/\(tag)","draft":false,
         "assets":[{"name":"\(name)","size":3,"browser_download_url":"https://github.com/o/r/a.zip","digest":\(digest)}]}
        """.utf8)
    }

    func testReadsGitHubsAnswer() throws {
        let hex = String(repeating: "Ab", count: 32)
        let r = try AppRelease(json: json(digest: "\"sha256:\(hex)\""))
        XCTAssertEqual(r.version, AppVersion("1.3.0"))
        XCTAssertEqual(r.sha256, hex.lowercased())
        XCTAssertEqual(r.zip.absoluteString, "https://github.com/o/r/a.zip")
    }

    func testRefusesAReleaseItCannotVerify() {
        let good = "\"sha256:\(String(repeating: "a", count: 64))\""
        for d in [json(digest: "null"), json(digest: "\"sha256:abc\""), json(digest: "\"md5:1\""), json(name: "Other.zip", digest: good)] {
            XCTAssertThrowsError(try AppRelease(json: d)) { XCTAssertEqual($0 as? AppRelease.Problem, .noDownload) }
        }
        XCTAssertThrowsError(try AppRelease(json: json(tag: "nightly", digest: good)))
        XCTAssertThrowsError(try AppRelease(json: Data("{\"message\":\"rate limit\"}".utf8)))
    }
}
