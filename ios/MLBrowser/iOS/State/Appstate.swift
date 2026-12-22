//
//  Appstate.swift
//  AI Archeology
//
//  Created by Vladimír Slavík on 14.12.23.
//

import Foundation
import SwiftUI
import Vision
import OSLog

// Responsible for keeping the data consistency across the app and setting up the demo structures.
//
// AIA-0385: `DependencyContainer` is the single composition root; it constructor-injects AppState.
// AIA-0390: AppState is a bootstrap shell. It no longer constructs the derived feature states —
// those are grouped into three injectable sessions (`DetectionSession`, `BrowserSession`,
// `AccountSession`) built by `DependencyContainer.makeAppState()`. AppState holds the sessions
// plus shell-level shared services + cross-cutting state, and exposes thin forwarding accessors so
// existing `appState.<feature>` call sites keep working. Caller migration to `appState.detection.*`
// etc. is deferred to #391. AppState must never reference `DependencyContainer.shared`.
@MainActor
final class AppState: ObservableObject {
	// MARK: - Shell: shared services + cross-cutting state (owned directly)
	let dataController: DataController
	let settings: Settings
	let snap: SnapState
	let deep: DeepState
	/// Shared app-provided sound player, injected by the composition root (AIA-0716).
	let annotationSoundPlayer: any AnnotationSoundPlaying
	let downloader: Downloader
	let catalogProviders: [any CatalogProvider]
	/// Ephemeral catalog browsing state. It deliberately survives sheet dismissal during this
	/// launch, but is never written to disk or restored after the app restarts.
	lazy var catalogSearchManager = CatalogSearchManager(providers: catalogProviders)
	let demoDataManager: DemoDataManager
	let findingRepository: FindingRepository
	/// Findings to the cloud and back (AIA-727). Held here because constructing it is what wires
	/// the repository's delete hook, so a delete becomes a tombstone from launch rather than from
	/// whenever a view happens to ask for sync.
	let findingsSync: FindingsSyncCoordinator
	/// Reconciles source-package removal after a converted Core ML model is durably registered.
	let nativeConversionSourceCleanupService: NativeModelSourceCleanupService

	/// Real Clerk-backed auth vs. the DEBUG mock, decided by the composition root (AIA-0385).
	let usesRealAuth: Bool

	/// Interactive onboarding spotlight tour (AIA-0333). Dependency-free app-chrome state kept on
	/// the shell (not a feature internal). Kept alongside `chromeState` (AIA-0391); a further merge
	/// of the two chrome-level states is out of scope here.
	// The tour uses the shared analytics state to report first-run outcomes.
	lazy var tour = TourState(analytics: analytics)

	/// The finding a shared universal link asked us to open, buffered until a surface can show it
	/// (AIA-0650). Dependency-free app-chrome state, like `tour` above: it holds a value parsed from
	/// a URL and nothing else, so it needs no services and has no entry in `DependencyContainer`.
	lazy var sharedFinding = SharedFindingState()

	/// App-chrome + navigation state (AIA-0391, formerly the chrome half of `Guide`). Lives on the
	/// shell (not a detection feature internal). Lazy → forced on first UI access, exactly as the
	/// former `guide` was. Borrows `detection.detectionState` for the whole-app reset path.
	lazy var chromeState = AppChromeState(
		detectionState: detection.detectionState,
		deep: deep,
		settings: settings,
		demoDataManager: demoDataManager,
		analytics: analytics
	)

	// MARK: - Feature sessions (own their construction; injected by DependencyContainer, AIA-0390)
	let detection: DetectionSession
	let browser: BrowserSession
	let account: AccountSession

	/// Views observe the snapshot directly for flags that apply live.
	let featureFlags: FeatureFlagsState
	/// Optional analytics choice and transport. Kept separate from `Settings` so views can
	/// trigger the state transition that initializes/terminates the SDK.
	let analytics: AnalyticsState
	/// Rating-prompt bookkeeping (AIA-0117). A plain type passed by initializer, like
	/// `findingRepository` — nothing renders from it, so it is not an `ObservableObject`.
	let reviewPrompt: ReviewPromptCoordinator
	/// Remote in-app messaging (AIA-0115). Injected once; views observe it directly as an
	/// `@EnvironmentObject` — like `featureFlags`, a nested `ObservableObject` does not republish
	/// through `AppState`.
	let messageCenter: MessageCenterState

	/// Indicates whether the app initialization is complete
	@Published private(set) var isReady = false

