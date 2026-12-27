import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Canvas data

struct CanvasConnectionDraft: Hashable {
    let from: String
    var current: CGPoint
}

/// A pin released on the canvas: the connectable-node list appears
/// at `at` and waits for a pick instead of connecting on sight.
struct CanvasConnectionDrop: Hashable {
    let from: String
    let at: CGPoint
}

// MARK: - AppModel canvas state

extension AppModel {
    /// Clear every piece of canvas state owned by the previous project.
    /// The viewport size belongs to the window and is deliberately kept.
    func resetCanvasForProject() {
        leaveCanvas(persist: false)
        canvasBoardState = CanvasBoardViewState()
        canvasUndoHistory = CanvasUndoStack<CanvasBoardSnapshot>()
        canvasEditStart = nil
        canvasGenerationPositions = [:]
        canvasDetachedManualEdges = []
        canvasPersistedState = nil
        canvasGenerateNodes = []
        canvasAtlasNodes = []
        canvasAtlasEdges = []
        canvasThumbnailCache = [:]
        canvasPendingPromptAssets = [:]
        canvasZoom = 1
        canvasOffset = .zero
        canvasSelected = []
        canvasInspectorOpen = false
        canvasConnecting = nil
        canvasConnectionDrop = nil
        canvasLoadedProject = nil
        canvasAtlasLoaded = false
        canvasSuspended = false
    }

    func leaveCanvas(persist: Bool = true) {
        if persist && screen == .canvas {
            // Do not write a stale canvas over another writer's state.
            _ = adoptExternalCanvasIfNeeded()
            persistCanvas()
        }
        canvasReloadGeneration += 1
        canvasReloadTask?.cancel()
        canvasReloadTask = nil
        // Keep the project identity: returning to this project reloads its
        // saved view, while a different project still gets a full reset.
        canvasSuspended = true
        canvasConnecting = nil
        canvasConnectionDrop = nil
        canvasInspectorOpen = false
    }

    /// One reversible snapshot of the canvas: view state plus authoritative
    /// reference order for every generation node.
    func canvasSnapshot() -> CanvasBoardSnapshot {
        var refs: [String: [String]] = [:]
        for gen in canvasGenerateNodes { refs[gen.id] = gen.refs }
        return CanvasBoardSnapshot(boardState: canvasBoardState,
                                   generationRefs: refs)
    }

    /// Call before a user-initiated canvas edit; pairs with
    /// `canvasCommitEdit()` so one gesture becomes one undo step.
    func canvasBeginEdit() {
        guard canvasEditStart == nil else { return }
        canvasEditStart = canvasSnapshot()
    }

    func canvasCommitEdit() {
        guard let before = canvasEditStart else { return }
        canvasEditStart = nil
        canvasUndoHistory.record(before: before, after: canvasSnapshot())
    }

    func applyCanvasSnapshot(_ snapshot: CanvasBoardSnapshot) {
        canvasBoardState = snapshot.boardState
        if let core, let projectId {
            var failed = false
            for gen in canvasGenerateNodes {
                let target = snapshot.generationRefs[gen.id] ?? []
                guard gen.refs != target else { continue }
                for assetID in gen.refs where !target.contains(assetID) {
                    if !core.generateNode(project: projectId, "unlink",
                                          ["node": gen.id,
                                           "asset": assetID]).ok {
                        failed = true
                    }
                }
                for assetID in target where !gen.refs.contains(assetID) {
                    if !core.generateNode(project: projectId, "link",
                                          ["node": gen.id,
                                           "asset": assetID]).ok {
                        failed = true
                    }
                }
                if target.count > 1 {
                    if !core.generateNode(project: projectId, "order",
                                          ["node": gen.id,
                                           "refs": target]).ok {
                        failed = true
                    }
                }
            }
            if failed {
                flash(String(localized: "Some canvas references did not restore"),
                      level: .warning)
            }
        }
        refreshCanvasGenerateNodes()
        persistCanvas()
    }

    func canvasUndo() {
        guard let record = canvasUndoHistory.undoStep() else { return }
        applyCanvasSnapshot(record.before)
    }

    func canvasRedo() {
        guard let record = canvasUndoHistory.redoStep() else { return }
        applyCanvasSnapshot(record.after)
    }

    /// Adopt external view-state changes before a background pan begins.
    func canvasPanStartOffset() -> CGPoint {
        _ = adoptExternalCanvasIfNeeded()
        return canvasOffset
    }

    func beginCanvasConnection(from node: CanvasNode, at point: CGPoint? = nil) {
        canvasConnectionDrop = nil
        canvasConnecting = CanvasConnectionDraft(
            from: node.id,
            current: point ?? CanvasGeometry.connectionStart(
                position: node.position,
                size: canvasDisplaySize(for: node),
                zoom: canvasZoom,
                offset: canvasOffset))
        // The candidates are highlighted while dragging; the list
        // itself waits for the release, at the drop point.
        let count = canvasConnectionCandidates.count
        flash(count > 0
              ? String(format: String(localized: "%d connectable nodes highlighted"),
                       count)
              : String(localized: "No connectable nodes"),
              level: count > 0 ? .info : .warning)
    }

    /// The nodes a pin pulled from the connection in flight can actually
    /// take. Empty when no connection is in flight.
    var canvasConnectionCandidates: Set<String> {
        guard let draft = canvasConnecting else { return [] }
        return canvasConnectionCandidates(from: draft.from)
    }

    /// The nodes a pin pulled from `sourceID` can actually take.
    /// Cards removed from the board are hidden, so they do not count.
    func canvasConnectionCandidates(from sourceID: String) -> Set<String> {
        let sourceAssetID = canvasAssetId(forNode: sourceID)
        let sourceIsText = sourceAssetID.flatMap { asset(id: $0)?.kind } == "text"
        return CanvasGraph.connectableTargets(
            from: sourceID, sourceAssetID: sourceAssetID,
            sourceIsText: sourceIsText,
            nodes: canvasVisibleNodes.map {
                CanvasConnectNode(id: $0.id, kind: $0.kind.rawValue,
                                  assetID: $0.assetId)
            },
            generations: canvasGenerateNodes,
            existingEdges: canvasVisibleEdges)
    }

    /// The candidate under the dragged pin, if any: the drop lands there.
    var canvasConnectionHoveredID: String? {
        guard let draft = canvasConnecting,
              let hit = canvasNode(at: draft.current),
              canvasConnectionCandidates.contains(hit.id) else { return nil }
        return hit.id
    }

    func updateCanvasConnection(to point: CGPoint) {
        guard var draft = canvasConnecting else { return }
        draft.current = point
        canvasConnecting = draft
    }

    func finishCanvasConnection(at point: CGPoint) {
        guard let draft = canvasConnecting else { return }
        canvasConnecting = nil
        // The release only places the list: it names every node the
        // pin can take, and the pick connects.
        canvasConnectionDrop = CanvasConnectionDrop(from: draft.from, at: point)
    }

    /// The generation kinds a new downstream card can be made as,
    /// derived from the source asset's kind (picture, clip or sound).
    func canvasNewGenerationOperations(from sourceID: String) -> [CanvasOperation] {
        let kind = canvasAssetId(forNode: sourceID)
            .flatMap { asset(id: $0)?.kind }
        return CanvasGraph.newGenerationOperations(sourceAssetKind: kind)
    }

    func canvasNewGenerationTargets(from sourceID: String) -> [String] {
        canvasNewGenerationOperations(from: sourceID).map(\.target)
    }

    /// Grow a new generation downstream of the pulled pin and link it
    /// from the source, placed at the drop point. `target` chooses the
    /// generation kind (image or video from a picture, for example).
    func canvasConnectToNewGeneration(from sourceID: String,
                                      atScreen point: CGPoint,
                                      target: String? = nil) {
        guard let sourceAssetID = canvasAssetId(forNode: sourceID),
              let targetKind = target ?? CanvasGraph.nextGenerationTarget(
                  sourceAssetKind: asset(id: sourceAssetID)?.kind),
              let newID = addCanvasNode(kind: .generation, target: targetKind,
                                        at: canvasWorldPoint(forScreen: point))
        else { return }
        canvasConnectionDrop = nil
        connectCanvas(from: sourceID, to: newID)
    }

    /// Take a visible node from the released pin's list: connect the
    /// source to it.
    func canvasPickConnection(_ targetID: String) {
        guard let drop = canvasConnectionDrop else { return }
        canvasConnectionDrop = nil
        connectCanvas(from: drop.from, to: targetID)
    }

    /// The name the connectable-node list shows for a card: its own
    /// title, else its asset's name, else a plain kind word.
    func canvasNodeDisplayName(_ node: CanvasNode) -> String {
        if !node.title.isEmpty { return node.title }
        if let assetID = node.assetId, let asset = asset(id: assetID) {
            return asset.name
        }
        switch node.kind {
        case .generation: return String(localized: "Generation")
        case .prompt: return String(localized: "Text")
        case .asset: return String(localized: "Asset")
        case .group: return String(localized: "Group")
        }
    }

    /// The kind line under a card's name in the connectable-node list.
    func canvasNodeKindDetail(_ node: CanvasNode) -> String {
        switch node.kind {
        case .generation:
            return node.generateNodeId.flatMap { canvasGenerateNode($0) }
                .map { String(localized: "Generation") + " · \($0.target)" }
                ?? String(localized: "Generation")
        case .asset, .prompt:
            return node.assetId.flatMap { asset(id: $0) }
                .map { $0.kind }
                ?? (node.kind == .prompt ? String(localized: "Text")
                                           : String(localized: "Asset"))
        case .group:
            return String(localized: "Group")
        }
    }

    /// The generation node whose panel floats below it, when one is
    /// selected: the panel is a drop target for its owner's inputs.
    private var canvasPanelNode: CanvasNode? {
        guard canvasSelected.count == 1,
              let id = canvasSelected.first,
              let node = canvasNode(id: id),
              node.kind == .generation,
              let genId = node.generateNodeId,
              canvasGenerateNode(genId) != nil else { return nil }
        return node
    }

    func canvasGenerationPanelRect(for node: CanvasNode) -> CGRect {
        CanvasGeometry.generationPanelRect(
            nodeOrigin: canvasScreenPoint(forWorld: node.position),
            nodeScreenSize: CGSize(
                width: canvasDisplaySize(for: node).width * canvasZoom,
                height: canvasDisplaySize(for: node).height * canvasZoom),
            panelSize: CGSize(width: 560, height: 360))
    }

    func nodeScreenRect(_ node: CanvasNode) -> CGRect {
        CGRect(origin: canvasScreenPoint(forWorld: node.position),
               size: CGSize(width: canvasDisplaySize(for: node).width
                                * canvasZoom,
                            height: canvasDisplaySize(for: node).height
                                * canvasZoom))
    }

    func canvasNode(at point: CGPoint) -> CanvasNode? {
        let visible = canvasVisibleNodes
        let pins = visible.map { node in
            (id: node.id,
             center: CanvasGeometry.connectionStart(
                position: node.position,
                size: canvasDisplaySize(for: node),
                zoom: canvasZoom, offset: canvasOffset))
        }
        let rects = visible.map { (id: $0.id, rect: nodeScreenRect($0)) }
        let panels = canvasPanelNode.map {
            [(id: $0.id, rect: canvasGenerationPanelRect(for: $0))]
        } ?? []
        switch CanvasHitRules.hit(point: point, pins: pins,
                                  nodes: rects, panels: panels) {
        case .canvas: return nil
        case .pin(let id), .node(let id), .panel(let id):
            return canvasVisibleNode(id: id)
        }
    }

    func loadCanvas() {
        guard let projectId else { return }
        let projectChanged = canvasLoadedProject != projectId
        if projectChanged || canvasSuspended {
            let previousSelection = canvasSelected
            let previousNodes = canvasNodes
            let previousEdges = canvasManualEdges
            var savedCanvasMatchesPrevious = false
            canvasLoadedProject = projectId
            canvasAtlasLoaded = false
            canvasPersistedState = nil
            if projectChanged {
                canvasGenerationPositions = [:]
                canvasDetachedManualEdges = []
                canvasAtlasNodes = []
                canvasAtlasEdges = []
            }
            canvasBoardState = CanvasBoardViewState()
            if projectChanged { canvasSelected = [] }
            canvasZoom = 1
            canvasOffset = .zero
            if let view = core?.viewState(projectId)["view"]
                as? [String: Any],
               let saved = view["canvas"] as? [String: Any] {
                let loadedNodes = Self.canvasNodes(from: saved)
                let loadedEdges = Self.canvasEdges(from: saved)
                canvasPersistedState = saved
                savedCanvasMatchesPrevious =
                    Set(loadedNodes) == Set(previousNodes)
                    && Set(loadedEdges) == Set(previousEdges)
                canvasBoardState = CanvasBoardViewState(
                    cards: loadedNodes,
                    manualEdges: loadedEdges,
                    visibility: CanvasVisibilityState(
                        savedIDs: saved["hiddenGenerations"] as? [String] ?? [],
                        removedNodeIDs: saved["removedNodes"]
                            as? [String] ?? []))
                let zoom = CGFloat((saved["zoom"] as? NSNumber)?.doubleValue ?? 1)
                canvasZoom = zoom.isFinite ? min(2.5, max(0.1, zoom)) : 1
                if let o = saved["offset"] as? [Double], o.count == 2 {
                    if o[0].isFinite, o[1].isFinite {
                        canvasOffset = CGPoint(x: o[0], y: o[1])
                    }
                }
                // v2 restores the selection; v1 had none to restore.
                if let selected = saved["selected"] as? [String] {
                    canvasSelected = Set(selected).filter { id in
                        loadedNodes.contains(where: { $0.id == id })
                    }
                }
            }
            if !projectChanged && !canvasDetachedManualEdges.isEmpty,
               !savedCanvasMatchesPrevious {
                canvasDetachedManualEdges = []
            }
            if !projectChanged, canvasPersistedState?["selected"] == nil {
                canvasSelected = previousSelection.filter { id in
                    canvasNodes.contains(where: { $0.id == id })
                }
            }
        }
        canvasSuspended = false
        reloadAssets()
        refreshCanvasGenerateNodes()
    }

    /// The external path into the UI projection: Core's generate-node
    /// list is the single source of truth, and `canvasGenerateNodes`
    /// is a projection of it. Local writes adopt their own reply
    /// synchronously (see `adoptGenerateNodeReply`) and do not depend
    /// on this refresh; it runs only for changes that did not come
    /// through a local write -- job completion, entering the canvas,
    /// and asset reloads as a safety net.
    func refreshCanvasGenerateNodes() {
        guard let core, let projectId, canvasLoadedProject == projectId,
              !canvasSuspended else {
            return
        }
        if adoptExternalCanvasIfNeeded() { return }
        canvasReloadGeneration += 1
        let generation = canvasReloadGeneration
        canvasReloadTask?.cancel()
        canvasReloadTask = Task { [weak self] in
            let got = await Task.detached(priority: .userInitiated) {
                core.atlas(project: projectId)
            }.value
            guard let self, self.projectId == projectId,
                  self.canvasLoadedProject == projectId,
                  !self.canvasSuspended,
                  self.canvasReloadGeneration == generation,
                  let graph = got.graph else { return }
            if self.adoptExternalCanvasIfNeeded() { return }
            self.canvasGenerateNodes = graph.nodes.compactMap(\.generate)
            self.canvasAtlasNodes = graph.nodes.map {
                CanvasAtlasNode(id: $0.id, asset: $0.asset,
                                generateID: $0.generate?.id,
                                into: $0.into)
            }
            self.canvasAtlasEdges = graph.edges.map {
                CanvasAtlasEdge(fromNode: $0.from, toNode: $0.to,
                                kind: $0.kind, role: $0.role,
                                index: $0.index)
            }
            self.canvasAtlasLoaded = true
            self.syncCanvasNodesFromGenerateNodes()
        }
    }

    private func adoptExternalCanvasIfNeeded() -> Bool {
        guard let core, let projectId else { return false }
        let savedState = (core.viewState(projectId)["view"] as? [String: Any])?[
            "canvas"
        ] as? [String: Any]
        guard !Self.canvasStatesEqual(savedState, canvasPersistedState) else {
            return false
        }
        // Another writer changed the saved canvas while this one was open.
        // Adopt it instead of writing our stale state back over it.
        canvasSuspended = true
        loadCanvas()
        return true
    }

    func persistCanvas() {
        guard let projectId, canvasLoadedProject == projectId,
              !canvasSuspended else { return }
        rememberCanvasGenerationPositions()
        var nodes: [[String: Any]] = []
        for n in canvasNodes {
            var d: [String: Any] = [
                "id": n.id,
                "kind": n.kind.rawValue,
                "title": n.title,
                "x": Double(n.position.x),
                "y": Double(n.position.y),
                "w": Double(n.size.width),
                "h": Double(n.size.height),
            ]
            if let a = n.assetId { d["asset"] = a }
            if let g = n.generateNodeId { d["generate"] = g }
            nodes.append(d)
        }
        var edges: [[String: Any]] = []
        for e in canvasManualEdges {
            edges.append(["id": e.id, "from": e.from, "to": e.to,
                          "role": e.role])
        }
        let canvas: [String: Any] = [
            "version": 2,
            "nodes": nodes,
            "edges": edges,
            "hiddenGenerations": canvasVisibility.serializedIDs,
            "removedNodes": canvasVisibility.serializedRemovedNodeIDs,
            "selected": canvasSelected.sorted(),
            "zoom": Double(canvasZoom),
            "offset": [Double(canvasOffset.x), Double(canvasOffset.y)],
        ]
        // Reads that re-sync the board must not rewrite identical state:
        // a refresh is not an edit.
        guard !Self.canvasStatesEqual(canvas, canvasPersistedState) else {
            return
        }
        noteView(["canvas": canvas])
        canvasPersistedState = canvas
    }

