import CoreGraphics

/// Every floating view on the canvas, in one z-order vocabulary.
enum CanvasOverlayKind: Hashable {
    case nodePicker
    case variants(String)
    case generationPanel(String)
    case connectionList
}

/// Multi-card alignment operations offered when a marquee selects more
/// than one card.
enum CanvasAlignMode: String, CaseIterable {
    case left, centerX, right, top, middleY, bottom
}

/// Pure coordinate conversions for the infinite canvas.
enum CanvasGeometry {
    static let overlayMargin: CGFloat = 8

    /// Deterministic stacking order for canvas overlays. Modal-ish lists
    /// sit above the generation panel, which sits above variant strips.
    static func overlayZIndex(_ kind: CanvasOverlayKind) -> Double {
        switch kind {
        case .nodePicker: return 1
        case .variants: return 2
        case .generationPanel: return 3
        case .connectionList: return 4
        }
    }

    /// Keep a floating panel inside the viewport with an edge margin.
    static func clampedRect(origin: CGPoint, size: CGSize,
                            viewport: CGSize) -> CGRect {
        let margin = overlayMargin
        let maxX = Swift.max(margin, viewport.width - size.width - margin)
        let maxY = Swift.max(margin, viewport.height - size.height - margin)
        return CGRect(
            origin: CGPoint(x: Swift.min(Swift.max(origin.x, margin), maxX),
                            y: Swift.min(Swift.max(origin.y, margin), maxY)),
            size: size)
    }

    /// Screen origin for a card of `screenSize`: unchanged while fully
    /// visible, shifted just inside the viewport otherwise. Used only on
    /// user-initiated placement so data refreshes never move the board.
    static func visibleScreenOrigin(_ origin: CGPoint,
                                    screenSize: CGSize,
                                    viewport: CGSize) -> CGPoint {
        guard viewport.width > 0, viewport.height > 0 else { return origin }
        let margin = overlayMargin
        var x = origin.x, y = origin.y
        if x < margin { x = margin }
        else if x + screenSize.width > viewport.width - margin {
            x = viewport.width - margin - screenSize.width
        }
        if y < margin { y = margin }
        else if y + screenSize.height > viewport.height - margin {
            y = viewport.height - margin - screenSize.height
        }
        return CGPoint(x: x, y: y)
    }

    /// Rectangle spanned by two opposite corners, in either direction.
    static func marqueeRect(from: CGPoint, to: CGPoint) -> CGRect {
        CGRect(
            x: Swift.min(from.x, to.x), y: Swift.min(from.y, to.y),
            width: abs(to.x - from.x), height: abs(to.y - from.y))
    }

    /// Cards whose screen rect intersects the marquee.
    static func nodesInMarquee(
        _ marquee: CGRect,
        rects: [(id: String, rect: CGRect)]) -> Set<String> {
        guard marquee.width > 0 || marquee.height > 0 else { return [] }
        return Set(rects.filter { $0.rect.intersects(marquee) }.map(\.id))
    }

    /// Cards whose screen rect intersects a padded viewport.
    static func cardsInViewport(
        _ rects: [(id: String, rect: CGRect)],
        viewport: CGRect,
        padding: CGFloat = 200
    ) -> Set<String> {
        let padded = viewport.insetBy(dx: -padding, dy: -padding)
        return Set(rects.filter { $0.rect.intersects(padded) }.map(\.id))
    }

    /// Whether a curved edge between two card rects can reach the padded
    /// viewport: when both ends lie past the same side, it cannot.
    static func edgeVisible(from: CGRect, to: CGRect,
                            viewport: CGRect,
                            padding: CGFloat = 200) -> Bool {
        let padded = viewport.insetBy(dx: -padding, dy: -padding)
        if from.maxX < padded.minX && to.maxX < padded.minX { return false }
        if from.minX > padded.maxX && to.minX > padded.maxX { return false }
        if from.maxY < padded.minY && to.maxY < padded.minY { return false }
        if from.minY > padded.maxY && to.minY > padded.maxY { return false }
        return true
    }

    /// Align selected card origins along one axis, leaving the other
    /// coordinate untouched.
    static func alignPositions(_ positions: [CGPoint],
                               mode: CanvasAlignMode) -> [CGPoint] {
        guard !positions.isEmpty else { return [] }
        let xs = positions.map(\.x), ys = positions.map(\.y)
        let targetX: CGFloat?
        let targetY: CGFloat?
        switch mode {
        case .left:   targetX = xs.min(); targetY = nil
        case .right:  targetX = xs.max(); targetY = nil
        case .centerX: targetX = xs.reduce(0, +) / CGFloat(xs.count)
                       targetY = nil
        case .top:    targetX = nil; targetY = ys.min()
        case .bottom: targetX = nil; targetY = ys.max()
        case .middleY: targetX = nil
                       targetY = ys.reduce(0, +) / CGFloat(ys.count)
        }
        return positions.map {
            CGPoint(x: targetX ?? $0.x, y: targetY ?? $0.y)
        }
    }

    static func screenPoint(world: CGPoint, zoom: CGFloat, offset: CGPoint) -> CGPoint {
        CGPoint(x: world.x * zoom + offset.x,
                y: world.y * zoom + offset.y)
    }

