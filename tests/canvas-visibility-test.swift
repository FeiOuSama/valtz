import Foundation
import CoreGraphics

func check(_ condition: @autoclosure () -> Bool,
           _ message: String = "Canvas visibility regression failed") {
    if !condition() { fatalError(message) }
}

@main
struct CanvasVisibilityTests {
    private struct TestGeneration: CanvasGenerateGraphNode {
        let id: String
        var prompt: String? = nil
        var refs: [String] = []
        var outputAsset: String? = nil
    }

    static func main() {
        var blankCanvas = CanvasBlankCanvasInteraction()
        let screenLocation = CGPoint(x: 120, y: 240)
        let worldLocation = CGPoint(x: 60, y: 120)
        blankCanvas.doubleClick(
            screenLocation: screenLocation, worldLocation: worldLocation)
        let pickerOpenedAtLocations =
            blankCanvas.nodePickerScreenLocation == screenLocation
            && blankCanvas.nodePickerWorldLocation == worldLocation
        let pickerOrigin = blankCanvas.nodePickerOrigin(
            viewport: CGSize(width: 1200, height: 800),
            pickerSize: CGSize(width: 220, height: 180))
        let pickerAtClick = pickerOrigin == screenLocation
        blankCanvas.dismissNodePicker()
        check(pickerOpenedAtLocations && pickerAtClick
                && blankCanvas.nodePickerScreenLocation == nil
                && blankCanvas.nodePickerWorldLocation == nil,
              "Double-clicking blank canvas must open the node picker at that location")

        check(CanvasGraph.shouldHandleDelete(keyCode: 51, textEditing: false)
                && CanvasGraph.shouldHandleDelete(keyCode: 117, textEditing: false)
                && !CanvasGraph.shouldHandleDelete(keyCode: 51, textEditing: true)
                && !CanvasGraph.shouldHandleDelete(keyCode: 117, textEditing: true)
                && !CanvasGraph.shouldHandleDelete(keyCode: 48, textEditing: false),
              "Delete and Forward Delete remove canvas nodes only outside text editing")

        let wide = CanvasGraph.CanvasNodeAspect.dimensions(ratio: (16, 9), longestSide: 1024)
        let tall = CanvasGraph.CanvasNodeAspect.dimensions(ratio: (9, 16), longestSide: 1536)
        let fourThree = CanvasGraph.CanvasNodeAspect.dimensions(ratio: (4, 3), longestSide: 2048)
        let threeTwo = CanvasGraph.CanvasNodeAspect.dimensions(ratio: (3, 2), longestSide: 1024)
        check(wide.width == 1024 && wide.height == 576
                && tall.width == 864 && tall.height == 1536
                && fourThree.width == 2048 && fourThree.height == 1536
                && threeTwo.width == 1024 && threeTwo.height == 688,
              "aspect ratios must keep the longest side and align the other to 16")
        let wideRatio = CanvasGraph.CanvasNodeAspect.ratio(forWidth: 1024, height: 576)
        let tallRatio = CanvasGraph.CanvasNodeAspect.ratio(forWidth: 864, height: 1536)
        check(wideRatio?.0 == 16 && wideRatio?.1 == 9
                && tallRatio?.0 == 9 && tallRatio?.1 == 16
                && CanvasGraph.CanvasNodeAspect.ratio(forWidth: 0, height: 0) == nil
                && CanvasGraph.CanvasNodeAspect.ratio(forWidth: 1000, height: 333) == nil,
              "only known aspect ratios round-trip from stored dimensions")
        check(CanvasGraph.CanvasNodeAspect.shortSide(forTier: "480") == 480
                && CanvasGraph.CanvasNodeAspect.shortSide(forTier: "720") == 720
                && CanvasGraph.CanvasNodeAspect.dimensions(
                    ratio: (16, 9), tier: "720")?.width == 1280
                && CanvasGraph.CanvasNodeAspect.dimensions(
                    ratio: (16, 9), tier: "720")?.height == 720
                && CanvasGraph.CanvasNodeAspect.dimensions(
                    ratio: (16, 9), tier: "480")?.height == 480
                && CanvasGraph.CanvasNodeAspect.dimensions(
                    ratio: (9, 16), tier: "720")?.width == 720
                && CanvasGraph.CanvasNodeAspect.tier(
                    forWidth: 1280, height: 720) == "720"
                && CanvasGraph.CanvasNodeAspect.tier(
                    forWidth: 848, height: 480) == "480"
                && CanvasGraph.CanvasNodeAspect.longestSide(forTier: "1k") == 1024
                && CanvasGraph.CanvasNodeAspect.longestSide(forTier: "1.5k") == 1536
                && CanvasGraph.CanvasNodeAspect.longestSide(forTier: "2k") == 2048
                && CanvasGraph.CanvasNodeAspect.longestSide(forTier: "original") == nil
                && CanvasGraph.CanvasNodeAspect.tier(forLongestSide: 2000) == "2k"
                && CanvasGraph.CanvasNodeAspect.tier(forLongestSide: 1300) == "1.5k"
                && CanvasGraph.CanvasNodeAspect.tier(forLongestSide: 900) == "1k",
              "reference-resolution tiers map to longest sides and back")

        check(CanvasGraph.reordered(["a", "b", "c"], from: 0, to: 2)
                == ["b", "c", "a"]
                && CanvasGraph.reordered(["a", "b", "c"], from: 2, to: 0)
                    == ["c", "a", "b"]
                && CanvasGraph.reordered(["a"], from: 0, to: 0) == ["a"],
              "dragging a reference moves it into the dropped slot")

        // Core's generate nodes and assets are authoritative: the board
        // view state reconciles against them so deleted data never leaves
        // ghost cards, stale hidden IDs or dangling manual edges behind.
        var board = CanvasBoardViewState(
            cards: [.asset("pic", at: .zero),
                    .asset("spare", at: .zero),
                    .generation("g1", at: .zero),
                    .generation("gone", at: .zero),
                    .asset("gone-asset", at: .zero)],
            manualEdges: [
                CanvasEdge(id: "e2", from: "asset:gone-asset",
                           to: "gen:g1", role: "manual"),
            ],
            visibility: CanvasVisibilityState(savedIDs: ["g1", "other"],
                                              removedNodeIDs: ["asset:spare"]))
        board.reconcile(generationIDs: ["g1"], assetIDs: ["pic", "spare"])
        check(board.cards.map(\.id).sorted() == ["asset:pic", "gen:g1"]
                && board.manualEdges.isEmpty
                && board.visibility.serializedIDs == ["g1"]
                && board.visibility.serializedRemovedNodeIDs
                    == ["asset:spare"],
              "reconciling view state against Core drops ghost cards, "
              + "hidden IDs for deleted generations and dangling edges")
        board.reconcile(generationIDs: ["g1"], assetIDs: ["pic"])
        check(board.visibility.serializedRemovedNodeIDs == [],
              "removal marks for deleted assets are pruned")
        board.visibility.restore("g1")
        let visible = board.visibleNodes(generations: [
            TestGeneration(id: "g1", refs: ["pic"])
        ])
        check(visible.count == 2
                && visible.contains { $0.id == "asset:pic" }
                && visible.contains { $0.id == "gen:g1" },
              "visible nodes are the reconciled board minus hidden cards")
        let boardEdges = board.visibleEdges(generations: [
            TestGeneration(id: "g1", refs: ["pic"])
        ])
        check(boardEdges.count == 1 && boardEdges[0].from == "asset:pic"
                && boardEdges[0].to == "gen:g1",
              "only edges whose endpoints are both visible survive")

        // One pure hit-test arbiter decides what a press targets, in the same
        // priority order for both gesture starts and connection drops.
        let hitRects = [
            (id: "back", rect: CGRect(x: 0, y: 0, width: 100, height: 100)),
            (id: "front", rect: CGRect(x: 60, y: 0, width: 100, height: 100)),
        ]
        let hitPins = [
            (id: "back", center: CGPoint(x: 100, y: 50)),
            (id: "front", center: CGPoint(x: 160, y: 50)),
        ]
        let hitPanels = [
            (id: "front", rect: CGRect(x: 60, y: 112, width: 100, height: 50)),
        ]
        check(CanvasHitRules.hit(point: CGPoint(x: 90, y: 50),
                                 pins: hitPins, nodes: hitRects, panels: hitPanels)
                == .pin("back"),
              "the pin within its radius wins over a frontmost card")
        check(CanvasHitRules.hit(point: CGPoint(x: 70, y: 10),
                                 pins: hitPins, nodes: hitRects, panels: hitPanels)
                == .node("front"),
              "overlapping cards resolve to the frontmost one")
        check(CanvasHitRules.hit(point: CGPoint(x: 100, y: 130),
                                 pins: hitPins, nodes: hitRects, panels: hitPanels)
                == .panel("front"),
              "a floating panel wins over the canvas underneath")
        check(CanvasHitRules.hit(point: CGPoint(x: 400, y: 400),
                                 pins: hitPins, nodes: hitRects, panels: hitPanels)
                == .canvas,
              "empty space resolves to the canvas")
        check(CanvasHitRules.dragKind(start: CGPoint(x: 98, y: 50),
                                      pins: [hitPins[0]]) == .pin("back")
                && CanvasHitRules.dragKind(start: CGPoint(x: 50, y: 50),
                                           pins: [hitPins[0]]) == .node,
              "a drag from the pin pulls a connection, elsewhere moves cards")

        // Derived data-flow edges and manual board edges are one ordered edge
        // list: a derived edge wins over a duplicate manual annotation.
        let dataEdge = CanvasEdge(id: "d", from: "asset:pic",
                                  to: "gen:g1", role: "base")
        let duplicateManual = CanvasEdge(id: "m", from: "asset:pic",
                                         to: "gen:g1", role: "manual")
        let otherManual = CanvasEdge(id: "m2", from: "asset:other",
                                     to: "gen:g1", role: "manual")
        let unified = CanvasGraph.unifiedEdges(derived: [dataEdge],
                                               manual: [duplicateManual,
                                                        otherManual])
        check(unified == [dataEdge, otherManual]
                && dataEdge.relation == .dataFlow(slot: "base")
                && otherManual.relation == .manual,
              "one edge list keeps data-flow roles and drops duplicate manual edges")

        // Overlays share one z-order table and one viewport-clamping rule, so
        // focus/connection popovers never lose to other floating panels.
        check(CanvasGeometry.overlayZIndex(.connectionList)
                > CanvasGeometry.overlayZIndex(.generationPanel("g1"))
                && CanvasGeometry.overlayZIndex(.generationPanel("g1"))
                    > CanvasGeometry.overlayZIndex(.variants("g1"))
                && CanvasGeometry.overlayZIndex(.variants("g1"))
                    > CanvasGeometry.overlayZIndex(.nodePicker),
              "connection list sits above the panel, then variants, then picker")
        let overlayClamped = CanvasGeometry.clampedRect(
            origin: CGPoint(x: 1100, y: -20),
            size: CGSize(width: 260, height: 200),
            viewport: CGSize(width: 1200, height: 800))
        check(overlayClamped == CGRect(x: 932, y: 8, width: 260, height: 200),
              "a floating overlay is clamped inside the viewport with an edge margin")

        // A card already inside the viewport never moves when its result or
        // size changes; only explicit creation/fit clamps an overflowing card.
        check(CanvasGeometry.visibleScreenOrigin(
                CGPoint(x: 100, y: 100),
                screenSize: CGSize(width: 200, height: 150),
                viewport: CGSize(width: 800, height: 600))
                == CGPoint(x: 100, y: 100)
                && CanvasGeometry.visibleScreenOrigin(
                    CGPoint(x: 700, y: -20),
                    screenSize: CGSize(width: 200, height: 150),
                    viewport: CGSize(width: 800, height: 600))
                    == CGPoint(x: 592, y: 8),
              "visible cards stay put; only overflowing ones are clamped in")

        // A bounded undo/redo history of board snapshots makes destructive
        // canvas edits (hide, unlink, reorder) reversible.
        var history = CanvasUndoStack<String>()
        history.record(before: "a", after: "b")
        history.record(before: "b", after: "c")
        check(history.undoStep()?.before == "b"
                && history.undoStep()?.before == "a"
                && history.redoStep()?.after == "b",
              "undo walks back through edits and redo returns forward")

        // Marquee selection and multi-node alignment are pure geometry so
        // dragging a rectangle over cards can be tested without AppKit.
        let marquee = CanvasGeometry.marqueeRect(
            from: CGPoint(x: 100, y: 100), to: CGPoint(x: 300, y: 220))
        check(marquee == CGRect(x: 100, y: 100, width: 200, height: 120),
              "marquee spans its start and current corner in any direction")
        check(CanvasGeometry.nodesInMarquee(marquee, rects: [
                (id: "a", rect: CGRect(x: 120, y: 110, width: 50, height: 40)),
                (id: "b", rect: CGRect(x: 280, y: 200, width: 50, height: 40)),
                (id: "c", rect: CGRect(x: 350, y: 110, width: 50, height: 40)),
            ]) == ["a", "b"],
              "cards intersecting the marquee are selected")
        let aligned = CanvasGeometry.alignPositions([
            CGPoint(x: 10, y: 20), CGPoint(x: 50, y: 80),
        ], mode: .left)
        check(aligned == [CGPoint(x: 10, y: 20), CGPoint(x: 10, y: 80)],
              "left alignment shares the smallest x while keeping y")

        // Generation mode and input slots are explicit values derived from the
    // model's capabilities, not scattered string checks in the view.
    let refSlots = CanvasGraph.generationSlots(
        target: "video", modelCapabilities: ["reference-to-video"])
    let keySlots = CanvasGraph.generationSlots(
        target: "video", modelCapabilities: ["image-to-video"],
        keyframes: "last")
    check(refSlots.mode == .referenceToVideo
            && keySlots.mode == .keyframes
            && keySlots.keyframeRole == "last"
            && CanvasGraph.referenceSlot(at: 0, slots: keySlots,
                                         isPrompt: false) == "last"
            && CanvasGraph.referenceSlot(at: 0, slots: refSlots,
                                         isPrompt: false) == "reference"
            && CanvasGraph.referenceSlot(at: 0, slots: keySlots,
                                         isPrompt: true) == "prompt",
          "generation mode determines how each input slot is read")

        // New downstream generation choices are structured operations, not
        // raw target strings with view-side switches for their labels.
        let ops = CanvasGraph.newGenerationOperations(sourceAssetKind: "image")
        check(ops.map(\.id) == ["image", "video"]
                && ops.first?.titleKey == "New Picture Generation"
                && ops.last?.symbol == "film"
                && CanvasGraph.newGenerationOperations(
                    sourceAssetKind: nil).isEmpty,
              "operations carry their target, title and symbol together")

        // Viewport culling skips cards and edges well outside the visible area
        // without changing what is drawn on screen.
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 600)
        let culled = CanvasGeometry.cardsInViewport([
            (id: "near", rect: CGRect(x: 100, y: 100, width: 200, height: 150)),
            (id: "edge", rect: CGRect(x: -120, y: 100, width: 100, height: 50)),
            (id: "far", rect: CGRect(x: 5000, y: 5000, width: 200, height: 150)),
        ], viewport: viewport, padding: 100)
        check(culled == ["near", "edge"],
              "cards intersecting the padded viewport are kept, far ones culled")

