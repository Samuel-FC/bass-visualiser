import BassCore
import SwiftUI

/// Ruler + pitch heatmap + tab staff, all on one horizontally scrolling, time-aligned surface.
///
/// The content is split into fixed-width tiles inside a `LazyHStack`, so only the visible
/// part of a long track is rendered.
struct TimelinePanel: View {
    @Environment(AppModel.self) private var model
    @State private var scrollOffset: CGFloat = 0
    @State private var viewportWidth: CGFloat = 0
    @State private var anchorX: CGFloat = 0
    @State private var pinchBaseZoom: Double?
    @FocusState private var isFocused: Bool

    private static let anchorID = "timeline-scroll-anchor"
    private static let coordinateSpace = "timeline-scroll"

    var body: some View {
        GeometryReader { outer in
            let heatmapHeight = max(outer.size.height - Theme.rulerHeight - Theme.chordLaneHeight - Theme.tabHeight - 1, 120)
            let geometry = TimelineGeometry(
                pixelsPerSecond: model.pixelsPerSecond,
                duration: model.playback.duration,
                heatmapHeight: heatmapHeight
            )
            HStack(spacing: 0) {
                TimelineGutter(geometry: geometry)
                    .frame(width: Theme.gutterWidth)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        ZStack(alignment: .topLeading) {
                            LazyHStack(alignment: .top, spacing: 0) {
                                ForEach(0..<geometry.tileCount, id: \.self) { index in
                                    TileColumn(index: index, geometry: geometry)
                                }
                            }
                            scrollAnchor
                            PlayheadOverlay(geometry: geometry)
                        }
                        .frame(width: geometry.totalWidth, alignment: .leading)
                        .background(scrollOffsetReader)
                    }
                    .coordinateSpace(name: Self.coordinateSpace)
                    .background(Theme.heatmapBackground)
                    .onPreferenceChange(ScrollOffsetKey.self) { scrollOffset = $0 }
                    .background(
                        GeometryReader { viewport in
                            Color.clear
                                .onAppear { viewportWidth = viewport.size.width }
                                .onChange(of: viewport.size.width) { _, width in viewportWidth = width }
                        }
                    )
                    .simultaneousGesture(pinchToZoom)
                    .onChange(of: model.pixelsPerSecond) { oldValue, newValue in
                        // Keep the time at the viewport centre fixed while zooming.
                        let centreTime = Double(scrollOffset + viewportWidth / 2) / oldValue
                        scroll(proxy, toX: CGFloat(centreTime * newValue) - viewportWidth / 2)
                    }
                    .onChange(of: model.playback.currentTime) { _, time in
                        followPlayhead(time: time, geometry: geometry, proxy: proxy)
                    }
                    .onChange(of: model.selectedNoteID) { _, id in
                        revealSelection(id, geometry: geometry, proxy: proxy)
                    }
                }
            }
        }
        // Keyboard editing; the timeline takes focus on appear and whenever it's clicked.
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .simultaneousGesture(TapGesture().onEnded { isFocused = true })
        .onKeyPress(phases: .down) { press in handleKey(press) }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let option = press.modifiers.contains(.option)
        let shift = press.modifiers.contains(.shift)
        guard !press.modifiers.contains(.command) else { return .ignored }
        switch press.key {
        case .delete, .deleteForward:
            guard model.selectedNoteID != nil else { return .ignored }
            model.deleteSelectedNote()
        case .upArrow:
            guard model.selectedNoteID != nil else { return .ignored }
            option ? model.transposeSelected(by: shift ? 12 : 1) : model.moveSelectedString(by: 1)
        case .downArrow:
            guard model.selectedNoteID != nil else { return .ignored }
            option ? model.transposeSelected(by: shift ? -12 : -1) : model.moveSelectedString(by: -1)
        case .leftArrow:
            model.selectAdjacentNote(-1)
        case .rightArrow:
            model.selectAdjacentNote(1)
        case .escape:
            model.select(nil)
        case .return:
            guard model.selectedNoteID != nil else { return .ignored }
            model.auditionSelected()
        default:
            switch press.characters {
            case "d": model.tool = model.tool == .draw ? .select : .draw
            case "v": model.tool = .select
            default: return .ignored
            }
        }
        return .handled
    }

    /// Scrolls a newly selected note into view.
    private func revealSelection(_ id: Note.ID?, geometry: TimelineGeometry, proxy: ScrollViewProxy) {
        guard let id, let note = model.notes.first(where: { $0.id == id }), viewportWidth > 0 else { return }
        let x = geometry.x(note.start)
        if x < scrollOffset + 20 || x > scrollOffset + viewportWidth - 40 {
            scroll(proxy, toX: x - viewportWidth * 0.3)
        }
    }

    /// Invisible view whose x position we move before calling `scrollTo` (macOS 14 has no offset API).
    private var scrollAnchor: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: max(anchorX, 0), height: 1)
            Color.clear.frame(width: 1, height: 1).id(Self.anchorID)
        }
        .allowsHitTesting(false)
    }

    private var scrollOffsetReader: some View {
        GeometryReader { content in
            Color.clear.preference(
                key: ScrollOffsetKey.self,
                value: -content.frame(in: .named(Self.coordinateSpace)).minX
            )
        }
    }

    private var pinchToZoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let base = pinchBaseZoom ?? model.pixelsPerSecond
                pinchBaseZoom = base
                let target = base * value.magnification
                model.pixelsPerSecond = min(max(target, AppModel.zoomRange.lowerBound), AppModel.zoomRange.upperBound)
            }
            .onEnded { _ in pinchBaseZoom = nil }
    }

    private func scroll(_ proxy: ScrollViewProxy, toX x: CGFloat) {
        anchorX = max(0, x)
        // Let the anchor move first, then scroll to it.
        Task { @MainActor in
            proxy.scrollTo(Self.anchorID, anchor: .leading)
        }
    }

    private func followPlayhead(time: Double, geometry: TimelineGeometry, proxy: ScrollViewProxy) {
        guard model.playback.isPlaying, model.followPlayhead, viewportWidth > 0 else { return }
        let x = geometry.x(time)
        if x > scrollOffset + viewportWidth * 0.92 || x < scrollOffset {
            scroll(proxy, toX: x - viewportWidth * 0.08)
        }
    }
}

