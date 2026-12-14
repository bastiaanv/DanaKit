@testable import DanaKit
import Foundation
import LoopKit
import Testing

struct DanaKitPumpManagerStateTests {
    @Test func reservoirLevelIsNilBeforeARead() {
        let state = DanaKitPumpManagerState()

        #expect(state.reservoirLevelDate == nil)
        #expect(state.statusReservoirLevel == nil)
    }

    @Test func emptyReservoirIsMeasuredAfterARead() {
        var state = DanaKitPumpManagerState()
        state.reservoirLevel = 0
        state.reservoirLevelDate = Date.now

        #expect(state.statusReservoirLevel == .measured(units: 0))
    }

    @Test func rawValueRoundTripKeepsReservoirLevelDate() {
        let readAt = Date(timeIntervalSince1970: 1_701_774_000)
        var state = DanaKitPumpManagerState()
        state.reservoirLevel = 123.5
        state.reservoirLevelDate = readAt

        let restored = DanaKitPumpManagerState(rawValue: state.rawValue)
        #expect(restored.reservoirLevelDate == readAt)
        #expect(restored.statusReservoirLevel == .measured(units: 123.5))
    }

    @Test func rawValueWithoutReservoirLevelDateReportsNoLevel() {
        var state = DanaKitPumpManagerState()
        state.reservoirLevel = 123.5
        var oldRawValue = state.rawValue
        oldRawValue["reservoirLevelDate"] = nil

        let restored = DanaKitPumpManagerState(rawValue: oldRawValue)
        #expect(restored.reservoirLevel == 123.5)
        #expect(restored.reservoirLevelDate == nil)
        #expect(restored.statusReservoirLevel == nil)
    }
}
