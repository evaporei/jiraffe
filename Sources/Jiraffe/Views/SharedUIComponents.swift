import JiraffeCore
import SwiftUI

// MARK: - Shared TicketStatus UI Colors

extension TicketStatus {
    var accentColor: Color {
        if isBlocked {
            return .red
        }
        switch category {
        case .todo:
            return Color(nsColor: .secondaryLabelColor)
        case .inProgress:
            return .blue
        case .done:
            return .green
        }
    }

    func badgeBackground(opacity: Double = 0.14, todoOpacity: Double = 0.35) -> Color {
        if isBlocked {
            return Color.red.opacity(opacity)
        }
        switch category {
        case .todo:
            return Color(nsColor: .quaternaryLabelColor).opacity(todoOpacity)
        case .inProgress:
            return Color.blue.opacity(opacity)
        case .done:
            return Color.green.opacity(opacity)
        }
    }
}

// MARK: - Shared Floating Dark Hover Tooltip Pill

struct HoverTooltipPill<Content: View>: View {
    var cornerRadius: CGFloat = 5
    var horizontalPadding: CGFloat = 8
    var verticalPadding: CGFloat = 4
    @ViewBuilder let content: () -> Content

    @Environment(\.zoomMetrics) private var metrics

    var body: some View {
        content()
            .padding(.horizontal, metrics.pt(horizontalPadding))
            .padding(.vertical, metrics.pt(verticalPadding))
            .background(
                RoundedRectangle(cornerRadius: metrics.pt(cornerRadius), style: .continuous)
                    .fill(Color(red: 0.11, green: 0.13, blue: 0.17).opacity(0.95))
            )
            .overlay(
                RoundedRectangle(cornerRadius: metrics.pt(cornerRadius), style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.24), radius: 5, x: 0, y: 2)
            .fixedSize()
    }
}

// MARK: - Shared Form & Popover Primitives

struct FieldDropdownTrigger<Leading: View>: View {
    let text: String?
    let placeholder: String
    var showsChevron: Bool = true
    @ViewBuilder let leading: () -> Leading

    init(
        text: String?,
        placeholder: String,
        showsChevron: Bool = true,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.text = text
        self.placeholder = placeholder
        self.showsChevron = showsChevron
        self.leading = leading
    }

    var body: some View {
        HStack(spacing: 6) {
            leading()
            Text(text ?? placeholder)
                .font(.callout)
                .foregroundStyle(text == nil ? .tertiary : .primary)
                .lineLimit(1)
            Spacer()
            if showsChevron {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}

extension FieldDropdownTrigger where Leading == EmptyView {
    init(text: String?, placeholder: String, showsChevron: Bool = true) {
        self.init(text: text, placeholder: placeholder, showsChevron: showsChevron, leading: { EmptyView() })
    }
}

struct PlaceholderTextEditor: View {
    @Binding var text: String
    let placeholder: String
    var minHeight: CGFloat = 62
    var maxHeight: CGFloat = 110

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: minHeight, maxHeight: maxHeight)

            if text.isEmpty {
                Text(placeholder)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
        }
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
        )
    }
}

struct PopoverHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

struct EditorPopoverFooter: View {
    var clearTitle: String = "Clear"
    let showsClear: Bool
    let onClear: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack {
            if showsClear {
                Button(clearTitle, action: onClear)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            Spacer()
            Button("Save", action: onSave)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }
}
