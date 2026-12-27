import CoreGraphics
import Foundation

/// The generation fields needed to derive canvas connections. Keeping this
/// protocol small lets the graph rules be tested without loading AppKit.
protocol CanvasGenerateGraphNode {
    var id: String { get }
    var prompt: String? { get }
    var refs: [String] { get }
    var outputAsset: String? { get }
}

struct CanvasEdge: Identifiable, Hashable {
    let id: String
    let from: String
    let to: String
    let role: String
}

/// Whether an edge comes from Core's data flow (its slot label, such as
/// `base`, `first`, `last`, `reference` or `prompt`) or is only a
/// board-level manual connection.
enum CanvasEdgeRelation: Equatable {
    case dataFlow(slot: String)
    case manual
}

extension CanvasEdge {
    var relation: CanvasEdgeRelation {
        role == "manual" ? .manual : .dataFlow(slot: role)
    }
}

/// The generation fields the connection recommendation reads. `bound`
/// mirrors Core's bound row: a generation whose prompt brought its own
/// references takes no further media reference.
protocol CanvasConnectionGeneration {
    var id: String { get }
    var prompt: String? { get }
    var refs: [String] { get }
    var bound: Bool? { get }
}

/// A canvas card as the connection rules see it: its kind is the
/// `CanvasNodeKind` raw value.
struct CanvasConnectNode: Equatable {
    let id: String
    let kind: String
    let assetID: String?
}

/// How a generation reads its inputs. A clip may open/end on keyframe
/// pictures or draw on arbitrary reference media; that choice lives in
/// the model's capabilities, and is surfaced here as an explicit value.
enum CanvasGenerationMode: String, Equatable {
    case textOnly
    case keyframes
    case referenceToVideo
}

struct CanvasGenerationSlots: Equatable {
    let target: String
    let mode: CanvasGenerationMode
    /// For keyframe clips: whether the first picture is the opening or
    /// the closing frame.
    let keyframeRole: String?
}

/// One generation action a pin can create downstream of a source card.
/// Target, display title and symbol live together so adding a modality
/// does not require editing view-side string switches.
struct CanvasOperation: Equatable {
    let id: String
    let titleKey: String
    let symbol: String
    let target: String

    static let image = CanvasOperation(
        id: "image", titleKey: "New Picture Generation",
        symbol: "plus.circle", target: "image")
    static let video = CanvasOperation(
        id: "video", titleKey: "New Clip Generation",
        symbol: "film", target: "video")
    static let audio = CanvasOperation(
        id: "audio", titleKey: "New Sound Generation",
        symbol: "waveform", target: "audio")
}

/// A generation whose batch results are known, for lineage indexing.
protocol CanvasResultHost {
    var id: String { get }
    var resultAssets: [String] { get }
    var primaryAsset: String? { get }
    var refs: [String] { get }
}

/// One produced asset with its generating node and primary mark.
struct CanvasResultAsset: Equatable, Identifiable {
    var id: String { assetID }
    let assetID: String
    let generatorID: String
    let isPrimary: Bool
    let position: Int
}

/// Who produced an asset and who still consumes it.
struct CanvasAssetUsage: Equatable {
    let assetID: String
    var producerIDs: [String] = []
    var consumerIDs: [String] = []
}

enum CanvasAssetLifecycle {
    /// An asset is safe to remove only when no generation reads it.
    static func safeToRemove(_ usage: CanvasAssetUsage) -> Bool {
        usage.consumerIDs.isEmpty
    }
}

/// A frozen run's results, as archived by Core's reset/duplicate.
struct CanvasRunRecord: Equatable {
    let assets: [String]
    let primary: String?
}

enum CanvasRunHistory {
    /// Current results first, then archived runs in order, each asset
    /// once: a reset never makes a batch disappear from attribution.
    static func allResults(current: [String],
                           prior: [CanvasRunRecord]) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for assetID in current + prior.flatMap(\.assets)
        where seen.insert(assetID).inserted {
            out.append(assetID)
        }
        return out
    }
}

