@testable import DanaKit
import Foundation
import LoopKit
import Testing

struct UnfinalizedDoseTests {
    @Test func bolusCarriesDoseId() {
        let doseId = UUID()
        let dose = UnfinalizedDose(
            units: 1,
            duration: 12,
            activationType: .automatic,
            insulinType: .novolog,
            doseId: doseId
        )

        #expect(dose.toDoseEntry(endDate: nil).doseId == doseId)
        #expect(dose.toDoseEntry(endDate: Date.now).doseId == doseId)
    }

    @Test func tempBasalCarriesDoseId() {
        let doseId = UUID()
        let dose = UnfinalizedDose(
            tempRate: 1,
            duration: .minutes(30),
            insulinType: .novolog,
            automatic: true,
            doseId: doseId
        )

        #expect(dose.toDoseEntry(endDate: nil).doseId == doseId)
        #expect(dose.toDoseEntry(endDate: Date.now).doseId == doseId)
    }

    @Test func doseIdDefaultsToNil() {
        let dose = UnfinalizedDose(units: 1, duration: 12, activationType: .manualNoRecommendation, insulinType: nil)

        #expect(dose.toDoseEntry(endDate: nil).doseId == nil)
        #expect(dose.rawValue["doseId"] == nil)
    }

    @Test func rawValueRoundTripKeepsDoseId() throws {
        let doseId = UUID()
        let dose = UnfinalizedDose(
            tempRate: 1,
            duration: .minutes(30),
            insulinType: .novolog,
            automatic: true,
            doseId: doseId
        )

        let restored = try #require(UnfinalizedDose(rawValue: dose.rawValue))
        #expect(restored.doseId == doseId)
        #expect(restored.toDoseEntry(endDate: nil).doseId == doseId)
    }

    @Test func rawValueWithoutDoseIdRestores() throws {
        let startDate = Date(timeIntervalSince1970: 1_701_774_000)
        let oldRawValue: UnfinalizedDose.RawValue = [
            "type": DoseType.bolus.rawValue,
            "startDate": startDate,
            "expectedEndDate": startDate.addingTimeInterval(12),
            "value": 1.0,
            "deliveredUnits": 0.5,
            "insulinType": InsulinType.novolog.rawValue,
            "automatic": true
        ]

        let restored = try #require(UnfinalizedDose(rawValue: oldRawValue))
        #expect(restored.type == .bolus)
        #expect(restored.startDate == startDate)
        #expect(restored.value == 1.0)
        #expect(restored.deliveredUnits == 0.5)
        #expect(restored.insulinType == .novolog)
        #expect(restored.automatic == true)
        #expect(restored.doseId == nil)
    }

    @Test func rawValueWithLegacyDecisionIdKeyRestoresDoseId() throws {
        let id = UUID()
        let startDate = Date(timeIntervalSince1970: 1_701_774_000)
        let oldRawValue: UnfinalizedDose.RawValue = [
            "type": DoseType.tempBasal.rawValue,
            "startDate": startDate,
            "expectedEndDate": startDate.addingTimeInterval(.minutes(30)),
            "value": 1.0,
            "deliveredUnits": 0.0,
            "automatic": true,
            "decisionId": id.uuidString
        ]

        let restored = try #require(UnfinalizedDose(rawValue: oldRawValue))
        #expect(restored.doseId == id)
        #expect(restored.rawValue["doseId"] as? String == id.uuidString)
        #expect(restored.rawValue["decisionId"] == nil)
    }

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
        let doseId = UUID()
        let dose = UnfinalizedDose(
            tempRate: 1.2,
            duration: .minutes(30),
            insulinType: .novolog,
            automatic: true,
            doseId: doseId
        )

        let restored = try #require(try propertyListRoundTrip(dose))
        #expect(restored.type == .tempBasal)
        #expect(restored.value == 1.2)
        #expect(restored.insulinType == .novolog)
        #expect(restored.automatic == true)
        #expect(restored.doseId == doseId)
    }
}
