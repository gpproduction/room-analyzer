import SwiftUI
import AppKit
import DesignKit
import AnalyzerEngine

@main
struct RoomAnalyzerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var analyzer = Analyzer.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Room Analyzer", id: "main") {
            MainView().environmentObject(analyzer).preferredColorScheme(.dark)
        }
        .defaultSize(width: 1180, height: 720)

        Settings {
            SettingsView().environmentObject(analyzer)
        }

        MenuBarExtra {
            MenuBarPanel().environmentObject(analyzer)
        } label: {
            MenuBarLabel().environmentObject(analyzer)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        SignalFont.register()
    }

    /// Closing the window keeps measuring and sending; the menu bar shows the level.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// "88 dBA ●" in the menu bar. The dot is green when Backstage is receiving.
struct MenuBarLabel: View {
    @EnvironmentObject var a: Analyzer

    var body: some View {
        let level = a.spl(.A).map { String(format: "%.0f dBA", $0) } ?? (a.inputState != .running ? "No input" : a.validCalibration == nil ? "Not calibrated" : "-- dBA")
        HStack(spacing: 4) {
            Image(nsImage: Self.dot(color))
            Text(level).monospacedDigit()
        }
    }

    var color: NSColor {
        if case .lost = a.inputState { return SignalColor.nsColor(SignalColor.Hex.danger.dark) }
        if a.clipping { return SignalColor.nsColor(SignalColor.Hex.danger.dark) }
        switch a.connection {
        case .connected: return SignalColor.nsColor(SignalColor.Hex.success.dark)
        case .connecting: return SignalColor.nsColor(SignalColor.Hex.warning.dark)
        case .off: return .secondaryLabelColor
        default: return SignalColor.nsColor(SignalColor.Hex.danger.dark)
        }
    }

    /// A coloured dot that stays coloured (menu bar images are otherwise drawn as templates).
    static func dot(_ color: NSColor) -> NSImage {
        let img = NSImage(size: NSSize(width: 9, height: 9), flipped: false) { r in
            color.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }
}

struct MenuBarPanel: View {
    @EnvironmentObject var a: Analyzer
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: T.s3) {
            HStack(alignment: .lastTextBaseline) {
                Text(a.spl(.A).map { String(format: "%.1f", $0) } ?? "—").font(.sans(40, .bold)).monospacedDigit()
                Text("dB(A) Slow").panelLabel()
                Spacer()
                ConnectionDot(state: a.connection)
            }
            if let low = a.spl(.C).flatMap({ c in a.spl(.A).map { c - $0 } }) {
                Text(String(format: "Low end (C−A) %.1f dB", low)).font(.sans(12)).foregroundStyle(T.inkMuted)
            }
            Text(a.inputLabel).font(.sans(12)).foregroundStyle(T.inkMuted)
            if let c = a.validCalibration {
                Text("Calibrated \(CalibrationMath.age(c.at))").font(.sans(12)).foregroundStyle(T.inkMuted)
            } else {
                Text(a.calibrationMismatch ? "Calibration is for another input" : "Not calibrated").font(.sans(12, .bold)).foregroundStyle(T.warning)
            }
            if case .lost(let n) = a.inputState {
                Text("Input gone: \(n)").font(.sans(12, .bold)).foregroundStyle(T.danger)
            }
            Divider()
            HStack {
                Button("Open Room Analyzer") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(T.s4)
        .frame(width: 300)
        .preferredColorScheme(.dark)
    }
}
