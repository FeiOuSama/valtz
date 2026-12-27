import CoreGraphics
import Foundation

/// The kinds of card the infinite canvas can hold. Groups exist only in
/// view state; assets, prompts and generations mirror authoritative data.
enum CanvasNodeKind: String, Codable {
    case asset
    case prompt
    case generation
    case group
}

struct CanvasNode: Identifiable, Hashable {
    let id: String
    var kind: CanvasNodeKind
    var assetId: String?
    var generateNodeId: String?
    var title: String
    var position: CGPoint
    var size: CGSize

    static func asset(_ assetId: String, at position: CGPoint) -> CanvasNode {
        CanvasNode(id: "asset:\(assetId)", kind: .asset, assetId: assetId,
                   generateNodeId: nil, title: "", position: position,
                   size: CGSize(width: 240, height: 150))
    }

    static func prompt(_ assetId: String, at position: CGPoint) -> CanvasNode {
        CanvasNode(id: "prompt:\(assetId)", kind: .prompt, assetId: assetId,
                   generateNodeId: nil, title: "", position: position,
                   size: CGSize(width: 260, height: 160))
    }

    static func generation(_ generateNodeId: String, at position: CGPoint)
        -> CanvasNode {
        CanvasNode(id: "gen:\(generateNodeId)", kind: .generation,
                   assetId: nil, generateNodeId: generateNodeId, title: "",
                   position: position,
                   size: CGSize(width: 280, height: 180))
    }

    static func group(at position: CGPoint) -> CanvasNode {
        CanvasNode(id: "group:\(UUID().uuidString)", kind: .group,
                   assetId: nil, generateNodeId: nil, title: String(localized: "Group"),
                   position: position,
                   size: CGSize(width: 300, height: 180))
    }
}

/// One reversible canvas edit: applying `before` undoes it, `after`
/// redoes it.
struct CanvasUndoRecord<State: Equatable>: Equatable {
    let before: State
    let after: State
}

/// Bounded undo/redo history for board snapshots. Recording an edit
/// clears the redo branch, as in any command history.
struct CanvasUndoStack<State: Equatable> {
    private(set) var undoRecords: [CanvasUndoRecord<State>] = []
    private(set) var redoRecords: [CanvasUndoRecord<State>] = []
    let limit: Int

    init(limit: Int = 50) { self.limit = limit }

    mutating func record(before: State, after: State) {
        guard before != after else { return }
        undoRecords.append(CanvasUndoRecord(before: before, after: after))
        if undoRecords.count > limit {
            undoRecords.removeFirst(undoRecords.count - limit)
        }
        redoRecords.removeAll()
    }

    mutating func undoStep() -> CanvasUndoRecord<State>? {
        guard let record = undoRecords.popLast() else { return nil }
        redoRecords.append(record)
        return record
    }

    mutating func redoStep() -> CanvasUndoRecord<State>? {
        guard let record = redoRecords.popLast() else { return nil }
        undoRecords.append(record)
        return record
    }
}

/// The inputs that determine derived board data (edges, roles). Named
/// fields keep the signature readable when a new input is added.
struct CanvasGraphSignature: Hashable {
    var cards: [String] = []
    var manualEdges: [String] = []
    var hidden: [String] = []
    var removed: [String] = []
    var generations: [String] = []
    var atlasEdges: [String] = []
}

/// Memoises one derived value until any of its inputs change.
struct CanvasComputedCache<Value> {
    private(set) var signature: CanvasGraphSignature?
    private(set) var value: Value?

    mutating func get(_ signature: CanvasGraphSignature,
                      compute: () -> Value) -> Value {
        if let value, self.signature == signature { return value }
        let next = compute()
        self.signature = signature
        self.value = next
        return next
    }
}

/// A reversible point on the canvas: view state plus authoritative ref
/// order, so undoing a card removal or reference reorder restores both.
struct CanvasBoardSnapshot: Equatable {
    var boardState = CanvasBoardViewState()
    var generationRefs: [String: [String]] = [:]
}

/// The canvas's entire view state in one place. Core's generate nodes and
/// assets are the single source of truth for what exists; this struct holds
/// only how those things appear on the board (positions, titles, hidden and
/// removed marks, manual edges). Every read of visible cards or edges goes
/// through its projection so the two sides can never drift.
struct CanvasBoardViewState: Equatable {
    var cards: [CanvasNode] = []
    var manualEdges: [CanvasEdge] = []
    var visibility = CanvasVisibilityState()