    private static func canvasStatesEqual(
        _ lhs: [String: Any]?, _ rhs: [String: Any]?
    ) -> Bool {
        switch (lhs, rhs) {
        case let (nil, nil): return true
        case let (left?, right?):
            return (left as NSDictionary).isEqual(to: right)
        default: return false
        }
    }

    static func canvasNodes(from saved: [String: Any]) -> [CanvasNode] {
        guard let raw = saved["nodes"] as? [[String: Any]] else { return [] }
        return raw.compactMap { d in
            guard let id = d["id"] as? String,
                  let kindRaw = d["kind"] as? String,
                  let kind = CanvasNodeKind(rawValue: kindRaw),
                  let x = (d["x"] as? NSNumber)?.doubleValue,
                  let y = (d["y"] as? NSNumber)?.doubleValue else { return nil }
            return CanvasNode(
                id: id, kind: kind,
                assetId: d["asset"] as? String,
                generateNodeId: d["generate"] as? String,
                title: d["title"] as? String ?? "",
                position: CGPoint(x: x, y: y),
                size: CGSize(
                    width: (d["w"] as? NSNumber)?.doubleValue ?? 240,
                    height: (d["h"] as? NSNumber)?.doubleValue ?? 160))
        }
    }

    static func canvasEdges(from saved: [String: Any]) -> [CanvasEdge] {
        guard let raw = saved["edges"] as? [[String: Any]] else { return [] }
        return raw.compactMap { d in
            guard let id = d["id"] as? String,
                  let from = d["from"] as? String,
                  let to = d["to"] as? String else { return nil }
            return CanvasEdge(id: id, from: from, to: to,
                              role: d["role"] as? String ?? "manual")
        }
    }

    func canvasWorldPoint(forScreen point: CGPoint) -> CGPoint {
        CanvasGeometry.worldPoint(screen: point,
                                  zoom: canvasZoom, offset: canvasOffset)
    }

    func canvasScreenPoint(forWorld point: CGPoint) -> CGPoint {
        CanvasGeometry.screenPoint(world: point,
                                   zoom: canvasZoom, offset: canvasOffset)
    }

    /// Zoom around a viewport point, keeping the same world point beneath it.
    func setCanvasZoom(_ zoom: CGFloat, at screenPoint: CGPoint? = nil,
                       persist: Bool = true) {
        if persist {
            // Adopt external state before writing a new view transform.
            _ = adoptExternalCanvasIfNeeded()
        }
        let next = min(2.5, max(0.1, zoom))
        let anchor = screenPoint ?? CGPoint(x: canvasViewportSize.width / 2,
                                            y: canvasViewportSize.height / 2)
        let world = canvasWorldPoint(forScreen: anchor)
        canvasZoom = next
        canvasOffset = CGPoint(x: anchor.x - world.x * next,
                               y: anchor.y - world.y * next)
        if persist { persistCanvas() }
    }

    /// Fit every node into the viewport with a small margin.
    func fitCanvas() {
        // Fit the latest saved nodes instead of overwriting external edits.
        _ = adoptExternalCanvasIfNeeded()
        guard !canvasVisibleNodes.isEmpty, canvasViewportSize.width > 0,
              canvasViewportSize.height > 0 else {
            canvasZoom = 1
            canvasOffset = .zero
            persistCanvas()
            return
        }
        let minX = canvasVisibleNodes.map(\.position.x).min() ?? 0
        let minY = canvasVisibleNodes.map(\.position.y).min() ?? 0
        let maxX = canvasVisibleNodes.map {
            $0.position.x + canvasDisplaySize(for: $0).width
        }.max() ?? 1
        let maxY = canvasVisibleNodes.map {
            $0.position.y + canvasDisplaySize(for: $0).height
        }.max() ?? 1
        let bounds = CGRect(x: minX, y: minY,
                            width: max(1, maxX - minX),
                            height: max(1, maxY - minY))
        let margin: CGFloat = 48
        let zoom = min(1, max(0.1, min(
            (canvasViewportSize.width - margin * 2) / bounds.width,
            (canvasViewportSize.height - margin * 2) / bounds.height)))
        canvasZoom = zoom
        canvasOffset = CGPoint(
            x: (canvasViewportSize.width - bounds.width * zoom) / 2 - bounds.minX * zoom,
            y: (canvasViewportSize.height - bounds.height * zoom) / 2 - bounds.minY * zoom)
        persistCanvas()
    }

    func canvasNode(id: String) -> CanvasNode? {
        canvasNodes.first { $0.id == id }
    }

    var canvasVisibleNodes: [CanvasNode] {
        canvasBoardState.visibleNodes(generations: canvasGenerateNodes)
    }

    /// Inputs that fully determine the derived edge list.
    var canvasGraphSignature: CanvasGraphSignature {
        var sig = CanvasGraphSignature()
        sig.cards = canvasBoardState.cards.map(\.id)
        sig.manualEdges = canvasBoardState.manualEdges.map {
            "\($0.from)>\($0.to):\($0.role)"
        }
        sig.hidden = canvasBoardState.visibility.serializedIDs
        sig.removed = canvasBoardState.visibility.serializedRemovedNodeIDs
        sig.generations = canvasGenerateNodes.map { gen in
            let kinds = ([gen.prompt] + gen.refs).compactMap { $0 }
                .map { asset(id: $0)?.kind ?? "?" }
                .joined(separator: ",")
            return "\(gen.id):\(gen.target):\(gen.model):"
                + "\(gen.extra?.keyframes ?? ""):\(gen.prompt ?? "-"):"
                + "\(gen.refs.joined(separator: ",")):\(kinds)"
        }
        sig.atlasEdges = canvasAtlasEdges.map {
            "\($0.fromNode)>\($0.toNode):\($0.kind):\($0.role ?? "-"):"
                + "\($0.index.map { String($0) } ?? "-")"
        }
        return sig
    }

    /// All edges drawn on the board: derived data flow plus visible
    /// manual connections, memoised by their input signature.
    var canvasVisibleEdges: [CanvasEdge] {
        canvasEdgeCache.get(canvasGraphSignature) {
            canvasBoardState.visibleEdges(
                generations: canvasGenerateNodes,
                atlasNodes: canvasAtlasNodes,
                atlasEdges: canvasAtlasEdges,
                roleForReference: { canvasRole(assetId: $1, in: $0) })
        }
    }

    /// Decode a thumbnail once per asset, version and size, shared by
    /// every card that shows the same picture.
    func canvasThumbnail(_ assetID: String,
                         maxPixels: Int) async -> CGImage? {
        let stamp = asset(id: assetID)
        let key = "\(assetID):\(maxPixels):\(stamp?.modified ?? 0):"
            + "\(stamp?.head ?? 0)"
        if let cached = canvasThumbnailCache[key] { return cached }
        guard let core, let projectId else { return nil }
        let image = await Task.detached(priority: .utility) {
            core.thumbnail(project: projectId, asset: assetID,
                           maxPixels: maxPixels)
                .flatMap { AppModel.loadImage($0) }
        }.value
        if let image {
            if canvasThumbnailCache.count >= 1024 {
                canvasThumbnailCache.removeAll()
            }
            canvasThumbnailCache[key] = image
        }
        return image
    }

    func canvasVisibleNode(id: String) -> CanvasNode? {
        guard let node = canvasNode(id: id) else { return nil }
        if node.kind == .prompt,
           CanvasGraph.isEmbeddedPrompt(node.assetId,
                                        generations: canvasGenerateNodes) {
            return nil
        }
        let generationID = node.kind == .generation ? node.generateNodeId : nil
        return canvasVisibility.isVisible(generationID: generationID)
            && !canvasVisibility.isNodeRemoved(node.id) ? node : nil
    }

    func canvasDisplaySize(for node: CanvasNode) -> CGSize {
        // An image node takes its real picture's ratio (fitted in a
        // 420 box); before anything is made it keeps the default
        // poster size. Selecting a generation node floats the prompt
        // panel below it (see CanvasView).
        if node.kind == .generation,
           let gen = node.generateNodeId.flatMap({ canvasGenerateNode($0) }),
           let made = canvasGenerationDisplayAsset(gen),
           let frame = asset(id: made)?.info?.frame,
           frame.w > 0, frame.h > 0 {
            return CanvasGraph.CanvasNodeAspect.imageNodeSize(
                pixelWidth: frame.w, pixelHeight: frame.h,
                maxWidth: viewportCap(axis: .width),
                maxHeight: viewportCap(axis: .height))
        }
        if node.kind == .asset, let assetId = node.assetId,
           let frame = asset(id: assetId)?.info?.frame,
           frame.w > 0, frame.h > 0 {
            return CanvasGraph.CanvasNodeAspect.imageNodeSize(
                pixelWidth: frame.w, pixelHeight: frame.h,
                maxWidth: viewportCap(axis: .width),
                maxHeight: viewportCap(axis: .height))
        }
        if node.kind == .generation {
            return CGSize(width: 280, height: 200)
        }
        return node.size
    }

    /// The largest display size the viewport can hold for an image node:
    /// 420pt, or the viewport minus a small margin when it is smaller.
    private func viewportCap(axis: CanvasViewportAxis) -> CGFloat {
        let extent = axis == .width ? canvasViewportSize.width
                                    : canvasViewportSize.height
        guard extent > 0 else { return 420 }
        return max(140, min(420, extent - 24))
    }

    private enum CanvasViewportAxis { case width, height }

    /// Explicit viewport fit (used when placing a newly created card).
    /// Background data refreshes never call this: positions are user intent.
    @discardableResult
    func keepCanvasNodesInViewport() -> Bool {
        let viewport = canvasViewportSize
        guard viewport.width > 0, viewport.height > 0 else { return false }
        var moved = false
        for i in canvasNodes.indices {
            let node = canvasNodes[i]
            let screen = canvasScreenPoint(forWorld: node.position)
            let size = canvasDisplaySize(for: node)
            let target = CanvasGeometry.visibleScreenOrigin(
                screen,
                screenSize: CGSize(width: size.width * canvasZoom,
                                   height: size.height * canvasZoom),
                viewport: viewport)
            guard target != screen else { continue }
            moved = true
            canvasNodes[i].position = CGPoint(
                x: node.position.x + (target.x - screen.x) / max(0.1, canvasZoom),
                y: node.position.y + (target.y - screen.y) / max(0.1, canvasZoom))
        }
        return moved
    }

    func canvasGenerateNode(_ id: String) -> GenerateNodeDTO? {
        canvasGenerateNodes.first { $0.id == id }
    }

    private func rememberCanvasGenerationPositions() {
        for node in canvasNodes {
            guard node.kind == .generation,
                  let id = node.generateNodeId else { continue }
            canvasGenerationPositions[id] = node.position
        }
    }

    func syncCanvasNodesFromGenerateNodes() {
        // Generation nodes and their inputs/results become canvas nodes;
        // positions already on the board stay where the user put them.
        // Prompts are edited inside their generation. Legacy prompt cards
        // remain in persisted state for compatibility, but are hidden by
        // canvasVisibleNodes and never auto-created here.
        rememberCanvasGenerationPositions()
        // Reconcile the view projection against authoritative Core data
        // once, before materialising any card.
        let live = Set(canvasGenerateNodes.map(\.id))
        let assetIDs = Set(assets.map(\.id))
        // Reconcile only once Core's atlas has actually arrived: before
        // that, both sets are empty by loading order and would erase a
        // valid saved board.
        var staleCardIDs: Set<String> = []
        if canvasAtlasLoaded {
            staleCardIDs = Set(canvasBoardState.cards.filter { node in
                switch node.kind {
                case .generation:
                    return node.generateNodeId.map { !live.contains($0) }
                        ?? true
                case .asset, .prompt:
                    return node.assetId.map { !assetIDs.contains($0) } ?? true
                case .group:
                    return false
                }
            }.map(\.id))
            let staleEdges = canvasManualEdges.filter {
                staleCardIDs.contains($0.from) || staleCardIDs.contains($0.to)
            }
            canvasDetachedManualEdges.append(contentsOf: staleEdges.filter {
                !canvasDetachedManualEdges.contains($0)
            })
            canvasBoardState.reconcile(generationIDs: live, assetIDs: assetIDs)
        }
        let removedGenerationIDs = staleCardIDs.filter { $0.hasPrefix("gen:") }
        if !removedGenerationIDs.isEmpty {
            if let draft = canvasConnecting,
               removedGenerationIDs.contains(draft.from) {
                canvasConnecting = nil
            }
            let removedSelection = canvasSelected.intersection(
                removedGenerationIDs)
            canvasSelected.subtract(removedGenerationIDs)
            if !removedSelection.isEmpty,
               !canvasSelected.contains(where: {
                   canvasNode(id: $0)?.kind == .generation
               }) {
                canvasInspectorOpen = false
            }
        }
        for gen in canvasGenerateNodes {
            guard !canvasVisibility.isHidden(gen.id) else { continue }
            if canvasNode(id: "gen:\(gen.id)") == nil {
                let size = CGSize(width: 280, height: 180)
                if let position = canvasGenerationPositions[gen.id],
                   !canvasVisibleNodes.contains(where: { node in
                       CGRect(origin: node.position, size: node.size).intersects(
                           CGRect(origin: position, size: size))
                   }) {
                    canvasNodes.append(.generation(gen.id, at: position))
                } else {
                    let spot = canvasFreeSpot(
                        near: canvasGenerationPositions[gen.id]
                            ?? CGPoint(x: 240, y: 240), size: size)
                    canvasNodes.append(.generation(gen.id, at: spot))
                }
            }
            for ref in gen.refs where canvasNode(id: "asset:\(ref)") == nil
                && !canvasVisibility.isNodeRemoved("asset:\(ref)") {
                if let genNode = canvasNode(id: "gen:\(gen.id)") {
                    let preferred = CGPoint(x: genNode.position.x - 340,
                                            y: genNode.position.y + 220)
                    let spot = canvasFreeSpot(
                        near: preferred, size: CGSize(width: 240, height: 150))
                    canvasNodes.append(.asset(ref, at: spot))
                }
            }
            // Results get cards too, downstream of their producer, so
            // Core's made edges have visible endpoints.
            for result in canvasGenerationAllResults(gen)
            where canvasNode(id: "asset:\(result)") == nil
                && !canvasVisibility.isNodeRemoved("asset:\(result)") {
                if let genNode = canvasNode(id: "gen:\(gen.id)") {
                    let preferred = CGPoint(x: genNode.position.x + 360,
                                            y: genNode.position.y + 40)
                    let spot = canvasFreeSpot(
                        near: preferred, size: CGSize(width: 240, height: 150))
                    canvasNodes.append(.asset(result, at: spot))
                }
            }
        }
        canvasPendingPromptAssets = canvasPendingPromptAssets.filter {
            live.contains($0.key)
        }
        let nodeIDs = Set(canvasNodes.map(\.id))
        canvasDetachedManualEdges.removeAll { edge in
            guard nodeIDs.contains(edge.from), nodeIDs.contains(edge.to) else {
                return false
            }
            if !canvasManualEdges.contains(edge) {
                canvasManualEdges.append(edge)
            }
            return true
        }
        persistCanvas()
    }

    /// Align the selected cards along one axis as a single undoable edit.
    func alignCanvasSelection(_ mode: CanvasAlignMode) {
        let selected = canvasSelected
        guard selected.count > 1 else { return }
        canvasBeginEdit()
        defer { canvasCommitEdit() }
        let nodes = canvasNodes.filter { selected.contains($0.id) }
        let aligned = CanvasGeometry.alignPositions(
            nodes.map(\.position), mode: mode)
        for (offset, node) in nodes.enumerated() {
            guard let i = canvasNodes.firstIndex(where: { $0.id == node.id })
            else { continue }
            canvasNodes[i].position = aligned[offset]
        }
        persistCanvas()
    }

    func ensureCanvasNodeVisible(_ node: CanvasNode) {
        let viewport = canvasViewportSize
        guard viewport.width > 0, viewport.height > 0 else { return }
        let screen = canvasScreenPoint(forWorld: node.position)
        let margin: CGFloat = 40
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if screen.x < margin {
            dx = margin - screen.x
        } else if screen.x + canvasDisplaySize(for: node).width * canvasZoom
            > viewport.width - margin {
            dx = (viewport.width - margin) -
                (screen.x + canvasDisplaySize(for: node).width * canvasZoom)
        }
        if screen.y < margin {
            dy = margin - screen.y
        } else if screen.y + canvasDisplaySize(for: node).height * canvasZoom
            > viewport.height - margin {
            dy = (viewport.height - margin) -
                (screen.y + canvasDisplaySize(for: node).height * canvasZoom)
        }
        guard dx != 0 || dy != 0 else { return }
        canvasOffset = CGPoint(x: canvasOffset.x + dx,
                               y: canvasOffset.y + dy)
        persistCanvas()
    }

    func canvasFreeSpot(near world: CGPoint, size: CGSize) -> CGPoint {
        // Prefer candidates fully inside the current viewport so a new
        // node is never created off-screen.
        let viewport = CGRect(
            x: -canvasOffset.x / max(0.1, canvasZoom),
            y: -canvasOffset.y / max(0.1, canvasZoom),
            width: canvasViewportSize.width / max(0.1, canvasZoom),
            height: canvasViewportSize.height / max(0.1, canvasZoom))
        return CanvasGeometry.freeSpot(
            near: world, size: size,
            occupied: canvasVisibleNodes.map {
                CGRect(origin: $0.position,
                       size: canvasDisplaySize(for: $0))
            },
            viewport: viewport)
    }

