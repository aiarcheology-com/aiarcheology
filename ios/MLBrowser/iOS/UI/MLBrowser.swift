//
//  AI_ArcheologyApp.swift
//  AI Archeology
//
//  Created by Vladimír Slavík on 24.08.23.
//

import SwiftUI
import OSLog
import UIKit
import ClerkKit
import BackgroundTasks
import UserNotifications

// MARK: - App Delegate bridge (Background URLSession + message notifications)

/// Needed for background `URLSession` to relaunch the app and deliver download completion callbacks.
/// Also the bootstrap home (sanctioned `.shared` site, AGENTS §3) for message-notification taps and
/// the background app-refresh that keeps notifications current (AIA-0115, S7).
final class BackgroundDownloadAppDelegate: NSObject, UIApplicationDelegate {

	// The delegate conforms to `UIApplicationDelegate` (@MainActor), so the type is main-actor
	// isolated; the constants and the background-task entry points below are `nonisolated` because
	// BGTaskScheduler invokes them off the main actor.

	/// BGAppRefreshTask identifier for the periodic app-messages notification sync (AIA-0115, S7).
	/// Must match the `BGTaskSchedulerPermittedIdentifiers` entry in `MLBrowser-Info.plist`.
	nonisolated static let messagesRefreshTaskIdentifier = "com.aiarcheology.mlbrowser.messages.refresh"

	/// How far out the next background refresh is requested. iOS treats this as the *earliest* begin
	/// date and decides the actual timing from usage patterns.
	nonisolated private static let messagesRefreshInterval: TimeInterval = 4 * 60 * 60

	@MainActor
	func application(
		_ application: UIApplication,
		handleEventsForBackgroundURLSession identifier: String,
		completionHandler: @escaping () -> Void
	) {
		// Only handle our downloader session; otherwise, release immediately.
		guard identifier == Downloader.backgroundSessionIdentifier else {
			completionHandler()
			return
		}

		Task { @MainActor in
			let downloader = DependencyContainer.shared.downloader
			downloader.backgroundSessionCompletionHandler = completionHandler
			downloader.reconnectBackgroundSession()
		}
	}

	@MainActor
	func application(
		_ application: UIApplication,
		didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
	) -> Bool {
		// Receive taps / foreground presentation for message notifications (AIA-0115, S7).
		UNUserNotificationCenter.current().delegate = self

		// Register the background app-refresh handler before launch completes (BGTaskScheduler
		// requires registration during launch). `using: nil` runs the handler on a background queue;
		// the handler hops to the main actor for the actual work.
		// Pass the `nonisolated` function itself, never a closure literal: a closure written here
		// inherits this method's @MainActor isolation, and Swift 6 guards it with a main-queue
		// assertion that traps when BGTaskScheduler invokes it on its background queue (AIA-0554).
		BGTaskScheduler.shared.register(
			forTaskWithIdentifier: Self.messagesRefreshTaskIdentifier,
			using: nil,
			launchHandler: Self.handleMessagesRefresh
		)

		// Ask for the first refresh window. Submit errors are expected on the simulator (BGTask
		// submission is unsupported there) and are logged-and-ignored.
		Self.scheduleNextMessagesRefresh()
		return true
	}

	// MARK: Background app-refresh (message notifications)

	/// Submits the next background app-refresh request. Idempotent — a pending request of the same
	/// identifier is replaced.
	nonisolated static func scheduleNextMessagesRefresh() {
		let request = BGAppRefreshTaskRequest(identifier: messagesRefreshTaskIdentifier)
		request.earliestBeginDate = Date(timeIntervalSinceNow: messagesRefreshInterval)
		do {
			try BGTaskScheduler.shared.submit(request)
		} catch {
			LoggingPolicy.debug(
				"Background message-refresh submit failed: \(error.localizedDescription)",
				logger: .lifecycle
			)
		}
	}

	/// Runs a background message-notification sync, then completes the task exactly once. Reschedules
	/// the next window up front so a missed/expired run still re-arms.
	nonisolated static func handleMessagesRefresh(_ task: BGTask) {
		scheduleNextMessagesRefresh()

		let completion = BackgroundRefreshCompletion(task)
		let work = Task { @MainActor in
			await runMessagesRefresh()
			completion.complete(success: true)
		}
		task.expirationHandler = {
			work.cancel()
			completion.complete(success: false)
		}
	}

