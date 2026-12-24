@testable import DanaKit
import Foundation
import Testing

/// The messages have the layout of a history upload of a Dana-i, without the encryption and with other dates
struct ReadBufferTests {
    private let prime = Self.message([0xB2, 0x1F, 0x04, 23, 12, 5, 11, 5, 17, 0x50, 0x03, 0x66])
    private let refill = Self.message([0xB2, 0x1F, 0x05, 23, 12, 5, 11, 3, 19, 0x52, 0x75, 0x30])
    private let done = Self.message([0xB2, 0x1F, 0x00, 0x04, 0x00])

    private static func message(_ content: [UInt8]) -> Data {
        Data([0xAA, 0xAA, UInt8(content.count)] + content + [0x12, 0x34, 0xEE, 0xEE])
    }

    private func messages(from chunks: [Data]) -> [Data] {
        var buffer = ReadBuffer()
        var messages: [Data] = []
        for chunk in chunks {
            buffer.append(chunk)
            while case let .message(message) = buffer.nextMessage(encrypted: true) {
                messages.append(message)
            }
        }
        return messages
    }

    /// A history upload as a Dana-i sent it, chunk by chunk, after the BLE5 encryption has been removed.
    /// The chunk of 21 bytes holds the end of the second record and all of the third.
    /// Only the dates, the amounts and the name of the pump have been changed
    @Test func historyUploadOfARealPump() throws {
        let chunks = [
            "aaaa", "0c", "5aec", "8bff", "ff", "8ae3", "f6", "aaab", "f391", "dc", "12ee", "ee", "aaaa",
            "0c5a", "ec", "8bff", "ff8a", "e3f6", "af", "b8f0", "39", "c2c1",
            "eeeeaaaa0c5aec8affff8ae3f097ba9227fbc9eeee", "aaaa", "0c", "5aec", "87ff",
            "ff8ae3f097aef9af778beeee", "aaaa", "05", "5aec", "8fec", "f32aa0ee", "ee"
        ].map { hex in
            Data(stride(from: 0, to: hex.count, by: 2).map { offset in
                let start = hex.index(hex.startIndex, offsetBy: offset)
                return UInt8(hex[start ..< hex.index(start, offsetBy: 2)], radix: 16)!
            })
        }

        let packet = DanaHistoryAll(options: PacketHistoryBase(from: nil, usingUtc: true))
        let items = try messages(from: chunks).flatMap { message in
            var params = DanaKitEncryption.DecryptParam(
                data: message,
                deviceName: DEVICE_NAME,
                enhancedEncryption: 2,
                isEncryptionMode: false,
                pairingKeyLength: 0,
                randomPairingKeyLength: 0,
                ble5KeyLength: 6,
                timeSecret: Data(),
                passwordSecret: Data(),
                passKeySecret: Data(),
                passKeySecretBackup: Data()
            )
            let content = try DanaKitEncryption().decrypt(&params).data
            return try #require(packet.parse(data: content, usingUtc: true).data as? [HistoryItem])
        }

        #expect(items.map(\.code) == [
            HistoryCode.RECORD_TYPE_PRIME,
            HistoryCode.RECORD_TYPE_PRIME,
            HistoryCode.RECORD_TYPE_REFILL,
            HistoryCode.RECORD_TYPE_UNKNOWN, // 0x08, not supported
            HistoryCode.RECORD_TYPE_DONE_UPLOAD
        ])
        #expect(items.prefix(3).map(\.value) == [0.3, 9.5, 250])
        #expect(items[2].timestamp == Date(timeIntervalSince1970: 1_701_774_204))
    }

    @Test func twoMessagesInOneChunk() {
        #expect(messages(from: [prime + refill]) == [prime, refill])
    }

    @Test func endOfOneMessageAndStartOfTheNextInOneChunk() {
        let upload = prime + refill + done
        let expected = [prime, refill, done]

        // Every way to split the upload into three chunks
        for first in 0 ... upload.count {
            for second in first ... upload.count {
                let chunks = [upload[..<first], upload[first ..< second], upload[second...]].map { Data($0) }
                #expect(messages(from: chunks) == expected, "Split at \(first) and \(second)")
            }
        }
    }

    @Test func oldDataInFrontOfAMessageIsDropped() {
        #expect(messages(from: [Data([0x01, 0x02, 0x03]) + prime]) == [prime])
    }

    @Test func strayStartByteOfTheOtherKindInOldDataIsSkipped() {
        let normal = Data([0xA5, 0xA5]) + prime.dropFirst(2).dropLast(2) + Data([0x5A, 0x5A])

        var buffer = ReadBuffer()
        buffer.append(Data([0x01, 0xA5, 0x02]) + prime)
        #expect(buffer.nextMessage(encrypted: true) == .message(prime))

        buffer.append(Data([0x01, 0xAA, 0x02]) + normal)
        #expect(buffer.nextMessage(encrypted: false) == .message(normal))
    }

    @Test func onlyOpeningBytesLeftAfterDroppingOldData() {
        #expect(messages(from: [Data([1, 2, 3, 4]) + prime.prefix(2), prime.dropFirst(2)]) == [prime])
    }

    @Test func invalidDataDoesNotBlockTheNextMessage() {
        var buffer = ReadBuffer()
        let invalid = prime.dropLast(2) + Data([0x00, 0x00])
        buffer.append(invalid)
        #expect(buffer.nextMessage(encrypted: true) == .invalid(invalid))

        buffer.append(refill)
        #expect(buffer.nextMessage(encrypted: true) == .message(refill))
        #expect(buffer.nextMessage(encrypted: true) == .incomplete)
        #expect(buffer.updatedAt == nil)
    }

    @Test func dataWithoutStartBytesIsUnrecoverable() {
        var buffer = ReadBuffer()
        let data = Data([1, 2, 3, 4, 5, 6])
        buffer.append(data)
        #expect(buffer.nextMessage(encrypted: true) == .unrecoverable(data))
    }
}
