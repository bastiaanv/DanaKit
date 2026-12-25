@testable import DanaKit
import Foundation
import LoopKit
import Testing

/// Every event on the pump has to reach the app once, also when the app sends commands between two syncs.
/// All amounts and dates are made up
struct SkippedHistoryTests {
    // MARK: - Events on the pump before a command of the app

    @Test func pumpBolusBeforeAppBolus() async throws {
        let app = TestApp()
        app.pump.addBolus(units: 2.5, endedAt: app.pump.time - .minutes(5))

        try await app.startBolus(units: 1)
        try await app.finishBolus(units: 1)
        await app.sync()

        #expect(app.storedBoluses == [1, 2.5])
    }

    @Test func pumpBolusBeforeAppBolusIsDone() async throws {
        let app = TestApp()
        app.pump.addBolus(units: 2.5, endedAt: app.pump.time - .minutes(5))

        try await app.startBolus(units: 1)
        app.undoDateChange() // Only look at what the end of the bolus does
        try await app.finishBolus(units: 1)
        await app.sync()

        #expect(app.storedBoluses == [1, 2.5])
    }

    @Test func pumpBolusBeforeCancel() async throws {
        let app = TestApp()
        app.pump.addBolus(units: 2.5, endedAt: app.pump.time - .minutes(5))

        try await app.startBolus(units: 1)
        app.undoDateChange() // Only look at what the cancel does
        try await app.cancelBolus(deliveredUnits: 0.4)
        await app.sync()

        #expect(app.storedBoluses == [0.4, 2.5])
    }

    @Test func pumpBolusBeforeSuspend() async throws {
        let app = TestApp()
        app.pump.addBolus(units: 2.5, endedAt: app.pump.time - .minutes(5))

        try await app.suspend()
        await app.sync()

        #expect(app.storedBoluses == [2.5])
        #expect(app.storedCount(of: .suspend) == 1)
    }

    @Test func pumpBolusBeforeResume() async throws {
        let app = TestApp(isSuspended: true)
        app.pump.addBolus(units: 2.5, endedAt: app.pump.time - .minutes(5))

        try await app.resume()
        await app.sync()

        #expect(app.storedBoluses == [2.5])
        #expect(app.storedCount(of: .resume) == 1)
    }

    // MARK: - Failed history read

    @Test(arguments: FakePump.HistoryFailure.allCases) func pumpBolusAfterFailedRead(
        failure: FakePump.HistoryFailure
    ) async {
        let app = TestApp()
        app.pump.addBolus(units: 2.5, endedAt: app.pump.time - .minutes(5))

        app.pump.historyFailure = failure
        await app.sync()
        app.pump.historyFailure = nil
        await app.sync()

        #expect(app.storedBoluses == [2.5])
    }

    /// The records were received, so they should not be lost when only the command after it fails
    @Test func pumpBolusWhenLeavingUploadModeFails() async {
        let app = TestApp()
        app.pump.addBolus(units: 2.5, endedAt: app.pump.time - .minutes(5))

        app.pump.leavingUploadModeFails = true
        await app.sync()
        app.pump.leavingUploadModeFails = false
        await app.sync()

        #expect(app.storedBoluses == [2.5])
    }

    @Test func appBolusWhileHistoryCannotBeRead() async throws {
        let app = TestApp()
        app.pump.addBolus(units: 2.5, endedAt: app.pump.time - .minutes(5))

        app.pump.historyFailure = .requestTimeout
        try await app.startBolus(units: 1)
        try await app.finishBolus(units: 1)
        await app.sync()
        #expect(app.storedBoluses == [1])

        app.pump.historyFailure = nil
        await app.sync()
        #expect(app.storedBoluses == [1, 2.5])
    }

    // MARK: - The app's own events

    @Test func appBolusIsStoredOnce() async throws {
        let app = TestApp()

        try await app.startBolus(units: 1)
        try await app.finishBolus(units: 1)
        await app.sync()
        await app.sync()

        #expect(app.storedBoluses == [1])
    }

    @Test func cancelledAppBolusIsStoredOnce() async throws {
        let app = TestApp()

        try await app.startBolus(units: 1)
        try await app.cancelBolus(deliveredUnits: 0.4)
        await app.sync()
        await app.sync()

        #expect(app.storedBoluses == [0.4])
    }

    /// The app does not see the end of the bolus, and assumes that all of it was delivered
    @Test func appBolusIsStoredOnceAfterLostConnection() async throws {
        let app = TestApp()

        try await app.startBolus(units: 10)
        app.manager.checkBolusDone()
        app.pump.clockOffset += .minutes(3)
        app.pump.addBolus(units: 10, endedAt: app.pump.time - .minutes(1))
        await app.sync()

        #expect(app.storedBoluses == [10])
    }

    /// The app does not know how much was delivered, so it has to come from the history
    @Test func appBolusStoppedByAlarmComesFromHistory() async throws {
        let app = TestApp()

        try await app.startBolus(units: 10)
        app.manager.notifyBolusError()
        app.pump.clockOffset += .minutes(3)
        app.pump.addBolus(units: 4, endedAt: app.pump.time - .minutes(2))
        await app.sync()

        #expect(app.storedBoluses == [4])
    }

