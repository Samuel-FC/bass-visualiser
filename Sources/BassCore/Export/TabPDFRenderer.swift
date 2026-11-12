import CoreGraphics
import CoreText
import Foundation

/// Renders a `TabDocument` as a printable, vector PDF: title header, 4-line tab staves with a TAB
/// clef, time signature, bar lines, measure numbers and proportionally spaced fret numbers.
public enum TabPDFRenderer {
    public struct Style: Sendable {
        public var pageSize: CGSize
        public var margin: CGFloat = 44
        /// Distance between two string lines.
        public var lineSpacing: CGFloat = 11
        /// Vertical space between systems (bottom string → next system's top string).
        public var systemGap: CGFloat = 42
        public var fretFontSize: CGFloat = 9.5
        /// Minimum horizontal room per used grid slot.
        public var slotWidth: CGFloat = 13
        public var barPadding: CGFloat = 9
        public var minimumBarWidth: CGFloat = 84

        public init(pageSize: CGSize) {
            self.pageSize = pageSize
        }

        public static let a4 = Style(pageSize: CGSize(width: 595.28, height: 841.89))
        public static let letter = Style(pageSize: CGSize(width: 612, height: 792))

        /// US-style regions get Letter, everyone else A4.
        public static func forLocale(_ locale: Locale = .current) -> Style {
            let letterRegions: Set<String> = ["US", "CA", "MX", "PH", "CL", "CO", "VE", "GT", "CR", "PR"]
            return letterRegions.contains(locale.region?.identifier ?? "") ? .letter : .a4
        }
    }

    public static func write(_ document: TabDocument, to url: URL, style: Style = .a4) throws {
        try render(document, style: style).write(to: url, options: .atomic)
    }

