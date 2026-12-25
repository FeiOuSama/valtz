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
        check(CanvasGraph.CanvasNodeAspect.longestSide(forTier: "1k") == 1024
                && CanvasGraph.CanvasNodeAspect.longestSide(forTier: "1.5k") == 1536
                && CanvasGraph.CanvasNodeAspect.longestSide(forTier: "2k") == 2048
                && CanvasGraph.CanvasNodeAspect.longestSide(forTier: "original") == nil
                && CanvasGraph.CanvasNodeAspect.tier(forLongestSide: 2000) == "2k"
                && CanvasGraph.CanvasNodeAspect.tier(forLongestSide: 1300) == "1.5k"
                && CanvasGraph.CanvasNodeAspect.tier(forLongestSide: 900) == "1k",
              "reference-resolution tiers map to longest sides and back")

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
