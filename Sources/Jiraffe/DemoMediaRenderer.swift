import AppKit
import CoreGraphics
import Foundation
import ImageIO
import JiraffeCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum DemoMediaRenderer {
    private static let defaultWindowSize = NSSize(width: 1260, height: 800)
    private static let ticketWindowSize = NSSize(width: 1260, height: 1120)

    static func renderAll(to outputDirectory: URL) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .darkAqua)

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        // 1. Board screenshot (with JRF-404 highlighted)
        let boardCG = try captureFrame(
            size: defaultWindowSize,
            configure: { tabStore, viewModel in
                tabStore.select("board-4242")
                viewModel.selectTicket("10404")
            }
        )
        try writePNG(boardCG, to: outputDirectory.appendingPathComponent("board.png"))

        // 2. Ticket Detail screenshot (taller frame so Description, Linked Items, Comments, Details & PR are all visible!)
        let ticketFullCG = try captureFrame(
            size: ticketWindowSize,
            configure: { tabStore, _ in
                tabStore.select("ticket-JRF-404")
            }
        )
        try writePNG(ticketFullCG, to: outputDirectory.appendingPathComponent("ticket.png"))

        // 3. Spotlight Quick Open screenshot (⌘T over board with "JRF-" typed)
        let quickOpenCG = try captureFrame(
            size: defaultWindowSize,
            showQuickOpen: true,
            demoQuickOpenQuery: "JRF-",
            pumpSeconds: 1.1,
            configure: { tabStore, _ in
                tabStore.select("board-4242")
            }
        )
        try writePNG(quickOpenCG, to: outputDirectory.appendingPathComponent("quick-open.png"))

        // 4. Consistent 1260x800 keyframes for animated GIF
        let filteredBoardCG = try captureFrame(
            size: defaultWindowSize,
            configure: { tabStore, viewModel in
                tabStore.select("board-4242")
                viewModel.toggleAssigneeFilter(DemoData.grace.filterID)
            }
        )

        let quickOpenTypedCG = try captureFrame(
            size: defaultWindowSize,
            showQuickOpen: true,
            demoQuickOpenQuery: "JRF-404",
            pumpSeconds: 0.75,
            configure: { tabStore, _ in
                tabStore.select("board-4242")
            }
        )

        let ticketGifCG = try captureFrame(
            size: defaultWindowSize,
            configure: { tabStore, _ in
                tabStore.select("ticket-JRF-404")
            }
        )

        let ticketFindCG = try captureFrame(
            size: defaultWindowSize,
            demoFindQuery: "giraffe",
            configure: { tabStore, _ in
                tabStore.select("ticket-JRF-404")
            }
        )

        let gifFrames: [(CGImage, Double)] = [
            (boardCG, 1.8),
            (filteredBoardCG, 1.5),
            (quickOpenCG, 1.4),
            (quickOpenTypedCG, 1.2),
            (ticketGifCG, 2.2),
            (ticketFindCG, 2.2)
        ]

        try writeGIF(
            frames: gifFrames,
            maxWidth: 1000,
            to: outputDirectory.appendingPathComponent("demo.gif")
        )

        print("Rendered demo media to \(outputDirectory.path)")
    }

    private static func captureFrame(
        size: NSSize,
        showQuickOpen: Bool = false,
        demoQuickOpenQuery: String = "",
        demoFindQuery: String? = nil,
        pumpSeconds: Double = 0.45,
        configure: (TabWorkspaceStore, BacklogViewModel) -> Void
    ) throws -> CGImage {
        let stores = DemoData.makeDemoStores()
        let zoomController = ZoomController(defaultsSuiteName: "com.jiraffe.demo-render.\(UUID().uuidString)")
        configure(stores.tabStore, stores.viewModel)

        let rootView = DemoCaptureWrapper(
            tabStore: stores.tabStore,
            viewModel: stores.viewModel,
            detailStore: stores.detailStore,
            inspectorLayoutStore: stores.inspectorLayoutStore,
            zoomController: zoomController,
            initialShowQuickOpen: showQuickOpen,
            demoQuickOpenQuery: demoQuickOpenQuery,
            demoFindQuery: demoFindQuery
        )
        .preferredColorScheme(.dark)
        .environment(\.locale, Locale(identifier: "en_US"))

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = false
        window.title = "Jiraffe"

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hostingView
        window.setContentSize(size)
        window.orderBack(nil)

        // Pump the run loop so SwiftUI completes layout, List population, and async view updates.
        let steps = max(10, Int((pumpSeconds / 0.04).rounded()))
        for _ in 0..<steps {
            window.displayIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.04))
        }

        let targetView = window.contentView ?? hostingView
        let bounds = targetView.bounds
        let scale: CGFloat = 2.0
        let pixelWidth = Int(bounds.width * scale)
        let pixelHeight = Int(bounds.height * scale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "DemoMediaRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        rep.size = bounds.size

        targetView.cacheDisplay(in: bounds, to: rep)
        window.orderOut(nil)

        guard let cgImage = rep.cgImage else {
            throw NSError(domain: "DemoMediaRenderer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to extract CGImage"])
        }
        return cgImage
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "DemoMediaRenderer", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination"])
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "DemoMediaRenderer", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to write PNG"])
        }
    }

    private static func writeGIF(
        frames: [(CGImage, Double)],
        maxWidth: Int,
        to url: URL
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.gif.identifier as CFString,
            frames.count,
            nil
        ) else {
            throw NSError(domain: "DemoMediaRenderer", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to create GIF destination"])
        }

        let gifProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(dest, gifProps as CFDictionary)

        for (rawImage, delaySeconds) in frames {
            let resized = downscale(rawImage, maxWidth: maxWidth) ?? rawImage
            let frameProps: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delaySeconds,
                    kCGImagePropertyGIFUnclampedDelayTime: delaySeconds
                ]
            ]
            CGImageDestinationAddImage(dest, resized, frameProps as CFDictionary)
        }

        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "DemoMediaRenderer", code: 6, userInfo: [NSLocalizedDescriptionKey: "Failed to write GIF"])
        }
    }

    private static func downscale(_ image: CGImage, maxWidth: Int) -> CGImage? {
        guard image.width > maxWidth else { return image }
        let ratio = Double(maxWidth) / Double(image.width)
        let targetWidth = maxWidth
        let targetHeight = max(1, Int((Double(image.height) * ratio).rounded()))

        guard let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: targetWidth,
                  height: targetHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return ctx.makeImage()
    }
}

