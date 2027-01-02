import CoreBluetooth
@testable import DanaKit
import Foundation
import LoopKit
import Testing

/// Serialized, so the time between two commands is not stretched by the other tests
@Suite(.serialized) struct NightlyTimeSyncTests {
    private static let phoneZone = TimeZone.current.secondsFromGMT() / 3600

    private func makePumpManager(_ pump: ClockPump, lastSync: Date) -> DanaKitPumpManager {
        var state = DanaKitPumpManagerState()
        state.hwModel = pump.hasTimeZone ? 0x09 : 0x05 // Dana-i or DanaRS
        state.pumpTime = lastSync

        let pumpManager = DanaKitPumpManager(state: state)
        // The setter of the pump time takes the current time
        pumpManager.state.pumpTimeSyncedAt = lastSync
        pumpManager.delegateQueue = DispatchQueue(label: "NightlyTimeSyncTests")
        pumpManager.bluetooth = pump
        return pumpManager
    }

    private func sync(_ pumpManager: DanaKitPumpManager) async {
        await withCheckedContinuation { continuation in
            pumpManager.syncPump { _ in continuation.resume() }
        }
    }

    private var yesterday: Date { Date.now.addingTimeInterval(.hours(-24)) }

    @Test(arguments: [true, false]) func firstSyncOfTheDayCorrectsTheClock(hasTimeZone: Bool) async {
        let pump = ClockPump(hasTimeZone: hasTimeZone, zone: Self.phoneZone, drift: -90)

        await sync(makePumpManager(pump, lastSync: yesterday))

        #expect(pump.timesSet == 1)
        #expect(abs(pump.drift) < 3)
    }

    /// Otherwise the app keeps working with the time from before the correction
    @Test func readsTheTimeAfterCorrectingIt() async throws {
        let pump = ClockPump(hasTimeZone: true, zone: Self.phoneZone, drift: -90)
        let pumpManager = makePumpManager(pump, lastSync: yesterday)

        await sync(pumpManager)

        #expect(pump.timeCommands.last == .get)
        #expect(pump.timeCommands.contains(.set))
        #expect(abs(try #require(pumpManager.state.pumpTime).timeIntervalSinceNow) < 5)
    }

    @Test func usesTheOpenConnection() async {
        let pump = ClockPump(hasTimeZone: true, zone: Self.phoneZone, drift: -90)

        await sync(makePumpManager(pump, lastSync: yesterday))

        #expect(pump.connectionRequests == 1)
        #expect(pump.timesSet == 1)
    }

    /// The basal schedule follows the clock of the pump, so only the user may move it to another time zone
    @Test(arguments: [-5, 6]) func keepsTheTimeZoneOfThePump(difference: Int) async {
        let zone = Self.phoneZone + difference
        let pump = ClockPump(hasTimeZone: true, zone: zone, drift: -90)

        await sync(makePumpManager(pump, lastSync: yesterday))

        #expect(pump.zone == zone)
        #expect(pump.timesSet == 1)
        #expect(abs(pump.drift) < 3)
    }

    /// Another time zone, daylight saving time or a clock set by hand
    @Test(arguments: [(true, 3600), (true, -3600), (false, 3600), (false, -3600), (false, -6 * 3600)])
    func leavesALargeDifferenceToTheUser(hasTimeZone: Bool, difference: TimeInterval) async {
        let pump = ClockPump(hasTimeZone: hasTimeZone, zone: Self.phoneZone, drift: difference)

        await sync(makePumpManager(pump, lastSync: yesterday))

        #expect(pump.timesSet == 0)
        #expect(abs(pump.drift - difference) < 3)
    }

    /// The button in the settings
    @Test func syncingByHandFollowsThePhone() async {
        let pump = ClockPump(hasTimeZone: true, zone: Self.phoneZone + 6, drift: -90)
        let pumpManager = makePumpManager(pump, lastSync: Date.now)

        await withCheckedContinuation { continuation in
            pumpManager.syncPumpTime { _ in continuation.resume() }
        }

        #expect(pump.zone == Self.phoneZone)
        #expect(abs(pump.drift) < 3)
    }

    // MARK: - These already pass, and have to keep passing

    @Test func leavesTheClockAloneDuringTheDay() async {
        let pump = ClockPump(hasTimeZone: true, zone: Self.phoneZone, drift: -90)

        await sync(makePumpManager(pump, lastSync: Date.now))

        #expect(pump.timesSet == 0)
    }

    @Test func leavesTheClockAloneWhenTurnedOff() async {
        let pump = ClockPump(hasTimeZone: true, zone: Self.phoneZone, drift: -90)
        let pumpManager = makePumpManager(pump, lastSync: yesterday)
        pumpManager.state.allowAutomaticTimeSync = false

        await sync(pumpManager)

        #expect(pump.timesSet == 0)
    }

