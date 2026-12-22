import SwiftUI

/// Keep the browser mounted under Welcome and hide its controls from VoiceOver until Continue.
struct OnboardingView<Content: View>: View {
	let tour: TourState
	@ViewBuilder let content: () -> Content

	var body: some View {
		content()
			.accessibilityHidden(tour.isShowingIntroduction)
			.overlay {
				if tour.isShowingIntroduction {
					WelcomeView(continueAction: tour.continueIntroduction)
						.background(Color(uiColor: .systemBackground))
						.accessibilityAddTraits(.isModal)
						.transition(.opacity)
				}
			}
			.onAppear { tour.beginOnboarding() }
	}
}
