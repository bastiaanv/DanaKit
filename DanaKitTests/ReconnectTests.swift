import CoreBluetooth
@testable import DanaKit
import Foundation
import LoopKit
import Testing

struct ReconnectTests {
    private let deviceName = "ABC12345DE"
    private let characteristic = CBUUID(string: "FFF1")

    /// CoreBluetooth has no public way to create a peripheral, and one that is made like this cannot be released
    private func makePeripheral() throws -> CBPeripheral {
        let object = try #require(class_createInstance(CBPeripheral.self, 0) as AnyObject?)
        _ = Unmanaged.passRetained(object)
        let peripheral = try #require(object as? CBPeripheral)
        // iOS 18 cannot connect to a peripheral without an identifier
        peripheral.setValue(NSUUID(), forKey: "identifier")
        return peripheral
    }

    private func makePumpManager() throws -> (DanaKitPumpManager, InteractiveBluetoothManager) {
        var state = DanaKitPumpManagerState()
        state.deviceName = deviceName
        let pumpManager = DanaKitPumpManager(state: state)
        return (pumpManager, try #require(pumpManager.bluetooth as? InteractiveBluetoothManager))
    }

    /// A packet of the handshake, as the pump sends it
    private func handshakePacket(_ content: [UInt8]) -> Data {
        let encryption = DanaKitEncryption()
        let crc = encryption.generateCrc(buffer: Data(content), enhancedEncryption: 2, isEncryptionCommand: true)
        var packet = Data([0xA5, 0xA5, UInt8(content.count)] + content + [UInt8(crc >> 8), UInt8(crc & 0xFF), 0x5A, 0x5A])
        return encryption.encodePacketSerialNumber(buffer: &packet, deviceName: deviceName)
    }

    private func receive(_ packet: Data, _ connection: PeripheralManager, _ peripheral: CBPeripheral) {
        let value = CBMutableCharacteristic(type: characteristic, properties: .read, value: packet, permissions: .readable)
        connection.peripheral(peripheral, didUpdateValueFor: value, error: nil)
    }

    private func doHandshake(_ connection: PeripheralManager, _ peripheral: CBPeripheral) {
        let notify = CBMutableCharacteristic(type: characteristic, properties: .notify, value: nil, permissions: .readable)
        connection.peripheral(peripheral, didUpdateNotificationStateFor: notify, error: nil)
        // OK, a Dana-i and its keys
        receive(handshakePacket([0x02, 0x00, 0x4F, 0x4B, 0, 0x09, 0, 0x13] + Array("123456".utf8)), connection, peripheral)
        receive(handshakePacket([0x02, 0x01, 0x00]), connection, peripheral)
    }

    @Test func handshakeIsReadableWhenThePreviousConnectionWasNotClosed() throws {
        let (pumpManager, bluetooth) = try makePumpManager()
        let peripheral = try makePeripheral()
        pumpManager.state.isConnected = true

        let connection = PeripheralManager(peripheral, bluetooth, pumpManager) { _ in }
        doHandshake(connection, peripheral)

        #expect(connection.isConnectionFinished)
    }

    @Test func turningBluetoothOffEndsTheConnectionAndTheBolus() throws {
        let (pumpManager, bluetooth) = try makePumpManager()
        let peripheral = try makePeripheral()
        // Bluetooth is never on in the simulator
        try #require(bluetooth.manager.state != .poweredOn)
        bluetooth.peripheral = peripheral
        bluetooth.peripheralManager = PeripheralManager(peripheral, bluetooth, pumpManager) { _ in }
        pumpManager.state.isConnected = true
        pumpManager.state.bolusState = .inProgress
        pumpManager.state.bolusDose = UnfinalizedDose(
            units: 2,
            duration: 24,
            activationType: .manualNoRecommendation,
            insulinType: nil
        )

        bluetooth.managerQueue.sync { bluetooth.centralManagerDidUpdateState(bluetooth.manager) }

        #expect(!pumpManager.state.isConnected)
        #expect(bluetooth.peripheral == nil)
        #expect(bluetooth.peripheralManager == nil)
        #expect(pumpManager.state.bolusState == .noBolus)
        #expect(pumpManager.state.bolusDose == nil)
    }

    @Test(.timeLimit(.minutes(1))) func losingTheConnectionDuringTheHandshakeDoesNotBlockTheNextCommand() async throws {
        let (pumpManager, bluetooth) = try makePumpManager()
        let peripheral = try makePeripheral()
        bluetooth.peripheral = peripheral
        let start = Date.now

        let isFailure = await withCheckedContinuation { continuation in
            bluetooth.ensureConnected { result in
                if case .failure = result {
                    continuation.resume(returning: true)
                } else {
                    continuation.resume(returning: false)
                }
                return {}
            }
            bluetooth.managerQueue.sync {
                bluetooth.centralManager(bluetooth.manager, didConnect: peripheral)
                bluetooth.centralManager(bluetooth.manager, didDisconnectPeripheral: peripheral, error: nil)
            }
        }

        #expect(isFailure)
        // The timeout is 15 seconds
        #expect(Date.now.timeIntervalSince(start) < 10)
        // Reset right after the result is reported, on the main queue
        await MainActor.run {}
        #expect(!bluetooth.isConnecting)
        _ = pumpManager
    }

    @Test func disconnectAfterACommandIsNotReportedAsAFailure() async throws {
        let (pumpManager, bluetooth) = try makePumpManager()
        let peripheral = try makePeripheral()
        let connection = PeripheralManager(peripheral, bluetooth, pumpManager) { _ in }
        doHandshake(connection, peripheral)
        let results = Locked(wrappedValue: 0)
        bluetooth.peripheral = peripheral
        bluetooth.peripheralManager = connection
        // The next command is already waiting for its own connection
        bluetooth.isConnecting = true
        bluetooth.connectionCompletion = { _ in results.wrappedValue += 1 }

        bluetooth.managerQueue.sync {
            bluetooth.centralManager(bluetooth.manager, didDisconnectPeripheral: peripheral, error: nil)
        }
        await MainActor.run {}

        #expect(results.wrappedValue == 0)
    }
}
