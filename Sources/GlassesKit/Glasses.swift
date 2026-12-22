import Foundation
import IOKit
import IOKit.hid
import simd

public struct PoseSample: Sendable {
    /// Orientation fused on the glasses.
    public var orientation: simd_quatf
    public var tick: UInt32

    init?(_ f: Frame) {
        guard f.id == MessageID.poseEvent, f.payload.count >= 24 else { return nil }
        let q = simd_quatf(ix: f.f32(at: 12), iy: f.f32(at: 16), iz: f.f32(at: 20), r: f.f32(at: 8))
        guard q.length.isFinite, abs(q.length - 1) < 0.05 else { return nil }
        orientation = q.normalized
        tick = f.u32(at: 4)
    }
}

public struct RawSample: Sendable {
    /// rad/s
    public var gyro: SIMD3<Float>
    /// g
    public var accel: SIMD3<Float>
    public var tick: UInt32

    init?(_ f: Frame) {
        guard f.id == MessageID.rawEvent, f.payload.count >= 34 else { return nil }
        gyro = SIMD3(f.f32(at: 10), f.f32(at: 14), f.f32(at: 18))
        accel = SIMD3(f.f32(at: 22), f.f32(at: 26), f.f32(at: 30))
        guard gyro.x.isFinite, gyro.y.isFinite, gyro.z.isFinite,
              accel.x.isFinite, accel.y.isFinite, accel.z.isFinite else { return nil }
        tick = f.u32(at: 4)
    }
}

public enum GlassesEvent: Sendable {
    case connected(product: String)
    case disconnected
    case pose(PoseSample)
    case raw(RawSample)
    /// A reply or an unsolicited message this library does not decode.
    case message(Frame)
}

/// Shared (never exclusive) HID access to VITURE Gen2 glasses.
///
/// Until something is sent, this only listens, so it cannot disturb another app such as SpaceWalker.
/// All methods and the handler run on `queue`.
public final class Glasses {
    public static let vendorID = 0x35ca

    public enum Stream: UInt8 { case off = 0, pose = 1, raw = 2 }
    public enum Rate: UInt8 { case hz60 = 0, hz90, hz120, hz240, hz500, hz1000 }

    public let queue: DispatchQueue
    private let handler: (GlassesEvent) -> Void
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?

    public init(queue: DispatchQueue = DispatchQueue(label: "glasses"), handler: @escaping (GlassesEvent) -> Void) {
        self.queue = queue
        self.handler = handler
    }

    /// Keep the instance alive until `stop()` has been called.
    @discardableResult
    public func start() -> IOReturn {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(m, [
            kIOHIDVendorIDKey: Glasses.vendorID,
            kIOHIDPrimaryUsagePageKey: 0xff00,
        ] as CFDictionary)
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, dev in
            Unmanaged<Glasses>.fromOpaque(ctx!).takeUnretainedValue().attach(dev)
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, dev in
            Unmanaged<Glasses>.fromOpaque(ctx!).takeUnretainedValue().detach(dev)
        }, me)
        IOHIDManagerRegisterInputReportCallback(m, { ctx, _, _, _, _, report, length in
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            Unmanaged<Glasses>.fromOpaque(ctx!).takeUnretainedValue().receive(bytes)
        }, me)
        IOHIDManagerSetDispatchQueue(m, queue)
        manager = m
        let result = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerActivate(m)
        return result
    }

    public func stop() {
        guard let m = manager else { return }
        manager = nil
        // The cancel handler keeps self alive until no more callbacks can arrive.
        IOHIDManagerSetCancelHandler(m) { [self] in device = nil }
        IOHIDManagerCancel(m)
    }

    @discardableResult
    public func send(_ frame: Frame) -> IOReturn {
        guard let device else { return kIOReturnNotAttached }
        let b = frame.bytes
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, b, b.count)
    }

    /// Changes the stream for every app using the glasses: do not call while SpaceWalker runs.
    @discardableResult
    public func setStream(_ stream: Stream, rate: Rate = .hz120) -> IOReturn {
        send(Frame(id: MessageID.imuControl, payload: [stream.rawValue, stream == .off ? 0 : rate.rawValue]))
    }

    /// The answer arrives as `.message` with id `+ replyOffset`; payload is a status byte, then the value.
    @discardableResult
    public func query(_ id: UInt16) -> IOReturn { send(Frame(id: id)) }

    private func attach(_ dev: IOHIDDevice) {
        device = dev
        handler(.connected(product: IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String ?? "VITURE"))
    }

    private func detach(_ dev: IOHIDDevice) {
        guard device == dev else { return }
        device = nil
        handler(.disconnected)
    }

    private func receive(_ bytes: [UInt8]) {
        guard let frame = Frame(bytes: bytes) else { return }
        if let p = PoseSample(frame) { handler(.pose(p)) }
        else if let r = RawSample(frame) { handler(.raw(r)) }
        else { handler(.message(frame)) }
    }
}
