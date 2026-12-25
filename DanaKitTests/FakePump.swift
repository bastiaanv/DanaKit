import CoreBluetooth
@testable import DanaKit
import Foundation
import LoopKit

/// A pump with a clock and a history, which answers the commands of the pump manager.
///
/// The app's own boluses, suspends and resumes end up in the history too, like on a real pump.
/// Bolus records only have the minute in which the bolus ended, the other records also have seconds.
///
/// It is not known if a pump compares the start date of a history request with whole minutes or with seconds.
/// Here, a record is only returned when its date is later than the requested date
final class FakePump: NSObject, BluetoothManager, @unchecked Sendable {
    enum HistoryFailure: CaseIterable {
        /// The pump does not accept history upload mode
        case uploadModeRejected
        /// The pump answers the history request with an error
        case requestRejected
        /// The pump does not answer the history request in time
        case requestTimeout
    }

    private struct Record {
        let date: Date
        let data: Data
    }

    private let lock = NSRecursiveLock()
    private var records: [Record] = []
    private var _clockOffset: TimeInterval = 0
    private var _historyFailure: HistoryFailure?
    private var _leavingUploadModeFails = false
    private var _commands: [String] = []
    private var _timeZoneDifference = 0

    /// The difference with the clock of the phone. Increase it to let time pass on the pump
    var clockOffset: TimeInterval {
        get { lock.withLock { _clockOffset } }
        set { lock.withLock { _clockOffset = newValue } }
    }

    var historyFailure: HistoryFailure? {
        get { lock.withLock { _historyFailure } }
        set { lock.withLock { _historyFailure = newValue } }
    }

    /// History upload mode cannot be turned off, after the history itself was read
    var leavingUploadModeFails: Bool {
        get { lock.withLock { _leavingUploadModeFails } }
        set { lock.withLock { _leavingUploadModeFails = newValue } }
    }

    /// The names of the commands the pump received
    var commands: [String] {
        lock.withLock { _commands }
    }

    /// How many hours the time zone of the pump is ahead of the phone
    var timeZoneDifference: Int {
        get { lock.withLock { _timeZoneDifference } }
        set { lock.withLock { _timeZoneDifference = newValue } }
    }

    /// The time on the pump, which has whole seconds
    var time: Date {
        Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + clockOffset).rounded(.down))
    }

    // MARK: - History

    func addBolus(units: Double, endedAt endDate: Date) {
        let minute = Date(timeIntervalSince1970: (endDate.timeIntervalSince1970 / 60).rounded(.down) * 60)
        let amount = UInt16((units * 100).rounded())

        // For a bolus, the byte with the seconds holds the minutes of the duration. That is 0 for a normal bolus
        addRecord(code: 0x02, date: minute, param8: 0x80, value: amount)
    }

    func addSuspend(at date: Date) {
        addRecord(code: 0x09, date: date, param8: 0x4F, value: 0)
    }

    func addResume(at date: Date) {
        addRecord(code: 0x09, date: date, param8: 0x00, value: 0)
    }

    private func addRecord(code: UInt8, date: Date, param8: UInt8, value: UInt16) {
        var data = Data([0xB2, 0x1F, code]) + Data(count: 6)
        data.addDate(at: 3, date: date)
        data.append(contentsOf: [param8, UInt8(value >> 8), UInt8(value & 0xFF)])

        lock.withLock { records.append(Record(date: date, data: data)) }
    }

    // MARK: - Commands

    func writeMessage(_ packet: DanaKitBasePacket) throws -> (any DanaParsePacketProtocol) {
        lock.withLock { _commands.append(packet.name) }

        switch packet {
        case is DanaGeneralSetHistoryUploadMode:
            let isTurnedOn = try packet.generate().first == 1
            if isTurnedOn, historyFailure == .uploadModeRejected {
                return answer(success: false)
            }
            if !isTurnedOn, leavingUploadModeFails {
                throw NSError(domain: "Timeout has been hit...", code: 0)
            }
            return answer(success: true)

        case is DanaHistoryAll:
            return try history(packet)

        case is DanaGeneralGetPumpTimeUtcWithTimezone:
            let offset = TimeZone.current.secondsFromGMT() / 3600 + timeZoneDifference
            return DanaParsePacket(
                success: true,
                rawData: Data(),
                data: PacketGeneralGetPumpTimeUtcWithTimezone(
                    time: time + .hours(Double(timeZoneDifference)),
                    date: time,
                    timezoneOffset: offset
                )
            )

        case is DanaBasalSetSuspendOn:
            addSuspend(at: time)
            return answer(success: true)

        case is DanaBasalSetSuspendOff:
            addResume(at: time)
            return answer(success: true)

        case is DanaGeneralGetUserOption:
            return answer(success: false)

        default:
            return answer(success: true)
        }
    }

    private func answer(success: Bool) -> any DanaParsePacketProtocol {
        DanaParsePacket<Data>(success: success, rawData: Data(), data: nil)
    }

    private func history(_ packet: DanaKitBasePacket) throws -> any DanaParsePacketProtocol {
        switch historyFailure {
        case .requestRejected:
            return answer(success: false)
        case .requestTimeout:
            throw NSError(domain: "Timeout has been hit...", code: 0)
        default:
            break
        }

        let from = try packet.generate().date(at: 0, true)
        // The newest record comes first
        let items = lock.withLock { records }
            .filter { $0.date > from }
            .sorted { $0.date > $1.date }
            .flatMap { packet.parse(data: $0.data, usingUtc: true).data as? [HistoryItem] ?? [] }
        return DanaParsePacket<[HistoryItem]>(success: true, rawData: Data(), data: items)
    }

    // MARK: - BluetoothManager

    var peripheral: CBPeripheral?
    var peripheralManager: PeripheralManager?
    let log = DanaLogger(category: "FakePump")
    var manager: CBCentralManager!
    let managerQueue = DispatchQueue(label: "FakePump")
    weak var pumpManager: DanaKitPumpManager?
    let isConnected = false
    var autoConnectUUID: String?
    var scanTimeout: DispatchWorkItem?
    var connectionCompletion: ((ConnectionResult) -> Void)?
    var devices: [DanaPumpScan] = []

    func disconnect(_: CBPeripheral, force _: Bool) {}
    func ensureConnected(_ completion: @escaping (ConnectionResult) -> Void, _: String) { completion(.success) }
    func centralManagerDidUpdateState(_: CBCentralManager) {}
}

