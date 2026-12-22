// VITURE Gen2 wire protocol. Layout documented by elasticjava/viture-v2 (MIT, © 2026 Holger Bartnick).
import Foundation
import simd

public enum MessageID {
    public static let imuControl: UInt16 = 0x0301
    public static let firmwareVersion: UInt16 = 0x3003
    public static let serial: UInt16 = 0x3002
    public static let brightness: UInt16 = 0x3122
    public static let displayMode: UInt16 = 0x3141
    public static let volume: UInt16 = 0x3201
    public static let wearStatus: UInt16 = 0x3321
    public static let poseEvent: UInt16 = 0x7308
    public static let rawEvent: UInt16 = 0x7309
    public static let replyOffset: UInt16 = 0x2000
    /// Gen2 display-mode setter. 0x31 is 2D, 0x32 is side-by-side 3D.
    public static let setDisplayMode: UInt16 = 0x0141
}

public struct Frame: Equatable, Sendable {
    public static let headerLength = 8
    public static let maxLength = 64

    public var id: UInt16
    public var payload: [UInt8]

    public init(id: UInt16, payload: [UInt8] = []) {
        precondition(payload.count <= Frame.maxLength - Frame.headerLength)
        self.id = id
        self.payload = payload
    }

    static func checksum<S: Sequence>(_ bytes: S) -> UInt16 where S.Element == UInt8 {
        bytes.reduce(0) { $0 &+ UInt16($1) }
    }

    public var bytes: [UInt8] {
        func le(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8)] }
        return le(0x0010) + le(id) + le(UInt16(payload.count)) + le(Frame.checksum(payload)) + payload
    }

    /// Returns nil for anything that is not a well-formed frame with a correct checksum.
    public init?(bytes b: [UInt8]) {
        guard b.count >= Frame.headerLength else { return nil }
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        let length = Int(u16(4))
        guard u16(0) == 0x0010, b.count >= Frame.headerLength + length else { return nil }
        let body = Array(b[Frame.headerLength ..< Frame.headerLength + length])
        guard Frame.checksum(body) == u16(6) else { return nil }
        id = u16(2)
        payload = body
    }

    func u32(at i: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(payload[i + $1]) << (8 * UInt32($1)) } }
    func f32(at i: Int) -> Float { Float(bitPattern: u32(at: i)) }
}