	// MARK: - Forwarding accessors (feature-session internals surfaced on the shell)
	var detectionState: DetectionSessionState { detection.detectionState }
	var renderer: DefaultRenderer { detection.renderer }
	var snapAdjustment: SnapAdjustment { detection.snapAdjustment }
	var webViewRenderer: WebSnapshotRenderer { detection.webViewRenderer }
	var snapshotWorkCoordinator: SnapshotWorkCoordinator { detection.snapshotWorkCoordinator }
	var browserState: BrowserState { browser.browserState }
	var visitTrail: VisitTrailRecorder { browser.visitTrail }
	var authState: AuthState { account.authState }

	init(
		dataController: DataController,
		settings: Settings,
		snap: SnapState,
		deep: DeepState,
		annotationSoundPlayer: any AnnotationSoundPlaying,
		downloader: Downloader,
		catalogProviders: [any CatalogProvider],
		demoDataManager: DemoDataManager,
		findingRepository: FindingRepository,
		findingsSync: FindingsSyncCoordinator,
		nativeConversionSourceCleanupService: NativeModelSourceCleanupService,
		detection: DetectionSession,
		browser: BrowserSession,
		account: AccountSession,
		featureFlags: FeatureFlagsState,
		analytics: AnalyticsState,
		reviewPrompt: ReviewPromptCoordinator,
		messageCenter: MessageCenterState,
		usesRealAuth: Bool
	) {
		self.dataController = dataController
		self.settings = settings
		self.snap = snap
		self.deep = deep
		self.annotationSoundPlayer = annotationSoundPlayer
		self.downloader = downloader
		self.catalogProviders = catalogProviders
		self.demoDataManager = demoDataManager
		self.findingRepository = findingRepository
		self.findingsSync = findingsSync
		self.nativeConversionSourceCleanupService = nativeConversionSourceCleanupService
		self.detection = detection
		self.browser = browser
		self.account = account
		self.featureFlags = featureFlags
		self.analytics = analytics
		self.reviewPrompt = reviewPrompt
		self.messageCenter = messageCenter
		self.usesRealAuth = usesRealAuth

		LoggingPolicy.debug("AppState initializing", logger: .lifecycle)
		Task {
			await initialize()
		}
	}

	private func initialize() async {
		// 1. Wait for Core Data to be ready
		await dataController.awaitStoreReady()

		// 2. Create demo data if needed (checked against Core Data, not UserDefaults)
		await demoDataManager.createDemoDataIfNeeded()

		// 2c. AIA-0402: one-time re-derivation of `modelTypeParsed` for models that predate the
		// attribute. Migrated 0.0.0 rows default it to `false`, which would show a declared-type
		// model as user-editable; this re-parses each and locks the ones whose file declares a type.
		// Guarded by a UserDefaults flag, so it costs one `bool` read on every later launch.
		await ModelTypeBackfiller(dataController: dataController).backfillIfNeeded()

		// 2b. First-launch onboarding tour (AIA-0333). Decided here — before `isReady` flips
		// and the UI appears — so the onboarding demo page is staged deterministically ahead of
		// WebScreen's initial load (no race).
		// An armed tour defers consent before the first frame, including during Welcome.
		//
		// UI tests arm through the same call, gated on their explicit launch flag rather than the
		// first-launch migration, so the suite exercises the shipping start path instead of one of
		// its own. They deliberately do not stage the demo page.
		if AppEnvironment.isRunningUITests {
			if UITestLaunchConfiguration.shouldStartOnboardingTour { tour.arm() }
		} else if tour.migrateAndArmIfNeeded() {
			settings.onboardingInitialPage = DemoDataManager.onboardingDemoPage
		}

		// 3. Start recording the browsing trail (lazy — must be touched to subscribe)
		_ = visitTrail

		if !AppEnvironment.isRunningUITests {
			tour.adoptLegacyIntroductionIfNeeded()
		}

		// 4. Signal ready
		isReady = true
		LoggingPolicy.debug("AppState ready", logger: .lifecycle)

		// Source removal is deliberately out of the launch critical path. Reports already record a
		// pending cleanup only after Core Data registration, so this actor can safely retry it without
		// delaying first render or touching incomplete imports.
		Task(priority: .utility) { [nativeConversionSourceCleanupService] in
			await nativeConversionSourceCleanupService.reconcileAll()
		}

		// 5. Best-effort remote flag refresh. Deliberately *after* `isReady`, and not
		// awaited: launch must never wait on ConfigCat (AIA-0350). Failures leave the
		// cached/compiled values in place.
		Task { [featureFlags] in
			await featureFlags.refresh()
		}
	}
}

#if DEBUG
extension AppState {
	/// Fully-wired `AppState` from the shared composition root, for SwiftUI previews.
	/// Keeps `DependencyContainer.shared` out of View files (AIA-0385) and never ships.
	static var preview: AppState { DependencyContainer.shared.makeAppState() }
}
#endif
