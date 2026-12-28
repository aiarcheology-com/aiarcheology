//
//  AccountSession.swift
//  AI Archeology

import Foundation

@MainActor
final class AccountSession {
	// MARK: - Injected providers (owned by DependencyContainer).
	//
	// INVARIANT (AIA-0390): `init` stores injected refs ONLY — never touches a `lazy var` below.
	private let authProvider: AuthProviding
	// MARK: - Owned account feature state (lazy → forced on first access, exactly as before).
	// The **only** place the real connectivity monitor is built (AIA-0757). Constructing it here
	// rather than defaulting it inside `AuthState` is what keeps live network monitoring out of the
	// unit suite, which builds `AuthState(provider:)` many times over.
	lazy var authState = AuthState(
		provider: self.authProvider,
		connectivity: NWPathConnectivityMonitor()
	)

	init(authProvider: AuthProviding) {
		self.authProvider = authProvider
	}
}