        // A generation intent resolves the node's prompt and ordered refs into
        // one typed description of what will actually be fed to the model.
        let intent = CanvasGenerationIntent.resolve(
            target: "video",
            modelCapabilities: ["image-to-video"],
            promptAssetID: "words",
            refs: [(id: "pic", kind: "image"),
                   (id: "clip", kind: "video")],
            keyframes: nil)
        check(intent.mode == .keyframes
                && intent.promptSlot == "words"
                && intent.slots.map(\.role) == ["first", "last"]
                && intent.slots.map(\.assetID) == ["pic", "clip"],
              "intent resolves prompt and ordered reference slots in one place")

        let badIntent = CanvasGenerationIntent.resolve(
            target: "video", modelCapabilities: ["image-to-video"],
            promptAssetID: nil,
            refs: [(id: "a", kind: "audio"),
                   (id: "b", kind: "image"),
                   (id: "c", kind: "image")])
        check(badIntent.issues.contains { $0.code == "too-many-keyframes" }
                && badIntent.issues.contains {
                    $0.code == "keyframe-not-image" && $0.slotIndex == 0
                },
              "invalid keyframe inputs are flagged before a run starts")

        // Model catalog limits guide the resolution tier without hiding user
        // choice: a 32px-grid model with 1024 max does not fit 720p or 2k.
        let fl2vaLimits = CanvasModelLimits(resolutions: [384, 512, 768, 1024],
                                            align: 32, referenceShortEdge: nil)
        check(CanvasResolutionPolicy.tierFits("1k", limits: fl2vaLimits)
                && !CanvasResolutionPolicy.tierFits("720",
                                                    limits: fl2vaLimits)
                && !CanvasResolutionPolicy.tierFits("2k",
                                                    limits: fl2vaLimits)
                && CanvasResolutionPolicy.recommendedTier(
                    limits: fl2vaLimits) == "1k",
              "resolution guidance follows the model's grid and maximum")

