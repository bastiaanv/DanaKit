import Foundation

/// Collects the chunks received from the pump and splits them into messages.
/// A chunk can hold a part of a message, but also the end of one message and the start of the next
struct ReadBuffer {
    enum Result: Equatable {
        /// The message is still being assembled
        case incomplete
        /// A complete raw message, ready to be decrypted
        case message(Data)
        /// The buffer did not hold a valid message and has been cleared
        case invalid(Data)
        /// The received data cannot be interpreted at all. The connection should be dropped
        case unrecoverable(Data)
    }

    private static let startBytes: [UInt8] = [0xA5, 0xAA] // Normal, encrypted
    private static let endBytes: [UInt8] = [0x5A, 0xEE] // Normal, encrypted

    /// Start(2) + length(1) + checksum(2) + end(2)
    private static let overhead = 7

    private(set) var data = Data()
    private(set) var updatedAt: Date?

    mutating func append(_ chunk: Data) {
        data.append(chunk)
        updatedAt = Date.now
    }

    mutating func clear() {
        data = Data()
        updatedAt = nil
    }

    /// Takes the first message out of the buffer. Call this until it does not return a message anymore.
    /// `encrypted` tells which start byte to look for first when there is old data in front of the message
    mutating func nextMessage(encrypted: Bool) -> Result {
        guard data.count >= 6 else {
            return .incomplete
        }

        if !Self.startBytes.contains(data[0]) || !Self.startBytes.contains(data[1]) {
            // The buffer does not start with the opening bytes. Check if the buffer is filled with old data
            let startBytes = encrypted ? Self.startBytes.reversed() : Self.startBytes
            guard let start = startBytes.lazy.compactMap({ [data] in data.firstIndex(of: $0) }).first else {
                let received = data
                clear()
                return .unrecoverable(received)
            }

            data = Data(data[start...])
            guard data.count >= 6 else {
                return .incomplete
            }
        }

        let messageLength = Int(data[2]) + Self.overhead
        guard data.count >= messageLength else {
            return .incomplete
        }

        guard Self.endBytes.contains(data[messageLength - 2]), Self.endBytes.contains(data[messageLength - 1]) else {
            // Get rid of the buffer, otherwise every following message would be appended to it
            // and this connection would never receive anything again
            let received = data
            clear()
            return .invalid(received)
        }

        let message = Data(data.prefix(messageLength))
        data = Data(data.dropFirst(messageLength))
        if data.isEmpty {
            updatedAt = nil
        }
        return .message(message)
    }
}
