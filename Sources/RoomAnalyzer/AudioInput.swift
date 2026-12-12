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

/// What the input callback needs, allocated before the input starts so the callback itself
/// never allocates, locks or waits.
final class InputContext {
    let unit: AudioUnit
    let ring: SampleRing
    let channel: Int
    let maxFrames: UInt32
    let buffers: UnsafeMutableAudioBufferListPointer

    init(unit: AudioUnit, ring: SampleRing, channels: Int, channel: Int, maxFrames: UInt32) {
        self.unit = unit
        self.ring = ring
        self.channel = channel
        self.maxFrames = maxFrames
        buffers = AudioBufferList.allocate(maximumBuffers: channels)
        for i in 0..<channels {
            let bytes = Int(maxFrames) * MemoryLayout<Float>.size
            buffers[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes),
                                     mData: UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16))
        }
    }

    deinit {
        for b in buffers { b.mData?.deallocate() }
        buffers.unsafeMutablePointer.deallocate()
    }
}

/// Runs on Core Audio's real-time thread: render the input into the preallocated buffers and
/// copy the chosen channel into the ring. Nothing else.
private let inputCallback: AURenderCallback = { refCon, flags, timeStamp, bus, frames, _ in
    let ctx = Unmanaged<InputContext>.fromOpaque(refCon).takeUnretainedValue()
    guard frames <= ctx.maxFrames else { return noErr }
    let abl = ctx.buffers
    let bytes = frames * UInt32(MemoryLayout<Float>.size)
    for i in 0..<abl.count { abl[i].mDataByteSize = bytes }
    let status = AudioUnitRender(ctx.unit, flags, timeStamp, bus, frames, abl.unsafeMutablePointer)
    guard status == noErr, ctx.channel < abl.count, let p = abl[ctx.channel].mData else { return status }
    ctx.ring.write(p.assumingMemoryBound(to: Float.self), count: Int(frames))
    return noErr
}

/// Reads one channel of one input device into a lock-free ring, using Core Audio's HAL
/// input unit (input on, output off). Unlike an AVAudioEngine tap, it runs without anything
/// pulling audio through to an output, and it never touches the Mac's output device.
/// All measuring happens on Analyzer's own queue.
final class AudioInput {
    enum Failure: Error, CustomStringConvertible {
        case noAudioUnit, setup(String, OSStatus), noChannels
        var description: String {
            switch self {
            case .noAudioUnit: "macOS has no audio input unit."
            case .setup(let step, let s): "Couldn't open the input device (\(step), Core Audio error \(s))."
            case .noChannels: "The input device has no input channels."
            }
        }
    }

    /// About 5 s at 48 kHz: plenty for the measuring queue, which reads every 10 ms.
    static let ringCapacity = 1 << 18

    private var unit: AudioUnit?
    private var context: InputContext?
    private(set) var ring: SampleRing?
    private var device: AudioDeviceID?
    /// What the input was started with, to compare against after a change notice.
    private(set) var startedFormat: InputWatch.Format?
    private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    /// Called on the main queue when the device stops, disappears, or changes its rate or channels.
    var onConfigurationChange: (() -> Void)?

    /// Opens a device and channel (from 0). Asks for 48 kHz; returns the rate actually running.
    func start(device dev: InputDevice, channel: Int, preferredRate: Double = 48000) throws -> (rate: Double, ring: SampleRing) {
        stop()
        CoreAudioDevices.setNominalRate(dev.id, preferredRate)

        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else { throw Failure.noAudioUnit }
        var maybe: AudioUnit?
        var st = AudioComponentInstanceNew(comp, &maybe)
        guard st == noErr, let au = maybe else { throw Failure.setup("new unit", st) }
        var ok = false
        defer { if !ok { AudioUnitUninitialize(au); AudioComponentInstanceDispose(au) } }

        func set<T>(_ prop: AudioUnitPropertyID, _ scope: AudioUnitScope, _ el: AudioUnitElement, _ v: T, _ step: String) throws {
            var v = v
            let st = AudioUnitSetProperty(au, prop, scope, el, &v, UInt32(MemoryLayout<T>.size))
            guard st == noErr else { throw Failure.setup(step, st) }
        }
        // Element 1 is the input side, element 0 the output side.
        try set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1), "enable input")
        try set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0), "disable output")
        try set(kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, dev.id, "choose device")

        // The device's own format, then ask for the same rate and channels as 32-bit float, one buffer per channel.
        var hw = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        st = AudioUnitGetProperty(au, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hw, &size)
        guard st == noErr else { throw Failure.setup("read format", st) }
        let channels = Int(hw.mChannelsPerFrame)
        let rate = hw.mSampleRate > 0 ? hw.mSampleRate : (CoreAudioDevices.nominalRate(dev.id) ?? preferredRate)
        guard channels > 0 else { throw Failure.noChannels }
        let fmt = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0)
        try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, fmt, "set format")

        var maxFrames: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        AudioUnitGetProperty(au, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, &size)
        maxFrames = max(maxFrames, 4096)

        let ring = SampleRing(capacity: Self.ringCapacity)
        let ctx = InputContext(unit: au, ring: ring, channels: channels, channel: min(max(0, channel), channels - 1), maxFrames: maxFrames)
        try set(kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                AURenderCallbackStruct(inputProc: inputCallback, inputProcRefCon: Unmanaged.passUnretained(ctx).toOpaque()), "set callback")

        st = AudioUnitInitialize(au)
        guard st == noErr else { throw Failure.setup("initialise", st) }
        st = AudioOutputUnitStart(au)
        guard st == noErr else { throw Failure.setup("start", st) }
        ok = true

        unit = au
        context = ctx
        self.ring = ring
        device = dev.id
        startedFormat = .init(sampleRate: rate, channels: channels)
        appLog.notice("input started: \(dev.name), \(channels) ch, \(rate) Hz, up to \(maxFrames) frames")
        watch(dev.id)
        return (rate, ring)
    }

    func stop() {
        unwatch()
        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        unit = nil
        context = nil   // after the unit is gone, so the callback can't be using it
        ring = nil
        device = nil
        startedFormat = nil
    }

    /// Whether the running input has really stopped or changed since it started.
    func needsRestart() -> Bool {
        guard let unit, let device else { return true }
        var running: UInt32 = 0, alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioUnitGetProperty(unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0, &running, &size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        size = UInt32(MemoryLayout<UInt32>.size)
        let aliveOK = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &alive) == noErr && alive != 0
        let now = CoreAudioDevices.nominalRate(device).map { InputWatch.Format(sampleRate: $0, channels: CoreAudioDevices.inputChannels(device)) }
        return InputWatch.needsRestart(running: running != 0 && aliveOK, startedWith: startedFormat, now: now)
    }

    /// Listens for the device dying or changing its rate or channels.
    private func watch(_ id: AudioDeviceID) {
        let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
            (kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
            (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
            (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput),
        ]
        for (sel, scope) in selectors {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.onConfigurationChange?() }
            if AudioObjectAddPropertyListenerBlock(id, &addr, .main, block) == noErr { listeners.append((addr, block)) }
        }
    }

    private func unwatch() {
        guard let device else { listeners.removeAll(); return }
        for (addr, block) in listeners {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(device, &a, .main, block)
        }
        listeners.removeAll()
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
