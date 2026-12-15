import XCTest
@testable import Hyperkit

/// `X-Shell-Minimum-Build` against an app that never set its build: zero
/// says nothing, so no line a server draws puts it below.
final class MinimumBuildTests: XCTestCase {
    func testABuildNeverSetIsNeverOutdated() {
        XCTAssertFalse(ShellConfiguration.outdated(build: 0, minimum: 12), "an app that names no build")
        XCTAssertFalse(ShellConfiguration.outdated(build: 0, minimum: 1))
        XCTAssertFalse(ShellConfiguration.outdated(build: 0, minimum: nil))
        XCTAssertEqual(ShellConfiguration().build, 0, "the default says nothing")
        XCTAssertFalse(ShellConfiguration.outdated(build: ShellConfiguration().build, minimum: 12))
    }

    func testASetBuildIsStillHeldToTheLine() {
        XCTAssertTrue(ShellConfiguration.outdated(build: 1, minimum: 12))
        XCTAssertFalse(ShellConfiguration.outdated(build: 12, minimum: 12))
    }
}