	/// The main-actor work for a background refresh: restore targeting, refresh flags, re-evaluate
	/// visibility, and reconcile scheduled notifications without requesting authorization.
	@MainActor
	private static func runMessagesRefresh() async {
		let container = DependencyContainer.shared

		// Restore the last targeting context so a background refresh evaluates the same targeted
		// config a signed-in session would (AIA-0115). Fail closed: apply a persisted context if
		// present; if absent, leave the provider untouched (evaluate untargeted defaults) rather
		// than clearing a user another path may have set.
		if let data = UserDefaults.standard.data(forKey: TargetingCoordinator.contextDefaultsKey),
		   let context = try? JSONDecoder().decode(TargetingCoordinator.Context.self, from: data) {
			container.featureFlagProvider.setUser(id: context.id, custom: context.custom.values)
		}

		// Cooperative cancellation between stages: when iOS expires the task, the expiration
		// handler cancels this Task and completes unsuccessfully — mutating notification state
		// after that point would race the system's suspension.
		await container.featureFlagsState.refresh()
		guard !Task.isCancelled else { return }
		container.messageCenterState.reevaluate()
		guard !Task.isCancelled else { return }
		await container.messageNotificationCoordinator.sync(allowAuthorizationRequest: false)
	}
}

// MARK: - Message-notification delegate

extension BackgroundDownloadAppDelegate: UNUserNotificationCenterDelegate {

	/// A tapped message notification buffers its message id; presentation happens once a surface is
	/// available (``MessageCenterState/presentMessage(id:)``). The completion handler is called
	/// synchronously so we never capture the non-`Sendable` block across the main-actor hop.
	/// `nonisolated`: UNUserNotificationCenterDelegate is not main-actor isolated, so it must opt out
	/// of the type's inferred @MainActor and hop explicitly for the buffered-tap mutation.
	nonisolated func userNotificationCenter(
		_ center: UNUserNotificationCenter,
		didReceive response: UNNotificationResponse,
		withCompletionHandler completionHandler: @escaping () -> Void
	) {
		if let messageID = MessageNotificationPlanner.messageID(
			fromNotificationID: response.notification.request.identifier
		) {
			Task { @MainActor in
				DependencyContainer.shared.messageCenterState.presentMessage(id: messageID)
			}
		}
		completionHandler()
	}

	/// Present our message notifications while the app is in the foreground; ignore any foreign ones.
	nonisolated func userNotificationCenter(
		_ center: UNUserNotificationCenter,
		willPresent notification: UNNotification,
		withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
	) {
		let isMessageNotification = MessageNotificationPlanner.messageID(
			fromNotificationID: notification.request.identifier
		) != nil
		completionHandler(isMessageNotification ? [.banner, .list] : [])
	}
}

/// Bridges a non-`Sendable` `BGTask` across the Swift 6 concurrency boundary so both the async
/// refresh work and the system's expiration handler can signal completion. `BGTask`'s
/// `setTaskCompleted(success:)` is documented as callable from any thread; the lock guarantees it
/// fires exactly once.
private final class BackgroundRefreshCompletion: @unchecked Sendable {
	private let task: BGTask
	private let lock = NSLock()
	private var didComplete = false

	init(_ task: BGTask) { self.task = task }

	func complete(success: Bool) {
		lock.lock()
		defer { lock.unlock() }
		guard !didComplete else { return }
		didComplete = true
		task.setTaskCompleted(success: success)
	}
}

/// Keeps the app running long enough to finish one short piece of teardown after it leaves the
/// foreground (#785).
///
/// A notification handler is synchronous, so work that has to hop to an actor cannot be awaited
/// there. Without an assertion the process can be suspended before the hop lands, which is exactly
/// what the teardown existed to prevent.
///
/// A class rather than a bare identifier so the expiration handler has something to call: the
/// system reclaims the assertion if it is held too long, and an assertion that expires unhandled
/// terminates the app.
@MainActor
final class BackgroundTaskAssertion {
	private var identifier: UIBackgroundTaskIdentifier = .invalid

