//
//  DeepStateTests.swift
//  AI ArcheologyTests
//
//  Created by AI Assistant on 20.11.25.
//

import XCTest
import Combine
@testable import ML_Browser

@MainActor
final class DeepStateTests: XCTestCase {
    
    var dataController: DataController!
    var deepState: DeepState!
    
    override func setUp() async throws {
        try await super.setUp()
        // Ensure initialization happens on the main actor to avoid crossing isolation.
        dataController = DataController(inMemory: true)
        deepState = DeepState(dataController: dataController)
    }
    
    override func tearDown() async throws {
        // Nil out main-actor state before calling super to keep isolation consistent
        deepState = nil
        dataController = nil
        try await super.tearDown()
    }
    
    func testCreateConfiguration() {
        let config = deepState.createConfiguration()
        XCTAssertNotNil(config)
        XCTAssertNotNil(config.entityId)
        
        let fetched = DeepConfiguration.select(config.entityId, in: dataController.container.viewContext)
        XCTAssertNotNil(fetched)
    }
    
    func testDeleteConfiguration() {
        let config = deepState.createConfiguration()
        let id = config.entityId
        
        deepState.deleteConfiguration(id)
        
        let fetched = DeepConfiguration.select(id, in: dataController.container.viewContext)
        XCTAssertNil(fetched)
    }
    
    func testDriverRegistrationOnEnable() async throws {
        // This test verifies that enabling a configuration triggers driver creation.
        // Since `DeepState` uses `createDriver` which creates real `Detector`/`Classificator`,
        // and those might try to load files, we might see failures if files don't exist.
        // However, `DeepState` handles errors gracefully.
        
        let config = deepState.createConfiguration()
        config.modelType = .detector
        config.enabled = false
        try DeepConfiguration.save(in: dataController.container.viewContext)
        
        // Expectation: Driver should NOT be registered yet
        XCTAssertTrue(deepState.drivers.detectors.isEmpty)
        
        // Set up async stream BEFORE triggering the action to avoid race conditions
        let errorStream = deepState.deepStateErrorPublisher
            .compactMap { $0 }
            .toAsyncStream()
        
        // Enable it - this triggers async driver loading via CoreData notification
        deepState.updateConfiguration(config.entityId) { configuration in
            configuration.enabled = true
        }
        
        // Use async/await to wait for the error to be published with timeout
        // The driver loading will fail because there's no model file in tests
        let error = await withTimeoutOrNil(seconds: 5) {
            for await error in errorStream {
                return error
            }
            return nil
        }
        
        // Verify that an error was published (driver loading failed as expected)
        XCTAssertNotNil(error, "Expected an error to be published when driver loading fails")
    }
    
    func testDriverSwapOnTypeChange() async throws {
        // AIA-0402: changing an already-loaded model's type must swap the driver (unregister the old
        // bucket, build+register the new), not just push params. Uses a real bundled demo model so
        // the rebuild actually loads — before the fix the detector stayed in `detectors` forever.
        guard Bundle.main.url(forResource: "AIArcheology", withExtension: "mlmodelc") != nil else {
            throw XCTSkip("Demo model not available in test bundle")
        }

        let config = deepState.createConfiguration()
        config.demo = true                                  // resolve the file from the app bundle
        config.file_ = URL(string: "AIArcheology.mlmodelc")
        config.modelType = .detector
        config.enabled = true
        try DeepConfiguration.save(in: dataController.container.viewContext)
        let id = config.entityId

        // Wait for the detector driver to load + register.
        try await pollUntil { self.deepState.drivers.detectors.contains { $0.id == id } }
        XCTAssertTrue(deepState.drivers.detectors.contains { $0.id == id },
                      "Detector should load and register for the enabled demo model")

        // Flip the type — triggers handleUpdatedConfigurations via the CoreData notification.
        deepState.updateConfiguration(id) { configuration in
            configuration.modelType = .classificator
        }

        // The stale detector must be removed and a classifier registered in its place.
        try await pollUntil {
            !self.deepState.drivers.detectors.contains { $0.id == id }
                && self.deepState.drivers.classificators.contains { $0.id == id }
        }
        XCTAssertFalse(deepState.drivers.detectors.contains { $0.id == id },
                       "Stale detector must be unregistered when the type changes to classify")
        XCTAssertTrue(deepState.drivers.classificators.contains { $0.id == id },
                      "A classifier driver must be registered after the type change")
    }

