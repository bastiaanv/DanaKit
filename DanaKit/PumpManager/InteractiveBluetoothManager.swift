import CoreBluetooth
import Foundation
import LoopKit

class InteractiveBluetoothManager: NSObject, BluetoothManager {
    weak var pumpManager: DanaKitPumpManager?

    // The properties below are touched from the bluetooth queue, the main queue, the timeout task
    // and the thread issuing a command. Hence the locks
    @Locked var autoConnectUUID: String?
    @Locked var connectionCompletion: ((ConnectionResult) -> Void)?
    @Locked var devices: [DanaPumpScan] = []
    @Locked var isConnecting: Bool = false

    let log = DanaLogger(category: "InteractiveBluetoothManager")
    var manager: CBCentralManager!
    let managerQueue = DispatchQueue(label: "com.DanaKit.bluetoothManagerQueue", qos: .unspecified)
    var scanTimeout: DispatchWorkItem?
    var timoutCallback: DispatchWorkItem?

    @Locked var peripheral: CBPeripheral?
    @Locked var peripheralManager: PeripheralManager?

    public var isConnected: Bool {
        self.manager.state == .poweredOn && self.peripheral?.state == .connected
    }

    override init() {
        super.init()

        managerQueue.sync {
            self.manager = CBCentralManager(delegate: self, queue: managerQueue)
        }
    }

    deinit {
        self.manager = nil
    }

    func ensureConnected(_ command: @escaping ConnectionCommand, _ identifier: String = #function) {
        guard !_isConnecting.testAndSet() else {
            log.error("Failed to connect: Bluetooth manager is busy (requested by \(identifier))")
            // The reservation belongs to another command, so leave it alone
            command(.busy)()
            return
        }

        let didComplete = Locked(wrappedValue: false)
        let callback: (ConnectionResult) -> Void = { result in
            guard !didComplete.testAndSet() else { return }
            self.timoutCallback?.cancel()
            self.timoutCallback = nil

            if case .timeout = result {
                self.resetConnectionCompletion()

            } else if case .success = result {
                self.resetConnectionCompletion()

                do {
                    self.log.info("Sending keep alive message")
                    _ = try self.writeMessage(DanaGeneralKeepConnection())
                } catch {
                    self.log.error("Failed to send Keep alive message: \(error.localizedDescription)")
                }

                self.updateInitialState()
            }

            let reply = command(result)
            self.isConnecting = false
            reply()
        }

        // Device still has an active connection with pump and is probably busy with something
        if isConnected {
            // We can re-use the current connection. YEAH!!
            callback(.success)

            // We stored the peripheral. We can quickly reconnect
        } else if let peripheral = peripheral {
            startTimeout(seconds: TimeInterval.seconds(15), completion: callback)

            connect(peripheral) { result in
                guard !didComplete.wrappedValue else {
                    // We've already hit the timeout function above
                    // Exit if we every hit this...
                    return
                }

                if case .success = result {
                    self.pumpManager?.logDeviceCommunication("Dana - Connected", type: .connection)
                    callback(result)

                } else if case let .failure(err) = result {
                    self.log.error("Failed to connect: " + err.localizedDescription)
                    self.pumpManager?.logDeviceCommunication(
                        "Dana - Failed to connect: " + err.localizedDescription,
                        type: .connection
                    )
                    callback(result)

                } else if case .requestedPincode = result {
                    self.log.error("Failed to connect: Requested pincode")
                    self.pumpManager?.logDeviceCommunication("Dana - Requested pincode", type: .connection)
                    callback(result)

                } else if case .invalidBle5Keys = result {
                    self.log.error("Failed to connect: Invalid ble 5 keys")
                    self.pumpManager?.logDeviceCommunication("Dana - Invalid ble 5 keys", type: .connection)
                    callback(result)
                }
            }
            // No active connection and no stored peripheral. We have to scan for device before being able to send command
        } else if let bleId = pumpManager?.state.bleIdentifier {
            startTimeout(seconds: TimeInterval.seconds(30), completion: callback)

            connect(bleId) { result in
                guard !didComplete.wrappedValue else {
                    // We've already hit the timeout function above
                    // Exit if we every hit this...
                    return
                }

                if case .success = result {
                    self.pumpManager?.logDeviceCommunication("Dana - Connected", type: .connection)
                    callback(result)

                } else if case let .failure(err) = result {
                    self.log.error("Failed to connect: " + err.localizedDescription)
                    self.pumpManager?.logDeviceCommunication(
                        "Dana - Failed to connect: " + err.localizedDescription,
                        type: .connection
                    )
                    callback(result)

                } else if case .requestedPincode = result {
                    self.log.error("Failed to connect: Requested pincode")
                    self.pumpManager?.logDeviceCommunication("Dana - Requested pincode", type: .connection)
                    callback(result)

                } else if case .invalidBle5Keys = result {
                    self.log.error("Failed to connect: Invalid ble 5 keys")
                    self.pumpManager?.logDeviceCommunication("Dana - Invalid ble 5 keys", type: .connection)
                    callback(result)
                }
            }

        } else {
            // Should never reach, but is only possible if device is not onboard (we have no ble identifier to connect to)
            log.error("Pump is not onboarded")
            pumpManager?.logDeviceCommunication("Dana - Pump is not onboarded", type: .connection)
            callback(.failure(NSError(domain: "Pump is not onboarded", code: -1)))
        }
    }

    private func startTimeout(seconds: TimeInterval, completion: @escaping (ConnectionResult) -> Void) {
        timoutCallback?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }

            pumpManager?.logDeviceCommunication("Dana - Failed to connect: Timeout reached...", type: .connection)
            self.log.error("Failed to connect: Timeout reached...")

            completion(.timeout)
        }

        timoutCallback = workItem
        managerQueue.asyncAfter(
            deadline: .now() + seconds,
            execute: workItem
        )
    }

    /// The connection can be lost during the handshake. Report that, instead of blocking other commands until the timeout
    private func failUnfinishedConnection() {
        guard isConnecting, let peripheralManager, !peripheralManager.isConnectionFinished,
              let connectionCompletion
        else {
            return
        }

        // Always report the connection result on the main queue, never on the bluetooth queue
        DispatchQueue.main.async {
            connectionCompletion(.failure(NSError(domain: "Connection was lost during the handshake", code: -1)))
        }
    }

    func writeMessage(_ packet: DanaKitBasePacket) throws -> (any DanaParsePacketProtocol) {
        guard let peripheralManager = self.peripheralManager else {
            throw NSError(domain: "No connected device", code: 0, userInfo: nil)
        }

        return try peripheralManager.writeMessage(packet)
    }

    func disconnect(_ peripheral: CBPeripheral, force _: Bool) {
        autoConnectUUID = nil

        pumpManager?.logDeviceCommunication("Dana - Disconnected", type: .connection)
        manager.cancelPeripheralConnection(peripheral)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn {
            failUnfinishedConnection()
        }
        bleCentralManagerDidUpdateState(central)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        bleCentralManager(central, didDiscover: peripheral, advertisementData: advertisementData, rssi: RSSI)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        bleCentralManager(central, didConnect: peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        failUnfinishedConnection()
        bleCentralManager(central, didDisconnectPeripheral: peripheral, error: error)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        bleCentralManager(central, didFailToConnect: peripheral, error: error)
    }
}
