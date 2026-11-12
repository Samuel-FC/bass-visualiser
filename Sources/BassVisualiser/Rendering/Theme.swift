import SwiftUI

/// Shared colours and metrics for the timeline.
enum Theme {
    // Heatmap colour scale: black → dark green → green → yellow-green → bright yellow.
    static let heatmapStops: [(position: Double, rgb: (Double, Double, Double))] = [
        (0.00, (0.000, 0.000, 0.000)),
        (0.25, (0.035, 0.165, 0.071)),
        (0.50, (0.122, 0.478, 0.180)),
        (0.75, (0.561, 0.820, 0.235)),
        (1.00, (0.965, 1.000, 0.353)),
    ]

    static let heatmapBackground = Color(red: 0.02, green: 0.03, blue: 0.02)
    static let semitoneLine = Color.white.opacity(0.05)
    static let octaveLine = Color.white.opacity(0.16)
    static let barLine = Color.white.opacity(0.35)
    static let beatLine = Color.white.opacity(0.12)
    static let playhead = Color(red: 1.0, green: 0.30, blue: 0.25)
    static let noteFill = Color(red: 0.35, green: 0.75, blue: 1.0).opacity(0.35)
    static let noteStroke = Color(red: 0.55, green: 0.85, blue: 1.0)
    static let selectedNote = Color(red: 1.0, green: 0.55, blue: 0.15)
    /// Fret numbers whose position the user pinned.
    static let lockedFret = Color(red: 0.25, green: 0.55, blue: 1.0)

    static let tabBackground = Color(nsColor: .textBackgroundColor)
    static let tabLine = Color.secondary.opacity(0.6)

    static let rulerHeight: CGFloat = 24
    static let chordLaneHeight: CGFloat = 20
    static let chordFill = Color(red: 0.55, green: 0.45, blue: 0.95).opacity(0.22)
    static let chordStroke = Color(red: 0.62, green: 0.52, blue: 1.0).opacity(0.7)
    static let tabHeight: CGFloat = 112
    static let gutterWidth: CGFloat = 44
    static let tileWidth: CGFloat = 512
}
