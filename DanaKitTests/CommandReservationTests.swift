import CoreBluetooth
@testable import DanaKit
import Foundation
import LoopKit
import Testing

/// One command at a time may use the connection, and it has to give it back before the caller hears that it is done
@Suite(.serialized) struct CommandReservationTests {
    /// Trio enacts a temp basal and then, on another thread, an SMB. The completion of the temp basal does not return
    /// until the bolus is underway, so the bolus always meets the temp basal as far as it can get
    @Test(.timeLimit(.minutes(1))) func bolusStartedFromTheTempBasalCompletionIsNotRefused() throws {
        let (pumpManager, pump) = try makePumpManager()
        let tempBasal = Answers(pump)
        let bolus = Answers(pump)

        Command.tempBasal.run(pumpManager) { error in
            tempBasal.add(error)
            Command.bolus.run(pumpManager) { bolus.add($0) }
            wait { !bolus.errors.isEmpty || pump.connectionCompletion != nil }
            pump.connectionCompletion?(.success)
            wait { !bolus.errors.isEmpty }
        }
        pendingConnection(pump)(.success)

        #expect(tempBasal.errors == [nil])
        #expect(bolus.errors == [nil])
    }

    @Test(.timeLimit(.minutes(1))) func overlappingCommandsAreRefusedAndTheFirstIsAnswered() throws {
        let (pumpManager, pump) = try makePumpManager()
        let tempBasal = Answers(pump)
        let whileConnecting = Answers(pump)
        let whileWriting = Answers(pump)

        Command.tempBasal.run(pumpManager) { tempBasal.add($0) }
        let connect = pendingConnection(pump)

        Command.bolus.run(pumpManager) { whileConnecting.add($0) }
        wait { !whileConnecting.errors.isEmpty }
        #expect(tempBasal.errors.isEmpty)

        pump.onWrite = { packet in
            guard packet is DanaLoopSetTemporaryBasal else { return }
            Command.bolus.run(pumpManager) { whileWriting.add($0) }
            wait { !whileWriting.errors.isEmpty }
        }
        connect(.success)

        #expect(tempBasal.errors == [nil])
        #expect(whileConnecting.errors.count == 1 && whileConnecting.errors != [nil])
        #expect(whileWriting.errors == whileConnecting.errors)
        #expect(!pump.sent.contains("Bolus_Start"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: Command.allCases, Outcome.allCases)
    func theConnectionIsFreeWhenTheCallerIsAnswered(command: Command, outcome: Outcome) throws {
        let (pumpManager, pump) = try makePumpManager()
        let answers = Answers(pump)
        pump.reply = outcome.reply
        if outcome == .pumpSuspended {
            pumpManager.state.basalDeliveryOrdinal = .suspended
        }

        command.run(pumpManager) { answers.add($0) }
        let connect = pendingConnection(pump)

        switch outcome {
        case .connectionFails:
            connect(.failure(NSError(domain: "No pump", code: -1)))
        case .connectionTimesOut:
            try #require(pump.timoutCallback).perform()
        default:
            connect(.success)
        }
        wait { !answers.errors.isEmpty }
        // A result which comes in late must not answer a second time
        connect(.success)

        #expect(answers.errors.count == 1)
        #expect(answers.wasFree == [true])
        #expect(!pump.isConnecting)
        if outcome == .connectionFails || outcome == .connectionTimesOut {
            #expect(answers.errors != [nil])
        }
    }

    // MARK: - Helpers

    private func makePumpManager() throws -> (DanaKitPumpManager, FakePump) {
        var state = DanaKitPumpManagerState()
        state.basalSchedule = Array(repeating: 1, count: 24)
        let pumpManager = DanaKitPumpManager(state: state)
        pumpManager.delegateQueue = DispatchQueue(label: "CommandReservationTests")

        let pump = FakePump()
        pump.pumpManager = pumpManager
        pumpManager.bluetooth = pump
        // Bluetooth is never on in the simulator, and the first report of that drops the peripheral
        wait { pump.manager.state != .unknown }
        pump.managerQueue.sync {}

        // CoreBluetooth has no public way to create a peripheral, and one that is made like this cannot be released
        let object = try #require(class_createInstance(CBPeripheral.self, 0) as AnyObject?)
        _ = Unmanaged.passRetained(object)
        let peripheral = try #require(object as? CBPeripheral)
        // iOS 18 cannot connect to a peripheral without an identifier
        peripheral.setValue(NSUUID(), forKey: "identifier")
        pump.peripheral = peripheral

        return (pumpManager, pump)
    }

    /// The command asked for a connection. The returned function reports the result of it, on the calling thread
    private func pendingConnection(_ pump: FakePump) -> (ConnectionResult) -> Void {
        wait { pump.connectionCompletion != nil }
        return pump.connectionCompletion ?? { _ in Issue.record("No command is waiting for a connection") }
    }
}

private func wait(for condition: () -> Bool) {
    let deadline = Date.now.addingTimeInterval(5)
    while !condition() {
        guard Date.now < deadline else {
            Issue.record("Timed out")
            return
        }
        Thread.sleep(forTimeInterval: 0.001)
    }
}

enum Command: CaseIterable {
    case bolus, cancelBolus, tempBasal, suspend, resume, basalSchedule, userSettings, deliveryLimits, pumpTime, syncPump