    public static func render(_ document: TabDocument, style: Style = .a4) -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: style.pageSize)
        let info: [CFString: Any] = [
            kCGPDFContextTitle: document.title,
            kCGPDFContextCreator: "Bass visualiser",
        ]
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary)
        else { return Data() }

        Renderer(document: document, style: style, context: context).draw()
        context.closePDF()
        return data as Data
    }

    // MARK: - Layout & drawing

    private struct Renderer {
        let document: TabDocument
        let style: Style
        let context: CGContext

        var staffHeight: CGFloat { style.lineSpacing * CGFloat(document.tuning.stringCount - 1) }
        var contentWidth: CGFloat { style.pageSize.width - 2 * style.margin }

        // Fonts
        let titleFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, 20, nil)!
        let subtitleFont = CTFontCreateUIFontForLanguage(.system, 10, nil)!
        let smallFont = CTFontCreateUIFontForLanguage(.system, 7.5, nil)!
        let clefFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, 10.5, nil)!
        let timeSignatureFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, 17, nil)!
        let chordFont = CTFontCreateUIFontForLanguage(.emphasizedSystem, 9, nil)!
        var fretFont: CTFont { CTFontCreateUIFontForLanguage(.emphasizedSystem, style.fretFontSize, nil)! }

        let black = CGColor(gray: 0, alpha: 1)
        let grey = CGColor(gray: 0.42, alpha: 1)
        let white = CGColor(gray: 1, alpha: 1)

        func naturalWidth(_ measure: TabMeasure) -> CGFloat {
            let steps = document.stepsPerBar
            let stride = TabDocument.finestStride(of: measure, stepsPerBar: steps)
            let slots = CGFloat(steps / stride)
            let wide = measure.events.contains { $0.fret >= 10 } ? 1.25 : 1.0
            return max(style.minimumBarWidth, 2 * style.barPadding + slots * style.slotWidth * wide)
        }

        func draw() {
            let stringNames = document.tuning.stringNames
            let nameWidth: CGFloat = 10
            let clefWidth: CGFloat = 16
            let timeSignatureWidth: CGFloat = 16
            let firstIndent = nameWidth + clefWidth + timeSignatureWidth
            let indent = nameWidth + clefWidth

            // Lines (systems), justified to the full width (the last line only if it's reasonably full).
            let lines = document.lines(availableWidth: Double(contentWidth - firstIndent)) { Double(naturalWidth($0)) }
            let systemHeight = staffHeight + style.systemGap
            let headerHeight: CGFloat = 70
            let footerHeight: CGFloat = 26

            var pageNumber = 0
            var y: CGFloat = 0 // top staff line of the next system, in PDF coordinates (origin bottom-left)
            let pageCount = max(1, estimatePages(lineCount: lines.count, systemHeight: systemHeight, headerHeight: headerHeight, footerHeight: footerHeight))

            func beginPage() {
                if pageNumber > 0 { context.endPDFPage() }
                pageNumber += 1
                context.beginPDFPage(nil)
                var top = style.pageSize.height - style.margin
                if pageNumber == 1 {
                    drawText(document.title, font: titleFont, color: black, at: CGPoint(x: style.pageSize.width / 2, y: top - 18), align: .center)
                    drawText(document.subtitle, font: subtitleFont, color: grey, at: CGPoint(x: style.pageSize.width / 2, y: top - 36), align: .center)
                    top -= headerHeight
                } else {
                    drawText(document.title, font: smallFont, color: grey, at: CGPoint(x: style.margin, y: top - 4), align: .left)
                    top -= 24
                }
                drawText(
                    "Page \(pageNumber) of \(pageCount)  ·  Bass visualiser",
                    font: smallFont, color: grey,
                    at: CGPoint(x: style.pageSize.width / 2, y: style.margin - 14), align: .center
                )
                y = top - 14 // room for measure numbers
            }

            beginPage()
            if lines.isEmpty {
                drawText("No notes to show.", font: subtitleFont, color: grey, at: CGPoint(x: style.margin, y: y - 20), align: .left)
            }

            for (lineIndex, line) in lines.enumerated() {
                if y - staffHeight < style.margin + footerHeight {
                    beginPage()
                }
                let isFirst = lineIndex == 0
                let leading = isFirst ? firstIndent : indent
                let x0 = style.margin
                let staffLeft = x0 + nameWidth
                let available = contentWidth - leading
                let natural = line.map(naturalWidth).reduce(0, +)
                let isLast = lineIndex == lines.count - 1
                let scale = isLast && natural < available * 0.75 ? 1 : available / natural

                // Staff lines (string 0 = lowest = bottom line).
                context.setStrokeColor(black)
                context.setLineWidth(0.5)
                let staffRight = isLast && scale == 1 ? x0 + leading + natural : x0 + contentWidth
                for string in 0..<document.tuning.stringCount {
                    let ly = y - CGFloat(document.tuning.stringCount - 1 - string) * style.lineSpacing
                    context.move(to: CGPoint(x: staffLeft, y: ly))
                    context.addLine(to: CGPoint(x: staffRight, y: ly))
                    drawText(stringNames[string], font: smallFont, color: grey, at: CGPoint(x: x0 + nameWidth / 2 - 1, y: ly), align: .center, verticalCentre: true)
                }
                context.strokePath()

                // Opening bar line + TAB clef.
                drawBarLine(at: staffLeft, top: y, thick: false)
                let clefX = staffLeft + clefWidth / 2 + 2
                let mid = y - staffHeight / 2
                for (i, letter) in ["T", "A", "B"].enumerated() {
                    drawText(letter, font: clefFont, color: black, at: CGPoint(x: clefX, y: mid + (1 - CGFloat(i)) * staffHeight / 3), align: .center, verticalCentre: true)
                }
                if isFirst {
                    let tsX = staffLeft + clefWidth + timeSignatureWidth / 2 + 2
                    drawText("\(document.grid.beatsPerBar)", font: timeSignatureFont, color: black, at: CGPoint(x: tsX, y: mid + staffHeight / 4), align: .center, verticalCentre: true)
                    drawText("\(document.grid.beatUnit)", font: timeSignatureFont, color: black, at: CGPoint(x: tsX, y: mid - staffHeight / 4), align: .center, verticalCentre: true)
                }

                // Bars.
                var barX = x0 + leading
                var chordLabelEnd = -CGFloat.infinity
                for (barIndex, measure) in line.enumerated() {
                    let width = naturalWidth(measure) * scale
                    if measure.number > 0 {
                        drawText("\(measure.number)", font: smallFont, color: grey, at: CGPoint(x: barX + 2, y: y + 7), align: .left)
                    }
                    let inner = width - 2 * style.barPadding
                    // Chord symbols above the bar, at their position, never overprinting.
                    for chord in document.chords(in: measure, includeCurrent: barIndex == 0) {
                        let cx = max(barX + style.barPadding + CGFloat(chord.step) / CGFloat(document.stepsPerBar) * inner, chordLabelEnd + 4)
                        let line = makeLine(chord.name, font: chordFont, color: black)
                        let labelWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                        guard cx + labelWidth <= x0 + contentWidth else { continue }
                        context.textPosition = CGPoint(x: cx, y: y + 17)
                        CTLineDraw(line, context)
                        chordLabelEnd = cx + labelWidth
                    }
                    for event in measure.events {
                        let ex = barX + style.barPadding + CGFloat(event.step) / CGFloat(document.stepsPerBar) * inner + 4
                        let ey = y - CGFloat(document.tuning.stringCount - 1 - event.string) * style.lineSpacing
                        drawFret(event.fret, at: CGPoint(x: ex, y: ey))
                    }
                    barX += width
                    let isFinal = isLast && barIndex == line.count - 1
                    drawBarLine(at: barX, top: y, thick: isFinal)
                }

                y -= systemHeight
            }
            context.endPDFPage()
        }

        func estimatePages(lineCount: Int, systemHeight: CGFloat, headerHeight: CGFloat, footerHeight: CGFloat) -> Int {
            let usable = style.pageSize.height - 2 * style.margin - footerHeight
            let firstPage = max(1, Int((usable - headerHeight - 14 + style.systemGap) / systemHeight))
            let otherPages = max(1, Int((usable - 24 - 14 + style.systemGap) / systemHeight))
            if lineCount <= firstPage { return 1 }
            return 1 + Int(ceil(Double(lineCount - firstPage) / Double(otherPages)))
        }

        func drawBarLine(at x: CGFloat, top: CGFloat, thick: Bool) {
            context.setStrokeColor(black)
            if thick {
                context.setLineWidth(0.6)
                context.move(to: CGPoint(x: x - 4, y: top))
                context.addLine(to: CGPoint(x: x - 4, y: top - staffHeight))
                context.strokePath()
                context.setLineWidth(2.2)
                context.move(to: CGPoint(x: x - 1.1, y: top))
                context.addLine(to: CGPoint(x: x - 1.1, y: top - staffHeight))
                context.strokePath()
            } else {
                context.setLineWidth(0.7)
                context.move(to: CGPoint(x: x, y: top))
                context.addLine(to: CGPoint(x: x, y: top - staffHeight))
                context.strokePath()
            }
        }

        /// Fret number centred on (x, string line) with a white knock-out behind it.
        func drawFret(_ fret: Int, at point: CGPoint) {
            let line = makeLine(String(fret), font: fretFont, color: black)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let height = CTFontGetCapHeight(fretFont)
            let origin = CGPoint(x: point.x - width / 2, y: point.y - height / 2)
            context.setFillColor(white)
            context.fill(CGRect(x: origin.x - 1.5, y: origin.y - 1.5, width: width + 3, height: height + 3))
            context.textPosition = origin
            CTLineDraw(line, context)
        }

        enum Alignment { case left, center }

        func makeLine(_ text: String, font: CTFont, color: CGColor) -> CTLine {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
            return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        }

        func drawText(_ text: String, font: CTFont, color: CGColor, at point: CGPoint, align: Alignment, verticalCentre: Bool = false) {
            let line = makeLine(text, font: font, color: color)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            var x = point.x
            if align == .center { x -= width / 2 }
            var y = point.y
            if verticalCentre { y -= CTFontGetCapHeight(font) / 2 }
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }
    }
}
