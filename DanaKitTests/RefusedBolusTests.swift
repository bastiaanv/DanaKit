import CoreBluetooth
@testable import DanaKit
import Foundation
import LoopKit
import Testing

struct RefusedBolusTests {
    @Test func notPrimedIsReportedAsNotPrimed() async {
        let (error, pump) = await refusedBolus(answer: [0x10], errorState: 0x10)

        #expect(error == DanaKitPumpManagerError.pumpNotPrimed.localizedDescription)
        #expect(pump.sent == ["Bolus_Start", "General_GetInitialScreenInformation"])
    }

    @Test func maxBolusIsStillReportedAsMaxBolus() async {
        let (error, _) = await refusedBolus(answer: [0x10], errorState: 0x00)

        #expect(error == DanaKitPumpManagerError.bolusMaxViolation.localizedDescription)
    }

    @Test func withoutAStatusItStaysMaxBolus() async {
        let (error, _) = await refusedBolus(answer: [0x10], errorState: nil)

        #expect(error == DanaKitPumpManagerError.bolusMaxViolation.localizedDescription)
    }

    @Test func dailyMaxIsReportedAsDailyMax() async {
        let (error, _) = await refusedBolus(answer: [0x02], errorState: 0x02)

        #expect(error == DanaKitPumpManagerError.bolusInsulinLimitViolation.localizedDescription)
    }

    @Test func otherErrorsDoNotReadTheStatus() async {
        let (error, pump) = await refusedBolus(answer: [0x80], errorState: 0x10)

        #expect(error == DanaKitPumpManagerError.bolusInsulinLimitViolation.localizedDescription)
        #expect(pump.sent == ["Bolus_Start"])
    }

    @Test func danaI2HasItsOwnErrorForNotPrimed() async {
        let (error, pump) = await refusedBolus(answer: [0x10, 0x00], errorState: 0x00, hwModel: 0x0B)

        #expect(error == DanaKitPumpManagerError.pumpNotPrimed.localizedDescription)
        #expect(pump.sent == ["Bolus_Start"])
    }

    private func refusedBolus(answer: [UInt8], errorState: UInt8?, hwModel: UInt8 = 0x09) async -> (String?, RefusingPump) {
        var state = DanaKitPumpManagerState()
        state.hwModel = hwModel
        let pumpManager = DanaKitPumpManager(state: state)
        let pump = RefusingPump(answer: answer, errorState: errorState)
        pumpManager.bluetooth = pump

        let error = await withCheckedContinuation { continuation in
            pumpManager.enactBolus(decisionId: nil, units: 1, activationType: .manualNoRecommendation) {
                continuation.resume(returning: $0)
            }
        }
        #expect(pumpManager.state.bolusState == .noBolus)

        guard case let .deviceState(reason) = error else { return (nil, pump) }
        return (reason?.localizedDescription, pump)
    }
}

/// Refuses every bolus, and answers the status with the given error state or not at all
private class RefusingPump: NSObject, BluetoothManager {
    private let answer: [UInt8]
    private let errorState: UInt8?
    private(set) var sent: [String] = []

    init(answer: [UInt8], errorState: UInt8?) {
        self.answer = answer
        self.errorState = errorState
    }

    var peripheral: CBPeripheral?
    var peripheralManager: PeripheralManager?
    let log = DanaLogger(category: "RefusingPump")
    var manager: CBCentralManager!
    let managerQueue = DispatchQueue(label: "RefusingPump")
    weak var pumpManager: DanaKitPumpManager?
    let isConnected = false
    var autoConnectUUID: String?
    var scanTimeout: DispatchWorkItem?
    var connectionCompletion: ((ConnectionResult) -> Void)?
    var devices: [DanaPumpScan] = []

    func writeMessage(_ packet: DanaKitBasePacket) throws -> (any DanaParsePacketProtocol) {
        sent.append(packet.name)
        if packet is DanaBolusStart {
            return packet.parse(data: Data([0xB2, packet.opCode] + answer), usingUtc: true)
        }

        guard let errorState else {
            throw NSError(domain: "No answer", code: 0)
        }
        return packet.parse(data: Data([0xB2, packet.opCode] + [UInt8](repeating: 0, count: 15) + [errorState, 0]), usingUtc: true)
    }

    func disconnect(_: CBPeripheral, force _: Bool) {}
    func ensureConnected(_ completion: @escaping (ConnectionResult) -> Void, _: String) { completion(.success) }
    func centralManagerDidUpdateState(_: CBCentralManager) {}
}
