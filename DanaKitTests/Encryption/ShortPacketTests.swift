@testable import DanaKit
import Foundation
import Testing

/// Packets with a valid length and checksum, but with less content than a real pump sends
struct ShortPacketTests {
    private let invalidLength = NSError(domain: "Invalid content length", code: 0, userInfo: nil)

    /// Builds a packet the way the pump does: header, content, checksum and end bytes
    private func packet(_ content: [UInt8], enhancedEncryption: UInt8) -> Data {
        let encryption = DanaKitEncryption()
        let crc = encryption.generateCrc(
            buffer: Data(content),
            enhancedEncryption: enhancedEncryption,
            isEncryptionCommand: true
        )

        var data = Data([0xA5, 0xA5, UInt8(content.count)] + content + [UInt8(crc >> 8), UInt8(crc & 0xFF), 0x5A, 0x5A])
        return encryption.encodePacketSerialNumber(buffer: &data, deviceName: DEVICE_NAME)
    }

    private func decrypt(_ data: Data, enhancedEncryption: UInt8 = 2) throws -> DanaKitEncryption.DecryptReturn {
        var params = DanaKitEncryption.DecryptParam(
            data: data,
            deviceName: DEVICE_NAME,
            enhancedEncryption: enhancedEncryption,
            isEncryptionMode: true,
            pairingKeyLength: 0,
            randomPairingKeyLength: 0,
            ble5KeyLength: 0,
            timeSecret: Data([]),
            passwordSecret: Data([]),
            passKeySecret: Data([]),
            passKeySecretBackup: Data([0x12, 0x34])
        )
        return try DanaKitEncryption().decrypt(&params)
    }

    @Test(arguments: [0, 1, 2] as [UInt8]) func throwsWithoutContent(enhancedEncryption: UInt8) {
        #expect(throws: invalidLength) {
            try decrypt(packet([], enhancedEncryption: enhancedEncryption), enhancedEncryption: enhancedEncryption)
        }
    }

    @Test(arguments: [0, 1, 2] as [UInt8]) func throwsWithoutOperationCode(enhancedEncryption: UInt8) {
        #expect(throws: invalidLength) {
            try decrypt(packet([0x02], enhancedEncryption: enhancedEncryption), enhancedEncryption: enhancedEncryption)
        }
    }

    @Test(arguments: 0 ..< 7) func throwsWhenShorterThanAnEmptyPacket(length: Int) {
        #expect(throws: invalidLength) {
            try decrypt(Data([0xA5, 0xA5, 0x00, 0x00, 0x00, 0x5A, 0x5A].prefix(length)))
        }
    }

    /// The pump can repeat its answer to PUMP_CHECK without a payload, which has to stay valid
    @Test func acceptsAnAnswerWithoutPayload() throws {
        let result = try decrypt(packet([0x02, 0x00], enhancedEncryption: 2))

        #expect(result.data == Data([0x02, 0x00]))
    }

    @Test func throwsWhenCheckPassKeyHasNoResult() {
        #expect(throws: invalidLength) {
            try decrypt(packet([0x02, 0xD0], enhancedEncryption: 2))
        }
    }

    @Test func checkPassKeyRestoresTheSecret() throws {
        let result = try decrypt(packet([0x02, 0xD0, 0x00], enhancedEncryption: 2))

        #expect(result.passKeySecret == Data([0x12, 0x34]))
    }

    @Test(arguments: [[0x02, 0xD2], [0x02, 0xD2, 0x01]] as [[UInt8]]) func throwsWhenPassKeyIsIncomplete(content: [UInt8]) {
        #expect(throws: invalidLength) {
            try decrypt(packet(content, enhancedEncryption: 2))
        }
    }

    @Test func readsACompletePassKey() throws {
        let result = try decrypt(packet([0x02, 0xD2, 0x01, 0x02], enhancedEncryption: 2))

        #expect(result.passKeySecret == Data([0x01, 0x02]))
        #expect(result.passKeySecretBackup == Data([0x01, 0x02]))
    }

    /// The way a packet from the pump gets here
    @Test func decodingAShortPacketGivesNoData() {
        let encryption = DanaKitEncryption()
        encryption.setEnhancedEncryption(2)

        #expect(encryption.decodePacket(buffer: packet([0x02], enhancedEncryption: 2), deviceName: DEVICE_NAME).isEmpty)
    }
}
