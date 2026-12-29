import CoreBluetooth
@testable import DanaKit
import Foundation
import LoopKit
import Testing

struct HistorySyncTests {
    /// Suspend at 11:00:05 UTC and resume at 11:30:10 UTC on 2023-12-05, as the pump sends them
    private let suspendRecord = Data([0xB2, 0x0F, 0x09, 23, 12, 5, 11, 0, 5, 0x4F, 0x00, 0x00])
    private let resumeRecord = Data([0xB2, 0x0F, 0x09, 23, 12, 5, 11, 30, 10, 0x00, 0x00, 0x00])
    private let suspendDate = Date(timeIntervalSince1970: 1_701_774_005)
    private let resumeDate = Date(timeIntervalSince1970: 1_701_775_810)

    private func makePumpManager(history: [Data]) -> DanaKitPumpManager {
        var state = DanaKitPumpManagerState()
        state.hwModel = 0x09 // Dana-i, which keeps its history in UTC

        let pumpManager = DanaKitPumpManager(state: state)
        pumpManager.bluetooth = HistoryBluetoothManager(history: history)
        return pumpManager
    }

    /// All events in the history, also those that were read before
    private func readAllEvents(_ pumpManager: DanaKitPumpManager) throws -> [NewPumpEvent] {
        pumpManager.pumpEvents(from: try pumpManager.fetchHistory(from: Date(timeIntervalSince1970: 1_701_734_400)))
    }

    @Test func suspendAndResumeInOneSyncKeepPumpDates() throws {
        let events = try readAllEvents(makePumpManager(history: [suspendRecord, resumeRecord]))

        #expect(events.map(\.type) == [.suspend, .resume])
        #expect(events.map(\.date) == [suspendDate, resumeDate])
        #expect(events.map(\.dose?.startDate) == [suspendDate, resumeDate])
    }

    @Test func readingTheSameHistoryAgainGivesTheSameEvents() async throws {
        let pumpManager = makePumpManager(history: [suspendRecord, resumeRecord])

        let first = try readAllEvents(pumpManager)
        // The raw value holds whole seconds, so a date taken from the clock shows up after more than one
        try await Task.sleep(for: .seconds(1.1))
        let second = try readAllEvents(pumpManager)

        #expect(first.count == 2)
        #expect(Set(first.map(\.raw)).count == 2)
        #expect(first.map(\.raw) == second.map(\.raw))
    }

    /// An app bolus that starts in the first second of a minute can have the same amount and date as a pump bolus.
    /// The app sees events with the same raw value as one event, and would then skip the pump bolus
    @Test func pumpBolusIsNotTheSameEventAsAnAppBolus() throws {
        // 1 unit at 11:05 UTC. The byte with the seconds holds the minutes of the duration
        let bolusRecord = Data([0xB2, 0x1F, 0x02, 23, 12, 5, 11, 5, 0, 0x80, 0x00, 0x64])
        let pumpManager = makePumpManager(history: [bolusRecord])

        let pumpBolus = try #require(try readAllEvents(pumpManager).first)
        let pumpDose = try #require(pumpBolus.dose)
        let appDose = DoseEntry.bolus(
            units: 1,
            deliveredUnits: 1,
            duration: 0,
            activationType: .manualNoRecommendation,
            insulinType: nil,
            startDate: pumpDose.startDate.addingTimeInterval(0.5)
        )
        let appBolus = NewPumpEvent.bolus(dose: appDose, date: appDose.startDate)

        #expect(pumpBolus.type == .bolus)
        #expect(pumpDose.programmedUnits == appDose.programmedUnits)
        #expect(pumpBolus.raw != appBolus.raw)
        #expect(try readAllEvents(pumpManager).map(\.raw) == [pumpBolus.raw])
    }

    @Test func primeAndRefillEventsHaveTheirOwnRawValue() throws {
        // Records as a Dana-i sends them, with other dates and amounts. The prime of the tube has to be ignored
        let cannulaPrimeRecord = Data([0xB2, 0x1F, 0x04, 23, 12, 5, 11, 5, 37, 0x43, 0x00, 0x1E])
        let tubePrimeRecord = Data([0xB2, 0x1F, 0x04, 23, 12, 5, 11, 5, 32, 0x50, 0x03, 0xB6])
        let refillRecord = Data([0xB2, 0x1F, 0x05, 23, 12, 5, 11, 3, 24, 0x52, 0x61, 0xA8])
        let pumpManager = makePumpManager(history: [cannulaPrimeRecord, tubePrimeRecord, refillRecord])

        let events = try readAllEvents(pumpManager)

        #expect(events.map(\.type) == [
            .replaceComponent(componentType: .infusionSet),
            .prime,
            .rewind,
            .replaceComponent(componentType: .reservoir)
        ])
        #expect(Set(events.map(\.raw)).count == 4)
        #expect(try readAllEvents(pumpManager).map(\.raw) == events.map(\.raw))
    }
}

/// Answers a history request with fixed records and accepts every other command
private class HistoryBluetoothManager: NSObject, BluetoothManager {
    private let history: [Data]

    init(history: [Data]) {
        self.history = history
    }

    var peripheral: CBPeripheral?
    var peripheralManager: PeripheralManager?
    let log = DanaLogger(category: "HistoryBluetoothManager")
    var manager: CBCentralManager!
    let managerQueue = DispatchQueue(label: "HistoryBluetoothManager")
    weak var pumpManager: DanaKitPumpManager?
    let isConnected = false
    var autoConnectUUID: String?
    var scanTimeout: DispatchWorkItem?
    var connectionCompletion: ((ConnectionResult) -> Void)?
    var devices: [DanaPumpScan] = []

    func writeMessage(_ packet: DanaKitBasePacket) throws -> (any DanaParsePacketProtocol) {
        guard packet is DanaHistoryAll else {
            return DanaParsePacket<Data>(success: true, rawData: Data(), data: nil)
        }

        let items = history.flatMap { packet.parse(data: $0, usingUtc: true).data as? [HistoryItem] ?? [] }
        return DanaParsePacket<[HistoryItem]>(success: true, rawData: Data(), data: items)
    }

    func disconnect(_: CBPeripheral, force _: Bool) {}
    func ensureConnected(_ completion: @escaping (ConnectionResult) -> Void, _: String) { completion(.success) }
    func centralManagerDidUpdateState(_: CBCentralManager) {}
}
