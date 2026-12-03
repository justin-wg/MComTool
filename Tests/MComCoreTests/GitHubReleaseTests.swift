import XCTest
@testable import MComCore

final class GitHubReleaseTests: XCTestCase {
    private func release(_ tag: String, draft: Bool = false, prerelease: Bool = false, state: String = "uploaded") throws -> GitHubRelease {
        let json = """
        {"tag_name":"\(tag)","draft":\(draft),"prerelease":\(prerelease),"assets":[{"name":"MComTool-macOS-arm64.zip","state":"\(state)","size":123}]}
        """
        return try JSONDecoder().decode(GitHubRelease.self, from: Data(json.utf8))
    }

    func testNewerStablePackage() throws {
        let r = try release("v1.10.0")
        let update = try XCTUnwrap(r.update(for: "1.9.9", architecture: "arm64"))
        XCTAssertEqual(update.download.absoluteString, "https://github.com/justin-wg/MComTool/releases/download/v1.10.0/MComTool-macOS-arm64.zip")
        XCTAssertNil(try r.update(for: "1.10.0", architecture: "arm64"))
        XCTAssertNil(try r.update(for: "2.0.0", architecture: "arm64"))
    }

    func testRejectsIneligibleReleaseAndAssets() throws {
        for r in try [release("v1.4.0", draft: true), release("v1.4.0", prerelease: true), release("v1.4.0-rc.1"), release("v1.4.0", state: "open")] {
            XCTAssertThrowsError(try r.update(for: "1.3.3", architecture: "arm64"))
        }
        XCTAssertThrowsError(try release("v1.4.0").update(for: "1.3.3", architecture: "x86_64"))
    }
}
