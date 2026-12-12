import SwiftUI
import DesignKit

/// The design tokens from the DesignKit module (Sources/DesignKit), in one place. `T` is the short name the views use.
enum T {
    static let bg = SignalColor.bg
    static let surface = SignalColor.surface
    static let toolbar = SignalColor.toolbar
    static let header = SignalColor.header
    static let surfaceRaised = SignalColor.surfaceRaised
    static let surfaceSunken = SignalColor.surfaceSunken
    static let line = SignalColor.line
    static let lineStrong = SignalColor.lineStrong
    static let ink = SignalColor.ink
    static let inkMuted = SignalColor.inkMuted
    static let inkSubtle = SignalColor.inkSubtle
    static let accent = SignalColor.accent
    static let accentStrong = SignalColor.accentStrong
    static let accentSoft = SignalColor.accentSoft
    static let onAction = SignalColor.onAction
    static let success = SignalColor.success
    static let successSoft = SignalColor.successSoft
    static let warning = SignalColor.warning
    static let warningSoft = SignalColor.warningSoft
    static let danger = SignalColor.danger
    static let dangerSoft = SignalColor.dangerSoft
    static let onDanger = SignalColor.onDanger

    static let s1 = SignalSpace.s1, s2 = SignalSpace.s2, s3 = SignalSpace.s3, s4 = SignalSpace.s4, s5 = SignalSpace.s5, s6 = SignalSpace.s6
    static let rSM = SignalSpace.rSM, rMD = SignalSpace.rMD, rLG = SignalSpace.rLG
}

extension Font {
    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .signalSans(size, weight) }
}

extension View {
    /// ALL CAPS panel label, tracked out.
    func panelLabel(_ color: Color = T.inkSubtle) -> some View { signalPanelLabel(color) }

    /// A panel: surface fill, hairline border, rounded.
    func panel() -> some View {
        padding(T.s4)
            .background(T.surface, in: RoundedRectangle(cornerRadius: T.rLG))
            .overlay(RoundedRectangle(cornerRadius: T.rLG).strokeBorder(T.line))
    }
}

/// A status word on a coloured wash: "LIVE", "NOT CALIBRATED".
struct Pill: View {
    var text: String
    var color: Color
    var wash: Color
    var body: some View {
        Text(text.uppercased()).font(.sans(11, .bold)).tracking(1).foregroundStyle(color)
            .padding(.horizontal, T.s2).padding(.vertical, 3)
            .background(wash, in: Capsule())
    }
}

/// A full-width warning strip. Red for things that stop the measurement being right.
struct Banner: View {
    enum Kind { case danger, warning }
    var kind: Kind
    var title: String
    var detail: String?
    var body: some View {
        HStack(alignment: .top, spacing: T.s3) {
            Image(systemName: kind == .danger ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 18, weight: .bold))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.sans(15, .bold))
                if let detail { Text(detail).font(.sans(13)).opacity(0.9) }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(kind == .danger ? T.onDanger : T.ink)
        .padding(T.s3)
        .background(kind == .danger ? T.danger : T.warningSoft, in: RoundedRectangle(cornerRadius: T.rMD))
        .overlay(RoundedRectangle(cornerRadius: T.rMD).strokeBorder(kind == .danger ? .clear : T.warning))
    }
}