    @discardableResult
    func addCanvasNode(kind: CanvasNodeKind, target: String? = nil,
                       at world: CGPoint) -> String? {
        guard let projectId else { return nil }
        // Keep unrelated external canvas edits when adding a local node.
        _ = adoptExternalCanvasIfNeeded()
        switch kind {
        case .asset:
            guard let assetId = target else { return nil }
            let id = "asset:\(assetId)"
            let wasRemoved = canvasVisibility.isNodeRemoved(id)
            canvasVisibility.restoreRemovedNode(id)
            if canvasNode(id: id) != nil {
                canvasSelected = [id]
                if wasRemoved { persistCanvas() }
                return id
            }
            let node = CanvasNode.asset(assetId, at: canvasFreeSpot(
                near: world, size: CGSize(width: 240, height: 150)))
            canvasNodes.append(node)
            ensureCanvasNodeVisible(node)
            canvasSelected = [id]
            persistCanvas()
            return id
        case .prompt:
            guard let core else { return nil }
            let r = core.newPrompt(project: projectId)
            guard r.ok, let assetId = r["asset"] as? String else {
                flash(r.message, level: .error)
                return nil
            }
            reloadAssets()
            canvasVisibility.restoreRemovedNode("prompt:\(assetId)")
            let node = CanvasNode.prompt(assetId, at: canvasFreeSpot(
                near: world, size: CGSize(width: 260, height: 160)))
            canvasNodes.append(node)
            ensureCanvasNodeVisible(node)
            canvasSelected = ["prompt:\(assetId)"]
            persistCanvas()
            return "prompt:\(assetId)"
        case .generation:
            guard let core, let target else { return nil }
            let r = core.generateNode(project: projectId, "add",
                                      ["target": target])
            guard r.ok, let gen = adoptGenerateNodeReply(r) else {
                flash(r.message, level: .error)
                return nil
            }
            let id = gen.id
            let node = CanvasNode.generation(id, at: canvasFreeSpot(
                near: world, size: CGSize(width: 280, height: 180)))
            canvasNodes.append(node)
            ensureCanvasNodeVisible(node)
            canvasSelected = ["gen:\(id)"]
            persistCanvas()
            return "gen:\(id)"
        case .group:
            let node = CanvasNode.group(at: canvasFreeSpot(
                near: world, size: CGSize(width: 300, height: 180)))
            canvasNodes.append(node)
            ensureCanvasNodeVisible(node)
            canvasSelected = [node.id]
            persistCanvas()
            return node.id
        }
    }

    var canvasInspectorNodeID: String? {
        guard canvasInspectorOpen, canvasSelected.count == 1 else {
            return nil
        }
        return canvasSelected.first
    }

    func toggleCanvasInspector(for id: String) {
        let wasExpanded = canvasInspectorNodeID == id
        canvasSelected = [id]
        canvasInspectorOpen = !wasExpanded
    }

    func selectCanvasNode(_ id: String, additive: Bool = false) {
        guard canvasNode(id: id) != nil else { return }
        guard additive else {
            canvasSelected = [id]
            return
        }
        if canvasSelected.contains(id) {
            canvasSelected.remove(id)
        } else {
            canvasSelected.insert(id)
        }
    }

    func canvasSelectionAdditive(flags: NSEvent.ModifierFlags) -> Bool {
        flags.contains(.shift)
    }

    /// Adopt external state once at drag start and return the current
    /// position to use as the gesture's origin.
    func beginCanvasNodeDrag(_ id: String) -> CGPoint? {
        _ = adoptExternalCanvasIfNeeded()
        canvasBeginEdit()
        return canvasNode(id: id)?.position
    }

    func moveCanvasNode(_ id: String, to position: CGPoint,
                        shouldAdoptExternal: Bool = true) {
        // Adopt another writer's saved state before changing any nodes.
        // Doing this only in persistCanvas would discard the local move.
        let previousPosition = canvasNode(id: id)?.position
        let adoptedExternal = shouldAdoptExternal
            ? adoptExternalCanvasIfNeeded() : false
        guard let i = canvasNodes.firstIndex(where: { $0.id == id }) else {
            return
        }
        var target = position
        if adoptedExternal, let previousPosition {
            // A drag can span an external move. Preserve that displacement
            // while applying the pointer's movement from the old drag origin.
            target.x += canvasNodes[i].position.x - previousPosition.x
            target.y += canvasNodes[i].position.y - previousPosition.y
        }
        guard canvasSelected.contains(id), canvasSelected.count > 1 else {
            canvasNodes[i].position = target
            return
        }
        let previous = canvasNodes[i].position
        let delta = CGPoint(x: target.x - previous.x,
                            y: target.y - previous.y)
        for j in canvasNodes.indices
        where canvasSelected.contains(canvasNodes[j].id) {
            canvasNodes[j].position.x += delta.x
            canvasNodes[j].position.y += delta.y
        }
        // Keep the dragged node exactly at the pointer's requested position.
        canvasNodes[i].position = target
    }

    func updateCanvasNodeTitle(_ id: String, _ title: String) {
        // Preserve unrelated external edits before applying a local rename.
        _ = adoptExternalCanvasIfNeeded()
        guard let i = canvasNodes.firstIndex(where: { $0.id == id }) else {
            return
        }
        canvasNodes[i].title = title
        persistCanvas()
    }

    func removeCanvasNode(_ id: String) {
        removeCanvasNodes([id])
    }

    /// Remove the selected cards from the canvas without deleting their
    /// project data. In particular, a generation is hidden, not permanently
    /// deleted; the destructive project operation remains behind its alert.
    func deleteCanvasSelection() {
        guard !canvasSelected.isEmpty else { return }
        removeCanvasNodes(canvasSelected)
    }

    private func removeCanvasNodes(_ ids: Set<String>) {
        // Preserve unrelated external edits before removing a local node.
        _ = adoptExternalCanvasIfNeeded()
        let existingIDs = ids.filter { canvasNode(id: $0) != nil }
        guard !existingIDs.isEmpty else { return }
        canvasBeginEdit()
        defer { canvasCommitEdit() }
        let removesGeneration = existingIDs.contains {
            canvasNode(id: $0)?.kind == .generation
        }
        var removedAssets: Set<String> = []
        for id in existingIDs {
            guard let node = canvasNode(id: id) else { continue }
            if canvasConnecting?.from == id {
                canvasConnecting = nil
            }
            if node.kind == .generation, let gen = node.generateNodeId {
                // Removing a connected card also takes its result out of
                // other generations' references: leaving it in 参考内容
                // would point at a card the user just deleted.
                if let dto = canvasGenerateNode(gen),
                   let made = canvasGenerationDisplayAsset(dto) {
                    removedAssets.insert(made)
                }
                canvasVisibility.hide(gen)
                canvasPendingPromptAssets.removeValue(forKey: gen)
                continue
            }
            if let assetID = node.assetId { removedAssets.insert(assetID) }
            canvasVisibility.removeNode(id)
            canvasNodes.removeAll { $0.id == id }
            canvasManualEdges.removeAll { $0.from == id || $0.to == id }
            canvasDetachedManualEdges.removeAll { $0.from == id || $0.to == id }
        }
        if let core, let projectId, !removedAssets.isEmpty {
            for gen in canvasGenerateNodes
            where !existingIDs.contains("gen:\(gen.id)") {
                for assetID in gen.refs where removedAssets.contains(assetID) {
                    thawCanvasGeneration(gen.id)
                    let r = core.generateNode(project: projectId, "unlink",
                                              ["node": gen.id,
                                               "asset": assetID])
                    if r.ok { adoptGenerateNodeReply(r) }
                }
            }
        }
        canvasSelected.subtract(existingIDs)
        if removesGeneration { canvasInspectorOpen = false }
        persistCanvas()
    }

    func restoreCanvasNode(_ id: String) {
        // Preserve unrelated external edits before restoring a generation.
        _ = adoptExternalCanvasIfNeeded()
        guard let node = canvasNode(id: id),
              node.kind == .generation,
              let generationID = node.generateNodeId else { return }
        canvasVisibility.restore(generationID)
        canvasSelected = [id]
        persistCanvas()
        ensureCanvasNodeVisible(node)
    }

    /// Permanently removes the generation from project data. This is only
    /// called from the explicit destructive confirmation in the node menu.
    func deleteCanvasGeneration(_ generationID: String) {
        // Preserve unrelated external edits before deleting a generation.
        _ = adoptExternalCanvasIfNeeded()
        guard let core, let projectId else { return }
        let result = core.generateNode(project: projectId, "remove",
                                       ["node": generationID])
        guard result.ok else {
            flash(result.message, level: .error)
            return
        }
        removeGenerateNode(generationID)
        let deletedNodeID = "gen:\(generationID)"
        if canvasConnecting?.from == deletedNodeID {
            canvasConnecting = nil
        }
        let removedSelectedGeneration = canvasSelected.contains(deletedNodeID)
        canvasVisibility.restore(generationID)
        canvasSelected.remove(deletedNodeID)
        canvasNodes.removeAll { $0.id == deletedNodeID }
        canvasManualEdges.removeAll {
            $0.from == deletedNodeID || $0.to == deletedNodeID
        }
        canvasDetachedManualEdges.removeAll {
            $0.from == deletedNodeID || $0.to == deletedNodeID
        }
        if removedSelectedGeneration,
           !canvasSelected.contains(where: {
               canvasNode(id: $0)?.kind == .generation
           }) {
            canvasInspectorOpen = false
        }
        persistCanvas()
    }

    func canvasAssetId(forNode id: String) -> String? {
        if let node = canvasNode(id: id) {
            switch node.kind {
            case .asset, .prompt:
                return node.assetId
            case .generation:
                // The asset on display, not just `started.asset`: a
                // batch or a picked main may be the only result, and
                // that is what a downstream link takes.
                return node.generateNodeId
                    .flatMap { canvasGenerateNode($0) }
                    .flatMap { canvasGenerationDisplayAsset($0) }
            case .group:
                return nil
            }
        }
        // The inspector names references by their stable canvas IDs even
        // after the corresponding card has been removed from the board.
        if id.hasPrefix("asset:") { return String(id.dropFirst(6)) }
        if id.hasPrefix("prompt:") { return String(id.dropFirst(7)) }
        return nil
    }

    func connectCanvas(from fromId: String, to toId: String) {
        // Preserve unrelated external edits before changing connections.
        _ = adoptExternalCanvasIfNeeded()
        guard fromId != toId, let target = canvasNode(id: toId),
              let core, let projectId else { return }
        canvasBeginEdit()
        defer { canvasCommitEdit() }
        if target.kind == .generation, let gen = target.generateNodeId {
            guard let assetId = canvasAssetId(forNode: fromId) else {
                flash(String(localized: "Run the source node first"), level: .warning)
                return
            }
            thawCanvasGeneration(gen)
            let r = core.generateNode(project: projectId, "link",
                                      ["node": gen, "asset": assetId])
            if r.ok {
                adoptGenerateNodeReply(r)
                // A new reference may need its own card on the board.
                syncCanvasNodesFromGenerateNodes()
            } else {
                flash(r.message, level: .error)
            }
            return
        }
        guard canvasNode(id: fromId) != nil else { return }
        if !canvasVisibleEdges.contains(where: { $0.from == fromId && $0.to == toId }) {
            canvasManualEdges.append(CanvasEdge(
                id: "edge:\(UUID().uuidString)", from: fromId, to: toId,
                role: "manual"))
            persistCanvas()
        }
    }

    func disconnectCanvas(from fromId: String, to toId: String) {
        // Preserve unrelated external edits before removing a connection.
        _ = adoptExternalCanvasIfNeeded()
        guard let target = canvasNode(id: toId), let core, let projectId
        else { return }
        canvasBeginEdit()
        defer { canvasCommitEdit() }
        // A manual edge into a generation is board-only: remove it from
        // view state rather than trying to unlink a Core reference.
        if canvasVisibleEdges.first(where: {
            $0.from == fromId && $0.to == toId
        })?.relation == .manual {
            canvasManualEdges.removeAll { $0.from == fromId && $0.to == toId }
            canvasDetachedManualEdges.removeAll {
                $0.from == fromId && $0.to == toId
            }
            persistCanvas()
            return
        }
        if target.kind == .generation, let gen = target.generateNodeId,
           let assetId = canvasAssetId(forNode: fromId) {
            thawCanvasGeneration(gen)
            let r = core.generateNode(project: projectId, "unlink",
                                      ["node": gen, "asset": assetId])
            if r.ok {
                adoptGenerateNodeReply(r)
                syncCanvasNodesFromGenerateNodes()
            } else {
                flash(r.message, level: .error)
            }
            return
        }
        canvasManualEdges.removeAll { $0.from == fromId && $0.to == toId }
        canvasDetachedManualEdges.removeAll {
            $0.from == fromId && $0.to == toId
        }
        persistCanvas()
    }

    func reorderCanvasRefs(_ nodeId: String, _ refs: [String]) {
        guard let core, let projectId else { return }
        canvasBeginEdit()
        defer { canvasCommitEdit() }
        thawCanvasGeneration(nodeId)
        let r = core.generateNode(project: projectId, "order",
                                  ["node": nodeId, "refs": refs])
        if r.ok { adoptGenerateNodeReply(r) }
        else { flash(r.message, level: .error) }
    }

    func setCanvasGeneration(_ nodeId: String,
                             _ settings: [String: Any]) {
        guard let core, let projectId else { return }
        thawCanvasGeneration(nodeId)
        let r = core.generateNode(project: projectId, "set",
                                  ["node": nodeId, "settings": settings])
        if r.ok { adoptGenerateNodeReply(r) }
        else { flash(r.message, level: .error) }
    }

    private func canvasPromptSnapshot(
        _ gen: GenerateNodeDTO
    ) -> CanvasPromptEdit.Snapshot {
        guard let promptID = gen.prompt else {
            return CanvasPromptEdit.Snapshot(promptID: nil, text: "")
        }
        return CanvasPromptEdit.Snapshot(
            promptID: promptID, text: asset(id: promptID)?.text)
    }

    private func refreshCanvasAssetsIfNeeded(
        core: CoreService, projectId: String
    ) -> Bool {
        let revision = core.assetsRevision(project: projectId)
        if assetsRead == nil || revision != assetsRead {
            reloadAssets()
        }
        guard let read = assetsRead,
              core.assetsRevision(project: projectId) == read else {
            return false
        }
        return true
    }

    /// Edit the prompt owned by a generation. The editor supplies the last
    /// snapshot it displayed; both that node and its asset are re-read before
    /// a write. A failed first create/link keeps the new asset and its last
    /// written text so the next commit can retry without losing a draft.
    @discardableResult
    func setCanvasGenerationPrompt(
        _ nodeId: String, _ text: String,
        expectedPromptID: String?, expectedText: String
    ) -> CanvasGenerationPromptUpdate {
        guard let core, let projectId,
              refreshCanvasAssetsIfNeeded(core: core, projectId: projectId) else {
            return .failed
        }
        let got = core.generateNode(project: projectId, "get", ["node": nodeId])
        guard got.ok,
              let payload = got.payload["node"] as? [String: Any],
              var fresh = DTO.decode(GenerateNodeDTO.self, payload) else {
            refreshCanvasGenerateNodes()
            return .failed
        }
        // A made node is edited again: forget its run first, so the
        // prompt can be rewritten (a used prompt refuses edits) and
        // the node can run with the new words.
        if fresh.started != nil {
            resetCanvasGeneration(nodeId)
            guard let thawed = readCanvasGeneration(nodeId, core: core,
                                                    projectId: projectId)
            else { return .failed }
            fresh = thawed
        }
        adoptCanvasGeneration(fresh)
        let freshSnapshot = canvasPromptSnapshot(fresh)

        let pending = canvasPendingPromptAssets[nodeId]
        let pendingAsset = pending.flatMap { asset(id: $0.id) }
        let decision = CanvasPromptEdit.decide(
            expectedPromptID: expectedPromptID, expectedText: expectedText,
            freshPromptID: fresh.prompt, freshText: freshSnapshot.text,
            pendingPromptID: pending?.id,
            pendingExpectedText: pending?.expectedText,
            pendingFreshText: pendingAsset?.text)
        guard case .write(let decidedID) = decision else {
            reloadAssets(force: true)
            flash(String(localized: "Prompt changed elsewhere; your draft was kept."),
                  level: .warning)
            // Keep the local draft latched. If only our pending asset changed,
            // expose that asset as an explicit, non-destructive recovery path.
            let pendingSnapshot = fresh.prompt == nil
                ? pending.map {
                    CanvasPromptEdit.Snapshot(promptID: $0.id,
                                              text: pendingAsset?.text)
                } : nil
            return .conflict(CanvasPromptConflict(
                node: freshSnapshot, pending: pendingSnapshot))
        }
        if fresh.prompt == nil && text.isEmpty {
            canvasPendingPromptAssets.removeValue(forKey: nodeId)
            return .saved(freshSnapshot)
        }

        let promptID: String
        if let decidedID {
            promptID = decidedID
        } else {
            let made = core.newPrompt(project: projectId)
            guard made.ok, let madeID = made["asset"] as? String else {
                flash(made.message, level: .error)
                reloadAssets()
                return .failed
            }
            promptID = madeID
            canvasPendingPromptAssets[nodeId] =
                CanvasPromptEdit.PendingAsset(id: madeID, expectedText: "")
            guard refreshCanvasAssetsIfNeeded(core: core, projectId: projectId) else {
                return .failed
            }
        }

        // Avoid a redundant write, including when a previous link actually
        // succeeded even though its reply was lost.
        if fresh.prompt == promptID, freshSnapshot.text == text {
            canvasPendingPromptAssets.removeValue(forKey: nodeId)
            return .saved(freshSnapshot)
        }

        // Write before linking a newly created prompt: Core refuses to edit a
        // prompt that is already in use. Re-check the target immediately before
        // writing so an external edit is not silently replaced.
        guard refreshCanvasAssetsIfNeeded(core: core, projectId: projectId),
              let targetAsset = asset(id: promptID),
              let actualText = targetAsset.text else {
            reloadAssets(force: true)
            return .failed
        }
        let expectedTargetText = fresh.prompt == promptID
            ? freshSnapshot.text : pending?.expectedText ?? ""
        guard actualText == expectedTargetText else {
            reloadAssets(force: true)
            return .failed
        }
        let written = core.setPromptText(
            project: projectId, asset: promptID, text: text)
        guard written.ok else {
            flash(written.message, level: .error)
            reloadAssets(force: true)
            return .failed
        }
        if fresh.prompt == nil {
            canvasPendingPromptAssets[nodeId] =
                CanvasPromptEdit.PendingAsset(id: promptID, expectedText: text)
        }

        if fresh.prompt != promptID {
            let linked = core.generateNode(
                project: projectId, "link",
                ["node": nodeId, "asset": promptID])
            guard linked.ok else {
                flash(linked.message, level: .error)
                reloadAssets(force: true)
                let latest = readCanvasGeneration(nodeId, core: core,
                                                  projectId: projectId)
                if let latest {
                    let latestSnapshot = canvasPromptSnapshot(latest)
                    if latest.prompt == promptID, latestSnapshot.text == text {
                        canvasPendingPromptAssets.removeValue(forKey: nodeId)
                        return .saved(latestSnapshot)
                    }
                    if latest.prompt != nil || latest.started != nil {
                        canvasPendingPromptAssets.removeValue(forKey: nodeId)
                        return .conflict(CanvasPromptConflict(
                            node: latestSnapshot, pending: nil))
                    }
                }
                // The node is still unlinked. Keep the pending asset and its
                // expected text; the next commit can reuse it.
                return .failed
            }
        }

        canvasPendingPromptAssets.removeValue(forKey: nodeId)
        reloadAssets()
        // Adopt the linked node now, not only through the asynchronous
        // atlas reload that reloadAssets schedules: callers decide from
        // canvasGenerateNodes (whether a prompt is linked, whether the
        // node has started) immediately after this returns, and a stale
        // copy there makes one click commit the prompt and a second
        // click start it.
        _ = readCanvasGeneration(nodeId, core: core, projectId: projectId)
        return .saved(CanvasPromptEdit.Snapshot(promptID: promptID, text: text))
    }