    /// In another time zone, the pump can be on another day than the phone for many hours
    @Test func correctsTheClockOnlyOnceADay() async {
        let hour = Calendar.current.component(.hour, from: Date.now)
        let toAnotherDay = hour < 12 ? -(hour + 1) : 24 - hour
        let pump = ClockPump(hasTimeZone: true, zone: Self.phoneZone + toAnotherDay, drift: 0)
        let pumpManager = makePumpManager(pump, lastSync: yesterday)

        for _ in 0 ..< 3 {
            await sync(pumpManager)
        }

        #expect(pump.timesSet <= 1)
    }
}

/// A pump with a clock. It is busy while a connection is in use, like `InteractiveBluetoothManager`
private final class ClockPump: NSObject, BluetoothManager, @unchecked Sendable {
    enum TimeCommand { case get, set }

    let hasTimeZone: Bool
    private let lock = NSRecursiveLock()
    private var _zone: Int
    private var _drift: TimeInterval
    private var _timeCommands: [TimeCommand] = []
    private var _connectionRequests = 0
    private var isReserved = false

    init(hasTimeZone: Bool, zone: Int, drift: TimeInterval) {
        self.hasTimeZone = hasTimeZone
        _zone = zone
        _drift = drift
    }

    /// Hours ahead of UTC. A DanaRS does not have this, it only knows the time it shows
    var zone: Int { lock.withLock { _zone } }
    /// Seconds ahead of the real time
    var drift: TimeInterval { lock.withLock { _drift } }
    var timeCommands: [TimeCommand] { lock.withLock { _timeCommands } }
    var timesSet: Int { timeCommands.filter { $0 == .set }.count }
    var connectionRequests: Int { lock.withLock { _connectionRequests } }

    func writeMessage(_ packet: DanaKitBasePacket) throws -> (any DanaParsePacketProtocol) {
        // A real pump needs time to answer
        Thread.sleep(forTimeInterval: 0.02)
        lock.lock()
        defer { lock.unlock() }

        let now = Date.now.addingTimeInterval(_drift)
        switch packet {
        case is DanaGeneralGetPumpTimeUtcWithTimezone:
            _timeCommands.append(.get)
            var data = Data([0xB2, packet.opCode]) + Data(count: 7)
            data.addDate(at: 2, date: now)
            data[8] = UInt8(bitPattern: Int8(_zone))
            return packet.parse(data: data, usingUtc: true)

        case is DanaGeneralGetPumpTime:
            _timeCommands.append(.get)
            var data = Data([0xB2, packet.opCode]) + Data(count: 6)
            data.addDate(at: 2, date: now, utc: false)
            return packet.parse(data: data, usingUtc: false)

        case is DanaGeneralSetPumpTimeUtcWithTimezone:
            _timeCommands.append(.set)
            let data = try packet.generate()
            _drift = data.date(at: 0, true).timeIntervalSinceNow
            _zone = Int(Int8(bitPattern: data[6]))
            return DanaParsePacket<String>(success: true, rawData: Data(), data: nil)

        case is DanaGeneralSetPumpTime:
            _timeCommands.append(.set)
            _drift = try packet.generate().date(at: 0, false).timeIntervalSinceNow
            return DanaParsePacket<String>(success: true, rawData: Data(), data: nil)

        case is DanaGeneralGetUserOption:
            return DanaParsePacket<String>(success: false, rawData: Data(), data: nil)

        default:
            return DanaParsePacket<String>(success: true, rawData: Data(), data: nil)
        }
    }

    func ensureConnected(_ command: @escaping ConnectionCommand, _: String) {
        let isBusy = lock.withLock {
            _connectionRequests += 1
            defer { isReserved = true }
            return isReserved
        }
        guard !isBusy else {
            command(.busy)()
            return
        }

        let reply = command(.success)
        lock.withLock { isReserved = false }
        reply()
    }

    var peripheral: CBPeripheral?
    var peripheralManager: PeripheralManager?
    let log = DanaLogger(category: "ClockPump")
    var manager: CBCentralManager!
    let managerQueue = DispatchQueue(label: "ClockPump")
    weak var pumpManager: DanaKitPumpManager?
    let isConnected = false
    var autoConnectUUID: String?
    var scanTimeout: DispatchWorkItem?
    var connectionCompletion: ((ConnectionResult) -> Void)?
    var devices: [DanaPumpScan] = []

    func disconnect(_: CBPeripheral, force _: Bool) {}
    func centralManagerDidUpdateState(_: CBCentralManager) {}
}
