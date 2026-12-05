@testable import DanaKit
import Foundation
import LoopKit
import Testing

struct UnfinalizedDoseTests {
    // The pump manager state is saved as a property list, so every rawValue
    // must be a valid property list, including doses with nil optional values.
    private func propertyListRoundTrip(_ dose: UnfinalizedDose) throws -> UnfinalizedDose? {
        let data = try PropertyListSerialization.data(fromPropertyList: dose.rawValue, format: .binary, options: 0)
        let raw = try PropertyListSerialization.propertyList(from: data, format: nil) as? UnfinalizedDose.RawValue
        return raw.flatMap { UnfinalizedDose(rawValue: $0) }
    }

    @Test func suspendDoseIsPropertyList() throws {
        // A suspend dose never has an insulin type
        let dose = UnfinalizedDose(suspendStartTime: Date.now)

        let restored = try #require(try propertyListRoundTrip(dose))
        #expect(restored.type == .suspend)
        #expect(restored.insulinType == nil)
        #expect(restored.automatic == false)
    }

    @Test func basalDoseWithoutInsulinTypeIsPropertyList() throws {
        // The initial basal dose is created before the insulin type is chosen
        let dose = UnfinalizedDose(basalRate: 0.6, insulinType: nil)

        let restored = try #require(try propertyListRoundTrip(dose))
        #expect(restored.type == .basal)
        #expect(restored.value == 0.6)
        #expect(restored.insulinType == nil)
    }

    @Test func tempBasalDoseIsPropertyList() throws {
        let dose = UnfinalizedDose(
            tempRate: 1.2,
            duration: .minutes(30),
            insulinType: .novolog,
            automatic: true
        )

        let restored = try #require(try propertyListRoundTrip(dose))
        #expect(restored.type == .tempBasal)
        #expect(restored.value == 1.2)
        #expect(restored.insulinType == .novolog)
        #expect(restored.automatic == true)
    }
}
