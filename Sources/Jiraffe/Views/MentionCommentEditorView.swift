import AppKit
import JiraffeCore
import SwiftUI

/// Markdown comment editor with native macOS `@mention` autocomplete:
/// - Type `@` (and optional name prefix) to pop up matching people (instant ticket/board participants + live Jira search).
/// - Use `↑`/`↓` to navigate, `Tab` or `↩` (or click) to complete `@Display Name `, and `Esc` to dismiss.
/// - Tracks selected `displayName -> accountId` mappings so submitted comments emit real Jira Cloud ADF `mention` nodes.
struct MentionCommentEditorView: View {
    @Binding var text: String
    @Binding var selectedMentions: [String: String]
    let placeholder: String
    let minHeight: CGFloat
    let maxHeight: CGFloat
    var autoFocus: Bool = false
    let localCandidates: [Assignee]
    let searchUsers: (String) async throws -> [Assignee]
    var onEscape: (() -> Void)? = nil

    @Environment(\.zoomMetrics) private var metrics
    @State private var isFocused = false
    @State private var activeMention: ActiveMentionQuery?
    @State private var dismissedAtLocation: Int?
    @State private var highlightedIndex = 0
    @State private var remoteMatches: [Assignee] = []
    @State private var remoteSearchCache: [String: [Assignee]] = [:]
    @State private var isSearchingRemote = false
    @State private var editorProxy = MentionEditorProxy()

    private var visibleMentionQuery: ActiveMentionQuery? {
        guard let active = activeMention else { return nil }
        if dismissedAtLocation == active.range.location {
            return nil
        }
        return active
    }

    private var rankedSuggestions: [Assignee] {
        guard let active = visibleMentionQuery else { return [] }
        return MentionHelper.rankCandidates(
            local: localCandidates,
            remote: remoteMatches,
            query: active.query,
            limit: 8
        )
    }

    private var isMentionMenuVisible: Bool {
        visibleMentionQuery != nil && (!rankedSuggestions.isEmpty || isSearchingRemote)
    }

    var body: some View {
        let suggestions = rankedSuggestions
        let showMenu = isMentionMenuVisible
        let clampedSelection = suggestions.isEmpty ? 0 : min(max(0, highlightedIndex), suggestions.count - 1)

        VStack(alignment: .leading, spacing: metrics.pt(6)) {
            ZStack(alignment: .topLeading) {
                MentionAppKitTextEditor(
                    text: $text,
                    isFocused: $isFocused,
                    fontSize: metrics.pt(13),
                    autoFocus: autoFocus,
                    isMentionMenuOpen: showMenu && !suggestions.isEmpty,
                    proxy: editorProxy,
                    onCursorChange: { updatedText, cursorOffset in
                        handleCursorChange(text: updatedText, cursorOffset: cursorOffset)
                    },
                    onMoveSelection: { delta in
                        guard !suggestions.isEmpty else { return }
                        highlightedIndex = (clampedSelection + delta + suggestions.count) % suggestions.count
                    },
                    onAcceptMention: {
                        guard !suggestions.isEmpty else { return }
                        acceptMention(suggestions[clampedSelection])
                    },
                    onDismissMention: {
                        if let active = activeMention {
                            dismissedAtLocation = active.range.location
                        }
                    },
                    onEscape: onEscape
                )
                .frame(minHeight: minHeight, maxHeight: maxHeight)
                .padding(.horizontal, metrics.pt(4))
                .padding(.vertical, metrics.pt(5))

                if text.isEmpty {
                    Text(placeholder)
                        .font(metrics.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, metrics.pt(10))
                        .padding(.vertical, metrics.pt(7))
                        .allowsHitTesting(false)
                }
            }
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(7), style: .continuous)
                    .strokeBorder(
                        isFocused
                            ? Color.accentColor.opacity(0.85)
                            : Color(nsColor: .separatorColor).opacity(0.6),
                        lineWidth: isFocused ? 1.5 : 1
                    )
            )

