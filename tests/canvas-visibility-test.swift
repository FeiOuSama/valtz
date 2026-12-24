import Foundation
import CoreGraphics

func check(_ condition: @autoclosure () -> Bool,
           _ message: String = "Canvas visibility regression failed") {
    if !condition() { fatalError(message) }
}

@main
struct CanvasVisibilityTests {
    static func main() {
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
    }
}
