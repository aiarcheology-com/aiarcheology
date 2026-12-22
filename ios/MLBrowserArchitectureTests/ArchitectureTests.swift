//
//  ArchitectureTests.swift
//  MLBrowserArchitectureTests
//
//  Created by Agent on 2026-01-03.
//
//  Architectural linting rules using Harmonize.
//  These rules help maintain codebase consistency and architectural integrity.
//
//  IMPORTANT: These rules are guidelines, not unbreakable dogma.
//  If a rule conflicts with pragmatic design decisions, evaluate the trade-offs.
//  Document exceptions with clear reasoning when necessary.
//
//  All rules fail closed (AIA-0429): an unreadable file or an empty scan is a rule failure,
//  never a vacuous pass.
//

import Harmonize
import HarmonizeSemantics
import XCTest

/// Architectural rules for the MLBrowser codebase.
///
/// Rules are organized by concern:
/// 1. State Management - MainActor isolation for state objects
/// 2. Naming Conventions - Consistent naming patterns
/// 3. View Architecture - SwiftUI views as structs
/// 4. Code Organization - File location conventions
final class ArchitectureTests: XCTestCase {

    // MARK: - Helpers (source scanning)

    private struct ImportFinding: Hashable {
        let relativePath: String
        let lineNumber: Int
        let line: String
    }

    private struct PatternFinding: Hashable {
        let relativePath: String
        let lineNumber: Int
        let line: String
    }

    private static func repoRootURL() -> URL {
        // #filePath points to .../ios/MLBrowserArchitectureTests/ArchitectureTests.swift
        // Walk up to the repository root.
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MLBrowserArchitectureTests
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // repo root
    }

    private static func productionIOSRootURL() -> URL {
        repoRootURL().appendingPathComponent("ios/MLBrowser/iOS", isDirectory: true)
    }

    /// Semantic (Harmonize) scope aligned with the raw scans' root (`ios/MLBrowser/iOS`).
    ///
    /// `Harmonize.productionCode()` roots at `ios/.harmonize.yaml` and would scan all Swift
    /// under `ios/`, not just the production sources the raw scans cover.
    private static func semanticProductionCode() -> HarmonizeScope {
        Harmonize.on("MLBrowser/iOS")
    }

