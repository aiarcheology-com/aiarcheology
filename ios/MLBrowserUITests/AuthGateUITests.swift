//
//  AuthGateUITests.swift
//  MLBrowserUITests
//
//  Drives the DEBUG-only mock auth provider via `-mockAuthGate <state>` so each auth state can be
//  asserted deterministically, with no Clerk SDK or network involved.
//

import XCTest

final class AuthGateUITests: UITestCase {

	func testSignedOut_entersApp() {
		launch(mockAuthGate: "signedOut")
		assertExists(AID.cpu, true)
		assertExists(AID.authSignIn, false)
	}

	/// A suspended session cannot establish a consent scope or prevent browsing.
	func testOffline_entersApp() {
		launch(mockAuthGate: "offline")
		assertExists(AID.cpu, true)
	}

	/// The same offline case with **both analytics flags on**, which is the configuration that was
	/// actually broken — the plain test above passed while the app hung.
	///
	/// With the feature flag off the consent gate short-circuits to "resolved" and never holds; with
	/// `isCrossDeviceAnalyticsIdentityEnabled` off, consent uses the device-wide bucket, which needs
	/// no network, so an offline user is simply asked. Only when the scope depends on *who is signed
	/// in* does an unverifiable session leave nothing to select — and the gate then held on a spinner
	/// for a state that by definition never resolves, reinstating through the consent gate the very
	/// lockout the auth gate had stopped causing. Analytics is simply off until a scope exists.
	func testOffline_withAccountScopedAnalytics_stillEntersApp() {
		launch(
			LaunchConfig(
				featureFlagOverrides: [
					"isAnalyticsEnabled": true,
					"isCrossDeviceAnalyticsIdentityEnabled": true
				],
				analyticsScenario: .prompt
			),
			mockAuthGate: "offline"
		)
		assertExists(AID.cpu, true)
		// No scope can be selected, so there is nothing to ask — and nothing to wait for either.
		assertExists(AID.analyticsChoiceNotNow, false)
	}

	func testReady_entersApp() {
		launch(mockAuthGate: "ready")
		assertExists(AID.cpu, true)
		assertExists(AID.authSignIn, false)
	}

	/// The drawer's bottom row is always "who am I" (AIA-0536): Sign In while signed out, the
	/// account while signed in — never an empty slot. It vanishing after sign-in read as a context
	/// cut in manual testing, so both directions are pinned.
	func testDrawerBottomRow_followsTheSession() {
		launch(mockAuthGate: "ready")
		openDrawer()
		assertExists(AID.drawerAccount, true)
		assertExists(AID.drawerSignIn, false)
	}

	func testDrawerBottomRow_offersSignInWhileSignedOut() {
		launch(mockAuthGate: "signedOut")
		openDrawer()
		assertExists(AID.drawerSignIn, true)
		assertExists(AID.drawerAccount, false)
	}

	/// Offline, the account must stay *visible* — signed in and unverifiable is a state to show,
	/// not to hide (an empty slot reads as broken, which is exactly how manual testing found it).
	/// Inert rather than absent: sign-in would fail with no network, and Clerk cannot render the
	/// profile, so neither actionable row appears — but the indicator does.
	func testOffline_drawerShowsTheAccountAsUnreachable() {
		launch(mockAuthGate: "offline")
		openDrawer()
		assertExists(AID.drawerAccountOffline, true)
		assertExists(AID.drawerAccount, false)
		assertExists(AID.drawerSignIn, false)
	}

	func testOffline_settingsShowsTheAccountAsUnreachable() {
		launch(mockAuthGate: "offline")
		openSettings()
		// The account section sits deep in the Form and SwiftUI creates rows lazily — an
		// off-screen row does not exist in the accessibility tree until scrolled to.
		XCTAssertTrue(scrollTo(AID.settingsAccountOffline), "account-offline row missing from Settings")
		assertExists(AID.settingsSignIn, false)
	}
}
