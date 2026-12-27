import JiraffeCore
import SwiftUI

/// Renders the exact Jira priority vector icons downloaded from your-domain.atlassian.net
/// (`Resources/Priorities/{critical,high,medium,low}.svg`) at native Retina sharpness,
/// with an instant hover pill showing the priority name.
struct PriorityIconView: View {
    let priorityName: String?
    var showsHoverTooltip: Bool = true

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    private var iconSize: CGFloat {
        metrics.pt(14)
    }

    private var displayLabel: String {
        guard let name = priorityName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return "No priority"
        }
        return name
    }

    var body: some View {
        iconGraphic
            .frame(width: iconSize, height: iconSize)
            .padding(metrics.pt(3))
            .contentShape(Rectangle())
            .onHover { hovering in
                guard showsHoverTooltip else { return }
                isHovered = hovering
            }
            .overlay(alignment: .trailing) {
                if showsHoverTooltip && isHovered {
                    Text(displayLabel)
                        .font(metrics.font(11, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, metrics.pt(8))
                        .padding(.vertical, metrics.pt(4))
                        .background(
                            RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
                                .fill(Color(red: 0.11, green: 0.13, blue: 0.17).opacity(0.95))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: metrics.pt(5), style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.22), radius: 5, x: 0, y: 2)
                        .fixedSize()
                        .offset(x: -(iconSize + metrics.pt(12)))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.1), value: isHovered)
            .accessibilityLabel("Priority: \(displayLabel)")
    }

    @ViewBuilder
    private var iconGraphic: some View {
        switch normalizedLevel {
        case .critical:
            JiraCriticalPriorityShape()
                .fill(Color(red: 0.945, green: 0.357, blue: 0.314), style: FillStyle(eoFill: true))
        case .high:
            JiraHighPriorityShape()
                .fill(Color(red: 0.945, green: 0.357, blue: 0.314), style: FillStyle(eoFill: true))
        case .medium:
            JiraMediumPriorityShape()
                .fill(Color(red: 0.275, green: 0.533, blue: 0.925), style: FillStyle(eoFill: true))
        case .low:
            JiraLowPriorityShape()
                .fill(Color(red: 0.314, green: 0.322, blue: 0.345), style: FillStyle(eoFill: true))
        case .none:
            Image(systemName: "minus")
                .font(metrics.font(10, weight: .medium))
                .foregroundStyle(.tertiary)
        }
    }

    private enum PriorityLevel {
        case critical, high, medium, low, none
    }

    private var normalizedLevel: PriorityLevel {
        guard let lower = priorityName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !lower.isEmpty
        else {
            return .none
        }
        if lower.contains("critical") || lower.contains("highest") || lower.contains("blocker") {
            return .critical
        } else if lower.contains("high") || lower.contains("major") {
            return .high
        } else if lower.contains("medium") || lower.contains("minor") {
            return .medium
        } else if lower.contains("low") || lower.contains("trivial") {
            return .low
        }
        return .none
    }
}

// MARK: - Exact 16×16 Jira SVG Vector Shapes

/// Exact vector geometry from `critical_new.svg` (16×16 viewBox).
private struct JiraCriticalPriorityShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 16.0
        let sy = rect.height / 16.0
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        path.move(to: p(2.39437, 14.8706))
        path.addCurve(to: p(3.16273, 14.8365), control1: p(2.63727, 15.0014), control2: p(2.93238, 14.9883))
        path.addLine(to: p(8, 11.6483))
        path.addLine(to: p(12.8373, 14.8365))
        path.addCurve(to: p(13.6056, 14.8706), control1: p(13.0676, 14.9883), control2: p(13.3627, 15.0014))
        path.addCurve(to: p(14, 14.2102), control1: p(13.8485, 14.7397), control2: p(14, 14.4861))
        path.addLine(to: p(14, 5.21023))
        path.addCurve(to: p(13.6627, 4.58402), control1: p(14, 4.95807), control2: p(13.8733, 4.72278))
        path.addLine(to: p(8.41273, 1.12379))
        path.addCurve(to: p(7.58727, 1.12379), control1: p(8.16233, 0.958747), control2: p(7.83767, 0.958747))
        path.addLine(to: p(2.33727, 4.58402))
        path.addCurve(to: p(2, 5.21023), control1: p(2.12672, 4.72278), control2: p(2, 4.95807))
        path.addLine(to: p(2, 14.2102))
        path.addCurve(to: p(2.39437, 14.8706), control1: p(2, 14.4861), control2: p(2.15147, 14.7397))
        path.closeSubpath()

        path.move(to: p(3.5, 12.8177))
        path.addLine(to: p(3.5, 5.61417))
        path.addLine(to: p(8, 2.64826))
        path.addLine(to: p(12.5, 5.61417))
        path.addLine(to: p(12.5, 12.8177))
        path.addLine(to: p(8.41273, 10.1238))
        path.addCurve(to: p(7.58727, 10.1238), control1: p(8.16233, 9.95875), control2: p(7.83767, 9.95875))
        path.addLine(to: p(3.5, 12.8177))
        path.closeSubpath()
        return path
    }
}

/// Exact vector geometry from `major_new.svg` (16×16 viewBox — triple red up-chevrons).
private struct JiraHighPriorityShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 16.0
        let sy = rect.height / 16.0
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        for yOffset in [CGFloat(0), CGFloat(-4.5), CGFloat(-9.0)] {
            path.move(to: p(7.5874, 10.1238 + yOffset))
            path.addLine(to: p(2.0874, 13.7488 + yOffset))
            path.addLine(to: p(2.91287, 15.0012 + yOffset))
            path.addLine(to: p(8.00014, 11.6483 + yOffset))
            path.addLine(to: p(13.0874, 15.0012 + yOffset))
            path.addLine(to: p(13.9129, 13.7488 + yOffset))
            path.addLine(to: p(8.41287, 10.1238 + yOffset))
            path.addCurve(
                to: p(7.5874, 10.1238 + yOffset),
                control1: p(8.16246, 9.95874 + yOffset),
                control2: p(7.83781, 9.95874 + yOffset)
            )
            path.closeSubpath()
        }
        return path
    }
}

/// Exact vector geometry from `minor_new.svg` (16×16 viewBox — triple blue down-chevrons).
private struct JiraMediumPriorityShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 16.0
        let sy = rect.height / 16.0
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        for yOffset in [CGFloat(0), CGFloat(4.5), CGFloat(9.0)] {
            path.move(to: p(7.5874, 5.87622 + yOffset))
            path.addLine(to: p(2.0874, 2.25122 + yOffset))
            path.addLine(to: p(2.91287, 0.998779 + yOffset))
            path.addLine(to: p(8.00014, 4.35175 + yOffset))
            path.addLine(to: p(13.0874, 0.998779 + yOffset))
            path.addLine(to: p(13.9129, 2.25122 + yOffset))
            path.addLine(to: p(8.41287, 5.87622 + yOffset))
            path.addCurve(
                to: p(7.5874, 5.87622 + yOffset),
                control1: p(8.16246, 6.04126 + yOffset),
                control2: p(7.83781, 6.04126 + yOffset)
            )
            path.closeSubpath()
        }
        return path
    }
}

/// Exact vector geometry from `trivial_new.svg` (16×16 viewBox — hollow ring).
private struct JiraLowPriorityShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: rect)
        let inset = rect.width * (1.5 / 16.0)
        path.addEllipse(in: rect.insetBy(dx: inset, dy: inset))
        return path
    }
}
