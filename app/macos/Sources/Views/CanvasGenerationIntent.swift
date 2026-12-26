import Foundation

/// One input of a generation, with the role it will play in the model.
struct CanvasInputSlot: Equatable {
    let index: Int
    let role: String
    let assetID: String
    let kind: String?
}

/// A pre-flight problem with a generation's inputs. Codes are stable so
/// the UI can explain them without re-implementing Core's rules.
struct CanvasIntentIssue: Equatable {
    let slotIndex: Int?
    let code: String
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

    /// Pre-flight validation mirroring Core's `reads(target, kind)` and
    /// keyframe-count limits (core/src/controller/generate-nodes.cc).
    var issues: [CanvasIntentIssue] {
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
        return out
    }
}