            if showMenu {
                mentionSuggestionsPanel(
                    suggestions: suggestions,
                    selectedIndex: clampedSelection
                )
                .transition(.opacity)
            }
        }
        .task(id: visibleMentionQuery?.query) {
            guard let query = visibleMentionQuery?.query.trimmingCharacters(in: .whitespacesAndNewlines),
                  !query.isEmpty
            else {
                remoteMatches = []
                isSearchingRemote = false
                return
            }

            let cacheKey = query.lowercased()
            if let cached = remoteSearchCache[cacheKey] {
                remoteMatches = cached
                isSearchingRemote = false
                return
            }

            isSearchingRemote = true
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }

            let fetched = (try? await searchUsers(query)) ?? []
            guard !Task.isCancelled else { return }
            remoteSearchCache[cacheKey] = fetched
            remoteMatches = fetched
            isSearchingRemote = false
        }
    }

    @ViewBuilder
    private func mentionSuggestionsPanel(
        suggestions: [Assignee],
        selectedIndex: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if suggestions.isEmpty {
                HStack(spacing: metrics.pt(8)) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Searching people…")
                        .font(metrics.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, metrics.pt(10))
                .padding(.vertical, metrics.pt(8))
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(suggestions.enumerated()), id: \.offset) { index, user in
                                mentionSuggestionRow(
                                    user: user,
                                    index: index,
                                    isSelected: index == selectedIndex
                                )
                            }
                        }
                        .padding(metrics.pt(4))
                    }
                    .frame(maxHeight: metrics.pt(196))
                    .onChange(of: selectedIndex) { _, nextIndex in
                        scrollProxy.scrollTo("mention-opt-\(nextIndex)")
                    }
                }
            }

            Divider()

            HStack(spacing: metrics.pt(8)) {
                Text("↑↓ navigate · Tab or ↩ mention · Esc dismiss")
                    .font(metrics.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                if isSearchingRemote && !suggestions.isEmpty {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .padding(.horizontal, metrics.pt(9))
            .padding(.vertical, metrics.pt(5))
        }
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: metrics.pt(8), style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: metrics.pt(8), style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.75), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 8, x: 0, y: 3)
    }

    private func mentionSuggestionRow(
        user: Assignee,
        index: Int,
        isSelected: Bool
    ) -> some View {
        let nameWeight: Font.Weight = isSelected ? .semibold : .regular
        let rowBg: Color = isSelected ? Color.accentColor.opacity(0.18) : .clear

        return Button {
            acceptMention(user)
        } label: {
            HStack(spacing: metrics.pt(8)) {
                AvatarView(assignee: user, size: metrics.pt(20))
                Text(user.displayName)
                    .font(metrics.font(12, weight: nameWeight))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: metrics.pt(8))
                if isSelected {
                    Text("Tab ⇥")
                        .font(metrics.font(10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, metrics.pt(5))
                        .padding(.vertical, metrics.pt(1.5))
                        .background(
                            Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: metrics.pt(4), style: .continuous)
                        )
                }
            }
            .padding(.horizontal, metrics.pt(8))
            .padding(.vertical, metrics.pt(5))
            .background(
                rowBg,
                in: RoundedRectangle(cornerRadius: metrics.pt(6), style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id("mention-opt-\(index)")
        .onHover { hovering in
            if hovering {
                highlightedIndex = index
            }
        }
    }

    private func handleCursorChange(text updatedText: String, cursorOffset: Int) {
        let next = MentionHelper.activeMentionQuery(in: updatedText, cursorUTF16Offset: cursorOffset)
        if let next {
            if dismissedAtLocation != nil && dismissedAtLocation != next.range.location {
                dismissedAtLocation = nil
            }
            if activeMention?.query != next.query || activeMention?.range.location != next.range.location {
                highlightedIndex = 0
            }
        } else {
            dismissedAtLocation = nil
            highlightedIndex = 0
        }
        activeMention = next
    }

    private func acceptMention(_ user: Assignee) {
        guard let active = visibleMentionQuery else { return }
        if let accountId = user.accountId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !accountId.isEmpty
        {
            selectedMentions[user.displayName] = accountId
        }
        let applied = MentionHelper.applyingMention(user, replacing: active.range, in: text)
        activeMention = nil
        dismissedAtLocation = active.range.location
        highlightedIndex = 0
        remoteMatches = []
        text = applied.text
        editorProxy.apply(text: applied.text, cursorUTF16Offset: applied.newCursorUTF16Offset)
    }
}

// MARK: - Native AppKit NSTextView Bridge (Exact Caret + Tab/Arrow/Return Interception)

@MainActor
private final class MentionEditorProxy {
    weak var textView: NSTextView?
    var isApplyingProgrammaticEdit = false

    func apply(text: String, cursorUTF16Offset: Int) {
        guard let textView else { return }
        isApplyingProgrammaticEdit = true
        defer { isApplyingProgrammaticEdit = false }
        let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
        if textView.shouldChangeText(in: fullRange, replacementString: text) {
            textView.string = text
            textView.didChangeText()
        } else {
            textView.string = text
        }
        let clamped = min(max(0, cursorUTF16Offset), (text as NSString).length)
        textView.setSelectedRange(NSRange(location: clamped, length: 0))
        textView.scrollRangeToVisible(NSRange(location: clamped, length: 0))
        if textView.window?.firstResponder !== textView {
            textView.window?.makeFirstResponder(textView)
        }
    }
}

private final class MentionFillScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let textView = documentView as? NSTextView else { return }
        let visibleHeight = max(1, contentSize.height)
        if abs(textView.minSize.height - visibleHeight) > 0.5 {
            textView.minSize = NSSize(width: 0, height: visibleHeight)
        }
        if textView.frame.height < visibleHeight {
            textView.setFrameSize(NSSize(width: max(1, contentSize.width), height: visibleHeight))
        }
    }
}

