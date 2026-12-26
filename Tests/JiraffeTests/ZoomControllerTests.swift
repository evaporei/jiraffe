import Foundation
@testable import JiraffeCore
import Testing

@Suite("ZoomController")
struct ZoomControllerTests {
    @Test("Zooms in, zooms out, clamps within bounds, and resets cleanly")
    @MainActor
    func zoomStepClampAndReset() {
        let suite = "jiraffe.zoom.test.\(UUID().uuidString)"
        let controller = ZoomController(defaultsSuiteName: suite)

        #expect(controller.scale == 1.0)
        #expect(controller.percentageText == "100%")
        #expect(controller.isDefault)

        controller.zoomIn()
        #expect(controller.scale == 1.1)
        #expect(controller.percentageText == "110%")
        #expect(!controller.isDefault)

        controller.zoomOut()
        controller.zoomOut()
        #expect(controller.scale == 0.9)
        #expect(controller.percentageText == "90%")

        // Clamp upper bound
        for _ in 0..<25 { controller.zoomIn() }
        #expect(controller.scale == ZoomController.maxScale)
        #expect(!controller.canZoomIn)

        // Clamp lower bound
        for _ in 0..<25 { controller.zoomOut() }
        #expect(controller.scale == ZoomController.minScale)
        #expect(!controller.canZoomOut)

        // Reset
        controller.reset()
        #expect(controller.scale == 1.0)
        #expect(controller.isDefault)
    }

    @Test("Persists zoom scale across instances")
    @MainActor
    func persistsZoomScale() {
        let suite = "jiraffe.zoom.persist.\(UUID().uuidString)"
        let first = ZoomController(defaultsSuiteName: suite)
        first.zoomIn()
        first.zoomIn()
        #expect(first.percentage == 120)

        let second = ZoomController(defaultsSuiteName: suite)
        #expect(second.percentage == 120)
    }
}
