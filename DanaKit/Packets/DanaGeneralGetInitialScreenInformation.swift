struct PacketGeneralGetInitialScreenInformation: Codable {
    let isPumpSuspended: Bool
    let isTempBasalInProgress: Bool
    let isExtendedInProgress: Bool
    let isDualBolusInProgress: Bool
    let dailyTotalUnits: Double
    let maxDailyTotalUnits: Double
    let reservoirRemainingUnits: Double
    let currentBasal: Double
    let tempBasalPercent: Double
    let batteryRemaining: Double
    let extendedBolusAbsoluteRemaining: Double
    let insulinOnBoard: Double
    let errorState: Int?

    /// After a refill, until the tube is primed. Seen on a Dana-i
    var isNotPrimed: Bool {
        errorState == 0x10
    }

    var basalDeliveryOrdinal: DanaKitBasal {
        if isPumpSuspended {
            return .suspended
        }

        if isTempBasalInProgress {
            return .tempBasal
        }

        return .active
    }
}

class DanaGeneralGetInitialScreenInformation: DanaKitBasePacket {
    let name = "General_GetInitialScreenInformation"
    let opCode = DanaPacketType.OPCODE_REVIEW__INITIAL_SCREEN_INFORMATION

    func generate() throws -> Data {
        Data()
    }

    func parse(data: Data, usingUtc _: Bool?) -> any DanaParsePacketProtocol {
        if data.count < 17 {
            return DanaParsePacket(success: false, rawData: data, data: PacketGeneralGetInitialScreenInformation(
                isPumpSuspended: false,
                isTempBasalInProgress: false,
                isExtendedInProgress: false,
                isDualBolusInProgress: false,
                dailyTotalUnits: -1,
                maxDailyTotalUnits: -1,
                reservoirRemainingUnits: -1,
                currentBasal: -1,
                tempBasalPercent: -1,
                batteryRemaining: -1,
                extendedBolusAbsoluteRemaining: -1,
                insulinOnBoard: -1,
                errorState: nil
            ))
        }

        let statusPump = data[DataStart]

        return DanaParsePacket(success: true, rawData: data, data: PacketGeneralGetInitialScreenInformation(
            isPumpSuspended: (statusPump & 0x01) == 0x01,
            isTempBasalInProgress: (statusPump & 0x10) == 0x10,
            isExtendedInProgress: (statusPump & 0x04) == 0x04,
            isDualBolusInProgress: (statusPump & 0x08) == 0x08,
            dailyTotalUnits: Double(data.uint16(at: DataStart + 1)) / 100,
            maxDailyTotalUnits: Double(data.uint16(at: DataStart + 3)) / 100,
            reservoirRemainingUnits: Double(data.uint16(at: DataStart + 5)) / 100,
            currentBasal: Double(data.uint16(at: DataStart + 7)) / 100,
            tempBasalPercent: Double(data[DataStart + 9]),
            batteryRemaining: Double(data[DataStart + 10]),
            extendedBolusAbsoluteRemaining: Double(data.uint16(at: DataStart + 11)) / 100,
            insulinOnBoard: Double(data.uint16(at: DataStart + 13)) / 100,
            errorState: data.count > 17 ? Int(data[DataStart + 15]) : nil
        ))
    }
}
