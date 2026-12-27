import Foundation
@testable import JiraffeCore
import Testing

@Suite("InspectorLayoutStore")
struct InspectorLayoutStoreTests {
    private var sampleFields: [InspectorFieldDescriptor] {
        [
            InspectorFieldDescriptor(id: "priority", name: "Priority", hasValue: true),
            InspectorFieldDescriptor(id: "labels", name: "Labels", hasValue: true),
            InspectorFieldDescriptor(id: "assignee", name: "Assignee", hasValue: true),
            InspectorFieldDescriptor(id: "reporter", name: "Reporter", hasValue: true),
            InspectorFieldDescriptor(id: "storyPoints", name: "Story Points", hasValue: true),
            InspectorFieldDescriptor(id: "duedate", name: "Due date", hasValue: false),
            InspectorFieldDescriptor(id: "customfield_10693", name: "Sprint", hasValue: true, isSprintField: true),
            InspectorFieldDescriptor(id: "customfield_14390", name: "Technical Team", hasValue: true),
            InspectorFieldDescriptor(id: "customfield_17405", name: "QA Assignee", hasValue: false)
        ]
    }

    @Test("Partitions default pinned fields including dynamically matched Sprint, populated others, and empty more fields")
    @MainActor
    func defaultPartitioning() {
        let store = InspectorLayoutStore(persistenceStore: .disabled)
        let result = store.partition(sampleFields)

        // Default pinned includes Priority, Labels, Assignee, Reporter, Sprint, Due date (even though empty!), Story Points
        #expect(result.pinned.map(\.name) == [
            "Priority", "Labels", "Assignee", "Reporter", "Sprint", "Due date", "Story Points"
        ])
        #expect(result.otherPopulated.map(\.name) == ["Technical Team"])
        #expect(result.moreEmpty.map(\.name) == ["QA Assignee"])
    }

    @Test("Pins, unpins, reorders, resets, and persists custom layout across launches")
    @MainActor
    func pinReorderAndPersist() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let persistence = PersistenceStore(baseDirectoryURL: tempDir)

        let store1 = InspectorLayoutStore(persistenceStore: persistence)
        let fields = sampleFields

        // Pin empty QA Assignee and Technical Team, then move Technical Team to top and unpin Labels
        store1.pin("customfield_17405", availableFields: fields)
        store1.pin("customfield_14390", availableFields: fields)
        store1.moveToTop("customfield_14390", availableFields: fields)
        store1.unpin("labels", availableFields: fields)

        // Simulate relaunch
        let store2 = InspectorLayoutStore(persistenceStore: persistence)
        #expect(store2.hasCustomizedLayout)
        let partitioned = store2.partition(fields)
        #expect(partitioned.pinned.first?.name == "Technical Team")
        #expect(partitioned.pinned.contains(where: { $0.name == "QA Assignee" }))
        #expect(partitioned.moreEmpty.isEmpty)
        #expect(partitioned.otherPopulated.map(\.name) == ["Labels"])

        // Drag-and-drop move QA Assignee before Priority
        store2.move(fromID: "customfield_17405", toID: "priority", availableFields: fields)
        let reordered = store2.partition(fields).pinned.map(\.name)
        let qaIdx = reordered.firstIndex(of: "QA Assignee")!
        let prioIdx = reordered.firstIndex(of: "Priority")!
        #expect(qaIdx < prioIdx)

        // Reset restores defaults and removes persisted file
        store2.resetToDefaults()
        let store3 = InspectorLayoutStore(persistenceStore: persistence)
        #expect(!store3.hasCustomizedLayout)
        #expect(store3.partition(fields).pinned.first?.name == "Priority")
    }
}
