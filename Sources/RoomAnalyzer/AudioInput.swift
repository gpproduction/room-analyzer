import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import AnalyzerEngine

/// An audio input device as Core Audio sees it.
struct InputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let channels: Int
}

/// Core Audio lookups: which input devices there are, and their sample rates.
enum CoreAudioDevices {
    static func inputs() -> [InputDevice] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let ch = inputChannels(id)
            guard ch > 0, let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            return InputDevice(id: id, uid: uid, name: name, channels: ch)
        }
    }

    static func inputChannels(_ id: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioObjectPropertyScopeInput,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func nominalRate(_ id: AudioDeviceID) -> Double? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate) == noErr ? rate : nil
    }

    /// Asks the device for a sample rate if it offers it. Returns whether it was set.
    @discardableResult
    static func setNominalRate(_ id: AudioDeviceID, _ want: Double) -> Bool {
        if nominalRate(id) == want { return true }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr else { return false }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ranges) == noErr,
              ranges.contains(where: { $0.mMinimum <= want && want <= $0.mMaximum }) else { return false }
        addr.mSelector = kAudioDevicePropertyNominalSampleRate
        var rate = Float64(want)
        return AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float64>.size), &rate) == noErr
    }

    /// Calls back (on the main queue) whenever devices are added or removed.
    static func watchDevices(_ onChange: @escaping () -> Void) {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { _, _ in onChange() }
    }
}

/// Reads one channel of one input device into a lock-free ring. The tap does nothing but
/// copy samples: all measuring happens on Analyzer's own queue.
final class AudioInput {
    enum Failure: Error, CustomStringConvertible {
        case noAudioUnit, setDevice(OSStatus), noChannels, start(Error)
        var description: String {
            switch self {
            case .noAudioUnit: "The audio engine has no input."
            case .setDevice(let s): "Couldn't open the input device (Core Audio error \(s))."
            case .noChannels: "The input device has no input channels."
            case .start(let e): "Couldn't start the input: \(e.localizedDescription)"
            }
        }
    }

    /// About 5 s at 48 kHz: plenty for the measuring queue, which reads every 10 ms.
    static let ringCapacity = 1 << 18

    private(set) var engine: AVAudioEngine?
    private(set) var ring: SampleRing?
    private var observer: NSObjectProtocol?
    /// Called on the main queue when the engine stops by itself (device unplugged, its
    /// sample rate changed, its channels changed).
    var onConfigurationChange: (() -> Void)?

    /// Opens a device and channel (from 0). Asks for 48 kHz; returns the rate actually running.
    func start(device: InputDevice, channel: Int, preferredRate: Double = 48000) throws -> (rate: Double, ring: SampleRing) {
        stop()
        CoreAudioDevices.setNominalRate(device.id, preferredRate)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        guard let au = input.audioUnit else { throw Failure.noAudioUnit }
        var dev = device.id
        let st = AudioUnitSetProperty(au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev,
                                      UInt32(MemoryLayout<AudioDeviceID>.size))
        guard st == noErr else { throw Failure.setDevice(st) }
        let format = input.outputFormat(forBus: 0)
        let count = Int(format.channelCount)
        guard count > 0, format.sampleRate > 0 else { throw Failure.noChannels }
        let ch = min(max(0, channel), count - 1)
        let ring = SampleRing(capacity: Self.ringCapacity)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            // Real-time adjacent: no allocation, no locks, no Swift arrays. Copy and go.
            guard let data = buffer.floatChannelData else { return }
            let n = Int(buffer.frameLength)
            if buffer.format.isInterleaved {
                ring.write(data[0] + ch, count: n, stride: Int(buffer.format.channelCount))
            } else if ch < Int(buffer.format.channelCount) {
                ring.write(data[ch], count: n)
            }
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.onConfigurationChange?()
        }
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0)
            throw Failure.start(error)
        }
        self.engine = engine
        self.ring = ring
        return (format.sampleRate, ring)
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        ring = nil
    }

    static func permission() -> AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    static func requestPermission(_ done: @escaping (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { done(ok) } }
    }
}

/// A stand-in input for trying the app without an interface or mic permission
/// (ROOMANALYZER_FAKE_INPUT=1): pink-ish noise with a 1 kHz tone, about −30 dBFS, written
/// into the ring from a timer just like the real tap would.
final class FakeInput {
    static let device = InputDevice(id: 0, uid: "room-analyzer-test-signal", name: "Test signal", channels: 2)
    private var timer: DispatchSourceTimer?
    private let q = DispatchQueue(label: "room-analyzer.fake-input", qos: .userInteractive)

    func start(rate: Double = 48000) -> SampleRing {
        stop()
        let ring = SampleRing(capacity: AudioInput.ringCapacity)
        var phase = 0.0, b0 = 0.0, b1 = 0.0, b2 = 0.0, seed: UInt64 = 0x2545F4914F6CDD1D
        var buf = [Float](repeating: 0, count: Int(rate / 100))
        var started = DispatchTime.now().uptimeNanoseconds, sent = 0
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: .milliseconds(10))
        t.setEventHandler {
            let due = Int(Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9 * rate)
            if due - sent > Int(rate) { started = DispatchTime.now().uptimeNanoseconds; sent = 0; return }
            while sent + buf.count <= due {
                for i in buf.indices {
                    seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                    let w = Double(seed >> 11) / Double(1 << 53) * 2 - 1
                    b0 = 0.99765 * b0 + w * 0.0990460; b1 = 0.96300 * b1 + w * 0.2965164; b2 = 0.57000 * b2 + w * 1.0526913
                    let pink = (b0 + b1 + b2 + w * 0.1848) * 0.01
                    phase += 2 * Double.pi * 1000 / rate
                    if phase > 2 * Double.pi { phase -= 2 * Double.pi }
                    buf[i] = Float(pink + 0.03 * sin(phase))
                }
                buf.withUnsafeBufferPointer { _ = ring.write($0.baseAddress!, count: $0.count) }
                sent += buf.count
            }
        }
        t.resume()
        timer = t
        return ring
    }

    func stop() { timer?.cancel(); timer = nil }
}
