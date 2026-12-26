import Foundation

/// One input of a generation, with the role it will play in the model.
struct CanvasInputSlot: Equatable {
    let index: Int
    let role: String
    let assetID: String
    let kind: String?
}

/// Resolution constraints of one catalog model (from engine.vpipe).
struct CanvasModelLimits: Equatable, Decodable {
    let resolutions: [Int]?
    let align: Int
    let referenceShortEdge: Int?
}

/// Guidance that keeps resolution tiers inside a model's grid and range
/// without taking away the user's ability to choose a different size.
enum CanvasResolutionPolicy {
    static func dimensions(tier: String, ratio: (Int, Int) = (16, 9))
        -> (width: Int, height: Int)? {
        CanvasGraph.CanvasNodeAspect.dimensions(ratio: ratio, tier: tier)
    }

    static func tierFits(_ tier: String,
                         limits: CanvasModelLimits?) -> Bool {
        guard let dims = dimensions(tier: tier) else { return false }
        guard let limits else { return true }
        let align = max(1, limits.align)
        guard dims.width % align == 0 && dims.height % align == 0
        else { return false }
        if let maxSide = limits.resolutions?.max(),
           max(dims.width, dims.height) > maxSide + align {
            return false
        }
        return true
    }

    static func recommendedTier(limits: CanvasModelLimits?) -> String? {
        ["2k", "1.5k", "720", "1k", "480"].first {
            tierFits($0, limits: limits)
        }
    }
}

/// A pre-flight problem with a generation's inputs. Codes are stable so
/// the UI can explain them without re-implementing Core's rules.
struct CanvasIntentIssue: Equatable {
    let slotIndex: Int?
    let code: String
}

/// The parameters that determine a run's output and cost. Kept per node
/// so the canvas can show what changed since the last run.
struct CanvasRunParams: Equatable {
    let promptAssetID: String?
    let model: String
    let preference: String
    let width: Int
    let height: Int
    let seconds: Double
    let seed: Int64
    let refs: [String]
}

enum CanvasGenerationDiff {
    /// Stable field names that differ between two runs, in display order.
    static func changedFields(_ before: CanvasRunParams,
                              _ after: CanvasRunParams) -> [String] {
        var out: [String] = []
        if before.promptAssetID != after.promptAssetID {
            out.append("prompt")
        }
        if before.model != after.model { out.append("model") }
        if before.preference != after.preference {
            out.append("preference")
        }
        if before.width != after.width || before.height != after.height {
            out.append("size")
        }
        if before.seconds != after.seconds { out.append("seconds") }
        if before.seed != after.seed { out.append("seed") }
        if before.refs != after.refs { out.append("refs") }
        return out
    }
}

/// One typed interpretation of what a generation will actually consume:
/// its prompt, ordered reference slots and the mode that reads them.
/// Replaces scattered string checks in both canvas UI and connection logic.
struct CanvasGenerationIntent: Equatable {
    let target: String
    let mode: CanvasGenerationMode
    let keyframeRole: String?
    let promptSlot: String?
    let slots: [CanvasInputSlot]

    static func resolve(
        target: String,
        modelCapabilities: [String] = [],
        promptAssetID: String?,
        refs: [(id: String, kind: String?)],
        keyframes: String? = nil
    ) -> CanvasGenerationIntent {
        let descriptor = CanvasGraph.generationSlots(
            target: target, modelCapabilities: modelCapabilities,
            keyframes: keyframes)
        let slots = refs.enumerated().map { index, ref in
            CanvasInputSlot(
                index: index,
                role: CanvasGraph.referenceSlot(at: index, slots: descriptor),
                assetID: ref.id, kind: ref.kind)
        }
        return CanvasGenerationIntent(target: target,
                                      mode: descriptor.mode,
                                      keyframeRole: descriptor.keyframeRole,
                                      promptSlot: promptAssetID,
                                      slots: slots)
    }

    /// The model that will actually run: an explicit choice, or Auto's
    /// reference pick when the node has references (Core's
    /// `reference_model_("")`). Empty means Auto picks at run time.
    static func effectiveModel(
        explicitModel: String,
        autoPick: String,
        target: String,
        hasRefs: Bool
    ) -> String {
        if !explicitModel.isEmpty { return explicitModel }
        guard target == "video", hasRefs else { return "" }
        return autoPick
    }

    /// Pre-flight validation mirroring Core's `reads(target, kind)` and
    /// keyframe-count limits, plus asset availability.
    var issues: [CanvasIntentIssue] {
        issues(availability: [:])
    }

    /// `availability` maps asset IDs to whether their file is readable
    /// (linked originals that moved or went missing are false).
    func issues(availability: [String: Bool]) -> [CanvasIntentIssue] {
        var out: [CanvasIntentIssue] = []
        func accepts(_ kind: String?) -> Bool {
            guard let kind else { return true }
            switch target {
            case "image":
                return mode == .textOnly || kind == "image"
            case "video":
                if mode == .referenceToVideo {
                    return kind == "image" || kind == "video"
                        || kind == "audio"
                }
                return kind == "image" || kind == "video" || kind == "audio"
            case "audio":
                return kind == "audio" || kind == "video"
            default:
                return true
            }
        }
        if mode == .keyframes {
            let max = keyframeRole == "last" ? 1 : 2
            if slots.count > max {
                out.append(CanvasIntentIssue(slotIndex: max,
                                             code: "too-many-keyframes"))
            }
            for slot in slots where slot.kind != nil && slot.kind != "image" {
                out.append(CanvasIntentIssue(slotIndex: slot.index,
                                             code: "keyframe-not-image"))
            }
        } else {
            for slot in slots where !accepts(slot.kind) {
                out.append(CanvasIntentIssue(slotIndex: slot.index,
                                             code: "unsupported-kind"))
            }
        }
        for slot in slots where availability[slot.assetID] == false {
            out.append(CanvasIntentIssue(slotIndex: slot.index,
                                         code: "unavailable-reference"))
        }
        return out
    }
}