	init(name: String) {
		identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
			self?.end()
		}
	}

	/// Idempotent: the expiration handler and the completing work race, and only one may end it.
	func end() {
		guard identifier != .invalid else { return }
		UIApplication.shared.endBackgroundTask(identifier)
		identifier = .invalid
	}
}

/// The app with its UI. `AppEntry` launches it, or headless mode in its place (AIA-0970).
struct MLBrowser: App {
	@UIApplicationDelegateAdaptor(BackgroundDownloadAppDelegate.self) var appDelegate
	@StateObject private var appState: AppState
	/// Process-level work shared with headless mode; see `AppRuntime`.
	private let runtime: AppRuntime

	init() {
		// Observability, Clerk, then the composition root, in that order (AIA-0340, AIA-0385).
		let appState = AppRuntime.bootstrap(container: DependencyContainer.shared)
		_appState = StateObject(wrappedValue: appState)
		runtime = AppRuntime(appState: appState)
		// Clears readable support-log exports that a PRE-AIA-0643 build left in the temporary
		// container. iOS does not wipe `tmp` on update, and the in-sheet cleanup only runs if the
		// user opens the Support form — which most never will. Off the main thread and best-effort:
		// it touches nothing this launch depends on.
		Task.detached(priority: .utility) { SupportRequestView.purgeLegacyApplicationLogExports() }
		#if DEBUG
		// A Debug build pointed at production can write real findings and delete a real account,
		// so the warning is a window rather than a view modifier: it has to survive `.sheet` and
		// `.fullScreenCover`, which is where every destructive action lives.
		ProductionBannerWindow.install(usesMockAuth: DependencyContainer.shared.usesMockAuth)
		#endif
	}

	/// Account identity governs backup and optional analytics. Browsing works signed out.
	/// `Clerk.shared` is injected only on the real-auth path; the mock path never accesses it.
	@ViewBuilder
	private var browserContent: some View {
		let gate = Group {
			OnboardingView(tour: appState.tour) {
				AnalyticsChoiceGate(
					analytics: appState.analytics,
					tour: appState.tour
				) {
					ContentView()
						.environmentObject(appState)
						.environmentObject(appState.analytics)
						// Injected separately from `appState` because a nested ObservableObject
						// does not republish through its parent — views that gate on a live flag
						// must observe this directly (AIA-0350).
						.environmentObject(appState.featureFlags)
						// Same rationale (AIA-0115): the About screen observes remote messages directly.
						.environmentObject(appState.messageCenter)
						.environment(\.managedObjectContext, appState.dataController.container.viewContext)
				}
			}
		}
		// `.environment` must come AFTER `.authLifecycle`, not before (AIA-0536).
		//
		// The lifecycle modifier mounts `ClerkSessionWatcher` in its own `.background`, which is a
		// *sibling* of the content it wraps — not a descendant of it. Applying the environment to
		// `gate` first therefore hands Clerk to everything except the one view that needs it, and
		// the watcher is left mounted and inert: out-of-band sign-outs stop being noticed, with
		// nothing failing to show it. Applied last, the environment is an ancestor of the whole
		// modified view, background included.
		if appState.usesRealAuth == false {
			gate.authLifecycle(appState.authState)
		} else {
			gate
				.authLifecycle(appState.authState)
				.environment(Clerk.shared)
		}
	}

