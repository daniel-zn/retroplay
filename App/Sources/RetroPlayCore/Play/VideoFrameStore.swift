// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import IOSurface
import Synchronization

/// Latest-frame mailbox between the emulation thread and the screen.
///
/// The emulation thread publishes as fast as it runs; the screen's display link
/// pulls at most one frame per refresh. Old frames are simply replaced, so a slow
/// main thread can never build up a backlog (the old `DispatchQueue.main.async`
/// per frame did exactly that, and re-rendered the whole Play view each time).
///
/// A frame is either a `CGImage` the core drew on the CPU, or an `IOSurface` a core rendered
/// on the GPU (PSP): both go straight into a layer's `contents`, so a GPU frame reaches the
/// screen, and an external display, without ever being copied by the CPU.
public final class VideoFrameStore: @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var frame: AnyObject?
        var sequence: UInt64 = 0
        var displays: [ObjectIdentifier: CGSize] = [:]
    }

    private let state = Mutex(State())
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    public init() {}

    /// Number of frames published so far (0 = nothing yet).
    public var frameCount: UInt64 { state.withLock(\.sequence) }

    /// Emulation thread: snapshot `buffer` into an immutable image.
    public func publish(_ buffer: VideoFrameBuffer) {
        guard let bytes = buffer.bytes,
              let data = CFDataCreate(nil, bytes, buffer.byteCount),
              let provider = CGDataProvider(data: data),
              let made = CGImage(
                  width: buffer.width,
                  height: buffer.height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: buffer.bytesPerRow,
                  space: colorSpace,
                  // Cores leave the 4th byte as 0 or garbage; never treat it as alpha.
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              )
        else { return }
        store(made)
    }

    /// Any thread: a frame the GPU finished drawing. The core must not draw into `surface`
    /// again while it is the newest frame (or still in use, `IOSurfaceIsInUse`).
    public func publish(surface: IOSurface) { store(surface) }

    private func store(_ object: AnyObject) {
        state.withLock { $0.frame = object; $0.sequence &+= 1 }
    }

    /// Screen: the newest frame if it is newer than `seen`, ready for `CALayer.contents`
    /// (a `CGImage` or an `IOSurface`).
    public func latest(newerThan seen: UInt64) -> (contents: AnyObject, sequence: UInt64)? {
        state.withLock { s in
            guard s.sequence != seen, let frame = s.frame else { return nil }
            return (frame, s.sequence)
        }
    }

    public func clear() {
        state.withLock { $0.frame = nil; $0.sequence = 0 }
    }

    // MARK: - Where the picture is shown

    /// A screen showing these frames reports the picture's size in pixels, so a core that can
    /// render at any resolution (PSP) can match the largest one.
    public func setDisplaySize(_ size: CGSize, for owner: AnyObject) {
        let valid = size.width > 0 && size.height > 0 ? size : nil
        state.withLock { $0.displays[ObjectIdentifier(owner)] = valid }
    }

    public func removeDisplay(_ owner: AnyObject) {
        state.withLock { $0.displays[ObjectIdentifier(owner)] = nil }
    }

    /// The largest picture currently on a screen, in pixels (`.zero` if none).
    public var largestDisplaySize: CGSize {
        state.withLock { s in
            s.displays.values.reduce(.zero) { $1.width * $1.height > $0.width * $0.height ? $1 : $0 }
        }
    }
}
