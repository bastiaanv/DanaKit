import CoreBluetooth
@testable import DanaKit
import Foundation
import LoopKit
import Testing

/// Goes through the pairing step of the setup. In the simulator, that step connects to a made up pump
@MainActor @Suite(.serialized) struct SetupBasalScheduleTests {
    private static let schedule = (50 ..< 74).map { Double($0) / 100 }

    private final class Setup {
        let pump: BasalPump
        let pumpManager: DanaKitPumpManager
        var isFinished = false
        lazy var viewModel = DanaKitScanViewModel(pumpManager) { [weak self] in self?.isFinished = true }

        init(schedule: [Double], pumpAcceptsRates: Bool = true) {
            pump = BasalPump()
            pump.acceptsRates = pumpAcceptsRates
            pumpManager = DanaKitPumpManager(state: DanaKitPumpManagerState(basalSchedule: schedule))
            pumpManager.delegateQueue = DispatchQueue(label: "SetupBasalScheduleTests")
            pumpManager.bluetooth = pump
        }
    }

    /// Plain values, since a failed expectation describes every object it uses
    private struct Outcome {
        let isFinished: Bool
        let errorMessage: String?
        let canRetry: Bool
        let activeRates: [Double]?
    }

    /// Waits until the setup goes to the next step or shows an error
    private func pair(_ setup: Setup) async throws -> Outcome {
        setup.viewModel.connect(ScanResultItem(name: "DanaSim01", bleIdentifier: "SIMULATOR"))
        return try await outcome(setup)
    }

    private func outcome(_ setup: Setup) async throws -> Outcome {
        for _ in 0 ..< 100 where !setup.isFinished && !setup.viewModel.isBasalScheduleError {
            try await Task.sleep(for: .milliseconds(50))
        }

        return Outcome(
            isFinished: setup.isFinished,
            errorMessage: setup.viewModel.isBasalScheduleError ? setup.viewModel.basalScheduleErrorMessage : nil,
            canRetry: setup.viewModel.canRetryBasalSchedule,
            activeRates: setup.pump.activeRates
        )
    }

    @Test func sendsTheScheduleOfTheAppBeforeTheSetupFinishes() async throws {
        let setup = Setup(schedule: Self.schedule)
        let outcome = try await pair(setup)
        let connections = setup.pump.connectionRequests

        #expect(outcome.isFinished)
        #expect(outcome.activeRates == Self.schedule)
        // A second connection can be refused while the first is still in use
        #expect(connections == 1)
    }

    @Test func tryingAgainSendsTheSchedule() async throws {
        let setup = Setup(schedule: Self.schedule, pumpAcceptsRates: false)
        let first = try await pair(setup)
        #expect(!first.isFinished)
        #expect(first.canRetry)

        // SwiftUI hides the alert when a button is used
        setup.viewModel.isBasalScheduleError = false
        setup.pump.acceptsRates = true
        setup.viewModel.finishPairing()
        let second = try await outcome(setup)

        #expect(second.isFinished)
        #expect(second.activeRates == Self.schedule)
    }

    @Test func doesNotFinishSilentlyWithoutAConnection() async throws {
        let setup = Setup(schedule: Self.schedule)
        setup.pump.isReachable = false
        let outcome = try await pair(setup)

        #expect(!outcome.isFinished)
        #expect(outcome.errorMessage?.isEmpty == false)
        #expect(outcome.canRetry)
    }

    @Test func doesNotFinishSilentlyWhenThePumpRejectsTheSchedule() async throws {
        let outcome = try await pair(Setup(schedule: Self.schedule, pumpAcceptsRates: false))

        #expect(!outcome.isFinished)
        #expect(outcome.errorMessage?.isEmpty == false)
    }

    /// Without a schedule there is nothing valid to send, and temp basals cannot be calculated either
    @Test func doesNotFinishSilentlyWithoutASchedule() async throws {
        let outcome = try await pair(Setup(schedule: []))

        #expect(!outcome.isFinished)
        #expect(outcome.errorMessage?.isEmpty == false)
        #expect(!outcome.canRetry)
        #expect(outcome.activeRates == nil)
    }