    /// Calls `answer` with nil on success
    func run(_ pumpManager: DanaKitPumpManager, answer: @escaping (String?) -> Void) {
        let report: (Error?) -> Void = { answer($0.map { String(describing: $0) }) }

        switch self {
        case .bolus:
            pumpManager.enactBolus(decisionId: nil, units: 1, activationType: .automatic) { report($0) }
        case .cancelBolus:
            pumpManager.cancelBolus { result in
                if case let .failure(error) = result { report(error) } else { report(nil) }
            }
        case .tempBasal:
            pumpManager.enactTempBasal(decisionId: nil, unitsPerHour: 1, for: .minutes(30)) { report($0) }
        case .suspend:
            pumpManager.suspendDelivery(completion: report)
        case .resume:
            pumpManager.resumeDelivery(completion: report)
        case .basalSchedule:
            pumpManager.syncBasalRateSchedule(items: [RepeatingScheduleValue(startTime: 0, value: 1)]) { result in
                if case let .failure(error) = result { report(error) } else { report(nil) }
            }
        case .userSettings:
            let options = PacketGeneralSetUserOption(
                isTimeDisplay24H: true,
                isButtonScrollOnOff: false,
                beepAndAlarm: 0,
                lcdOnTimeInSec: 5,
                backlightOnTimeInSec: 5,
                selectedLanguage: 0,
                units: 0,
                shutdownHour: 0,
                lowReservoirRate: 20,
                cannulaVolume: 30,
                refillAmount: 300,
                targetBg: nil,
                autoLock: nil
            )
            pumpManager.setUserSettings(data: options) { answer($0 ? nil : "failed") }
        case .deliveryLimits:
            pumpManager.syncDeliveryLimits(limits: DeliveryLimits(maximumBasalRate: nil, maximumBolus: nil)) { result in
                if case let .failure(error) = result { report(error) } else { report(nil) }
            }
        case .pumpTime:
            pumpManager.syncPumpTime(completion: report)
        case .syncPump:
            pumpManager.syncPump { answer($0 == nil ? "failed" : nil) }
        }
    }
}

enum Outcome: CaseIterable {
    case pumpAccepts, pumpRefuses, pumpDoesNotAnswer, pumpSuspended, connectionFails, connectionTimesOut

    fileprivate var reply: FakePump.Reply {
        switch self {
        case .pumpRefuses: .refuses
        case .pumpDoesNotAnswer: .none
        default: .accepts
        }
    }
}

/// The answers a caller got, and whether the connection was free at that moment
private final class Answers: @unchecked Sendable {
    private let pump: FakePump
    @DanaKit.Locked var errors: [String?] = []
    @DanaKit.Locked var wasFree: [Bool] = []

    init(_ pump: FakePump) {
        self.pump = pump
    }

    func add(_ error: String?) {
        let isFree = !pump.isConnecting
        _wasFree.mutate { $0.append(isFree) }
        _errors.mutate { $0.append(error) }
    }
}

/// The real connection handling, without the radio: the test reports the result of each connection
private final class FakePump: InteractiveBluetoothManager {
    enum Reply { case accepts, refuses, none }

    var reply = Reply.accepts
    var onWrite: ((DanaKitBasePacket) -> Void)?
    @DanaKit.Locked var sent: [String] = []

    override func writeMessage(_ packet: DanaKitBasePacket) throws -> (any DanaParsePacketProtocol) {
        // Sent by the connection itself, before the command
        if packet is DanaGeneralKeepConnection || packet is DanaGeneralGetInitialScreenInformation {
            throw NSError(domain: "No answer", code: 0)
        }

        _sent.mutate { $0.append(packet.name) }
        onWrite?(packet)

        guard reply != .none else {
            throw NSError(domain: "No answer", code: 0)
        }
        // The last bytes are the error flags of a refused bolus
        let data = Data([0xB2, packet.opCode, 0x80, 0])
        return DanaParsePacket<String>(success: reply == .accepts, rawData: data, data: nil)
    }
}
