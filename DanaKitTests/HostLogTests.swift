@testable import DanaKit
import Foundation
import LoopKit
import Testing

@Suite struct PacketLogTests {
    @Test func aHandshakePacketIsLoggedWithoutItsKeys() {
        let decrypted = Data([0x02, 0x00, 0x4F, 0x4B, 0x00, 0x09, 0x00, 0x0A, 0xC1, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6])

        let lines = PeripheralManager.logLines(rawMessage: Data([0xD1, 0xD2, 0xD3]), decryptedData: decrypted)

        #expect(lines == ["Received handshake packet - OpCode: 0x00, 14 bytes"])
    }

    @Test func aHandshakePacketWithoutOpCodeIsLogged() {
        let lines = PeripheralManager.logLines(rawMessage: Data([0xD1]), decryptedData: Data([0x02]))

        #expect(lines == ["Received handshake packet - OpCode: none, 1 bytes"])
    }

    @Test func invalidDataIsOnlyLoggedAfterTheHandshake() {
        let data = Data([0xC1, 0xC2, 0xC3])

        #expect(PeripheralManager.logText(data, isConnectionFinished: false) == "3 bytes")
        #expect(PeripheralManager.logText(data, isConnectionFinished: true).lowercased() == "c1c2c3")
    }

    @Test func otherPacketsAreLoggedCompletely() {
        let lines = PeripheralManager.logLines(rawMessage: Data([0xD1, 0xD2, 0xD3]), decryptedData: Data([0xB2, 0x02, 0xC1]))

        #expect(lines.count == 2)
        #expect(lines.first?.lowercased().contains("d1d2d3") == true)
        #expect(lines.last?.lowercased().contains("b202c1") == true)
    }
}

@Suite struct OldLogFilesTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func write(_ names: [String]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in names {
            try Data("test".utf8).write(to: directory.appendingPathComponent(name))
        }
    }

    @Test func theOldFilesAndTheirFolderAreRemoved() throws {
        try write(["dana_log.txt", "dana_log_prev.txt"])

        OldLogFiles.remove(from: directory)

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func otherFilesAreKept() throws {
        try write(["dana_log.txt", "other.txt"])
        defer { try? FileManager.default.removeItem(at: directory) }

        OldLogFiles.remove(from: directory)

        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["other.txt"])
    }
}

/// Serialized, since all pump managers share one connection to the log of the host
@Suite(.serialized) struct HostLogTests {
    private let host = FakeHost()
    private let log = DanaLogger(category: "HostLogTests")

    private func makePumpManager(deviceName: String? = "ABC00000DE") -> DanaKitPumpManager {
        var state = DanaKitPumpManagerState()
        state.deviceName = deviceName
        return DanaKitPumpManager(state: state)
    }

    /// A failing expectation prints its values, which crashes for a pump manager
    private func isReleased(_ pumpManager: DanaKitPumpManager?) -> Bool {
        pumpManager == nil
    }

    @Test func linesReachTheHostWithLevelAndType() {
        let pumpManager = makePumpManager()
        pumpManager.pumpManagerDelegate = host

        log.debug("first", type: .send)
        log.info("second", type: .receive)
        log.warning("third", type: .connection)
        log.error("fourth", type: .error)

        let lines = host.lines(from: "HostLogTests.swift")
        #expect(lines.map(\.type) == [.send, .receive, .connection, .error])
        #expect(lines.map { $0.message.prefix(while: { $0 != " " }) } == ["[DEBUG]", "[INFO]", "[WARNING]", "[ERROR]"])
        #expect(lines.allSatisfy { $0.deviceIdentifier == "ABC00000DE" })
        pumpManager.pumpManagerDelegate = nil
    }

    /// The Bluetooth manager logs too, at any moment, so only the lines of the test itself are counted
    @Test func settingTheDelegateWritesOneStateSnapshot() {
        let pumpManager = makePumpManager()
        log.info("too early")
        #expect(host.lines.isEmpty)

        pumpManager.pumpManagerDelegate = host

        #expect(host.lines(containing: "State snapshot: ## DanaKitPumpManagerState").count == 1)

        pumpManager.pumpManagerDelegate = nil
        log.info("too late")
        #expect(host.lines(from: "HostLogTests.swift").isEmpty)
        #expect(host.lines(containing: "State snapshot").count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aLineCanBeLoggedDuringAStateChange() {
        let pumpManager = makePumpManager(deviceName: nil)
        pumpManager.pumpManagerDelegate = host

        // Reading `state` here is an exclusivity violation, which stops the test
        func change(_ state: inout DanaKitPumpManagerState) {
            state.deviceName = "ABC00000DE"
            log.info("during")
        }
        change(&pumpManager.state)
        log.info("after")

        #expect(host.lines(from: "HostLogTests.swift").map(\.deviceIdentifier) == [nil, "ABC00000DE"])
        pumpManager.pumpManagerDelegate = nil
    }