    static func worldPoint(screen: CGPoint, zoom: CGFloat, offset: CGPoint) -> CGPoint {
        let safeZoom = max(0.1, zoom)
        return CGPoint(x: (screen.x - offset.x) / safeZoom,
                       y: (screen.y - offset.y) / safeZoom)
    }

    static func connectionStart(position: CGPoint, size: CGSize,
                                zoom: CGFloat, offset: CGPoint) -> CGPoint {
        let origin = screenPoint(world: position, zoom: zoom, offset: offset)
        return CGPoint(x: origin.x + size.width * zoom,
                       y: origin.y + size.height * zoom / 2)
    }

    /// The generation panel's screen rect: centred on its node, 12pt
    /// below it, in screen space like the overlay that draws it.
    static func generationPanelRect(nodeOrigin: CGPoint,
                                    nodeScreenSize: CGSize,
                                    panelSize: CGSize) -> CGRect {
        CGRect(
            origin: CGPoint(
                x: nodeOrigin.x + nodeScreenSize.width / 2 - panelSize.width / 2,
                y: nodeOrigin.y + nodeScreenSize.height + 12),
            size: panelSize)
    }

    /// Where the connectable-node list hangs from a pulled pin: 12pt
    /// right of the pin, centred on it, flipped to the pin's left when
    /// the right side runs past the viewport, and clamped inside it.
    static func connectionListOrigin(anchorPin: CGPoint, listSize: CGSize,
                                     viewport: CGSize) -> CGPoint {
        var x = anchorPin.x + 12
        if x + listSize.width > viewport.width - 8 {
            x = anchorPin.x - listSize.width - 12
        }
        return clampedRect(
            origin: CGPoint(x: x, y: anchorPin.y - listSize.height / 2),
            size: listSize, viewport: viewport).origin
    }

