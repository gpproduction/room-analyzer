import SwiftUI
import AnalyzerEngine

/// Live RTA bars, one per band, with a dB scale and peak-hold ticks that hold for a moment
/// and then fall. Bands too narrow to measure (fewer than 2 FFT bins) are left empty.
struct RTAView: View {
    var bands: [Band]
    var levels: [Double?]
    var binCounts: [Int]
    /// dB at the bottom and top of the scale.
    var range: ClosedRange<Double>
    var unit: String

    @State private var peaks: [Double] = []
    @State private var peakAt: [Date] = []

    static let hold = 1.5, fall = 12.0   // seconds held, then dB per second

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            Canvas { ctx, size in draw(ctx, size, now: tl.date) }
        }
        .onChange(of: levels.map { $0 ?? -999 }) { _, _ in updatePeaks() }
        .background(T.surfaceSunken, in: RoundedRectangle(cornerRadius: T.rMD))
        .accessibilityElement()
        .accessibilityLabel("Spectrum")
    }

    private func updatePeaks() {
        let now = Date()
        if peaks.count != levels.count { peaks = levels.map { $0 ?? -999 }; peakAt = levels.map { _ in now }; return }
        for (i, v) in levels.enumerated() {
            let cur = decayed(i, now)
            if let v, v >= cur { peaks[i] = v; peakAt[i] = now }
        }
    }

    private func decayed(_ i: Int, _ now: Date) -> Double {
        guard i < peaks.count else { return -999 }
        let age = now.timeIntervalSince(peakAt[i]) - Self.hold
        return age > 0 ? peaks[i] - age * Self.fall : peaks[i]
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, now: Date) {
        let left: CGFloat = 40, bottom: CGFloat = 22, top: CGFloat = 8, right: CGFloat = 8
        let plot = CGRect(x: left, y: top, width: max(1, size.width - left - right), height: max(1, size.height - top - bottom))
        let lo = range.lowerBound, hi = range.upperBound
        func y(_ db: Double) -> CGFloat { plot.maxY - CGFloat((min(hi, max(lo, db)) - lo) / (hi - lo)) * plot.height }

        // Scale: a line every 10 dB.
        var db = (lo / 10).rounded(.up) * 10
        while db <= hi {
            let yy = y(db)
            ctx.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: yy)); $0.addLine(to: CGPoint(x: plot.maxX, y: yy)) },
                       with: .color(T.line), lineWidth: 1)
            ctx.draw(Text(String(format: "%.0f", db)).font(.sans(10)).foregroundStyle(T.inkSubtle),
                     at: CGPoint(x: plot.minX - 6, y: yy), anchor: .trailing)
            db += 10
        }
        ctx.draw(Text(unit).font(.sans(10, .bold)).foregroundStyle(T.inkSubtle), at: CGPoint(x: 2, y: plot.maxY + 12), anchor: .leading)

        guard !bands.isEmpty else { return }
        let w = plot.width / CGFloat(bands.count)
        let gap = max(1, w * 0.18)
        // Label the band nearest each octave (⅙-octave bands don't land on 1000 exactly).
        let labelled = Set([31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].compactMap { f in
            bands.indices.min { abs(log(bands[$0].center / f)) < abs(log(bands[$1].center / f)) }
        })
        for (i, b) in bands.enumerated() {
            let x = plot.minX + CGFloat(i) * w
            if labelled.contains(i) {
                let t = b.nominal >= 1000 ? String(format: b.nominal.truncatingRemainder(dividingBy: 1000) == 0 ? "%.0fk" : "%.1fk", b.nominal / 1000)
                    : (b.nominal == b.nominal.rounded() ? String(format: "%.0f", b.nominal) : String(format: "%.1f", b.nominal))
                ctx.draw(Text(t).font(.sans(10)).foregroundStyle(T.inkSubtle), at: CGPoint(x: x + w / 2, y: plot.maxY + 12))
            }
            let tooNarrow = i < binCounts.count && binCounts[i] < 2
            if tooNarrow {
                let r = CGRect(x: x + gap / 2, y: plot.minY, width: w - gap, height: plot.height)
                ctx.fill(Path(r), with: .color(T.surface.opacity(0.6)))
                continue
            }
            if i < levels.count, let v = levels[i] {
                let r = CGRect(x: x + gap / 2, y: y(v), width: w - gap, height: plot.maxY - y(v))
                ctx.fill(Path(roundedRect: r, cornerRadius: 1.5), with: .color(T.accentStrong))
            }
            let p = decayed(i, now)
            if p > lo {
                let r = CGRect(x: x + gap / 2, y: y(p) - 1, width: w - gap, height: 2)
                ctx.fill(Path(r), with: .color(T.ink))
            }
        }
    }
}

/// The input's sample peak, −60 to 0 dBFS, with a red CLIP light.
struct InputMeter: View {
    var peakDbfs: Double?
    var clipping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: T.s2) {
            HStack {
                Text("Input peak").panelLabel()
                Spacer()
                Text(peakDbfs.map { String(format: "%.1f dBFS", $0) } ?? "—").font(.sans(12, .semibold)).monospacedDigit()
                    .foregroundStyle(T.inkMuted)
                Pill(text: "Clip", color: clipping ? T.onDanger : T.inkSubtle, wash: clipping ? T.danger : T.surfaceRaised)
            }
            GeometryReader { g in
                let frac = CGFloat(max(0, min(1, ((peakDbfs ?? -100) + 60) / 60)))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: T.rSM).fill(T.surfaceSunken)
                    RoundedRectangle(cornerRadius: T.rSM)
                        .fill((peakDbfs ?? -100) > -6 ? T.danger : (peakDbfs ?? -100) > -18 ? T.warning : T.success)
                        .frame(width: g.size.width * frac)
                    // −18 and −6 dBFS marks
                    ForEach([-18.0, -6.0], id: \.self) { m in
                        Rectangle().fill(T.lineStrong).frame(width: 1).offset(x: g.size.width * CGFloat((m + 60) / 60))
                    }
                }
            }
            .frame(height: 10)
        }
    }
}
