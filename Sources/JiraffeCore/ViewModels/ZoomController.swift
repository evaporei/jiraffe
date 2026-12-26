import Foundation
import Observation

@MainActor
@Observable
public final class ZoomController {
    public static let minScale: Double = 0.7
    public static let maxScale: Double = 2.0
    public static let defaultScale: Double = 1.0
    public static let step: Double = 0.1
    private static let defaultsKey = "jiraffe.ui.zoomScale"

    public private(set) var scale: Double
    private let defaultsSuiteName: String?

    public init(defaultsSuiteName: String? = nil) {
        self.defaultsSuiteName = defaultsSuiteName
        let defaults = Self.resolveDefaults(suiteName: defaultsSuiteName)
        let stored = defaults.double(forKey: Self.defaultsKey)
        if stored >= Self.minScale && stored <= Self.maxScale {
            self.scale = Self.normalize(stored)
        } else {
            self.scale = Self.defaultScale
        }
    }

    public var percentage: Int {
        Int((scale * 100).rounded())
    }

    public var percentageText: String {
        "\(percentage)%"
    }

    public var isDefault: Bool {
        abs(scale - Self.defaultScale) < 0.001
    }

    public var canZoomIn: Bool {
        scale < Self.maxScale - 0.001
    }

    public var canZoomOut: Bool {
        scale > Self.minScale + 0.001
    }

    public func zoomIn() {
        setScale(scale + Self.step)
    }

    public func zoomOut() {
        setScale(scale - Self.step)
    }

    public func reset() {
        setScale(Self.defaultScale)
    }

    public func setScale(_ newScale: Double) {
        let clamped = min(Self.maxScale, max(Self.minScale, newScale))
        let normalized = Self.normalize(clamped)
        guard normalized != scale else { return }
        scale = normalized
        Self.resolveDefaults(suiteName: defaultsSuiteName).set(normalized, forKey: Self.defaultsKey)
    }

    private static func normalize(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    private static func resolveDefaults(suiteName: String?) -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }
}