/// A Core atlas node, reduced to what the canvas needs: its asset
/// (for `a:` nodes) and the generate node it represents, if any.
struct CanvasAtlasNode: Equatable {
    let id: String
    let asset: String?
    let generateID: String?
    let into: String?
}

/// A Core atlas edge, reduced to its endpoints and role.
struct CanvasAtlasEdge: Equatable {
    let fromNode: String
    let toNode: String
    let kind: String
    let role: String?
    let index: Int?
}

/// Transient state for a double-click on empty canvas. The screen location
/// anchors the picker; the world location is used when a node is chosen.
struct CanvasBlankCanvasInteraction: Equatable {
    private(set) var nodePickerScreenLocation: CGPoint?
    private(set) var nodePickerWorldLocation: CGPoint?

    mutating func doubleClick(screenLocation: CGPoint, worldLocation: CGPoint) {
        nodePickerScreenLocation = screenLocation
        nodePickerWorldLocation = worldLocation
    }

    func nodePickerOrigin(viewport: CGSize, pickerSize: CGSize) -> CGPoint? {
        guard let screenLocation = nodePickerScreenLocation else { return nil }
        return CanvasGeometry.clampedRect(
            origin: screenLocation, size: pickerSize,
            viewport: viewport).origin
    }

    mutating func dismissNodePicker() {
        nodePickerScreenLocation = nil
        nodePickerWorldLocation = nil
    }
}

enum CanvasGraph {
    /// Every produced result in order, tied to its generating node.
    static func resultAssets<H: CanvasResultHost>(
        from hosts: [H]) -> [CanvasResultAsset] {
        var out: [CanvasResultAsset] = []
        for host in hosts {
            var seen: Set<String> = []
            for (index, assetID) in host.resultAssets.enumerated()
            where seen.insert(assetID).inserted {
                let primary = host.primaryAsset
                    ?? host.resultAssets.first
                out.append(CanvasResultAsset(
                    assetID: assetID, generatorID: host.id,
                    isPrimary: assetID == primary, position: index))
            }
        }
        return out
    }

    /// The chain of generating nodes upstream of `assetID`, nearest first.
    static func lineage<H: CanvasResultHost>(
        assetID: String, hosts: [H]) -> [String] {
        var visited: Set<String> = []
        var chain: [String] = []
        func walk(_ asset: String) {
            guard visited.insert(asset).inserted else { return }
            guard let producer = hosts.first(where: {
                $0.resultAssets.contains(asset)
            }) else { return }
            chain.append(producer.id)
            for ref in producer.refs { walk(ref) }
        }
        walk(assetID)
        return chain
    }

    static func assetUsage<H: CanvasResultHost>(
        for assetID: String, hosts: [H]) -> CanvasAssetUsage {
        CanvasAssetUsage(
            assetID: assetID,
            producerIDs: hosts.filter {
                $0.resultAssets.contains(assetID)
            }.map(\.id),
            consumerIDs: hosts.filter {
                !$0.resultAssets.contains(assetID)
                    && $0.refs.contains(assetID)
            }.map(\.id))
    }

    static func generationSlots(
        target: String,
        modelCapabilities: [String] = [],
        keyframes: String? = nil
    ) -> CanvasGenerationSlots {
        guard target == "video" else {
            return CanvasGenerationSlots(target: target, mode: .textOnly,
                                         keyframeRole: nil)
        }
        if modelCapabilities.contains("reference-to-video") {
            return CanvasGenerationSlots(target: target,
                                         mode: .referenceToVideo,
                                         keyframeRole: nil)
        }
        return CanvasGenerationSlots(
            target: target, mode: .keyframes,
            keyframeRole: keyframes == "last" ? "last" : "first")
    }