    /// Drop cards, hidden/removed marks and manual edges whose backing
    /// data no longer exists in Core. Groups live only here and survive.
    mutating func reconcile(generationIDs: Set<String>,
                            assetIDs: Set<String>) {
        visibility.reconcile(availableIDs: generationIDs)
        visibility.pruneRemoved(availableAssetIDs: assetIDs)
        cards.removeAll { node in
            if visibility.isNodeRemoved(node.id) { return true }
            switch node.kind {
            case .generation:
                return node.generateNodeId.map { !generationIDs.contains($0) }
                    ?? true
            case .asset, .prompt:
                return node.assetId.map { !assetIDs.contains($0) } ?? true
            case .group:
                return false
            }
        }
        let live = Set(cards.map(\.id))
        manualEdges.removeAll {
            !live.contains($0.from) || !live.contains($0.to)
        }
    }

    /// The cards that are actually on the board: reconciled cards minus
    /// hidden generations, removed cards and prompts embedded in a node.
    func visibleNodes<G: CanvasGenerateGraphNode>(
        generations: [G]) -> [CanvasNode] {
        cards.filter { node in
            if node.kind == .prompt,
               CanvasGraph.isEmbeddedPrompt(node.assetId,
                                            generations: generations) {
                return false
            }
            if node.kind == .generation,
               visibility.isVisible(generationID: node.generateNodeId)
                   == false {
                return false
            }
            return !visibility.isNodeRemoved(node.id)
        }
    }

    /// Edges derived from Core's generate nodes and the visible asset
    /// cards. The single source of truth for data-flow edges.
    func derivedEdges<G: CanvasGenerateGraphNode>(
        generations: [G],
        atlasNodes: [CanvasAtlasNode] = [],
        atlasEdges: [CanvasAtlasEdge] = [],
        roleForReference: (G, String) -> String? = { _, _ in nil }
    ) -> [CanvasEdge] {
        if !atlasEdges.isEmpty {
            return coreEdges(generations: generations,
                             nodes: atlasNodes, edges: atlasEdges,
                             roleForReference: roleForReference)
        }
        let visible = visibleNodes(generations: generations)
        let assetCards = Set(visible.compactMap { node -> String? in
            guard node.kind == .asset, let assetId = node.assetId else {
                return nil
            }
            return assetId
        })
        return CanvasGraph.derivedEdges(
            generations: generations,
            isHidden: visibility.isHidden,
            visibleAssets: assetCards,
            roleForReference: roleForReference)
    }

    /// Core atlas edges projected onto the visible cards only.
    func coreEdges<G: CanvasGenerateGraphNode>(
        generations: [G], nodes: [CanvasAtlasNode],
        edges: [CanvasAtlasEdge],
        roleForReference: (G, String) -> String? = { _, _ in nil }
    ) -> [CanvasEdge] {
        let visible = visibleNodes(generations: generations)
        let assetIDs = Set(visible.compactMap { node -> String? in
            guard node.kind == .asset else { return nil }
            return node.assetId
        })
        let generationIDs = Set(visible.compactMap { node -> String? in
            guard node.kind == .generation else { return nil }
            return node.generateNodeId
        })
        return CanvasGraph.coreEdges(
            nodes: nodes, edges: edges, generations: generations,
            visibleAssetIDs: assetIDs,
            visibleGenerationIDs: generationIDs,
            roleForReference: roleForReference)
    }

    /// Derived edges plus manual board edges, restricted to endpoints
    /// that are actually visible.
    func visibleEdges<G: CanvasGenerateGraphNode>(
        generations: [G],
        atlasNodes: [CanvasAtlasNode] = [],
        atlasEdges: [CanvasAtlasEdge] = [],
        roleForReference: (G, String) -> String? = { _, _ in nil }
    ) -> [CanvasEdge] {
        let visibleIDs = Set(visibleNodes(generations: generations).map(\.id))
        return CanvasGraph.unifiedEdges(
                derived: derivedEdges(generations: generations,
                                      atlasNodes: atlasNodes,
                                      atlasEdges: atlasEdges,
                                      roleForReference: roleForReference),
                manual: manualEdges.filter {
                    visibleIDs.contains($0.from)
                        && visibleIDs.contains($0.to)
                })
    }
}
