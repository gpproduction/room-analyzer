import Foundation
import AudioRing

/// Swift face of the lock-free ring (Sources/AudioRing). One writer (the audio tap), one
/// reader (the measuring queue). Writing never allocates, locks or waits.
public final class SampleRing: @unchecked Sendable {
    private let ring: OpaquePointer

    public init(capacity: Int) {
        ring = audio_ring_create(UInt32(capacity))!
    }

    deinit { audio_ring_destroy(ring) }

    /// Writer: copies `count` samples, taking every `stride`th float (for interleaved input).
    @inline(__always)
    @discardableResult
    public func write(_ src: UnsafePointer<Float>, count: Int, stride: Int = 1) -> Int {
        Int(audio_ring_write(ring, src, UInt32(count), UInt32(stride)))
    }

    /// Reader: fills up to dst.count samples, returns how many.
    public func read(into dst: UnsafeMutableBufferPointer<Float>) -> Int {
        Int(audio_ring_read(ring, dst.baseAddress!, UInt32(dst.count)))
    }

    public var available: Int { Int(audio_ring_available(ring)) }
    /// Samples dropped because the reader fell behind.
    public var overruns: UInt64 { audio_ring_overruns(ring) }
}