    /// Resolve a pending-asset conflict by linking the existing asset without
    /// writing to it. This preserves an external edit while giving the user an
    /// explicit way out of the latched local draft.
    @discardableResult
    func resolveCanvasPendingPrompt(_ nodeId: String) -> CanvasGenerationPromptUpdate {
        guard let core, let projectId,
              let pending = canvasPendingPromptAssets[nodeId],
              refreshCanvasAssetsIfNeeded(core: core, projectId: projectId),
              let pendingAsset = asset(id: pending.id),
              let text = pendingAsset.text else {
            reloadAssets(force: true)
            return .failed
        }
        let got = core.generateNode(project: projectId, "get", ["node": nodeId])
        guard got.ok,
              let payload = got.payload["node"] as? [String: Any],
              let fresh = DTO.decode(GenerateNodeDTO.self, payload) else {
            refreshCanvasGenerateNodes()
            return .failed
        }
        adoptCanvasGeneration(fresh)
        let snapshot = canvasPromptSnapshot(fresh)
        if fresh.started != nil
            || (fresh.prompt != nil && fresh.prompt != pending.id) {
            return .conflict(CanvasPromptConflict(node: snapshot, pending: nil))
        }
        if fresh.prompt == pending.id {
            guard snapshot.text != nil else { return .failed }
            canvasPendingPromptAssets.removeValue(forKey: nodeId)
            reloadAssets()
            return .saved(snapshot)
        }

        let linked = core.generateNode(
            project: projectId, "link",
            ["node": nodeId, "asset": pending.id])
        guard linked.ok else {
            flash(linked.message, level: .error)
            reloadAssets(force: true)
            if let latest = readCanvasGeneration(nodeId, core: core,
                                                 projectId: projectId) {
                let latestSnapshot = canvasPromptSnapshot(latest)
                if latest.prompt == pending.id, latestSnapshot.text != nil {
                    canvasPendingPromptAssets.removeValue(forKey: nodeId)
                    return .saved(latestSnapshot)
                }
                if latest.prompt != nil || latest.started != nil {
                    return .conflict(CanvasPromptConflict(
                        node: latestSnapshot, pending: nil))
                }
            }
            return .failed
        }
        canvasPendingPromptAssets.removeValue(forKey: nodeId)
        reloadAssets()
        _ = readCanvasGeneration(nodeId, core: core, projectId: projectId)
        return .saved(CanvasPromptEdit.Snapshot(
            promptID: pending.id, text: text))
    }

    /// Forget only the editor's retry metadata. The asset itself is left in
    /// Core; this is used when the user explicitly chooses the fresh node
    /// snapshot instead of the pending asset.
    func forgetCanvasPendingPrompt(_ nodeId: String) {
        canvasPendingPromptAssets.removeValue(forKey: nodeId)
    }

    private func adoptCanvasGeneration(_ gen: GenerateNodeDTO) {
        if let index = canvasGenerateNodes.firstIndex(where: { $0.id == gen.id }) {
            canvasGenerateNodes[index] = gen
        } else {
            canvasGenerateNodes.append(gen)
        }
    }

    /// The one way a local write reaches the UI projection: decode the
    /// node's state from Core's reply and adopt it before returning,
    /// so no caller reads a pre-write copy. A reply without a node
    /// leaves the projection as it was.
    @discardableResult
    private func adoptGenerateNodeReply(_ reply: CoreReply)
        -> GenerateNodeDTO? {
        guard let payload = reply.payload["node"] as? [String: Any],
              let gen = DTO.decode(GenerateNodeDTO.self, payload) else {
            return nil
        }
        adoptCanvasGeneration(gen)
        return gen
    }

    /// The removal counterpart: Core's `remove` reply names the node
    /// that is gone, so drop it from the projection at once.
    private func removeGenerateNode(_ id: String) {
        canvasGenerateNodes.removeAll { $0.id == id }
    }

    private func readCanvasGeneration(
        _ nodeId: String, core: CoreService, projectId: String
    ) -> GenerateNodeDTO? {
        let got = core.generateNode(project: projectId, "get", ["node": nodeId])
        guard got.ok else { return nil }
        return adoptGenerateNodeReply(got)
    }

    /// A made node back to a draft, so it can be edited and run again:
    /// its results stay as assets and the frozen run moves to history.
    func resetCanvasGeneration(_ nodeId: String) {
        guard let core, let projectId else { return }
        let r = core.generateNode(project: projectId, "reset",
                                  ["node": nodeId])
        if r.ok { adoptGenerateNodeReply(r) }
        else { flash(r.message, level: .error) }
    }

    /// Clear a started run before a setup change, when there is one.
    private func thawCanvasGeneration(_ nodeId: String) {
        if canvasGenerateNode(nodeId)?.started != nil {
            resetCanvasGeneration(nodeId)
        }
    }

    /// Stop a run in flight: cancel its job and return the node to a
    /// draft, so the prompt and settings are editable again at once.
    /// The engine has no true pause; stopping discards the partial.
    func stopCanvasGeneration(_ nodeId: String) {
        guard let core,
              let started = canvasGenerateNode(nodeId)?.started else {
            return
        }
        _ = core.cancel(job: started.job)
        resetCanvasGeneration(nodeId)
    }

    /// Whether an asset's file is actually readable right now: a linked
    /// original that moved or went missing cannot feed a generation.
    func canvasAssetAvailability(_ assetID: String) -> Bool {
        guard let asset = asset(id: assetID) else { return false }
        if let state = asset.linkState, state != "ok" { return false }
        return asset.missing == nil && asset.stale == nil
    }

    /// Re-check a linked original: follow a move, snapshot an edit as a
    /// new version, so pinned old versions stay readable.
    func refreshCanvasAssetLink(_ assetID: String) {
        guard let core, let projectId else { return }
        let r = core.assetOp(project: projectId, "refresh-link",
                             ["asset": assetID])
        if r.ok { reloadAssets() }
        else { flash(r.message, level: .error) }
    }

    func canvasRunParams(_ gen: GenerateNodeDTO) -> CanvasRunParams {
        CanvasRunParams(promptAssetID: gen.prompt, model: gen.model,
                        preference: gen.preference,
                        width: gen.width, height: gen.height,
                        seconds: gen.seconds, seed: gen.seed,
                        refs: gen.refs)
    }

    func startCanvasGeneration(_ nodeId: String) {
        guard let core, let projectId else { return }
        thawCanvasGeneration(nodeId)
        if let current = canvasGenerateNode(nodeId) {
            canvasLastRun[nodeId] = canvasRunParams(current)
        }
        let r = core.generateNode(project: projectId, "start",
                                  ["node": nodeId])
        if !r.ok {
            flash(r.message, level: .error)
            return
        }
        // Adopt the started node from the reply itself: the inspector
        // freezes and shows progress from canvasGenerateNodes, and the
        // asynchronous refresh may be cancelled or discarded by an
        // external canvas adoption before it lands.
        adoptGenerateNodeReply(r)
        reloadAssets(force: true)
        reloadTasks()
    }

    /// ⌘V in a node's prompt field: a picture or file on the pasteboard
    /// becomes a reference linked to the node, as a drop would. Returns
    /// false for plain words, which the text editor pastes itself.
    func pasteCanvasGenerationReference(_ nodeId: String) -> Bool {
        let pb = NSPasteboard.general
        var urls: [URL] = []
        if let objects = pb.readObjects(forClasses: [NSURL.self],
                                        options: nil) as? [URL] {
            urls = objects.filter(\.isFileURL)
        }
        if urls.isEmpty,
           let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) {
            let ext = pb.data(forType: .png) != nil ? "png" : "tiff"
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "canvas-paste-\(UUID().uuidString).\(ext)")
            do { try data.write(to: url) } catch { return false }
            urls = [url]
        }
        guard !urls.isEmpty else { return false }
        let job = importFiles(urls, placement: "copy")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ids = await self.importedAssets(urls, job: job)
            for id in ids.compactMap({ $0 }) {
                self.connectCanvas(from: "asset:\(id)", to: "gen:\(nodeId)")
            }
        }
        return true
    }

    /// Rewrite a canvas node's committed prompt with the assistant, as the
    /// editor's Enhance does. The result lands on the node when the job
    /// answers (assist.enhanced).
    func enhanceCanvasGenerationPrompt(_ nodeId: String) {
        guard let core, let projectId,
              let gen = canvasGenerateNode(nodeId),
              let promptID = gen.prompt,
              let text = asset(id: promptID)?.text, !text.isEmpty else {
            return
        }
        let r = core.enhancePrompt([
            "target": gen.target,
            "model": gen.model,
            "mode": gen.extra?.mode
                ?? (gen.refs.isEmpty ? "generate" : "edit"),
            "prompt": text,
            "row": gen.refs,
            "project": projectId,
        ])
        guard r.ok, let job = r.job else {
            flash(r.message, level: .error)
            return
        }
        canvasEnhanceJobs[job] = nodeId
    }

    func applyCanvasEnhancedPrompt(_ nodeId: String, text: String) {
        guard let gen = canvasGenerateNode(nodeId),
              let promptID = gen.prompt,
              let current = asset(id: promptID)?.text else { return }
        _ = setCanvasGenerationPrompt(
            nodeId, text, expectedPromptID: promptID, expectedText: current)
    }

    func duplicateCanvasGeneration(_ nodeId: String) {
        // Use the current source position when another writer moved it.
        _ = adoptExternalCanvasIfNeeded()
        guard let core, let projectId,
              let source = canvasNode(id: "gen:\(nodeId)") else { return }
        let r = core.generateNode(project: projectId, "duplicate",
                                  ["node": nodeId])
        guard r.ok, let gen = adoptGenerateNodeReply(r) else {
            flash(r.message, level: .error)
            return
        }
        let id = gen.id
        let preferred = CGPoint(x: source.position.x + 40,
                                y: source.position.y + 220)
        let spot = canvasFreeSpot(
            near: preferred, size: CGSize(width: 280, height: 180))
        canvasNodes.append(.generation(id, at: spot))
        canvasSelected = ["gen:\(id)"]
        persistCanvas()
    }

    func canvasGenerationStatus(_ gen: GenerateNodeDTO) -> String {
        guard let started = gen.started else { return "draft" }
        if tasks.contains(where: { $0.job == started.job }) {
            return "running"
        }
        if jobs[started.job]?.state == "failed" { return "failed" }
        guard canvasGenerationResultAsset(gen) != nil else {
            return "gone"
        }
        return "made"
    }

    /// The asset a started node made: its recorded `started.asset`, else
    /// the finished job's asset (recorded before the node is re-read).
    func canvasGenerationResultAsset(_ gen: GenerateNodeDTO) -> String? {
        if let made = gen.started?.asset, asset(id: made) != nil {
            return made
        }
        if let started = gen.started,
           let made = tasks.first(where: { $0.job == started.job })?.asset,
           !made.isEmpty, asset(id: made) != nil {
            return made
        }
        return nil
    }

    /// Every result the node made, main first: its recorded batch, else
    /// the running job's assets, else just its one result.
    func canvasGenerationResults(_ gen: GenerateNodeDTO) -> [String] {
        if let started = gen.started, let assets = started.assets,
           !assets.isEmpty {
            let present = assets.filter { asset(id: $0) != nil }
            if !present.isEmpty { return present }
        }
        if let started = gen.started,
           let task = tasks.first(where: { $0.job == started.job }),
           let assets = task.assets, !assets.isEmpty {
            let present = assets.filter { asset(id: $0) != nil }
            if !present.isEmpty { return present }
        }
        return canvasGenerationResultAsset(gen).map { [$0] } ?? []
    }

    /// Frozen runs archived by reset/duplicate, oldest first.
    func canvasGenerationRunHistory(_ gen: GenerateNodeDTO)
        -> [GenerateNodeDTO.Started] {
        gen.runs ?? []
    }

    /// Current results plus archived runs' results, each asset once.
    func canvasGenerationAllResults(_ gen: GenerateNodeDTO) -> [String] {
        let prior = canvasGenerationRunHistory(gen).map {
            CanvasRunRecord(
                assets: $0.assets ?? ($0.asset.map { [$0] } ?? []),
                primary: $0.primary)
        }
        return CanvasRunHistory.allResults(
            current: canvasGenerationResults(gen), prior: prior)
            .filter { asset(id: $0) != nil }
    }

    /// The result shown as the node's main display: the picked
    /// `primary`, else the first result.
    func canvasGenerationDisplayAsset(_ gen: GenerateNodeDTO) -> String? {
        let results = canvasGenerationResults(gen)
        if let primary = gen.primary, results.contains(primary) {
            return primary
        }
        return results.first
    }

    /// Pick one of a started node's results as its main display and
    /// reference for downstream nodes.
    func setCanvasGenerationPrimary(_ nodeId: String, _ assetId: String) {
        guard let core, let projectId else { return }
        let r = core.generateNode(project: projectId, "primary",
                                  ["node": nodeId, "asset": assetId])
        if r.ok { adoptGenerateNodeReply(r) }
        else { flash(r.message, level: .error) }
    }

    /// The running job's progress (0-1), or nil when the node is not
    /// running. Drives the card's and panel's progress indicators.
    func canvasGenerationProgress(_ gen: GenerateNodeDTO) -> Double? {
        guard let started = gen.started else { return nil }
        if let job = jobs[started.job],
           job.state == "queued" || job.state == "running" {
            return min(1, max(0, job.progress))
        }
        // Just queued, before the job record lands: still running.
        if tasks.contains(where: { $0.job == started.job }) { return 0 }
        return nil
    }

    /// One typed interpretation of what this generation will consume.
    func canvasGenerationIntent(_ gen: GenerateNodeDTO) -> CanvasGenerationIntent {
        let caps = catalog.first { $0.id == gen.model }?.capabilities ?? []
        return CanvasGenerationIntent.resolve(
            target: gen.target,
            modelCapabilities: caps,
            promptAssetID: gen.prompt,
            refs: gen.refs.map { (id: $0, kind: asset(id: $0)?.kind) },
            keyframes: gen.extra?.keyframes)
    }

    /// Upstream generating nodes that produced the references feeding
    /// this node's main result.
    func canvasLineage(for gen: GenerateNodeDTO) -> [String] {
        guard let main = canvasGenerationDisplayAsset(gen) else { return [] }
        return CanvasGraph.lineage(
            assetID: main, hosts: canvasGenerateNodes).filter { $0 != gen.id }
    }

    /// Grow a new generation downstream of one specific batch result,
    /// rather than always the node's picked main display.
    func canvasBranchFromResult(_ gen: GenerateNodeDTO, assetID: String) {
        guard let source = canvasNode(id: "gen:\(gen.id)"),
              let newID = addCanvasNode(
                  kind: .generation, target: gen.target,
                  at: CGPoint(x: source.position.x + 360,
                              y: source.position.y + 240))
        else { return }
        connectCanvas(from: "asset:\(assetID)", to: newID)
    }

    func canvasRole(assetId: String, in gen: GenerateNodeDTO) -> String? {
        let intent = canvasGenerationIntent(gen)
        if intent.promptSlot == assetId { return "prompt" }
        guard let slot = intent.slots.first(where: { $0.assetID == assetId })
        else { return nil }
        // Only a sound or clip can be the soundtrack's voice reference.
        if slot.role == "voice",
           let kind = asset(id: assetId)?.kind,
           kind != "audio" && kind != "video" {
            return "reference"
        }
        return slot.role
    }

    func canvasDerivedEdges() -> [CanvasEdge] {
        canvasBoardState.derivedEdges(
            generations: canvasGenerateNodes,
            roleForReference: { canvasRole(assetId: $1, in: $0) })
    }
}

extension GenerateNodeDTO: CanvasConnectionGeneration {}

extension GenerateNodeDTO: CanvasResultHost {
    var resultAssets: [String] {
        let current = started?.assets ?? (started?.asset.map { [$0] } ?? [])
        let prior = (runs ?? []).map {
            CanvasRunRecord(
                assets: $0.assets ?? ($0.asset.map { [$0] } ?? []),
                primary: $0.primary)
        }
        return CanvasRunHistory.allResults(current: current, prior: prior)
    }
    var primaryAsset: String? { primary ?? started?.asset }
}

