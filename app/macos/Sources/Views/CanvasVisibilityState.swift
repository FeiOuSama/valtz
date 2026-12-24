import Foundation

/// Generation nodes hidden from the canvas remain alive in project data.
/// Their IDs live in the per-project canvas view state and can be restored.
struct CanvasVisibilityState: Equatable {
    private(set) var hiddenIDs: Set<String>
    private(set) var removedNodeIDs: Set<String>

    init(savedIDs: [String] = [], removedNodeIDs: [String] = []) {
        hiddenIDs = Set(savedIDs)
        self.removedNodeIDs = Set(removedNodeIDs)
    }

    var serializedIDs: [String] { hiddenIDs.sorted() }
    var serializedRemovedNodeIDs: [String] { removedNodeIDs.sorted() }

    func isHidden(_ id: String) -> Bool { hiddenIDs.contains(id) }
    func isNodeRemoved(_ id: String) -> Bool { removedNodeIDs.contains(id) }

    /// Non-generation canvas items have no generation ID and stay visible.
    func isVisible(generationID: String?) -> Bool {
        guard let generationID else { return true }
        return !isHidden(generationID)
    }

    func visibleGenerationIDs(_ availableIDs: [String]) -> [String] {
        availableIDs.filter { !hiddenIDs.contains($0) }
    }

    mutating func hide(_ id: String) {
        hiddenIDs.insert(id)
    }

    mutating func restore(_ id: String) {
        hiddenIDs.remove(id)
    }

    mutating func removeNode(_ id: String) {
        removedNodeIDs.insert(id)
    }

    mutating func restoreRemovedNode(_ id: String) {
        removedNodeIDs.remove(id)
    }

    mutating func reconcile(availableIDs: Set<String>) {
        hiddenIDs.formIntersection(availableIDs)
    }
}
