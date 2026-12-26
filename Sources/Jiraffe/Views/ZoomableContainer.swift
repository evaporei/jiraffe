import JiraffeCore
import SwiftUI

struct ZoomableContainer<Content: View>: View {
    let scale: Double
    @ViewBuilder let content: () -> Content

    var body: some View {
        if abs(scale - 1.0) < 0.001 {
            content()
        } else {
            GeometryReader { proxy in
                content()
                    .frame(
                        width: max(1, proxy.size.width / scale),
                        height: max(1, proxy.size.height / scale),
                        alignment: .topLeading
                    )
                    .scaleEffect(scale, anchor: .topLeading)
            }
        }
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
