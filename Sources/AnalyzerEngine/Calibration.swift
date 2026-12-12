import Foundation

/// A saved calibration. It only holds for the same input device, channel and gain: the app
/// can check the first two, and asks people not to touch the third.
public struct Calibration: Codable, Equatable, Sendable {
    /// dB SPL = dBFS + offsetDb.
    public var offsetDb: Double
    public var at: Date
    /// The calibrator's level: 94 or 114 dB.
    public var targetDb: Double
    /// What the input read during calibration (Z, energy average over the capture).
    public var measuredDbfs: Double
    /// The Core Audio device UID and its name when calibrated.
    public var deviceUID: String
    public var deviceName: String
    /// The input channel, counted from 1 as on the interface.
    public var channel: Int
    public var sampleRate: Double?
    /// The mic correction file in use when calibrated, if any.
    public var correctionFile: String?

    public init(offsetDb: Double, at: Date, targetDb: Double, measuredDbfs: Double, deviceUID: String,
                deviceName: String, channel: Int, sampleRate: Double? = nil, correctionFile: String? = nil) {
        self.offsetDb = offsetDb; self.at = at; self.targetDb = targetDb; self.measuredDbfs = measuredDbfs
        self.deviceUID = deviceUID; self.deviceName = deviceName; self.channel = channel
        self.sampleRate = sampleRate; self.correctionFile = correctionFile
    }

    /// Whether this calibration is for the given input.
    public func matches(deviceUID: String?, channel: Int) -> Bool {
        deviceUID == self.deviceUID && channel == self.channel
    }
}

/// The maths and checks behind the Calibrate button.
public enum CalibrationMath {
    /// Calibrators make 94 dB (1 Pa) or 114 dB (10 Pa) at 1 kHz.
    public static let targets: [Double] = [94, 114]
    /// How long the Calibrate button listens.
    public static let captureSeconds = 3.0
    /// The share of the energy that must sit around 1 kHz (700 Hz – 1.4 kHz).
    public static let minShareAt1k = 0.8

    public static func offset(targetDb: Double, measuredDbfs: Double) -> Double {
        targetDb - measuredDbfs
    }

    public enum Problem: Equatable, Sendable, CustomStringConvertible {
        case noSignal
        case tooQuiet(Double)
        case clipping
        case notAt1k(share: Double)
        case tooShort

        /// Problems that stop the calibration being saved.
        public var blocking: Bool {
            switch self { case .noSignal, .clipping, .tooShort: true; default: false }
        }

        public var description: String {
            switch self {
            case .noSignal: "No signal. Is the calibrator on and the mic plugged in?"
            case .tooQuiet(let d): String(format: "Very quiet (%.0f dBFS). Check the preamp gain and phantom power.", d)
            case .clipping: "The input is clipping. Turn the preamp gain down, then calibrate again."
            case .notAt1k(let s): String(format: "Only %.0f%% of the sound is around 1 kHz. Is the calibrator seated on the mic and the room quiet?", s * 100)
            case .tooShort: "The measurement was cut short. Try again."
            }
        }
    }

    /// Checks a capture. `shareAt1k` is the fraction of energy between 700 Hz and 1.4 kHz.
    public static func check(measuredDbfs: Double?, peakDbfs: Double?, shareAt1k: Double, seconds: Double) -> [Problem] {
        var out: [Problem] = []
        guard let m = measuredDbfs else { return [.noSignal] }
        if seconds < captureSeconds * 0.9 { out.append(.tooShort) }
        if (peakDbfs ?? -.infinity) >= Level.clipDbfs { out.append(.clipping) }
        if m < -70 { out.append(.tooQuiet(m)) }
        if shareAt1k < minShareAt1k { out.append(.notAt1k(share: shareAt1k)) }
        return out
    }

    /// "today", "yesterday", "3 days ago".
    public static func age(_ date: Date, now: Date = Date()) -> String {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: date),
                                                   to: Calendar.current.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<1: return "today"
        case 1: return "yesterday"
        default: return "\(days) days ago"
        }
    }
}
