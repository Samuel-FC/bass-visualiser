import BassCore
import CoreGraphics

/// Maps time ↔ x and pitch ↔ y for every timeline layer, so the heatmap, tab and ruler stay aligned.
struct TimelineGeometry: Equatable {
    var pixelsPerSecond: Double
    var duration: Double
    var heatmapHeight: CGFloat
    var lowMidi: Int = Pitch.bassRange.lowerBound
    var highMidi: Int = Pitch.bassRange.upperBound
    var tileWidth: CGFloat = Theme.tileWidth

    var totalWidth: CGFloat { max(CGFloat(duration * pixelsPerSecond), 1) }
    var semitoneCount: Int { highMidi - lowMidi + 1 }
    var rowHeight: CGFloat { heatmapHeight / CGFloat(semitoneCount) }

    var tileCount: Int { max(1, Int(ceil(totalWidth / tileWidth))) }

    func x(_ time: Double) -> CGFloat { CGFloat(time * pixelsPerSecond) }
    func time(atX x: CGFloat) -> Double { Double(x) / pixelsPerSecond }

    /// Vertical centre of a (fractional) MIDI pitch; low notes at the bottom.
    func y(midi: Double) -> CGFloat {
        heatmapHeight * (1 - CGFloat(midi - (Double(lowMidi) - 0.5)) / CGFloat(semitoneCount))
    }

    func midi(atY y: CGFloat) -> Double {
        Double(lowMidi) - 0.5 + Double((1 - y / heatmapHeight) * CGFloat(semitoneCount))
    }

    /// Left edge (points) and width of a tile; the last tile is trimmed to the content width.
    func tileFrame(_ index: Int) -> (x: CGFloat, width: CGFloat) {
        let x = CGFloat(index) * tileWidth
        return (x, max(1, min(tileWidth, totalWidth - x)))
    }

    func tileTimeRange(_ index: Int) -> ClosedRange<Double> {
        let frame = tileFrame(index)
        return time(atX: frame.x)...time(atX: frame.x + frame.width)
    }
}

/// Vertical layout of the tab staff (shared by the gutter labels and the tab tiles).
struct TabStaffMetrics {
    var height: CGFloat = Theme.tabHeight
    var stringCount: Int = 4
    var verticalMargin: CGFloat = 22

    var lineSpacing: CGFloat {
        (height - 2 * verticalMargin) / CGFloat(max(stringCount - 1, 1))
    }

    /// y of a string line; string 0 (lowest) is drawn at the bottom like real tab.
    func y(string: Int) -> CGFloat {
        verticalMargin + CGFloat(stringCount - 1 - string) * lineSpacing
    }

    /// Nearest string for a y position.
    func string(atY y: CGFloat) -> Int {
        let index = Int(((y - verticalMargin) / lineSpacing).rounded())
        return min(max(stringCount - 1 - index, 0), stringCount - 1)
    }
}