    /// The role of an input at `index` in a generation's row.
    static func referenceSlot(at index: Int,
                              slots: CanvasGenerationSlots,
                              isPrompt: Bool = false) -> String {
        if isPrompt { return "prompt" }
        switch slots.target {
        case "image":
            return index == 0 ? "base" : "reference"
        case "video":
            if slots.mode == .referenceToVideo { return "reference" }
            if keyframesRole(slots) == "last" && index == 0 { return "last" }
            if index == 0 { return "first" }
            if index == 1 { return "last" }
            return "reference"
        case "audio":
            return index == 0 ? "voice" : "reference"
        default:
            return "reference"
        }
    }

    private static func keyframesRole(_ slots: CanvasGenerationSlots) -> String? {
        slots.mode == .keyframes ? (slots.keyframeRole ?? "first") : nil
    }

    /// One ordered edge list for the board. Core's data-flow edges take
    /// precedence over manual annotations between the same two cards, so
    /// a connection is never drawn twice with contradictory meanings.
    static func unifiedEdges(derived: [CanvasEdge],
                             manual: [CanvasEdge]) -> [CanvasEdge] {
        struct EdgePair: Hashable { let from: String; let to: String }
        let derivedPairs = Set(derived.map {
            EdgePair(from: $0.from, to: $0.to)
        })
        return derived + manual.filter {
            !derivedPairs.contains(EdgePair(from: $0.from, to: $0.to))
        }
    }

    /// Move `items[from]` into the slot at `to`, shifting everything
    /// between; out-of-range or same-slot drags leave the order alone.
    static func reordered<T>(_ items: [T], from: Int, to: Int) -> [T] {
        guard items.indices.contains(from), items.indices.contains(to),
              from != to else { return items }
        var out = items
        let moved = out.remove(at: from)
        out.insert(moved, at: to)
        return out
    }

    /// Delete and Forward Delete are canvas commands only when no text field
    /// owns the keyboard. Keeping this decision pure makes the focus rule
    /// testable without AppKit.
    static func shouldHandleDelete(keyCode: UInt16, textEditing: Bool) -> Bool {
        !textEditing && (keyCode == 51 || keyCode == 117)
    }

    /// The aspect-ratio presets offered on an expanded generation node.
/// A manual ratio keeps the reference-resolution tier's longest side
/// and aligns the other side to the model's 16-pixel grid.
enum CanvasNodeAspect {
        static let ratios: [(label: String, width: Int, height: Int)] = [
            ("1:1", 1, 1), ("4:3", 4, 3), ("3:4", 3, 4),
            ("16:9", 16, 9), ("9:16", 9, 16),
            ("3:2", 3, 2), ("2:3", 2, 3),
        ]

        static func dimensions(ratio: (Int, Int), longestSide: Int)
            -> (width: Int, height: Int) {
            if ratio.0 >= ratio.1 {
                return (width: longestSide,
                        height: aligned(Double(longestSide) * Double(ratio.1)
                                            / Double(ratio.0)))
            }
            return (width: aligned(Double(longestSide) * Double(ratio.0)
                                        / Double(ratio.1)),
                    height: longestSide)
        }

        /// The known ratio behind stored dimensions, or nil for a custom
        /// size (including 0x0: follow the first reference).
        static func ratio(forWidth width: Int, height: Int) -> (Int, Int)? {
            guard width > 0, height > 0 else { return nil }
            for entry in ratios {
                let expected = Double(entry.width) / Double(entry.height)
                let actual = Double(width) / Double(height)
                if abs(expected - actual) / expected < 0.01 {
                    return (entry.width, entry.height)
                }
            }
            return nil
        }

        /// Longest side for a reference-resolution tier; nil follows the
        /// first reference at its own size or uses a short-side video tier.
        static func longestSide(forTier tier: String) -> Int? {
            switch tier {
            case "1k": return 1024
            case "1.5k": return 1536
            case "2k": return 2048
            default: return nil
            }
        }

        private static func aligned(_ value: Double) -> Int {
            max(16, Int((value / 16).rounded()) * 16)
        }

