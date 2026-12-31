import AppKit
import JiraffeCore
import SwiftUI

/// Renders Jira ADF `RichBlock` arrays inside a single read-only AppKit `NSTextView`,
/// enabling native macOS multi-paragraph drag selection, `⌘A` / `⌘C`, clickable in-app
/// links, `⌘F` highlights, and crisp Retina typography across zoom levels.
struct RichBlocksView: View {
    let blocks: [RichBlock]
    var highlightQuery: String = ""
    var blockIDPrefix: String? = nil
    var activeScrollTargetID: String? = nil

    @Environment(\.zoomMetrics) private var metrics
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RichBlocksAppKitView(
            blocks: blocks,
            highlightQuery: highlightQuery,
            blockIDPrefix: blockIDPrefix,
            activeScrollTargetID: activeScrollTargetID,
            scale: Double(metrics.scale),
            colorScheme: colorScheme,
            onOpenURL: { url in
                openURL(url)
            }
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - NSViewRepresentable

private struct RichBlocksAppKitView: NSViewRepresentable {
    let blocks: [RichBlock]
    let highlightQuery: String
    let blockIDPrefix: String?
    let activeScrollTargetID: String?
    let scale: Double
    let colorScheme: ColorScheme
    let onOpenURL: (URL) -> Void

    struct RenderSignature: Equatable, Hashable {
        let blocks: [RichBlock]
        let highlightQuery: String
        let blockIDPrefix: String?
        let activeScrollTargetID: String?
        let scale: Double
        let colorScheme: ColorScheme
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var onOpenURL: (URL) -> Void
        var lastSignature: RenderSignature?
        var lastScrolledTargetID: String?

        init(onOpenURL: @escaping (URL) -> Void) {
            self.onOpenURL = onOpenURL
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = link as? URL {
                onOpenURL(url)
                return true
            }
            if let string = link as? String, let url = URL(string: string) {
                onOpenURL(url)
                return true
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpenURL: onOpenURL)
    }

    func makeNSView(context: Context) -> RichDocumentTextView {
        let textView = RichDocumentTextView.makeTextKit1()
        textView.delegate = context.coordinator
        applyContent(to: textView, coordinator: context.coordinator)
        return textView
    }

    func updateNSView(_ nsView: RichDocumentTextView, context: Context) {
        context.coordinator.onOpenURL = onOpenURL
        applyContent(to: nsView, coordinator: context.coordinator)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: RichDocumentTextView,
        context: Context
    ) -> CGSize? {
        if let width = proposal.width {
            if width <= 1 {
                // Allow SwiftUI to shrink this view freely when probing minimum column widths
                // (e.g., NavigationSplitView sidebar toggle and window resizing).
                return CGSize(width: 0, height: 1)
            }
            if width.isFinite {
                return nsView.measuredSize(forWidth: width)
            }
        }
        let fallbackWidth = nsView.bounds.width > 1 ? nsView.bounds.width : RichDocumentTextView.lastKnownWidth
        return nsView.measuredSize(forWidth: fallbackWidth)
    }

    private func applyContent(to textView: RichDocumentTextView, coordinator: Coordinator) {
        let signature = RenderSignature(
            blocks: blocks,
            highlightQuery: highlightQuery,
            blockIDPrefix: blockIDPrefix,
            activeScrollTargetID: activeScrollTargetID,
            scale: scale,
            colorScheme: colorScheme
        )

        if coordinator.lastSignature != signature {
            coordinator.lastSignature = signature
            let document = RichDocumentCache.shared.document(for: signature) {
                RichDocumentBuilder.build(
                    blocks: blocks,
                    highlightQuery: highlightQuery,
                    blockIDPrefix: blockIDPrefix,
                    activeScrollTargetID: activeScrollTargetID,
                    scale: scale
                )
            }
            textView.apply(document: document, scale: CGFloat(scale))
        }

        if let targetID = activeScrollTargetID,
           targetID != coordinator.lastScrolledTargetID,
           textView.hasBlockTarget(targetID)
        {
            coordinator.lastScrolledTargetID = targetID
            DispatchQueue.main.async {
                textView.scrollBlockIntoView(targetID: targetID)
            }
        } else if activeScrollTargetID == nil {
            coordinator.lastScrolledTargetID = nil
        }
    }
}

// MARK: - Built Document Model & Cache

@MainActor
private final class RichDocumentCache {
    static let shared = RichDocumentCache()

    private final class Entry {
        let signature: RichBlocksAppKitView.RenderSignature
        let document: RichDocument

        init(signature: RichBlocksAppKitView.RenderSignature, document: RichDocument) {
            self.signature = signature
            self.document = document
        }
    }

    private let cache = NSCache<NSNumber, Entry>()

    private init() {
        cache.countLimit = 512
    }

    func document(
        for signature: RichBlocksAppKitView.RenderSignature,
        build: () -> RichDocument
    ) -> RichDocument {
        let key = NSNumber(value: signature.hashValue)
        if let hit = cache.object(forKey: key), hit.signature == signature {
            return hit.document
        }
        let built = build()
        cache.setObject(Entry(signature: signature, document: built), forKey: key)
        return built
    }
}

private struct RichDocument {
    struct DecorationSpan: Equatable {
        enum Kind: Equatable {
            case panel(tintName: String)
            case codeBlock
            case blockquote
            case rule
            case inlineCode
            case activeFindBlock
        }

        let range: NSRange
        let kind: Kind
        let nestingDepth: Int
    }

    let attributedString: NSAttributedString
    /// Pre-sorted in draw order (outermost nesting depth first) so `drawBackground` never sorts on paint frames.
    let decorations: [DecorationSpan]
    let blockRanges: [String: NSRange]
    let needsTopBoxInset: Bool
    let needsBottomBoxInset: Bool
}

// MARK: - Custom TextKit 1 NSTextView

private final class RichDocumentTextView: NSTextView {
    fileprivate static var lastKnownWidth: CGFloat = 560

    private var decorations: [RichDocument.DecorationSpan] = []
    private var blockRanges: [String: NSRange] = [:]
    private var zoomScale: CGFloat = 1.0
    private var cachedSizesByHalfPointWidth: [Int: CGSize] = [:]
    private var isMeasuring = false

    static func makeTextKit1() -> RichDocumentTextView {
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let initialWidth = max(120, Self.lastKnownWidth)
        let textContainer = NSTextContainer(
            size: NSSize(width: initialWidth, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = false
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        let textView = RichDocumentTextView(
            frame: NSRect(x: 0, y: 0, width: initialWidth, height: 1),
            textContainer: textContainer
        )
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFindBar = false
        textView.usesFindPanel = false
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .cursor: NSCursor.pointingHand
        ]
        return textView
    }

    func apply(document: RichDocument, scale: CGFloat) {
        self.zoomScale = scale
        self.decorations = document.decorations
        self.blockRanges = document.blockRanges

        let edgeInset: CGFloat = (document.needsTopBoxInset || document.needsBottomBoxInset)
            ? ceil(9 * scale)
            : 2
        textContainerInset = NSSize(width: 0, height: edgeInset)

        let previousSelection = selectedRange()
        textStorage?.setAttributedString(document.attributedString)

        // Preserve selection only if the document length stayed valid (avoid jumps on theme flips)
        let newLength = textStorage?.length ?? 0
        if previousSelection.length > 0, NSMaxRange(previousSelection) <= newLength {
            setSelectedRange(previousSelection)
        }

        // Only force eager layout when already mounted on screen (in-place update);
        // on initial makeNSView, SwiftUI's sizeThatFits runs layout once at the true proposed width.
        if window != nil, let textContainer {
            layoutManager?.ensureLayout(for: textContainer)
        }
        cachedSizesByHalfPointWidth.removeAll(keepingCapacity: true)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func hasBlockTarget(_ targetID: String) -> Bool {
        blockRanges[targetID] != nil
    }

    func scrollBlockIntoView(targetID: String) {
        guard let range = blockRanges[targetID],
              let rect = glyphBoundingRect(for: range)
        else { return }
        let padded = rect.insetBy(dx: 0, dy: -48)
        scrollToVisible(padded)
    }

    func measuredSize(forWidth width: CGFloat) -> CGSize {
        let widthBucket = Int((width * 2).rounded())
        if let cached = cachedSizesByHalfPointWidth[widthBucket] {
            return cached
        }
        guard let textContainer, let layoutManager else {
            return CGSize(width: width, height: 1)
        }
        let inset = textContainerInset
        let containerWidth = max(1, width - inset.width * 2)
        if containerWidth > 100 {
            Self.lastKnownWidth = containerWidth
        }
        isMeasuring = true
        defer { isMeasuring = false }
        if abs(textContainer.containerSize.width - containerWidth) > 0.5 {
            textContainer.containerSize = NSSize(
                width: containerWidth,
                height: CGFloat.greatestFiniteMagnitude
            )
        }
        layoutManager.ensureLayout(for: textContainer)
        let usedRect = layoutManager.usedRect(for: textContainer)
        let size = CGSize(width: width, height: max(1, ceil(usedRect.height + inset.height * 2)))
        if cachedSizesByHalfPointWidth.count >= 16 {
            cachedSizesByHalfPointWidth.removeAll(keepingCapacity: true)
        }
        cachedSizesByHalfPointWidth[widthBucket] = size
        return size
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // Ignore zero/degenerate initial frames and re-entrant callbacks triggered while
        // `measuredSize(forWidth:)` updates `textContainer.containerSize`.
        guard !isMeasuring, newSize.width > 1, let textContainer else { return }
        let targetWidth = max(1, newSize.width - textContainerInset.width * 2)
        if abs(textContainer.containerSize.width - targetWidth) > 0.5 {
            textContainer.containerSize = NSSize(
                width: targetWidth,
                height: CGFloat.greatestFiniteMagnitude
            )
            layoutManager?.ensureLayout(for: textContainer)
            needsDisplay = true
        }
    }

    override func drawBackground(in rect: NSRect) {
        drawDecorations(in: rect)
        super.drawBackground(in: rect)
    }

    private func drawDecorations(in dirtyRect: NSRect) {
        guard !decorations.isEmpty else { return }

        // Decorations are pre-sorted in draw order by RichDocumentBuilder.build.
        for span in decorations {
            if case .inlineCode = span.kind {
                let pillRects = inlineCodeLineRects(for: span.range)
                let radius = min(4, max(2.5, 3.5 * zoomScale))
                NSColor.labelColor.withAlphaComponent(0.075).setFill()
                for pill in pillRects where pill.intersects(dirtyRect) {
                    NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius).fill()
                }
                continue
            }

            guard let contentRect = tightLineSpanRect(for: span.range) else { continue }
            let depthInset = CGFloat(span.nestingDepth) * ceil(10 * zoomScale)

            switch span.kind {
            case .activeFindBlock:
                let box = NSRect(
                    x: depthInset,
                    y: contentRect.minY - ceil(4 * zoomScale),
                    width: max(0, bounds.width - depthInset * 2),
                    height: contentRect.height + ceil(8 * zoomScale)
                )
                guard box.intersects(dirtyRect) else { continue }
                let path = NSBezierPath(
                    roundedRect: box,
                    xRadius: ceil(6 * zoomScale),
                    yRadius: ceil(6 * zoomScale)
                )
                NSColor.systemYellow.withAlphaComponent(0.11).setFill()
                path.fill()

            case .panel(let tintName):
                let padY = ceil(8 * zoomScale)
                let box = NSRect(
                    x: depthInset,
                    y: contentRect.minY - padY,
                    width: max(0, bounds.width - depthInset * 2),
                    height: contentRect.height + padY * 2
                )
                guard box.intersects(dirtyRect) else { continue }
                let radius = ceil(8 * zoomScale)
                let tint = panelTintColor(tintName)
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
                tint.withAlphaComponent(0.10).setFill()
                path.fill()
                tint.withAlphaComponent(0.28).setStroke()
                path.lineWidth = 1
                path.stroke()

            case .codeBlock:
                let padY = ceil(8 * zoomScale)
                let box = NSRect(
                    x: depthInset,
                    y: contentRect.minY - padY,
                    width: max(0, bounds.width - depthInset * 2),
                    height: contentRect.height + padY * 2
                )
                guard box.intersects(dirtyRect) else { continue }
                let radius = ceil(6 * zoomScale)
                let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
                NSColor.textBackgroundColor.setFill()
                path.fill()
                NSColor.separatorColor.withAlphaComponent(0.42).setStroke()
                path.lineWidth = 1
                path.stroke()

            case .blockquote:
                let barRect = NSRect(
                    x: depthInset + ceil(2 * zoomScale),
                    y: contentRect.minY + 1,
                    width: 3,
                    height: max(4, contentRect.height - 2)
                )
                guard barRect.intersects(dirtyRect) else { continue }
                let path = NSBezierPath(roundedRect: barRect, xRadius: 1.5, yRadius: 1.5)
                NSColor.secondaryLabelColor.withAlphaComponent(0.45).setFill()
                path.fill()

            case .inlineCode:
                break

            case .rule:
                let midY = floor(contentRect.midY) + 0.5
                let lineRect = NSRect(
                    x: depthInset,
                    y: midY,
                    width: max(0, bounds.width - depthInset * 2),
                    height: 1
                )
                guard lineRect.intersects(dirtyRect) else { continue }
                NSColor.separatorColor.withAlphaComponent(0.75).setFill()
                lineRect.fill()
            }
        }
    }

    private func inlineCodeLineRects(for charRange: NSRange) -> [NSRect] {
        guard let layoutManager, let textContainer, let textStorage else { return [] }
        guard charRange.location != NSNotFound,
              charRange.length > 0,
              NSMaxRange(charRange) <= textStorage.length
        else { return [] }

        let fullGlyphRange = layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard fullGlyphRange.length > 0 else { return [] }

        let nsString = textStorage.string as NSString
        let origin = textContainerOrigin
        let padX = min(2.5, max(1.5, 2.0 * zoomScale))
        let maxWidth = bounds.width
        var rects: [NSRect] = []

        layoutManager.enumerateLineFragments(forGlyphRange: fullGlyphRange) { _, usedRect, _, lineGlyphRange, _ in
            var segGlyph = NSIntersectionRange(fullGlyphRange, lineGlyphRange)
            guard segGlyph.length > 0 else { return }

            // Trim trailing spaces/newlines on this line so wrapped inline code
            // never stretches into empty space at the right margin.
            while segGlyph.length > 0 {
                let lastGlyphIdx = NSMaxRange(segGlyph) - 1
                let charIdx = layoutManager.characterIndexForGlyph(at: lastGlyphIdx)
                if charIdx < nsString.length {
                    let ch = nsString.character(at: charIdx)
                    if ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D {
                        segGlyph.length -= 1
                        continue
                    }
                }
                break
            }
            guard segGlyph.length > 0 else { return }

            let boundsRect = layoutManager.boundingRect(forGlyphRange: segGlyph, in: textContainer)
            let minX = max(boundsRect.minX, usedRect.minX)
            let maxX = min(boundsRect.maxX, usedRect.maxX)
            guard maxX > minX + 0.5 else { return }

            let pillMinX = max(0, origin.x + minX - padX)
            let pillMaxX = min(maxWidth, origin.x + maxX + padX)
            guard pillMaxX > pillMinX + 0.5 else { return }
            let pillRect = NSRect(
                x: pillMinX,
                y: origin.y + usedRect.minY + 0.5,
                width: pillMaxX - pillMinX,
                height: max(1, usedRect.height - 1)
            )
            rects.append(pillRect)
        }

        return rects
    }

    private func glyphBoundingRect(for charRange: NSRange) -> NSRect? {
        guard let layoutManager, let textContainer, let textStorage else { return nil }
        guard charRange.location != NSNotFound,
              charRange.length > 0,
              NSMaxRange(charRange) <= textStorage.length
        else { return nil }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return nil }
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    /// Computes the tight vertical span of all line fragments (excluding trailing paragraphSpacing)
    /// so rounded code-block and panel boxes have crisp, symmetric padding.
    private func tightLineSpanRect(for charRange: NSRange) -> NSRect? {
        guard let layoutManager, let textStorage else { return nil }
        guard charRange.location != NSNotFound,
              charRange.length > 0,
              NSMaxRange(charRange) <= textStorage.length
        else { return nil }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return nil }

        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude
        var found = false

        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
            minY = min(minY, usedRect.minY)
            maxY = max(maxY, usedRect.maxY)
            found = true
        }
        guard found else { return nil }
        let origin = textContainerOrigin
        return NSRect(
            x: origin.x,
            y: origin.y + minY,
            width: bounds.width,
            height: max(1, maxY - minY)
        )
    }

    private func panelTintColor(_ type: String) -> NSColor {
        switch type.lowercased() {
        case "warning": return .systemOrange
        case "error": return .systemRed
        case "success": return .systemGreen
        case "note": return .systemPurple
        default: return .systemBlue
        }
    }
}

// MARK: - NSAttributedString Builder

@MainActor
private enum RichDocumentBuilder {
    static func build(
        blocks: [RichBlock],
        highlightQuery: String,
        blockIDPrefix: String?,
        activeScrollTargetID: String?,
        scale: Double
    ) -> RichDocument {
        let s = CGFloat(scale)
        let output = NSMutableAttributedString()
        var decorations: [RichDocument.DecorationSpan] = []
        var blockRanges: [String: NSRange] = [:]

        func pt(_ base: CGFloat) -> CGFloat {
            (base * s).rounded()
        }

        let bodyFont = NSFont.systemFont(ofSize: 13 * s, weight: .regular)
        let calloutFont = NSFont.systemFont(ofSize: 12 * s, weight: .regular)
        let codeFont = NSFont.monospacedSystemFont(ofSize: 12 * s, weight: .regular)
        let codeLangFont = NSFont.systemFont(ofSize: 10 * s, weight: .semibold)
        let blockGap = pt(9)
        let boxPadY = pt(8)

        func headingFont(level: Int) -> NSFont {
            switch level {
            case 1: return NSFont.systemFont(ofSize: 17 * s, weight: .bold)
            case 2: return NSFont.systemFont(ofSize: 15 * s, weight: .bold)
            case 3: return NSFont.systemFont(ofSize: 13.5 * s, weight: .semibold)
            default: return NSFont.systemFont(ofSize: 12.5 * s, weight: .semibold)
            }
        }

        func appendNewlineIfNeeded() {
            guard output.length > 0 else { return }
            let lastIdx = output.length - 1
            let lastChar = (output.string as NSString).character(at: lastIdx)
            if lastChar != 0x0A { // '\n'
                var attrs: [NSAttributedString.Key: Any] = [.font: bodyFont]
                if let prevStyle = output.attribute(.paragraphStyle, at: lastIdx, effectiveRange: nil) {
                    attrs[.paragraphStyle] = prevStyle
                }
                if let prevFont = output.attribute(.font, at: lastIdx, effectiveRange: nil) {
                    attrs[.font] = prevFont
                }
                output.append(NSAttributedString(string: "\n", attributes: attrs))
            }
        }

        func appendBlocks(
            _ list: [RichBlock],
            nestingDepth: Int,
            baseIndent: CGFloat,
            tailInset: CGFloat,
            recordBlockIDs: Bool
        ) {
            for (index, block) in list.enumerated() {
                let isFirstInParent = (index == 0)
                let isLastInParent = (index == list.count - 1)
                let isTopLevelFirst = (nestingDepth == 0 && output.length == 0)
                let spacingAfter: CGFloat = isLastInParent ? 0 : blockGap

                if output.length > 0 {
                    appendNewlineIfNeeded()
                }
                let startOffset = output.length

                switch block {
                case .heading(_, let level, let markdown):
                    let font = headingFont(level: Int(level))
                    let style = NSMutableParagraphStyle()
                    style.lineSpacing = pt(2)
                    style.firstLineHeadIndent = baseIndent
                    style.headIndent = baseIndent
                    if tailInset > 0 { style.tailIndent = -tailInset }
                    style.paragraphSpacingBefore = isTopLevelFirst ? 0 : pt(6)
                    style.paragraphSpacing = isLastInParent ? 0 : pt(6)

                    let attr = inlineMarkdown(
                        markdown,
                        baseFont: font,
                        baseColor: .labelColor,
                        paragraphStyle: style
                    )
                    output.append(attr)

                case .paragraph(_, let markdown):
                    let style = NSMutableParagraphStyle()
                    style.lineSpacing = pt(2.5)
                    style.firstLineHeadIndent = baseIndent
                    style.headIndent = baseIndent
                    if tailInset > 0 { style.tailIndent = -tailInset }
                    style.paragraphSpacing = spacingAfter

                    let attr = inlineMarkdown(
                        markdown,
                        baseFont: bodyFont,
                        baseColor: .labelColor,
                        paragraphStyle: style
                    )
                    output.append(attr)

                case .bulletList(_, let items):
                    let markerIndent = baseIndent + pt(4)
                    let textIndent = markerIndent + pt(16)
                    for (itemIdx, item) in items.enumerated() {
                        if itemIdx > 0 {
                            appendNewlineIfNeeded()
                        }
                        let isLastItem = (itemIdx == items.count - 1)
                        let style = NSMutableParagraphStyle()
                        style.lineSpacing = pt(2.5)
                        style.firstLineHeadIndent = markerIndent
                        style.headIndent = textIndent
                        if tailInset > 0 { style.tailIndent = -tailInset }
                        style.tabStops = [NSTextTab(textAlignment: .left, location: textIndent)]
                        style.paragraphSpacing = isLastItem ? spacingAfter : pt(4)

                        let prefix = NSAttributedString(
                            string: "•\t",
                            attributes: [
                                .font: bodyFont,
                                .foregroundColor: NSColor.secondaryLabelColor,
                                .paragraphStyle: style
                            ]
                        )
                        output.append(prefix)
                        output.append(
                            inlineMarkdown(
                                item,
                                baseFont: bodyFont,
                                baseColor: .labelColor,
                                paragraphStyle: style
                            )
                        )
                    }

                case .orderedList(_, let items):
                    let markerIndent = baseIndent + pt(4)
                    let textIndent = markerIndent + pt(22)
                    let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13 * s, weight: .regular)
                    for (itemIdx, item) in items.enumerated() {
                        if itemIdx > 0 {
                            appendNewlineIfNeeded()
                        }
                        let isLastItem = (itemIdx == items.count - 1)
                        let style = NSMutableParagraphStyle()
                        style.lineSpacing = pt(2.5)
                        style.firstLineHeadIndent = markerIndent
                        style.headIndent = textIndent
                        if tailInset > 0 { style.tailIndent = -tailInset }
                        style.tabStops = [NSTextTab(textAlignment: .left, location: textIndent)]
                        style.paragraphSpacing = isLastItem ? spacingAfter : pt(4)

                        let prefix = NSAttributedString(
                            string: "\(itemIdx + 1).\t",
                            attributes: [
                                .font: numberFont,
                                .foregroundColor: NSColor.secondaryLabelColor,
                                .paragraphStyle: style
                            ]
                        )
                        output.append(prefix)
                        output.append(
                            inlineMarkdown(
                                item,
                                baseFont: bodyFont,
                                baseColor: .labelColor,
                                paragraphStyle: style
                            )
                        )
                    }

                case .codeBlock(_, let language, let code):
                    let codeInsetX = baseIndent + pt(10)
                    let codeTailX = tailInset + pt(10)
                    let topSpacing: CGFloat = isTopLevelFirst ? 0 : (boxPadY + pt(4))
                    let bottomSpacing: CGFloat = isLastInParent ? 0 : (boxPadY + blockGap)

                    let hasLanguage = (language?.isEmpty == false)
                    if let language, !language.isEmpty {
                        let langStyle = NSMutableParagraphStyle()
                        langStyle.firstLineHeadIndent = codeInsetX
                        langStyle.headIndent = codeInsetX
                        langStyle.tailIndent = -codeTailX
                        langStyle.paragraphSpacingBefore = topSpacing
                        langStyle.paragraphSpacing = pt(4)
                        output.append(
                            NSAttributedString(
                                string: language + "\n",
                                attributes: [
                                    .font: codeLangFont,
                                    .foregroundColor: NSColor.secondaryLabelColor,
                                    .paragraphStyle: langStyle
                                ]
                            )
                        )
                    }

                    let codeLines = code.components(separatedBy: "\n")
                    for (lineIdx, line) in codeLines.enumerated() {
                        let isLastLine = (lineIdx == codeLines.count - 1)
                        let style = NSMutableParagraphStyle()
                        style.lineSpacing = pt(2)
                        style.lineBreakMode = .byCharWrapping
                        style.firstLineHeadIndent = codeInsetX
                        style.headIndent = codeInsetX
                        style.tailIndent = -codeTailX
                        if !hasLanguage && lineIdx == 0 {
                            style.paragraphSpacingBefore = topSpacing
                        }
                        if isLastLine {
                            style.paragraphSpacing = bottomSpacing
                        }
                        let renderedLine: String
                        if isLastLine {
                            renderedLine = line.isEmpty ? " " : line
                        } else {
                            renderedLine = line + "\n"
                        }
                        output.append(
                            NSAttributedString(
                                string: renderedLine,
                                attributes: [
                                    .font: codeFont,
                                    .foregroundColor: NSColor.labelColor,
                                    .paragraphStyle: style
                                ]
                            )
                        )
                    }

                    let endOffset = output.length
                    if endOffset > startOffset {
                        decorations.append(
                            RichDocument.DecorationSpan(
                                range: NSRange(location: startOffset, length: endOffset - startOffset),
                                kind: .codeBlock,
                                nestingDepth: nestingDepth
                            )
                        )
                    }

                case .blockquote(_, let markdown):
                    let quoteIndent = baseIndent + pt(13)
                    let style = NSMutableParagraphStyle()
                    style.lineSpacing = pt(2.5)
                    style.firstLineHeadIndent = quoteIndent
                    style.headIndent = quoteIndent
                    if tailInset > 0 { style.tailIndent = -tailInset }
                    style.paragraphSpacingBefore = isTopLevelFirst ? 0 : pt(2)
                    style.paragraphSpacing = isLastInParent ? 0 : (blockGap + pt(2))

                    output.append(
                        inlineMarkdown(
                            markdown,
                            baseFont: bodyFont,
                            baseColor: .secondaryLabelColor,
                            paragraphStyle: style
                        )
                    )

                    let endOffset = output.length
                    if endOffset > startOffset {
                        decorations.append(
                            RichDocument.DecorationSpan(
                                range: NSRange(location: startOffset, length: endOffset - startOffset),
                                kind: .blockquote,
                                nestingDepth: nestingDepth
                            )
                        )
                    }

                case .panel(_, let panelType, let nested):
                    guard !nested.isEmpty else { continue }
                    let panelInsetX = baseIndent + pt(12)
                    let panelTailX = tailInset + pt(12)
                    appendBlocks(
                        nested.map(\.asRichBlock),
                        nestingDepth: nestingDepth + 1,
                        baseIndent: panelInsetX,
                        tailInset: panelTailX,
                        recordBlockIDs: false
                    )
                    let endOffset = output.length
                    if endOffset > startOffset {
                        // Add vertical breathing room around the panel box via first/last paragraph styles.
                        if !isTopLevelFirst {
                            adjustFirstParagraphSpacingBefore(
                                in: output,
                                range: NSRange(location: startOffset, length: endOffset - startOffset),
                                minimum: boxPadY + pt(4)
                            )
                        }
                        if !isLastInParent {
                            adjustLastParagraphSpacingAfter(
                                in: output,
                                range: NSRange(location: startOffset, length: endOffset - startOffset),
                                minimum: boxPadY + blockGap
                            )
                        }
                        decorations.append(
                            RichDocument.DecorationSpan(
                                range: NSRange(location: startOffset, length: endOffset - startOffset),
                                kind: .panel(tintName: panelType),
                                nestingDepth: nestingDepth
                            )
                        )
                    }

                case .rule:
                    let style = NSMutableParagraphStyle()
                    style.minimumLineHeight = pt(10)
                    style.maximumLineHeight = pt(10)
                    style.paragraphSpacingBefore = isFirstInParent && nestingDepth == 0 ? 0 : pt(4)
                    style.paragraphSpacing = isLastInParent ? 0 : pt(6)
                    output.append(
                        NSAttributedString(
                            string: "\u{200B}",
                            attributes: [
                                .font: NSFont.systemFont(ofSize: 4),
                                .foregroundColor: NSColor.clear,
                                .paragraphStyle: style
                            ]
                        )
                    )
                    let endOffset = output.length
                    if endOffset > startOffset {
                        decorations.append(
                            RichDocument.DecorationSpan(
                                range: NSRange(location: startOffset, length: endOffset - startOffset),
                                kind: .rule,
                                nestingDepth: nestingDepth
                            )
                        )
                    }

                case .table(_, let rows):
                    let maxCols = rows.map(\.count).max() ?? 0
                    guard maxCols > 0 else { continue }

                    let table = NSTextTable()
                    table.numberOfColumns = maxCols
                    table.collapsesBorders = true
                    table.hidesEmptyCells = false
                    table.setContentWidth(100, type: .percentageValueType)
                    if !isTopLevelFirst {
                        table.setWidth(pt(2), type: .absoluteValueType, for: .margin, edge: .minY)
                    }
                    if !isLastInParent {
                        table.setWidth(spacingAfter, type: .absoluteValueType, for: .margin, edge: .maxY)
                    }

                    let colPercent = 100.0 / CGFloat(maxCols)
                    let borderColor = NSColor.separatorColor.withAlphaComponent(0.55)
                    let headerBg = NSColor.quaternaryLabelColor.withAlphaComponent(0.22)
                    let headerFont = NSFont.systemFont(ofSize: 12 * s, weight: .semibold)

                    for (rowIdx, row) in rows.enumerated() {
                        for colIdx in 0..<maxCols {
                            let cellText = colIdx < row.count ? row[colIdx] : ""
                            let cellBlock = NSTextTableBlock(
                                table: table,
                                startingRow: rowIdx,
                                rowSpan: 1,
                                startingColumn: colIdx,
                                columnSpan: 1
                            )
                            cellBlock.setContentWidth(colPercent, type: .percentageValueType)
                            cellBlock.setWidth(pt(8), type: .absoluteValueType, for: .padding, edge: .minX)
                            cellBlock.setWidth(pt(8), type: .absoluteValueType, for: .padding, edge: .maxX)
                            cellBlock.setWidth(pt(5), type: .absoluteValueType, for: .padding, edge: .minY)
                            cellBlock.setWidth(pt(5), type: .absoluteValueType, for: .padding, edge: .maxY)
                            cellBlock.setWidth(0.5, type: .absoluteValueType, for: .border)
                            cellBlock.setBorderColor(borderColor)
                            if rowIdx == 0 {
                                cellBlock.backgroundColor = headerBg
                            }

                            let style = NSMutableParagraphStyle()
                            style.lineSpacing = pt(2)
                            style.textBlocks = [cellBlock]

                            let cellFont = (rowIdx == 0) ? headerFont : calloutFont
                            let cellAttr = inlineMarkdown(
                                cellText,
                                baseFont: cellFont,
                                baseColor: .labelColor,
                                paragraphStyle: style
                            )
                            output.append(cellAttr)
                            output.append(
                                NSAttributedString(
                                    string: "\n",
                                    attributes: [
                                        .font: cellFont,
                                        .paragraphStyle: style
                                    ]
                                )
                            )
                        }
                    }
                }

                let endOffset = output.length
                if recordBlockIDs, endOffset > startOffset {
                    let targetID = blockIDPrefix.map { "\($0)-\(block.id)" } ?? block.id
                    let blockRange = NSRange(location: startOffset, length: endOffset - startOffset)
                    blockRanges[targetID] = blockRange

                    if let activeScrollTargetID, activeScrollTargetID == targetID {
                        decorations.append(
                            RichDocument.DecorationSpan(
                                range: blockRange,
                                kind: .activeFindBlock,
                                nestingDepth: 0
                            )
                        )
                    }
                }
            }
        }

        appendBlocks(
            blocks,
            nestingDepth: 0,
            baseIndent: 0,
            tailInset: 0,
            recordBlockIDs: true
        )

        // Collect inline code spans for tight per-line rounded pills (never stretching to line margins).
        output.enumerateAttribute(
            inlineCodeAttributeKey,
            in: NSRange(location: 0, length: output.length),
            options: []
        ) { value, range, _ in
            if (value as? Bool) == true, range.length > 0 {
                decorations.append(
                    RichDocument.DecorationSpan(
                        range: range,
                        kind: .inlineCode,
                        nestingDepth: 99
                    )
                )
            }
        }
        output.removeAttribute(inlineCodeAttributeKey, range: NSRange(location: 0, length: output.length))

        // Apply Cmd+F yellow inline match highlights across the entire document.
        applyFindHighlights(to: output, query: highlightQuery)

        let needsTopBoxInset: Bool = {
            guard let first = blocks.first else { return false }
            switch first {
            case .codeBlock, .panel: return true
            default: return false
            }
        }()
        let needsBottomBoxInset: Bool = {
            guard let last = blocks.last else { return false }
            switch last {
            case .codeBlock, .panel: return true
            default: return false
            }
        }()

        let sortedDecorations = decorations.sorted { lhs, rhs in
            if lhs.nestingDepth != rhs.nestingDepth {
                return lhs.nestingDepth < rhs.nestingDepth
            }
            return drawOrder(lhs.kind) < drawOrder(rhs.kind)
        }

        return RichDocument(
            attributedString: output,
            decorations: sortedDecorations,
            blockRanges: blockRanges,
            needsTopBoxInset: needsTopBoxInset,
            needsBottomBoxInset: needsBottomBoxInset
        )
    }

    private static func drawOrder(_ kind: RichDocument.DecorationSpan.Kind) -> Int {
        switch kind {
        case .activeFindBlock: return 0
        case .panel: return 1
        case .codeBlock: return 2
        case .blockquote: return 3
        case .rule: return 4
        case .inlineCode: return 5
        }
    }

    private static let inlineCodeAttributeKey = NSAttributedString.Key("JiraffeInlineCode")

    private static func inlineMarkdown(
        _ source: String,
        baseFont: NSFont,
        baseColor: NSColor,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        let linkified = ADFParser.linkifyBareURLs(source)
        guard let parsed = try? AttributedString(
            markdown: linkified,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) else {
            return NSAttributedString(
                string: source,
                attributes: [
                    .font: baseFont,
                    .foregroundColor: baseColor,
                    .paragraphStyle: paragraphStyle
                ]
            )
        }

        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let chunk = String(parsed[run.range].characters)
            guard !chunk.isEmpty else { continue }

            var attrs: [NSAttributedString.Key: Any] = [
                .foregroundColor: baseColor,
                .paragraphStyle: paragraphStyle
            ]

            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                let weight: NSFont.Weight = intent.contains(.stronglyEmphasized) ? .semibold : .regular
                attrs[.font] = NSFont.monospacedSystemFont(
                    ofSize: max(9, baseFont.pointSize * 0.92),
                    weight: weight
                )
                attrs[inlineCodeAttributeKey] = true
            } else {
                var font = baseFont
                if intent.contains(.stronglyEmphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                }
                if intent.contains(.emphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
                attrs[.font] = font
            }

            if intent.contains(.strikethrough) {
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }

            if let url = run.link {
                attrs[.link] = url
                attrs[.foregroundColor] = NSColor.linkColor
            }

            result.append(NSAttributedString(string: chunk, attributes: attrs))
        }

        return result
    }