extension GenerateNodeDTO: CanvasGenerateGraphNode {
    /// The main display: the picked result, else the first made.
    var outputAsset: String? {
        if let primary, let assets = started?.assets,
           assets.contains(primary) {
            return primary
        }
        return started?.asset
    }
}

private struct CanvasNodeChoice {
    let id: String
    let kind: CanvasNodeKind
    let target: String?
    let title: String
    let symbol: String
    let tint: Color
}

// MARK: - Canvas view

struct CanvasView: View {
    @Bindable var model: AppModel
    @State private var panStart: CGPoint?
    @State private var marqueeStart: CGPoint?
    @State private var marqueeCurrent: CGPoint?
    @State private var marqueeMode = false
    @State private var pinch: (zoom: CGFloat, offset: CGPoint, location: CGPoint)?
    @State private var showAssetPicker = false
    @State private var blankCanvasInteraction = CanvasBlankCanvasInteraction()
    @State private var lastBlankTapAt: Date?
    @FocusState private var nodePickerFocused: Bool

    private var visibleNodes: [CanvasNode] {
        model.canvasVisibleNodes
    }

    private var hiddenGenerationNodes: [CanvasNode] {
        model.canvasNodes.filter { node in
            node.kind == .generation && node.generateNodeId.map {
                model.canvasVisibility.isHidden($0)
            } == true
        }
    }

    /// Only cards near the viewport are rendered; panning far away over a
    /// large board does not pay for offscreen card views.
    private func onScreenNodes(_ viewport: CGSize) -> [CanvasNode] {
        let keep = CanvasGeometry.cardsInViewport(
            visibleNodes.map { (id: $0.id, rect: model.nodeScreenRect($0)) },
            viewport: CGRect(origin: .zero, size: viewport))
        return visibleNodes.filter { keep.contains($0.id) }
    }

    private var nodePickerPresentation: Binding<Bool> {
        Binding(
            get: { blankCanvasInteraction.nodePickerScreenLocation != nil },
            set: { presented in
                if !presented { dismissNodePicker() }
            })
    }

    private var nodeChoices: [CanvasNodeChoice] {
        [
            CanvasNodeChoice(id: "text", kind: .prompt, target: nil,
                             title: String(localized: "Text"),
                             symbol: "text.quote", tint: .blue),
            CanvasNodeChoice(id: "image", kind: .generation, target: "image",
                             title: String(localized: "Image"),
                             symbol: "photo.badge.plus", tint: .purple),
            CanvasNodeChoice(id: "video", kind: .generation, target: "video",
                             title: String(localized: "Video"),
                             symbol: "film", tint: .orange),
            CanvasNodeChoice(id: "audio", kind: .generation, target: "audio",
                             title: String(localized: "Audio"),
                             symbol: "waveform", tint: .green),
            CanvasNodeChoice(id: "group", kind: .group, target: nil,
                             title: String(localized: "Group"),
                             symbol: "rectangle.3.group", tint: .secondary),
        ]
    }