        /// Short side for a video resolution tier: 480p is about
        /// 848x480 and 720p 1280x720 at 16:9.
        static func shortSide(forTier tier: String) -> Int? {
            switch tier {
            case "480": return 480
            case "720": return 720
            default: return nil
            }
        }

        /// Dimensions for a tier at the chosen ratio. 1k/1.5k/2k name
        /// the longest side, while 480/720 name the short side.
        static func dimensions(ratio: (Int, Int), tier: String)
            -> (width: Int, height: Int)? {
            if let longestSide = longestSide(forTier: tier) {
                return dimensions(ratio: ratio, longestSide: longestSide)
            }
            guard let short = shortSide(forTier: tier) else { return nil }
            let long = aligned(Double(short)
                * Double(max(ratio.0, ratio.1))
                / Double(min(ratio.0, ratio.1)))
            return ratio.0 >= ratio.1 ? (width: long, height: short)
                                      : (width: short, height: long)
        }

        static func tier(forLongestSide longestSide: Int) -> String {
            if longestSide >= 1792 { return "2k" }
            if longestSide >= 1280 { return "1.5k" }
            if longestSide >= 900 { return "1k" }
            return "original"
        }

        /// The tier that reproduces stored dimensions: 480p/720p are
        /// recognised by their short side, the rest by longest side.
        static func tier(forWidth width: Int, height: Int) -> String {
            let short = min(width, height)
            if (short == 480 || short == 720),
               ratio(forWidth: width, height: height) != nil {
                return String(short)
            }
            return tier(forLongestSide: max(width, height))
        }

        /// The display size for an image node holding a real picture:
        /// its true ratio, fitted inside a 420x420 box and never
        /// narrower than 200pt, so small pictures stay legible.
        /// `maxWidth`/`maxHeight` additionally cap it to the viewport,
        /// so a grown node never runs off the visible canvas.
        static func imageNodeSize(pixelWidth: Int, pixelHeight: Int,
                                  maxWidth: CGFloat = 420,
                                  maxHeight: CGFloat = 420)
            -> CGSize {
            guard pixelWidth > 0, pixelHeight > 0 else {
                return CGSize(width: 280, height: 200)
            }
            var scale = min(maxWidth / Double(pixelWidth),
                            maxHeight / Double(pixelHeight))
            if Double(pixelWidth) * scale < 200 {
                scale = 200.0 / Double(pixelWidth)
            }
            // The min-width bump may push past the height cap: re-fit.
            if Double(pixelHeight) * scale > maxHeight {
                scale = maxHeight / Double(pixelHeight)
            }
            return CGSize(width: Double(pixelWidth) * scale,
                          height: Double(pixelHeight) * scale)
        }
    }

    /// The nodes a pin pulled from `sourceID` can actually connect to,
    /// so the drag can recommend them before the drop. A generation takes
    /// the source only with an asset (an unrun generation source has
    /// none), a link it does not already hold as prompt or reference, and
    /// a bound row only from text. Every other card takes a manual edge
    /// unless one already runs from the source. The source itself and a
    /// generation card whose data is missing never qualify.
    static func connectableTargets<G: CanvasConnectionGeneration>(
        from sourceID: String, sourceAssetID: String?, sourceIsText: Bool,
        nodes: [CanvasConnectNode], generations: [G],
        existingEdges: [CanvasEdge]) -> Set<String> {
        guard nodes.contains(where: { $0.id == sourceID }) else { return [] }
        var out: Set<String> = []
        for node in nodes where node.id != sourceID {
            if node.kind == "generation" {
                guard let sourceAssetID, node.id.hasPrefix("gen:"),
                      let generation = generations.first(where: {
                          $0.id == String(node.id.dropFirst(4))
                      }) else { continue }
                guard generation.prompt != sourceAssetID,
                      !generation.refs.contains(sourceAssetID) else { continue }
                if generation.bound == true && !sourceIsText { continue }
                out.insert(node.id)
            } else if !existingEdges.contains(where: {
                $0.from == sourceID && $0.to == node.id
            }) {
                out.insert(node.id)
            }
        }
        return out
    }