	var body: some Scene {
		WindowGroup {
			Group {
				if appState.isReady {
					browserContent
				} else {
					ProgressView(L10n.Common.loading)
				}
			}
			// Single injection of the composition root's real-vs-mock auth flag for the whole
			// view tree; re-injected across sheet boundaries where needed (AIA-0385).
			.environment(\.usesRealAuth, appState.usesRealAuth)
			// Shared finding links (AIA-0650). Attached at the scene root because that is where iOS
			// delivers them, and because a link must be caught whatever is on screen, including
			// Welcome, analytics consent and the launch spinner above.
			//
			// This is the app's only `onOpenURL`, and with the activity handler below it is the whole
			// of its URL intake. It sees every URL the app is handed. That
			// includes Clerk's OAuth callback on `com.aiarcheology.ios`, which is normally consumed
			// by `ASWebAuthenticationSession` and must never be swallowed here. `handle` returns
			// whether the URL was ours, delegating the decision to `FindingShareLink`'s strict
			// host/path matching, so anything that is not a finding link falls through untouched.
			//
			// Deliberately NOT gated on `isFindingShareLinkEnabled`: that flag governs whether this
			// app *emits* links. Links already shared are out in the world regardless, and turning
			// emission off must not break them for the strangers who tap them.
			.task {
				// A UI test cannot hand the app a URL without driving Safari, so a configured link is
				// delivered here instead — the same entry point `onOpenURL` uses, so the test
				// exercises the real buffering and import rather than a parallel path. Gated on
				// `isRunningUITests`; `UITestLaunchConfiguration` is dead code in shipping builds.
				guard AppEnvironment.isRunningUITests,
				      let config = UITestLaunchConfiguration.fromEnvironment,
				      let raw = config.sharedLinkURL,
				      let url = URL(string: raw)
				else { return }
				// Delivered more than once when the test asks, so the duplicate-import guarantee can
				// be exercised at all — two launches cannot do it, because each one starts from an
				// empty store (AIA-0836).
				for _ in 0..<max(1, config.sharedLinkDeliveries ?? 1) {
					appState.sharedFinding.handle(url)
				}
			}
			.onOpenURL { url in
				LoggingPolicy.debug("Shared finding: URL delivered via onOpenURL", logger: .state)
				appState.sharedFinding.handle(url)
			}
			// **The other half of the same door, and the app was missing it.**
			//
			// A universal link does not always arrive as a URL. iOS hands it to the app as an
			// `NSUserActivity` of type `NSUserActivityTypeBrowsingWeb`, and only some routes are
			// bridged into `onOpenURL` above. Tapping a link in Safari happened to land there;
			// scanning the same link with the Code Scanner did not — so the app launched, the user
			// watched it open, and nothing whatsoever happened. Found on a real iPhone with build
			// 999, and invisible in the app log precisely because no handler ran (AIA-0657).
			//
			// Both handlers funnel into the same `handle`, which is idempotent for our purposes: it
			// replaces the pending link with the newest one, so a URL arriving down both routes
			// buffers the same payload twice rather than presenting twice.
			.onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
				guard let url = activity.webpageURL else { return }
				LoggingPolicy.debug("Shared finding: URL delivered via NSUserActivity", logger: .state)
				appState.sharedFinding.handle(url)
			}
			// Keep screenshot support reachable during onboarding and sign-in.
			.screenshotReportOffer(
				settings: appState.settings,
				featureFlags: appState.featureFlags,
				// Passed explicitly: this modifier sits outside the `.environment(\.usesRealAuth)`
				// injection above, so its sheet cannot inherit the value.
				usesRealAuth: appState.usesRealAuth,
				currentURL: { appState.browserState.currentURL?.absoluteString }
			)
			// The banner stays mounted while a message is presented.
			.appMessageBanner(
				messageCenter: appState.messageCenter,
				analytics: appState.analytics,
				isReady: appState.isReady
			)
			// Asked here rather than on the findings list, because a user who never opens that
			// screen would never be asked -- and their findings would sit unsynced with nothing
			// saying so (AIA-727).
			.backupConsentPrompt(appState.findingsSync)
			// The process-level runtime (AIA-0970): store-dependent services, the detailed-log brake,
			// background/foreground handling, and auth once the app is ready. It used to live here as
			// scene modifiers; it moved so headless mode runs exactly the same runtime.
			.task {
				runtime.start()
			}
			// A received shared finding (AIA-0650, moved here by AIA-0657). **Applied last, on
			// purpose**: this modifier must be the outermost one in the scene so the card sits above
			// everything — Welcome, the analytics gate, and also `.screenshotReportOffer`
			// and `.appMessageBanner` above, which are themselves applied outside the gates. "Outside
			// the gates" and "top of the z-order" are not the same claim, and only the second one is
			// what the ticket asks for.
			//
			// It used to hang off `ContentView`, i.e. *inside* both gates, so a link tapped by someone
			// who had not yet dealt with the Welcome screen or the telemetry question was
			// buffered until both were dismissed.
			//
			// Still an **overlay** rather than a `.sheet`, and now more so than before: as an ancestor
			// of every sheet the app raises, a sheet here would present and immediately auto-dismiss
			// whenever one was already up (the trap `AnalyticsChoiceGate` documents). A link arriving
			// while Settings or the composer is open would flash and be lost.
			.sharedFindingPresentation(appState)
		}
	}
}