    /// Find a free canvas position, preferring the current viewport. The
    /// fixed candidates keep the usual layout compact; if they are all
    /// occupied, expand a grid instead of repeatedly returning one point.
    static func freeSpot(near world: CGPoint, size: CGSize,
                         occupied: [CGRect], viewport: CGRect? = nil) -> CGPoint {
        let offsets: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 360, y: 0),
            CGPoint(x: -360, y: 0),
            CGPoint(x: 0, y: 240),
            CGPoint(x: 0, y: -240),
            CGPoint(x: 360, y: 240),
            CGPoint(x: -360, y: 240),
            CGPoint(x: 360, y: -240),
            CGPoint(x: -360, y: -240),
            CGPoint(x: 720, y: 0),
            CGPoint(x: -720, y: 0),
            CGPoint(x: 0, y: 480),
            CGPoint(x: 0, y: -480),
        ]

        func overlaps(_ candidate: CGPoint) -> Bool {
            let rect = CGRect(origin: candidate, size: size)
                .insetBy(dx: -16, dy: -16)
            return occupied.contains { rect.intersects($0) }
        }

        func candidate(_ offset: CGPoint) -> CGPoint {
            CGPoint(x: world.x + offset.x, y: world.y + offset.y)
        }

        for offset in offsets {
            let point = candidate(offset)
            let inside = viewport.map {
                $0.contains(CGRect(origin: point, size: size))
            } ?? true
            if inside && !overlaps(point) { return point }
        }

        // The fixed offsets are only a compact-layout hint. Before allowing
        // an off-screen fallback, look for a free rectangle in the viewport
        // itself, including positions aligned with its edges.
        if let viewport {
            let minX = viewport.minX
            let maxX = viewport.maxX - size.width
            let minY = viewport.minY
            let maxY = viewport.maxY - size.height
            let usableWidth = maxX - minX
            let usableHeight = maxY - minY
            if minX <= maxX && minY <= maxY,
               usableWidth.isFinite, usableHeight.isFinite {
                let stepX = max(1, size.width + 32)
                let stepY = max(1, size.height + 32)
                let columnCount = floor(usableWidth / stepX)
                let rowCount = floor(usableHeight / stepY)
                // Bound the number of candidates without giving up on large
                // viewports: increase the grid spacing to span the full
                // usable rectangle instead of skipping the search.
                if columnCount.isFinite, rowCount.isFinite,
                   columnCount >= 0, rowCount >= 0 {
                    let maxIntervals = 63
                    let columns = Int(min(columnCount, CGFloat(maxIntervals)))
                    let rows = Int(min(rowCount, CGFloat(maxIntervals)))
                    let gridStepX = columns > 0 && columnCount > CGFloat(columns)
                        ? usableWidth / CGFloat(columns) : stepX
                    let gridStepY = rows > 0 && rowCount > CGFloat(rows)
                        ? usableHeight / CGFloat(rows) : stepY
                    var candidates: [CGPoint] = []
                    for row in 0...rows {
                        for column in 0...columns {
                            candidates.append(CGPoint(
                                x: minX + CGFloat(column) * gridStepX,
                                y: minY + CGFloat(row) * gridStepY))
                        }
                    }
                    for x in [minX, maxX] {
                        for y in [minY, maxY] {
                            candidates.append(CGPoint(x: x, y: y))
                        }
                    }
                    candidates.sort { lhs, rhs in
                        let lhsDistance = (lhs.x - world.x) * (lhs.x - world.x)
                            + (lhs.y - world.y) * (lhs.y - world.y)
                        let rhsDistance = (rhs.x - world.x) * (rhs.x - world.x)
                            + (rhs.y - world.y) * (rhs.y - world.y)
                        if lhsDistance == rhsDistance {
                            if lhs.x == rhs.x { return lhs.y < rhs.y }
                            return lhs.x < rhs.x
                        }
                        return lhsDistance < rhsDistance
                    }
                    for point in candidates where !overlaps(point) {
                        return point
                    }
                }

                // Sampling is only a fast path: occupied rectangles can leave
                // a gap between any two sampled rows or columns. Search the
                // arrangement formed by their edges before going off-screen.
                func arrangementCoordinates(_ values: [CGFloat],
                                            minimum: CGFloat,
                                            maximum: CGFloat) -> [CGFloat] {
                    let sorted = values.filter {
                        $0.isFinite && $0 >= minimum && $0 <= maximum
                    }.sorted()
                    var unique: [CGFloat] = []
                    for value in sorted where unique.last != value {
                        unique.append(value)
                    }
                    var result = unique
                    for (lower, upper) in zip(unique, unique.dropFirst()) {
                        let middle = lower + (upper - lower) / 2
                        if middle > lower && middle < upper {
                            result.append(middle)
                        }
                    }
                    return result.sorted()
                }

                var criticalX: [CGFloat] = [minX, maxX]
                for rect in occupied {
                    criticalX.append(rect.minX - size.width - 16)
                    criticalX.append(rect.maxX + 16)
                }
                let exactX = arrangementCoordinates(
                    criticalX, minimum: minX, maximum: maxX)
                var exactCandidates: [CGPoint] = []
                for x in exactX {
                    // At a fixed x, only these rectangles can overlap the
                    // candidate. Their forbidden y intervals are open: touching
                    // an edge is not an intersection in CoreGraphics.
                    var intervals: [(lower: CGFloat, upper: CGFloat)] = []
                    for rect in occupied {
                        let lowerX = rect.minX - size.width - 16
                        let upperX = rect.maxX + 16
                        if lowerX < x && x < upperX {
                            intervals.append((
                                lower: rect.minY - size.height - 16,
                                upper: rect.maxY + 16))
                        }
                    }
                    intervals.sort {
                        if $0.lower == $1.lower { return $0.upper < $1.upper }
                        return $0.lower < $1.lower
                    }
                    var merged: [(lower: CGFloat, upper: CGFloat)] = []
                    for interval in intervals {
                        guard let last = merged.last else {
                            merged.append(interval)
                            continue
                        }
                        // Do not merge touching open intervals: their shared
                        // endpoint is still a valid free position.
                        if interval.lower < last.upper {
                            merged[merged.count - 1].upper =
                                max(last.upper, interval.upper)
                        } else {
                            merged.append(interval)
                        }
                    }
                    var criticalY: [CGFloat] = [minY, maxY]
                    for interval in merged {
                        criticalY.append(interval.lower)
                        criticalY.append(interval.upper)
                    }
                    let exactY = arrangementCoordinates(
                        criticalY, minimum: minY, maximum: maxY)
                    var intervalIndex = 0
                    for y in exactY {
                        while intervalIndex < merged.count,
                              y > merged[intervalIndex].upper {
                            intervalIndex += 1
                        }
                        let covered = intervalIndex < merged.count &&
                            merged[intervalIndex].lower < y &&
                            y < merged[intervalIndex].upper
                        if covered { continue }
                        exactCandidates.append(CGPoint(x: x, y: y))
                    }
                }
                exactCandidates.sort { lhs, rhs in
                    let lhsDistance = (lhs.x - world.x) * (lhs.x - world.x)
                        + (lhs.y - world.y) * (lhs.y - world.y)
                    let rhsDistance = (rhs.x - world.x) * (rhs.x - world.x)
                        + (rhs.y - world.y) * (rhs.y - world.y)
                    if lhsDistance == rhsDistance {
                        if lhs.x == rhs.x { return lhs.y < rhs.y }
                        return lhs.x < rhs.x
                    }
                    return lhsDistance < rhsDistance
                }
                for point in exactCandidates where !overlaps(point) {
                    return point
                }
            }
        }
        for offset in offsets {
            let point = candidate(offset)
            if !overlaps(point) { return point }
        }

        // A finite set of occupied rectangles cannot cover an infinite
        // grid. Keep expanding until a genuinely free position is found.
        let stepX = max(360, size.width + 32)
        let stepY = max(240, size.height + 32)
        var ring = 1
        while true {
            for column in -ring...ring {
                for row in -ring...ring where max(abs(column), abs(row)) == ring {
                    let point = CGPoint(
                        x: world.x + CGFloat(column) * stepX,
                        y: world.y + CGFloat(row) * stepY)
                    if !overlaps(point) { return point }
                }
            }
            ring += 1
        }
    }
}
