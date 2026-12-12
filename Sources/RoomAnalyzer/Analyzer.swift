import Foundation
import Combine
import AVFoundation
import ServiceManagement
import os

/// Notes for troubleshooting: the unified log (subsystem com.gpproduction.roomanalyzer) and stderr.
enum appLog {
    static let logger = Logger(subsystem: "com.gpproduction.roomanalyzer", category: "app")
    static func notice(_ s: String) {
        logger.notice("\(s)")
        FileHandle.standardError.write(Data("\(Date()) \(s)\n".utf8))
    }
}
import AnalyzerEngine

/// What the whole app shares: the input, the measuring chain, calibration and the link to
/// Backstage. Published values change on the main queue; measuring runs on its own queue.
final class Analyzer: ObservableObject {
    static let shared = Analyzer()

    /// ROOMANALYZER_FAKE_INPUT=1 measures a built-in test signal instead of an interface.
    /// ROOMANALYZER_CONFIG_DIR and ROOMANALYZER_KEY keep a test run away from the real setup and Keychain.
    static let env = ProcessInfo.processInfo.environment
    let fakeMode = Analyzer.env["ROOMANALYZER_FAKE_INPUT"] != nil
    let store = ConfigStore(folder: Analyzer.env["ROOMANALYZER_CONFIG_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) })
    private let input = AudioInput()
    private let fakeInput = FakeInput()
    private let sender = Sender()

    // MARK: Published state

    enum InputState: Equatable {
        case starting
        case needsPermission
        case denied
        case noInput
        case running
        /// The chosen device was unplugged or stopped: (its name).
        case lost(String)
        case failed(String)
    }

    @Published private(set) var inputState: InputState = .starting
    @Published private(set) var devices: [InputDevice] = []
    @Published private(set) var sampleRate: Double?
    /// The rate the input ran at before it last changed by itself, to say so.
    @Published private(set) var rateChange: (from: Double, to: Double)?
    @Published private(set) var reading = SPLReading(levels: [:], peakDbfs: nil)
    @Published private(set) var bandsDbfs: [Double?] = []
    @Published private(set) var bands: [Band] = Bands.bands(.third)
    @Published private(set) var binCounts: [Int] = []
    @Published private(set) var lastClipAt: Date?
    @Published private(set) var connection: Sender.State = .off
    @Published private(set) var correctionError: String?
    @Published private(set) var calibrating: (started: Date, target: Double)?
    @Published var calibrationResult: CalibrationResult?
    @Published var key: String = Analyzer.env["ROOMANALYZER_KEY"] ?? KeyStore.read()
    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published private(set) var overruns: UInt64 = 0

    var config: AppConfig { store.config }

    // MARK: Measuring queue state (touch only on `mq`)

    private let mq = DispatchQueue(label: "room-analyzer.measure", qos: .userInteractive)
    private var core: AnalyzerCore?
    private var ring: SampleRing?
    private var scratch = [Float](repeating: 0, count: 8192)
    private var pull: DispatchSourceTimer?
    private var publishTimer: DispatchSourceTimer?
    private var mqOffset: Double?
    /// Samples measured and their peak since the last health note.
    private var health = (samples: 0, peak: Float(0), since: Date())

    private var bag = Set<AnyCancellable>()
    private var startedWith: (uid: String, channel: Int, rta: RTASettings, corr: String?)?
    /// The measuring chain in use, kept across an input restart on the same device, rate and
    /// settings, so a blip doesn't wipe the averages or spoil a calibration in progress.
    private var currentCore: (core: AnalyzerCore, uid: String, channel: Int, corr: String?)?
    private var pendingRestart: DispatchWorkItem?
    private var restartGuard = RestartGuard()

    private init() {
        sender.onState = { [weak self] s in
            if self?.connection != s { NSLog("Backstage: %@", String(describing: s)) }
            self?.connection = s
        }
        refreshDevices()
        CoreAudioDevices.watchDevices { [weak self] in self?.devicesChanged() }
        input.onConfigurationChange = { [weak self] in self?.restart(reason: "configuration") }
        // Any change to the setup file (from the app or by hand) re-applies what changed.
        store.$config.receive(on: RunLoop.main).sink { [weak self] _ in self?.apply() }.store(in: &bag)
        startTimers()
    }

    // MARK: Derived

    /// The device in the setup, if it's plugged in.
    var currentDevice: InputDevice? {
        guard let uid = config.input?.uid else { return nil }
        return devices.first { $0.uid == uid }
    }

    var channel: Int { config.input?.channel ?? 1 }

    /// The saved calibration, if it's for the input in use.
    var validCalibration: Calibration? {
        guard let c = config.calibration, inputState == .running, c.matches(deviceUID: config.input?.uid, channel: channel) else { return nil }
        return c
    }

    /// A calibration exists but is for a different device or channel.
    var calibrationMismatch: Bool {
        guard let c = config.calibration, config.input != nil else { return false }
        return !c.matches(deviceUID: config.input?.uid, channel: channel)
    }

    var clipping: Bool { lastClipAt.map { Date().timeIntervalSince($0) < 2 } ?? false }

    /// A level for display: calibrated dB SPL, or nil.
    func spl(_ w: Weighting, slow: Bool = true) -> Double? {
        guard let off = validCalibration?.offsetDb, let p = reading.levels[w] else { return nil }
        return (slow ? p.slow : p.fast).map { $0 + off }
    }

    /// Bands for display: dB SPL when calibrated, dBFS otherwise.
    var displayBands: [Double?] {
        let off = validCalibration?.offsetDb ?? 0
        return bandsDbfs.map { $0.map { $0 + off } }
    }

    var inputLabel: String {
        guard let i = config.input else { return "No input chosen" }
        return "\(currentDevice?.name ?? i.name) — In \(i.channel)"
    }

    // MARK: Actions

    func choose(device: InputDevice, channel: Int) {
        restartGuard.reset()
        let retry: Bool
        if case .failed = inputState { retry = true } else { retry = false }
        store.update { $0.input = .init(uid: device.uid, name: device.name, channel: max(1, min(channel, device.channels))) }
        if retry { apply(force: true) }
    }

    func setKey(_ k: String) {
        if Self.env["ROOMANALYZER_KEY"] != nil { key = k } else {
            KeyStore.write(k)
            key = KeyStore.read()
        }
        apply()
    }

    func requestPermission() {
        AudioInput.requestPermission { [weak self] _ in self?.apply(force: true) }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Launch at login: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func importCorrection(_ url: URL) {
        do {
            let c = try store.importCorrection(from: url)
            correctionError = nil
            store.update { $0.correctionFile = c.name }
        } catch {
            correctionError = "\(url.lastPathComponent): \(error)"
        }
    }

    func clearCorrection() {
        correctionError = nil
        store.update { $0.correctionFile = nil }
    }

    /// Listens for 3 seconds to a calibrator on the mic, then works out the offset.
    func calibrate(target: Double) {
        guard inputState == .running, calibrating == nil, let dev = currentDevice else { return }
        calibrationResult = nil
        calibrating = (Date(), target)
        let ch = channel, corr = config.correctionFile, rate = sampleRate
        mq.async { [weak self] in
            guard let self, let core = self.core else { return }
            core.beginCalibration()
            self.mq.asyncAfter(deadline: .now() + CalibrationMath.captureSeconds) {
                // The core may have been rebuilt (device change) mid-capture: that's "too short".
                let r = self.core === core ? core.finishCalibration(targetDb: target)
                    : CalibrationResult(measuredDbfs: nil, peakDbfs: nil, shareAt1k: 0, seconds: 0, problems: [.tooShort], offsetDb: nil)
                DispatchQueue.main.async {
                    self.calibrating = nil
                    self.calibrationResult = r
                    // Clean result: save straight away. Warnings: the person decides.
                    if r.problems.isEmpty { self.saveCalibration(r, target: target, device: dev, channel: ch, correction: corr, rate: rate) }
                }
            }
        }
    }

    /// Saves a calibration that came back with warnings, after the person said so.
    func saveAnyway() {
        guard let r = calibrationResult, let dev = currentDevice else { return }
        saveCalibration(r, target: config.calibratorDb, device: dev, channel: channel, correction: config.correctionFile, rate: sampleRate)
    }

    private func saveCalibration(_ r: CalibrationResult, target: Double, device: InputDevice, channel: Int, correction: String?, rate: Double?) {
        guard let off = r.offsetDb, let m = r.measuredDbfs else { return }
        store.update {
            $0.calibration = Calibration(offsetDb: off, at: Date(), targetDb: target, measuredDbfs: m, deviceUID: device.uid,
                                         deviceName: device.name, channel: channel, sampleRate: rate, correctionFile: correction)
        }
        calibrationResult = nil
    }

    // MARK: Input lifecycle

    private func refreshDevices() { devices = fakeMode ? [FakeInput.device] : CoreAudioDevices.inputs() }

    private func devicesChanged() {
        refreshDevices()
        apply(force: currentDevice == nil || inputState != .running)
    }

    /// Brings the input, measuring chain and sender in line with the setup.
    private func apply(force: Bool = false) {
        let c = config
        sender.configure(address: c.backstage, key: key)

        switch fakeMode ? .authorized : AudioInput.permission() {
        case .notDetermined: stopInput(); inputState = .needsPermission; return
        case .denied, .restricted: stopInput(); inputState = .denied; return
        default: break
        }
        // First run: pick the first input that isn't the Mac's own microphone, if any.
        if c.input == nil, let d = devices.first(where: { !$0.name.localizedCaseInsensitiveContains("microphone") }) ?? devices.first {
            choose(device: d, channel: 1)
            return
        }
        guard let want = c.input else { stopInput(); inputState = .noInput; return }
        guard let dev = currentDevice else {
            stopInput()
            inputState = .lost(want.name)
            return
        }
        let key = (dev.uid, want.channel, c.rta, c.correctionFile)
        if !force, inputState == .running, let s = startedWith, s.uid == key.0, s.channel == key.1, s.rta == key.2, s.corr == key.3 {
            updateOffset()
            return
        }
        start(dev, channel: want.channel)
    }

    private func start(_ dev: InputDevice, channel: Int) {
        let c = config
        var correction: MicCorrection?
        switch store.loadCorrection() {
        case .success(let m)?: correction = m; correctionError = nil
        case .failure(let e)?: correctionError = "\(c.correctionFile ?? ""): \(e)"
        case nil: break
        }
        stopInput()
        do {
            let previous = sampleRate
            let (rate, ring) = fakeMode ? (48000, fakeInput.start()) : try input.start(device: dev, channel: channel - 1)
            if let previous, previous != rate { rateChange = (previous, rate) }
            sampleRate = rate
            startedWith = (dev.uid, channel, c.rta, c.correctionFile)
            let core: AnalyzerCore
            if let cur = currentCore, cur.core.sampleRate == rate, cur.core.settings == c.rta,
               cur.uid == dev.uid, cur.channel == channel, cur.corr == c.correctionFile {
                core = cur.core
            } else {
                core = AnalyzerCore(sampleRate: rate, settings: c.rta, correction: correction)
                currentCore = (core, dev.uid, channel, c.correctionFile)
            }
            bands = core.spectrum.bands
            binCounts = core.spectrum.binCounts
            mq.async { [weak self] in
                self?.core = core
                self?.ring = ring
            }
            inputState = .running
            updateOffset()
        } catch {
            inputState = .failed("\(error)")
        }
    }

    private func stopInput() {
        input.stop()
        fakeInput.stop()
        startedWith = nil
        mq.async { [weak self] in self?.core = nil; self?.ring = nil; self?.mqOffset = nil }
    }

    /// macOS said the input's configuration changed. Wait for the burst of notices to settle,
    /// then restart only if the input really stopped or changed (see InputWatch).
    private func restart(reason: String) {
        pendingRestart?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.refreshDevices()
            guard self.fakeMode || self.input.needsRestart() || self.currentDevice == nil else {
                appLog.notice("audio \(reason) notice: input unchanged, carrying on")
                return
            }
            guard self.restartGuard.allow() else {
                appLog.notice("audio input keeps restarting; stopped")
                self.stopInput()
                self.inputState = .failed("The input keeps restarting by itself. Check the interface's connection and settings in Audio MIDI Setup, then choose the input again.")
                return
            }
            appLog.notice("audio \(reason) notice: input stopped or changed, restarting")
            self.apply(force: true)
        }
        pendingRestart = item
        DispatchQueue.main.asyncAfter(deadline: .now() + InputWatch.settle, execute: item)
    }

    /// Hands the calibration offset to the measuring queue and the hello to the sender.
    private func updateOffset() {
        let cal = validCalibration
        let off = cal?.offsetDb
        mq.async { [weak self] in self?.mqOffset = off }
        sender.setHello(HelloMessage(
            device: config.deviceName.isEmpty ? (Host.current().localizedName ?? "Room Analyzer") : config.deviceName,
            app: "Room Analyzer \(Self.version)",
            input: inputLabel,
            sampleRate: sampleRate ?? 0,
            cal: cal.map { .init(offsetDb: $0.offsetDb, at: $0.at, correctionFile: $0.correctionFile) }))
    }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }

    // MARK: Measuring

    private func startTimers() {
        // Pull samples from the ring every 10 ms and measure them.
        let p = DispatchSource.makeTimerSource(queue: mq)
        p.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        p.setEventHandler { [weak self] in self?.drain() }
        p.resume()
        pull = p
        // Ten readings a second to the screen and to Backstage.
        let t = DispatchSource.makeTimerSource(queue: mq)
        t.schedule(deadline: .now() + 0.1, repeating: 1 / AnalyzerProtocol.frameRate, leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in self?.publish() }
        t.resume()
        publishTimer = t
    }

    private func drain() {
        guard let ring, let core else { return }
        scratch.withUnsafeMutableBufferPointer { buf in
            while true {
                let n = ring.read(into: buf)
                if n == 0 { break }
                let chunk = UnsafeBufferPointer(rebasing: buf[0..<n])
                health.samples += n
                for x in chunk where abs(x) > health.peak { health.peak = abs(x) }
                core.process(chunk)
            }
        }
    }

    private func publish() {
        guard let core, let ring else { return }
        let age = Date().timeIntervalSince(health.since)
        // A note every minute, or every 10 s while nothing is arriving: enough to see a dead input in the log.
        if age >= (health.peak > 0 ? 60 : 10) {
            appLog.notice("input health: \(health.samples) samples in \(String(format: "%.1f", age)) s, peak \(health.peak), overruns \(ring.overruns)")
            health = (0, 0, Date())
        }
        let snap = core.snapshot()
        let overruns = ring.overruns
        // Uncalibrated, every level goes out as null: Backstage never shows dBFS as dB SPL.
        sender.send(FrameMessage.make(reading: snap.reading, bandsDbfs: snap.bandsDbfs, bands: snap.bands,
                                      resolution: snap.resolution, offsetDb: mqOffset, includeCenters: true))
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reading = snap.reading
            self.bandsDbfs = snap.bandsDbfs
            if snap.reading.clip { self.lastClipAt = Date() }
            if overruns != self.overruns { self.overruns = overruns }
        }
    }
}