    private func nodePickerOverlay(_ viewport: CGSize) -> some View {
        Group {
            if let worldLocation = blankCanvasInteraction.nodePickerWorldLocation,
               let origin = blankCanvasInteraction.nodePickerOrigin(
                   viewport: viewport, pickerSize: CanvasNodePicker.size) {
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .frame(width: viewport.width, height: viewport.height)
                        .onTapGesture {
                            dismissNodePicker()
                        }
                    CanvasNodePicker(
                        model: model, choices: nodeChoices, location: worldLocation,
                        isPresented: nodePickerPresentation)
                        .offset(x: origin.x, y: origin.y)
                }
                .frame(width: viewport.width, height: viewport.height)
                .focusable()
                .focused($nodePickerFocused)
                .focusEffectDisabled()
                .onKeyPress(.escape) {
                    dismissNodePicker()
                    return .handled
                }
            }
        }
    }

    private func dismissNodePicker() {
        blankCanvasInteraction.dismissNodePicker()
        nodePickerFocused = false
    }

    /// The connectable-node list at a released pin's drop point: every
    /// visible node the pin can take, followed by a row for each new
    /// generation kind that reads the source (image and video from a
    /// picture, for instance). Picking a row connects at once; tapping
    /// the canvas cancels. Already-linked and hidden cards stay out.
    private func connectionListOverlay(_ viewport: CGSize) -> some View {
        Group {
            if let drop = model.canvasConnectionDrop {
                let candidates = model.canvasVisibleNodes.filter {
                    model.canvasConnectionCandidates(from: drop.from)
                        .contains($0.id)
                }
                let operations = model.canvasNewGenerationOperations(
                    from: drop.from)
                let showEmpty = candidates.isEmpty && operations.isEmpty
                let listSize = CGSize(
                    width: 260,
                    height: min(380, max(
                        96, 36 + candidates.count * 44
                            + operations.count * 44
                            + (showEmpty ? 36 : 0) + 12)))
                let origin = CanvasGeometry.connectionListOrigin(
                    anchorPin: drop.at,
                    listSize: listSize, viewport: viewport)
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .frame(width: viewport.width, height: viewport.height)
                        .onTapGesture { model.canvasConnectionDrop = nil }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(String(localized: "Connect to"))
                            .font(.headline)
                            .padding(12)
                        Divider()
                        if !candidates.isEmpty {
                            ScrollView {
                                VStack(spacing: 0) {
                                    ForEach(candidates) { node in
                                        Button {
                                            model.canvasPickConnection(node.id)
                                        } label: {
                                            HStack(spacing: 10) {
                                                Image(systemName:
                                                    connectionSymbol(
                                                        for: node.kind))
                                                    .foregroundStyle(.secondary)
                                                VStack(alignment: .leading,
                                                       spacing: 1) {
                                                    Text(model.canvasNodeDisplayName(
                                                        node))
                                                        .lineLimit(1)
                                                    Text(model.canvasNodeKindDetail(
                                                        node))
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                                Spacer()
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        Divider()
                                    }
                                }
                            }
                        }
                        if showEmpty {
                            Text(String(localized: "No connectable nodes"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(12)
                        }
                        ForEach(operations, id: \.id) { operation in
                            Divider()
                            Button {
                                model.canvasConnectToNewGeneration(
                                    from: drop.from, atScreen: drop.at,
                                    target: operation.target)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: operation.symbol)
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(String(localized:
                                            LocalizedStringResource(
                                                stringLiteral: operation.titleKey)))
                                        Text(String(localized: "Generation")
                                             + " · \(operation.target)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(width: listSize.width, height: listSize.height)
                    .background(
                        Color(nsColor: .windowBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 14,
                                             style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14,
                                         style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.25))
                    }
                    .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
                    .offset(x: origin.x, y: origin.y)
                }
                .frame(width: viewport.width, height: viewport.height)
            }
        }
    }

    private func connectionSymbol(for kind: CanvasNodeKind) -> String {
        switch kind {
        case .asset: return "photo"
        case .prompt: return "text.quote"
        case .generation: return "sparkles"
        case .group: return "rectangle.3.group"
        }
    }

    /// The single generation node whose prompt panel floats below it.
    private var selectedGenerationNode: (node: CanvasNode,
                                         gen: GenerateNodeDTO)? {
        guard model.canvasSelected.count == 1,
              let id = model.canvasSelected.first,
              let node = model.canvasNode(id: id),
              node.kind == .generation,
              let genId = node.generateNodeId,
              let gen = model.canvasGenerateNode(genId) else { return nil }
        return (node, gen)
    }

    /// The prompt panel that floats below a selected generation node:
    /// reference content, prompt input and the bottom bar -- the node
    /// itself stays a picture card. Always placed in screen space below
    /// the node, even when the panned canvas leaves no room for it.
    private func generationPanelOverlay(_ viewport: CGSize,
                                        node: CanvasNode,
                                        gen: GenerateNodeDTO) -> some View {
        // Wider than tall, like the reference panel: room for the
        // reference row and a wide prompt field.
        let panelSize = CGSize(width: 560, height: 360)
        // Centred below the node, never clamped to the viewport, so
        // dragging the node out of the canvas carries the panel with
        // it. The same rect is the drop target in canvasNode(at:).
        let rect = model.canvasGenerationPanelRect(for: node)
        return ZStack {
            CanvasGenerationInspector(model: model, gen: gen)
                .frame(width: panelSize.width, height: panelSize.height)
                .background(
                    Color(nsColor: .windowBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 14,
                                         style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.25))
                }
                .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        }
        .frame(width: viewport.width, height: viewport.height)
        .position(x: rect.midX, y: rect.midY)
    }

    /// The batch's other results, in a strip beside the node at its
    /// own top edge: tap one to make it the node's main display and
    /// reference for downstream nodes.
    private func generationVariantsOverlay(_ viewport: CGSize,
                                           node: CanvasNode,
                                           gen: GenerateNodeDTO) -> some View {
        let results = model.canvasGenerationResults(gen)
        let stripSize = CGSize(width: 440, height: 132)
        let origin = model.canvasScreenPoint(forWorld: node.position)
        let nodeScreenSize = CGSize(
            width: model.canvasDisplaySize(for: node).width * model.canvasZoom,
            height: model.canvasDisplaySize(for: node).height * model.canvasZoom)
        // Beside the node when there is room, else pulled back inside
        // the viewport: a grown node leaves no room on its right.
        let x = max(8, min(origin.x + nodeScreenSize.width + 16,
                           viewport.width - stripSize.width - 8))
        let y = origin.y
        let primary = model.canvasGenerationDisplayAsset(gen)
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Results — tap to make main"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(results, id: \.self) { assetId in
                            Button {
                                model.setCanvasGenerationPrimary(
                                    gen.id, assetId)
                            } label: {
                                ZStack(alignment: .bottomTrailing) {
                                    CanvasPreviewThumb(
                                        model: model, assetId: assetId)
                                        .frame(width: 96, height: 96)
                                        .clipShape(RoundedRectangle(
                                            cornerRadius: 8,
                                            style: .continuous))
                                    if assetId == primary {
                                        Text(String(localized: "Main"))
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor,
                                                        in: Capsule())
                                            .foregroundStyle(.white)
                                            .padding(4)
                                    }
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8,
                                                     style: .continuous)
                                        .strokeBorder(
                                            assetId == primary
                                                ? Color.accentColor
                                                : Color.secondary.opacity(0.3),
                                            lineWidth: assetId == primary ? 2 : 1)
                                }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(String(localized:
                                    "Branch from this result")) {
                                    model.canvasBranchFromResult(
                                        gen, assetID: assetId)
                                }
                            }
                        }
                    }
                }
            }
            .padding(10)
            .background(
                Color(nsColor: .windowBackgroundColor),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.25))
            }
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        }
        .frame(width: stripSize.width, height: stripSize.height)
        .frame(width: viewport.width, height: viewport.height)
        .position(x: x + stripSize.width / 2, y: y + stripSize.height / 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    background(proxy.size)
                    edgesLayer(proxy.size)
                    ForEach(onScreenNodes(proxy.size)) { node in
                        CanvasNodeView(model: model, node: node)
                            .scaleEffect(model.canvasZoom, anchor: .topLeading)
                            .offset(x: model.canvasScreenPoint(
                                forWorld: node.position).x,
                                    y: model.canvasScreenPoint(
                                        forWorld: node.position).y)
                    }
                    if let draft = model.canvasConnecting {
                        connectingLine(from: draft)
                    }
                    if blankCanvasInteraction.nodePickerScreenLocation != nil,
                       model.canvasConnectionDrop == nil {
                        nodePickerOverlay(proxy.size)
                            .zIndex(CanvasGeometry.overlayZIndex(.nodePicker))
                    }
                    if let selected = selectedGenerationNode {
                        if model.canvasGenerationResults(
                            selected.gen).count > 1 {
                            generationVariantsOverlay(
                                proxy.size, node: selected.node,
                                gen: selected.gen)
                                .zIndex(CanvasGeometry.overlayZIndex(
                                    .variants(selected.node.id)))
                        }
                        generationPanelOverlay(proxy.size, node: selected.node,
                                               gen: selected.gen)
                            .zIndex(CanvasGeometry.overlayZIndex(
                                .generationPanel(selected.node.id)))
                    }
                    if model.canvasConnectionDrop != nil {
                        connectionListOverlay(proxy.size)
                            .zIndex(CanvasGeometry.overlayZIndex(
                                .connectionList))
                    }
                }
                .coordinateSpace(.named("canvas"))
                .dropDestination(for: URL.self) { urls, _ in
                    guard !urls.isEmpty else { return false }
                    let job = model.importFiles(urls, placement: "copy")
                    Task { @MainActor in
                        let ids = await model.importedAssets(urls, job: job)
                        for id in ids.compactMap({ $0 }) {
                            model.addCanvasNode(kind: .asset, target: id,
                                                at: model.canvasWorldPoint(
                                                    forScreen: CGPoint(
                                                        x: model.canvasViewportSize.width / 2,
                                                        y: model.canvasViewportSize.height / 2)))
                        }
                    }
                    return true
                }
                .gesture(MagnifyGesture()
                    .onChanged { value in
                        if pinch == nil {
                            pinch = (model.canvasZoom, model.canvasOffset,
                                     value.startLocation)
                        }
                        guard let start = pinch else { return }
                        let world = CGPoint(
                            x: (start.location.x - start.offset.x) / start.zoom,
                            y: (start.location.y - start.offset.y) / start.zoom)
                        let zoom = min(2.5, max(0.1,
                            start.zoom * value.magnification))
                        model.canvasZoom = zoom
                        model.canvasOffset = CGPoint(
                            x: start.location.x - world.x * zoom,
                            y: start.location.y - world.y * zoom)
                    }
                    .onEnded { _ in
                        pinch = nil
                        model.persistCanvas()
                    })
                .overlay(alignment: .bottomLeading) {
                    if visibleNodes.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "Empty canvas"))
                                .font(.headline)
                            Text(String(localized: "Double-click to choose a node, or use the toolbar above."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .background(Color(nsColor: .controlBackgroundColor),
                                    in: RoundedRectangle(cornerRadius: 12,
                                                        style: .continuous))
                        .padding(12)
                        .allowsHitTesting(false)
                    }
                }
                .onAppear {
                    model.canvasViewportSize = proxy.size
                    model.loadCanvas()
                }
                .onChange(of: proxy.size) { _, newSize in
                    model.canvasViewportSize = newSize
                }
                // Card positions are user intent: an async result or
                // asset reload only changes a card's display size, never
                // the place the user put it.
            }
        }
        .sheet(isPresented: $showAssetPicker) {
            CanvasAssetPicker(model: model, isPresented: $showAssetPicker)
        }
    }

    private func centerWorld() -> CGPoint {
        model.canvasWorldPoint(forScreen: CGPoint(
            x: model.canvasViewportSize.width / 2,
            y: model.canvasViewportSize.height / 2))
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text(String(localized: "Create"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(nodeChoices, id: \.id) { choice in
                Button {
                    model.addCanvasNode(kind: choice.kind, target: choice.target,
                                        at: centerWorld())
                } label: {
                    Label(choice.title, systemImage: choice.symbol)
                }
                .buttonStyle(.bordered)
            }
            // Keep the divider from stretching the toolbar vertically.
            Divider().frame(height: 18)
            Button {
                showAssetPicker = true
            } label: {
                Label(String(localized: "Assets"), systemImage: "photo.on.rectangle")
            }
            .buttonStyle(.bordered)
            Button {
                importFiles()
            } label: {
                Label(String(localized: "Import"), systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
            if !hiddenGenerationNodes.isEmpty {
                Menu {
                    ForEach(hiddenGenerationNodes) { node in
                        Button {
                            model.restoreCanvasNode(node.id)
                        } label: {
                            Label(model.canvasGenerateNode(node.generateNodeId ?? "")
                                    .map { AppModel.atlasTargetTitle($0.target) }
                                    ?? String(localized: "Generation"),
                                  systemImage: "eye")
                        }
                    }
                } label: {
                    Label(String(localized: "Hidden: \(hiddenGenerationNodes.count)"),
                          systemImage: "eye.slash")
                }
                .menuStyle(.borderlessButton)
                .help(String(localized: "Restore hidden generation nodes"))
            }
            if model.canvasSelected.count > 1 {
                Menu {
                    ForEach(CanvasAlignMode.allCases, id: \.self) { mode in
                        Button(alignModeTitle(mode)) {
                            model.alignCanvasSelection(mode)
                        }
                    }
                } label: {
                    Label(String(localized: "Align"),
                          systemImage: "align.horizontal.left")
                }
                .menuStyle(.borderlessButton)
                .help(String(localized: "Align selected cards"))
            }
            Button {
                marqueeMode.toggle()
            } label: {
                Label(String(localized: "Select"),
                      systemImage: "square.dashed")
            }
            .buttonStyle(.borderedProminent)
            .tint(marqueeMode ? Color.accentColor : nil)
            .help(String(localized: "Marquee select (Shift-drag)"))
            Spacer()
            Button("−") { model.setCanvasZoom(model.canvasZoom / 1.25) }
                .buttonStyle(.bordered)
            Text("\(Int(model.canvasZoom * 100))%")
                .font(.caption.monospacedDigit())
                .frame(minWidth: 44)
            Button("+") { model.setCanvasZoom(model.canvasZoom * 1.25) }
                .buttonStyle(.bordered)
            Button(String(localized: "Fit")) {
                model.fitCanvas()
            }
            .buttonStyle(.bordered)
        }
        .padding(10)
        // Do not let the toolbar fill the canvas and center its controls.
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func importFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie, .audio]
        guard panel.runModal() == .OK else { return }
        let files = panel.urls
        let job = model.importFiles(files, placement: "copy")
        Task { @MainActor in
            let ids = await model.importedAssets(files, job: job)
            for id in ids.compactMap({ $0 }) {
                model.addCanvasNode(kind: .asset, target: id,
                                    at: model.canvasWorldPoint(
                                        forScreen: CGPoint(
                                            x: model.canvasViewportSize.width / 2,
                                            y: model.canvasViewportSize.height / 2)))
            }
        }
    }

    private func background(_ size: CGSize) -> some View {
        Rectangle()
            .fill(Color(nsColor: .windowBackgroundColor))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4,
                            coordinateSpace: .named("canvas"))
                    .onChanged { value in
                        let shift = marqueeMode
                            || NSEvent.modifierFlags.contains(.shift)
                        if panStart == nil && marqueeStart == nil {
                            if shift {
                                marqueeStart = value.startLocation
                            } else {
                                panStart = model.canvasPanStartOffset()
                            }
                        }
                        if marqueeStart != nil {
                            marqueeCurrent = value.location
                        } else if let start = panStart {
                            model.canvasOffset = CGPoint(
                                x: start.x + value.translation.width,
                                y: start.y + value.translation.height)
                        }
                    }
                    .onEnded { value in
                        if let start = marqueeStart {
                            let rect = CanvasGeometry.marqueeRect(
                                from: start, to: value.location)
                            let hits = CanvasGeometry.nodesInMarquee(
                                rect,
                                rects: visibleNodes.map {
                                    (id: $0.id, rect: nodeRect($0))
                                })
                            model.canvasSelected =
                                NSEvent.modifierFlags.contains(.option)
                                ? model.canvasSelected.union(hits) : hits
                            marqueeStart = nil
                            marqueeCurrent = nil
                        } else {
                            panStart = nil
                        }
                        model.persistCanvas()
                    }
            )
            // One tap handler, no count:1/count:2 pair: pairing them
            // makes SwiftUI wait out the double-tap window before the
            // single tap fires, so deselection (and re-selection)
            // lagged. A tap clears the selection at once; a second
            // tap soon after opens the node picker instead.
            .onTapGesture { location in
                let now = Date()
                let isDoubleTap = lastBlankTapAt.map {
                    now.timeIntervalSince($0) < 0.35
                } ?? false
                lastBlankTapAt = now
                if isDoubleTap {
                    blankCanvasInteraction.doubleClick(
                        screenLocation: location,
                        worldLocation: model.canvasWorldPoint(
                            forScreen: location))
                    nodePickerFocused = true
                } else {
                    model.canvasSelected = []
                }
            }
            .overlay {
                Canvas { context, _ in
                    var spacing = 24 * model.canvasZoom
                while spacing < 12 { spacing *= 2 }
                while spacing > 48 { spacing /= 2 }
                    let ox = model.canvasOffset.x.truncatingRemainder(
                        dividingBy: spacing)
                    let oy = model.canvasOffset.y.truncatingRemainder(
                        dividingBy: spacing)
                    var x = ox
                    var dots = Path()
                    while x < size.width {
                        var y = oy
                        while y < size.height {
                            dots.addRect(CGRect(x: x, y: y,
                                                width: 1.5, height: 1.5))
                            y += spacing
                        }
                        x += spacing
                    }
                    context.fill(dots,
                                 with: .color(.secondary.opacity(0.25)))
                }
                .allowsHitTesting(false)
            }
            .overlay {
                if let start = marqueeStart, let current = marqueeCurrent {
                    Canvas { context, _ in
                        let rect = CanvasGeometry.marqueeRect(
                            from: start, to: current)
                        let path = Path(rect)
                        context.fill(path,
                                     with: .color(Color.accentColor.opacity(0.12)))
                        context.stroke(path, with: .color(Color.accentColor),
                                       lineWidth: 1)
                    }
                    .allowsHitTesting(false)
                }
            }
    }

    private func alignModeTitle(_ mode: CanvasAlignMode) -> String {
        switch mode {
        case .left: return String(localized: "Align Left")
        case .centerX: return String(localized: "Center Horizontally")
        case .right: return String(localized: "Align Right")
        case .top: return String(localized: "Align Top")
        case .middleY: return String(localized: "Center Vertically")
        case .bottom: return String(localized: "Align Bottom")
        }
    }

    private func nodeRect(_ node: CanvasNode) -> CGRect {
        model.nodeScreenRect(node)
    }

    private func edgesLayer(_ size: CGSize) -> some View {
        Canvas { context, _ in
            let viewport = CGRect(origin: .zero, size: size)
            let visibleByID = Dictionary(uniqueKeysWithValues:
                model.canvasVisibleNodes.map { ($0.id, $0) })
            for edge in model.canvasVisibleEdges {
                guard let from = visibleByID[edge.from],
                      let to = visibleByID[edge.to] else { continue }
                let a = nodeRect(from)
                let b = nodeRect(to)
                guard CanvasGeometry.edgeVisible(from: a, to: b,
                                                 viewport: viewport)
                else { continue }
                let start = CGPoint(x: a.maxX, y: a.midY)
                let end = CGPoint(x: b.minX, y: b.midY)
                var path = Path()
                let bend = max(40, abs(end.x - start.x) * 0.4)
                path.move(to: start)
                path.addCurve(to: end,
                              control1: CGPoint(x: start.x + bend, y: start.y),
                              control2: CGPoint(x: end.x - bend, y: end.y))
                context.stroke(path, with: .color(
                    model.canvasSelected.contains(to.id)
                        ? .accentColor : .secondary),
                    lineWidth: 1.5)
                let label = edge.role.capitalized
                context.draw(
                    Text(label).font(.caption2),
                    at: CGPoint(x: (start.x + end.x) / 2,
                                y: (start.y + end.y) / 2 - 10),
                    anchor: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private func connectingLine(from draft: CanvasConnectionDraft) -> some View {
        Canvas { context, _ in
            guard let node = model.canvasNode(id: draft.from) else { return }
            let rect = nodeRect(node)
            let start = CGPoint(x: rect.maxX, y: rect.midY)
            var path = Path()
            path.move(to: start)
            path.addLine(to: draft.current)
            context.stroke(path, with: .color(.accentColor),
                           style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

// MARK: - Node card

private struct CanvasNodeView: View {
    @Bindable var model: AppModel
    let node: CanvasNode
    @State private var dragStart: CGPoint?
    @State private var pinDragging = false
    @State private var confirmDeleteGeneration = false

    private var selected: Bool { model.canvasSelected.contains(node.id) }
    private var displaySize: CGSize { model.canvasDisplaySize(for: node) }
    /// A press this close to the output pin (screen points) starts a
    /// connection, not a node drag. One gesture decides by start
    /// location: the pin's own highPriorityGesture never beat the
    /// card's drag, so every pull just moved the node.
    private func dragKind(at point: CGPoint) -> CanvasDragKind {
        let pin = CanvasGeometry.connectionStart(
            position: node.position, size: displaySize,
            zoom: model.canvasZoom, offset: model.canvasOffset)
        return CanvasHitRules.dragKind(start: point,
                                       pins: [(id: node.id, center: pin)])
    }
    /// While a pin is pulled, candidates are the recommendation: lit
    /// up, the rest dimmed, so the drop target is obvious before it lands.
    private var isConnectionSource: Bool {
        model.canvasConnecting?.from == node.id
    }
    private var isConnectionCandidate: Bool {
        model.canvasConnectionCandidates.contains(node.id)
    }
    private var isConnectionHovered: Bool {
        model.canvasConnectionHoveredID == node.id
    }

    var body: some View {
        Group {
            switch node.kind {
            case .asset:
                if let assetId = node.assetId, let asset = model.asset(id: assetId) {
                    CanvasAssetNode(model: model, node: node, asset: asset)
                } else {
                    CanvasMissingNode(model: model, node: node)
                }
            case .prompt:
                if let assetId = node.assetId, let asset = model.asset(id: assetId) {
                    CanvasPromptNode(model: model, node: node, asset: asset)
                } else {
                    CanvasMissingNode(model: model, node: node)
                }
            case .generation:
                if let genId = node.generateNodeId,
                   let gen = model.canvasGenerateNode(genId) {
                    CanvasGenerationNode(model: model, node: node, gen: gen)
                } else {
                    CanvasMissingNode(model: model, node: node)
                }
            case .group:
                CanvasGroupNode(model: model, node: node)
            }
        }
        .frame(width: displaySize.width, height: displaySize.height)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isConnectionCandidate ? Color.accentColor.opacity(0.12)
                       : selected ? Color.accentColor.opacity(0.08)
                               : Color(nsColor: .controlBackgroundColor))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isConnectionHovered || isConnectionCandidate
                               || selected ? Color.accentColor
                                           : Color.secondary.opacity(0.35),
                              lineWidth: isConnectionHovered ? 3
                                     : isConnectionCandidate || selected ? 2 : 1)
        }
        .opacity(model.canvasConnecting != nil && !isConnectionSource
                 && !isConnectionCandidate ? 0.45 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.snappy(duration: 0.2), value: displaySize)
        // A single tap only: pairing it with a count:2 handler made
        // SwiftUI wait out the double-tap window before selection
        // landed, so the prompt panel trailed the click. The panel
        // follows selection alone, so no double tap is needed.
        .onTapGesture {
            if let draft = model.canvasConnecting, draft.from != node.id {
                if isConnectionCandidate {
                    model.connectCanvas(from: draft.from, to: node.id)
                    model.canvasConnecting = nil
                }
            } else {
                let additive = model.canvasSelectionAdditive(
                    flags: NSEvent.modifierFlags)
                model.selectCanvasNode(node.id, additive: additive)
                if node.kind == .generation {
                    model.canvasInspectorOpen = true
                }
            }
        }
        .gesture(
            // Keep the gesture in a stable space while the node moves.
            DragGesture(minimumDistance: 4, coordinateSpace: .named("canvas"))
                .onChanged { value in
                    if dragStart == nil && !pinDragging {
                        if case .pin = dragKind(at: value.startLocation) {
                            pinDragging = true
                            model.beginCanvasConnection(from: node,
                                                        at: value.location)
                        } else {
                            dragStart = model.beginCanvasNodeDrag(node.id)
                        }
                    }
                    if pinDragging {
                        model.updateCanvasConnection(to: value.location)
                    } else if let start = dragStart {
                        model.moveCanvasNode(
                            node.id,
                            to: CGPoint(
                                x: start.x + value.translation.width / max(0.1, model.canvasZoom),
                                y: start.y + value.translation.height / max(0.1, model.canvasZoom)),
                            shouldAdoptExternal: false)
                    }
                }
                .onEnded { value in
                    if pinDragging {
                        pinDragging = false
                        model.finishCanvasConnection(at: value.location)
                    } else if let start = dragStart {
                        model.moveCanvasNode(
                            node.id,
                            to: CGPoint(
                                x: start.x + value.translation.width / max(0.1, model.canvasZoom),
                                y: start.y + value.translation.height / max(0.1, model.canvasZoom)))
                        model.canvasCommitEdit()
                    }
                    dragStart = nil
                    model.persistCanvas()
                }
        )
        .overlay(alignment: .leading) {
            Circle()
                .fill(isConnectionHovered ? Color.white
                      : isConnectionCandidate ? Color.accentColor
                      : Color.accentColor.opacity(0.25))
                .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                .frame(width: 16, height: 16)
                .offset(x: -8)
        }
        .overlay(alignment: .trailing) {
            Circle()
                .fill(model.canvasConnecting?.from == node.id
                      ? Color.white : Color.accentColor)
                .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                .frame(width: 16, height: 16)
                .allowsHitTesting(false)
        }
        .contextMenu {
            Button(String(localized: "Connect From Here")) {
                let pin = CanvasGeometry.connectionStart(
                    position: node.position, size: displaySize,
                    zoom: model.canvasZoom, offset: model.canvasOffset)
                model.canvasConnectionDrop = CanvasConnectionDrop(
                    from: node.id, at: pin)
            }
            Button(node.kind == .generation
                   ? String(localized: "Hide from Canvas")
                   : String(localized: "Remove from Canvas")) {
                model.removeCanvasNode(node.id)
            }
            if node.kind == .generation {
                Divider()
                Button(String(localized: "Delete Generation from Project…"),
                       role: .destructive) {
                    confirmDeleteGeneration = true
                }
            }
        }
        .alert(String(localized: "Delete generation from project?"),
               isPresented: $confirmDeleteGeneration) {
            Button(String(localized: "Cancel"), role: .cancel) {}
            Button(String(localized: "Delete Generation"), role: .destructive) {
                guard let generationID = node.generateNodeId else { return }
                model.deleteCanvasGeneration(generationID)
            }
        } message: {
            Text(String(localized: "This removes the generation node from project data. Prompt and media assets are kept."))
        }
    }
}

private struct CanvasMissingNode: View {
    @Bindable var model: AppModel
    let node: CanvasNode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Missing"))
                .font(.headline)
            Text(node.id)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct CanvasAssetNode: View {
    @Bindable var model: AppModel
    let node: CanvasNode
    let asset: AssetDTO
    @State private var thumb: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: asset.kind == "image" ? "photo"
                              : asset.kind == "video" ? "film"
                              : asset.kind == "audio" ? "waveform"
                              : "doc.text")
                Text(asset.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Button("×") { model.removeCanvasNode(node.id) }
                    .buttonStyle(.plain)
            }
            if asset.linked, let state = asset.linkState, state != "ok" {
                HStack(spacing: 6) {
                    Text(String(localized: "Link \(state)"))
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Button(String(localized: "Repair link")) {
                        model.refreshCanvasAssetLink(asset.id)
                    }
                    .font(.caption2)
                    .buttonStyle(.borderless)
                }
            }
            if asset.missing != nil {
                Text(String(localized: "Missing"))
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
            if let stale = asset.stale, stale != "fresh", stale != "unknown" {
                Text(String(localized: "Stale: \(stale)"))
                    .font(.caption2)
                    .foregroundStyle(.yellow)
            }
            if asset.kind == "image", let thumb {
                Image(decorative: thumb, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 76)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Text(asset.kind.capitalized)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(asset.id)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(10)
        // Reload the Core-rendered look whenever the DTO changes. In
        // particular, compositions and adjustments are not just their path.
        .task(id: asset) {
            guard asset.kind == "image",
                  let core = model.core, let project = model.projectId else {
                thumb = nil
                return
            }
            let id = asset.id
            thumb = await model.canvasThumbnail(id, maxPixels: 240)
        }
    }
}

private struct CanvasPromptNode: View {
    @Bindable var model: AppModel
    let node: CanvasNode
    let asset: AssetDTO
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "text.quote")
                Text(String(localized: "Prompt"))
                    .font(.headline)
                Spacer()
                Button("×") { model.removeCanvasNode(node.id) }
                    .buttonStyle(.plain)
            }
            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text(String(localized: "Type a prompt…"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(4)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $draft)
                    .font(.caption)
                    .frame(maxHeight: .infinity)
                    .scrollContentBackground(.hidden)
            }
            .onChange(of: draft) { _, newValue in
                if newValue != asset.text,
                   let core = model.core,
                   let projectId = model.projectId {
                    let r = core.setPromptText(
                        project: projectId, asset: asset.id, text: newValue)
                    if !r.ok { model.flash(r.message, level: .error) }
                    model.reloadAssets()
                }
            }
        }
        .padding(10)
        .task(id: asset.id) { draft = asset.text ?? "" }
        .onChange(of: asset.text) { _, newValue in
            draft = newValue ?? ""
        }
    }
}

private struct CanvasGenerationNode: View {
    @Bindable var model: AppModel
    let node: CanvasNode
    let gen: GenerateNodeDTO

    var body: some View {
        ZStack {
            if let made = model.canvasGenerationDisplayAsset(gen) {
                CanvasPreviewThumb(model: model, assetId: made)
            } else {
                defaultPoster
            }
            if let progress = model.canvasGenerationProgress(gen) {
                Color.black.opacity(0.25)
                VStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.large)
                    Text("\(Int(progress * 100))%")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                VStack {
                    Spacer()
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .frame(maxWidth: .infinity)
                }
            }
            VStack {
                HStack {
                    Spacer()
                    Button("×") { model.removeCanvasNode(node.id) }
                        .buttonStyle(.plain)
                        .padding(6)
                }
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// The default poster filling an unmade generation node: a soft
    /// gradient with the target's glyph, so the card reads as a picture
    /// waiting to be made.
    private var defaultPoster: some View {
        ZStack {
            LinearGradient(
                colors: [Color.indigo.opacity(0.55),
                         Color.teal.opacity(0.45),
                         Color.purple.opacity(0.35)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 8) {
                Image(systemName: AppModel.atlasTargetSymbol(gen.target))
                    .font(.system(size: 36, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                Text(gen.target == "image"
                    ? String(localized: "Empty image node")
                    : gen.target == "video"
                        ? String(localized: "Empty video node")
                        : String(localized: "Empty audio node"))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct CanvasGroupNode: View {
    @Bindable var model: AppModel
    let node: CanvasNode
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("", text: $draft, onCommit: {
                    model.updateCanvasNodeTitle(node.id, draft)
                })
                    .textFieldStyle(.plain)
                    .font(.headline)
                Spacer()
                Button("×") { model.removeCanvasNode(node.id) }
                    .buttonStyle(.plain)
            }
            Text(String(localized: "Group"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .task(id: node.id) { draft = node.title }
        .onChange(of: node.title) { _, newTitle in
            draft = newTitle
        }
    }
}

private struct CanvasGenerationInspector: View {
    @Bindable var model: AppModel
    let gen: GenerateNodeDTO

    @State private var localModel = ""
    @State private var widthText = ""
    @State private var heightText = ""
    @State private var secondsText = ""
    @State private var seedText = ""
    @State private var preference = "balanced"
    @State private var keyframes = ""
    @State private var promptEditor = CanvasPromptEditorState()
    @FocusState private var promptFocused: Bool
    @State private var selectedFunction = "text"
    /// "follow", a CanvasGraph.CanvasNodeAspect ratio label, or nil (custom).
    @State private var selectedRatioLabel: String? = "follow"
    /// "480", "720", "1k", "1.5k", "2k", or "original" (follow the first
    /// reference).
    @State private var selectedTier = "original"
    @State private var transparentOn = false
    @State private var batchCount = 1
    @State private var countText = ""
    @State private var draggingRef: Int?
    @State private var showRefPicker = false
    @State private var showSettingsPopover = false

    private var isImage: Bool { gen.target == "image" }
    private var isVideo: Bool { gen.target == "video" }
    private var modelDisplayName: String {
        gen.model.isEmpty ? String(localized: "Auto")
                          : model.modelName(gen.model)
    }

    private var functionOptions: [(id: String, title: String)] {
        [("text", String(localized: "Text to Image")),
         ("multi", String(localized: "Multi-image Edit")),
         ("inpaint", String(localized: "Inpaint")),
         ("outpaint", String(localized: "Outpaint"))]
    }

    private func setExtra(_ values: [String: Any]) {
        model.setCanvasGeneration(gen.id, ["extra": values])
    }

    private func selectFunction(_ id: String) {
        selectedFunction = id
        setExtra(["function": id,
                  "mode": id == "text" ? "generate" : "edit"])
    }

    private func selectRatio(_ label: String) {
        selectedRatioLabel = label
        if label == "follow" {
            model.setCanvasGeneration(gen.id, ["width": 0, "height": 0])
            return
        }
        guard let entry = CanvasGraph.CanvasNodeAspect.ratios.first(
            where: { $0.label == label }) else { return }
        var tier = selectedTier
        if tier == "original" {
            tier = "1k"
            selectedTier = tier
        }
        guard let dims = CanvasGraph.CanvasNodeAspect.dimensions(
            ratio: (entry.width, entry.height), tier: tier) else { return }
        model.setCanvasGeneration(gen.id,
                                  ["width": dims.width, "height": dims.height])
    }

    private func selectTier(_ tier: String) {
        selectedTier = tier
        if tier == "original" {
            selectedRatioLabel = "follow"
            model.setCanvasGeneration(gen.id, ["width": 0, "height": 0])
            return
        }
        guard let label = selectedRatioLabel, label != "follow",
              let entry = CanvasGraph.CanvasNodeAspect.ratios.first(
                  where: { $0.label == label }),
              let dims = CanvasGraph.CanvasNodeAspect.dimensions(
                  ratio: (entry.width, entry.height), tier: tier) else { return }
        model.setCanvasGeneration(gen.id,
                                  ["width": dims.width, "height": dims.height])
    }

    private func setBatch(_ count: Int) {
        let clamped = min(9, max(1, count))
        batchCount = clamped
        countText = String(clamped)
        setExtra(["batch": clamped])
    }

    private func commitCountText() {
        if let count = Int(countText) { setBatch(count) }
        else { countText = String(batchCount) }
    }

    private func syncAspectAndExtras(from oldGen: GenerateNodeDTO,
                                     to newGen: GenerateNodeDTO) {
        if oldGen.extra?.function != newGen.extra?.function
            || oldGen.refs != newGen.refs {
            selectedFunction = newGen.extra?.function
                ?? (!isImage || newGen.refs.isEmpty ? "text" : "multi")
        }
        if oldGen.extra?.transparent != newGen.extra?.transparent {
            transparentOn = newGen.extra?.transparent == true
        }
        if oldGen.extra?.batch != newGen.extra?.batch {
            batchCount = newGen.extra?.batch ?? 1
            countText = String(batchCount)
        }
        if oldGen.width != newGen.width || oldGen.height != newGen.height {
            if newGen.width <= 0 || newGen.height <= 0 {
                selectedRatioLabel = "follow"
                selectedTier = "original"
            } else if let ratio = CanvasGraph.CanvasNodeAspect.ratio(
                forWidth: newGen.width, height: newGen.height),
                let entry = CanvasGraph.CanvasNodeAspect.ratios.first(
                    where: { $0.width == ratio.0 && $0.height == ratio.1 }) {
                selectedRatioLabel = entry.label
                selectedTier = CanvasGraph.CanvasNodeAspect.tier(
                    forLongestSide: max(newGen.width, newGen.height))
            } else {
                selectedRatioLabel = nil
                selectedTier = CanvasGraph.CanvasNodeAspect.tier(
                    forLongestSide: max(newGen.width, newGen.height))
            }
        }
    }

    private func settingChip(title: String, selected: Bool,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(selected
                    ? Color.accentColor.opacity(0.18)
                    : Color.secondary.opacity(0.08)))
                .overlay(Capsule().strokeBorder(selected
                    ? Color.accentColor : Color.secondary.opacity(0.3)))
        }
        .buttonStyle(.plain)
        .disabled(frozen)
    }

    /// Locked only while a run is in flight: once made, a node may be
    /// edited and run again, so `started` alone does not freeze it.
    private var frozen: Bool {
        model.canvasGenerationProgress(currentGeneration) != nil
    }

    private var currentGeneration: GenerateNodeDTO {
        model.canvasGenerateNode(gen.id) ?? gen
    }

    private var promptDraft: String { promptEditor.draft }
    private var acknowledgedPrompt: CanvasPromptEdit.Snapshot? {
        promptEditor.acknowledged
    }
    private var promptBinding: Binding<String> {
        Binding(
            get: { promptEditor.draft },
            set: { promptEditor.edit(to: $0) })
    }

    /// ⌘V in the prompt field: a picture or file on the pasteboard
    /// becomes a reference; plain words fall through to the editor.
    private func handlePromptPaste() -> KeyPress.Result {
        model.pasteCanvasGenerationReference(gen.id) ? .handled : .ignored
    }

    private func promptSnapshot(
        for generation: GenerateNodeDTO
    ) -> CanvasPromptEdit.Snapshot {
        guard let promptID = generation.prompt else {
            return CanvasPromptEdit.Snapshot(promptID: nil, text: "")
        }
        return CanvasPromptEdit.Snapshot(
            promptID: promptID, text: model.asset(id: promptID)?.text)
    }

    private func adoptPromptSnapshot(_ snapshot: CanvasPromptEdit.Snapshot) {
        promptEditor.load(snapshot)
    }

    /// A model refresh never overwrites an active or unsaved local draft.
    /// The next commit re-reads Core and either saves that draft or latches a
    /// conflict for explicit recovery.
    private func syncPromptFromModel() {
        guard promptEditor.conflict == nil else { return }
        guard let acknowledged = acknowledgedPrompt else {
            adoptPromptSnapshot(promptSnapshot(for: currentGeneration))
            return
        }
        let hasUnsavedDraft = acknowledged.text.map {
            promptEditor.draft != $0
        } ?? false
        if promptFocused || hasUnsavedDraft {
            return
        }
        let snapshot = promptSnapshot(for: currentGeneration)
        guard snapshot.text != nil else { return }
        adoptPromptSnapshot(snapshot)
    }

    /// Commit on focus loss or Run, rather than writing every keystroke. This
    /// keeps rapid typing in one local draft and makes a failed first link
    /// retryable without creating another prompt asset.
    @discardableResult
    private func commitPromptDraft() -> Bool {
        guard !frozen else { return true }
        // No acknowledgement yet, or its text was not read when the
        // inspector first loaded: refresh Core's state synchronously
        // and acknowledge it, keeping the draft. syncPromptFromModel
        // refuses while the field is focused, so without this a Run
        // click (which happens while focused) could never commit on
        // its first attempt.
        if acknowledgedPrompt?.text == nil {
            model.reloadAssets(force: true)
            let snapshot = promptSnapshot(for: currentGeneration)
            if snapshot.text != nil { promptEditor.acknowledge(snapshot) }
        }
        // A single attempt can race an asset read (the snapshot's text
        // not yet loaded, or a revision bump mid-commit): sync and
        // retry once before giving up, so a click on Run starts.
        for attempt in 0..<2 {
            guard let acknowledged = acknowledgedPrompt,
                  let expectedText = acknowledged.text else {
                syncPromptFromModel()
                if attempt == 0 { continue }
                model.flash(String(localized: "Prompt snapshot not ready — try again."),
                            level: .warning)
                return false
            }
            switch model.setCanvasGenerationPrompt(
                gen.id, promptDraft,
                expectedPromptID: acknowledged.promptID,
                expectedText: expectedText) {
            case .saved(let snapshot):
                guard snapshot.text != nil else { return false }
                adoptPromptSnapshot(snapshot)
                return true
            case .conflict(let conflict):
                // Prompts live inside their node: the draft wins. Retry
                // once against the fresh snapshot instead of asking.
                guard let node = conflict.node, let text = node.text,
                      attempt == 0 else { return false }
                switch model.setCanvasGenerationPrompt(
                    gen.id, promptDraft,
                    expectedPromptID: node.promptID,
                    expectedText: text) {
                case .saved(let snapshot):
                    guard snapshot.text != nil else { return false }
                    adoptPromptSnapshot(snapshot)
                    return true
                default:
                    return false
                }
            case .failed:
                syncPromptFromModel()
                if attempt == 1 {
                    model.flash(String(localized: "Prompt not saved — try again."),
                                level: .warning)
                    return false
                }
            }
        }
        return false
    }

    /// The prompt input field, kept apart so the body type-checks
    /// quickly: placeholder, editor, and the ⌘V paste interception.
    private var promptField: some View {
        ZStack(alignment: .topLeading) {
            // Once the field is being entered -- focused, or already
            // holding words -- the hint is gone: it only guides an
            // untouched, unfocused field.
            if promptDraft.isEmpty && !promptFocused {
                Text(isImage
                    ? String(localized: "Describe the picture to generate…")
                    : String(localized: "Type a prompt…"))
                    .font(.body)
                    .foregroundStyle(.tertiary)
                    .padding(8)
                    .allowsHitTesting(false)
            }
            TextEditor(text: promptBinding)
                .font(.body)
                .frame(minHeight: 80, maxHeight: .infinity)
                .scrollContentBackground(.hidden)
                .focused($promptFocused)
                // The editor's own inset is smaller than the placeholder's
                // 8pt: pad it up so the cursor's vertical centre sits on
                // the placeholder text's horizontal midline, instead of
                // moving the placeholder -- and a touch left, so the
                // cursor never covers the placeholder's first glyph.
                .padding(.horizontal, 4)
                .padding(.top, 8)
                .onKeyPress(KeyEquivalent("v"), phases: .down) { press in
                    press.modifiers.contains(.command)
                        ? handlePromptPaste() : .ignored
                }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.06)))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.25))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var modelOptions: [CatalogModel] {
        let wanted: Set<String>
        switch gen.target {
        case "image": wanted = ["text-to-image", "image-edit"]
        case "video": wanted = ["text-to-video", "image-to-video",
                                "reference-to-video"]
        case "audio": wanted = ["text-to-audio", "text-to-speech"]
        default: wanted = []
        }
        return model.catalog.filter { m in
            m.capabilities.contains(where: wanted.contains)
        }
    }

    /// Keyframes and references are model capabilities, not a toggle:
    /// FL2VA reads its first/last picture, Ref2VA reads the row as
    /// references. Auto with references also picks a reference model.
    /// The model that will actually run when this node is started.
    private var effectiveModelID: String {
        CanvasGenerationIntent.effectiveModel(
            explicitModel: localModel,
            autoPick: model.autoPick("edit", .video),
            target: gen.target,
            hasRefs: !gen.refs.isEmpty)
    }

    private var effectiveCatalogModel: CatalogModel? {
        model.catalog.first { $0.id == effectiveModelID }
    }

    private var modelMenuTitle: String {
        if localModel.isEmpty, let m = effectiveCatalogModel {
            return String(format: String(localized: "Auto · %@"), m.name)
        }
        return modelDisplayName
    }

    private var effectiveCostSummary: String? {
        guard let m = effectiveCatalogModel else { return nil }
        var parts: [String] = []
        if let steps = m.steps?[preference] {
            parts.append(String(format: String(localized: "%d steps"), steps))
        }
        if m.diskGb > 0 {
            parts.append(String(format: "%.0f GB", m.diskGb))
        }
        if m.minRamGb > 0 {
            parts.append(String(format: String(localized: "≥%d GB RAM"),
                                m.minRamGb))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var intentIssues: [CanvasIntentIssue] {
        let availability = Dictionary(uniqueKeysWithValues: gen.refs.map {
            ($0, model.canvasAssetAvailability($0))
        })
        return model.canvasGenerationIntent(gen)
            .issues(availability: availability)
    }

    private var intentIssueMessage: String {
        guard let code = intentIssues.first?.code else { return "" }
        switch code {
        case "too-many-keyframes":
            return String(localized: "Too many keyframe pictures for this model")
        case "keyframe-not-image":
            return String(localized: "Keyframes must be pictures")
        case "unavailable-reference":
            return String(localized: "A linked reference is missing or modified")
        default:
            return String(localized: "This reference type is not supported by the model")
        }
    }

    private var videoMode: String {
        if localModel.isEmpty {
            return gen.refs.isEmpty ? "keyframes" : "reference"
        }
        let caps = model.catalog.first { $0.id == localModel }?.capabilities ?? []
        let slots = CanvasGraph.generationSlots(
            target: gen.target, modelCapabilities: caps,
            keyframes: keyframes)
        return slots.mode == .referenceToVideo ? "reference" : "keyframes"
    }

    private func selectVideoMode(_ mode: String) {
        let installed = model.modelOptions(for: .video)
        func cap(_ id: String, _ name: String) -> Bool {
            model.catalog.first { $0.id == id }?.capabilities.contains(name)
                == true
        }
        let chosen: String
        if mode == "reference" {
            chosen = installed.first { cap($0.model, "reference-to-video") }?.model
                ?? "minimax-h3-ref2va"
        } else {
            chosen = installed.first { option in
                model.catalog.first { $0.id == option.model }?.lastFrame == true
            }?.model ?? installed.first { cap($0.model, "image-to-video") }?.model
                ?? "minimax-h3-fl2va"
        }
        localModel = chosen
        model.setCanvasGeneration(gen.id, ["model": chosen])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            referencesSection
            if !intentIssues.isEmpty {
                Text(intentIssueMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            promptField
                .disabled(frozen)
            bottomBar
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .sheet(isPresented: $showRefPicker) {
            CanvasRefPicker(model: model, generationID: gen.id,
                            isPresented: $showRefPicker)
        }
        .task(id: gen.id) { loadFields(gen) }
        .onChange(of: gen) { oldGen, newGen in
            syncFields(from: oldGen, to: newGen)
            syncAspectAndExtras(from: oldGen, to: newGen)
            syncPromptFromModel()
        }
        .onChange(of: model.assets) { _, _ in syncPromptFromModel() }
        .onChange(of: promptFocused) { _, focused in
            if !focused { _ = commitPromptDraft() }
        }
    }

    private var previewSection: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
            if let made = gen.started?.asset,
               let asset = model.asset(id: made) {
                CanvasPreviewThumb(model: model, assetId: made)
                    .clipShape(RoundedRectangle(cornerRadius: 12,
                                                style: .continuous))
            } else {
                VStack(spacing: 6) {
                    Image(systemName: AppModel.atlasTargetSymbol(gen.target))
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background(
                            Circle().fill(Color.secondary.opacity(0.14)))
                    Text(gen.target == "image"
                        ? String(localized: "Empty image node")
                        : String(localized: "Empty node"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(Color.secondary.opacity(0.35))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 140)
    }

    /// Settings as their own floating panel, opened from the bottom
    /// bar's summary pill: room to show every section in full instead
    /// of squeezing a capped strip into the prompt panel.
    private var settingsPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(String(localized: "Settings"),
                      systemImage: "sliders.horizontal.3")
                    .font(.headline)
                Spacer()
                Button(String(localized: "Done")) {
                    showSettingsPopover = false
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let m = effectiveCatalogModel {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(localModel.isEmpty
                                 ? String(format: String(
                                     localized: "Auto · %@"), m.name)
                                 : m.name)
                                .font(.caption.weight(.semibold))
                            if let cost = effectiveCostSummary {
                                Text(cost)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            let upstream = model.canvasLineage(for: gen).count
                            if upstream > 0 {
                                Text(String(format:
                                    String(localized: "%d upstream generations"),
                                    upstream))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            let archivedRuns = model.canvasGenerationRunHistory(
                                gen).count
                            if archivedRuns > 0 {
                                Text(String(format:
                                    String(localized: "%d archived runs"),
                                    archivedRuns))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if let main = model.canvasGenerationDisplayAsset(gen) {
                                let usedBy = CanvasGraph.assetUsage(
                                    for: main, hosts: model.canvasGenerateNodes)
                                Text(String(format:
                                    String(localized: "Used by %d generations"),
                                    usedBy.consumerIDs.count))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let last = model.canvasLastRun[gen.id] {
                        let changed = CanvasGenerationDiff.changedFields(
                            last, model.canvasRunParams(gen))
                        if !changed.isEmpty {
                            Text(String(format:
                                String(localized: "Changed since last run: %@"),
                                changed.joined(separator: ", ")))
                                .font(.caption2)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    if isImage { functionSection }
                    if isImage || isVideo { aspectSection }
                    if isImage { imageSettingsSection }
                    if gen.target == "video" {
                        TextField(String(localized: "Seconds"),
                                  text: $secondsText,
                                  onCommit: commitSeconds)
                            .textFieldStyle(.roundedBorder)
                            .disabled(frozen)
                        Picker(String(localized: "Video Mode"),
                               selection: Binding(
                                   get: { videoMode },
                                   set: { selectVideoMode($0) })) {
                            Text(String(localized: "Reference to video"))
                                .tag("reference")
                            Text(String(localized: "First and last"))
                                .tag("keyframes")
                        }
                        .disabled(frozen)
                        if videoMode == "keyframes" {
                            Picker(String(localized: "Keyframe"),
                                   selection: $keyframes) {
                                Text(String(localized: "First")).tag("")
                                Text(String(localized: "Last only"))
                                    .tag("last")
                            }
                            .onChange(of: keyframes) { _, newValue in
                                guard let current = model.canvasGenerateNode(
                                    gen.id),
                                    newValue != (current.extra?.keyframes ?? "")
                                else { return }
                                model.setCanvasGeneration(
                                    gen.id,
                                    ["extra": ["keyframes": newValue]])
                            }
                            .disabled(frozen)
                        } else {
                            Text(String(localized: "Referenced pictures and clips guide the video"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Picker(String(localized: "Preference"),
                           selection: $preference) {
                        Text(String(localized: "Speed")).tag("speed")
                        Text(String(localized: "Balanced")).tag("balanced")
                        Text(String(localized: "Quality")).tag("quality")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: preference) { _, newValue in
                        guard let current = model.canvasGenerateNode(gen.id),
                              newValue != current.preference else { return }
                        model.setCanvasGeneration(
                            gen.id, ["preference": newValue])
                    }
                    .disabled(frozen)
                    TextField(String(localized: "Seed"), text: $seedText,
                              onCommit: commitSeed)
                        .textFieldStyle(.roundedBorder)
                        .disabled(frozen)
                }
                .padding(14)
            }
        }
        .frame(width: 420)
        .frame(maxHeight: 560)
    }

    private var settingsSummary: String {
        guard isImage || isVideo else {
            return String(localized: "Settings")
        }
        let ratioTitle: String
        if selectedRatioLabel == "follow" {
            ratioTitle = String(localized: "Follow First Image")
        } else if let label = selectedRatioLabel {
            ratioTitle = selectedTier == "original" ? label
                : "\(label) · \(selectedTier)"
        } else {
            ratioTitle = String(localized: "Custom Size")
        }
        // Edit functions (text-to-image, inpaint, ...) belong to image
        // nodes only: a video or audio node has no function selector.
        let functionTitle = isImage ? (functionOptions.first {
            $0.id == selectedFunction
        }?.title ?? selectedFunction) : nil
        return [functionTitle, ratioTitle]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private var bottomBar: some View {
        HStack(spacing: 6) {
            Button {
                showSettingsPopover = true
            } label: {
                Image(systemName: "arrow.up.left.and.down.right")
                    .font(.callout)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Expand settings"))
            Button {
                model.enhanceCanvasGenerationPrompt(gen.id)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "wand.and.stars")
                    Text(String(localized: "Enhance Prompt"))
                        .lineLimit(1)
                }
                .font(.callout)
            }
            .buttonStyle(.plain)
            .disabled(frozen || promptDraft.isEmpty)
            Menu {
                Button(String(localized: "Auto")) { localModel = "" }
                ForEach(modelOptions) { m in
                    Button(m.name) { localModel = m.id }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(modelMenuTitle)
                        .lineLimit(1)
                        .frame(maxWidth: 110, alignment: .leading)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .font(.callout)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .onChange(of: localModel) { _, newValue in
                guard let current = model.canvasGenerateNode(gen.id),
                      newValue != current.model else { return }
                model.setCanvasGeneration(gen.id, ["model": newValue])
            }
            .disabled(frozen)
            Spacer()
            Button {
                showSettingsPopover = true
            } label: {
                Label(settingsSummary,
                      systemImage: "sliders.horizontal.3")
                    .font(.caption)
                    .lineLimit(1)
                    .frame(maxWidth: 120, alignment: .leading)
            }
            .buttonStyle(.bordered)
            // Above the anchor: the prompt panel sits below its node,
            // so a downward popover would leave the viewport.
            .popover(isPresented: $showSettingsPopover,
                     arrowEdge: .top) {
                settingsPopover
            }
            if model.canvasGenerationProgress(gen) != nil {
                // Progress lives on the node card; here, stop the run.
                Button {
                    model.stopCanvasGeneration(gen.id)
                } label: {
                    Image(systemName: "octagon.fill")
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(Circle())
                .help(String(localized: "Stop generation"))
            } else {
                // Run again, not just once: a made node may be edited
                // and run again. Duplicate stays beside it.
                if gen.started != nil {
                    Button(String(localized: "Duplicate")) {
                        model.duplicateCanvasGeneration(gen.id)
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    // A commit hiccup must not swallow the click: when a
                    // prompt is already linked, start with it anyway.
                    if !commitPromptDraft(),
                       currentGeneration.prompt == nil {
                        return
                    }
                    model.startCanvasGeneration(gen.id)
                } label: {
                    Image(systemName: "arrow.up")
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(Circle())
                .disabled(promptDraft.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty
                    || !intentIssues.isEmpty)
                .help(String(localized: "Run"))
            }
        }
    }

    private var functionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Function"))
                .font(.subheadline.weight(.semibold))
            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible())],
                alignment: .leading, spacing: 8) {
                ForEach(functionOptions, id: \.id) { option in
                    settingChip(title: option.title,
                                selected: selectedFunction == option.id) {
                        selectFunction(option.id)
                    }
                }
            }
        }
    }

    private var aspectSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Canvas Ratio"))
                .font(.subheadline.weight(.semibold))
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible()), count: 3),
                alignment: .leading, spacing: 8) {
                settingChip(title: String(localized: "Follow First Image"),
                            selected: selectedRatioLabel == "follow") {
                    selectRatio("follow")
                }
                ForEach(CanvasGraph.CanvasNodeAspect.ratios, id: \.label) {
                    entry in
                    settingChip(title: entry.label,
                                selected: selectedRatioLabel == entry.label) {
                        selectRatio(entry.label)
                    }
                }
            }
            Text(String(localized: "Reference Resolution"))
                .font(.subheadline.weight(.semibold))
                .padding(.top, 4)
            HStack(spacing: 8) {
                ForEach(["480", "720", "1k", "1.5k", "2k", "original"],
                        id: \.self) {
                    tier in
                    settingChip(
                        title: tier == "original"
                            ? String(localized: "Original") : tier,
                        selected: selectedTier == tier) {
                        selectTier(tier)
                    }
                }
            }
            if let limits = model.canvasModelLimits[localModel],
               selectedTier != "original",
               !CanvasResolutionPolicy.tierFits(selectedTier, limits: limits),
               let suggested = CanvasResolutionPolicy.recommendedTier(
                   limits: limits) {
                Text(String(format: String(localized: "Model prefers %@"),
                            suggested))
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            if selectedRatioLabel == nil {
                Text(String(localized: "Custom Size"))
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 4)
                HStack {
                    TextField(String(localized: "Width"),
                              text: $widthText,
                              onCommit: commitDimensions)
                        .textFieldStyle(.roundedBorder)
                        .disabled(frozen)
                    TextField(String(localized: "Height"),
                              text: $heightText,
                              onCommit: commitDimensions)
                        .textFieldStyle(.roundedBorder)
                        .disabled(frozen)
                }
            }
        }
    }

    private var imageSettingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Image Settings"))
                .font(.subheadline.weight(.semibold))
            Toggle(String(localized: "Transparent Background"),
                   isOn: Binding(
                       get: { transparentOn },
                       set: { transparentOn = $0; setExtra(["transparent": $0]) }))
                .disabled(frozen)
            Text(String(localized: "Generate Count"))
                .font(.subheadline.weight(.semibold))
                .padding(.top, 4)
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible()), count: 4),
                alignment: .leading, spacing: 8) {
                ForEach(1...9, id: \.self) { count in
                    settingChip(title: String(count),
                                selected: batchCount == count) {
                        setBatch(count)
                    }
                }
            }
            TextField("", text: $countText, onCommit: commitCountText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 120)
                .disabled(frozen)
        }
    }

    private var referencesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "Reference Content"))
                .font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(gen.refs.enumerated()),
                            id: \.element) {
                        index, assetId in
                        CanvasRefThumb(model: model, assetId: assetId,
                                       index: index,
                                       count: gen.refs.count,
                                       draggingRef: $draggingRef) { from, to in
                            model.reorderCanvasRefs(gen.id, CanvasGraph.reordered(
                                gen.refs, from: from, to: to))
                        }
                    }
                    Button {
                        showRefPicker = true
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 48, height: 48)
                            .background(
                                RoundedRectangle(cornerRadius: 8,
                                                 style: .continuous)
                                    .strokeBorder(style: StrokeStyle(
                                        lineWidth: 1, dash: [4, 3])))
                    }
                    .buttonStyle(.plain)
                    .disabled(frozen)
                }
            }
            if gen.refs.isEmpty {
                Text(String(localized: "Drag from a node output to this node."))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func loadFields(_ gen: GenerateNodeDTO) {
        localModel = gen.model
        widthText = gen.width > 0 ? String(gen.width) : ""
        heightText = gen.height > 0 ? String(gen.height) : ""
        secondsText = gen.seconds > 0 ? String(gen.seconds) : ""
        seedText = gen.seed >= 0 ? String(gen.seed) : ""
        preference = gen.preference
        keyframes = gen.extra?.keyframes ?? ""
        selectedFunction = gen.extra?.function
            ?? (!isImage || gen.refs.isEmpty ? "text" : "multi")
        transparentOn = gen.extra?.transparent == true
        batchCount = gen.extra?.batch ?? 1
        countText = String(batchCount)
        if gen.width <= 0 || gen.height <= 0 {
            selectedRatioLabel = "follow"
            selectedTier = "original"
        } else if let ratio = CanvasGraph.CanvasNodeAspect.ratio(
            forWidth: gen.width, height: gen.height),
            let entry = CanvasGraph.CanvasNodeAspect.ratios.first(
                where: { $0.width == ratio.0 && $0.height == ratio.1 }) {
            selectedRatioLabel = entry.label
            selectedTier = CanvasGraph.CanvasNodeAspect.tier(
                forWidth: gen.width, height: gen.height)
        } else {
            selectedRatioLabel = nil
            selectedTier = CanvasGraph.CanvasNodeAspect.tier(
                forWidth: gen.width, height: gen.height)
        }
        adoptPromptSnapshot(promptSnapshot(for: gen))
    }

    private func syncFields(from oldGen: GenerateNodeDTO,
                            to newGen: GenerateNodeDTO) {
        if oldGen.model != newGen.model { localModel = newGen.model }
        if oldGen.width != newGen.width {
            widthText = newGen.width > 0 ? String(newGen.width) : ""
        }
        if oldGen.height != newGen.height {
            heightText = newGen.height > 0 ? String(newGen.height) : ""
        }
        if oldGen.seconds != newGen.seconds {
            secondsText = newGen.seconds > 0 ? String(newGen.seconds) : ""
        }
        if oldGen.seed != newGen.seed {
            seedText = newGen.seed >= 0 ? String(newGen.seed) : ""
        }
        if oldGen.preference != newGen.preference {
            preference = newGen.preference
        }
        if oldGen.extra?.keyframes != newGen.extra?.keyframes {
            keyframes = newGen.extra?.keyframes ?? ""
        }
    }

    private func commitDimensions() {
        var settings: [String: Any] = [:]
        if widthText.isEmpty {
            settings["width"] = 0
        } else if let w = Int(widthText), w > 0 {
            settings["width"] = w
        }
        if heightText.isEmpty {
            settings["height"] = 0
        } else if let h = Int(heightText), h > 0 {
            settings["height"] = h
        }
        if !settings.isEmpty {
            model.setCanvasGeneration(gen.id, settings)
        }
    }

    private func commitSeconds() {
        if secondsText.isEmpty {
            model.setCanvasGeneration(gen.id, ["seconds": 0])
        } else if let seconds = Double(secondsText), seconds > 0 {
            model.setCanvasGeneration(gen.id, ["seconds": seconds])
        }
    }

    private func commitSeed() {
        if seedText.isEmpty {
            model.setCanvasGeneration(gen.id, ["seed": -1])
        } else if let seed = Int64(seedText) {
            model.setCanvasGeneration(gen.id, ["seed": seed])
        }
    }
}

/// The expanded node's preview: the result's thumbnail, filling the box.
private struct CanvasPreviewThumb: View {
    @Bindable var model: AppModel
    let assetId: String
    @State private var thumb: CGImage?

    var body: some View {
        Group {
            if let thumb {
                Image(decorative: thumb, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.secondary.opacity(0.12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Re-load when the asset itself changes, not only when the id
        // does: a just-finished result may first arrive before its file
        // is readable, and a single attempt would stay grey forever.
        .task(id: "\(assetId)-\(model.asset(id: assetId)?.modified ?? 0)-\(model.asset(id: assetId)?.head ?? 0)") {
            guard model.core != nil, model.projectId != nil else {
                thumb = nil
                return
            }
            let fallbackPath = model.asset(id: assetId)?.path
            for attempt in 0..<6 {
                if let image = await model.canvasThumbnail(assetId,
                                                           maxPixels: 480) {
                    thumb = image
                    return
                }
                if let fallbackPath,
                   let image = AppModel.loadImage(
                       URL(fileURLWithPath: fallbackPath)) {
                    thumb = image
                    return
                }
                if attempt < 5 {
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
        }
    }
}

/// One reference in the expanded node's reference row: its thumbnail with
/// a number badge, draggable onto another reference to reorder them.
private struct CanvasRefThumb: View {
    @Bindable var model: AppModel
    let assetId: String
    let index: Int
    let count: Int
    @Binding var draggingRef: Int?
    let onReorder: (Int, Int) -> Void
    @State private var thumb: CGImage?
    @State private var targetIndex: Int?

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
                .overlay {
                    if let thumb {
                        Image(decorative: thumb, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8,
                                            style: .continuous))
            Text("\(index + 1)")
                .font(.caption2.bold())
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.black.opacity(0.6)))
                .foregroundStyle(.white)
        }
        .frame(width: 48, height: 48)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.accentColor,
                              lineWidth: draggingRef != nil
                                && targetIndex == index ? 2 : 0)
        }
        .opacity(draggingRef == index ? 0.6 : 1)
        // The horizontal ScrollView's pan competes with system drag-and-
        // drop here: one high-priority gesture reads the horizontal
        // displacement in thumbnail slots (48pt + 10pt spacing).
        .highPriorityGesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    draggingRef = index
                    let delta = Int((value.translation.width / 58).rounded())
                    targetIndex = max(0, min(count - 1, index + delta))
                }
                .onEnded { _ in
                    let target = targetIndex ?? index
                    draggingRef = nil
                    targetIndex = nil
                    if target != index { onReorder(index, target) }
                })
        .task(id: assetId) {
            guard let core = model.core, let project = model.projectId,
                  let asset = model.asset(id: assetId),
                  asset.kind == "image" else {
                thumb = nil
                return
            }
            thumb = await model.canvasThumbnail(assetId, maxPixels: 96)
        }
    }
}

private struct CanvasRefPicker: View {
    @Bindable var model: AppModel
    let generationID: String
    @Binding var isPresented: Bool
    @State private var filter = ""

    private var shownAssets: [AssetDTO] {
        let words = AppModel.filterWords(filter)
        guard !words.isEmpty else { return model.assets }
        return model.assets.filter {
            AppModel.matches(words, in: [$0.name, $0.kind, $0.folder])
        }
    }

    var body: some View {
        NavigationStack {
            List(shownAssets) { asset in
                Button {
                    model.connectCanvas(from: "asset:\(asset.id)",
                                        to: "gen:\(generationID)")
                    isPresented = false
                } label: {
                    HStack {
                        Image(systemName: asset.kind == "image" ? "photo"
                                      : asset.kind == "video" ? "film"
                                      : asset.kind == "audio" ? "waveform"
                                      : "doc.text")
                        Text(asset.name)
                        Spacer()
                        Text(asset.kind)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle(String(localized: "Reference Content"))
            .searchable(text: $filter,
                        prompt: String(localized: "Filter by name or kind"))
        }
        .frame(width: 420, height: 480)
    }
}

private struct CanvasNodePicker: View {
    static let size = CGSize(width: 244, height: 244)

    @Bindable var model: AppModel
    let choices: [CanvasNodeChoice]
    let location: CGPoint
    @Binding var isPresented: Bool
    @State private var hoveredChoiceID: String?

    var body: some View {
        VStack(spacing: 0) {
            Text(String(localized: "Create"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
            Divider()
                .padding(.horizontal, 8)
            ForEach(Array(choices.enumerated()), id: \.element.id) {
                index, choice in
                Button {
                    let added = model.addCanvasNode(
                        kind: choice.kind, target: choice.target, at: location)
                    if added != nil { isPresented = false }
                } label: {
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(choice.tint.opacity(0.15))
                            .overlay {
                                Image(systemName: choice.symbol)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(choice.tint)
                            }
                            .frame(width: 28, height: 28)
                        Text(choice.title)
                            .font(.body)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .contentShape(Rectangle())
                    .background(
                        hoveredChoiceID == choice.id
                            ? Color.secondary.opacity(0.12) : Color.clear)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredChoiceID = hovering ? choice.id : nil
                }
                if index < choices.count - 1 {
                    Divider()
                        .padding(.leading, 50)
                        .padding(.trailing, 12)
                }
            }
        }
        .padding(.bottom, 8)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.black.opacity(0.08))
        }
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }
}

private struct CanvasAssetPicker: View {
    @Bindable var model: AppModel
    @Binding var isPresented: Bool
    @State private var filter = ""

    private var shownAssets: [AssetDTO] {
        let words = AppModel.filterWords(filter)
        guard !words.isEmpty else { return model.assets }
        return model.assets.filter {
            AppModel.matches(words, in: [$0.name, $0.kind, $0.folder])
        }
    }

    var body: some View {
        NavigationStack {
            List(shownAssets) { asset in
                Button {
                    model.addCanvasNode(kind: .asset, target: asset.id,
                                        at: model.canvasWorldPoint(
                                            forScreen: CGPoint(
                                                x: model.canvasViewportSize.width / 2,
                                                y: model.canvasViewportSize.height / 2)))
                    isPresented = false
                } label: {
                    HStack {
                        Image(systemName: asset.kind == "image" ? "photo"
                                      : asset.kind == "video" ? "film"
                                      : asset.kind == "audio" ? "waveform"
                                      : "doc.text")
                        Text(asset.name)
                        Spacer()
                        Text(asset.kind)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle(String(localized: "Assets"))
            .searchable(text: $filter,
                        prompt: String(localized: "Filter by name or kind"))
        }
        .frame(width: 420, height: 480)
    }
}
