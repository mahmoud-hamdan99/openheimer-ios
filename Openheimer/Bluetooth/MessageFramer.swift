import Foundation

/// BLE message framing (protocol.md "BLE"; vehicle-command pkg/connector/ble/ble.go):
/// every message is preceded by its 2-byte big-endian length; messages are written in chunks no
/// larger than the ATT payload; the receiver reassembles chunks and discards a partial buffer if
/// more than one second passes between chunks.
enum MessageFramer {
    static let maxMessageSize = 1024
    static let interChunkTimeout: TimeInterval = 1.0

    enum FramingError: Error, Equatable { case messageTooLarge, invalidChunkSize }

    static func frame(_ message: Data) throws -> Data {
        guard message.count <= maxMessageSize else { throw FramingError.messageTooLarge }
        var out = Data([UInt8(message.count >> 8), UInt8(message.count & 0xFF)])
        out.append(message)
        return out
    }

    static func chunks(of framed: Data, size: Int) throws -> [Data] {
        guard size > 0 else { throw FramingError.invalidChunkSize }
        var result: [Data] = []
        var index = framed.startIndex
        while index < framed.endIndex {
            let end = framed.index(index, offsetBy: size, limitedBy: framed.endIndex) ?? framed.endIndex
            result.append(Data(framed[index..<end]))
            index = end
        }
        return result
    }

    struct Reassembler {
        private var buffer = Data()
        private var lastReceive: Date = .distantPast

        /// Adds a received chunk and returns every complete message now available.
        mutating func ingest(_ chunk: Data, at now: Date = Date()) -> [Data] {
            if now.timeIntervalSince(lastReceive) > MessageFramer.interChunkTimeout { buffer.removeAll() }
            lastReceive = now
            buffer.append(chunk)
            var messages: [Data] = []
            while buffer.count >= 2 {
                let bytes = [UInt8](buffer.prefix(2))
                let length = Int(bytes[0]) << 8 | Int(bytes[1])
                if length > MessageFramer.maxMessageSize {
                    buffer.removeAll()   // corrupt stream: drop everything, like ble.go flush()
                    break
                }
                guard buffer.count >= 2 + length else { break }
                messages.append(Data(buffer.dropFirst(2).prefix(length)))
                buffer = Data(buffer.dropFirst(2 + length))
            }
            return messages
        }

        mutating func reset() { buffer.removeAll(); lastReceive = .distantPast }
    }
}
