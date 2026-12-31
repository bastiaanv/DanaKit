import CoreBluetooth
@testable import DanaKit
import Foundation
import LoopKit
import Testing

/// Answers every command with success, unless told otherwise. Reports itself as disconnected, so nothing touches CoreBluetooth
private final class FakeBluetoothManager: NSObject, BluetoothManager {
    var peripheral: CBPeripheral?
    var peripheralManager: PeripheralManager?
    let log = DanaLogger(category: "FakeBluetoothManager")
    var manager: CBCentralManager!
    let managerQueue = DispatchQueue(label: "FakeBluetoothManager")
    weak var pumpManager: DanaKitPumpManager?
    var isConnected: Bool { false }
    var autoConnectUUID: String?
    var scanTimeout: DispatchWorkItem?
    var connectionCompletion: ((ConnectionResult) -> Void)?
    var devices: [DanaPumpScan] = []

    var bolusResult: Result<Bool, Error> = .success(true)
    var history: [HistoryItem] = []
    var bolusCommands = 0
    var historyRequest: Data?

    func writeMessage(_ packet: DanaKitBasePacket) throws -> (any DanaParsePacketProtocol) {
        switch packet {
        case is DanaBolusStart:
            bolusCommands += 1
            let accepted = try bolusResult.get()
            return DanaParsePacket<String>(success: accepted, rawData: Data([0, 0, accepted ? 0 : 0x04]), data: nil)
        case is DanaHistoryAll:
            historyRequest = try packet.generate()
            return DanaParsePacket(success: true, rawData: Data(), data: history)
        default:
            return DanaParsePacket<String>(success: true, rawData: Data(), data: nil)
        }
    }

    func disconnect(_: CBPeripheral, force _: Bool) {}

    func ensureConnected(_ completion: @escaping (ConnectionResult) -> Void, _: String) {
        completion(.success)
    }

    func centralManagerDidUpdateState(_: CBCentralManager) {}
}

struct UnansweredBolusTests {
    private let bluetooth = FakeBluetoothManager()
    private let pumpManager: DanaKitPumpManager
    private let lastSync = Date(timeIntervalSince1970: 1_767_000_000)

    init() {
        var state = DanaKitPumpManagerState(basalSchedule: nil)
        state.lastStatusPumpDateTime = lastSync
        pumpManager = DanaKitPumpManager(state: state, bluetooth: bluetooth)
    }

    private func enactBolus(_ units: Double, doseId: UUID = UUID()) async -> PumpManagerError? {
        await withCheckedContinuation { continuation in
            pumpManager.enactBolus(doseId: doseId, units: units, activationType: .manualNoRecommendation) {
                continuation.resume(returning: $0)
            }
        }
    }

    private func sync() async {
        await withCheckedContinuation { continuation in
            pumpManager.syncPump { _ in continuation.resume() }
        }
    }

    private func historyBolus(_ units: Double) -> NewPumpEvent {
        let dose = DoseEntry.bolus(
            units: units,
            deliveredUnits: units,
            duration: 60,
            activationType: .manualNoRecommendation,
            insulinType: nil,
            startDate: Date.now,
            wasProgrammedByPumpUI: true
        )
        return NewPumpEvent.bolus(dose: dose, date: dose.startDate)
    }

    /// Restores the pending bolus as if it was given a while ago
    private func endPendingBolus() throws {
        var raw = try #require(pumpManager.state.bolusDose).rawValue
        raw["startDate"] = Date.now.addingTimeInterval(.minutes(-10))
        raw["expectedEndDate"] = Date.now.addingTimeInterval(.minutes(-9))
        pumpManager.state.bolusDose = UnfinalizedDose(rawValue: raw)
    }

    // The pump can have started the bolus: a failure would invite a second one, and it has to count as IOB
    @Test func noAnswerIsUncertainAndKeepsTheDose() async {
        bluetooth.bolusResult = .failure(DanaKitWriteError.noResponse)
        let doseId = UUID()

        guard case .uncertainDelivery? = await enactBolus(2, doseId: doseId) else {
            Issue.record("Expected uncertainDelivery")
            return
        }
        #expect(pumpManager.state.bolusDose?.value == 2)
        #expect(pumpManager.state.bolusDose?.doseId == doseId)
        #expect(pumpManager.state.bolusState == .noBolus)
    }