/// What the analytics consent gate shows (AIA-0447), decided from state alone.
///
/// Headless mode and SwiftUI share the same presentation decision.
enum AnalyticsChoiceDisplay: Equatable {
	case choice
	case content
	case hold

	/// Whether the consent question must wait rather than be put to the user right now.
	///
	/// An armed tour holds consent even before its first step or while Welcome is visible.
	static func isAskDeferred(
		afterSignOut: Bool,
		isTourPendingOrRunning: Bool
	) -> Bool {
		afterSignOut || isTourPendingOrRunning
	}

	/// Whether the question is asked *over* content the user is already using.
	///
	/// Consent stays off during onboarding and after a sign-out that reveals an unanswered choice.
	static func asksOverContent(
		presentation: AnalyticsConsentPresentation,
		hasEverShownContent: Bool,
		isAskDeferred: Bool
	) -> Bool {
		hasEverShownContent && presentation == .ask && !isAskDeferred
	}

	static func resolve(
		presentation: AnalyticsConsentPresentation,
		hasEverShownContent: Bool,
		isAskDeferred: Bool
	) -> AnalyticsChoiceDisplay {
		switch presentation {
		// Keep the browser mounted if the active account changes after first render.
		case .ask: (hasEverShownContent || isAskDeferred) ? .content : .choice
		case .resolved: .content
		// Holding is only right *before* anything has been shown, and only while the wait is going
		// to end. Afterwards the user is already in the app, and an unresolved scope is not a reason
		// to throw them out of it — analytics simply fails closed until it resolves.
		case .pending: hasEverShownContent ? .content : .hold
		// An unavailable account must not block offline browsing.
		case .unavailable: .content
		}
	}
}

/// Defer the analytics choice through Welcome and the tour.
private struct AnalyticsChoiceGate<Content: View>: View {
	@ObservedObject var analytics: AnalyticsState

	/// The onboarding tour, read for one bit: whether it still owes the user a turn (AIA-0567).
	///
	/// `@Observable`, so reading ``TourState/isPendingOrRunning`` during `body` is all the tracking
	/// it needs — and both properties behind it are stored, which is why it is not `hasSeenTour`.
	let tour: TourState

	private let content: Content

	init(
		analytics: AnalyticsState,
		tour: TourState,
		@ViewBuilder content: () -> Content
	) {
		self.analytics = analytics
		self.tour = tour
		self.content = content()
	}

	/// Whether content has ever been shown. Once it has, a *transient* loss of scope must not evict
	/// it: an out-of-band account switch keeps `gate == .ready` (``AuthState/setGate(_:)`` suppresses
	/// equal values) while the outgoing account is cleared, so this gate stays mounted and the
	/// presentation dips to `.pending` for the whole validation round-trip. Rendering the hold there
	/// would tear down the browser subtree mid-session and lose in-flight web-view state.
	///
	/// Derived from what was *shown*, not from consent having resolved (AIA-0556). A deferred ask
	/// renders content while consent is still unanswered, so "has resolved" no longer implies "has
	/// been on screen" — and when the deferral lifts, this is what routes the question to the
	/// overlay instead of a root swap that would take the tour's web view with it.
	@State private var hasEverShownContent = false

	/// Whether the consent question must wait — see ``AnalyticsChoiceDisplay/isAskDeferred(afterSignOut:isDay0AcknowledgementPending:isTourPendingOrRunning:)``.
	private var isAskDeferred: Bool {
		AnalyticsChoiceDisplay.isAskDeferred(
			afterSignOut: analytics.isAskDeferredAfterSignOut,
			isTourPendingOrRunning: tour.isPendingOrRunning
		)
	}

	/// Whether the consent question is being asked *over* content the user is already using, rather
	/// than as the screen they arrive at. Rendered as an overlay in that case — see ``body``.
	private var asksOverContent: Bool {
		AnalyticsChoiceDisplay.asksOverContent(
			presentation: analytics.consentPresentation,
			hasEverShownContent: hasEverShownContent,
			isAskDeferred: isAskDeferred
		)
	}

