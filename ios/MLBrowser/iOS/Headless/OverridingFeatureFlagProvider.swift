//
//  OverridingFeatureFlagProvider.swift
//  AI Archeology
//
//  AIA-0970.
//

#if DEBUG
import Foundation

/// The live provider with some flags pinned, for headless launches (`-headlessFlag`).
///
/// Launch-captured flags read explicit pins before the previous session's mirror. Applying
/// the same pins to every snapshot also keeps live observers and the mirror in sync.
final class OverridingFeatureFlagProvider: FeatureFlagProviding {

	private let base: FeatureFlagProviding
	private let overrides: [FeatureFlagKey: Bool]

	init(base: FeatureFlagProviding, overrides: [FeatureFlagKey: Bool]) {
		self.base = base
		self.overrides = overrides
	}

	func currentSnapshot() -> FeatureFlagSnapshot {
		let live = base.currentSnapshot()
		var values: [FeatureFlagKey: Bool] = [:]
		for key in FeatureFlagKey.allCases {
			values[key] = overrides[key] ?? live[key]
		}
		return FeatureFlagSnapshot(values: values, appMessagesJSON: live.appMessagesJSON)
	}

	func refresh() async {
		await base.refresh()
	}

	/// The base provider's stream: observers re-read `currentSnapshot()`, which applies the pins.
	func changes() -> AsyncStream<Void> {
		base.changes()
	}

	func setUser(id: String, custom: [String: String]) {
		base.setUser(id: id, custom: custom)
	}

	func clearUser() {
		base.clearUser()
	}
}
#endif
