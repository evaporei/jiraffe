import AppKit
import JiraffeCore
import SwiftUI

@MainActor
private final class IssueTypeIconLoader {
    static let shared = IssueTypeIconLoader()

    private var cache: [String: NSImage] = [:]
    private var missingSlugs: Set<String> = []

    private init() {}

    func image(for issueTypeName: String) -> NSImage? {
        let slug = Self.slug(for: issueTypeName)
        if let cached = cache[slug] {
            return cached
        }
        if missingSlugs.contains(slug) {
            return nil
        }

        if let url = Self.findIconURL(slug: slug), let img = NSImage(contentsOf: url) {
            cache[slug] = img
            return img
        }

        missingSlugs.insert(slug)
        return nil
    }

    private static func slug(for name: String) -> String {
        let lowered = name.lowercased()
        let replaced = lowered.replacingOccurrences(of: #"[^a-z0-9]+"#, with: "_", options: .regularExpression)
        return replaced.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }

    private static func findIconURL(slug: String) -> URL? {
        let extensions = ["svg", "png"]

        // 1. SwiftPM Bundle.module (works for `swift run`, Xcode, and bundled `.app` when `.bundle` is copied)
        for ext in extensions {
            if let url = Bundle.module.url(forResource: slug, withExtension: ext, subdirectory: "IssueTypeIcons") {
                return url
            }
        }

        // 2. Fallback to Bundle.main resource directory or local repo `Resources/IssueTypes`
        let fallbackDirs: [URL] = [
            Bundle.main.resourceURL?.appendingPathComponent("Jiraffe_Jiraffe.bundle/IssueTypeIcons"),
            Bundle.main.resourceURL?.appendingPathComponent("IssueTypeIcons"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/IssueTypes")
        ].compactMap { $0 }

        for dir in fallbackDirs {
            for ext in extensions {
                let candidate = dir.appendingPathComponent("\(slug).\(ext)")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    return candidate
                }
            }
        }

        return nil
    }
}

struct IssueTypeIconView: View {
    let issueTypeName: String
    var size: CGFloat = 14
    var showsHoverTooltip: Bool = false

    @Environment(ZoomController.self) private var zoomController
    @State private var isHovered = false

    private var metrics: ZoomMetrics {
        zoomController.metrics
    }

    var body: some View {
        iconGraphic
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .onHover { hovering in
                guard showsHoverTooltip else { return }
                isHovered = hovering
            }
            .overlay(alignment: .leading) {
                if showsHoverTooltip && isHovered {
                    Text(issueTypeName)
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
                        .offset(x: size + metrics.pt(8))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.1), value: isHovered)
            .accessibilityLabel("Issue type: \(issueTypeName)")
    }

    @ViewBuilder
    private var iconGraphic: some View {
        if let nsImage = IssueTypeIconLoader.shared.image(for: issueTypeName) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: SidebarTab.symbolName(forIssueType: issueTypeName))
                .font(.system(size: size * 0.85, weight: .semibold))
                .foregroundStyle(Self.fallbackColor(for: issueTypeName))
        }
    }

    static func fallbackColor(for issueTypeName: String) -> Color {
        let lower = issueTypeName.lowercased()
        if lower.contains("bug") || lower.contains("defect") {
            return .red
        } else if lower.contains("story") {
            return .green
        } else if lower.contains("spike") || lower.contains("research") {
            return .purple
        } else if lower.contains("epic") {
            return .indigo
        } else if lower.contains("task") {
            return .blue
        }
        return .secondary
    }
}