        // Auto's chosen model is surfaced exactly as Core resolves it, so a
        // node's effective engine and cost are visible before running.
        check(CanvasGenerationIntent.effectiveModel(
                explicitModel: "", autoPick: "minimax-h3-ref2va",
                target: "video", hasRefs: true) == "minimax-h3-ref2va"
                && CanvasGenerationIntent.effectiveModel(
                    explicitModel: "minimax-h3-fl2va",
                    autoPick: "minimax-h3-ref2va",
                    target: "video", hasRefs: true) == "minimax-h3-fl2va"
                && CanvasGenerationIntent.effectiveModel(
                    explicitModel: "", autoPick: "minimax-h3-ref2va",
                    target: "video", hasRefs: false) == "",
              "Auto resolves to its reference model only when references exist")

        // Batch results and lineage are explicit graph facts: every result has
        // a producing node, and any asset's upstream chain is traceable.
        struct TestResultHost: CanvasResultHost {
            let id: String
            let resultAssets: [String]
            let primaryAsset: String?
            let refs: [String]
        }
        let hosts = [
            TestResultHost(id: "g1", resultAssets: ["a", "b"],
                           primaryAsset: "b", refs: []),
            TestResultHost(id: "g2", resultAssets: ["c"],
                           primaryAsset: nil, refs: ["b"]),
        ]
        let results = CanvasGraph.resultAssets(from: hosts)
        check(results.map(\.assetID) == ["a", "b", "c"]
                && results.first { $0.assetID == "b" }?.isPrimary == true
                && CanvasGraph.lineage(assetID: "c", hosts: hosts)
                    == ["g2", "g1"],
              "results map to their producer and upstream lineage is traceable")

