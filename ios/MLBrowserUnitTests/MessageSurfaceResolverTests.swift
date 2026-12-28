import XCTest
@testable import ML_Browser

final class MessageSurfaceResolverTests: XCTestCase {
	func test_onlyShowsMessagesAfterLaunchAndConsent() {
		for ready in [true, false] {
			for pending in [true, false] {
				XCTAssertEqual(
					MessageSurfaceResolver.surface(isReady: ready, analyticsChoicePending: pending),
					ready && !pending ? .inApp : nil
				)
			}
		}
	}
}
