import CoreBluetooth
import LoopKit
import SwiftUI

struct ScanResultItem: Identifiable {
    let id = UUID()
    var name: String
    let bleIdentifier: String
}

class DanaKitScanViewModel: ObservableObject {
    @Published var scannedDevices: [ScanResultItem] = []
    @Published var isScanning = false
    @Published var isConnecting = false
    @Published var connectingTo: String? = nil
    @Published var isPromptingPincode = false
    @Published var pinCodePromptError: String?
    @Published var isConnectionError = false
    @Published var connectionErrorMessage: String?

    /// The pump is paired, but does not have the basal schedule of the app
    @Published var isBasalScheduleError = false
    @Published var basalScheduleErrorMessage: String?
    /// False when the pump cannot use the schedule, so trying again does not help
    @Published var canRetryBasalSchedule = true

    @Published var pin1 = ""
    @Published var pin2 = ""

    private let log = DanaLogger(category: "ScanView")
    private var pumpManager: DanaKitPumpManager
    private var nextStep: () -> Void
    private var foundDevices: [String: CBPeripheral] = [:]
    private var pairedPeripheral: CBPeripheral?

    init(_ pumpManager: DanaKitPumpManager, nextStep: @escaping () -> Void) {
        self.pumpManager = pumpManager
        self.nextStep = nextStep

        self.pumpManager.addScanDeviceObserver(self, queue: .main)
        self.pumpManager.addStateObserver(self, queue: .main)

        #if targetEnvironment(simulator)
        // The simulator has no CoreBluetooth and `CBPeripheral` can't be constructed, so a real
        // scan can never surface a device. Present a fake Dana pump instead so the setup flow can
        // proceed to the settings screens (see `connect(_:)` and `DanaKitPumpManager.connectSimulated`).
        isScanning = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.scannedDevices = [ScanResultItem(name: "DanaSim01", bleIdentifier: "SIMULATOR")]
            self?.isScanning = false
        }
        #else
        do {
            try self.pumpManager.startScan()
            isScanning = true
        } catch {
            log.error("Failed to start scanning: \(error.localizedDescription)")
        }
        #endif
    }

    func connect(_ item: ScanResultItem) {
        #if targetEnvironment(simulator)
        stopScan()

        isConnecting = true
        connectingTo = item.name

        // No real Bluetooth in the simulator: fabricate a connected pump, then advance the flow.
        pumpManager.connectSimulated {
            self.finishPairing()
        }
        #else
        guard let device = foundDevices[item.bleIdentifier] else {
            log.error("No view or device...")
            return
        }

        stopScan()

        isConnecting = true
        connectingTo = item.name
        pumpManager.state.deviceName = item.name
        pumpManager.state.bleIdentifier = item.bleIdentifier

        pumpManager.connect(device) { result in
            DispatchQueue.main.async {
                self.connectComplete(result, device)
            }
        }
        #endif
    }

    func connectComplete(_ result: ConnectionResult, _ peripheral: CBPeripheral) {
        switch result {
        case .success:
            pairedPeripheral = peripheral
            finishPairing()

        case let .failure(e):
            isConnecting = false
            isConnectionError = true
            connectionErrorMessage = e.localizedDescription

        case .invalidBle5Keys:
            isConnecting = false
            isConnectionError = true
            connectionErrorMessage = String(localized: "Failed to pair to ", comment: "Dana-i failed to pair p1") +
                (pumpManager.state.deviceName ?? "<NO_NAME>") + String(
                    localized:
                    ". Please go to your bluetooth settings, forget this device, and try again",
                    comment: "Dana-i failed to pair p2"
                )

        case let .requestedPincode(message):
            isConnecting = true
            isPromptingPincode = true
            pinCodePromptError = message
        case .timeout:
            isConnecting = false
            isConnectionError = true
            connectionErrorMessage = "Connection timeout is hit..."
        case .busy:
            isConnecting = false
            isConnectionError = true
            connectionErrorMessage = "Another pump operation is in progress"
        }
    }

    func stopScan() {
        pumpManager.stopScan()
        isScanning = false
    }

    func cancelPinPrompt() {
        isPromptingPincode = false
        pumpManager.disconnect()
    }

    /// Also used to try again
    func finishPairing() {
        isConnecting = true

        pumpManager.finishPairing { error in
            DispatchQueue.main.async {
                guard let error else {
                    self.syncData()
                    return
                }

                self.isConnecting = false
                self.showBasalScheduleError(error)
            }
        }
    }

    private func showBasalScheduleError(_ error: Error) {
        canRetryBasalSchedule = pumpManager.state.basalSchedule.count == 24

        var lines = [
            String(
                localized: "The pump may still use other basal rates than the app.",
                comment: "Basal schedule not sent during setup"
            ),
            error.localizedDescription
        ]
        if !canRetryBasalSchedule {
            lines.append(String(
                localized:
                "You can continue and change the basal schedule in the app afterwards. Until then, the app cannot control the basal rate properly.",
                comment: "Basal schedule not supported during setup"
            ))
        } else if case .suspended = pumpManager.state.basalDeliveryOrdinal {
            lines.append(String(
                localized: "Insulin delivery is suspended on the pump, which may be the reason.",
                comment: "Basal schedule not sent during setup, pump suspended"
            ))
        }

        basalScheduleErrorMessage = lines.joined(separator: "\n\n")
        isBasalScheduleError = true
    }

    /// Also used to continue without a basal schedule
    func syncData() {
        isConnecting = true

        pumpManager.ensureCurrentPumpData { _ in
            if let peripheral = self.pairedPeripheral {
                self.pumpManager.disconnect(peripheral)
            }
            DispatchQueue.main.async {
                self.isConnecting = false
                self.nextStep()
            }
        }
    }

    func processPinPrompt() {
        guard pin1.count == 12, pin2.count == 8 else {
            pinCodePromptError = String(
                localized:
                "Received invalid pincode lengths. Try again",
                comment: "Dana-RS v3 pincode prompt error invalid length"
            )
            isPromptingPincode = true
            return
        }

        guard let pin1 = Data(hexString: pin1), let pin2 = Data(hexString: pin2) else {
            pinCodePromptError = String(
                localized:
                "Received invalid hex strings. Try again",
                comment: "Dana-RS v3 pincode prompt error invalid hex"
            )
            isPromptingPincode = true
            return
        }

        let randomPairingKey = pin2.prefix(3)
        let checkSum = pin2.dropFirst(3).prefix(1)

        var pairingKeyCheckSum: UInt8 = 0
        for byte in pin1 {
            pairingKeyCheckSum ^= byte
        }

        for byte in randomPairingKey {
            pairingKeyCheckSum ^= byte
        }

        guard checkSum.first == pairingKeyCheckSum else {
            pinCodePromptError = String(
                localized:
                "Checksum failed. Try again",
                comment: "Dana-RS v3 pincode prompt error checksum failed"
            )
            isPromptingPincode = true
            return
        }

        do {
            try pumpManager.finishV3Pairing(pin1, randomPairingKey)
        } catch {
            log.error("Failed to finish v3: \(error)")
        }
    }
}

extension DanaKitScanViewModel: StateObserver {
    func deviceScanDidUpdate(_ device: DanaPumpScan) {
        scannedDevices.append(ScanResultItem(name: device.name, bleIdentifier: device.bleIdentifier))
        foundDevices[device.bleIdentifier] = device.peripheral
    }

    func stateDidUpdate(_: DanaKitPumpManagerState, _: DanaKitPumpManagerState) {
        // Not needed
    }
}