        // Archived runs stay attributable after a reset: history results
        // follow the current run, de-duplicated and in run order.
        check(CanvasRunHistory.allResults(
                current: ["new"], prior: [
                    CanvasRunRecord(assets: ["old", "shared"],
                                    primary: "old"),
                    CanvasRunRecord(assets: ["shared", "older"],
                                    primary: nil),
                ]) == ["new", "old", "shared", "older"]
                && CanvasRunHistory.allResults(current: [], prior: [])
                    .isEmpty,
              "run history preserves prior batch results after reset")

        // Core atlas edges are authoritative: a result op carrying a
        // generate node maps to its generation card, and made edges
        // appear only when the result card is visible.
        let atlasNodes = [
            CanvasAtlasNode(id: "a:prompt", asset: "prompt",
                            generateID: nil, into: nil),
            CanvasAtlasNode(id: "a:ref", asset: "ref",
                            generateID: nil, into: nil),
            CanvasAtlasNode(id: "a:made", asset: "made",
                            generateID: nil, into: nil),
            CanvasAtlasNode(id: "r:made", asset: nil,
                            generateID: "g1", into: "made"),
            CanvasAtlasNode(id: "g:g2", asset: nil,
                            generateID: "g2", into: nil),
        ]
        let atlasEdges = [
            CanvasAtlasEdge(fromNode: "a:prompt", toNode: "r:made",
                            kind: "input", role: "prompt", index: nil),
            CanvasAtlasEdge(fromNode: "a:ref", toNode: "r:made",
                            kind: "input", role: "reference", index: 0),
            CanvasAtlasEdge(fromNode: "r:made", toNode: "a:made",
                            kind: "made", role: nil, index: nil),
            CanvasAtlasEdge(fromNode: "a:made", toNode: "g:g2",
                            kind: "input", role: "reference", index: 0),
        ]
        let coreEdges = CanvasGraph.coreEdges(
            nodes: atlasNodes, edges: atlasEdges,
            generations: [
                TestGeneration(id: "g1", refs: ["ref"], outputAsset: "made"),
                TestGeneration(id: "g2", refs: ["made"]),
            ],
            visibleAssetIDs: ["prompt", "ref", "made"],
            visibleGenerationIDs: ["g1", "g2"])
        check(coreEdges.contains { $0.from == "asset:prompt"
                && $0.to == "gen:g1" && $0.role == "prompt" }
                && coreEdges.contains { $0.from == "asset:ref"
                    && $0.to == "gen:g1" && $0.role == "reference" }
                && coreEdges.contains { $0.from == "gen:g1"
                    && $0.to == "asset:made" && $0.role == "made" }
                && coreEdges.contains { $0.from == "asset:made"
                    && $0.to == "gen:g2" && $0.role == "reference" },
              "Core atlas input and made edges map to visible canvas cards")
        let coreEdgesWithoutMade = CanvasGraph.coreEdges(
            nodes: atlasNodes, edges: atlasEdges,
            generations: [
                TestGeneration(id: "g1", refs: ["ref"], outputAsset: "made"),
                TestGeneration(id: "g2", refs: ["made"]),
            ],
            visibleAssetIDs: ["prompt", "ref"],
            visibleGenerationIDs: ["g1", "g2"])
        check(!coreEdgesWithoutMade.contains { $0.to == "asset:made" }
                && !coreEdgesWithoutMade.contains { $0.from == "asset:made" },
              "Core edges touching a hidden result card stay off the board")

        // Comparing the current settings with the last run's gives a concrete
        // quality/cost feedback loop before spending another generation.
        let runA = CanvasRunParams(promptAssetID: "p1", model: "m1",
                                   preference: "balanced",
                                   width: 1024, height: 576, seconds: 0,
                                   seed: 7, refs: ["a"])
        let runB = CanvasRunParams(promptAssetID: "p1", model: "m1",
                                   preference: "quality",
                                   width: 1024, height: 576, seconds: 0,
                                   seed: 7, refs: ["a", "b"])
        check(CanvasGenerationDiff.changedFields(runA, runB)
                == ["preference", "refs"]
                && CanvasGenerationDiff.changedFields(runA, runA).isEmpty,
              "only fields that actually differ are reported")

