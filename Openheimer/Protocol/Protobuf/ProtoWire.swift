import Foundation

/// Minimal protobuf (proto3) wire-format support.
///
/// Openheimer talks to a small, fixed set of Tesla messages, so instead of pulling in a code
/// generator and runtime dependency we encode/decode exactly the fields we use, by hand, with field
/// numbers copied from teslamotors/vehicle-command `pkg/protocol/protobuf/*.proto` (Apache-2.0).
enum WireType: UInt8 {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case fixed32 = 5
}

enum ProtoError: Error, Equatable {
    case truncated
    case malformedVarint
    case unsupportedWireType(UInt8)
    case invalidFieldNumber
}

struct ProtoWriter {
    private(set) var data = Data()

    mutating func writeVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8(truncatingIfNeeded: v) | 0x80)
            v >>= 7
        }
        data.append(UInt8(v))
    }

    mutating func writeTag(_ field: Int, _ wire: WireType) {
        writeVarint(UInt64(field) << 3 | UInt64(wire.rawValue))
    }

    /// proto3 scalar: omitted when zero unless `force` (used for members of a `oneof`).
    mutating func uint32(_ field: Int, _ value: UInt32, force: Bool = false) {
        guard value != 0 || force else { return }
        writeTag(field, .varint)
        writeVarint(UInt64(value))
    }

    mutating func enumValue(_ field: Int, _ value: Int32, force: Bool = false) {
        guard value != 0 || force else { return }
        writeTag(field, .varint)
        // Negative enum values are sign-extended to 64 bits per the protobuf spec.
        writeVarint(UInt64(bitPattern: Int64(value)))
    }

    mutating func fixed32(_ field: Int, _ value: UInt32, force: Bool = false) {
        guard value != 0 || force else { return }
        writeTag(field, .fixed32)
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    /// proto3 bytes: omitted when empty unless `force`.
    mutating func bytes(_ field: Int, _ value: Data, force: Bool = false) {
        guard !value.isEmpty || force else { return }
        writeTag(field, .lengthDelimited)
        writeVarint(UInt64(value.count))
        data.append(value)
    }

    /// Embedded message: always written (presence is meaningful for messages).
    mutating func message(_ field: Int, _ encoded: Data) {
        writeTag(field, .lengthDelimited)
        writeVarint(UInt64(encoded.count))
        data.append(encoded)
    }
}

/// A decoded protobuf message: every field occurrence, in order. Accessors follow proto3
/// "last value wins" semantics. Unknown fields are retained but ignored by callers.
struct ProtoFields {
    enum Value: Equatable {
        case varint(UInt64)
        case fixed64(UInt64)
        case fixed32(UInt32)
        case bytes(Data)
    }

    private(set) var entries: [(field: Int, value: Value)] = []

    init(_ input: Data) throws {
        let buffer = [UInt8](input)
        var index = 0

        func readVarint() throws -> UInt64 {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard index < buffer.count else { throw ProtoError.truncated }
                let byte = buffer[index]
                index += 1
                if shift >= 64 { throw ProtoError.malformedVarint }
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
        }

        while index < buffer.count {
            let key = try readVarint()
            let field = Int(key >> 3)
            guard field > 0, field <= 536_870_911 else { throw ProtoError.invalidFieldNumber }
            switch UInt8(key & 0x7) {
            case WireType.varint.rawValue:
                entries.append((field: field, value: Value.varint(try readVarint())))
            case WireType.fixed64.rawValue:
                guard index + 8 <= buffer.count else { throw ProtoError.truncated }
                var v: UInt64 = 0
                for i in 0..<8 { v |= UInt64(buffer[index + i]) << (8 * UInt64(i)) }
                index += 8
                entries.append((field: field, value: Value.fixed64(v)))
            case WireType.lengthDelimited.rawValue:
                let length = try readVarint()
                guard length <= UInt64(buffer.count - index) else { throw ProtoError.truncated }
                let end = index + Int(length)
                entries.append((field: field, value: Value.bytes(Data(buffer[index..<end]))))
                index = end
            case WireType.fixed32.rawValue:
                guard index + 4 <= buffer.count else { throw ProtoError.truncated }
                var v: UInt32 = 0
                for i in 0..<4 { v |= UInt32(buffer[index + i]) << (8 * UInt32(i)) }
                index += 4
                entries.append((field: field, value: Value.fixed32(v)))
            case let other:
                throw ProtoError.unsupportedWireType(other)
            }
        }
    }

    private func last(_ field: Int) -> Value? {
        entries.last(where: { $0.field == field })?.value
    }

    func has(_ field: Int) -> Bool { entries.contains { $0.field == field } }

    func varint(_ field: Int) -> UInt64? {
        if case .varint(let v)? = last(field) { return v }
        return nil
    }

    func uint32(_ field: Int) -> UInt32 { UInt32(truncatingIfNeeded: varint(field) ?? 0) }

    func int32(_ field: Int) -> Int32 { Int32(truncatingIfNeeded: varint(field) ?? 0) }

    func fixed32(_ field: Int) -> UInt32? {
        if case .fixed32(let v)? = last(field) { return v }
        return nil
    }

    func bytes(_ field: Int) -> Data? {
        if case .bytes(let v)? = last(field) { return v }
        return nil
    }

    func message(_ field: Int) throws -> ProtoFields? {
        guard let raw = bytes(field) else { return nil }
        return try ProtoFields(raw)
    }

    /// The highest-numbered-last occurrence among a set of `oneof` members, i.e. which member is set.
    func oneofCase(_ fields: Set<Int>) -> Int? {
        entries.last(where: { fields.contains($0.field) })?.field
    }
}
