import Foundation

/// The RTA settings people can change.
public struct RTASettings: Codable, Equatable, Sendable {
    public var fftSize: Int
    public var averaging: Averaging
    public var resolution: BandResolution

    public init(fftSize: Int = 16384, averaging: Averaging = .medium, resolution: BandResolution = .third) {
        self.fftSize = fftSize; self.averaging = averaging; self.resolution = resolution
    }
}

/// What the meter reads at one moment, uncalibrated (dBFS).
public struct Snapshot: Sendable {
    public var reading: SPLReading
    public var bandsDbfs: [Double?]
    public var bands: [Band]
    public var resolution: BandResolution
}

/// The outcome of the Calibrate button.
public struct CalibrationResult: Sendable, Equatable {
    public var measuredDbfs: Double?
    public var peakDbfs: Double?
    public var shareAt1k: Double
    public var seconds: Double
    public var problems: [CalibrationMath.Problem]
    /// The new offset, or nil if a problem blocks saving it.
    public var offsetDb: Double?

    public init(measuredDbfs: Double?, peakDbfs: Double?, shareAt1k: Double, seconds: Double,
                problems: [CalibrationMath.Problem], offsetDb: Double?) {
        self.measuredDbfs = measuredDbfs; self.peakDbfs = peakDbfs; self.shareAt1k = shareAt1k
        self.seconds = seconds; self.problems = problems; self.offsetDb = offsetDb
    }
}

/// The whole measuring chain for one input channel: SPL meter and RTA. Feed it samples from
/// one queue (never the audio thread) and read snapshots from the same queue.
public final class AnalyzerCore {
    public let sampleRate: Double
    public let settings: RTASettings
    private var meter: SPLMeter
    public let spectrum: Spectrum
    private var calibrating = false

    public init(sampleRate: Double, settings: RTASettings = RTASettings(), correction: MicCorrection? = nil) {
        self.sampleRate = sampleRate
        self.settings = settings
        meter = SPLMeter(sampleRate: sampleRate)
        spectrum = Spectrum(sampleRate: sampleRate, size: settings.fftSize, averaging: settings.averaging,
                            resolution: settings.resolution, correction: correction)
    }

    public func process(_ samples: UnsafeBufferPointer<Float>) {
        meter.process(samples)
        spectrum.push(samples)
    }

    public func process(_ samples: [Float]) { samples.withUnsafeBufferPointer { process($0) } }

    /// Current levels; resets the sample peak.
    public func snapshot() -> Snapshot {
        Snapshot(reading: meter.read(), bandsDbfs: spectrum.bandDbfs(), bands: spectrum.bands, resolution: settings.resolution)
    }

    public var isCalibrating: Bool { calibrating }

    public func beginCalibration() {
        calibrating = true
        meter.beginCapture()
    }

    /// Ends the capture and works out the offset for a calibrator at `targetDb`.
    public func finishCalibration(targetDb: Double) -> CalibrationResult {
        calibrating = false
        let cap = meter.endCapture()
        let total = spectrum.power(from: 20, to: min(20000, sampleRate / 2))
        let share = total > 0 ? spectrum.power(from: 700, to: 1400) / total : 0
        let problems = CalibrationMath.check(measuredDbfs: cap.dbfs, peakDbfs: cap.peakDbfs, shareAt1k: share, seconds: cap.seconds)
        let offset = cap.dbfs.flatMap { problems.contains(where: \.blocking) ? nil : CalibrationMath.offset(targetDb: targetDb, measuredDbfs: $0) }
        return CalibrationResult(measuredDbfs: cap.dbfs, peakDbfs: cap.peakDbfs, shareAt1k: share, seconds: cap.seconds,
                                 problems: problems, offsetDb: offset)
    }
}
