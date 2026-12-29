@testable import DanaKit
import Foundation
import LoopKit
import Testing

@Suite struct GeneratePacketTests {
    @Test func generateBasalCancelTemporary() throws {
        let packet = DanaBasalCancelTemporary()

        #expect(packet.opCode == 98)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBasalGetProfileNumber() throws {
        let packet = DanaBasalGetProfileNumber()

        #expect(packet.opCode == 101)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBasalGetRate() throws {
        let packet = DanaBasalGetRate()

        #expect(packet.opCode == 103)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBasalSetProfileNumber() throws {
        let options = PacketBasalSetProfileNumber(profileNumber: 0)
        let packet = DanaBasalSetProfileNumber(options: options)

        #expect(packet.opCode == 100)
        #expect(try packet.generate() == Data([0]))
    }

    @Test func generateBasalSetProfileRate() throws {
        let profileBasalRate: [Double] = Array(repeating: 0.5, count: 24)
        let options = PacketBasalSetProfileRate(profileNumber: 0, profileBasalRate: profileBasalRate)
        let packet = DanaBasalSetProfileRate(options: options)

        let expectedData = Data([0] + Array(repeating: [50, 0], count: 24).flatMap { $0 })
        #expect(packet.opCode == 102)
        #expect(try packet.generate() == expectedData)
    }

    @Test func generateBasalSetProfileRate_InvalidRateLength() {
        let profileBasalRate: [Double] = Array(repeating: 0.5, count: 23)
        let options = PacketBasalSetProfileRate(profileNumber: 0, profileBasalRate: profileBasalRate)

        let expectedError = NSError(
            domain: "INVALID_LENGTH",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Invalid basal rate. Expected length = 24"]
        )
        #expect(throws: expectedError) { try DanaBasalSetProfileRate(options: options).generate() }
    }

    @Test func generateBasalSetSuspendOff() throws {
        let packet = DanaBasalSetSuspendOff()

        #expect(packet.opCode == 106)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBasalSetSuspendOn() throws {
        let packet = DanaBasalSetSuspendOn()

        #expect(packet.opCode == 105)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBasalSetTemporary() throws {
        let options = PacketBasalSetTemporary(temporaryBasalRatio: 200, temporaryBasalDuration: 1)
        let packet = DanaBasalSetTemporary(options: options)

        #expect(packet.opCode == 96)
        #expect(try packet.generate() == Data([200, 1]))
    }

    @Test func generateBolusCancelExtended() throws {
        let packet = DanaBolusCancelExtended()

        #expect(packet.opCode == 73)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBolusGet24Circf() throws {
        let packet = DanaBolusGet24CIRCFArray()

        #expect(packet.opCode == 82)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBolusGetCalculationInformation() throws {
        let packet = DanaBolusGetCalculationInformation()

        #expect(packet.opCode == 75)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBolusGetCircf() throws {
        let packet = DanaBolusGetCIRCFArray()

        #expect(packet.opCode == 78)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBolusGetOption() throws {
        let packet = DanaBolusGetOption()

        #expect(packet.opCode == 80)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBolusGetStepOptionInformation() throws {
        let packet = DanaBolusGetStepInformation()

        #expect(packet.opCode == 64)
        #expect(try packet.generate() == Data())
    }

    @Test func generateBolusSet24Circf_mmolPerL() throws {
        let options = PacketBolusSet24CIRCFArray(
            unit: 1,
            ic: Array(repeating: 0.5, count: 24),
            isf: Array(repeating: 1, count: 24)
        )
        let packet = DanaBolusSet24CIRCFArray(options: options)

        let expectedData = Data(
            Array(repeating: [1, 0], count: 24).flatMap { $0 } + Array(repeating: [100, 0], count: 24).flatMap { $0 }
        )
        #expect(packet.opCode == 83)
        #expect(try packet.generate() == expectedData)
    }

    @Test func generateBolusSet24Circf() throws {
        let options = PacketBolusSet24CIRCFArray(
            unit: 0,
            ic: Array(repeating: 0.5, count: 24),
            isf: Array(repeating: 1, count: 24)
        )
        let packet = DanaBolusSet24CIRCFArray(options: options)

        let expectedData = Data(Array(repeating: [1, 0], count: 48).flatMap { $0 })
        #expect(packet.opCode == 83)
        #expect(try packet.generate() == expectedData)
    }

