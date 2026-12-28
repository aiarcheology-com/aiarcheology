//
//  FindingsEscapeHatch.swift
//  AI Archeology
//
//  The shared "take your findings with you" export step (AIA-0303/0402/0556).
//

import Foundation

/// Settings offers a ZIP before removal. Snapshot on the main actor and build the archive off it.
@MainActor
enum FindingsEscapeHatch {
	/// Snapshots every stored finding, builds the export ZIP off the MainActor, and returns its URL
	/// only once the confirmation dialog that triggered the export has had time to finish dismissing.
	///
	/// The wait is the reason this is not just `FindingExporter.makeZip`: a fast export (a single
	/// finding) finishes while the dialog is still going down, and presenting into a presenter that is
	/// mid-dismissal is a silent no-op that drops the share sheet entirely (AIA-0402). Returning late
	/// keeps that delay in one place instead of relying on each caller to remember it.
	static func makeShareableZip(from repository: FindingRepository) async throws -> URL {
		let snapshots = repository.allFindingSnapshots()
		let url = try await Task.detached(priority: .userInitiated) {
			try FindingExporter.makeZip(from: snapshots)
		}.value
		try? await Task.sleep(for: .milliseconds(500))
		return url
	}
}
