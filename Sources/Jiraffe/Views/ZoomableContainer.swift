import JiraffeCore
import SwiftUI

struct ZoomMetrics {
    let scale: CGFloat

    init(scale: Double) {
        self.scale = CGFloat(scale)
    }

    /// Scales a layout dimension and snaps to whole points for sharp Retina alignment.
    func pt(_ base: CGFloat) -> CGFloat {
        (base * scale).rounded()
    }

    func font(
        _ baseSize: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> Font {
        .system(size: baseSize * scale, weight: weight, design: design)
    }

    var title2: Font { font(20, weight: .semibold) }
    var title3: Font { font(16, weight: .semibold) }
    var headline: Font { font(13.5, weight: .semibold) }
    var subheadline: Font { font(12, weight: .regular) }
    var body: Font { font(13, weight: .regular) }
    var callout: Font { font(12, weight: .regular) }
    var caption: Font { font(11, weight: .regular) }
    var caption2: Font { font(10, weight: .regular) }

    func mono(_ baseSize: CGFloat, weight: Font.Weight = .regular) -> Font {
        font(baseSize, weight: weight, design: .monospaced)
    }

    // Shared backlog table column widths
    var statusColumnWidth: CGFloat { pt(152) }
    var priorityColumnWidth: CGFloat { pt(48) }
    var pointsColumnWidth: CGFloat { pt(48) }
    var assigneeColumnWidth: CGFloat { pt(178) }
    var inspectorColumnWidth: CGFloat { pt(264) }
}

extension ZoomController {
    var metrics: ZoomMetrics {
        ZoomMetrics(scale: scale)
    }
}

struct ZoomToolbarBadge: View {
    @Environment(ZoomController.self) private var zoomController

    var body: some View {
        if !zoomController.isDefault {
            Button {
                zoomController.reset()
            } label: {
                Text(zoomController.percentageText)
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Reset zoom to 100% (⌘0)")
        }
    }
}
