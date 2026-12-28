//
//  ClerkTheme+App.swift
//  AI Archeology
//
//  App-matched theme for Clerk's prebuilt screens.
//

import SwiftUI
import ClerkKit
import ClerkKitUI

extension ClerkTheme {
	/// Use the app theme on the contextual Clerk sheet.
	@MainActor
	static let app = ClerkTheme(
		colors: .init(
			primary: .green,                          // matches the app's green primary action
			background: Color(uiColor: .systemBackground),
			danger: .red,
			foreground: .primary,
			primaryForeground: .white                 // label/icon on the green primary button
		),
		design: .init(borderRadius: 10)               // ~iOS inset-grouped cell radius
	)
}
