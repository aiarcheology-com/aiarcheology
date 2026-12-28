//
//  HeadlessLaunchOptions.swift
//  AI Archeology
//
//  AIA-0970.
//

#if DEBUG
import Foundation
import HeadlessKit

/// Launch arguments only headless mode reads: the few things it cannot yet reach the way a
/// user would. Each is explicit per launch and echoed in the handshake — never a hidden default, so
/// a scenario can always see what it ran against.
///
/// Everything else is the real composition of a Debug build: Clerk's development instance, the
/// development findings backend, ConfigCat's Test environment, and real persistent storage.
struct HeadlessLaunchOptions: Equatable {

	/// `-headlessFlag key=true|false`, repeatable: pins a feature flag over the live provider. A
	/// scenario pins every flag it depends on, because ConfigCat's Test environment can change
	/// under it.
	let flagOverrides: [FeatureFlagKey: Bool]

	/// `-headlessStagedImage <name>`, repeatable, in launch order: images the launching tool copied
	/// into `Library/Application Support/Headless/Staged/` before the launch. `detect-image` accepts
	/// only these names, so a client cannot point detection at any other file in the container.
	let stagedImages: [String]

	/// `-headlessAppMoves oneHop|off` (AIA-0994): whether an action may also land one move on the app's
	/// own past where it declares. Absent means `oneHop`, the rule every run uses; `off` is only for
	/// auditing the navigation map (`headless.sh test --app-moves off`, HEADLESS.md), where every
	/// failure is a missing declaration or a race the hop absorbs. Parsed by the kit's
	/// `HeadlessLaunch` (AIA-1007), which hands the same value to the session; kept here to echo it.
	let appMoves: AppMoves

	/// The options this process was launched with. Read only in headless mode (AIA-0991): parsing
	/// traps on a malformed option, and a UI launch must not stop on a stale one.
	static let current = HeadlessLaunchOptions(
		arguments: ProcessInfo.processInfo.arguments,
		appMoves: HeadlessLaunch.current.appMoves
	)

	/// Reads the options from `arguments`, with `appMoves` as the kit parsed it. A malformed option
	/// stops the launch: an automation run on a misread configuration would pass or fail for the
	/// wrong reason.
	init(arguments: [String], appMoves: AppMoves = .oneHop) {
		var flagOverrides: [FeatureFlagKey: Bool] = [:]
		var stagedImages: [String] = []
		var index = arguments.startIndex
		while index < arguments.endIndex {
			let argument = arguments[index]
			let value = arguments.index(after: index) < arguments.endIndex ? arguments[arguments.index(after: index)] : nil
			switch argument {
			case "-headlessFlag":
				guard let value else { fatalError("-headlessFlag needs key=true|false") }
				let (key, flag) = Self.parseFlag(value)
				flagOverrides[key] = flag
				index += 2
			case "-headlessStagedImage":
				guard let value, Self.isStagedImageName(value) else {
					fatalError("-headlessStagedImage needs a bare file name (no '/', not '.' or '..', no leading '-'), got \(value ?? "nothing")")
				}
				stagedImages.append(value)
				index += 2
			default:
				index += 1
			}
		}
		self.flagOverrides = flagOverrides
		self.stagedImages = stagedImages
		self.appMoves = appMoves
	}

	/// A bare file name inside the staging directory: never a path out of it, and never something
	/// that reads as the next launch option (a missing value would otherwise swallow it). Not
	/// private so the rule can be tested without the `fatalError` a launch hits.
	static func isStagedImageName(_ name: String) -> Bool {
		name.isEmpty == false && name.contains("/") == false && name != "." && name != ".." && name.hasPrefix("-") == false
	}

	private static func parseFlag(_ text: String) -> (FeatureFlagKey, Bool) {
		let parts = text.split(separator: "=", maxSplits: 1).map(String.init)
		guard parts.count == 2, let key = FeatureFlagKey(rawValue: parts[0]) else {
			fatalError("-headlessFlag \(text): expected key=true|false with a known flag key")
		}
		switch parts[1] {
		case "true": return (key, true)
		case "false": return (key, false)
		default: fatalError("-headlessFlag \(text): the value must be true or false")
		}
	}

	/// The options as the handshake and `context` report them.
	var json: JSONValue {
		var flags: [String: JSONValue] = [:]
		for (key, value) in flagOverrides {
			flags[key.rawValue] = .bool(value)
		}
		var members: [String: JSONValue] = [
			"flags": .object(flags),
			"stagedImages": .array(stagedImages.map(JSONValue.string))
		]
		members["appMoves"] = .string(appMoves.rawValue)
		return .object(members)
	}
}
#endif