        // Asset lifecycle is decided by its producers/consumers, and an
        // unavailable linked asset blocks a run before it starts.
        let usage = CanvasGraph.assetUsage(for: "b", hosts: hosts)
        check(usage.producerIDs == ["g1"] && usage.consumerIDs == ["g2"]
                && !CanvasAssetLifecycle.safeToRemove(usage)
                && CanvasAssetLifecycle.safeToRemove(
                    CanvasGraph.assetUsage(for: "c", hosts: hosts)),
              "an asset with consumers is protected, an unused one can go")
        let unavailable = CanvasGenerationIntent.resolve(
            target: "image", promptAssetID: nil,
            refs: [(id: "broken", kind: "image")])
        check(unavailable.issues(availability: ["broken": false]).contains {
                $0.code == "unavailable-reference" && $0.slotIndex == 0
            },
          "a broken external reference is flagged before running")

        // Derived board data is cached by the signature of its inputs, so
        // unrelated refreshes do not recompute every edge.
        var cache = CanvasComputedCache<[String]>()
        var computes = 0
        let sigA = CanvasGraphSignature(cards: ["a"], generations: ["g1:b"])
        let sigB = CanvasGraphSignature(cards: ["a", "b"],
                                        generations: ["g1:b"])
        _ = cache.get(sigA) { computes += 1; return ["e1"] }
        _ = cache.get(sigA) { computes += 1; return ["e1"] }
        _ = cache.get(sigB) { computes += 1; return ["e1", "e2"] }
        check(computes == 2 && cache.value == ["e1", "e2"],
              "unchanged inputs reuse the cached result; changed ones recompute")

        let squareSize = CanvasGraph.CanvasNodeAspect.imageNodeSize(
            pixelWidth: 1024, pixelHeight: 1024)
        let wideSize = CanvasGraph.CanvasNodeAspect.imageNodeSize(
            pixelWidth: 1920, pixelHeight: 1080)
        let tallSize = CanvasGraph.CanvasNodeAspect.imageNodeSize(
            pixelWidth: 1080, pixelHeight: 1920)
        let smallSize = CanvasGraph.CanvasNodeAspect.imageNodeSize(
            pixelWidth: 100, pixelHeight: 50)
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool {
            abs(a - b) < 0.01
        }
        check(near(squareSize.width, 420) && near(squareSize.height, 420)
                && near(wideSize.width, 420) && near(wideSize.height, 236.25)
                && near(tallSize.width, 236.25) && near(tallSize.height, 420)
                && near(smallSize.width, 420) && near(smallSize.height, 210),
              "image nodes must take the real image's ratio inside the 420 cap")
        let capped = CanvasGraph.CanvasNodeAspect.imageNodeSize(
            pixelWidth: 1024, pixelHeight: 1024,
            maxWidth: 300, maxHeight: 200)
        check(near(capped.width, 200) && near(capped.height, 200),
              "image nodes must fit inside a smaller viewport cap")

        var state = CanvasVisibilityState()
        state.hide("generation-1")
        check(state.isHidden("generation-1"))
        check(!state.isVisible(generationID: "generation-1"))
        check(state.isVisible(generationID: "generation-2"))
        check(state.isVisible(generationID: nil))
        check(state.visibleGenerationIDs(
            ["generation-1", "generation-2"]) == ["generation-2"])

        let restoredFromViewState = CanvasVisibilityState(
            savedIDs: state.serializedIDs)
        check(restoredFromViewState.isHidden("generation-1"))
        check(restoredFromViewState.visibleGenerationIDs(
            ["generation-1", "generation-2"]) == ["generation-2"])

        var reconciled = restoredFromViewState
        reconciled.reconcile(availableIDs: ["generation-2"])
        check(reconciled.serializedIDs.isEmpty,
                     "deleted core nodes should not remain in hidden view state")

        reconciled.hide("generation-2")
        reconciled.restore("generation-2")
        check(!reconciled.isHidden("generation-2"))
        check(reconciled.visibleGenerationIDs(
            ["generation-1", "generation-2"]) == ["generation-1", "generation-2"])

        var removal = CanvasVisibilityState()
        removal.removeNode("prompt:removed")
        check(removal.isNodeRemoved("prompt:removed"))
        var savedRemoval = CanvasVisibilityState(
            removedNodeIDs: removal.serializedRemovedNodeIDs)
        check(savedRemoval.isNodeRemoved("prompt:removed"))
        savedRemoval.restoreRemovedNode("prompt:removed")
        check(!savedRemoval.isNodeRemoved("prompt:removed"))

        let position = CGPoint(x: 100, y: 200)
        let size = CGSize(width: 280, height: 180)
        let zoom: CGFloat = 2
        let offset = CGPoint(x: 40, y: 60)
        let start = CanvasGeometry.connectionStart(
            position: position, size: size, zoom: zoom, offset: offset)
        check(start.x == 800 && start.y == 640,
              "connection start must stay at the scaled node edge")

        let world = CGPoint(x: -75, y: 125)
        let screen = CanvasGeometry.screenPoint(
            world: world, zoom: zoom, offset: offset)
        let roundTrip = CanvasGeometry.worldPoint(
            screen: screen, zoom: zoom, offset: offset)
        check(abs(roundTrip.x - world.x) < 0.001
              && abs(roundTrip.y - world.y) < 0.001,
              "world/screen conversion must round-trip")

        let layoutWorld = CGPoint(x: 240, y: 240)
        var occupiedLayoutRects: [CGRect] = []
        for _ in 0..<24 {
            let spot = CanvasGeometry.freeSpot(
                near: layoutWorld, size: size, occupied: occupiedLayoutRects)
            let rect = CGRect(origin: spot, size: size)
                .insetBy(dx: -16, dy: -16)
            check(!occupiedLayoutRects.contains { rect.intersects($0) },
                  "free spot must keep searching beyond fixed offsets")
            occupiedLayoutRects.append(CGRect(origin: spot, size: size))
        }