private struct DemoCaptureWrapper: View {
    let tabStore: TabWorkspaceStore
    let viewModel: BacklogViewModel
    let detailStore: TicketDetailStore
    let inspectorLayoutStore: InspectorLayoutStore
    let zoomController: ZoomController
    @State var showSettingsSheet = false
    @State var showQuickOpen: Bool
    let demoQuickOpenQuery: String
    let demoFindQuery: String?

    init(
        tabStore: TabWorkspaceStore,
        viewModel: BacklogViewModel,
        detailStore: TicketDetailStore,
        inspectorLayoutStore: InspectorLayoutStore,
        zoomController: ZoomController,
        initialShowQuickOpen: Bool,
        demoQuickOpenQuery: String,
        demoFindQuery: String?
    ) {
        self.tabStore = tabStore
        self.viewModel = viewModel
        self.detailStore = detailStore
        self.inspectorLayoutStore = inspectorLayoutStore
        self.zoomController = zoomController
        self._showQuickOpen = State(initialValue: initialShowQuickOpen)
        self.demoQuickOpenQuery = demoQuickOpenQuery
        self.demoFindQuery = demoFindQuery
    }

    var body: some View {
        WorkspaceView(
            tabStore: tabStore,
            viewModel: viewModel,
            ticketDetailStore: detailStore,
            showSettingsSheet: $showSettingsSheet,
            showQuickOpen: $showQuickOpen,
            toastMessage: nil,
            boardSearchTrigger: UUID(),
            ticketFindTrigger: UUID(),
            ticketFindNextTrigger: UUID(),
            ticketFindPreviousTrigger: UUID(),
            demoQuickOpenQuery: demoQuickOpenQuery,
            demoFindQuery: demoFindQuery
        )
        .environment(zoomController)
        .environment(inspectorLayoutStore)
    }
}
