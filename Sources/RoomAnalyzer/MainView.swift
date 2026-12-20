import SwiftUI
import AnalyzerEngine

/// The main window: warnings first, then the big level, the spectrum, and the panels that
/// set up the input, calibration and Backstage.
struct MainView: View {
    @EnvironmentObject var a: Analyzer

    var body: some View {
        VStack(spacing: T.s3) {
            banners
            UpdateStrip()
            HStack(alignment: .top, spacing: T.s3) {
                VStack(spacing: T.s3) {
                    LevelPanel()
                    VStack(alignment: .leading, spacing: T.s2) {
                        HStack {
                            Text("Spectrum").panelLabel()
                            Spacer()
                            Text("\(a.config.rta.resolution.rawValue) octave · \(a.config.rta.fftSize) FFT · \(a.config.rta.averaging.rawValue)")
                                .font(.sans(11)).foregroundStyle(T.inkSubtle)
                        }
                        RTAView(bands: a.bands, levels: a.displayBands, binCounts: a.binCounts,
                                range: a.validCalibration != nil ? 30...120 : -110...(-20),
                                unit: a.validCalibration != nil ? "dB SPL" : "dBFS")
                            .frame(minHeight: 260)
                        InputMeter(peakDbfs: a.reading.peakDbfs, clipping: a.clipping)
                    }
                    .panel()
                }
                ScrollView {
                    VStack(spacing: T.s3) {
                        InputPanel()
                        CalibrationPanel()
                        ConnectionPanel()
                    }
                }
                .scrollIndicators(.automatic)
                .frame(width: 320)
            }
        }
        .padding(T.s4)
        .frame(minWidth: 980, minHeight: 640)
        .background(T.bg)
        .font(.sans(13))
        .foregroundStyle(T.ink)
    }

    /// Loud on purpose: each of these means the numbers on Front of House are wrong or missing.
    @ViewBuilder var banners: some View {
        switch a.inputState {
        case .lost(let name):
            Banner(kind: .danger, title: "The measurement input is gone: \(name)",
                   detail: "Levels have stopped and Backstage shows the analyzer offline. Plug the interface back in, or choose another input.")
        case .failed(let why):
            Banner(kind: .danger, title: "The measurement input won't start", detail: why)
        case .denied:
            Banner(kind: .danger, title: "Room Analyzer isn't allowed to use audio inputs",
                   detail: "Open System Settings → Privacy & Security → Microphone and turn on Room Analyzer, then reopen it.")
        case .needsPermission:
            Banner(kind: .warning, title: "Room Analyzer needs permission to listen to the measurement mic",
                   detail: "Click Allow in the Input panel.")
        case .noInput:
            Banner(kind: .warning, title: "No audio input found", detail: "Plug in the audio interface with the measurement mic.")
        default:
            EmptyView()
        }
        if a.inputState == .running {
            if a.calibrationMismatch, let c = a.config.calibration {
                Banner(kind: .danger, title: "The calibration is for a different input",
                       detail: "It was made on \(c.deviceName) — In \(c.channel). Levels aren't sent until you calibrate this input.")
            } else if a.config.calibration == nil {
                Banner(kind: .warning, title: "Not calibrated", detail: "Levels aren't sent to Backstage until the mic is calibrated. Use the Calibrate panel.")
            }
            if let r = a.rateChange {
                Banner(kind: .warning, title: "The input's sample rate changed from \(Int(r.from)) to \(Int(r.to)) Hz",
                       detail: "Something else changed the interface's settings. The meter follows, but check the gain hasn't changed too.")
            }
        }
        if a.clipping {
            Banner(kind: .danger, title: "The measurement input is clipping",
                   detail: "Turn the mic preamp down, then calibrate again: changing the gain changes the calibration.")
        }
        if let e = a.store.fileError {
            Banner(kind: .warning, title: "The setup file has a mistake in it", detail: "\(e). Running on the last setup that worked.")
        }
        if let e = a.correctionError {
            Banner(kind: .warning, title: "The mic correction file can't be read", detail: e)
        }
    }
}

/// The big number: A-weighted Slow, with Fast, C, Z and the low end beside it.
struct LevelPanel: View {
    @EnvironmentObject var a: Analyzer

