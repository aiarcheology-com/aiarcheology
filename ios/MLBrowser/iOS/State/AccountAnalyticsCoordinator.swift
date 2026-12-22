//
//  AccountAnalyticsCoordinator.swift
//  AI Archeology
//
//  Cross-device analytics identity + funnel events (AIA-0437).
//

import Combine
import Foundation

@MainActor
final class AccountAnalyticsCoordinator {
	private let analytics: AnalyticsState
	private var observations: Set<AnyCancellable> = []
	init(
		analytics: AnalyticsState,
		authState: AuthState
	) {
		self.analytics = analytics

		// The value is taken from the sink, never re-read from `authState`. `@Published` fires on
		// `willSet`, so a sink that re-read the property would observe the value being replaced —
		// i.e. it would install the OUTGOING account (documented in `TargetingCoordinator`).
		//
		// Driven by the context rather than the raw identifier (AIA-0536): the identifier alone
		// cannot distinguish "signed out" from "still resolving", and consent needs to.
		authState.$effectiveContext
			.removeDuplicates()
			.sink { [weak self] context in self?.handleContextChange(context) }
			.store(in: &observations)
	}

	private func handleContextChange(_ context: EffectiveAuthContext) {
		// Always first, and always unconditional: the identity must be installed before any event is
		// handed over, or the event is attributed to whoever was signed in before (AIA-0437).
		// `AnalyticsState` decides for itself which contexts change attribution — that judgement is
		// not duplicated here (see `EffectiveAuthContext.isAttributionTransition`).
		analytics.updateAuthContext(context)

		if context.validatedAccount != nil {
			analytics.reportAccountSignedInIfNeeded()
		}
	}
}
