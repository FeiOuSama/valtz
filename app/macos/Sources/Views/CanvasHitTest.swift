import CoreGraphics
import Foundation

/// What a point on the canvas belongs to. One vocabulary shared by
/// gesture starts, drops and overlay hit tests.
enum CanvasTarget: Equatable {
    case canvas
    case pin(String)
    case node(String)
    case panel(String)
}

/// What a press-and-drag on the canvas does.
enum CanvasDragKind: Equatable {
    case canvas
    case pin(String)
    case node
}

/// Pure hit-test priority for the infinite canvas: floating panels first,
/// then output pins, then the frontmost card, then empty canvas. Keeping
/// this in one place stops gestures and drop targets from disagreeing.
enum CanvasHitRules {
    /// Screen points around a pin's centre that start a connection.
    static let pinRadius: CGFloat = 24

    static func nearPin(_ point: CGPoint,
                        pins: [(id: String, center: CGPoint)]) -> String? {
        pins.first { pin in
            hypot(point.x - pin.center.x, point.y - pin.center.y) <= pinRadius
        }?.id
    }

    static func hit(point: CGPoint,
                    pins: [(id: String, center: CGPoint)],
                    nodes: [(id: String, rect: CGRect)],
                    panels: [(id: String, rect: CGRect)]) -> CanvasTarget {
        if let panel = panels.last(where: { $0.rect.contains(point) }) {
            return .panel(panel.id)
        }
        if let pin = nearPin(point, pins: pins) { return .pin(pin) }
        if let node = nodes.last(where: { $0.rect.contains(point) }) {
            return .node(node.id)
        }
        return .canvas
    }

    static func dragKind(start: CGPoint,
                         pins: [(id: String, center: CGPoint)]) -> CanvasDragKind {
        nearPin(start, pins: pins).map { .pin($0) } ?? .node
    }
}