    /// The app fills the cannula with a bolus. That insulin does not go into the body
    @Test func primeIsNotStoredAsBolus() async throws {
        let app = TestApp()

        try await app.prime(units: 0.3)
        await app.sync()

        #expect(app.storedBoluses == [])
    }

    @Test func appSuspendAndResumeAreStoredOnce() async throws {
        let app = TestApp()
        app.pump.clockOffset = -10 // With equal clocks, both would get the same date and look like one event

        try await app.suspend()
        app.pump.clockOffset += .minutes(1)
        try await app.resume()
        await app.sync()
        await app.sync()

        #expect(app.storedCount(of: .suspend) == 1)
        #expect(app.storedCount(of: .resume) == 1)
    }

    // MARK: - The same amount from the app and the pump

    @Test func sameAmountInTheSameMinute() async throws {
        let app = TestApp()
        app.pump.addBolus(units: 1, endedAt: app.pump.time)

        try await app.startBolus(units: 1)
        try await app.finishBolus(units: 1)
        await app.sync()
        await app.sync()

        #expect(app.storedBoluses == [1, 1])
    }

    @Test func sameAmountOnThePumpAfterTheAppBolus() async throws {
        let app = TestApp()

        try await app.startBolus(units: 1)
        try await app.finishBolus(units: 1)
        await app.sync()

        app.pump.clockOffset += .minutes(2)
        app.pump.addBolus(units: 1, endedAt: app.pump.time)
        app.pump.clockOffset += .minutes(1)
        await app.sync()

        #expect(app.storedBoluses == [1, 1])
    }
}

/// A pump manager that is connected to a fake pump, and an app that stores its events.
/// The last sync was ten minutes ago
private final class TestApp: @unchecked Sendable {
    let pump = FakePump()
    let manager: DanaKitPumpManager
    private let store = FakeEventStore()
    private let queue = DispatchQueue(label: "SkippedHistoryTests")
    private let lastSync: Date

    init(isSuspended: Bool = false) {
        lastSync = pump.time - .minutes(10)

        var state = DanaKitPumpManagerState()
        state.hwModel = 0x09 // Dana-i, which keeps its history in UTC
        state.allowAutomaticTimeSync = false
        state.lastStatusDate = lastSync
        state.lastStatusPumpDateTime = lastSync
        if isSuspended {
            state.basalDeliveryOrdinal = .suspended
        }

        manager = DanaKitPumpManager(state: state)
        manager.bluetooth = pump
        manager.delegateQueue = queue
        manager.pumpManagerDelegate = store
    }

    /// The amounts of the stored boluses, from low to high
    var storedBoluses: [Double] {
        storedEvents
            .filter { $0.type == .bolus }
            .compactMap(\.dose)
            .map { $0.deliveredUnits ?? $0.programmedUnits }
            .sorted()
    }

    func storedCount(of type: PumpEventType) -> Int {
        storedEvents.filter { $0.type == type }.count
    }

    private var storedEvents: [NewPumpEvent] {
        queue.sync { store.events }
    }

    func sync() async {
        await withCheckedContinuation { continuation in
            manager.syncPump { _ in continuation.resume() }
        }
    }

    /// Puts the date of the last read back, as if the previous command did not change it
    func undoDateChange() {
        manager.state.lastStatusPumpDateTime = lastSync
    }

    func startBolus(units: Double) async throws {
        try await run { completion in
            self.manager.enactBolus(
                decisionId: nil,
                units: units,
                activationType: .manualNoRecommendation
            ) { completion($0) }
        }
    }

    func finishBolus(units: Double) async throws {
        pump.addBolus(units: units, endedAt: pump.time)
        manager.notifyBolusDone(deliveredUnits: units)
        try await waitForFinalBolus()
    }

    func cancelBolus(deliveredUnits: Double) async throws {
        manager.notifyBolusDidUpdate(deliveredUnits: deliveredUnits)
        pump.addBolus(units: deliveredUnits, endedAt: pump.time)

        try await run { completion in
            self.manager.cancelBolus { result in
                if case let .failure(error) = result {
                    completion(error)
                } else {
                    completion(nil)
                }
            }
        }
        try await waitForFinalBolus()
    }

    func prime(units: Double) async throws {
        try await run { completion in
            self.manager.enactPrime(unit: units) { completion($0) }
        }
        pump.addBolus(units: units, endedAt: pump.time)
        manager.notifyBolusDone(deliveredUnits: units)
        try await wait { self.manager.state.bolusState == .noBolus }
    }

    func suspend() async throws {
        try await run { self.manager.suspendDelivery(completion: $0) }
    }

    func resume() async throws {
        try await run { self.manager.resumeDelivery(completion: $0) }
    }

    private func run(_ command: (@escaping (Error?) -> Void) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            command { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func waitForFinalBolus() async throws {
        try await wait {
            let boluses = self.storedEvents.filter { $0.type == .bolus }
            return self.manager.state.bolusState == .noBolus && !boluses.isEmpty
                && boluses.allSatisfy { $0.dose?.isMutable == false }
        }
    }

    private struct NotReportedInTime: Error {}

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0 ..< 500 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NotReportedInTime()
    }
}
