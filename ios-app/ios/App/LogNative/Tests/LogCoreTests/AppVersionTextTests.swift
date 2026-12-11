import XCTest
@testable import LogUI

final class AppVersionTextTests: XCTestCase {
    func testReleaseShowsVersionBuildAndCommit() {
        XCTAssertEqual(MLAppVersion.text(["CFBundleShortVersionString": "2.0", "CFBundleVersion": "247", "LogGitCommit": "a1b2c3d4e5"]),
                       "Log 2.0 (build 247, a1b2c3d)")
        XCTAssertEqual(MLAppVersion.text(["CFBundleShortVersionString": "2.0", "CFBundleVersion": "247", "LogGitCommit": ""]),
                       "Log 2.0 (build 247)")
    }

    func testDevelopmentCopyStillSaysWhichBuild() {
        XCTAssertEqual(MLAppVersion.text(["CFBundleShortVersionString": "dev", "CFBundleVersion": "1"]), "Log, development copy")
        XCTAssertEqual(MLAppVersion.text(["CFBundleShortVersionString": "dev", "CFBundleVersion": "9001", "LogGitCommit": "925a2ea"]),
                       "Log, development copy (build 9001, 925a2ea)")
        XCTAssertEqual(MLAppVersion.text(["CFBundleShortVersionString": "$(MARKETING_VERSION)"]), "Log, development copy")
    }
}