    func testDriverRegistrationAfterContainerReplacement_UsesReplacementContext() async throws {
        guard Bundle.main.url(forResource: "AIArcheology", withExtension: "mlmodelc") != nil else {
            throw XCTSkip("Demo model not available in test bundle")
        }

        let configurationID = UUID()
        try await dataController.replaceContainerForTesting { context in
            let config = DeepConfiguration.create(in: context)
            config.entityId = configurationID
            config.demo = true
            config.file_ = URL(string: "AIArcheology.mlmodelc")
            config.modelType = .detector
            config.enabled = false
            try DeepConfiguration.save(in: context)
        }

        // The disabled row must be observed and reconciled before enabling it. This excludes the
        // reconciliation path as an explanation for the eventual driver: only a notification from
        // the replacement context can register the driver after this point.
        try await pollUntil {
            self.deepState.reconciledContainerGenerationForTesting == self.dataController.containerGeneration
        }

        deepState.updateConfiguration(configurationID) { configuration in
            configuration.enabled = true
        }

        try await pollUntil { self.deepState.drivers.detectors.contains { $0.id == configurationID } }
        XCTAssertTrue(deepState.drivers.detectors.contains { $0.id == configurationID })
    }

    func testDriverRegistrationAfterContainerReplacement_ReconcilesExistingEnabledConfiguration() async throws {
        guard Bundle.main.url(forResource: "AIArcheology", withExtension: "mlmodelc") != nil else {
            throw XCTSkip("Demo model not available in test bundle")
        }

        let configurationID = UUID()
        try await dataController.replaceContainerForTesting { context in
            let config = DeepConfiguration.create(in: context)
            config.entityId = configurationID
            config.demo = true
            config.file_ = URL(string: "AIArcheology.mlmodelc")
            config.modelType = .detector
            config.enabled = true
            try DeepConfiguration.save(in: context)
        }

        // The enabled row was saved before `DeepState` could bind the new context, so a Core Data
        // change notification cannot load it. The ready-store reconciliation must do that work.
        try await pollUntil { self.deepState.drivers.detectors.contains { $0.id == configurationID } }
        XCTAssertEqual(deepState.drivers.detectors.filter { $0.id == configurationID }.count, 1)
    }

    func testDriverReloadsWhenComputeUnitChanges() async throws {
        guard Bundle.main.url(forResource: "AIArcheology", withExtension: "mlmodelc") != nil else {
            throw XCTSkip("Demo model not available in test bundle")
        }

        let config = deepState.createConfiguration()
        config.demo = true
        config.file_ = URL(string: "AIArcheology.mlmodelc")
        config.modelType = .detector
        config.enabled = true
        try DeepConfiguration.save(in: dataController.container.viewContext)
        let id = config.entityId

        try await pollUntil { self.deepState.drivers.detectors.contains { $0.id == id } }
        let originalDriver = try XCTUnwrap(deepState.drivers.detectors.first { $0.id == id })
        let originalIdentity = ObjectIdentifier(originalDriver as AnyObject)

        deepState.updateConfiguration(id) { configuration in
            configuration.computeUnit = .processorOnly
        }

        try await pollUntilAsync {
            guard let reloadedDriver = self.deepState.drivers.detectors.first(where: { $0.id == id }),
                  ObjectIdentifier(reloadedDriver as AnyObject) != originalIdentity
            else { return false }
            return await reloadedDriver.params.computeUnit == .processorOnly
        }
    }

    /// Polls `condition` on the MainActor until it holds or the timeout elapses.
    private func pollUntil(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        // Surface the timeout here rather than letting a later, less-specific assertion fail.
        XCTFail("pollUntil timed out after \(timeout)s waiting for condition")
    }

    private func pollUntilAsync(
        timeout: TimeInterval = 5,
        _ condition: @escaping @MainActor () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTFail("pollUntilAsync timed out after \(timeout)s waiting for condition")
    }