        let crowdedSize = CGSize(width: 300, height: 180)
        let fixedOffsets = [
            CGPoint(x: 0, y: 0), CGPoint(x: 360, y: 0),
            CGPoint(x: -360, y: 0), CGPoint(x: 0, y: 240),
            CGPoint(x: 0, y: -240), CGPoint(x: 360, y: 240),
            CGPoint(x: -360, y: 240), CGPoint(x: 360, y: -240),
            CGPoint(x: -360, y: -240), CGPoint(x: 720, y: 0),
            CGPoint(x: -720, y: 0), CGPoint(x: 0, y: 480),
            CGPoint(x: 0, y: -480),
        ]
        let crowdedOccupied = fixedOffsets.map {
            CGRect(origin: $0, size: crowdedSize)
        }
        let crowdedViewport = CGRect(x: -325, y: -30,
                                     width: 650, height: 660)
        let crowdedSpot = CanvasGeometry.freeSpot(
            near: .zero, size: crowdedSize,
            occupied: crowdedOccupied, viewport: crowdedViewport)
        let crowdedRect = CGRect(origin: crowdedSpot, size: crowdedSize)
        check(crowdedViewport.contains(crowdedRect),
              "free spot must prefer a free position inside the viewport")
        let crowdedCandidate = crowdedRect.insetBy(dx: -16, dy: -16)
        check(!crowdedOccupied.contains { crowdedCandidate.intersects($0) },
              "viewport fallback must not overlap an occupied node")

        let largeViewport = CGRect(x: -15_000, y: -30,
                                   width: 30_000, height: 660)
        let largeSpot = CanvasGeometry.freeSpot(
            near: .zero, size: crowdedSize,
            occupied: crowdedOccupied, viewport: largeViewport)
        check(largeViewport.contains(CGRect(origin: largeSpot,
                                            size: crowdedSize)),
              "a large viewport must not skip the viewport search")

        let doubleLargeViewport = CGRect(x: 1000, y: 1000,
                                         width: 30_000, height: 30_000)
        let doubleLargeSpot = CanvasGeometry.freeSpot(
            near: .zero, size: crowdedSize,
            occupied: crowdedOccupied, viewport: doubleLargeViewport)
        check(doubleLargeViewport.contains(
                CGRect(origin: doubleLargeSpot, size: crowdedSize)),
              "a two-dimensional large viewport must not skip the search")

        let gridGapViewport = CGRect(x: 2000, y: -1000,
                                     width: 800, height: 1400)
        let gridGapOccupied = [
            CGRect(x: 2304, y: 121, width: 300, height: 180),
            CGRect(x: 2215, y: -924, width: 300, height: 180),
            CGRect(x: 2017, y: -524, width: 300, height: 180),
            CGRect(x: 2073, y: -217, width: 300, height: 180),
        ]
        let gridGapSpot = CanvasGeometry.freeSpot(
            near: .zero, size: crowdedSize,
            occupied: gridGapOccupied, viewport: gridGapViewport)
        check(gridGapViewport.contains(CGRect(origin: gridGapSpot,
                                               size: crowdedSize)),
              "a free rectangle between sampled grid points must stay inside")
        let knownFree = CGRect(x: 2000, y: -722,
                               width: crowdedSize.width, height: crowdedSize.height)
        let knownFreeExpanded = knownFree.insetBy(dx: -16, dy: -16)
        check(!gridGapOccupied.contains {
            knownFreeExpanded.intersects($0)
        }, "the regression fixture must contain a genuine free rectangle")

        let nearestViewport = CGRect(x: -325, y: -30,
                                     width: 650, height: 660)
        let nearestOccupied = [
            CGRect(x: -106, y: -1, width: 300, height: 180),
            CGRect(x: -79, y: 423, width: 300, height: 180),
        ]
        let nearestSpot = CanvasGeometry.freeSpot(
            near: .zero, size: crowdedSize,
            occupied: nearestOccupied, viewport: nearestViewport)
        check(nearestSpot.x == 25 && nearestSpot.y == 195,
              "the exact fallback must choose the free rectangle nearest to near")

        let centeredViewport = CGRect(x: -325, y: -330,
                                      width: 650, height: 660)
        let centeredSpot = CanvasGeometry.freeSpot(
            near: .zero, size: crowdedSize,
            occupied: [], viewport: centeredViewport)
        check(centeredSpot.x == 0 && centeredSpot.y == 0,
              "an empty viewport must keep the requested center position")

        // Keep the graph and prompt-edit regressions together: these are the
        // important boundary cases for the canvas ownership rules.
        let image = TestGeneration(id: "image", prompt: "prompt-image",
                                   outputAsset: "made-image")
        let video = TestGeneration(id: "video", prompt: "prompt-video",
                                   refs: ["made-image", "imported-image"])
        let generations = [image, video]
        check(CanvasGraph.isEmbeddedPrompt("prompt-image", generations: generations)
                && !CanvasGraph.isEmbeddedPrompt(
                    "prompt-unused", generations: generations),
              "only generation-owned prompts are embedded")

        let edges = CanvasGraph.derivedEdges(generations: generations)
        check(!edges.contains { $0.role == "prompt" }
                && edges.contains {
                    $0.from == "gen:image" && $0.to == "gen:video"
                }
                && edges.contains {
                    $0.from == "asset:imported-image" && $0.to == "gen:video"
                }
                && edges.contains {
                    $0.from == "gen:image" && $0.to == "asset:made-image"
                },
              "generated inputs connect directly while other assets keep their edges")

        let hiddenProducerEdges = CanvasGraph.derivedEdges(
            generations: generations, isHidden: { $0 == "image" })
        check(hiddenProducerEdges.contains {
            $0.from == "asset:made-image" && $0.to == "gen:video"
        } && !hiddenProducerEdges.contains {
            $0.from == "gen:image" && $0.to == "gen:video"
        }, "a hidden producer uses its visible result without a dangling direct edge")