    /// The generation operations a pin can create downstream of a source
    /// asset, in order. Core's `reads(target, kind)` takes a picture for
    /// image and video, a clip for video and audio, a sound for audio and
    /// video; words seed image or video.
    static func newGenerationOperations(
        sourceAssetKind: String?) -> [CanvasOperation] {
        switch sourceAssetKind {
        case "image": return [.image, .video]
        case "video": return [.video, .audio]
        case "audio": return [.audio, .video]
        case "text":  return [.image, .video]
        default:      return []
        }
    }

    static func newGenerationTargets(sourceAssetKind: String?) -> [String] {
        newGenerationOperations(sourceAssetKind: sourceAssetKind)
            .map(\.target)
    }

    /// The primary generation a pin dropped on empty canvas grows
    /// downstream of a source asset. Nil when the source has no asset.
    static func nextGenerationTarget(sourceAssetKind: String?) -> String? {
        newGenerationTargets(sourceAssetKind: sourceAssetKind).first
    }

    /// A prompt owned by a generation is edited inside that generation, not
    /// as an independent canvas card.
    static func isEmbeddedPrompt<N: CanvasGenerateGraphNode>(
        _ assetID: String?, generations: [N]) -> Bool {
        guard let assetID else { return false }
        return generations.contains { $0.prompt == assetID }
    }

    /// Derive the visible graph. A reference produced by another generation
    /// connects the two generation cards directly; an imported/reference
    /// asset keeps its own card and edge. Every made result also has an edge
    /// from its producer so the result card is not isolated.
    static func derivedEdges<N: CanvasGenerateGraphNode>(
        generations: [N],
        isHidden: (String) -> Bool = { _ in false },
        visibleAssets: Set<String>? = nil,
        roleForReference: (N, String) -> String? = { _, _ in nil }) -> [CanvasEdge] {
        var out: [CanvasEdge] = []
        // `nil` is the pure-graph legacy mode used by callers that do not
        // have a board. The app passes the actual visible asset-card IDs so
        // removed cards never leave dangling edges.
        let hasVisibleAsset: (String) -> Bool = {
            visibleAssets?.contains($0) ?? true
        }
        for gen in generations where !isHidden(gen.id) {
            let to = "gen:\(gen.id)"
            for ref in gen.refs {
                // A node cannot meaningfully reference its own result. Apart
                // from being invalid input, that would make a two-edge cycle
                // with the made edge below.
                guard ref != gen.outputAsset else { continue }
                let source = generations.first {
                    $0.id != gen.id && $0.outputAsset == ref
                        && !isHidden($0.id)
                }
                if let source {
                    out.append(CanvasEdge(
                        id: "edge:ref:\(gen.id):\(ref)",
                        from: "gen:\(source.id)", to: to,
                        role: roleForReference(gen, ref) ?? "reference"))
                } else if hasVisibleAsset(ref) {
                    out.append(CanvasEdge(
                        id: "edge:ref:\(gen.id):\(ref)",
                        from: "asset:\(ref)", to: to,
                        role: roleForReference(gen, ref) ?? "reference"))
                }
            }
            if let prompt = gen.prompt, prompt != gen.outputAsset {
                let producers = generations.filter {
                    $0.id != gen.id && $0.outputAsset == prompt
                }
                if let source = producers.first(where: { !isHidden($0.id) }) {
                    out.append(CanvasEdge(
                        id: "edge:prompt:\(gen.id):\(prompt)",
                        from: "gen:\(source.id)", to: to, role: "prompt"))
                } else if hasVisibleAsset(prompt)
                            && (visibleAssets != nil || !producers.isEmpty) {
                    // The producer's card is hidden, but its made result asset
                    // can still be visible. An independently visible prompt
                    // asset also keeps its dependency without a producer.
                    out.append(CanvasEdge(
                        id: "edge:prompt:\(gen.id):\(prompt)",
                        from: "asset:\(prompt)", to: to, role: "prompt"))
                }
            }
            if let made = gen.outputAsset, hasVisibleAsset(made) {
                out.append(CanvasEdge(
                    id: "edge:made:\(gen.id):\(made)",
                    from: "gen:\(gen.id)", to: "asset:\(made)", role: "made"))
            }
        }
        return out
    }