    // MARK: - setEnabled (AIA-0970): the drawer switch and the headless actions share it

    func testLoadFailureProbeOnlyObservesNewFailuresForItsModel() {
        let id = UUID()
        let unrelated = CocoaError(.fileReadUnknown)
        deepState.driverLoadFailures.send((id, unrelated))
        let probe = LoadFailureProbe(deep: deepState, id: id)
        deepState.driverLoadFailures.send((UUID(), unrelated))
        deepState.deepStateError = unrelated
        XCTAssertNil(probe.error)
        let expected = CocoaError(.fileReadCorruptFile)
        deepState.driverLoadFailures.send((id, expected))
        XCTAssertEqual(probe.error as? CocoaError, expected)
    }

    func testSetEnabled_leavesDetachedConfigurationUnchanged() throws {
        let entity = deepState.createConfiguration().entity
        let config = DeepConfiguration(entity: entity, insertInto: nil)
        config.modelType = .detector
        config.enabled = false
        XCTAssertEqual(try deepState.setEnabled(true, for: config), .unchanged)
        XCTAssertFalse(config.enabled)
    }

    func testSetEnabled_reportsTheChange_andSaves() throws {
        let config = deepState.createConfiguration()
        config.modelType = .detector
        config.enabled = false
        try DeepConfiguration.save(in: dataController.container.viewContext)

        XCTAssertEqual(try deepState.setEnabled(true, for: config), .turnedOn)
        XCTAssertEqual(try deepState.setEnabled(true, for: config), .unchanged)
        XCTAssertEqual(try deepState.setEnabled(false, for: config), .turnedOff)
        XCTAssertFalse(dataController.container.viewContext.hasChanges, "each change is saved")
    }

    func testSetEnabled_refusesAModelWithoutAType() throws {
        let config = deepState.createConfiguration()
        config.modelType = .invalid
        config.enabled = false
        try DeepConfiguration.save(in: dataController.container.viewContext)

        XCTAssertThrowsError(try deepState.setEnabled(true, for: config)) { error in
            XCTAssertEqual(error as? DeepState.EnableError, .invalidModelType)
        }
        XCTAssertFalse(config.enabled)
        XCTAssertEqual(try deepState.setEnabled(false, for: config), .unchanged, "switching it off stays allowed")
    }

    func testTemporaryConfigurationCleanup() {
        deepState.createTemportaryConfiguration()
        XCTAssertNotNil(deepState.newConfiguration)
        
        let config = deepState.newConfiguration!
        let configId = config.entityId
        config.lifeCycle = .draft // This makes shouldDeleteOnAbandon true
        
        deepState.cleanupTemporaryConfiguration()
        
        XCTAssertNil(deepState.newConfiguration)
        let fetched = DeepConfiguration.select(configId, in: dataController.container.viewContext)
        XCTAssertNil(fetched)
    }
}

// MARK: - Async Helpers for Tests

/// Thread-safe holder for AnyCancellable to bridge Combine → AsyncStream
private final class CancellableHolder: @unchecked Sendable {
    var cancellable: AnyCancellable?
    
    func cancel() {
        cancellable?.cancel()
        cancellable = nil
    }
}

private extension Publisher where Failure == Never, Output: Sendable {
    /// Converts a Combine Publisher to an AsyncStream for use with async/await.
    func toAsyncStream() -> AsyncStream<Output> {
        let holder = CancellableHolder()
        
        return AsyncStream { continuation in
            holder.cancellable = self.sink { value in
                continuation.yield(value)
            }
            
            continuation.onTermination = { @Sendable _ in
                holder.cancel()
            }
        }
    }
}

/// Executes an async operation with a timeout. Returns nil if timeout is reached.
private func withTimeoutOrNil<T: Sendable>(seconds: TimeInterval, operation: @Sendable @escaping () async -> T?) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask {
            await operation()
        }
        
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return nil
        }
        
        // Return the first completed result (either the operation or timeout)
        let result = await group.next()
        group.cancelAll()
        return result ?? nil
    }
}