    @Test func generateBolusSet24Circf_InvalidInput() {
        let optionsInvalidIc = PacketBolusSet24CIRCFArray(
            unit: 0,
            ic: Array(repeating: 0.5, count: 23),
            isf: Array(repeating: 1, count: 24)
        )
        let optionsInvalidIsf = PacketBolusSet24CIRCFArray(
            unit: 0,
            ic: Array(repeating: 0.5, count: 24),
            isf: Array(repeating: 1, count: 23)
        )

        let expectedError = NSError(
            domain: "INVALID_LENGTH",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Invalid length isf or ic"]
        )
        #expect(throws: expectedError) { try DanaBolusSet24CIRCFArray(options: optionsInvalidIc).generate() }
        #expect(throws: expectedError) { try DanaBolusSet24CIRCFArray(options: optionsInvalidIsf).generate() }
    }

    @Test func generateBolusSetExtended() throws {
        let options = PacketBolusSetExtended(extendedAmount: 5, extendedDurationInHalfHours: 4)
        let packet = DanaBolusSetExtended(options: options)

        #expect(packet.opCode == 71)
        #expect(try packet.generate() == Data([5, 0, 4]))
    }

    @Test func generateBolusSetOption() throws {
        let options = PacketBolusSetOption(
            extendedBolusOptionOnOff: 0,
            bolusCalculationOption: 1,
            missedBolusConfig: 1,
            missedBolus01StartHour: 0,
            missedBolus01StartMin: 0,
            missedBolus01EndHour: 0,
            missedBolus01EndMin: 0,
            missedBolus02StartHour: 0,
            missedBolus02StartMin: 0,
            missedBolus02EndHour: 0,
            missedBolus02EndMin: 0,
            missedBolus03StartHour: 0,
            missedBolus03StartMin: 0,
            missedBolus03EndHour: 0,
            missedBolus03EndMin: 0,
            missedBolus04StartHour: 0,
            missedBolus04StartMin: 0,
            missedBolus04EndHour: 0,
            missedBolus04EndMin: 0
        )
        let packet = DanaBolusSetOption(options: options)

        #expect(packet.opCode == 81)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
    }

    @Test func generateBolusStart_Speed12() throws {
        let options = PacketBolusStart(amount: 5, speed: .speed12)
        let packet = DanaBolusStart(options: options)

        #expect(packet.opCode == 74)
        #expect(try packet.generate() == Data([244, 1, 0]))
    }

    @Test func generateBolusStart_Speed30() throws {
        let options = PacketBolusStart(amount: 5, speed: .speed30)
        let packet = DanaBolusStart(options: options)

        #expect(packet.opCode == 74)
        #expect(try packet.generate() == Data([244, 1, 1]))
    }

    @Test func generateBolusStart_Speed60() throws {
        let options = PacketBolusStart(amount: 5, speed: .speed60)
        let packet = DanaBolusStart(options: options)

        #expect(packet.opCode == 74)
        #expect(try packet.generate() == Data([244, 1, 2]))
    }

    @Test func generateBolusStart_DanaI2Normal() throws {
        let options = PacketBolusStart(amount: 5, speed: .speed12, commandType: .normal)
        let packet = DanaBolusStart(options: options)

        #expect(try packet.generate() == Data([244, 1, 0, 0]))
    }

    @Test func generateBolusStart_DanaI2Algorithm() throws {
        let options = PacketBolusStart(amount: 5, speed: .speed12, commandType: .algorithm)
        let packet = DanaBolusStart(options: options)

        #expect(try packet.generate() == Data([244, 1, 0, 1]))
    }