	private var display: AnalyticsChoiceDisplay {
		AnalyticsChoiceDisplay.resolve(
			presentation: analytics.consentPresentation,
			hasEverShownContent: hasEverShownContent,
			isAskDeferred: isAskDeferred
		)
	}

	var body: some View {
		// One `case` per outcome rather than per presentation, so `.resolved → .pending` with content
		// already shown keeps the same structural identity and SwiftUI does not remount the subtree.
		Group {
			switch display {
			case .choice:
				// The root swap: this replaces content, so there is nothing behind the card to
				// show through its dim. The opaque background belongs here and only here — see
				// the overlay branch below (AIA-0763).
				AnalyticsChoiceView(analytics: analytics)
					.background(Color(uiColor: .systemBackground).ignoresSafeArea())
			case .content:
				content
			case .hold:
				// Wait for the initial consent scope before presenting a choice.
				ProgressView()
					.frame(maxWidth: .infinity, maxHeight: .infinity)
			}
		}
		// An **overlay**, deliberately not a sheet. Both keep `content` mounted, which is the point —
		// but this gate is an ancestor of every sheet the app presents, and a sheet presented from an
		// ancestor while a descendant's sheet is up presents-then-auto-dismisses (the same trap
		// `SettingsView` documents for the Clerk profile). Sign-in and Restore Defaults both happen
		// *inside* the Settings sheet, so a sheet here would never be seen on exactly the paths that
		// raise the question.
		//
		// The consequence is deliberate and worth stating: while a sheet covers the app, the question
		// waits behind it and appears when that sheet closes. Finishing in Settings and then being
		// asked is a better sequence than having Settings yanked away mid-action, which is what the
		// old root swap did.
		.overlay {
			if asksOverContent {
				// **No opaque background here, unlike the `.choice` branch below** (AIA-0763). The
				// card dims what is behind it, and there is something behind it on this path — the
				// app the user is already using. A `systemBackground` under the card would hide the
				// very content the dim exists to show through.
				AnalyticsChoiceView(analytics: analytics)
					.transition(.opacity)
			}
		}
		.onChange(of: display, initial: true) { _, value in
			if value == .content { hasEverShownContent = true }
		}
		// The gate publishes, up its own window's view tree, whether its question is actually
		// rendered — so the back-up question can hold rather than land on top of it (AIA-0763).
		//
		// A preference and not a flag on `AnalyticsState`: that object is shared by every scene and
		// this fact is per-window. It is also self-clearing, which is what makes stranding
		// impossible — the value is recomputed with the view tree, so a gate that stops asking, or
		// that is torn down with its window, reverts to the default without anything having to
		// remember to write `false`.
		.preference(key: ConsentQuestionOnScreenKey.self, value: isQuestionOnScreen)
	}

	/// Whether this gate is putting the telemetry question to the user right now, by either of the
	/// two routes it has: as the screen the user arrives at, or as an overlay on content.
	private var isQuestionOnScreen: Bool {
		display == .choice || asksOverContent
	}
}

/// The telemetry question, drawn as a ``ConsentCard`` — the same view type as the back-up question
/// (AIA-0763).
///
/// It used to be a bare full-screen `VStack`: no backdrop, no card, sized to the whole screen. That
/// is what made the overlap unreadable rather than merely untidy — the back-up card is an overlay
/// applied further out in the scene, so when both were raised the card sat in the middle of this
/// screen with this screen's icon above it and its buttons below, and nothing said the two belonged
/// to different questions.
private struct AnalyticsChoiceView: View {
	let analytics: AnalyticsState

	var body: some View {
		ConsentCard(
			systemImage: "chart.bar.xaxis",
			title: L10n.Analytics.Choice.title,
			message: L10n.Analytics.Choice.message,
			primaryTitle: L10n.Analytics.Choice.enable,
			primaryIdentifier: Testability.Button.analyticsChoiceEnable,
			primaryAction: { analytics.chooseAnalytics(enabled: true) },
			secondaryTitle: L10n.Analytics.Choice.notNow,
			secondaryIdentifier: Testability.Button.analyticsChoiceNotNow,
			secondaryAction: { analytics.chooseAnalytics(enabled: false) }
		)
	}
}
