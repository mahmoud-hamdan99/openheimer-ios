import XCTest
@testable import Openheimer

final class DoorRoutingTests: XCTestCase {
    func testLeftHandDriveMapping() {
        XCTAssertEqual(Door.frontLeft.closureField(for: .left), .frontDriverDoor)
        XCTAssertEqual(Door.frontRight.closureField(for: .left), .frontPassengerDoor)
        XCTAssertEqual(Door.rearLeft.closureField(for: .left), .rearDriverDoor)
        XCTAssertEqual(Door.rearRight.closureField(for: .left), .rearPassengerDoor)
    }

    func testRightHandDriveMapping() {
        XCTAssertEqual(Door.frontLeft.closureField(for: .right), .frontPassengerDoor)
        XCTAssertEqual(Door.frontRight.closureField(for: .right), .frontDriverDoor)
        XCTAssertEqual(Door.rearLeft.closureField(for: .right), .rearPassengerDoor)
        XCTAssertEqual(Door.rearRight.closureField(for: .right), .rearDriverDoor)
    }

    func testMappingIsABijectionForEachSide() {
        for side in SteeringSide.allCases {
            let fields = Door.allCases.map { $0.closureField(for: side) }
            XCTAssertEqual(Set(fields).count, 4, "two doors share a field for \(side)")
        }
    }

    func testFrontAndRearNeverSwap() {
        for side in SteeringSide.allCases {
            for door in Door.allCases {
                let field = door.closureField(for: side)
                let fieldIsFront = field == .frontDriverDoor || field == .frontPassengerDoor
                XCTAssertEqual(door.isFront, fieldIsFront)
            }
        }
    }

    func testVINValidation() {
        XCTAssertEqual(VIN.normalize(" 7saygdee5nf123456 "), "7SAYGDEE5NF123456")
        XCTAssertNil(VIN.normalize("7SAYGDEE5NF12345"))          // 16 chars
        XCTAssertNil(VIN.normalize("7SAYGDEE5NFI23456"))         // contains I
        XCTAssertEqual(VIN.masked("7SAYGDEE5NF123456"), String(repeating: "•", count: 11) + "123456")
    }
}

final class FramingTests: XCTestCase {
    func testFrameAndChunk() throws {
        let message = Data((0..<50).map { UInt8($0) })
        let framed = try MessageFramer.frame(message)
        XCTAssertEqual(Array(framed.prefix(2)), [0x00, 0x32])
        let chunks = try MessageFramer.chunks(of: framed, size: 20)
        XCTAssertEqual(chunks.map(\.count), [20, 20, 12])
        XCTAssertEqual(chunks.reduce(Data(), +), framed)
    }

    func testReassemblyAcrossChunksAndMultipleMessages() throws {
        let a = Data(repeating: 0xAA, count: 30), b = Data(repeating: 0xBB, count: 3)
        var stream = try MessageFramer.frame(a)
        stream.append(try MessageFramer.frame(b))
        var r = MessageFramer.Reassembler()
        let t = Date()
        var out: [Data] = []
        for chunk in try MessageFramer.chunks(of: stream, size: 7) { out += r.ingest(chunk, at: t) }
        XCTAssertEqual(out, [a, b])
    }

    func testStalePartialMessageIsDiscarded() throws {
        let framed = try MessageFramer.frame(Data(repeating: 1, count: 10))
        var r = MessageFramer.Reassembler()
        let t = Date()
        XCTAssertEqual(r.ingest(framed.prefix(5), at: t), [])
        // More than 1 s later: old fragment dropped, fresh message parses cleanly.
        let fresh = try MessageFramer.frame(Data([9]))
        XCTAssertEqual(r.ingest(fresh, at: t.addingTimeInterval(1.5)), [Data([9])])
    }

    func testOversizeLengthClearsBuffer() {
        var r = MessageFramer.Reassembler()
        XCTAssertEqual(r.ingest(Data([0xFF, 0xFF, 0x01])), [])
        XCTAssertThrowsError(try MessageFramer.frame(Data(count: 1025)))
    }
}

final class SlidingWindowTests: XCTestCase {
    func testReplayProtection() {
        var w = SlidingWindow()
        XCTAssertTrue(w.accept(10))
        XCTAssertFalse(w.accept(10))            // duplicate
        XCTAssertTrue(w.accept(12))
        XCTAssertTrue(w.accept(11))             // out of order, first time
        XCTAssertFalse(w.accept(11))            // replay of out-of-order counter
        XCTAssertTrue(w.accept(100))
        XCTAssertFalse(w.accept(60))            // older than the 32-message window
        XCTAssertTrue(w.accept(90))
        XCTAssertFalse(w.accept(90))
    }
}

final class ParkJudgeTests: XCTestCase {
    func testStrictPolicy() {
        XCTAssertEqual(DoorCommandService.judge(.init(shiftState: .park, speed: nil), acceptInactiveGear: false), .parked(inferred: false))
        XCTAssertEqual(DoorCommandService.judge(.init(shiftState: .drive, speed: 0), acceptInactiveGear: true), .notParked("D"))
        XCTAssertEqual(DoorCommandService.judge(.init(shiftState: .reverse, speed: 0), acceptInactiveGear: true), .notParked("R"))
        XCTAssertEqual(DoorCommandService.judge(.init(shiftState: .neutral, speed: 0), acceptInactiveGear: true), .notParked("N"))
        if case .unverified = DoorCommandService.judge(.init(shiftState: .invalid, speed: 0), acceptInactiveGear: false) {} else { XCTFail() }
        if case .unverified = DoorCommandService.judge(.init(shiftState: nil, speed: nil), acceptInactiveGear: false) {} else { XCTFail() }
    }

    func testInactiveGearPolicyRequiresZeroSpeed() {
        XCTAssertEqual(DoorCommandService.judge(.init(shiftState: .invalid, speed: 0), acceptInactiveGear: true), .parked(inferred: true))
        XCTAssertEqual(DoorCommandService.judge(.init(shiftState: .sna, speed: nil), acceptInactiveGear: true), .parked(inferred: true))
        if case .unverified = DoorCommandService.judge(.init(shiftState: .invalid, speed: 12), acceptInactiveGear: true) {} else { XCTFail() }
    }
}