    private static func swiftFiles(under root: URL) -> [URL] {
        let fileManager = FileManager.default
        guard
            let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        else { return [] }

        var files: [URL] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "swift" else { continue }
            files.append(fileURL)
        }
        return files.sorted { $0.path < $1.path }
    }

    /// Fail closed: an empty scan means the production root moved or couldn't be enumerated,
    /// which must fail the calling rule rather than let it pass vacuously.
    private static func productionSwiftFiles(file: StaticString = #filePath, line: UInt = #line) -> [URL] {
        let root = productionIOSRootURL()
        let files = swiftFiles(under: root)
        XCTAssertFalse(
            files.isEmpty,
            "Scan found no Swift files under \(root.path) — the scan is broken, not clean.",
            file: file,
            line: line
        )
        return files
    }

    private static func relativePath(for fileURL: URL) -> String {
        let rootPath = repoRootURL().standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        if filePath.hasPrefix(rootPath + "/") {
            return String(filePath.dropFirst(rootPath.count + 1))
        }
        return fileURL.path
    }

    /// **Throws when the file can't be read** so the caller fails closed — a read error must
    /// never silently become "no offenders found".
    private static func readLines(of fileURL: URL) throws -> [String] {
        let data = try Data(contentsOf: fileURL)
        guard let contents = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func findImports(inLines lines: [String], relativePath: String, modules: Set<String>) -> [ImportFinding] {
        var findings: [ImportFinding] = []

        let declaration = #/^\s*(?:(?:@\w+(?:\([^)]*\))?|public|internal|fileprivate|private|package)\s+)*import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(\w+)/#
        for (idx, line) in lines.enumerated() {
            guard let match = line.firstMatch(of: declaration), modules.contains(String(match.1)) else { continue }
            findings.append(.init(relativePath: relativePath, lineNumber: idx + 1, line: line))
        }

        return findings
    }

    func testImportScanRecognizesDecoratedAndScopedImports() {
        let lines = [
            "@_exported import SwiftUI", "import struct SwiftUI.Color", "  import UIKit // views",
            "@preconcurrency import UIKit", "public import SwiftUI", "import SwiftUIExtras", "// import UIKit"
        ]
        let findings = Self.findImports(inLines: lines, relativePath: "Test.swift", modules: ["SwiftUI", "UIKit"])
        XCTAssertEqual(findings.map(\.lineNumber), [1, 2, 3, 4, 5])
    }

    private static func findLinesMatching(in fileURL: URL, regex pattern: String) throws -> [PatternFinding] {
        let lines = try readLines(of: fileURL)
        let relative = relativePath(for: fileURL)
        let regex = try NSRegularExpression(pattern: pattern)

        var findings: [PatternFinding] = []
        for (idx, line) in lines.enumerated() {
            let range = NSRange(location: 0, length: (line as NSString).length)
            if regex.firstMatch(in: line, options: [], range: range) != nil {
                findings.append(.init(relativePath: relative, lineNumber: idx + 1, line: line))
            }
        }

        return findings
    }

    /// Whole-file (not per-line) regex scan, so a call split across lines
    /// (`FindingScreenshotStore\n    .save(...)`, matched by the `\s*` in the pattern) can't slip
    /// through the way per-line matching would. **Throws when the file can't be read** so the caller
    /// fails closed — a read error must never silently become "no offenders found".
    private static func findMatchesInContents(of fileURL: URL, regex pattern: String) throws -> [PatternFinding] {
        let data = try Data(contentsOf: fileURL)
        guard let contents = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let relative = relativePath(for: fileURL)
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = contents as NSString
        var findings: [PatternFinding] = []
        for match in regex.matches(in: contents, range: NSRange(location: 0, length: ns.length)) {
            let lineNumber = ns.substring(to: match.range.location).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            let lineText = ns.substring(with: ns.lineRange(for: NSRange(location: match.range.location, length: 0)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            findings.append(.init(relativePath: relative, lineNumber: lineNumber, line: lineText))
        }
        return findings
    }

    /// One `LoggingPolicy.<method>(…)` call site: where it is, and the argument text it passes.
    private struct LoggingPolicyCall {
        let finding: PatternFinding
        let arguments: String
    }

    /// Matches a whole `LoggingPolicy.<method>(…)` call, capturing its parenthesised argument
    /// text in group 1. Parentheses are balanced three levels deep — enough for a string
    /// interpolation containing a nested call — which is what keeps the capture confined to one
    /// call: a flat window would either stop short of a wrapped call or run on into the next
    /// statement. `\w+` covers every level (`debug`/`info`/`warning`/`error`/…), because the
    /// invariant is about what is handed to the logger, not which severity it is handed at.
    private static let loggingPolicyCallPattern =
        #"LoggingPolicy\s*\.\s*\w+\s*(\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\))"#

    /// Every `LoggingPolicy.<method>(…)` call in the file, paired with its argument text, so a
    /// caller can test what a call *passes* rather than merely that a token appears nearby.
    /// Matching against the captured arguments is what sees a value inside `\(…)` interpolation
    /// — the way an identifier actually reaches a log line.
    ///
    /// **Throws when the file can't be read** so the caller fails closed — a read error must
    /// never silently become "no offenders found".
    private static func findLoggingPolicyCalls(of fileURL: URL) throws -> [LoggingPolicyCall] {
        let data = try Data(contentsOf: fileURL)
        guard let contents = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        let relative = relativePath(for: fileURL)
        let regex = try NSRegularExpression(pattern: loggingPolicyCallPattern)
        let ns = contents as NSString

        var calls: [LoggingPolicyCall] = []
        for match in regex.matches(in: contents, range: NSRange(location: 0, length: ns.length)) {
            let argumentsRange = match.range(at: 1)
            guard argumentsRange.location != NSNotFound else { continue }
            let lineNumber = ns.substring(to: match.range.location).reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            let lineText = ns.substring(with: ns.lineRange(for: NSRange(location: match.range.location, length: 0)))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            calls.append(
                .init(
                    finding: .init(relativePath: relative, lineNumber: lineNumber, line: lineText),
                    arguments: ns.substring(with: argumentsRange)
                )
            )
        }
        return calls
    }

    /// True when the declaration at `declarationIndex` carries `@MainActor` — on the declaration
    /// line itself, or on attribute lines directly above it (skipping comments and blank lines,
    /// stopping at any other code line so a preceding declaration's attributes are never blamed).
    private static func declarationIsMainActor(lines: [String], declarationIndex: Int) -> Bool {
        if lines[declarationIndex].contains("@MainActor") { return true }
        var index = declarationIndex - 1
        while index >= 0 {
            let trimmed = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("//") {
                index -= 1
                continue
            }
            guard trimmed.hasPrefix("@") else { break }
            if trimmed.contains("@MainActor") { return true }
            index -= 1
        }
        return false
    }

    // MARK: - 1. State Management Rules

    /// State objects that hold UI state should be @MainActor to ensure thread-safe UI updates.
    ///
    /// **Rationale**: State objects publish changes that drive UI updates. MainActor isolation
    /// prevents data races and ensures all mutations happen on the main thread.
    ///
    /// **Exceptions**: Consider if a "State" class is intentionally designed for background
    /// operations—in that case, rename it to avoid the "State" suffix.
    func testStateObjectsAreMainActor() {
        let stateClasses = Self.semanticProductionCode().classes()
            .withSuffix("State")

        stateClasses.assertTrue(
            message: """
                State objects should be @MainActor for thread-safe UI updates.
                If this is intentional, consider renaming to avoid 'State' suffix.
                See AGENTS.md section 4 (Concurrency & Threading).
                """
        ) { declaration in
            declaration.attributes.contains { $0.name == "MainActor" }
        }
    }

    // MARK: - 2. Naming Convention Rules

    /// Services should NOT be isolated to MainActor (they can be actors, structs, or classes).
    ///
    /// **Rationale**: Services often do heavy work (networking, file I/O, ML). They should not
    /// default to running on the main actor.
    ///
    /// Implemented as a raw source scan because Harmonize has no `actor` declaration type, so a
    /// semantic query would miss `actor *Service`. The scan checks the declaration line itself and
    /// the attribute lines directly above it, so same-line attributes are caught and a preceding
    /// declaration's `@MainActor` is never blamed.
    func testServicesAreNotMainActor() throws {
        let files = Self.productionSwiftFiles()

        // A service type is any top-level actor/class/struct named *Service, allowing attributes
        // and access/final modifiers before the keyword (e.g. `@MainActor private final class FooService`).
        let serviceTypePattern = #"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|internal|private|fileprivate|open|final)\s+)*(?:actor|class|struct)\s+\w+Service\b"#
        let serviceTypeRegex = try NSRegularExpression(pattern: serviceTypePattern)

        var offenders: [String] = []

        for fileURL in files {
            let lines: [String]
            do {
                lines = try Self.readLines(of: fileURL)
            } catch {
                XCTFail("Service scan could not read \(Self.relativePath(for: fileURL)): \(error) — failing closed.")
                continue
            }

            for lineIndex in 0..<lines.count {
                let line = lines[lineIndex]
                let lineRange = NSRange(location: 0, length: (line as NSString).length)
                guard serviceTypeRegex.firstMatch(in: line, options: [], range: lineRange) != nil else { continue }

                if Self.declarationIsMainActor(lines: lines, declarationIndex: lineIndex) {
                    offenders.append("\(Self.relativePath(for: fileURL)):\(lineIndex + 1)")
                }
            }
        }

        XCTAssertTrue(
            offenders.isEmpty,
            """
            Service types should not be @MainActor (keep heavy work off the UI thread).
            Offenders:
            \(offenders.sorted().joined(separator: "\n"))

            If a type truly belongs on MainActor, consider renaming to avoid the 'Service' suffix.
            """
        )
    }

    /// ObservableObject classes should have descriptive suffixes indicating their role.
    ///
    /// **Rationale**: Clear naming helps developers understand a type's purpose.
    /// State objects, Managers, and Controllers are common ObservableObject patterns.
    func testObservableObjectsHaveDescriptiveSuffixes() {
        let allowedSuffixes = [
            "State", "Manager", "Controller", "Settings",
            "Drivers", "Model", "Coordinator", "Downloader", "Adjustment",
            "Renderer", "Download"  // Include project-specific patterns
        ]

        // Filter classes that inherit from ObservableObject
        let allClasses = Self.semanticProductionCode().classes()
        let observableClasses = allClasses.filter { classDecl in
            classDecl.inherits(from: "ObservableObject")
        }

        // Fail closed: this codebase has ObservableObjects; an empty result means the scan broke.
        XCTAssertFalse(
            observableClasses.isEmpty,
            "Expected ObservableObject classes in the codebase — an empty scan means the rule is broken, not clean."
        )

        observableClasses.assertTrue(
            message: """
                ObservableObject classes should have descriptive suffixes.
                Allowed: \(allowedSuffixes.joined(separator: ", "))
                This helps identify the class's architectural role.
                """
        ) { classDecl in
            allowedSuffixes.contains { suffix in
                classDecl.name.hasSuffix(suffix)
            }
        }
    }

    // MARK: - 3. View Architecture Rules

    /// SwiftUI Views should be structs, not classes.
    ///
    /// **Rationale**: SwiftUI is designed around value-type Views. Using structs enables
    /// SwiftUI's diffing algorithm to work efficiently and prevents reference-type issues.
    func testNoClassesNamedView() {
        // Check that no classes are named *View (views should be structs)
        let viewClasses = Self.semanticProductionCode().classes()
            .withSuffix("View")

        XCTAssertEqual(
            viewClasses.count, 0,
            """
            Found \(viewClasses.count) class(es) with 'View' suffix.
            SwiftUI Views should be structs, not classes.
            Classes named '*View' violate SwiftUI's value-type design.
            """
        )
    }

    /// Verify that View structs exist in the project.
    func testViewStructsExist() {
        let viewStructs = Self.semanticProductionCode().structs()
            .withSuffix("View")

        XCTAssertGreaterThan(
            viewStructs.count, 0,
            "Expected SwiftUI View structs in the codebase."
        )
    }

    // MARK: - 4. Code Organization Rules

    /// CoreData entity types should exist (avoid hardcoding a list of entity names, which freezes refactors).
    func testCoreDataEntityTypesExist() {
        let entityClasses = Self.semanticProductionCode().classes()
            .filter { $0.inherits(from: "NSManagedObject") }

        XCTAssertGreaterThan(
            entityClasses.count, 0,
            """
            Expected at least one CoreData entity type (NSManagedObject subclass).
            If you intentionally removed CoreData, remove/adjust this rule.
            """
        )
    }

    // MARK: - 5. Dependency Injection Rules

    /// DependencyContainer should be the single source for shared dependencies.
    ///
    /// **Rationale**: Centralizing dependency creation makes testing easier
    /// and prevents multiple instances of singletons.
    func testDependencyContainerExists() {
        let containers = Self.semanticProductionCode().classes()
            .withName("DependencyContainer")

        XCTAssertEqual(
            containers.count, 1,
            "Expected exactly one DependencyContainer class."
        )
    }

    // MARK: - 6. Protocol Conformance Rules

    /// The Driver protocol should exist exactly once (drivers implement it).
    func testDriverProtocolExists() {
        let driverProtocol = Self.semanticProductionCode().protocols()
            .withName("Driver")

        XCTAssertEqual(
            driverProtocol.count, 1,
            "Expected exactly one Driver protocol definition."
        )
    }

    /// DeepDriver protocol should exist for ML model drivers.
    func testDeepDriverProtocolExists() {
        let deepDriverProtocol = Self.semanticProductionCode().protocols()
            .withName("DeepDriver")

        XCTAssertEqual(
            deepDriverProtocol.count, 1,
            "Expected exactly one DeepDriver protocol definition."
        )
    }

    /// The support-log public key must be declared exactly once in the source `Info.plist`.
    ///
    /// A duplicate is silently survivable — Apple's parser keeps the **last** occurrence — right up
    /// until someone rotates the key, edits one copy, and ships a build whose advertised key id no
    /// longer matches the key actually used. The failure then looks like an unopenable archive with
    /// no explanation. This is not hypothetical: Xcode inserted exactly such a duplicate while
    /// AIA-0643 was being written, by alphabetising the file and adding its own sorted copy.
    func testSupportLogKeysAreDeclaredExactlyOnce() throws {
        let plistURL = Self.repoRootURL().appendingPathComponent("ios/MLBrowser-Info.plist")
        let text = try String(contentsOf: plistURL, encoding: .utf8)

        for key in ["SupportLogPublicKey", "SupportLogKeyID"] {
            let occurrences = text.components(separatedBy: "<key>\(key)</key>").count - 1
            XCTAssertEqual(
                occurrences, 1,
                "\(key) is declared \(occurrences) time(s) in ios/MLBrowser-Info.plist; exactly one "
                    + "is required, because a duplicate silently resolves to the last occurrence."
            )
        }
    }

    // MARK: - 7. Pragmatic Boundaries (guardrails)

    /// Avoid accidental proliferation of "global state" singletons.
    ///
    /// This rule is intentionally small: it doesn't ban singletons outright, it just makes them explicit.
    /// The allowlist is per-declaration (file + approved count), so adding a second singleton to an
    /// already-approved file still fails.
    func testOnlyApprovedSharedSingletonsExist() {
        let files = Self.productionSwiftFiles()

        // Approved singleton declarations: file -> number of approved `static let/var shared`.
        let approvedSingletonCounts: [String: Int] = [
            "ios/MLBrowser/iOS/State/DependencyContainer.swift": 1,  // the composition root itself
            "ios/MLBrowser/iOS/UI/EmailController.swift": 1,
            "ios/MLBrowser/iOS/Tools/Reporting/CrashReporter.swift": 1
        ]

        let sharedPattern = #"\bstatic\s+(?:let|var)\s+shared\b"#

        var offenders: [PatternFinding] = []
        for fileURL in files {
            let rel = Self.relativePath(for: fileURL)
            let findings: [PatternFinding]
            do {
                findings = try Self.findLinesMatching(in: fileURL, regex: sharedPattern)
            } catch {
                XCTFail("Singleton scan could not read \(rel): \(error) — failing closed.")
                continue
            }
            guard !findings.isEmpty else { continue }
            let approvedCount = approvedSingletonCounts[rel] ?? 0
            if findings.count > approvedCount {
                offenders.append(contentsOf: findings.dropFirst(approvedCount))
            }
        }

        if !offenders.isEmpty {
            let formatted = offenders
                .sorted { ($0.relativePath, $0.lineNumber) < ($1.relativePath, $1.lineNumber) }
                .map { "\($0.relativePath):\($0.lineNumber)  \($0.line.trimmingCharacters(in: .whitespaces))" }
                .joined(separator: "\n")

            XCTFail(
                """
                New `static shared` singletons should be rare and explicitly approved.
                Offenders:
                \(formatted)

                Prefer injecting dependencies via DependencyContainer (or explicit init params) to keep code testable.
                If this singleton is justified, add its declaration to the per-file counts in
                ArchitectureTests with a comment explaining why.
                """
            )
        }
    }

    // MARK: - Headless mode (AIA-0970, AIA-0991)

    /// Headless mode's command server must exist only in a Debug build against the development
    /// backend. Every file that imports the transport or HeadlessKitUI, starts a `HeadlessServer`
    /// or a `HeadlessServerView` (or `.headless`), or names an `NWListener` is wrapped whole in
    /// `#if DEBUG && AIA_BACKEND_ENV_development`, so neither a
    /// shipping build nor a Debug build against production can compile a listener into the app.
    /// Since AIA-0991 no build setting selects the mode; this wrap is the compile-time lock.
    func testHeadlessCommandServerExistsOnlyInDevelopmentDebugBuilds() {
        let guardLine = "#if DEBUG && AIA_BACKEND_ENV_development"
        var wrapped: [String] = []
        var offenders: [String] = []
        for fileURL in Self.productionSwiftFiles() {
            let relativePath = Self.relativePath(for: fileURL)
            let lines: [String]
            do {
                lines = try Self.readLines(of: fileURL)
            } catch {
                XCTFail("Headless transport scan could not read \(relativePath): \(error) — failing closed.")
                continue
            }
            let code = lines
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.isEmpty == false && $0.hasPrefix("//") == false }
            let usesTransport = code.contains { line in
                // `import HeadlessKitTransport`, `@_exported import …`, `import struct HeadlessKitTransport.X`;
                // the same for HeadlessKitUI, whose view owns the server (AIA-1007).
                let importsServer = line.contains("import ") && ["HeadlessKitTransport", "HeadlessKitUI"].contains { module in
                    line.hasSuffix(" \(module)") || line.contains(" \(module) ") || line.contains(" \(module).")
                }
                return importsServer || line.contains("NWListener") || line.contains("HeadlessServer(")
                    || line.contains("HeadlessServerView") || line.contains(".headless(") || line.contains(".headless {")
            }
            guard usesTransport else { continue }
            if Self.isWhollyGuarded(code, by: guardLine) {
                wrapped.append(relativePath)
            } else {
                offenders.append(relativePath)
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            """
            These files use the headless command server outside development Debug builds. Wrap the whole file in
            `\(guardLine)` … `#endif`, as `Headless/Entry/MLBrowserHeadless.swift` is:
            \(offenders.joined(separator: "\n"))
            """
        )
        // Fail closed: the headless entry uses the transport, so an empty result means the scan broke.
        XCTAssertFalse(wrapped.isEmpty, "No file uses the headless transport — the scan is broken, not clean.")
    }

    /// Whether every line of `code` sits inside one `guardLine` block: it opens the file, closes at the
    /// last line, and no `#else`/`#elseif` of it — nor a closing and reopening — lets code escape.
    private static func isWhollyGuarded(_ code: [String], by guardLine: String) -> Bool {
        guard code.first == guardLine, code.last?.hasPrefix("#endif") == true else { return false }
        var depth = 0
        for (index, line) in code.enumerated() {
            if line.hasPrefix("#if") {
                depth += 1
            } else if line.hasPrefix("#endif") {
                depth -= 1
                // Closing the outer block before the last line would leave the rest unguarded.
                if depth == 0, index != code.count - 1 { return false }
            } else if depth == 1, line.hasPrefix("#else") || line.hasPrefix("#elseif") {
                return false
            }
        }
        return depth == 0
    }

    /// Headless adapters describe screens over `AppState` and call its methods; they have no business
    /// with views. `Headless/Entry/` holds the SwiftUI app headless mode launches, and is exempt.
    func testHeadlessAdaptersDoNotImportUIFrameworks() {
        let root = Self.productionIOSRootURL().appendingPathComponent("Headless", isDirectory: true)
        let files = Self.swiftFiles(under: root).filter { Self.relativePath(for: $0).contains("/Headless/Entry/") == false }
        XCTAssertFalse(files.isEmpty, "No Swift files under \(root.path) outside Entry/ — the scan is broken, not clean.")
        var offenders: [ImportFinding] = []
        for fileURL in files {
            let relativePath = Self.relativePath(for: fileURL)
            do {
                let lines = try Self.readLines(of: fileURL)
                offenders += Self.findImports(inLines: lines, relativePath: relativePath, modules: ["SwiftUI", "UIKit", "HeadlessKitUI", "HeadlessKitUIKit", "HeadlessKitProbes"])
            } catch {
                XCTFail("Headless adapter scan could not read \(relativePath): \(error) — failing closed.")
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            """
            Headless adapters must not import SwiftUI, UIKit or HeadlessKit UI products — call the state objects the views call instead:
            \(offenders.map { "\($0.relativePath):\($0.lineNumber)  \($0.line)" }.joined(separator: "\n"))
            """
        )
    }

    /// Privacy invariant (AIA-0392): finding screenshots are written ONLY by `FindingRepository`,
    /// the single auditable on-device write path (images never leave the device except via explicit
    /// user export). Any other PRODUCTION caller of `FindingScreenshotStore.save` is an unreviewed
    /// image-persistence path and fails CI. Tests call it directly, but they live outside the
    /// production root scanned here, so they are not offenders.
    /// Launch-captured flags must be resolved through `LaunchCapturedFlags`, never read straight
    /// off the live snapshot (AIA-0513).
    ///
    /// `FeatureFlagsState` seeds synchronously and the ConfigCat SDK has not synced at composition
    /// time, so `featureFlagsState.snapshot.someFlag` in the composition root captures the compiled
    /// default on *every* launch and the dashboard is inert. That is how the payments kill switch
    /// was silently non-functional from AIA-0350. Unit tests cannot catch a regression here — they
    /// inject the resolved boolean — so this is a static guard on the shape of the code.
    ///
    /// Fails closed: it asserts the file was actually read, so a broken path fails rather than
    /// silently reporting zero offenders.
    func testCompositionRootResolvesLaunchCapturedFlagsThroughTheMirror() {
        let root = Self.repoRootURL()
            .appendingPathComponent("ios/MLBrowser/iOS/State/DependencyContainer.swift")
        guard let source = try? String(contentsOf: root, encoding: .utf8) else {
            return XCTFail("Could not read DependencyContainer.swift — the rule cannot fail closed")
        }
        XCTAssertTrue(source.contains("launchCapturedFlag("),
                      "The composition root should resolve launch-captured flags via launchCapturedFlag(_:)")

        // The only sanctioned direct read is inside the resolver itself, which passes the snapshot
        // to `LaunchCapturedFlags.resolve` as the no-mirror fallback.
        let offenders = source
            .components(separatedBy: .newlines)
            .enumerated()
            .filter { _, line in
                line.contains("featureFlagsState.snapshot.")
                    && !line.contains("//")
            }
            .map { index, line in "DependencyContainer.swift:\(index + 1): \(line.trimmingCharacters(in: .whitespaces))" }

        XCTAssertTrue(
            offenders.isEmpty,
            """
            A launch-captured flag is being read from the unsynced snapshot. Use \
            `launchCapturedFlag(_:)` instead, or the dashboard value will never take effect.
            See AIA-0513.
            Offenders:
            \(offenders.joined(separator: "\n"))
            """
        )
    }

    func testOnlyFindingRepositoryWritesScreenshots() {
        // Fail closed: an empty scan means the production root moved or couldn't be enumerated, which
        // would otherwise let this privacy invariant pass vacuously.
        let files = Self.productionSwiftFiles()

        let approvedFiles: Set<String> = [
            "ios/MLBrowser/iOS/State/FindingRepository.swift"
        ]

        // Match the write (`.save`) only — `.delete`/`.load`/`.sweepOrphans` are cleanup/reads, not egress.
        let writePattern = #"FindingScreenshotStore\s*\.\s*save\b"#

        var offenders: [PatternFinding] = []
        for fileURL in files {
            let rel = Self.relativePath(for: fileURL)
            let findings: [PatternFinding]
            do {
                // Whole-file scan (not per-line) so a call split across lines is still caught;
                // a read failure throws and fails the test rather than silently passing.
                findings = try Self.findMatchesInContents(of: fileURL, regex: writePattern)
            } catch {
                XCTFail("Privacy scan could not read \(rel): \(error) — failing closed.")
                continue
            }
            guard !findings.isEmpty else { continue }
            guard approvedFiles.contains(rel) else {
                offenders.append(contentsOf: findings)
                continue
            }
        }

        if !offenders.isEmpty {
            let formatted = offenders
                .sorted { ($0.relativePath, $0.lineNumber) < ($1.relativePath, $1.lineNumber) }
                .map { "\($0.relativePath):\($0.lineNumber)  \($0.line.trimmingCharacters(in: .whitespaces))" }
                .joined(separator: "\n")

            XCTFail(
                """
                Finding screenshots must be written only by FindingRepository (AIA-0392) — the single
                auditable on-device write path (images never leave the device except via explicit export).
                Unapproved FindingScreenshotStore.save call sites:
                \(formatted)

                Route the write through FindingRepository, or — if a new writer is genuinely justified —
                add its file to the allowlist here with a comment explaining the privacy review.
                """
            )
        }
    }

    /// Privacy invariant (AIA-0437): the raw Clerk account identifier is never passed to
    /// `LoggingPolicy`.
    ///
    /// This is an acceptance criterion, not a style preference. `LoggingPolicy.debug/info/warning/
    /// error` do not only write to OSLog — each one also forwards its message to Sentry as a
    /// breadcrumb (`Observability.recordBreadcrumb`), which is uploaded with any crash or error
    /// event. AIA-0437 requires that the raw identifier never reaches app logs, and puts linking
    /// analytics identity to Sentry explicitly out of scope; a single interpolated
    /// `\(accountIdentifier)` in a log line would do both at once, silently and retroactively.
    ///
    /// The account id may still be *used* — handed to the analytics transport, hashed into an
    /// `appAccountToken`, compared between refreshes. Only the logging edge is closed here, which
    /// is why the scan tests what a `LoggingPolicy` call passes rather than where the identifier
    /// appears.
    ///
    /// The allowlist is empty on purpose: there is no reviewed reason to log this value. Anything
    /// added to it needs a comment explaining the privacy review that approved it.
    func testAccountIdentifierIsNeverLogged() throws {
        // Fail closed: an empty scan means the production root moved or couldn't be enumerated, which
        // would otherwise let this privacy invariant pass vacuously.
        let files = Self.productionSwiftFiles()

        let approvedFiles: Set<String> = []

        // The raw account id as it is spelled at every point it can be read: the `AuthProviding`
        // property, and the Clerk SDK expressions it is derived from. `user?.id` is deliberately
        // loose — it catches `clerk.user?.id` and any other receiver as well.
        let identifierRegex = try NSRegularExpression(
            pattern: #"accountIdentifier|Clerk\s*\.\s*shared\s*\.\s*user\s*\?\s*\.\s*id|user\s*\?\s*\.\s*id"#
        )

        var offenders: [PatternFinding] = []
        var scannedCalls = 0
        for fileURL in files {
            let rel = Self.relativePath(for: fileURL)
            let calls: [LoggingPolicyCall]
            do {
                calls = try Self.findLoggingPolicyCalls(of: fileURL)
            } catch {
                XCTFail("Account-identifier log scan could not read \(rel): \(error) — failing closed.")
                continue
            }
            scannedCalls += calls.count
            guard approvedFiles.contains(rel) == false else { continue }
            for call in calls {
                let range = NSRange(location: 0, length: (call.arguments as NSString).length)
                guard identifierRegex.firstMatch(in: call.arguments, range: range) != nil else { continue }
                offenders.append(call.finding)
            }
        }

        // Second fail-closed guard, on the scan itself rather than the file list: the rule can only
        // report offenders among the calls it managed to parse, so a call regex that silently stopped
        // matching would make this pass with zero findings for entirely the wrong reason.
        XCTAssertGreaterThan(
            scannedCalls,
            0,
            "Found no LoggingPolicy call sites to inspect — the scan is broken, not clean."
        )

        if !offenders.isEmpty {
            let formatted = offenders
                .sorted { ($0.relativePath, $0.lineNumber) < ($1.relativePath, $1.lineNumber) }
                .map { "\($0.relativePath):\($0.lineNumber)  \($0.line.trimmingCharacters(in: .whitespaces))" }
                .joined(separator: "\n")

            XCTFail(
                """
                The raw Clerk account identifier must never be passed to LoggingPolicy (AIA-0437).
                LoggingPolicy.debug/info/warning/error forward the message to Sentry as a breadcrumb,
                so logging it would put the account id in crash reports — which the ticket rules out.
                Offending log call sites:
                \(formatted)

                Log something non-identifying instead (a state name, a bool, a count). If a call site
                is genuinely justified, add its file to the allowlist here with a comment explaining
                the privacy review that approved it.
                """
            )
        }
    }

    /// Type-based boundary: SwiftUI `View` types should not import CoreData directly.
    ///
    /// This stays refactor-friendly (works regardless of file/folder location).
    ///
    /// Ratchet mechanism (AIA-0429): `legacyOffenders` is the frozen debt list. A NEW offender
    /// fails immediately; cleaning a baseline file up also fails until it is removed from the
    /// baseline, so the list can only shrink. When it reaches empty, delete the baseline and let
    /// the rule enforce unconditionally.
    func testViewTypesAvoidCoreDataImports_Aspirational() throws {
        // AIA-0920: approved baseline correction for five existing dependencies exposed by
        // Xcode 27's explicit-import diagnostics. DownloadDetailView, DownloaderView,
        // ModelImportView, WebScreen and BrowsingHistoryView already used managedObjectContext
        // (and, except ModelImportView, FetchRequest). No persistence behavior was added.
        // These entries follow the same shrink-only ratchet as the original baseline.
        let legacyOffenders: Set<String> = [
            "ios/MLBrowser/iOS/UI/Catalog/CatalogBrowseView.swift",
            "ios/MLBrowser/iOS/UI/Downloder/DownloadDetailView.swift",
            "ios/MLBrowser/iOS/UI/Downloder/DownloaderView.swift",
            "ios/MLBrowser/iOS/UI/Drawer/DrawerContent.swift",
            "ios/MLBrowser/iOS/UI/FileImporter/ModelImportView.swift",
            "ios/MLBrowser/iOS/UI/Findings/FindingsListView.swift",
            "ios/MLBrowser/iOS/UI/Findings/SaveFindingSheet.swift",
            "ios/MLBrowser/iOS/UI/LocationSheetView.swift",
            "ios/MLBrowser/iOS/UI/Screens/WebScreen.swift",
            "ios/MLBrowser/iOS/UI/SettingsView/BrowsingHistoryView.swift"
        ]

        let files = Self.productionSwiftFiles()
        let viewTypeRegex = try NSRegularExpression(
            pattern: #"^\s*(?:public\s+)?(?:struct|class)\s+\w+\s*:\s*View\b"#,
            options: [.anchorsMatchLines]
        )

        var offenders: Set<String> = []

        for fileURL in files {
            let rel = Self.relativePath(for: fileURL)
            let lines: [String]
            do {
                lines = try Self.readLines(of: fileURL)
            } catch {
                XCTFail("View/CoreData scan could not read \(rel): \(error) — failing closed.")
                continue
            }
            guard !lines.isEmpty else { continue }

            let contents = lines.joined(separator: "\n")
            let contentsRange = NSRange(location: 0, length: (contents as NSString).length)
            guard viewTypeRegex.firstMatch(in: contents, options: [], range: contentsRange) != nil else { continue }

            if !Self.findImports(inLines: lines, relativePath: rel, modules: ["CoreData"]).isEmpty {
                offenders.insert(rel)
            }
        }

        let newOffenders = offenders.subtracting(legacyOffenders)
        XCTAssertTrue(
            newOffenders.isEmpty,
            """
            New View-type files importing CoreData (not in the legacy baseline):
            \(newOffenders.sorted().joined(separator: "\n"))

            Prefer: move CoreData queries into the state/persistence layer and pass results to views.
            """
        )

        let cleaned = legacyOffenders.subtracting(offenders)
        XCTAssertTrue(
            cleaned.isEmpty,
            """
            Baseline entries are now clean — remove them from legacyOffenders in this test to ratchet down:
            \(cleaned.sorted().joined(separator: "\n"))
            """
        )
    }

    /// Type-based boundary: `*State` types should avoid importing SwiftUI/UIKit.
    ///
    /// Long-term, this helps keep state testable and UI-framework-free.
    ///
    /// Ratchet mechanism (AIA-0429): same as `testViewTypesAvoidCoreDataImports_Aspirational` —
    /// the baseline only shrinks; new offenders fail immediately.
    func testStateTypesAvoidSwiftUIImports_Aspirational() throws {
        let legacyOffenders: Set<String> = [
            "ios/MLBrowser/iOS/State/Appstate.swift",
            "ios/MLBrowser/iOS/State/DeepState.swift",
            "ios/MLBrowser/iOS/UI/Tour/TourState.swift"
        ]

        let files = Self.productionSwiftFiles()
        let stateTypeRegex = try NSRegularExpression(
            pattern: #"^\s*(?:public\s+)?(?:final\s+)?(?:class|actor|struct)\s+\w+State\b"#,
            options: [.anchorsMatchLines]
        )

        var offenders: Set<String> = []

        for fileURL in files {
            let rel = Self.relativePath(for: fileURL)
            let lines: [String]
            do {
                lines = try Self.readLines(of: fileURL)
            } catch {
                XCTFail("State/SwiftUI scan could not read \(rel): \(error) — failing closed.")
                continue
            }
            guard !lines.isEmpty else { continue }

            let contents = lines.joined(separator: "\n")
            let contentsRange = NSRange(location: 0, length: (contents as NSString).length)
            guard stateTypeRegex.firstMatch(in: contents, options: [], range: contentsRange) != nil else { continue }

            if !Self.findImports(inLines: lines, relativePath: rel, modules: ["SwiftUI", "UIKit"]).isEmpty {
                offenders.insert(rel)
            }
        }

        let newOffenders = offenders.subtracting(legacyOffenders)
        XCTAssertTrue(
            newOffenders.isEmpty,
            """
            New `*State` type files importing SwiftUI/UIKit (not in the legacy baseline):
            \(newOffenders.sorted().joined(separator: "\n"))

            Prefer: move SwiftUI-only concerns (e.g. colors, images, property wrappers) to Views or small adapters.
            """
        )

        let cleaned = legacyOffenders.subtracting(offenders)
        XCTAssertTrue(
            cleaned.isEmpty,
            """
            Baseline entries are now clean — remove them from legacyOffenders in this test to ratchet down:
            \(cleaned.sorted().joined(separator: "\n"))
            """
        )
    }

    // MARK: - Passkey sign-in keeps its associated domains (AIA-0760)

    /// Both Clerk instances must stay listed as `webcredentials:` associated domains.
    ///
    /// **Why this needs a test at all.** Passkeys are a WebAuthn credential scoped to a relying
    /// party, and iOS will only hand one to an app that has proved it owns that domain. The proof is
    /// this entitlement plus the `apple-app-site-association` file each host serves. Nothing in the
    /// app references these strings, no compiler checks them, and no other test reads this file --
    /// so deleting a line here compiles, links, ships, and simply makes passkey sign-in stop working
    /// on one instance. That failure appears at sign-in on a real device, which is the most
    /// expensive place any of this could be discovered.
    ///
    /// **Both, not one.** The instances are configured separately (the same per-instance trap
    /// AIA-741 hit with webhooks), and a build picks between them at *build* time:
    /// `ClerkAuthProvider.publishableKey` returns the key for `BackendEnvironment`, which comes
    /// from `AIA_BACKEND_ENVIRONMENT` — `production` for Release, `development` for Debug, and
    /// either one for a Debug build using the `#if DEBUG` picker (AIA-0791). Both hosts must stay
    /// listed: dropping the dev host breaks passkey sign-in on every Debug and staging build, and
    /// dropping the production one breaks it for every shipped user.
    ///
    /// The hosts are written out rather than derived: the keys they belong to come from
    /// `Secrets.xcconfig`, which is deliberately not committed. A guard that reads a file the
    /// repository may not have would skip silently, and a silent skip is worse than no guard.
    func testEntitlementsKeepWebCredentialsForBothClerkInstances() throws {
        let entitlements = Self.repoRootURL()
            .appendingPathComponent("ios/MLBrowser/MLBrowser.entitlements", isDirectory: false)

        let data = try Data(contentsOf: entitlements)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)

        guard let dictionary = plist as? [String: Any] else {
            return XCTFail("\(entitlements.path) did not parse as a plist dictionary")
        }

        let key = "com.apple.developer.associated-domains"
        guard let domains = dictionary[key] as? [String] else {
            return XCTFail("\(key) is missing from the entitlements, or is not an array of strings")
        }

        // Fail closed: an empty array would satisfy every `contains` check below vacuously.
        XCTAssertFalse(domains.isEmpty, "\(key) is present but empty — the guard would pass vacuously")

        let required = [
            "webcredentials:clerk.aiarcheology.com",
            "webcredentials:advanced-tetra-5.clerk.accounts.dev"
        ]

        let missing = required.filter { domains.contains($0) == false }
        XCTAssertTrue(
            missing.isEmpty,
            """
            Passkey sign-in needs every Clerk instance listed as an associated domain, and these are \
            gone: \(missing.joined(separator: ", ")).
            Present: \(domains.joined(separator: ", ")).
            Removing one does not break the build — it breaks signing in with Face ID on that \
            instance, on a real device, and nowhere earlier.
            """
        )
    }

    // MARK: - The free-days confirmation cannot be bypassed (AIA-0623)

    /// Subscribing while the app-managed free window is still open forfeits whatever is left of it —
    /// the window and Apple's introductory trial do not stack, and the trial cannot be deferred. So a
    /// purchase started from an open window must pass through a confirmation first.
    ///
    /// **This rule exists because nothing else can check it.** The paywall's Subscribe button needs a
    /// real StoreKit `Product`, and `MockSubscriptionProvider` has none, so no UI test can render the
    /// button — let alone the dialog behind it. `PaywallPurchaseIntentTests` proves the decision is
    /// *correct*; only this proves it is *reached*. A unit test on an enum nothing calls passes
    /// forever.
    ///
    /// Four claims, each closing a different way the feature could ship dead:
    ///
    /// 1. **One purchase call site.** A second route to `SubscriptionState.purchase` is a route that
    ///    never sees the confirmation. Deliberately spelled as the receiver the app actually uses;
    ///    that is a real limitation (`state.purchase(…)` under another name would evade it), which is
    ///    why it is only one of the three and not the whole rule.
    /// 2. **The decision is consulted.** Deleting the `switch` in the button leaves every other test
    ///    in the suite green.
    /// 3. **The one live presentation is wired — at both ends.** `PaywallView.freeAccessDaysRemaining`
    ///    has no default, so the compiler forces every call site to answer; but the cheapest answer
    ///    that compiles is `{ nil }`, which ships the feature dead on the only path that can ever run
    ///    it. The Settings sheet is that path, and it is *two* hand-offs long: `DrawerContent` gives
    ///    the accessor to `SettingsForm` (claim 3), and `SettingsForm` gives it to the `PaywallView`
    ///    it presents (claim 4). Pinning only the first left the second free to answer `{ nil }` with
    ///    this test still green — found by review, not by the test, which is the whole argument for
    ///    checking both.
    func testThePurchasePathCannotBypassTheFreeDaysConfirmation() throws {
        // Fail closed: an empty scan means the production root moved, not that the rule is satisfied.
        let files = Self.productionSwiftFiles()

        var purchaseCallSites: [String] = []
        var paywallConsultsTheDecision = false
        var settingsRouteIsWired = false
        var settingsForwardsToThePaywall = false
        var sawPaywall = false
        var sawDrawer = false
        var sawSettings = false

        for fileURL in files {
            let rel = Self.relativePath(for: fileURL)
            let source: String
            do {
                source = try String(contentsOf: fileURL, encoding: .utf8)
            } catch {
                XCTFail("Free-days confirmation scan could not read \(rel): \(error) — failing closed.")
                continue
            }

            // Comments are dropped before every check below. Without that, this whole rule is
            // satisfiable by prose: a regression that deletes the `switch` but leaves the sentence
            // "…decided by `PaywallPurchaseIntent.resolve(…)`" in a doc comment would keep it green,
            // and the comments here are deliberately long.
            //
            // **Trailing comments too, not only whole-line ones.** Dropping whole lines alone left
            // `startPurchase(product) // PaywallPurchaseIntent.resolve( …` satisfying the check with
            // the call gone — a smaller hole than the one it closed, but the same hole. Line
            // comments only; a block-comment parser would be more machinery than the rule is worth.
            let code = source
                .components(separatedBy: .newlines)
                .enumerated()
                .filter { $0.element.trimmingCharacters(in: .whitespaces).hasPrefix("//") == false }
                .map { (offset: $0.offset, element: Self.strippingTrailingLineComment($0.element)) }

            for (offset, line) in code where line.contains("subscriptionState.purchase(") {
                purchaseCallSites.append("\(rel):\(offset + 1)")
            }

            let codeText = code.map(\.element).joined(separator: "\n")

            if rel.hasSuffix("UI/Subscription/PaywallView.swift") {
                sawPaywall = true
                paywallConsultsTheDecision = codeText.contains("PaywallPurchaseIntent.resolve(")
            }

            if rel.hasSuffix("UI/Drawer/DrawerContent.swift") {
                sawDrawer = true
                // The argument label AND the accessor, inside the same closure literal — not merely
                // both somewhere in the file. A bare `contains("windowDaysRemaining")` would be
                // satisfied by any unrelated mention while `freeAccessDaysRemaining: { nil }` sat at
                // the call site, which is exactly the dead-feature state this is here to catch.
                // `[^}]*` cannot cross the closing brace, so the two have to belong together.
                let wiring = try? NSRegularExpression(
                    pattern: #"freeAccessDaysRemaining:\s*\{[^}]*windowDaysRemaining"#
                )
                let range = NSRange(location: 0, length: (codeText as NSString).length)
                settingsRouteIsWired = wiring?.firstMatch(in: codeText, range: range) != nil
            }

            if rel.hasSuffix("UI/SettingsView/SettingsView.swift") {
                sawSettings = true
                // The second half of the same hand-off, and it was unguarded until Fable's review of
                // this branch found it. `DrawerContent` hands the accessor to `SettingsForm`; this is
                // where `SettingsForm` hands it on to the paywall it presents. Pinning only the first
                // link left `PaywallView(freeAccessDaysRemaining: { nil })` here compiling, killing
                // the confirmation on the *only* presentation that can reach it, with all four
                // assertions green — the precise dead-feature state the rule exists to catch.
                //
                // Inside the `PaywallView(` call, not merely somewhere in the file: `[^)]*` cannot
                // cross a closing paren, so the argument has to belong to that call. It pins the
                // identity forward specifically, so any other answer — a literal, a fresh closure —
                // fails and says so, rather than passing because it is *an* answer.
                let forwarding = try? NSRegularExpression(
                    pattern: #"PaywallView\([^)]*freeAccessDaysRemaining:\s*freeAccessDaysRemaining"#
                )
                let range = NSRange(location: 0, length: (codeText as NSString).length)
                settingsForwardsToThePaywall = forwarding?.firstMatch(in: codeText, range: range) != nil
            }
        }

        // Fail closed on the scan itself: if any of these files were renamed or moved, the flags
        // below would be false for the wrong reason, and the failure message would send a reader
        // hunting a bug that does not exist.
        XCTAssertTrue(sawPaywall, "PaywallView.swift was not found by the scan — the rule is broken, not violated.")
        XCTAssertTrue(sawDrawer, "DrawerContent.swift was not found by the scan — the rule is broken, not violated.")
        XCTAssertTrue(sawSettings, "SettingsView.swift was not found by the scan — the rule is broken, not violated.")

        // Asserted as a count plus a path, never against a list rebuilt from the findings: an
        // "expected" value derived from the actual one is satisfied by whatever it is handed.
        XCTAssertEqual(
            purchaseCallSites.count,
            1,
            """
            `SubscriptionState.purchase` must be called from exactly one place — `PaywallView`'s \
            `startPurchase(_:)`, which is reached only after `PaywallPurchaseIntent.resolve` has \
            decided whether the user's remaining free days need confirming first (AIA-0623).

            Found: \(purchaseCallSites.joined(separator: ", "))

            A second call site is a route that spends someone's free window without telling them. \
            Route the new path through `startPurchase(_:)` instead of calling `purchase` directly.
            """
        )

        XCTAssertTrue(
            purchaseCallSites.first?.hasPrefix("ios/MLBrowser/iOS/UI/Subscription/PaywallView.swift:") == true,
            """
            The one `SubscriptionState.purchase` call site has moved out of `PaywallView` \
            (AIA-0623): it is now at \(purchaseCallSites.first ?? "nowhere"). The confirmation lives \
            in `PaywallView`, so a purchase committed anywhere else does not pass through it.
            """
        )

        XCTAssertTrue(
            paywallConsultsTheDecision,
            """
            `PaywallView` no longer references `PaywallPurchaseIntent.resolve` (AIA-0623), so the \
            Subscribe button is committing money without asking whether an open free-access window \
            would be forfeited. `PaywallPurchaseIntentTests` cannot catch this: it tests the \
            decision, not whether anything calls it.
            """
        )

        XCTAssertTrue(
            settingsRouteIsWired,
            """
            `DrawerContent` no longer passes `freeAccess.windowDaysRemaining` into `SettingsForm` \
            (AIA-0623). The Settings sheet is the *only* presentation that can be reached while a \
            window is open, so without it `PaywallView.freeAccessDaysRemaining` always answers `nil`, \
            the confirmation never appears, and every other test in this suite still passes.
            """
        )

        XCTAssertTrue(
            settingsForwardsToThePaywall,
            """
            `SettingsForm` no longer forwards `freeAccessDaysRemaining` to the `PaywallView` it \
            presents (AIA-0623). That is the second half of the same hand-off: `DrawerContent` \
            supplies the accessor, and this is where it reaches the screen that spends the window. \
            Answering `{ nil }` here compiles — the non-defaulted parameter forces *an* answer, not \
            the right one — and ships the confirmation dead on the only path that can run it.
            """
        )
    }

    /// Everything on `line` up to its first line comment, ignoring `//` inside a string literal.
    ///
    /// Quote-aware rather than a plain cut at the first `//`, because production files carry URLs
    /// (`https://…`) that a plain cut would truncate. Truncation only ever *loses* code, so it fails
    /// closed — but it would fail on a line nobody is looking at, and a guard that cries wolf is one
    /// somebody eventually deletes.
    ///
    /// Deliberately not a Swift lexer: raw strings and multi-line literals can still end a line in
    /// the wrong state. Both mistakes drop code rather than keep comments, so the rule stays
    /// conservative in the direction that matters.
    private static func strippingTrailingLineComment(_ line: String) -> String {
        let characters = Array(line)
        var inString = false
        var escaped = false
        for index in characters.indices {
            let character = characters[index]
            if escaped {
                escaped = false
            } else if character == "\\", inString {
                escaped = true
            } else if character == "\"" {
                inString.toggle()
            } else if character == "/", inString == false,
                      index + 1 < characters.count, characters[index + 1] == "/" {
                return String(characters[..<index])
            }
        }
        return line
    }

    /// The findings Worker is chosen from the build-time environment and nothing else.
    ///
    /// **Why the unit tests do not cover this.** `BackendEnvironmentTests` pins the *mapping* --
    /// `.development` to the staging Worker, `.production` to the live one -- through an injected
    /// seam. That is the half that was never broken. AIA-0791 shipped with a correct mapping and a
    /// wrong **argument**: the Clerk key came from `AppEnvironment.isAppStoreDistribution` and the
    /// Worker from a `UserDefaults` value, so the two disagreed on every App-Store-classified build
    /// and every request came back 401. Hardcoding `.development` at a call site today fails no
    /// test in the suite. This is that test, and it has to be a source scan: the offending value
    /// would be a compile-time-valid `BackendEnvironment`.
    ///
    /// `FindingsCloudTransport.swift` is exempt because the mapping lives there and legitimately
    /// takes the environment as a parameter.
    func testFindingsWorkerIsChosenOnlyFromTheBuildTimeEnvironment() throws {
        let call = "FindingsCloudEndpoint.baseURL(for:"
        let onlyPermittedArgument = "BackendEnvironment.current"
        var callSiteCount = 0
        var offenders: [String] = []

        for fileURL in Self.productionSwiftFiles() {
            let relative = Self.relativePath(for: fileURL)
            guard relative.hasSuffix("Services/FindingsCloudTransport.swift") == false else { continue }

            for (index, rawLine) in try Self.readLines(of: fileURL).enumerated() {
                let line = Self.strippingTrailingLineComment(rawLine)
                guard let range = line.range(of: call) else { continue }
                callSiteCount += 1
                let argument = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
                guard argument.hasPrefix(onlyPermittedArgument) == false else { continue }
                offenders.append("\(relative):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }

        // Fail closed. Zero call sites means the API was renamed and this rule silently stopped
        // guarding anything -- which is worse than a rule that was never written.
        XCTAssertGreaterThan(
            callSiteCount,
            0,
            "No `\(call)` call sites found in production sources. The API was renamed or moved; update this rule rather than deleting it."
        )
        XCTAssertTrue(
            offenders.isEmpty,
            """
            The findings Worker must be chosen from `\(onlyPermittedArgument)` and nothing else \
            (AIA-0791). A second source of truth is how cloud sync died on every App Store build:
            \(offenders.joined(separator: "\n"))
            """
        )
    }
}
