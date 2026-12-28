/// Wait for launch and the analytics choice before presenting in-app messages.
enum MessageSurfaceResolver {
	static func surface(
		isReady: Bool,
		analyticsChoicePending: Bool
	) -> MessageSurface? {
		guard isReady else { return nil }
		if analyticsChoicePending { return nil }
		return .inApp
	}
}
