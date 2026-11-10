import BassCore
import SwiftUI

/// Time ruler (seconds or bars). Click or drag to scrub.
struct TimeRulerTile: View {
    @Environment(AppModel.self) private var model
    let index: Int
    let geometry: TimelineGeometry
    @State private var dragsDownbeat: Bool?

    var body: some View {
        let frame = geometry.tileFrame(index)
        let range = geometry.tileTimeRange(index)
        let grid = model.grid
        let showsBars = model.rulerShowsBars

        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .windowBackgroundColor)))
            context.fill(
                Path(CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)),
                with: .color(.secondary.opacity(0.5))
            )
            if showsBars {
                drawBars(context: context, size: size, range: range, tileX: frame.x, grid: grid)
            } else {
                drawSeconds(context: context, size: size, range: range, tileX: frame.x)
            }
            // Downbeat marker.
            let downbeatX = geometry.x(grid.downbeat) - frame.x
            if downbeatX >= -6, downbeatX <= size.width + 6 {
                var marker = Path()
                marker.move(to: CGPoint(x: downbeatX - 5, y: size.height - 8))
                marker.addLine(to: CGPoint(x: downbeatX + 5, y: size.height - 8))
                marker.addLine(to: CGPoint(x: downbeatX, y: size.height))
                marker.closeSubpath()
                context.fill(marker, with: .color(.orange))
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    // Grabbing the orange downbeat marker moves bar 1; anywhere else scrubs.
                    if dragsDownbeat == nil {
                        let markerX = geometry.x(model.grid.downbeat) - frame.x
                        dragsDownbeat = abs(value.startLocation.x - markerX) <= 7
                    }
                    let time = geometry.time(atX: frame.x + value.location.x)
                    if dragsDownbeat == true {
                        model.moveDownbeat(to: time, snapTolerance: geometry.time(atX: 6))
                    } else {
                        model.playback.seek(to: time)
                    }
                }
                .onEnded { _ in dragsDownbeat = nil }
        )
        .help("Click or drag to move the playhead · drag the orange marker to move bar 1")
    }

    private func drawSeconds(context: GraphicsContext, size: CGSize, range: ClosedRange<Double>, tileX: CGFloat) {
        let step = Self.niceStep(minimumSeconds: 70 / geometry.pixelsPerSecond)
        let minor = step / 5
        var t = (range.lowerBound / minor).rounded(.down) * minor
        while t <= range.upperBound + minor {
            let x = geometry.x(t) - tileX
            let isMajor = abs((t / step).rounded() * step - t) < minor * 0.01
            let tickHeight: CGFloat = isMajor ? 9 : 4
            context.fill(
                Path(CGRect(x: x, y: size.height - tickHeight, width: 1, height: tickHeight)),
                with: .color(.secondary.opacity(isMajor ? 0.8 : 0.4))
            )
            if isMajor {
                context.draw(
                    Text(Self.label(seconds: t, step: step)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary),
                    at: CGPoint(x: x + 3, y: 7),
                    anchor: .leading
                )
            }
            t += minor
        }
    }

    private func drawBars(context: GraphicsContext, size: CGSize, range: ClosedRange<Double>, tileX: CGFloat, grid: TempoGrid) {
        let barWidth = CGFloat(grid.secondsPerBar * geometry.pixelsPerSecond)
        let labelEvery = max(1, Int(ceil(40 / max(barWidth, 1))))
        for line in grid.lines(in: range) {
            let x = geometry.x(line.time) - tileX
            switch line.kind {
            case .bar:
                context.fill(Path(CGRect(x: x, y: size.height - 10, width: 1, height: 10)), with: .color(.secondary))
                if line.bar % labelEvery == 0 {
                    context.draw(
                        Text("\(line.bar + 1)").font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.secondary),
                        at: CGPoint(x: x + 3, y: 7),
                        anchor: .leading
                    )
                }
            case .beat where barWidth > 60:
                context.fill(Path(CGRect(x: x, y: size.height - 4, width: 1, height: 4)), with: .color(.secondary.opacity(0.5)))
            default:
                break
            }
        }
    }

    static func niceStep(minimumSeconds: Double) -> Double {
        let candidates: [Double] = [0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300]
        return candidates.first { $0 >= minimumSeconds } ?? 600
    }

    static func label(seconds: Double, step: Double) -> String {
        let minutes = Int(seconds / 60)
        let rest = seconds - Double(minutes * 60)
        if step < 1 {
            return String(format: "%d:%04.1f", minutes, rest)
        }
        return String(format: "%d:%02d", minutes, Int(rest.rounded()))
    }
}