    /// Project Core's atlas edges onto visible canvas cards. Only edges
    /// that touch a generation card survive: recipe `input` edges become
    /// asset-to-generation links, and a generate op's `made` edge becomes
    /// generation-to-result. Other atlas structure (layers, flatten
    /// notes) is not a canvas concept.
    static func coreEdges<G: CanvasGenerateGraphNode>(
        nodes: [CanvasAtlasNode], edges: [CanvasAtlasEdge],
        generations: [G],
        visibleAssetIDs: Set<String>? = nil,
        visibleGenerationIDs: Set<String>? = nil,
        roleForReference: (G, String) -> String? = { _, _ in nil }
    ) -> [CanvasEdge] {
        let byID = Dictionary(uniqueKeysWithValues:
            nodes.map { ($0.id, $0) })
        func assetID(for nodeID: String) -> String? {
            guard let node = byID[nodeID] else { return nil }
            if let asset = node.asset { return asset }
            if node.id.hasPrefix("a:") {
                return String(node.id.dropFirst(2))
            }
            return nil
        }
        func generateID(for nodeID: String) -> String? {
            guard let node = byID[nodeID] else { return nil }
            if let generateID = node.generateID { return generateID }
            if node.id.hasPrefix("g:") {
                return String(node.id.dropFirst(2))
            }
            return nil
        }
        func assetVisible(_ id: String) -> Bool {
            visibleAssetIDs?.contains(id) ?? true
        }
        func generationVisible(_ id: String) -> Bool {
            visibleGenerationIDs?.contains(id) ?? true
        }
        var out: [CanvasEdge] = []
        for edge in edges {
            switch edge.kind {
            case "input":
                guard let sourceAsset = assetID(for: edge.fromNode),
                      let targetGen = generateID(for: edge.toNode),
                      assetVisible(sourceAsset),
                      generationVisible(targetGen) else { continue }
                let role: String
                if edge.role == "prompt" {
                    role = "prompt"
                } else if let gen = generations.first(
                    where: { $0.id == targetGen }),
                    let refined = roleForReference(gen, sourceAsset) {
                    role = refined
                } else {
                    role = edge.role ?? "reference"
                }
                out.append(CanvasEdge(
                    id: "edge:core:\(edge.fromNode)->\(edge.toNode):\(role)",
                    from: "asset:\(sourceAsset)",
                    to: "gen:\(targetGen)", role: role))
            case "made":
                guard let sourceGen = generateID(for: edge.fromNode),
                      let targetAsset = assetID(for: edge.toNode),
                      generationVisible(sourceGen),
                      assetVisible(targetAsset) else { continue }
                out.append(CanvasEdge(
                    id: "edge:core:\(edge.fromNode)->\(edge.toNode):made",
                    from: "gen:\(sourceGen)",
                    to: "asset:\(targetAsset)", role: "made"))
            default:
                continue
            }
        }
        return out
    }
}

/// The decision for one prompt edit. The editor supplies the identity and
/// text it last displayed; Core may have changed since then.
enum CanvasPromptEdit {
    enum Decision: Equatable {
        case write(promptID: String?)
        case conflict(promptID: String?)
    }

    struct Snapshot: Equatable {
        var promptID: String?
        /// nil means that the asset exists but its text could not be read.
        /// An absent prompt is represented by `nil` ID and an empty string.
        var text: String?
    }

    struct PendingAsset: Equatable {
        var id: String
        /// The last text known to have been written by this editor.
        var expectedText: String
    }