    @Test(.timeLimit(.minutes(1))) func theSnapshotCanBeWrittenDuringStateChanges() {
        let pumpManager = makePumpManager()

        // Long names, since short ones are stored in the string itself
        DispatchQueue.concurrentPerform(iterations: 4) { [host] thread in
            for i in 0 ..< 2000 {
                if thread == 0 {
                    pumpManager.pumpManagerDelegate = host
                } else {
                    pumpManager.state.deviceName = "a name that is stored on the heap \(thread) \(i)"
                }
            }
        }

        #expect(host.lines(containing: "State snapshot").count == 2000)
        pumpManager.pumpManagerDelegate = nil
    }

    @Test(.timeLimit(.minutes(1))) func theHostCanLogWhileItReceivesALine() {
        let pumpManager = makePumpManager()
        pumpManager.pumpManagerDelegate = host
        host.onLine = { [log] line in
            if line.message.contains("outer") {
                log.info("inner")
            }
        }

        log.info("outer")

        #expect(host.lines(from: "HostLogTests.swift").count == 2)
        pumpManager.pumpManagerDelegate = nil
    }

    @Test func aDeletedPumpManagerIsReleasedAndLogsNothing() async {
        weak var released: DanaKitPumpManager?
        do {
            let pumpManager = makePumpManager()
            released = pumpManager
            pumpManager.pumpManagerDelegate = host

            await pumpManager.delete()
            #expect(host.deletions == 1)

            log.info("after deletion")
            #expect(host.lines(from: "HostLogTests.swift").isEmpty)
        }
        #expect(isReleased(released))
    }

    @Test func aPumpManagerIsReleasedWithoutBeingDeleted() async {
        weak var released: DanaKitPumpManager?
        do {
            let pumpManager = makePumpManager()
            released = pumpManager
            pumpManager.pumpManagerDelegate = host
        }
        // The Bluetooth queue can still use it for a moment, since the Bluetooth manager reports its state at the start
        for _ in 0 ..< 200 where !isReleased(released) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(isReleased(released))

        log.info("nobody is attached")
        #expect(host.lines(from: "HostLogTests.swift").isEmpty)
    }

    @Test func deletingTheOldPumpManagerKeepsTheNewOneAttached() async {
        let old = makePumpManager(deviceName: "ABC00000DE")
        let new = makePumpManager(deviceName: "ABC00001DE")
        old.pumpManagerDelegate = host
        new.pumpManagerDelegate = host

        await old.delete()
        log.info("still here")

        #expect(host.lines(from: "HostLogTests.swift").map(\.deviceIdentifier) == ["ABC00001DE"])
        new.pumpManagerDelegate = nil
    }

    // MARK: - One line per event

    @Test func aCommandIsLoggedOnce() {
        let pumpManager = makePumpManager()
        pumpManager.pumpManagerDelegate = host

        // Stops before it needs a connection, since there is no basal schedule
        pumpManager.enactTempBasal(decisionId: nil, unitsPerHour: 1, for: .minutes(30)) { _ in }

        #expect(host.lines(containing: "Enact temp basal").map(\.type) == [.delegate])
        #expect(host.lines(containing: "Basal schedule is not available").map(\.type) == [.error])
        pumpManager.pumpManagerDelegate = nil
    }

    @Test func aFailedConnectionIsLoggedOnce() {
        let pumpManager = makePumpManager()
        pumpManager.pumpManagerDelegate = host

        pumpManager.bluetooth.ensureConnected { _ in }

        #expect(host.lines(containing: "Pump is not onboarded").map(\.type) == [.connection])
        pumpManager.pumpManagerDelegate = nil
    }

    @Test func errorsAreLoggedOnceAsAnError() {
        let pumpManager = makePumpManager()
        pumpManager.state.bolusDose = UnfinalizedDose(
            units: 1,
            duration: 12,
            activationType: .manualNoRecommendation,
            insulinType: nil
        )
        pumpManager.state.bolusState = .inProgress
        pumpManager.pumpManagerDelegate = host

        pumpManager.notifyBolusError()
        pumpManager.handlePumpDelegateError(method: "test", NSError(domain: "test", code: 0))

        #expect(host.lines(containing: "Error during bolus").map(\.type) == [.error])
        #expect(host.lines(containing: "Received pump delegate error").map(\.type) == [.error])
        pumpManager.pumpManagerDelegate = nil
    }