/// Stores pump events with the same rules as Trio: an event is the same as a stored one when the identifier is
/// the same, or else the date and type. A final event never changes, and an event that is not final is removed
/// when the pump manager replaces the pending events without it.
///
/// Only touch `events` on the delegate queue
nonisolated final class FakeEventStore: PumpManagerDelegate, @unchecked Sendable {
    private(set) var events: [NewPumpEvent] = []

    func pumpManager(
        _: PumpManager,
        hasNewPumpEvents newEvents: [NewPumpEvent],
        lastReconciliation _: Date?,
        replacePendingEvents: Bool,
        completion: @escaping (Error?) -> Void
    ) {
        var reported = Set<Int>()
        for event in newEvents where event.dose != nil {
            let index = events.firstIndex { $0.raw == event.raw }
                ?? events.firstIndex { $0.date == event.date && $0.type == event.type }

            guard let index else {
                events.append(event)
                reported.insert(events.count - 1)
                continue
            }

            reported.insert(index)
            if events[index].dose?.isMutable == true {
                events[index] = event
            }
        }

        if replacePendingEvents {
            events = events.enumerated()
                .filter { reported.contains($0.offset) || $0.element.dose?.isMutable != true }
                .map(\.element)
        }
        completion(nil)
    }

    func pumpManager(
        _: PumpManager,
        didReadReservoirValue _: Double,
        at _: Date,
        completion _: @escaping (
            Result<(newValue: ReservoirValue, lastValue: ReservoirValue?, areStoredValuesContinuous: Bool), Error>
        ) -> Void
    ) {}

    func pumpManagerBLEHeartbeatDidFire(_: PumpManager) {}
    func pumpManagerMustProvideBLEHeartbeat(_: PumpManager) -> Bool { false }
    func pumpManagerWantsDeletion(_: PumpManager) async {}
    func pumpManagerPumpWasReplaced(_: PumpManager) {}
    func pumpManager(_: PumpManager, didUpdatePumpRecordsBasalProfileStartEvents _: Bool) {}
    func pumpManager(_: PumpManager, didError _: PumpManagerError) {}
    func pumpManager(_: PumpManager, didAdjustPumpClockBy _: TimeInterval) {}
    func pumpManagerDidUpdateState(_: PumpManager) {}
    func pumpManager(
        _: PumpManager,
        didRequestBasalRateScheduleChange _: BasalRateSchedule,
        completion _: @escaping (Error?) -> Void
    ) {}
    @MainActor func startDateToFilterNewPumpEvents(for _: PumpManager) -> Date { .distantPast }
    var detectedSystemTimeOffset: TimeInterval { 0 }
    @MainActor var automaticDosingEnabled: Bool { false }
    @MainActor var automatedTreatmentState: AutomatedTreatmentState? { nil }

    func pumpManager(_: PumpManager, didUpdate _: PumpManagerStatus, oldStatus _: PumpManagerStatus) {}

    func deviceManager(
        _: DeviceManager,
        logEventForDeviceIdentifier _: String?,
        type _: DeviceLogEntryType,
        message _: String,
        completion _: ((Error?) -> Void)?
    ) {}
    func deviceManagerControlDidBecomeReady(_: DeviceManager) {}

    @MainActor func issueAlert(_: Alert) async {}
    @MainActor func retractAlert(identifier _: Alert.Identifier) async {}
    func doesIssuedAlertExist(identifier _: Alert.Identifier) async throws -> Bool { false }
    func lookupAllUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
    func lookupAllUnacknowledgedUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
    func recordRetractedAlert(_: Alert, at _: Date) async throws {}
}