    private static func applyFindHighlights(to output: NSMutableAttributedString, query: String) {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return }

        let fullString = output.string
        guard !fullString.isEmpty else { return }

        var searchStart = fullString.startIndex
        while searchStart < fullString.endIndex,
              let matchRange = fullString.range(
                  of: needle,
                  options: [.caseInsensitive, .diacriticInsensitive],
                  range: searchStart..<fullString.endIndex
              )
        {
            let nsRange = NSRange(matchRange, in: fullString)
            output.addAttributes(
                [
                    .backgroundColor: NSColor.systemYellow.withAlphaComponent(0.45),
                    .foregroundColor: NSColor.labelColor
                ],
                range: nsRange
            )
            searchStart = matchRange.upperBound
        }
    }

    private static func adjustFirstParagraphSpacingBefore(
        in output: NSMutableAttributedString,
        range: NSRange,
        minimum: CGFloat
    ) {
        guard range.length > 0, NSMaxRange(range) <= output.length else { return }
        let paraRange = (output.string as NSString).paragraphRange(for: NSRange(location: range.location, length: 0))
        let clamped = NSIntersectionRange(paraRange, range)
        guard clamped.length > 0 else { return }

        let existing = (output.attribute(.paragraphStyle, at: clamped.location, effectiveRange: nil) as? NSParagraphStyle)
            ?? NSParagraphStyle.default
        let mutable = existing.mutableCopy() as! NSMutableParagraphStyle
        if mutable.paragraphSpacingBefore < minimum {
            mutable.paragraphSpacingBefore = minimum
            output.addAttribute(.paragraphStyle, value: mutable, range: clamped)
        }
    }

    private static func adjustLastParagraphSpacingAfter(
        in output: NSMutableAttributedString,
        range: NSRange,
        minimum: CGFloat
    ) {
        guard range.length > 0, NSMaxRange(range) <= output.length else { return }
        let lastIndex = NSMaxRange(range) - 1
        let paraRange = (output.string as NSString).paragraphRange(for: NSRange(location: lastIndex, length: 0))
        let clamped = NSIntersectionRange(paraRange, range)
        guard clamped.length > 0 else { return }

        let existing = (output.attribute(.paragraphStyle, at: clamped.location, effectiveRange: nil) as? NSParagraphStyle)
            ?? NSParagraphStyle.default
        let mutable = existing.mutableCopy() as! NSMutableParagraphStyle
        if mutable.paragraphSpacing < minimum {
            mutable.paragraphSpacing = minimum
            output.addAttribute(.paragraphStyle, value: mutable, range: clamped)
        }
    }
}