    @Test func parseBolusStart_DanaI2HighByteError() throws {
        // Max bolus violation (0x0100) has a low byte of 0
        let packet = DanaBolusStart(options: PacketBolusStart(amount: 5, speed: .speed12, commandType: .normal))
        let data = Data([0xB2, 74, 0x00, 0x01])

        #expect(packet.parse(data: data, usingUtc: true).success == false)
        #expect(
            packet.transformBolusError(data: data).localizedDescription == DanaKitPumpManagerError.bolusMaxViolation
                .localizedDescription
        )
    }

    @Test func parseBolusStart_DanaI2Ok() throws {
        let packet = DanaBolusStart(options: PacketBolusStart(amount: 5, speed: .speed12, commandType: .normal))

        #expect(packet.parse(data: Data([0xB2, 74, 0x00, 0x00]), usingUtc: true).success == true)
    }

    @Test func parseHistory_SingleRecord() throws {
        // Bolus of 1.50U
        let data = Data([0xB2, 0x0F, 0x02, 23, 12, 5, 11, 0, 0, 0x80, 0x00, 0x96])
        let packet = DanaHistoryAll(options: PacketHistoryBase(from: nil, usingUtc: true))

        let items = try #require(packet.parse(data: data, usingUtc: true).data as? [HistoryItem])
        #expect(items.count == 1)
        #expect(items[0].code == HistoryCode.RECORD_TYPE_BOLUS)
        #expect(items[0].value == 1.5)
        #expect(items[0].raw == data)
    }

    @Test func parseHistory_BulkRecords() throws {
        // Dana-i2: bolus of 1.50U and a prime of 0.30U in one packet
        let data = Data([
            0xB2, 0x0F,
            0x02, 23, 12, 5, 11, 0, 0, 0x80, 0x00, 0x96,
            0x04, 23, 12, 5, 11, 5, 0, 0x00, 0x00, 0x1E
        ])
        let packet = DanaHistoryAll(options: PacketHistoryBase(from: nil, usingUtc: true))

        let items = try #require(packet.parse(data: data, usingUtc: true).data as? [HistoryItem])
        #expect(items.count == 2)
        #expect(items[0].code == HistoryCode.RECORD_TYPE_BOLUS)
        #expect(items[0].value == 1.5)
        #expect(items[0].raw == Data([0xB2, 0x0F, 0x02, 23, 12, 5, 11, 0, 0, 0x80, 0x00, 0x96]))
        #expect(items[1].code == HistoryCode.RECORD_TYPE_PRIME)
        #expect(items[1].value == 0.3)
        #expect(items[1].raw == Data([0xB2, 0x0F, 0x04, 23, 12, 5, 11, 5, 0, 0x00, 0x00, 0x1E]))
    }

    @Test func parseHistory_ExtendedBolus() throws {
        // Extended boluses of 1.50U which ended at 11:00 UTC. The first has the layout of a record from a
        // Dana-i, of a bolus that was cancelled after 35 minutes. The others ran for 1h30 and 4h16
        let packet = DanaHistoryAll(options: PacketHistoryBase(from: nil, usingUtc: true))
        let endDate = Date(timeIntervalSince1970: 1_701_774_000)

        for (param7, param8, minutes) in [(UInt8(35), UInt8(0xC0), 35.0), (30, 0xC1, 90), (16, 0xC4, 256)] {
            let data = Data([0xB2, 0x0F, 0x02, 23, 12, 5, 11, 0, param7, param8, 0x00, 0x96])
            let items = try #require(packet.parse(data: data, usingUtc: true).data as? [HistoryItem])

            #expect(items.first?.timestamp == endDate)
            #expect(items.first?.durationInMin == minutes)
            #expect(items.first?.bolusStartDate == endDate.addingTimeInterval(-minutes * 60))
        }
    }

    @Test func bolusDoseEndsAfterItsDuration() {
        let startDate = Date(timeIntervalSince1970: 1_701_774_000)
        let dose = DoseEntry.bolus(
            units: 1.5,
            deliveredUnits: 1.5,
            duration: 90 * 60,
            activationType: .manualNoRecommendation,
            insulinType: nil,
            startDate: startDate
        )

        #expect(dose.startDate == startDate)
        #expect(dose.endDate == startDate.addingTimeInterval(90 * 60))
    }

    @Test func parseHistory_DoneUpload() throws {
        let packet = DanaHistoryAll(options: PacketHistoryBase(from: nil, usingUtc: true))

        let items = try #require(packet.parse(data: Data([0xB2, 0x0F, 0x00, 0x00, 0x00]), usingUtc: true).data as? [HistoryItem])
        #expect(items.count == 1)
        #expect(items[0].code == HistoryCode.RECORD_TYPE_DONE_UPLOAD)
    }

    @Test func pumpCheckErrorText() throws {
        #expect(PeripheralManager.pumpCheckErrorText(nil) == "Pump error")
        #expect(PeripheralManager.pumpCheckErrorText(0x02) == "Occlusion")
        // Low battery comes first when more flags are set
        #expect(PeripheralManager.pumpCheckErrorText(0x03) == "Low battery")
        #expect(PeripheralManager.pumpCheckErrorText(0x80) == "Pump error (0x80)")
    }

    @Test func parseBolusStart_OldPumpError() throws {
        let packet = DanaBolusStart(options: PacketBolusStart(amount: 5, speed: .speed12))
        let data = Data([0xB2, 74, 0x10])

        #expect(packet.parse(data: data, usingUtc: true).success == false)
        #expect(
            packet.transformBolusError(data: data).localizedDescription == DanaKitPumpManagerError.bolusMaxViolation
                .localizedDescription
        )
    }

    @Test func generateBolusStop() throws {
        let packet = DanaBolusStop()

        #expect(packet.opCode == 68)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralAvgBolus() throws {
        let packet = DanaGeneralAvgBolus()

        #expect(packet.opCode == 16)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralClearUserTimeChangeFlag() throws {
        let packet = DanaGeneralClearUserTimeChangeFlag()

        #expect(packet.opCode == 35)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralGetDecRatio() throws {
        let packet = DanaGeneralGetPumpDecRatio()

        #expect(packet.opCode == 128)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralGetInitialScreenInformation() throws {
        let packet = DanaGeneralGetInitialScreenInformation()

        #expect(packet.opCode == 2)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralGetPumpCheck() throws {
        let packet = DanaGeneralGetPumpCheck()

        #expect(packet.opCode == 33)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralGetPumpTime() throws {
        let packet = DanaGeneralGetPumpTime()

        #expect(packet.opCode == 112)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralGetPumpTimeWithUtc() throws {
        let packet = DanaGeneralGetPumpTimeUtcWithTimezone()

        #expect(packet.opCode == 120)
        #expect(try packet.generate() == Data())
    }

    /// The pump is in UTC+9. The exact date should not depend on that, or on the time zone of the phone
    @Test func parseGeneralGetPumpTimeWithUtc() throws {
        let packet = DanaGeneralGetPumpTimeUtcWithTimezone()
        let response = packet.parse(data: Data([0xB2, 0x78, 23, 12, 5, 11, 0, 0, 9]), usingUtc: true)
        let data = try #require(response.data as? PacketGeneralGetPumpTimeUtcWithTimezone)

        #expect(data.date == Date(timeIntervalSince1970: 1_701_774_000))
        #expect(data.timezoneOffset == 9)
    }

    @Test func historyRequestsGetMoreTime() {
        let history = DanaHistoryAll(options: PacketHistoryBase(from: nil, usingUtc: true))

        #expect(PeripheralManager.timeout(opCode: history.opCode) == 21)
        #expect(PeripheralManager.timeout(opCode: DanaPacketType.OPCODE_REVIEW__BOLUS) == 21)
        #expect(PeripheralManager.timeout(opCode: DanaGeneralGetPumpTime().opCode) == 4)
        #expect(PeripheralManager.timeout(opCode: DanaBolusStop().opCode) == 4)
    }

    @Test func generateGeneralGetShippingInformation() throws {
        let packet = DanaGeneralGetShippingInformation()

        #expect(packet.opCode == 32)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralGetShippingVersion() throws {
        let packet = DanaGeneralGetShippingVersion()

        #expect(packet.opCode == 129)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralGetUserOption() throws {
        let packet = DanaGeneralGetUserOption()

        #expect(packet.opCode == 114)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralGetUserTimeChangeFlag() throws {
        let packet = DanaGeneralGetUserTimeChangeFlag()

        #expect(packet.opCode == 34)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralKeepConnection() throws {
        let packet = DanaGeneralKeepConnection()

        #expect(packet.opCode == 255)
        #expect(try packet.generate() == Data())
    }

    @Test func generateGeneralSaveHistory() throws {
        let options = PacketGeneralSaveHistory(
            historyType: 1,
            historyDate: Date(timeIntervalSince1970: 1_701_774_000),
            historyCode: 1,
            historyValue: 1
        )
        let packet = DanaGeneralSaveHistory(options: options)

        #expect(packet.opCode == 224)
        #expect(try packet.generate() == Data([1, 23, 12, 5, 11, 0, 0, 1, 1, 0]))
    }

    @Test func generateGeneralSetHistoryUploadMode_TurnOff() throws {
        let options = PacketGeneralSetHistoryUploadMode(mode: 0)
        let packet = DanaGeneralSetHistoryUploadMode(options: options)

        #expect(packet.opCode == 37)
        #expect(try packet.generate() == Data([0]))
    }

    @Test func generateGeneralSetHistoryUploadMode_TurnOn() throws {
        let options = PacketGeneralSetHistoryUploadMode(mode: 1)
        let packet = DanaGeneralSetHistoryUploadMode(options: options)

        #expect(packet.opCode == 37)
        #expect(try packet.generate() == Data([1]))
    }

    @Test func generateGeneralSetPumpTime() throws {
        // 2023-12-05T11:00:00.000 UTC
        let time = Date(timeIntervalSince1970: 1_701_774_000)
        let options = PacketGeneralSetPumpTime(time: time)
        let packet = DanaGeneralSetPumpTime(options: options)

        // This packet sets the pump's clock to the phone's local time, so the expected bytes
        // depend on the time zone the tests run in (12:00 in CET, 03:00 in PST, 11:00 in UTC).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let local = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: time)
        let expected = Data([
            local.year! - 2000, local.month!, local.day!, local.hour!, local.minute!, local.second!
        ].map { UInt8($0) })

        #expect(packet.opCode == 113)
        #expect(try packet.generate() == expected)
    }

    @Test func generateGeneralSetPumpTimeWithTimezone() throws {
        let options = PacketGeneralSetPumpTimeUtcWithTimezone(time: Date(timeIntervalSince1970: 1_701_774_000), zoneOffset: 1)
        let packet = DanaGeneralSetPumpTimeUtcWithTimezone(options: options)

        #expect(packet.opCode == 121)
        #expect(try packet.generate() == Data([23, 12, 5, 11, 0, 0, 1]))
    }

    @Test func generateGeneralSetUserOption() throws {
        let options = PacketGeneralSetUserOption(
            isTimeDisplay24H: true,
            isButtonScrollOnOff: true,
            beepAndAlarm: 0,
            lcdOnTimeInSec: 10,
            backlightOnTimeInSec: 10,
            selectedLanguage: 1,
            units: 1,
            shutdownHour: 0,
            lowReservoirRate: 20,
            cannulaVolume: 250,
            refillAmount: 7,
            targetBg: 55,
            autoLock: nil
        )
        let packet = DanaGeneralSetUserOption(options: options)

        #expect(packet.opCode == 115)
        #expect(try packet.generate() == Data([0, 1, 0, 10, 10, 1, 1, 0, 20, 250, 0, 7, 0, 55, 0]))
    }

    @Test func generateGeneralSetUserOption_DanaI2() throws {
        let options = PacketGeneralSetUserOption(
            isTimeDisplay24H: true,
            isButtonScrollOnOff: true,
            beepAndAlarm: 0,
            lcdOnTimeInSec: 10,
            backlightOnTimeInSec: 10,
            selectedLanguage: 1,
            units: 1,
            shutdownHour: 0,
            lowReservoirRate: 20,
            cannulaVolume: 250,
            refillAmount: 7,
            targetBg: 55,
            autoLock: true
        )
        let packet = DanaGeneralSetUserOption(options: options)

        #expect(try packet.generate() == Data([0, 1, 0, 10, 10, 1, 1, 0, 20, 250, 0, 7, 0, 55, 0, 1]))
    }

    @Test func parseGeneralGetUserOption_AutoLock() throws {
        // 21 bytes of user options, the last one is AutoLock
        var data = Data([0xB2, 0x72, 0, 1, 1, 10, 10, 1, 1, 0, 20, 250, 0, 7, 0, 1, 2, 3, 4, 5, 55, 0])
        let packet = DanaGeneralGetUserOption()

        #expect((packet.parse(data: data, usingUtc: true).data as? PacketGeneralGetUserOption)?.autoLock == nil)

        data.append(0x01)
        #expect((packet.parse(data: data, usingUtc: true).data as? PacketGeneralGetUserOption)?.autoLock == true)
    }

    @Test func generateHistoryAlarmFromDate() throws {
        let options = PacketHistoryBase(from: Date(timeIntervalSince1970: 1_701_774_000), usingUtc: true)
        let packet = DanaHistoryAlarm(options: options)

        #expect(packet.opCode == 25)
        #expect(try packet.generate() == Data([23, 12, 5, 11, 0, 0]))
    }

    @Test func generateHistoryAlarm() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryAlarm(options: options)

        #expect(packet.opCode == 25)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistoryAll() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryAll(options: options)

        #expect(packet.opCode == 31)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistoryBasal() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryBasal(options: options)

        #expect(packet.opCode == 26)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistoryBloodGlucose() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryBloodGlucose(options: options)

        #expect(packet.opCode == 21)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistoryBolus() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryBolus(options: options)

        #expect(packet.opCode == 17)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistoryCarbohydrates() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryCarbohydrates(options: options)

        #expect(packet.opCode == 22)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistoryDaily() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryDaily(options: options)

        #expect(packet.opCode == 18)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistoryPrime() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryPrime(options: options)

        #expect(packet.opCode == 19)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistoryRefill() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryRefill(options: options)

        #expect(packet.opCode == 20)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistorySuspend() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistorySuspend(options: options)

        #expect(packet.opCode == 24)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateHistoryTemporary() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaHistoryTemporary(options: options)

        #expect(packet.opCode == 23)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateLoopHistoryEventsFromDateInUTC() throws {
        let options = PacketHistoryBase(from: Date(timeIntervalSince1970: 1_701_774_000), usingUtc: true)
        let packet = DanaLoopHistoryEvents(options: options)

        #expect(packet.opCode == 194)
        #expect(try packet.generate() == Data([23, 12, 5, 11, 0, 0]))
    }

    @Test func generateLoopHistoryEvents() throws {
        let options = PacketHistoryBase(from: nil, usingUtc: true)
        let packet = DanaLoopHistoryEvents(options: options)

        #expect(packet.opCode == 194)
        #expect(try packet.generate() == Data([0, 1, 1, 0, 0, 0]))
    }

    @Test func generateLoopSetHistoryEvent() throws {
        let options = PacketLoopSetEventHistory(
            packetType: LoopHistoryEvents.carbs,
            time: Date(timeIntervalSince1970: 1_701_774_000),
            param1: 0,
            param2: 0
        )
        let packet = DanaLoopSetEventHistory(options: options)

        #expect(packet.opCode == 195)
        #expect(try packet.generate() == Data([14, 23, 12, 5, 11, 0, 0, 0, 0, 0, 0]))
    }

    @Test func generateLoopSetTemporaryBasal() throws {
        let options = PacketLoopSetTemporaryBasal(percent: 200, duration: .min30)
        let packet = DanaLoopSetTemporaryBasal(options: options)

        #expect(packet.opCode == 193)
        #expect(try packet.generate() == Data([200, 0, 160]))
    }

    @Test func generateLoopSetTemporaryBasalPercentGreaterThan500() throws {
        let options = PacketLoopSetTemporaryBasal(percent: 750, duration: .min15)
        let packet = DanaLoopSetTemporaryBasal(options: options)

        #expect(packet.opCode == 193)
        #expect(try packet.generate() == Data([244, 1, 150]))
    }
}
