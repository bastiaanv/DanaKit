import CoreBluetooth
@testable import DanaKit
import Foundation
import LoopKit
import Testing

/// The pump has one basal rate per whole hour. The basal editor of an app can have smaller steps
struct ConvertBasalTests {
    private static func items(_ rates: [(minute: Double, rate: Double)]) -> [RepeatingScheduleValue<Double>] {
        rates.map { RepeatingScheduleValue(startTime: .minutes($0.minute), value: $0.rate) }
    }

    private static var halfHour: [RepeatingScheduleValue<Double>] {
        items([(0, 0.5), (30, 0.8), (360, 1.2)])
    }

    @Test func convertsAScheduleWithWholeHours() throws {
        let rates = try DanaKitPumpManagerState.convertBasal(Self.items([(0, 0.5), (60, 0.8), (1380, 1.2)]))

        #expect(rates == [0.5] + [Double](repeating: 0.8, count: 22) + [1.2])
    }

    /// Without this, the rate before the half hour was used for the rest of the day
    @Test func refusesAChangeAtHalfPast() {
        #expect(throws: (any Error).self) {
            try DanaKitPumpManagerState.convertBasal(Self.halfHour)
        }
    }

    @Test func refusesAScheduleThatDoesNotStartAtMidnight() {
        #expect(throws: (any Error).self) {
            try DanaKitPumpManagerState.convertBasal(Self.items([(60, 0.5)]))
        }
    }

    @Test func refusesAnEmptySchedule() {
        #expect(throws: (any Error).self) {
            try DanaKitPumpManagerState.convertBasal([])
        }
    }

    @Test func savingAChangeAtHalfPastSendsNothingToThePump() async throws {
        let pump = RecordingPump()
        let before = [Double](repeating: 0.6, count: 24)
        let pumpManager = DanaKitPumpManager(state: DanaKitPumpManagerState(basalSchedule: before))
        pumpManager.bluetooth = pump

        let errorMessage: String? = await withCheckedContinuation { continuation in
            pumpManager.syncBasalRateSchedule(items: Self.halfHour) { result in
                switch result {
                case .success:
                    continuation.resume(returning: nil)
                case let .failure(error):
                    continuation.resume(returning: error.localizedDescription)
                }
            }
        }

        #expect(errorMessage?.contains("whole hour") == true)
        #expect(pump.commands.isEmpty)
        #expect(pumpManager.state.basalSchedule == before)
    }
}

/// Accepts and records every command
private final class RecordingPump: NSObject, BluetoothManager, @unchecked Sendable {
    private(set) var commands: [String] = []

    func writeMessage(_ packet: DanaKitBasePacket) throws -> (any DanaParsePacketProtocol) {
        commands.append(packet.name)
        return DanaParsePacket<String>(success: true, rawData: Data(), data: nil)
    }

    func ensureConnected(_ completion: @escaping (ConnectionResult) -> Void, _: String) { completion(.success) }

    var peripheral: CBPeripheral?
    var peripheralManager: PeripheralManager?
    let log = DanaLogger(category: "RecordingPump")
    var manager: CBCentralManager!
    let managerQueue = DispatchQueue(label: "RecordingPump")
    weak var pumpManager: DanaKitPumpManager?
    let isConnected = false
    var autoConnectUUID: String?
    var scanTimeout: DispatchWorkItem?
    var connectionCompletion: ((ConnectionResult) -> Void)?
    var devices: [DanaPumpScan] = []

    func disconnect(_: CBPeripheral, force _: Bool) {}
    func centralManagerDidUpdateState(_: CBCentralManager) {}
}