private struct MentionAppKitTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let fontSize: CGFloat
    let autoFocus: Bool
    let isMentionMenuOpen: Bool
    let proxy: MentionEditorProxy
    let onCursorChange: (String, Int) -> Void
    let onMoveSelection: (Int) -> Void
    let onAcceptMention: () -> Void
    let onDismissMention: () -> Void
    let onEscape: (() -> Void)?

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MentionAppKitTextEditor
        var isApplyingFromSwiftUI = false
        var didAutoFocus = false

        init(_ parent: MentionAppKitTextEditor) {
            self.parent = parent
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.isFocused = true
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.isFocused = false
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingFromSwiftUI, !parent.proxy.isApplyingProgrammaticEdit,
                  let textView = notification.object as? NSTextView
            else { return }
            let newValue = textView.string
            if parent.text != newValue {
                parent.text = newValue
            }
            parent.onCursorChange(newValue, textView.selectedRange().location)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingFromSwiftUI, !parent.proxy.isApplyingProgrammaticEdit,
                  let textView = notification.object as? NSTextView
            else { return }
            parent.onCursorChange(textView.string, textView.selectedRange().location)
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if parent.isMentionMenuOpen {
                switch commandSelector {
                case #selector(NSResponder.insertTab(_:)),
                     #selector(NSResponder.insertNewline(_:)):
                    parent.onAcceptMention()
                    return true
                case #selector(NSResponder.moveDown(_:)):
                    parent.onMoveSelection(1)
                    return true
                case #selector(NSResponder.moveUp(_:)):
                    parent.onMoveSelection(-1)
                    return true
                case #selector(NSResponder.cancelOperation(_:)):
                    parent.onDismissMention()
                    return true
                default:
                    return false
                }
            }

            if commandSelector == #selector(NSResponder.cancelOperation(_:)),
               let onEscape = parent.onEscape
            {
                onEscape()
                return true
            }
            return false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = MentionFillScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let textContainer = NSTextContainer(
            size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 4
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 64), textContainer: textContainer)
        textView.delegate = context.coordinator
        textView.minSize = NSSize(width: 0, height: 64)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.font = NSFont.systemFont(ofSize: fontSize)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 2, height: 2)
        textView.string = text

        scrollView.documentView = textView
        proxy.textView = textView

        if autoFocus {
            context.coordinator.didAutoFocus = true
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                window.makeFirstResponder(textView)
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
            }
        }

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        proxy.textView = textView

        if let currentFont = textView.font, abs(currentFont.pointSize - fontSize) > 0.25 {
            textView.font = NSFont.systemFont(ofSize: fontSize)
        }

        if textView.string != text {
            context.coordinator.isApplyingFromSwiftUI = true
            let previousSelection = textView.selectedRange()
            textView.string = text
            let newLength = (text as NSString).length
            let clampedLoc = min(previousSelection.location, newLength)
            textView.setSelectedRange(NSRange(location: clampedLoc, length: 0))
            context.coordinator.isApplyingFromSwiftUI = false
        }

        if autoFocus && !context.coordinator.didAutoFocus {
            context.coordinator.didAutoFocus = true
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                window.makeFirstResponder(textView)
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
    }
}
