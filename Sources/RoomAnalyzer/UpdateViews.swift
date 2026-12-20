import SwiftUI
import AnalyzerEngine

/// A strip across the top of the window when there's a newer version. Calm, not a warning:
/// the meter is still right.
struct UpdateStrip: View {
    @EnvironmentObject var u: Updater

    var body: some View {
        if let r = u.available {
            HStack(spacing: T.s3) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 18)).foregroundStyle(T.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Room Analyzer \(r.version.description) is ready to install").font(.sans(14, .bold))
                    Text(detail).font(.sans(12)).foregroundStyle(failed ? T.danger : T.inkMuted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if failed { Link("Download by hand", destination: Updater.downloads).font(.sans(12)) }
                UpdateButton()
            }
            .padding(T.s3)
            .background(T.surfaceRaised, in: RoundedRectangle(cornerRadius: T.rMD))
            .overlay(RoundedRectangle(cornerRadius: T.rMD).strokeBorder(T.line))
        }
    }

    private var failed: Bool { if case .failed = u.state { true } else { false } }
    private var detail: String {
        if case .failed(let why, _) = u.state { return why }
        return "Levels stop for a few seconds while it reopens, so not during a service. macOS will ask to use the microphone again: click Allow."
    }
}

/// "Update", or what it's doing.
struct UpdateButton: View {
    @EnvironmentObject var u: Updater

    var body: some View {
        if case .installing(_, let step) = u.state {
            ProgressView().controlSize(.small)
            Text(step).font(.sans(12)).foregroundStyle(T.inkMuted)
        } else {
            Button("Update and reopen") { Task { await u.install() } }
        }
    }
}

/// Settings → Updates.
struct UpdateSettings: View {
    @EnvironmentObject var u: Updater

    var body: some View {
        Section("Updates") {
            LabeledContent("Room Analyzer \(Analyzer.version)") {
                if u.available != nil {
                    HStack { UpdateButton() }
                } else {
                    Button(u.state == .checking ? "Checking…" : "Check for updates") { Task { await u.check() } }.disabled(u.busy)
                }
            }
            Text(status).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var status: String {
        switch u.state {
        case .available(let r), .installing(let r, _):
            return "\(r.version) is ready. Levels stop for a few seconds while it reopens, and macOS will ask to use the microphone again."
        case .failed(let why, _): return why
        case .upToDate:
            return "This is the newest version. Checked \(u.lastChecked?.formatted(date: .omitted, time: .shortened) ?? "just now")."
        default: return "Checks when it opens and every 6 hours. It never installs by itself."
        }
    }
}