    @Test func notSentIsAFailure() async {
        bluetooth.bolusResult = .failure(NSError(domain: "No connected device", code: 0))

        guard case .connection? = await enactBolus(2) else {
            Issue.record("Expected connection")
            return
        }
        #expect(pumpManager.state.bolusDose == nil)
    }

    @Test func refusedIsAFailure() async {
        bluetooth.bolusResult = .success(false)

        guard case .deviceState? = await enactBolus(2) else {
            Issue.record("Expected deviceState")
            return
        }
        #expect(pumpManager.state.bolusDose == nil)
    }

    @Test func noSecondBolusWhileTheFirstIsUnanswered() async {
        bluetooth.bolusResult = .failure(DanaKitWriteError.noResponse)
        _ = await enactBolus(2)
        bluetooth.bolusResult = .success(true)

        guard case .deviceState? = await enactBolus(2) else {
            Issue.record("Expected deviceState")
            return
        }
        #expect(bluetooth.bolusCommands == 1)
    }

    @Test func unansweredPrimeIsNotADose() async {
        bluetooth.bolusResult = .failure(DanaKitWriteError.noResponse)
        let error = await withCheckedContinuation { continuation in
            pumpManager.enactPrime(unit: 0.3) { continuation.resume(returning: $0) }
        }
        #expect(error != nil)
        #expect(pumpManager.state.bolusDose == nil)
    }

    @Test func recordInTheHistoryBecomesTheDoseOnce() async throws {
        bluetooth.bolusResult = .failure(DanaKitWriteError.noResponse)
        let doseId = UUID()
        _ = await enactBolus(2, doseId: doseId)

        var events = [historyBolus(1), historyBolus(2)]
        pumpManager.settleUnansweredBolus(&events)

        let doses = events.compactMap(\.dose)
        #expect(doses.map(\.programmedUnits) == [1, 2])
        let dose = try #require(doses.last)
        #expect(dose.doseId == doseId)
        #expect(dose.deliveredUnits == 2)
        #expect(!dose.isMutable)
        #expect(pumpManager.state.bolusDose == nil)
    }

    @Test func staysPendingWhileItCanStillBeRunning() async {
        bluetooth.bolusResult = .failure(DanaKitWriteError.noResponse)
        _ = await enactBolus(2)

        await sync()
        #expect(pumpManager.state.hasUnansweredBolus)

        // The sync disconnects afterwards, which must not finish the dose either
        pumpManager.checkBolusDone()
        #expect(pumpManager.state.hasUnansweredBolus)
    }

    // History can miss it, e.g. with bolus syncing turned off. IOB can then be too high, but never too low
    @Test func withoutARecordItIsAssumedDeliveredOnceItHasEnded() async throws {
        bluetooth.bolusResult = .failure(DanaKitWriteError.noResponse)
        _ = await enactBolus(2)
        try endPendingBolus()

        var events = [historyBolus(1)]
        pumpManager.settleUnansweredBolus(&events)

        #expect(events.compactMap { $0.dose?.deliveredUnits } == [1, 2])
        #expect(pumpManager.state.bolusDose == nil)

        bluetooth.bolusResult = .success(true)
        #expect(await enactBolus(1) == nil)
    }

    // A suspend or resume in between moves the date that history is read from
    @Test func historyIsReadFromBeforeTheBolus() async throws {
        bluetooth.bolusResult = .failure(DanaKitWriteError.noResponse)
        _ = await enactBolus(2)
        pumpManager.state.lastStatusPumpDateTime = Date.now

        await sync()
        let expected = try DanaHistoryAll(options: PacketHistoryBase(from: lastSync, usingUtc: pumpManager.state.usingUtc))
            .generate()
        #expect(bluetooth.historyRequest == expected)
    }

    @Test func survivesARestart() async {
        bluetooth.bolusResult = .failure(DanaKitWriteError.noResponse)
        _ = await enactBolus(2)

        let restored = DanaKitPumpManagerState(rawValue: pumpManager.rawState)
        #expect(restored.hasUnansweredBolus)
        #expect(restored.bolusDose?.unansweredHistoryStart == lastSync)
    }
}
