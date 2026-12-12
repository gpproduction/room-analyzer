import SwiftUI
import UniformTypeIdentifiers
import AnalyzerEngine

/// Put the calibrator on the mic → choose 94 or 114 dB → Calibrate.
struct CalibrationPanel: View {
    @EnvironmentObject var a: Analyzer
    @State private var importing = false

    var body: some View {
        VStack(alignment: .leading, spacing: T.s3) {
            HStack {
                Text("Calibrate").panelLabel()
                Spacer()
                status
            }
            if let c = a.config.calibration {
                Text("Last calibrated \(CalibrationMath.age(c.at)) (\(c.at.formatted(date: .abbreviated, time: .shortened))) on \(c.deviceName) — In \(c.channel), \(Int(c.targetDb)) dB calibrator.")
                    .font(.sans(12)).foregroundStyle(T.inkMuted).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                step(1, "Put the calibrator on the mic and switch it on.")
                step(2, "Choose its level:")
                Picker("", selection: Binding(get: { a.config.calibratorDb }, set: { v in a.store.update { $0.calibratorDb = v } })) {
                    ForEach(CalibrationMath.targets, id: \.self) { Text("\(Int($0)) dB").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().padding(.leading, 22)
                step(3, "Click Calibrate and keep the room quiet for 3 seconds.")
            }
            if let c = a.calibrating {
                TimelineView(.periodic(from: .now, by: 0.1)) { tl in
                    ProgressView(value: min(1, tl.date.timeIntervalSince(c.started) / CalibrationMath.captureSeconds)) {
                        Text("Listening…").font(.sans(12))
                    }
                }
            } else {
                Button { a.calibrate(target: a.config.calibratorDb) } label: {
                    Text("Calibrate").font(.sans(14, .bold)).frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .disabled(a.inputState != .running || a.clipping)
            }
            if let r = a.calibrationResult { result(r) }
            Divider()
            correction
            Text("A calibration holds only for this mic, interface input and preamp gain. Don't touch the gain after calibrating.")
                .font(.sans(11)).foregroundStyle(T.inkSubtle).fixedSize(horizontal: false, vertical: true)
        }
        .panel()
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text, .data]) { res in
            if case .success(let url) = res {
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                a.importCorrection(url)
            }
        }
    }

    @ViewBuilder var status: some View {
        if a.validCalibration != nil { Pill(text: "Calibrated", color: T.success, wash: T.successSoft) }
        else if a.calibrationMismatch { Pill(text: "Other input", color: T.danger, wash: T.dangerSoft) }
        else { Pill(text: "Not calibrated", color: T.warning, wash: T.warningSoft) }
    }

    func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: T.s2) {
            Text("\(n)").font(.sans(12, .bold)).foregroundStyle(T.accent).frame(width: 14)
            Text(text).font(.sans(12)).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder func result(_ r: CalibrationResult) -> some View {
        VStack(alignment: .leading, spacing: T.s2) {
            ForEach(Array(r.problems.enumerated()), id: \.offset) { _, p in
                Label(p.description, systemImage: p.blocking ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .font(.sans(12)).foregroundStyle(p.blocking ? T.danger : T.warning).fixedSize(horizontal: false, vertical: true)
            }
            if let m = r.measuredDbfs {
                Text(String(format: "Measured %.1f dBFS → offset %@", m, r.offsetDb.map { String(format: "%.1f dB", $0) } ?? "not saved"))
                    .font(.sans(11)).foregroundStyle(T.inkSubtle)
            }
            HStack {
                if r.offsetDb != nil { Button("Save anyway") { a.saveAnyway() } }
                Button("Dismiss") { a.calibrationResult = nil }
            }
        }
        .padding(T.s3)
        .background(T.surfaceRaised, in: RoundedRectangle(cornerRadius: T.rMD))
    }

    var correction: some View {
        VStack(alignment: .leading, spacing: T.s2) {
            Text("Mic correction file").panelLabel()
            HStack {
                Text(a.config.correctionFile ?? "None").font(.sans(12)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Import…") { importing = true }
                if a.config.correctionFile != nil { Button("Remove") { a.clearCorrection() } }
            }
            if let c = a.config.calibration, c.correctionFile != a.config.correctionFile {
                Text("The correction file changed since calibrating. Calibrate again.")
                    .font(.sans(11)).foregroundStyle(T.warning)
            }
        }
    }
}