    func fmt(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "—" }

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: T.s6) {
            VStack(alignment: .leading, spacing: 0) {
                Text("dB(A) Slow").panelLabel()
                if a.validCalibration != nil {
                    Text(fmt(a.spl(.A))).font(.sans(96, .bold)).monospacedDigit()
                } else {
                    Text(a.reading.levels[.A]?.slow.map { String(format: "%.1f", $0) } ?? "—")
                        .font(.sans(96, .bold)).monospacedDigit().foregroundStyle(T.inkSubtle)
                    Text("dBFS — not calibrated").font(.sans(12, .bold)).foregroundStyle(T.warning)
                }
            }
            Spacer()
            Grid(alignment: .trailing, horizontalSpacing: T.s5, verticalSpacing: T.s2) {
                GridRow {
                    Text("").panelLabel()
                    Text("Fast").panelLabel()
                    Text("Slow").panelLabel()
                }
                ForEach(Weighting.allCases, id: \.self) { w in
                    GridRow {
                        Text("dB(\(w.rawValue))").panelLabel()
                        Text(fmt(a.spl(w, slow: false))).font(.sans(22, .semibold)).monospacedDigit()
                        Text(fmt(a.spl(w))).font(.sans(22, .semibold)).monospacedDigit()
                    }
                }
                GridRow {
                    Text("Low end C−A").panelLabel()
                    Text("")
                    let low = a.spl(.C).flatMap { c in a.spl(.A).map { c - $0 } }
                    Text(fmt(low)).font(.sans(22, .semibold)).monospacedDigit()
                }
            }
        }
        .panel()
    }
}

/// Which device and channel the measurement mic is on.
struct InputPanel: View {
    @EnvironmentObject var a: Analyzer

    var body: some View {
        VStack(alignment: .leading, spacing: T.s3) {
            HStack {
                Text("Input").panelLabel()
                Spacer()
                if let r = a.sampleRate, a.inputState == .running {
                    Pill(text: r == 48000 ? "48 kHz" : String(format: "%.1f kHz", r / 1000),
                         color: r == 48000 ? T.success : T.warning, wash: r == 48000 ? T.successSoft : T.warningSoft)
                }
            }
            if a.inputState == .needsPermission {
                Button("Allow listening to the mic…") { a.requestPermission() }
            }
            Picker("Device", selection: Binding(
                get: { a.config.input?.uid ?? "" },
                set: { uid in if let d = a.devices.first(where: { $0.uid == uid }) { a.choose(device: d, channel: 1) } })) {
                if a.config.input == nil { Text("Choose…").tag("") }
                if let i = a.config.input, a.currentDevice == nil { Text("\(i.name) (not plugged in)").tag(i.uid) }
                ForEach(a.devices) { d in Text(d.name).tag(d.uid) }
            }
            if let d = a.currentDevice {
                Picker("Channel", selection: Binding(get: { a.channel }, set: { a.choose(device: d, channel: $0) })) {
                    ForEach(1...max(1, d.channels), id: \.self) { Text("In \($0)").tag($0) }
                }
            }
            if a.sampleRate.map({ $0 != 48000 }) ?? false, a.inputState == .running {
                Text("The interface didn't accept 48 kHz, so it's measuring at \(Int(a.sampleRate ?? 0)) Hz. That's fine.")
                    .font(.sans(11)).foregroundStyle(T.inkSubtle).fixedSize(horizontal: false, vertical: true)
            }
            if a.overruns > 0 {
                Text("Dropped \(a.overruns) samples: this Mac was too busy to keep up.")
                    .font(.sans(11)).foregroundStyle(T.warning)
            }
        }
        .panel()
    }
}

/// Is Backstage receiving?
struct ConnectionPanel: View {
    @EnvironmentObject var a: Analyzer

    var body: some View {
        VStack(alignment: .leading, spacing: T.s2) {
            HStack {
                Text("Backstage").panelLabel()
                Spacer()
                ConnectionDot(state: a.connection)
            }
            Text(ConnectionPanel.describe(a.connection)).font(.sans(13)).fixedSize(horizontal: false, vertical: true)
            if a.key.isEmpty, !a.config.backstage.isEmpty {
                Text("No key yet. Copy it from Backstage (Admin → Settings → Room Analyzer) into Settings.")
                    .font(.sans(11)).foregroundStyle(T.warning).fixedSize(horizontal: false, vertical: true)
            }
            SettingsLink { Text("Backstage address and key…") }
        }
        .panel()
    }

    static func describe(_ s: Sender.State) -> String {
        switch s {
        case .off: return "Not set up. Add the Backstage address in Settings."
        case .badAddress: return "That Backstage address doesn't look right. Try 192.168.1.100:8080."
        case .connecting(let h): return "Connecting to \(h)…"
        case .connected(let h): return "Sending to \(h)"
        case .retrying(let why, let at):
            let secs = max(0, Int(at.timeIntervalSinceNow.rounded()))
            return "\(why) Trying again\(secs > 0 ? " in \(secs) s" : "")…"
        }
    }
}

struct ConnectionDot: View {
    var state: Sender.State
    var body: some View {
        let (text, color, wash): (String, Color, Color) = {
            switch state {
            case .connected: return ("Connected", T.success, T.successSoft)
            case .connecting: return ("Connecting", T.warning, T.warningSoft)
            case .off: return ("Off", T.inkSubtle, T.surfaceRaised)
            default: return ("Not connected", T.danger, T.dangerSoft)
            }
        }()
        Pill(text: text, color: color, wash: wash)
    }
}