    static func decide(
        expectedPromptID: String?,
        expectedText: String,
        freshPromptID: String?,
        freshText: String?,
        pendingPromptID: String? = nil,
        pendingExpectedText: String? = nil,
        pendingFreshText: String? = nil
    ) -> Decision {
        // An absent prompt has an empty snapshot. Reject inconsistent input
        // rather than treating a stale nonempty text as an unlinked prompt.
        guard expectedPromptID != nil || expectedText.isEmpty else {
            return .conflict(promptID: freshPromptID)
        }
        if let freshPromptID {
            // An unreadable asset is not an empty prompt. Never turn that
            // state into permission to overwrite it.
            guard let freshText else {
                return .conflict(promptID: freshPromptID)
            }
            // If our first link actually succeeded, the node now names our
            // pending asset. Reuse it only while its text is still the last
            // text we wrote; an external edit remains a conflict.
            if expectedPromptID == nil, pendingPromptID == freshPromptID,
               let pendingExpectedText, freshText == pendingExpectedText {
                return .write(promptID: freshPromptID)
            }
            guard freshPromptID == expectedPromptID,
                  freshText == expectedText else {
                return .conflict(promptID: freshPromptID)
            }
            return .write(promptID: freshPromptID)
        }
        // With no linked prompt there is no asset to read. Require the
        // explicit empty snapshot so a failed node/asset read cannot look like
        // an unlinked, empty prompt.
        guard expectedPromptID == nil, freshText?.isEmpty == true else {
            return .conflict(promptID: nil)
        }
        if let pendingPromptID {
            // The first create/link sequence may have failed after creating
            // an asset. Reuse that asset only if its last known text is still
            // intact; otherwise a later draft could overwrite an external edit.
            guard let pendingExpectedText, let pendingFreshText,
                  pendingFreshText == pendingExpectedText else {
                return .conflict(promptID: nil)
            }
            return .write(promptID: pendingPromptID)
        }
        return .write(promptID: nil)
    }
}

struct CanvasPromptConflict: Equatable {
    /// The freshly read generation snapshot, when one is available.
    var node: CanvasPromptEdit.Snapshot?
    /// For an unlinked generation, the externally edited pending asset. This
    /// gives the UI a safe recovery action that does not overwrite its text.
    var pending: CanvasPromptEdit.Snapshot?
}

struct CanvasPromptEditorState: Equatable {
    var draft = ""
    var acknowledged: CanvasPromptEdit.Snapshot?
    var conflict: CanvasPromptConflict?

    mutating func load(_ snapshot: CanvasPromptEdit.Snapshot) {
        draft = snapshot.text ?? ""
        acknowledged = snapshot
        conflict = nil
    }

    /// The TextField/Binding path deliberately does not resolve a conflict.
    /// Only an explicit recovery action may replace the draft or acknowledgement.
    mutating func edit(to value: String) {
        draft = value
    }

    mutating func save(_ snapshot: CanvasPromptEdit.Snapshot) {
        load(snapshot)
    }

    /// Record Core's last known state without touching the draft: the
    /// acknowledgement authorises the next commit, the draft is the
    /// user's words, and conflating them made a click that arrived
    /// before the first snapshot landed unable to commit at all.
    mutating func acknowledge(_ snapshot: CanvasPromptEdit.Snapshot) {
        acknowledged = snapshot
        conflict = nil
    }

    mutating func conflicted(_ value: CanvasPromptConflict) {
        conflict = value
    }

    func externalResolution() -> CanvasPromptEdit.Snapshot? {
        guard let node = conflict?.node, node.text != nil else { return nil }
        return node
    }

    func pendingResolution() -> CanvasPromptEdit.Snapshot? {
        guard let pending = conflict?.pending, pending.text != nil else {
            return nil
        }
        return pending
    }

    @discardableResult
    mutating func useExternal() -> Bool {
        guard let snapshot = externalResolution() else { return false }
        load(snapshot)
        return true
    }
}

enum CanvasGenerationPromptUpdate {
    case saved(CanvasPromptEdit.Snapshot)
    case conflict(CanvasPromptConflict)
    case failed
}