    @Test func everyLineHasTheNameOfThePumpAsIdentifier() {
        let pumpManager = makePumpManager()
        pumpManager.state.bleIdentifier = "00000000-0000-0000-0000-000000000000"
        pumpManager.pumpManagerDelegate = host

        pumpManager.enactTempBasal(decisionId: nil, unitsPerHour: 1, for: .minutes(30)) { _ in }
        pumpManager.handlePumpDelegateError(method: "test", NSError(domain: "test", code: 0))

        #expect(Set(host.lines.map(\.deviceIdentifier)) == ["ABC00000DE"])
        pumpManager.pumpManagerDelegate = nil
    }
}

/// Keeps the log lines like the device log of the host does
private nonisolated final class FakeHost: PumpManagerDelegate, @unchecked Sendable {
    struct Line {
        let deviceIdentifier: String?
        let type: DeviceLogEntryType
        let message: String
    }

    private let lock = NSLock()
    private var _lines: [Line] = []
    private(set) var deletions = 0
    var onLine: ((Line) -> Void)?

    var lines: [Line] { lock.withLock { _lines } }

    func lines(from file: String) -> [Line] {
        lines.filter { $0.message.contains("] \(file) - ") }
    }

    func lines(containing text: String) -> [Line] {
        lines.filter { $0.message.contains(text) }
    }

    func deviceManager(
        _: DeviceManager,
        logEventForDeviceIdentifier deviceIdentifier: String?,
        type: DeviceLogEntryType,
        message: String,
        completion: ((Error?) -> Void)?
    ) {
        let line = Line(deviceIdentifier: deviceIdentifier, type: type, message: message)
        lock.withLock { _lines.append(line) }
        onLine?(line)
        completion?(nil)
    }

    func pumpManagerWantsDeletion(_: PumpManager) async { deletions += 1 }

    func deviceManagerControlDidBecomeReady(_: DeviceManager) {}
    func deviceManager(_: DeviceManager, recordAnalyticsEvent _: String, properties _: [AnyHashable: Any]?) {}
    func pumpManagerBLEHeartbeatDidFire(_: PumpManager) {}
    func pumpManagerMustProvideBLEHeartbeat(_: PumpManager) -> Bool { false }
    func pumpManagerPumpWasReplaced(_: PumpManager) {}
    func pumpManager(_: PumpManager, didUpdatePumpRecordsBasalProfileStartEvents _: Bool) {}
    func pumpManager(_: PumpManager, didError _: PumpManagerError) {}
    func pumpManager(_: PumpManager, didAdjustPumpClockBy _: TimeInterval) {}
    func pumpManagerDidUpdateState(_: PumpManager) {}
    func pumpManager(_: PumpManager, didUpdate _: PumpManagerStatus, oldStatus _: PumpManagerStatus) {}
    func pumpManager(
        _: PumpManager,
        hasNewPumpEvents _: [NewPumpEvent],
        lastReconciliation _: Date?,
        replacePendingEvents _: Bool,
        completion _: @escaping (Error?) -> Void
    ) {}
    func pumpManager(
        _: PumpManager,
        didReadReservoirValue _: Double,
        at _: Date,
        completion _: @escaping (
            Result<(newValue: ReservoirValue, lastValue: ReservoirValue?, areStoredValuesContinuous: Bool), Error>
        ) -> Void
    ) {}
    func pumpManager(
        _: PumpManager,
        didRequestBasalRateScheduleChange _: BasalRateSchedule,
        completion _: @escaping (Error?) -> Void
    ) {}
    @MainActor func startDateToFilterNewPumpEvents(for _: PumpManager) -> Date { .distantPast }
    var detectedSystemTimeOffset: TimeInterval { 0 }
    @MainActor var automaticDosingEnabled: Bool { false }
    @MainActor var automatedTreatmentState: AutomatedTreatmentState? { nil }

    @MainActor func issueAlert(_: Alert) async {}
    @MainActor func retractAlert(identifier _: Alert.Identifier) async {}
    func doesIssuedAlertExist(identifier _: Alert.Identifier) async throws -> Bool { false }
    func lookupAllUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
    func lookupAllUnacknowledgedUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
    func recordRetractedAlert(_: Alert, at _: Date) async throws {}
}