        let hiddenPromptProducer = TestGeneration(
            id: "hidden-prompt-producer", outputAsset: "made-prompt")
        let promptConsumer = TestGeneration(
            id: "prompt-consumer", prompt: "made-prompt")
        let hiddenPromptGenerations = [hiddenPromptProducer, promptConsumer]
        let absentPromptEdges = CanvasGraph.derivedEdges(
            generations: hiddenPromptGenerations,
            isHidden: { $0 == "hidden-prompt-producer" }, visibleAssets: [])
        let visiblePromptEdges = CanvasGraph.derivedEdges(
            generations: hiddenPromptGenerations,
            isHidden: { $0 == "hidden-prompt-producer" },
            visibleAssets: ["made-prompt"])
        check(!absentPromptEdges.contains { $0.role == "prompt" }
                && visiblePromptEdges.contains {
                    $0.from == "asset:made-prompt" && $0.to == "gen:prompt-consumer"
                },
              "hidden prompt fallbacks never target a missing asset card")

        let externalPrompt = TestGeneration(
            id: "external-consumer", prompt: "external-prompt")
        let visibleExternalEdges = CanvasGraph.derivedEdges(
            generations: [externalPrompt], visibleAssets: ["external-prompt"])
        let absentExternalEdges = CanvasGraph.derivedEdges(
            generations: [externalPrompt], visibleAssets: [])
        check(visibleExternalEdges.contains {
            $0.from == "asset:external-prompt"
                && $0.to == "gen:external-consumer" && $0.role == "prompt"
        } && !absentExternalEdges.contains { $0.role == "prompt" },
              "only a visible external prompt asset gets a prompt edge")

        let removedResultEdges = CanvasGraph.derivedEdges(
            generations: generations, visibleAssets: [])
        check(!removedResultEdges.contains {
            $0.from == "gen:image" && $0.to == "asset:made-image"
        }, "a removed result card must not leave a dangling made edge")

        let bind = TestGeneration(id: "bind", outputAsset: "made-prompt")
        let consumer = TestGeneration(id: "consumer", prompt: "made-prompt")
        check(CanvasGraph.derivedEdges(generations: [bind, consumer]).contains {
            $0.from == "gen:bind" && $0.to == "gen:consumer" && $0.role == "prompt"
        }, "a generated prompt connects its producer to the consumer")

        let selfReference = TestGeneration(id: "self", refs: ["made-self"],
                                           outputAsset: "made-self")
        let selfEdges = CanvasGraph.derivedEdges(generations: [selfReference])
        check(!selfEdges.contains { $0.from == $0.to }
                && !selfEdges.contains {
                    $0.from == "asset:made-self" && $0.to == "gen:self"
                }, "a self-reference must not form a cycle")

        // Dragging from a pin recommends only nodes connectCanvas can
        // actually take: a generation needs a source asset and a fresh
        // link, a bound row takes text only, manual edges do not repeat,
        // and the source never connects to itself.
        struct ConnectionGeneration: CanvasConnectionGeneration {
            let id: String
            var prompt: String? = nil
            var refs: [String] = []
            var bound: Bool? = false
        }
        let connectNodes = [
            CanvasConnectNode(id: "asset:pic", kind: "asset", assetID: "pic"),
            CanvasConnectNode(id: "asset:other", kind: "asset", assetID: "other"),
            CanvasConnectNode(id: "prompt:words", kind: "prompt", assetID: "words"),
            CanvasConnectNode(id: "gen:video", kind: "generation", assetID: nil),
            CanvasConnectNode(id: "gen:linked", kind: "generation", assetID: nil),
            CanvasConnectNode(id: "gen:texted", kind: "generation", assetID: nil),
            CanvasConnectNode(id: "gen:bound", kind: "generation", assetID: nil),
            CanvasConnectNode(id: "gen:maker", kind: "generation", assetID: nil),
            CanvasConnectNode(id: "gen:orphan", kind: "generation", assetID: nil),
        ]
        let connectGenerations: [ConnectionGeneration] = [
            ConnectionGeneration(id: "video"),
            ConnectionGeneration(id: "linked", refs: ["pic"]),
            ConnectionGeneration(id: "texted", prompt: "words"),
            ConnectionGeneration(id: "bound", bound: true),
            ConnectionGeneration(id: "maker"),
        ]
        let connectEdges = [
            CanvasEdge(id: "edge:manual", from: "asset:pic", to: "asset:other",
                       role: "manual"),
        ]
        check(CanvasGraph.connectableTargets(
                from: "asset:pic", sourceAssetID: "pic", sourceIsText: false,
                nodes: connectNodes, generations: connectGenerations,
                existingEdges: connectEdges)
                == ["prompt:words", "gen:video", "gen:texted", "gen:maker"],
              "an asset recommends fresh generations only, not itself, a "
              + "linked or bound row, a duplicate manual edge, or a card "
              + "whose generation data is missing")
        check(CanvasGraph.connectableTargets(
                from: "gen:maker", sourceAssetID: nil, sourceIsText: false,
                nodes: connectNodes, generations: connectGenerations,
                existingEdges: connectEdges)
                == ["asset:pic", "asset:other", "prompt:words"],
              "an unrun generation source has no asset to link, so only "
              + "manual-edge cards are connectable")
        check(CanvasGraph.connectableTargets(
                from: "prompt:words", sourceAssetID: "words", sourceIsText: true,
                nodes: connectNodes, generations: connectGenerations,
                existingEdges: connectEdges)
                == ["asset:pic", "asset:other", "gen:video", "gen:linked",
                    "gen:bound", "gen:maker"],
              "a text source takes a bound row and every generation that "
              + "does not already hold it as prompt")
        check(CanvasGraph.connectableTargets(
                from: "asset:ghost", sourceAssetID: "ghost", sourceIsText: false,
                nodes: connectNodes, generations: connectGenerations,
                existingEdges: connectEdges).isEmpty,
              "a source card that is not on the board recommends nothing")