    /// The basal schedule can only be changed when the app has a pump, so the user must be able to finish
    @Test func canContinueWithoutASchedule() async throws {
        let setup = Setup(schedule: [])
        _ = try await pair(setup)

        setup.viewModel.isBasalScheduleError = false
        setup.viewModel.syncData()
        let outcome = try await outcome(setup)

        #expect(outcome.isFinished)
        #expect(outcome.activeRates == nil)
    }

    @Test func neverResumesASuspendedPump() async throws {
        let setup = Setup(schedule: Self.schedule)
        setup.pumpManager.state.basalDeliveryOrdinal = .suspended
        let outcome = try await pair(setup)
        let hasResumed = setup.pump.hasResumed

        #expect(outcome.isFinished)
        #expect(!hasResumed)
    }

    @Test func reportsWhetherThePumpIsDelivering() {
        let pumpManager = DanaKitPumpManager(state: DanaKitPumpManagerState(basalSchedule: Self.schedule))

        #expect(pumpManager.setupCompleteEvent().type == .resume)

        pumpManager.state.basalDeliveryOrdinal = .suspended
        #expect(pumpManager.setupCompleteEvent().type == .suspend)
    }

    /// The simulator has no Bluetooth, but the setup has to stay usable there
    @Test nonisolated func finishesInTheSimulatorWithoutAPump() async {
        let schedule = [Double](repeating: 0.5, count: 24)
        let pumpManager = DanaKitPumpManager(state: DanaKitPumpManagerState(basalSchedule: schedule))

        let errorMessage: String? = await withCheckedContinuation { continuation in
            pumpManager.finishPairing { continuation.resume(returning: $0?.localizedDescription) }
        }

        #expect(errorMessage == nil)
    }
}

/// Keeps the basal rates it receives, and uses them once their profile is activated
private final class BasalPump: NSObject, BluetoothManager, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var _acceptsRates = true
    private var _isReachable = true
    private var _hasResumed = false
    private var _connectionRequests = 0
    private var profiles: [UInt8: [Double]] = [:]
    private var activeProfile: UInt8?

    var acceptsRates: Bool {
        get { lock.withLock { _acceptsRates } }
        set { lock.withLock { _acceptsRates = newValue } }
    }

    var isReachable: Bool {
        get { lock.withLock { _isReachable } }
        set { lock.withLock { _isReachable = newValue } }
    }

    var hasResumed: Bool { lock.withLock { _hasResumed } }
    var connectionRequests: Int { lock.withLock { _connectionRequests } }

    var activeRates: [Double]? {
        lock.withLock { activeProfile.flatMap { profiles[$0] } }
    }

    func writeMessage(_ packet: DanaKitBasePacket) throws -> (any DanaParsePacketProtocol) {
        try lock.withLock {
            switch packet {
            case is DanaBasalSetProfileRate:
                guard acceptsRates else {
                    return DanaParsePacket<String>(success: false, rawData: Data(), data: nil)
                }
                let data = try packet.generate()
                profiles[data[0]] = (0 ..< 24).map { Double(data.uint16(at: 1 + $0 * 2)) / 100 }

            case is DanaBasalSetProfileNumber:
                activeProfile = try packet.generate()[0]

            case is DanaBasalSetSuspendOff:
                _hasResumed = true

            default:
                break
            }
            return DanaParsePacket<String>(success: true, rawData: Data(), data: nil)
        }
    }

    func ensureConnected(_ completion: @escaping (ConnectionResult) -> Void, _: String) {
        lock.withLock { _connectionRequests += 1 }
        completion(isReachable ? .success : .timeout)
    }

    var peripheral: CBPeripheral?
    var peripheralManager: PeripheralManager?
    let log = DanaLogger(category: "BasalPump")
    var manager: CBCentralManager! = CBCentralManager(delegate: nil, queue: nil) // Needed to stop the scan
    let managerQueue = DispatchQueue(label: "BasalPump")
    weak var pumpManager: DanaKitPumpManager?
    let isConnected = false
    var autoConnectUUID: String?
    var scanTimeout: DispatchWorkItem?
    var connectionCompletion: ((ConnectionResult) -> Void)?
    var devices: [DanaPumpScan] = []

    func disconnect(_: CBPeripheral, force _: Bool) {}
    func centralManagerDidUpdateState(_: CBCentralManager) {}
}
