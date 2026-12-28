//
//  WelcomeView.swift
//  AI Archeology
//

import SwiftUI

struct WelcomeView: View {
	@Environment(\.colorScheme) private var colorScheme
	let continueAction: () -> Void

	var body: some View {
		GeometryReader { geometry in
			ScrollView {
				VStack(spacing: 24) {
					Spacer(minLength: 0)

					Image("AppLogo")
						.resizable()
						.scaledToFit()
						.frame(maxWidth: 120, maxHeight: 120)
						.accessibilityHidden(true)

					VStack(spacing: 8) {
						Text(L10n.Welcome.title)
							.font(.title).bold()
							.multilineTextAlignment(.center)
							// Wrap rather than truncate. English fits on one line, but "Willkommen
							// bei ML Browser" does not and rendered as "Willkommen bei ML Bro…" on
							// the first screen a new user sees (AIA-0572). The body below already
							// does this; the title needs the same treatment.
							.fixedSize(horizontal: false, vertical: true)

						Text(L10n.Welcome.introBody)
							.font(.body)
							.foregroundStyle(secondaryTextColor)
							.multilineTextAlignment(.center)
							.fixedSize(horizontal: false, vertical: true)
							.testability(Testability.Label.welcomeIntroBody)
					}
					.padding(.horizontal, 32)

					Spacer(minLength: 0)

					content
						.padding(.horizontal, 32)
						.padding(.bottom, 24)
				}
				// Allow scrolling in landscape and at large Dynamic Type sizes.
				.frame(maxWidth: 480)
				.frame(maxWidth: .infinity, minHeight: geometry.size.height)
			}
			.testability(Testability.View.welcomeContent)
		}
		.background(WelcomeBackground())
	}

	private var content: some View {
		Button(action: continueAction) {
			Text(L10n.Welcome.continueButton)
				.fontWeight(.bold)
				.frame(maxWidth: .infinity)
		}
		.buttonStyle(.borderedProminent)
		.tint(Color(Self.continueButtonColorName, bundle: .main))
		.controlSize(.large)
		.testability(Testability.Button.welcomeContinue)
	}

	private static let continueButtonColorName = "ContinueButton"

	/// The Light backdrop needs stronger contrast for explanatory copy, while Dark keeps the prior
	/// secondary style.
	private var secondaryTextColor: Color {
		colorScheme == .light ? Color(uiColor: .label).opacity(0.72) : .secondary
	}
}

/// The decorative layer behind Welcome.
///
/// The collage is deliberately one pre-composed image: the factory and traffic scenes overlap in
/// the asset itself, so every aspect-fill crop reads as labeling rather than two adjacent photos.
/// It stays out of VoiceOver and never handles touches. The foreground `ScrollView` above remains
/// safe-area-aware while this layer alone reaches the display edges.
private struct WelcomeBackground: View {
	@Environment(\.accessibilityReduceTransparency) private var reduceTransparency
	@Environment(\.colorScheme) private var colorScheme

	var body: some View {
		GeometryReader { geometry in
			ZStack {
				Color(uiColor: .systemBackground)

				if !reduceTransparency {
					Image(Self.imageName)
						.resizable()
						.interpolation(.high)
						.scaledToFill()
						.frame(width: geometry.size.width, height: geometry.size.height)
						// Preserve the collage's aspect ratio while shifting the rendered image upper-left.
						.scaleEffect(1.13, anchor: .bottomTrailing)
						.clipped()
						.opacity(imageOpacity)

					// Use fixed unit points, not semantic leading/trailing points: the visual requirement
					// is always top-left (0.0) to bottom-right (0.7), including right-to-left layouts.
					LinearGradient(
						colors: [
							Color(uiColor: .systemBackground).opacity(0),
							Color(uiColor: .systemBackground).opacity(0.7)
						],
						startPoint: UnitPoint(x: 0, y: 0),
						endPoint: UnitPoint(x: 1, y: 1)
					)
					.frame(width: geometry.size.width, height: geometry.size.height)
				}
			}
			.frame(width: geometry.size.width, height: geometry.size.height)
			.clipped()
		}
		.ignoresSafeArea()
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}

	/// Light appearance keeps the photo quieter against its light adaptive base; dark gets a
	/// slightly stronger image so the collage remains present. The required diagonal gradient is
	/// fixed independently at 0.0 to 0.7 in both appearances.
	private var imageOpacity: Double {
		colorScheme == .dark ? 0.34 : 0.30
	}

	private static let imageName = "WelcomeBackground"
}

#if DEBUG
#Preview("Welcome") {
	WelcomeView(continueAction: {})
}
#endif