        // A pin dropped on the generation panel lands on its node, and a
        // pin dropped on empty canvas grows a downstream generation of
        // the source asset's kind (a prompt seeds an image).
        let panelRect = CanvasGeometry.generationPanelRect(
            nodeOrigin: CGPoint(x: 100, y: 200),
            nodeScreenSize: CGSize(width: 280, height: 180),
            panelSize: CGSize(width: 560, height: 360))
        check(panelRect.origin == CGPoint(x: -40, y: 392)
                && panelRect.size == CGSize(width: 560, height: 360),
              "the generation panel sits centred below its node, 12pt clear")
        check(CanvasGraph.newGenerationTargets(sourceAssetKind: "image")
                == ["image", "video"]
                && CanvasGraph.newGenerationTargets(sourceAssetKind: "video")
                    == ["video", "audio"]
                && CanvasGraph.newGenerationTargets(sourceAssetKind: "audio")
                    == ["audio", "video"]
                && CanvasGraph.newGenerationTargets(sourceAssetKind: "text")
                    == ["image", "video"]
                && CanvasGraph.newGenerationTargets(sourceAssetKind: nil).isEmpty,
              "a pin can grow every generation kind that reads the source")
        check(CanvasGraph.nextGenerationTarget(sourceAssetKind: "image") == "image"
                && CanvasGraph.nextGenerationTarget(sourceAssetKind: "video") == "video"
                && CanvasGraph.nextGenerationTarget(sourceAssetKind: "audio") == "audio"
                && CanvasGraph.nextGenerationTarget(sourceAssetKind: "text") == "image"
                && CanvasGraph.nextGenerationTarget(sourceAssetKind: nil) == nil
                && CanvasGraph.nextGenerationTarget(sourceAssetKind: "other") == nil,
              "an empty drop grows the generation kind the source feeds")

        // The connectable-node list hangs off the pulled pin: right of
        // it when there is room, flipped left near the viewport edge,
        // and clamped so it never leaves the viewport.
        let flipped = CanvasGeometry.connectionListOrigin(
            anchorPin: CGPoint(x: 1000, y: 400),
            listSize: CGSize(width: 260, height: 300),
            viewport: CGSize(width: 1200, height: 800))
        let clamped = CanvasGeometry.connectionListOrigin(
            anchorPin: CGPoint(x: 200, y: 100),
            listSize: CGSize(width: 260, height: 300),
            viewport: CGSize(width: 1200, height: 800))
        check(flipped == CGPoint(x: 728, y: 250)
                && clamped == CGPoint(x: 212, y: 8),
              "the connectable list flips left at the edge and clamps "
              + "into the viewport")

        let identityConflict = CanvasPromptEdit.decide(
            expectedPromptID: "old", expectedText: "draft",
            freshPromptID: "new", freshText: "external")
        let textConflict = CanvasPromptEdit.decide(
            expectedPromptID: "same", expectedText: "old",
            freshPromptID: "same", freshText: "external")
        let unreadable = CanvasPromptEdit.decide(
            expectedPromptID: "same", expectedText: "old",
            freshPromptID: "same", freshText: nil)
        let inconsistentSnapshot = CanvasPromptEdit.decide(
            expectedPromptID: nil, expectedText: "stale",
            freshPromptID: nil, freshText: "")
        var editor = CanvasPromptEditorState()
        editor.load(CanvasPromptEdit.Snapshot(promptID: "same", text: "old"))
        editor.edit(to: "local")
        editor.conflicted(CanvasPromptConflict(
            node: CanvasPromptEdit.Snapshot(promptID: "new", text: "external"),
            pending: nil))
        editor.edit(to: "local+")
        let conflictLatched = editor.conflict != nil
            && editor.acknowledged == CanvasPromptEdit.Snapshot(
                promptID: "same", text: "old") && editor.draft == "local+"
        let externalAvailable = editor.externalResolution()?.promptID == "new"
        let externalResolved = editor.useExternal()
            && editor.conflict == nil && editor.draft == "external"
        check(identityConflict == .conflict(promptID: "new")
                && textConflict == .conflict(promptID: "same")
                && unreadable == .conflict(promptID: "same")
                && inconsistentSnapshot == .conflict(promptID: nil)
                && conflictLatched && externalAvailable && externalResolved,
              "identity, text, and read failures cannot authorize stale writes")

        let reusePending = CanvasPromptEdit.decide(
            expectedPromptID: nil, expectedText: "", freshPromptID: nil,
            freshText: "", pendingPromptID: "pending",
            pendingExpectedText: "a", pendingFreshText: "a")
        let externalPending = CanvasPromptEdit.decide(
            expectedPromptID: nil, expectedText: "", freshPromptID: nil,
            freshText: "", pendingPromptID: "pending",
            pendingExpectedText: "a", pendingFreshText: "external")
        let linkedPending = CanvasPromptEdit.decide(
            expectedPromptID: nil, expectedText: "", freshPromptID: "pending",
            freshText: "external", pendingPromptID: "pending")
        var pendingEditor = CanvasPromptEditorState()
        pendingEditor.load(CanvasPromptEdit.Snapshot(promptID: nil, text: ""))
        pendingEditor.conflicted(CanvasPromptConflict(
            node: CanvasPromptEdit.Snapshot(promptID: nil, text: ""),
            pending: CanvasPromptEdit.Snapshot(
                promptID: "pending", text: "external")))
        pendingEditor.edit(to: "local+")
        let pendingRecoveryAvailable = pendingEditor.conflict != nil
            && pendingEditor.pendingResolution()?.text == "external"
        let externalFallbackResolved = pendingEditor.useExternal()
            && pendingEditor.conflict == nil
        check(reusePending == .write(promptID: "pending")
                && externalPending == .conflict(promptID: nil)
                && linkedPending == .conflict(promptID: "pending")
                && pendingRecoveryAvailable && externalFallbackResolved,
              "pending assets retry only while their last written text is intact")
    }
}
