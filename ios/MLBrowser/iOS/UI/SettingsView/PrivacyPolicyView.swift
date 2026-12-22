//
//  PrivacyPolicyView.swift
//  AI Archeology
//
//  Created by Vladimír Slavík on 14.12.23.
//

import SwiftUI
import WebKit

/// Display the bundled privacy policy offline and hand external links to the system browser.
struct PrivacyPolicyView: View {
	var htmlFileName: String

	var body: some View {
		if let url = Bundle.main.url(forResource: htmlFileName, withExtension: "html"),
		   let html = try? String(contentsOf: url, encoding: .utf8) {
			// The base URL is the document's own directory, so anything it ever references relatively
			// resolves. Nothing does today; it costs nothing and removes a trap from the next edit.
			BundledHTMLView(html: html, baseURL: url.deletingLastPathComponent())
		} else {
			ScrollView {
				Text(L10n.About.privacyNotAvailable)
					.padding()
			}
		}
	}
}

/// A `WKWebView` that renders one in-bundle HTML string and sends taps on links to the system.
private struct BundledHTMLView: UIViewRepresentable {
	let html: String
	let baseURL: URL

	func makeCoordinator() -> Coordinator { Coordinator() }

	func makeUIView(context: Context) -> WKWebView {
		let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
		webView.navigationDelegate = context.coordinator
		// Transparent, so the document's own background — white or black, per its
		// `prefers-color-scheme` block — is what shows, with no second background fighting it.
		webView.isOpaque = false
		webView.backgroundColor = .clear
		webView.scrollView.backgroundColor = .clear
		return webView
	}

	func updateUIView(_ webView: WKWebView, context: Context) {
		// Load once. `updateUIView` runs on every SwiftUI update, and reloading there would restart
		// the document — and throw away the reader's scroll position — each time an unrelated piece
		// of state changed while this sheet was open.
		guard context.coordinator.loadedHTML != html else { return }
		context.coordinator.loadedHTML = html
		webView.loadHTMLString(html, baseURL: baseURL)
	}

	final class Coordinator: NSObject, WKNavigationDelegate {
		var loadedHTML: String?

		/// Keeps the sheet on the policy and hands every tapped link to the system.
		///
		/// The document links out to Apple, Clerk, Sentry, TelemetryDeck and a `mailto:` address.
		/// Navigating those *inside* this sheet would turn a legal document into an unaccountable
		/// mini-browser with no address bar and no way back — and `mailto:` would simply fail.
		/// Only `.linkActivated` is cancelled, so the initial `loadHTMLString` still runs.
		///
		/// **`decisionHandler` must be `@MainActor @Sendable`, and that is not decoration.** Without
		/// them the signature only *nearly* matches the optional requirement, so it satisfies nothing
		/// and WebKit never calls it — the compiler said as much on every build ("nearly matches
		/// optional requirement"), and the effect was that every link above navigated inside this
		/// sheet, which is the exact outcome the paragraph above says must not happen (AIA-0634).
		func webView(
			_ webView: WKWebView,
			decidePolicyFor navigationAction: WKNavigationAction,
			decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
		) {
			guard navigationAction.navigationType == .linkActivated,
				  let url = navigationAction.request.url else {
				decisionHandler(.allow)
				return
			}
			decisionHandler(.cancel)
			Task { @MainActor in
				await UIApplication.shared.open(url)
			}
		}
	}
}