private struct ScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// One vertical slice of the timeline: ruler, heatmap and tab for a fixed time range.
private struct TileColumn: View {
    let index: Int
    let geometry: TimelineGeometry

    var body: some View {
        let frame = geometry.tileFrame(index)
        VStack(spacing: 0) {
            TimeRulerTile(index: index, geometry: geometry)
                .frame(height: Theme.rulerHeight)
            ChordLaneTile(index: index, geometry: geometry)
                .frame(height: Theme.chordLaneHeight)
            HeatmapTile(index: index, geometry: geometry)
                .frame(height: geometry.heatmapHeight)
            Divider()
            TabStaffTile(index: index, geometry: geometry)
                .frame(height: Theme.tabHeight)
        }
        .frame(width: frame.width)
    }
}

/// The red playback cursor, redrawn every display frame while playing.
private struct PlayheadOverlay: View {
    @Environment(AppModel.self) private var model
    let geometry: TimelineGeometry

    var body: some View {
        let playback = model.playback
        TimelineView(.animation(paused: !playback.isPlaying)) { _ in
            let x = geometry.x(playback.liveTime())
            Rectangle()
                .fill(Theme.playhead)
                .frame(width: 1.5)
                .shadow(color: Theme.playhead.opacity(0.6), radius: 3)
                .offset(x: x - 0.75)
        }
        .frame(height: Theme.rulerHeight + Theme.chordLaneHeight + geometry.heatmapHeight + 1 + Theme.tabHeight)
        .allowsHitTesting(false)
    }
}
