import Foundation
import Observation

public enum InspectorBuiltinFieldID {
    public static let priority = "priority"
    public static let labels = "labels"
    public static let assignee = "assignee"
    public static let reporter = "reporter"
    public static let storyPoints = "storyPoints"
    public static let dueDate = "duedate"
    public static let fixVersions = "fixVersions"
    public static let timeTracking = "timetracking"
    /// Logical placeholder resolved dynamically to whichever custom field has schema `gh-sprint`.
    public static let sprintPlaceholder = "__jira_sprint__"
}

@MainActor
@Observable
public final class InspectorLayoutStore {
    public static let defaultPinnedFieldIDs: [String] = [
        InspectorBuiltinFieldID.priority,
        InspectorBuiltinFieldID.labels,
        InspectorBuiltinFieldID.assignee,
        InspectorBuiltinFieldID.reporter,
        InspectorBuiltinFieldID.sprintPlaceholder,
        InspectorBuiltinFieldID.dueDate,
        InspectorBuiltinFieldID.fixVersions,
        InspectorBuiltinFieldID.storyPoints,
        InspectorBuiltinFieldID.timeTracking
    ]

    public private(set) var pinnedFieldIDs: [String]
    public private(set) var hasCustomizedLayout: Bool

    private let engine: JiraffeEngine

    public init(engine: JiraffeEngine = JiraffeEngineProvider.shared) {
        self.engine = engine
        if let saved = engine.loadInspectorLayoutSync() {
            self.pinnedFieldIDs = saved.pinnedFieldIds
            self.hasCustomizedLayout = true
        } else {
            self.pinnedFieldIDs = Self.defaultPinnedFieldIDs
            self.hasCustomizedLayout = false
        }
    }

    public func isPinned(_ fieldID: String, isSprintField: Bool = false) -> Bool {
        if pinnedFieldIDs.contains(fieldID) {
            return true
        }
        if isSprintField && pinnedFieldIDs.contains(InspectorBuiltinFieldID.sprintPlaceholder) {
            return true
        }
        return false
    }

    public func partition(_ fields: [InspectorFieldDescriptor]) -> PartitionedInspectorFields {
        let byID = Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0) })
        let sprintField = fields.first(where: { $0.isSprintField })

        var pinned: [InspectorFieldDescriptor] = []
        var pinnedSet = Set<String>()

        for entryID in pinnedFieldIDs {
            if entryID == InspectorBuiltinFieldID.sprintPlaceholder {
                if let sprintField, pinnedSet.insert(sprintField.id).inserted {
                    pinned.append(sprintField)
                }
            } else if let field = byID[entryID], pinnedSet.insert(field.id).inserted {
                pinned.append(field)
            }
        }

        let remaining = fields
            .filter { !pinnedSet.contains($0.id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let otherPopulated = remaining.filter { $0.hasValue }
        let moreEmpty = remaining.filter { !$0.hasValue }

        return PartitionedInspectorFields(
            pinned: pinned,
            otherPopulated: otherPopulated,
            moreEmpty: moreEmpty
        )
    }

    public func pin(_ fieldID: String, availableFields: [InspectorFieldDescriptor] = []) {
        materializeSprintPlaceholderIfNeeded(using: availableFields)
        guard !pinnedFieldIDs.contains(fieldID) else { return }
        pinnedFieldIDs.append(fieldID)
        hasCustomizedLayout = true
        persist()
    }

    public func unpin(_ fieldID: String, availableFields: [InspectorFieldDescriptor] = []) {
        materializeSprintPlaceholderIfNeeded(using: availableFields)
        guard let index = pinnedFieldIDs.firstIndex(of: fieldID) else { return }
        pinnedFieldIDs.remove(at: index)
        hasCustomizedLayout = true
        persist()
    }

    public func move(
        fromID sourceID: String,
        toID targetID: String,
        availableFields: [InspectorFieldDescriptor] = []
    ) {
        guard sourceID != targetID else { return }
        materializeSprintPlaceholderIfNeeded(using: availableFields)
        guard let fromIndex = pinnedFieldIDs.firstIndex(of: sourceID),
              let toIndex = pinnedFieldIDs.firstIndex(of: targetID)
        else {
            return
        }
        let item = pinnedFieldIDs.remove(at: fromIndex)
        pinnedFieldIDs.insert(item, at: min(toIndex, pinnedFieldIDs.count))
        hasCustomizedLayout = true
        persist()
    }

    public func moveUp(_ fieldID: String, visiblePinnedIDs: [String], availableFields: [InspectorFieldDescriptor] = []) {
        guard let visIndex = visiblePinnedIDs.firstIndex(of: fieldID), visIndex > 0 else { return }
        let prevID = visiblePinnedIDs[visIndex - 1]
        move(fromID: fieldID, toID: prevID, availableFields: availableFields)
    }

    public func moveDown(_ fieldID: String, visiblePinnedIDs: [String], availableFields: [InspectorFieldDescriptor] = []) {
        guard let visIndex = visiblePinnedIDs.firstIndex(of: fieldID),
              visIndex < visiblePinnedIDs.count - 1
        else {
            return
        }
        let nextID = visiblePinnedIDs[visIndex + 1]
        move(fromID: fieldID, toID: nextID, availableFields: availableFields)
    }

    public func moveToTop(_ fieldID: String, availableFields: [InspectorFieldDescriptor] = []) {
        materializeSprintPlaceholderIfNeeded(using: availableFields)
        guard let fromIndex = pinnedFieldIDs.firstIndex(of: fieldID), fromIndex > 0 else { return }
        let item = pinnedFieldIDs.remove(at: fromIndex)
        pinnedFieldIDs.insert(item, at: 0)
        hasCustomizedLayout = true
        persist()
    }

    public func resetToDefaults() {
        pinnedFieldIDs = Self.defaultPinnedFieldIDs
        hasCustomizedLayout = false
        engine.clearInspectorLayoutSync()
    }

    private func materializeSprintPlaceholderIfNeeded(using fields: [InspectorFieldDescriptor]) {
        guard let placeholderIdx = pinnedFieldIDs.firstIndex(of: InspectorBuiltinFieldID.sprintPlaceholder),
              let sprintField = fields.first(where: { $0.isSprintField })
        else {
            return
        }
        if pinnedFieldIDs.contains(sprintField.id) {
            pinnedFieldIDs.remove(at: placeholderIdx)
        } else {
            pinnedFieldIDs[placeholderIdx] = sprintField.id
        }
    }

    private func persist() {
        engine.saveInspectorLayoutSync(
            layout: PersistedInspectorLayout(pinnedFieldIds: pinnedFieldIDs)
        )
    }
}
