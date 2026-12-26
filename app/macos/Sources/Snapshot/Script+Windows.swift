import AppKit
import AVKit
import Carbon.HIToolbox
import ImageIO
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

// The snapshot run (VALTZ_SNAPSHOT_*), in parts: Bypass, steppers, Tab, the intro, shortcuts, Start Over, windows,
// Save…, Share, the compare, zoom, search, the Log, the trainer.

extension AppDelegate {
    @MainActor
    func snapshotWindows(env: [String: String], path: String,
                         delay: Double) async {
        // Start Over, straight through (no confirmation).
        // Bypass held ("adjust", "place", "turn"; comma-separated), as
        // its button does while pressed.
        if let m = model, let spec = env["VALTZ_SNAPSHOT_BYPASS"] {
            for part in spec.split(separator: ",") {
                switch part {
                case "adjust": m.setBypass(.adjust, true)
                case "place": m.setBypass(.place, true)
                case "turn": m.setBypass(.turn, true)
                default: break
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        // Focus the field `name` names (its placeholder, in any
        // window -- Custom's panel is a popover) and click the
        // stepper beside it: "Steps:up:2" (events sent to the window,
        // not the pointer). The summary's `tuning=` says what took.
        if let spec = env["VALTZ_SNAPSHOT_STEPPER"] {
            let p = spec.split(separator: ":").map(String.init)
            if p.count >= 2 {
                try? await Task.sleep(for: .milliseconds(600))
                await Self.clickStepper(field: p[0], up: p[1] == "up",
                                        times: p.count > 2
                                            ? Int(p[2]) ?? 1 : 1)
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
        // Tab through the text fields from the one `start` names (its
        // placeholder), as the key does: the order focus takes.
        if let spec = env["VALTZ_SNAPSHOT_TABS"] {
            let parts = spec.split(separator: ",").map(String.init)
            let n = parts.count > 1 ? Int(parts[1]) ?? 8 : 8
            try? await Task.sleep(for: .milliseconds(500))
            let order = await Self.tabOrder(from: parts.first ?? "",
                                            count: n)
            FileHandle.standardError.write(Data(
                "snapshot: tabs=\(order.joined(separator: " > "))\n"
                    .utf8))
        }
        // THE INTRO (DESIGN §10e), driven: "begin" (as Replay Intro),
        // "continue", "use:<image|video|voice|music|agent>", "tour"
        // (Continue to Tour), "skipsetup", "skip" (the bubble's Skip
        // Step), "chapter" (its Skip Chapter), "key:right|sright" (→ ⇧→
        // posted), "target" (a click posted at the current target), "off"
        // (a click posted elsewhere in its window: held back), "esc",
        // "until:<step id>@<s>", "wait:<s>", "dismiss" -- each printing
        // `snapshot: intro <step> open= screen= uses= todo= tour=
        // target= skipped= chip= windows=`.
        if let spec = env["VALTZ_SNAPSHOT_INTRO"] {
            let intro = Onboarding.shared
            for raw in spec.split(separator: ";").map(String.init) {
                let kv = raw.split(separator: ":", maxSplits: 1)
                    .map(String.init)
                let arg = kv.count > 1 ? kv[1] : ""
                switch kv[0] {
                case "begin": intro.begin(replay: true)
                case "continue": intro.continueFromWelcome()
                case "use":
                    if let u = Onboarding.UseCase(rawValue: arg) {
                        intro.toggle(u)
                    }
                case "tour": intro.continueToTour(skipped: false)
                case "skipsetup": intro.continueToTour(skipped: true)
                case "skip": TourEngine.active?.skip()
                case "chapter": TourEngine.active?.skipChapter()
                // "nav": the tour window's navigation bar hidden (or
                // shown), as ☰ does.
                case "nav": intro.demo?.toggleNav()
                // "key:right" / "key:sright": → / ⇧→ posted, as typed.
                case "key":
                    if let w = intro.demo?.editorWindow ?? NSApp.keyWindow
                        ?? NSApp.windows.first(where: { $0.isVisible }),
                       let ev = NSEvent.keyEvent(
                           with: .keyDown, location: .zero,
                           modifierFlags: arg == "sright" ? [.shift] : [],
                           timestamp: 0, windowNumber: w.windowNumber,
                           context: nil, characters: "\u{F703}",
                           charactersIgnoringModifiers: "\u{F703}",
                           isARepeat: false, keyCode: 124) {
                        NSApp.postEvent(ev, atStart: false)
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                case "download": intro.downloadRequired()
                case "around": intro.showAround()
                case "cancelall": intro.cancelBatch()
                case "dismiss": intro.dismiss()
                case "target", "off":
                    intro.hookClick(onTarget: kv[0] == "target")
                    try? await Task.sleep(for: .milliseconds(600))
                case "esc":
                    // A scripted run is never active: no key window.
                    if let w = intro.demo?.editorWindow ?? NSApp.keyWindow
                        ?? NSApp.windows.first(where: { $0.isVisible }),
                       let ev = NSEvent.keyEvent(
                           with: .keyDown, location: .zero,
                           modifierFlags: [], timestamp: 0,
                           windowNumber: w.windowNumber, context: nil,
                           characters: "\u{1b}",
                           charactersIgnoringModifiers: "\u{1b}",
                           isARepeat: false, keyCode: 53) {
                        NSApp.postEvent(ev, atStart: false)
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                case "until":
                    let p2 = arg.split(separator: "@").map(String.init)
                    let secs = p2.count > 1 ? Double(p2[1]) ?? 10 : 10
                    for _ in 0..<Int(secs * 10) {
                        if TourEngine.active?.current?.id == p2[0] { break }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                case "wait":
                    try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
                // "draw:<file.png>": the intro's window if open, else the
                // tour's target's window -- its child windows (the
                // tour's layer and bubble) drawn over it, as on screen.
                case "draw": intro.hookDraw(arg)
                default: break
                }
                try? await Task.sleep(for: .milliseconds(400))
                print(intro.hookSummary(raw))
            }
        }
        // ⌘? held ("hold:<s>": its key let go after s seconds;
        // "holdcmd:<s>": ⌘ let go; "menu:<s>": Help › Keyboard
        // Shortcuts, then a key) -- posted through the app's event
        // path: "snapshot: shortcuts held shown= windows= hints=", then
        // "released shown=". The labels are a window of their own:
        // capture it by its number (`windows=` parent:labels) while
        // held.
        if let spec = env["VALTZ_SNAPSHOT_SHORTCUTS"],
           let w = model?.editorWindow {
            let p = spec.split(separator: ":").map(String.init)
            let hold = p.count > 1 ? Double(p[1]) ?? 2 : 2
            func post(_ type: NSEvent.EventType,
                      _ flags: NSEvent.ModifierFlags,
                      _ chars: String, _ code: UInt16) {
                if let e = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: w.windowNumber, context: nil,
                    characters: chars,
                    charactersIgnoringModifiers: type == .flagsChanged
                        ? "" : "/",
                    isARepeat: false, keyCode: code) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
            if p[0] == "menu" {
                ShortcutHints.shared.showLatched()
            } else {
                post(.keyDown, [.command, .shift], "?", 44)
            }
            try? await Task.sleep(for: .milliseconds(500))
            let overlays = NSApp.windows.filter {
                $0 is ShortcutHintWindow && $0.isVisible
            }
            FileHandle.standardError.write(Data(
                "snapshot: shortcuts held shown=\(ShortcutHints.shared.shown) windows=\(overlays.map { "\($0.parent?.windowNumber ?? 0):\($0.windowNumber)" }.joined(separator: ",")) hints=\(ShortcutHints.shared.summary.replacingOccurrences(of: " ", with: "|"))\n".utf8))
            try? await Task.sleep(for: .seconds(hold))
            switch p[0] {
            case "holdcmd": post(.flagsChanged, [.shift], "", 55)
            case "menu": post(.keyDown, [], "a", 0)
            default:
                // As fingers let go: the key, then ⇧ and ⌘.
                post(.keyUp, [.command, .shift], "?", 44)
                post(.flagsChanged, [.command], "", 56)
            }
            try? await Task.sleep(for: .milliseconds(400))
            FileHandle.standardError.write(Data(
                "snapshot: shortcuts released shown=\(ShortcutHints.shared.shown)\n".utf8))
        }
        // Canvas disconnect regression: removing a card must not make its
        // generation reference impossible to unlink from the inspector.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_DISCONNECT"] != nil {
            guard let core = m.core, let projectID = m.projectId,
                  let imagePath = env["VALTZ_SNAPSHOT_CANVAS_DISCONNECT_IMAGE"]
            else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-disconnect setup=failed\n".utf8))
                return
            }
            let url = URL(fileURLWithPath: imagePath)
            let job = m.importFiles([url], placement: "copy")
            let imported = await m.importedAssets([url], job: job)
            guard let assetID = imported.compactMap({ $0 }).first else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-disconnect setup=failed\n".utf8))
                return
            }
            let added = core.generateNode(project: projectID, "add",
                                          ["target": "image",
                                           "assets": [assetID]])
            guard added.ok,
                  let payload = added.payload["node"] as? [String: Any],
                  let generationID = payload["id"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-disconnect setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            let assetNodeID = "asset:\(assetID)"
            for _ in 0..<40 where m.canvasGenerateNode(generationID) == nil
                || m.canvasNode(id: assetNodeID) == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard m.canvasGenerateNode(generationID)?.refs.contains(assetID) == true,
                  m.canvasNode(id: assetNodeID) != nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-disconnect setup=failed\n".utf8))
                return
            }
            m.removeCanvasNode(assetNodeID)
            m.disconnectCanvas(from: assetNodeID, to: "gen:\(generationID)")
            let got = core.generateNode(project: projectID, "get",
                                        ["node": generationID])
            guard got.ok,
                  let node = got.payload["node"] as? [String: Any] else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-disconnect setup=failed\n".utf8))
                return
            }
            let refs = node["refs"] as? [String] ?? []
            FileHandle.standardError.write(Data(
                "snapshot: canvas-disconnect asset=\(assetID) generation=\(generationID) stillLinked=\(refs.contains(assetID)) cardPresent=\(m.canvasNode(id: assetNodeID) != nil)\n".utf8))
        }
        // Canvas run regression: one Run must commit the draft prompt and
        // start in one click. The started node must be adopted from the
        // start reply itself, not only from the asynchronous atlas reload
        // that follows it -- otherwise a click can commit the prompt and
        // leave the node looking unrun until a second click.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_RUN"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-run setup=failed\n".utf8))
                return
            }
            let added = core.generateNode(project: projectID, "add",
                                          ["target": "image"])
            guard added.ok,
                  let payload = added.payload["node"] as? [String: Any],
                  let generationID = payload["id"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-run setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            for _ in 0..<40 where m.canvasGenerateNode(generationID) == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard m.canvasGenerateNode(generationID) != nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-run setup=failed\n".utf8))
                return
            }
            let prompt = "canvas run regression probe"
            let committed = m.setCanvasGenerationPrompt(
                generationID, prompt, expectedPromptID: nil,
                expectedText: "")
            guard case .saved = committed,
                  let linked = m.canvasGenerateNode(generationID),
                  linked.prompt != nil else {
                let got = core.generateNode(project: projectID, "get",
                                            ["node": generationID])
                let corePrompt = (got.payload["node"] as? [String: Any])?["prompt"] as? String
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-run commit=failed committed=\(committed) uiPrompt=\(m.canvasGenerateNode(generationID)?.prompt ?? "-") corePrompt=\(corePrompt ?? "-") coreOK=\(got.ok) coreMsg=\(got.message)\n".utf8))
                return
            }
            m.startCanvasGeneration(generationID)
            // No sleep: the start reply must already show as started.
            let startedNow = m.canvasGenerateNode(generationID)?.started != nil
            FileHandle.standardError.write(Data(
                "snapshot: canvas-run generation=\(generationID) committed=true startedSync=\(startedNow)\n".utf8))
        }
        // Single-source regression: a local write must be reflected in
        // canvasGenerateNodes when it returns, not only after the
        // asynchronous atlas refresh. Core is the only source; the UI
        // list is a projection adopted from each write's reply.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_SYNC"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-sync setup=failed\n".utf8))
                return
            }
            let added = core.generateNode(project: projectID, "add",
                                          ["target": "image"])
            guard added.ok,
                  let payload = added.payload["node"] as? [String: Any],
                  let generationID = payload["id"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-sync setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            for _ in 0..<40 where m.canvasGenerateNode(generationID) == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard m.canvasGenerateNode(generationID) != nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-sync setup=failed\n".utf8))
                return
            }
            m.setCanvasGeneration(generationID,
                                  ["width": 1024, "height": 1024])
            // No sleep: the set reply must already show in the UI list.
            let setSync = m.canvasGenerateNode(generationID)?.width == 1024
            let countBefore = m.canvasGenerateNodes.count
            m.duplicateCanvasGeneration(generationID)
            // No sleep: the duplicate must already be in the UI list.
            let duplicateSync = m.canvasGenerateNodes.count > countBefore
            m.deleteCanvasGeneration(generationID)
            // No sleep: the removal must already be out of the UI list.
            let deleteSync = m.canvasGenerateNode(generationID) == nil
            FileHandle.standardError.write(Data(
                "snapshot: canvas-sync generation=\(generationID) setSync=\(setSync) duplicateSync=\(duplicateSync) deleteSync=\(deleteSync)\n".utf8))
        }
        // Canvas thumbnail refresh regression: change a real composition's
        // source without changing its asset ID. Core must draw the new source;
        // the already-visible canvas card must not keep the old thumbnail.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_THUMB_REFRESH"] != nil {
            guard let core = m.core, let projectID = m.projectId,
                  let imagePath = env["VALTZ_SNAPSHOT_CANVAS_THUMB_IMAGE"],
                  let replacementPath = env["VALTZ_SNAPSHOT_CANVAS_THUMB_REPLACEMENT"]
            else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed\n".utf8))
                return
            }
            let redURL = URL(fileURLWithPath: imagePath)
            let redJob = m.importFiles([redURL], placement: "copy")
            let redImported = await m.importedAssets([redURL], job: redJob)
            guard let redID = redImported.compactMap({ $0 }).first else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed\n".utf8))
                return
            }
            let blueURL = URL(fileURLWithPath: replacementPath)
            let blueJob = m.importFiles([blueURL], placement: "copy")
            let blueImported = await m.importedAssets([blueURL], job: blueJob)
            guard let blueID = blueImported.compactMap({ $0 }).first else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed\n".utf8))
                return
            }
            let made = core.assetOp(project: projectID, "modify", [
                "asset": redID, "name": "canvas thumbnail probe",
            ])
            guard made.ok, let compositionID = made["asset"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed\n".utf8))
                return
            }
            m.reloadAssets(force: true)
            for _ in 0..<40 where m.asset(id: compositionID) == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let initial = m.asset(id: compositionID),
                  initial.layerStack.first?.source == redID else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            m.canvasViewportSize = CGSize(width: 1200, height: 800)
            m.canvasZoom = 1
            m.canvasOffset = .zero
            guard let nodeID = m.addCanvasNode(
                      kind: .asset, target: compositionID,
                      at: CGPoint(x: 40, y: 40)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed\n".utf8))
                return
            }
            for _ in 0..<40 where m.canvasNode(id: nodeID) == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(1200))
            let beforePath = env["VALTZ_SNAPSHOT_CANVAS_THUMB_BEFORE"]
                ?? "/tmp/canvas-thumb-before.png"
            let afterPath = env["VALTZ_SNAPSHOT_CANVAS_THUMB_AFTER"]
                ?? "/tmp/canvas-thumb-after.png"
            func capture(_ path: String) -> Bool {
                guard let win = NSApp.windows.first(where: {
                    $0.isVisible && EditorWindows.shared.isEditor($0)
                }), let content = win.contentView else { return false }
                NSApp.updateWindows()
                win.displayIfNeeded()
                let view = content.superview ?? content
                view.setNeedsDisplay(view.bounds)
                view.displayIfNeededIgnoringOpacity()
                guard let rep = view.bitmapImageRepForCachingDisplay(
                    in: view.bounds) else { return false }
                view.cacheDisplay(in: view.bounds, to: rep)
                guard let png = rep.representation(using: .png, properties: [:])
                else { return false }
                return (try? png.write(to: URL(fileURLWithPath: path))) != nil
            }
            guard capture(beforePath) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed capture=before\n".utf8))
                return
            }
            // A reversible visible change proves that this capture path is
            // not returning a stale cached window.
            let savedOffset = m.canvasOffset
            m.canvasOffset = CGPoint(x: savedOffset.x + 20, y: savedOffset.y)
            try? await Task.sleep(for: .milliseconds(500))
            let sanityPath = beforePath + ".sanity.png"
            guard capture(sanityPath),
                  (try? Data(contentsOf: URL(fileURLWithPath: beforePath))) !=
                  (try? Data(contentsOf: URL(fileURLWithPath: sanityPath)))
            else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed capture=stale\n".utf8))
                return
            }
            m.canvasOffset = savedOffset
            try? await Task.sleep(for: .milliseconds(500))
            let beforeCoreURL = await Task.detached(priority: .utility) {
                core.thumbnail(project: projectID, asset: compositionID,
                               maxPixels: 240)
            }.value
            guard let beforeCoreData = beforeCoreURL.flatMap({
                try? Data(contentsOf: $0)
            }) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed core=before\n".utf8))
                return
            }
            let switched = core.layerOp(project: projectID, asset: compositionID,
                                        "source", layer: "",
                                        extra: ["source": blueID])
            guard switched.ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed switch=\(switched.message)\n".utf8))
                return
            }
            m.reloadAssets(force: true)
            var current = m.asset(id: compositionID)
            for _ in 0..<40 where current?.layerStack.first?.source != blueID {
                try? await Task.sleep(for: .milliseconds(100))
                current = m.asset(id: compositionID)
            }
            guard let current, current.layerStack.first?.source == blueID else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed source\n".utf8))
                return
            }
            try? await Task.sleep(for: .milliseconds(1200))
            let afterCoreURL = await Task.detached(priority: .utility) {
                core.thumbnail(project: projectID, asset: compositionID,
                               maxPixels: 240)
            }.value
            guard let afterCoreData = afterCoreURL.flatMap({
                try? Data(contentsOf: $0)
            }), capture(afterPath) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-refresh setup=failed capture=after\n".utf8))
                return
            }
            let beforeUI = try? Data(contentsOf: URL(fileURLWithPath: beforePath))
            let afterUI = try? Data(contentsOf: URL(fileURLWithPath: afterPath))
            FileHandle.standardError.write(Data(
                "snapshot: canvas-thumb-refresh node=\(nodeID) sameID=true sourceChanged=true captureSanity=true versionAdvanced=\(current.modified != initial.modified || current.head != initial.head) coreChanged=\(beforeCoreData != afterCoreData) uiChanged=\(beforeUI != afterUI) before=\(beforePath) after=\(afterPath) coreBefore=\(beforeCoreURL?.path ?? "-") coreAfter=\(afterCoreURL?.path ?? "-") initialStamp=\(initial.modified)/\(initial.head) currentStamp=\(current.modified)/\(current.head)\n".utf8))
            if env["VALTZ_SNAPSHOT_CANVAS_THUMB_ADJUST"] != nil {
                var adjustment = ImageAdjustments()
                adjustment.exposure = 2
                let changed = core.setAdjustments(
                    project: projectID, asset: compositionID,
                    layer: "", adjustment)
                guard changed.ok else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-thumb-adjust setup=failed adjust=\(changed.message)\n".utf8))
                    return
                }
                m.reloadAssets(force: true)
                var adjustedAsset = m.asset(id: compositionID)
                for _ in 0..<40
                    where adjustedAsset?.adjustments(layer: "").exposure != 2 {
                    try? await Task.sleep(for: .milliseconds(100))
                    adjustedAsset = m.asset(id: compositionID)
                }
                guard let adjustedAsset,
                      adjustedAsset.adjustments(layer: "").exposure == 2 else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-thumb-adjust setup=failed dto\n".utf8))
                    return
                }
                try? await Task.sleep(for: .milliseconds(1200))
                let adjustPath = env["VALTZ_SNAPSHOT_CANVAS_THUMB_ADJUST_AFTER"]
                    ?? "/tmp/canvas-thumb-adjusted.png"
                let adjustedCoreURL = await Task.detached(priority: .utility) {
                    core.thumbnail(project: projectID, asset: compositionID,
                                   maxPixels: 240)
                }.value
                guard let adjustedCoreData = adjustedCoreURL.flatMap({
                    try? Data(contentsOf: $0)
                }), capture(adjustPath) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-thumb-adjust setup=failed capture\n".utf8))
                    return
                }
                let preAdjustUI = try? Data(contentsOf: URL(
                    fileURLWithPath: afterPath))
                let adjustedUI = try? Data(contentsOf: URL(
                    fileURLWithPath: adjustPath))
                let exposure = adjustedAsset.adjustments(layer: "").exposure
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-thumb-adjust node=\(nodeID) coreChanged=\(afterCoreData != adjustedCoreData) uiChanged=\(preAdjustUI != adjustedUI) exposure=\(exposure) before=\(afterPath) after=\(adjustPath)\n".utf8))
            }
        }
        // Canvas layout regression: real generation nodes must not overlap.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_LAYOUT"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-layout setup=failed\n".utf8))
                return
            }
            var generationIDs: [String] = []
            var promptIDs: [String] = []
            var expectedPrompts: [String: String] = [:]
            var assetIDs: [String] = []
            let generationCount = max(1, Int(
                env["VALTZ_SNAPSHOT_CANVAS_LAYOUT_COUNT"] ?? "") ?? 3)
            let withPrompts = env["VALTZ_SNAPSHOT_CANVAS_LAYOUT_PROMPTS"] != nil
            let withRefs = env["VALTZ_SNAPSHOT_CANVAS_LAYOUT_REFS"] != nil
            if withRefs {
                let imagePaths = (env["VALTZ_SNAPSHOT_CANVAS_LAYOUT_IMAGES"] ?? "")
                    .split(separator: "\n").map { String($0) }
                guard imagePaths.count >= 2 else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-layout setup=failed\n".utf8))
                    return
                }
                let urls = imagePaths.map { URL(fileURLWithPath: $0) }
                let job = m.importFiles(urls, placement: "copy")
                let imported = await m.importedAssets(urls, job: job)
                let importedIDs = imported.compactMap { $0 }
                guard importedIDs.count == urls.count,
                      Set(importedIDs).count == importedIDs.count else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-layout setup=failed\n".utf8))
                    return
                }
                assetIDs = Array(importedIDs.prefix(2))
            }
            for _ in 0..<generationCount {
                var parameters: [String: Any] = ["target": "image"]
                if withRefs && generationIDs.isEmpty {
                    parameters["assets"] = assetIDs
                }
                let added = core.generateNode(project: projectID, "add", parameters)
                guard added.ok,
                      let payload = added.payload["node"] as? [String: Any],
                      let id = payload["id"] as? String else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-layout setup=failed\n".utf8))
                    return
                }
                generationIDs.append(id)
                if withPrompts {
                    let promptReply = core.newPrompt(project: projectID)
                    guard promptReply.ok,
                          let promptAsset = promptReply["asset"] as? String else {
                        FileHandle.standardError.write(Data(
                            "snapshot: canvas-layout setup=failed\n".utf8))
                        return
                    }
                    let linked = core.generateNode(project: projectID, "link",
                                                   ["node": id,
                                                    "asset": promptAsset])
                    guard linked.ok else {
                        FileHandle.standardError.write(Data(
                            "snapshot: canvas-layout setup=failed\n".utf8))
                        return
                    }
                    promptIDs.append(promptAsset)
                    expectedPrompts[id] = promptAsset
                }
            }
            m.show(.canvas)
            for _ in 0..<40 {
                let missingGeneration = generationIDs.contains(where: {
                    m.canvasGenerateNode($0) == nil
                        || m.canvasNode(id: "gen:\($0)") == nil
                })
                let missingPromptLink = expectedPrompts.contains {
                    m.canvasGenerateNode($0.key)?.prompt != $0.value
                }
                let missingAsset = assetIDs.contains(where: {
                    m.canvasNode(id: "asset:\($0)") == nil
                })
                let visiblePrompt = promptIDs.contains(where: {
                    m.canvasVisibleNode(id: "prompt:\($0)") != nil
                })
                if !missingGeneration && !missingPromptLink && !missingAsset
                    && !visiblePrompt {
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            let nodeIDs = generationIDs.map { "gen:\($0)" }
                + assetIDs.map { "asset:\($0)" }
            let nodes = nodeIDs.compactMap {
                m.canvasVisibleNode(id: $0)
            }
            guard nodes.count == nodeIDs.count else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-layout setup=failed\n".utf8))
                return
            }
            let visiblePromptIDs = promptIDs.map { "prompt:\($0)" }.filter {
                m.canvasVisibleNode(id: $0) != nil
            }
            guard visiblePromptIDs.isEmpty else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-layout assertion=failed visiblePrompts=\(visiblePromptIDs)\n".utf8))
                return
            }
            var overlaps: [String] = []
            for i in nodes.indices {
                for j in (i + 1)..<nodes.count {
                    let a = CGRect(origin: nodes[i].position, size: nodes[i].size)
                    let b = CGRect(origin: nodes[j].position, size: nodes[j].size)
                    if a.intersects(b) {
                        overlaps.append("\(nodes[i].id)<\(nodes[j].id)")
                    }
                }
            }
            let positions = nodes.map {
                "\($0.id)@\(Int($0.position.x)),\(Int($0.position.y))"
            }
            FileHandle.standardError.write(Data(
                "snapshot: canvas-layout count=\(nodes.count) overlap=\(!overlaps.isEmpty) positions=\(positions) overlaps=\(overlaps) assets=\(assetIDs.count) prompts=\(promptIDs.count) visiblePrompts=\(visiblePromptIDs)\n".utf8))
        }
        // Canvas result layout regression: a real bind node produces an
        // asset without running an engine. Put a real group near its preferred
        // result position before starting it, then synchronize the result.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_RESULT_LAYOUT"] != nil {
            guard let core = m.core, let projectID = m.projectId,
                  let imagePath = env["VALTZ_SNAPSHOT_CANVAS_RESULT_IMAGE"] else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-result-layout setup=failed\n".utf8))
                return
            }
            let frozenInspector = env[
                "VALTZ_SNAPSHOT_CANVAS_INSPECTOR_FROZEN"] != nil
            let imageURL = URL(fileURLWithPath: imagePath)
            let importJob = m.importFiles([imageURL], placement: "copy")
            let imported = await m.importedAssets([imageURL], job: importJob)
            guard let imageID = imported.compactMap({ $0 }).first else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-result-layout setup=failed\n".utf8))
                return
            }
            let promptReply = core.capturePrompt([
                "project": projectID, "prompt": "canvas result layout"
            ])
            guard promptReply.ok,
                  let promptAsset = promptReply["asset"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-result-layout setup=failed\n".utf8))
                return
            }
            let added = core.generateNode(project: projectID, "add", [
                "target": "bind", "assets": [promptAsset, imageID],
            ])
            guard added.ok,
                  let payload = added.payload["node"] as? [String: Any],
                  let generationID = payload["id"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-result-layout setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            let promptNodeID = "prompt:\(promptAsset)"
            let initialIDs = [
                "gen:\(generationID)", "asset:\(imageID)",
            ]
            for _ in 0..<40 {
                if initialIDs.allSatisfy({ m.canvasNode(id: $0) != nil }),
                   m.canvasGenerateNode(generationID)?.prompt == promptAsset {
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard initialIDs.allSatisfy({ m.canvasNode(id: $0) != nil }),
                  m.canvasGenerateNode(generationID)?.prompt == promptAsset,
                  let generationNode = m.canvasNode(
                    id: "gen:\(generationID)") else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-result-layout setup=failed\n".utf8))
                return
            }
            let preferredResult = CGPoint(
                x: generationNode.position.x + 360,
                y: generationNode.position.y)
            guard let blockerID = m.addCanvasNode(
                kind: .group, at: preferredResult) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-result-layout setup=failed\n".utf8))
                return
            }
            if frozenInspector {
                guard core.generateNode(project: projectID, "set", [
                    "node": generationID,
                    "settings": ["width": 111, "height": 222, "seed": 333],
                ]).ok else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-frozen setup=failed\n".utf8))
                    return
                }
            }
            let started = core.generateNode(project: projectID, "start",
                                            ["node": generationID])
            guard started.ok,
                  let resultAsset = started.payload["asset"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-result-layout setup=failed\n".utf8))
                return
            }
            m.refreshCanvasGenerateNodes()
            let resultNodeID = "asset:\(resultAsset)"
            for _ in 0..<40 {
                let missingResult = m.canvasNode(id: resultNodeID) == nil
                let staleResult = (m.canvasGenerateNode(
                    generationID)?.started?.asset ?? "") != resultAsset
                let stalePrompt = m.canvasGenerateNode(
                    generationID)?.prompt != promptAsset
                let visiblePrompt = m.canvasVisibleNode(id: promptNodeID) != nil
                if !missingResult && !staleResult && !stalePrompt
                    && !visiblePrompt { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard m.canvasGenerateNode(generationID)?.prompt == promptAsset,
                  m.canvasVisibleNode(id: promptNodeID) == nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-result-layout assertion=failed visiblePrompt=\(promptNodeID)\n".utf8))
                return
            }
            let finalIDs = initialIDs + [resultNodeID, blockerID]
            let nodes = finalIDs.compactMap { m.canvasNode(id: $0) }
            guard nodes.count == finalIDs.count,
                  m.canvasNode(id: resultNodeID) != nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-result-layout setup=failed\n".utf8))
                return
            }
            var overlaps: [String] = []
            for i in nodes.indices {
                for j in (i + 1)..<nodes.count {
                    let a = CGRect(origin: nodes[i].position, size: nodes[i].size)
                    let b = CGRect(origin: nodes[j].position, size: nodes[j].size)
                    if a.intersects(b) {
                        overlaps.append("\(nodes[i].id)<\(nodes[j].id)")
                    }
                }
            }
            let resultOverlap = overlaps.contains { $0.contains(resultNodeID) }
            let positions = nodes.map {
                "\($0.id)@\(Int($0.position.x)),\(Int($0.position.y))"
            }
            FileHandle.standardError.write(Data(
                "snapshot: canvas-result-layout count=\(nodes.count) overlap=\(!overlaps.isEmpty) positions=\(positions) overlaps=\(overlaps) resultOverlap=\(resultOverlap) result=\(resultAsset)\n".utf8))
            if frozenInspector {
                m.canvasSelected = ["gen:\(generationID)"]
                m.canvasInspectorOpen = true
                try? await Task.sleep(for: .milliseconds(750))
                let roots = NSApp.windows.filter(\.isVisible).compactMap {
                    $0.contentView?.superview ?? $0.contentView
                }
                guard let window = NSApp.windows.first(where: \.isVisible),
                      let root = roots.first,
                      let widthField = Self.fields(in: root).first(where: {
                          $0.stringValue == "111"
                      }),
                      let heightField = Self.fields(in: root).first(where: {
                          $0.stringValue == "222"
                      }),
                      let seedField = Self.fields(in: root).first(where: {
                          $0.stringValue == "333"
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-frozen setup=failed\n".utf8))
                    return
                }
                let frozen = m.canvasGenerateNode(generationID)?.started != nil
                let widthEnabled = widthField.isEnabled
                let heightEnabled = heightField.isEnabled
                let seedEnabled = seedField.isEnabled
                var editAttempted = false
                if widthEnabled {
                    editAttempted = true
                    window.makeFirstResponder(widthField)
                    widthField.currentEditor()?.selectAll(nil)
                    (window.firstResponder as? NSTextView)?.insertText(
                        "777", replacementRange: NSRange(
                            location: NSNotFound, length: 0))
                    (window.firstResponder as? NSTextView)?.insertNewline(nil)
                    try? await Task.sleep(for: .milliseconds(750))
                }
                let got = core.generateNode(project: projectID, "get",
                                            ["node": generationID])
                var coreWidth = -1
                if let node = got.payload["node"] as? [String: Any] {
                    coreWidth = (node["width"] as? NSNumber)?.intValue ?? -1
                }
                let editChangedCore = editAttempted && coreWidth == 777
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-frozen frozen=\(frozen) widthEnabled=\(widthEnabled) heightEnabled=\(heightEnabled) seedEnabled=\(seedEnabled) editAttempted=\(editAttempted) editChangedCore=\(editChangedCore) coreWidth=\(coreWidth)\n".utf8))
            }
            if env["VALTZ_SNAPSHOT_CANVAS_RESTORE_ASSET"] != nil {
                let assetNodeID = "asset:\(imageID)"
                guard m.canvasNode(id: assetNodeID) != nil else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-restore-asset setup=failed\n".utf8))
                    return
                }
                let savedRemoved = { (nodeID: String) -> Bool in
                    guard let projectID = m.projectId, let core = m.core,
                          let view = core.viewState(projectID)["view"]
                              as? [String: Any],
                          let canvas = view["canvas"] as? [String: Any],
                          let removed = canvas["removedNodes"] as? [String]
                    else { return false }
                    return removed.contains(nodeID)
                }
                m.canvasVisibility.removeNode(assetNodeID)
                m.persistCanvas()
                let setupPersistedRemoved = savedRemoved(assetNodeID)
                _ = m.addCanvasNode(kind: .asset, target: imageID,
                                    at: CGPoint(x: 40, y: 40))
                let memoryRemoved = m.canvasVisibility.isNodeRemoved(
                    assetNodeID)
                let persistedRemoved = savedRemoved(assetNodeID)
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-restore-asset setupPersistedRemoved=\(setupPersistedRemoved) memoryRemoved=\(memoryRemoved) persistedRemoved=\(persistedRemoved)\n".utf8))
            }
            if env["VALTZ_SNAPSHOT_CANVAS_DUPLICATE_LAYOUT"] != nil {
                guard let source = m.canvasNode(id: "gen:\(generationID)") else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-duplicate-layout setup=failed\n".utf8))
                    return
                }
                let preferredDuplicate = CGPoint(
                    x: source.position.x + 40, y: source.position.y + 220)
                guard let duplicateBlockerID = m.addCanvasNode(
                    kind: .group, at: preferredDuplicate) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-duplicate-layout setup=failed\n".utf8))
                    return
                }
                m.duplicateCanvasGeneration(generationID)
                var foundDuplicate: CanvasNode?
                for _ in 0..<40 {
                    foundDuplicate = m.canvasNodes.first {
                        $0.kind == .generation
                            && $0.generateNodeId != generationID
                    }
                    if foundDuplicate != nil { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard let duplicateNode = foundDuplicate else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-duplicate-layout setup=failed\n".utf8))
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
                guard let settledDuplicate = m.canvasVisibleNodes.first(where: {
                    $0.id == duplicateNode.id
                }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-duplicate-layout setup=failed\n".utf8))
                    return
                }
                let visible = m.canvasVisibleNodes
                var duplicateOverlaps: [String] = []
                for node in visible where node.id != settledDuplicate.id {
                    let a = CGRect(origin: settledDuplicate.position,
                                   size: settledDuplicate.size)
                    let b = CGRect(origin: node.position, size: node.size)
                    if a.intersects(b) {
                        duplicateOverlaps.append(
                            "\(settledDuplicate.id)<\(node.id)")
                    }
                }
                let duplicatePositions = visible.map {
                    "\($0.id)@\(Int($0.position.x)),\(Int($0.position.y))"
                }
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-duplicate-layout count=\(visible.count) duplicateOverlap=\(!duplicateOverlaps.isEmpty) positions=\(duplicatePositions) overlaps=\(duplicateOverlaps) blocker=\(duplicateBlockerID)\n".utf8))
                if env["VALTZ_SNAPSHOT_CANVAS_HISTORY"] != nil,
                   let duplicatedGenerationID = duplicateNode.generateNodeId {
                    let originalPosition = settledDuplicate.position
                    let edgeProbe = env[
                        "VALTZ_SNAPSHOT_CANVAS_HISTORY_EDGE"] != nil
                    if edgeProbe {
                        m.connectCanvas(from: duplicateNode.id,
                                        to: duplicateBlockerID)
                    }
                    if env[
                        "VALTZ_SNAPSHOT_CANVAS_HISTORY_DELETE_UNDO"] != nil {
                        m.deleteCanvasGeneration(duplicatedGenerationID)
                        var deleted = false
                        for _ in 0..<40 {
                            if m.canvasNode(id: duplicateNode.id) == nil,
                               m.canvasGenerateNode(duplicatedGenerationID) == nil {
                                deleted = true
                                break
                            }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        m.undoProject()
                        var restored = false
                        for _ in 0..<40 {
                            if m.canvasNode(id: duplicateNode.id) != nil,
                               m.canvasGenerateNode(duplicatedGenerationID) != nil {
                                restored = true
                                break
                            }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        let edgeAfterDeleteUndo = m.canvasManualEdges.contains {
                            $0.from == duplicateNode.id || $0.to == duplicateNode.id
                        }
                        var savedEdgeAfterDeleteUndo = false
                        if let view = core.viewState(projectID)["view"]
                            as? [String: Any],
                           let canvas = view["canvas"] as? [String: Any],
                           let edges = canvas["edges"] as? [[String: Any]] {
                            savedEdgeAfterDeleteUndo = edges.contains { edge in
                                edge["from"] as? String == duplicateNode.id
                                    || edge["to"] as? String == duplicateNode.id
                            }
                        }
                        FileHandle.standardError.write(Data(
                            "snapshot: canvas-history-delete-undo deleted=\(deleted) restored=\(restored) manualEdgeAfterUndo=\(edgeAfterDeleteUndo) savedManualEdgeAfterUndo=\(savedEdgeAfterDeleteUndo)\n".utf8))
                        return
                    }
                    if env[
                        "VALTZ_SNAPSHOT_CANVAS_HISTORY_EXTERNAL_EDGE"] != nil {
                        m.undoProject()
                        var undoSettled = false
                        for _ in 0..<40 {
                            if m.canvasNode(id: duplicateNode.id) == nil,
                               m.canvasGenerateNode(duplicatedGenerationID) == nil {
                                undoSettled = true
                                break
                            }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        m.show(.editor)
                        m.redoProject()
                        guard var view = core.viewState(projectID)["view"]
                            as? [String: Any],
                              var canvas = view["canvas"] as? [String: Any] else {
                            FileHandle.standardError.write(Data(
                                "snapshot: canvas-history-external-edge setup=failed\n".utf8))
                            return
                        }
                        let externalID = "edge:external-replacement"
                        var edges = canvas["edges"] as? [[String: Any]] ?? []
                        edges.removeAll { edge in
                            edge["from"] as? String == duplicateNode.id
                                || edge["to"] as? String == duplicateNode.id
                        }
                        edges.append([
                            "id": externalID, "from": duplicateNode.id,
                            "to": duplicateBlockerID, "role": "manual",
                        ])
                        canvas["edges"] = edges
                        view["canvas"] = canvas
                        guard core.setViewState(projectID, view).ok else {
                            FileHandle.standardError.write(Data(
                                "snapshot: canvas-history-external-edge setup=failed\n".utf8))
                            return
                        }
                        m.show(.canvas)
                        var redoSettled = false
                        for _ in 0..<40 {
                            if m.canvasGenerateNode(duplicatedGenerationID) != nil,
                               m.canvasNode(id: duplicateNode.id) != nil {
                                redoSettled = true
                                break
                            }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                        let memoryIDs = m.canvasManualEdges.filter {
                            $0.from == duplicateNode.id || $0.to == duplicateNode.id
                        }.map(\.id).sorted()
                        var savedIDs: [String] = []
                        if let view = core.viewState(projectID)["view"]
                            as? [String: Any],
                           let canvas = view["canvas"] as? [String: Any],
                           let edges = canvas["edges"] as? [[String: Any]] {
                            savedIDs = edges.compactMap { edge in
                                guard edge["from"] as? String == duplicateNode.id
                                        || edge["to"] as? String == duplicateNode.id,
                                      let id = edge["id"] as? String else {
                                    return nil
                                }
                                return id
                            }.sorted()
                        }
                        let externalOnly = memoryIDs == [externalID]
                            && savedIDs == [externalID]
                        FileHandle.standardError.write(Data(
                            "snapshot: canvas-history-external-edge undoSettled=\(undoSettled) redoSettled=\(redoSettled) memory=\(memoryIDs) saved=\(savedIDs) externalOnly=\(externalOnly)\n".utf8))
                        return
                    }
                    let away = env[
                        "VALTZ_SNAPSHOT_CANVAS_HISTORY_AWAY"] != nil
                    if away { m.show(.editor) }
                    m.undoProject()
                    if away {
                        try? await Task.sleep(for: .milliseconds(500))
                        m.show(.canvas)
                    }
                    var undoSettled = false
                    for _ in 0..<40 {
                        if m.canvasNode(id: duplicateNode.id) == nil,
                           m.canvasGenerateNode(duplicatedGenerationID) == nil {
                            undoSettled = true
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    let undoPresent = m.canvasNode(id: duplicateNode.id) != nil
                    let undoSelectionCleared =
                        !m.canvasSelected.contains(duplicateNode.id)
                    let manualEdgeAfterUndo = m.canvasManualEdges.contains {
                        $0.from == duplicateNode.id || $0.to == duplicateNode.id
                    }
                    var savedManualEdgeAfterUndo = false
                    if let view = core.viewState(projectID)["view"]
                        as? [String: Any],
                       let canvas = view["canvas"] as? [String: Any],
                       let edges = canvas["edges"] as? [[String: Any]] {
                        savedManualEdgeAfterUndo = edges.contains { edge in
                            edge["from"] as? String == duplicateNode.id
                                || edge["to"] as? String == duplicateNode.id
                        }
                    }
                    if away { m.show(.editor) }
                    m.redoProject()
                    if away {
                        try? await Task.sleep(for: .milliseconds(500))
                        m.show(.canvas)
                    }
                    var redoSettled = false
                    for _ in 0..<40 {
                        if m.canvasGenerateNode(duplicatedGenerationID) != nil,
                           m.canvasNode(id: duplicateNode.id) != nil {
                            redoSettled = true
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    let restoredPosition = m.canvasNode(id: duplicateNode.id)?.position
                    let positionPreserved = restoredPosition.map {
                        abs($0.x - originalPosition.x) < 0.001
                            && abs($0.y - originalPosition.y) < 0.001
                    } ?? false
                    let manualEdgeAfterRedo = m.canvasManualEdges.contains {
                        $0.from == duplicateNode.id || $0.to == duplicateNode.id
                    }
                    var savedManualEdgeAfterRedo = false
                    if let view = core.viewState(projectID)["view"]
                        as? [String: Any],
                       let canvas = view["canvas"] as? [String: Any],
                       let edges = canvas["edges"] as? [[String: Any]] {
                        savedManualEdgeAfterRedo = edges.contains { edge in
                            edge["from"] as? String == duplicateNode.id
                                || edge["to"] as? String == duplicateNode.id
                        }
                    }
                    let originalText =
                        "\(Int(originalPosition.x)),\(Int(originalPosition.y))"
                    let restoredText = restoredPosition.map {
                        "\(Int($0.x)),\(Int($0.y))"
                    } ?? "-"
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-history away=\(away) edgeProbe=\(edgeProbe) undoSettled=\(undoSettled) undoPresent=\(undoPresent) undoSelectionCleared=\(undoSelectionCleared) manualEdgeAfterUndo=\(manualEdgeAfterUndo) savedManualEdgeAfterUndo=\(savedManualEdgeAfterUndo) redoSettled=\(redoSettled) manualEdgeAfterRedo=\(manualEdgeAfterRedo) savedManualEdgeAfterRedo=\(savedManualEdgeAfterRedo) positionPreserved=\(positionPreserved) original=\(originalText) restored=\(restoredText)\n".utf8))
                }
            }
        }
        // Canvas expanded-layout regression: automatic placement must avoid
        // the inspector's expanded generation rectangle.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_EXPANDED_LAYOUT"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-expanded-layout setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            m.canvasViewportSize = CGSize(width: 1200, height: 800)
            guard let firstID = m.addCanvasNode(
                      kind: .generation, target: "image",
                      at: CGPoint(x: 240, y: 0)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-expanded-layout setup=failed\n".utf8))
                return
            }
            m.canvasSelected = [firstID]
            m.canvasInspectorOpen = true
            let added = core.generateNode(project: projectID, "add",
                                          ["target": "image"])
            guard added.ok,
                  let payload = added.payload["node"] as? [String: Any],
                  let secondGenerationID = payload["id"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-expanded-layout setup=failed\n".utf8))
                return
            }
            m.canvasViewportSize = CGSize(width: 1200, height: 800)
            m.refreshCanvasGenerateNodes()
            let secondID = "gen:\(secondGenerationID)"
            for _ in 0..<40 where m.canvasNode(id: secondID) == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard m.canvasNode(id: secondID) != nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-expanded-layout setup=failed\n".utf8))
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard let settledFirst = m.canvasNode(id: firstID),
                  let settledSecond = m.canvasNode(id: secondID) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-expanded-layout setup=failed\n".utf8))
                return
            }
            let firstSize = m.canvasDisplaySize(for: settledFirst)
            let overlap = CGRect(origin: settledFirst.position,
                                 size: firstSize).intersects(
                CGRect(origin: settledSecond.position,
                       size: settledSecond.size))
            let selectedFirst = m.canvasSelected.contains(firstID)
            FileHandle.standardError.write(Data(
                "snapshot: canvas-expanded-layout overlap=\(overlap) firstSize=\(Int(firstSize.width))x\(Int(firstSize.height)) second=\(Int(settledSecond.position.x)),\(Int(settledSecond.position.y)) selectedFirst=\(selectedFirst)\n".utf8))
        }
        // Canvas viewport placement regression: with every fixed candidate
        // occupied, automatic placement must still prefer a free rectangle
        // fully inside the current viewport instead of jumping outside it.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_VIEWPORT_PLACEMENT"] != nil {
            guard m.core != nil, m.projectId != nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-viewport-placement setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            m.canvasViewportSize = .zero
            let fixedOffsets = [
                CGPoint(x: 0, y: 0), CGPoint(x: 360, y: 0),
                CGPoint(x: -360, y: 0), CGPoint(x: 0, y: 240),
                CGPoint(x: 0, y: -240), CGPoint(x: 360, y: 240),
                CGPoint(x: -360, y: 240), CGPoint(x: 360, y: -240),
                CGPoint(x: -360, y: -240), CGPoint(x: 720, y: 0),
                CGPoint(x: -720, y: 0), CGPoint(x: 0, y: 480),
                CGPoint(x: 0, y: -480),
            ]
            for offset in fixedOffsets {
                guard m.addCanvasNode(kind: .group, at: offset) != nil else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-viewport-placement setup=failed\n".utf8))
                    return
                }
            }
            m.canvasSelected = []
            m.canvasInspectorOpen = false
            let size = CGSize(width: 300, height: 180)
            m.canvasViewportSize = CGSize(width: 650, height: 660)
            m.canvasZoom = 1
            m.canvasOffset = CGPoint(x: 325, y: 30)
            let spot = m.canvasFreeSpot(near: .zero, size: size)
            let viewport = CGRect(x: -325, y: -30,
                                  width: 650, height: 660)
            let rect = CGRect(origin: spot, size: size)
            let inside = viewport.contains(rect)
            let expanded = rect.insetBy(dx: -16, dy: -16)
            let overlap = m.canvasVisibleNodes.contains {
                expanded.intersects(CGRect(origin: $0.position, size: $0.size))
            }
            FileHandle.standardError.write(Data(
                "snapshot: canvas-viewport-placement inside=\(inside) overlap=\(overlap) position=\(Int(spot.x)),\(Int(spot.y)) expectedInside=true\n".utf8))

            let largeViewport = CGRect(x: 1000, y: 1000,
                                       width: 30_000, height: 30_000)
            m.canvasViewportSize = CGSize(width: 30_000, height: 30_000)
            m.canvasZoom = 1
            m.canvasOffset = CGPoint(x: -1000, y: -1000)
            let largeSpot = m.canvasFreeSpot(near: .zero, size: size)
            let largeRect = CGRect(origin: largeSpot, size: size)
            let largeInside = largeViewport.contains(largeRect)
            let largeExpanded = largeRect.insetBy(dx: -16, dy: -16)
            let largeOverlap = m.canvasVisibleNodes.contains {
                largeExpanded.intersects(
                    CGRect(origin: $0.position, size: $0.size))
            }
            FileHandle.standardError.write(Data(
                "snapshot: canvas-viewport-placement-large inside=\(largeInside) overlap=\(largeOverlap) position=\(Int(largeSpot.x)),\(Int(largeSpot.y)) expectedInside=true\n".utf8))
        }
        // Canvas viewport grid regression: sampled candidates can all be
        // occupied while a free rectangle remains between them. The fallback
        // must not jump outside the viewport when that free space exists.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_GRID_GAP"] != nil {
            guard m.core != nil, m.projectId != nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-grid-gap setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            // With no viewport, addCanvasNode keeps each requested position
            // when the fixed candidate is free. These nodes do not overlap.
            m.canvasViewportSize = .zero
            m.canvasZoom = 1
            m.canvasOffset = .zero
            let positions = [
                CGPoint(x: 2304, y: 121),
                CGPoint(x: 2215, y: -924),
                CGPoint(x: 2017, y: -524),
                CGPoint(x: 2073, y: -217),
            ]
            var nodeIDs: [String] = []
            for position in positions {
                guard let id = m.addCanvasNode(kind: .group, at: position),
                      let node = m.canvasNode(id: id),
                      node.position == position else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-grid-gap setup=failed\n".utf8))
                    return
                }
                nodeIDs.append(id)
            }
            m.canvasSelected = []
            m.canvasInspectorOpen = false
            m.canvasViewportSize = CGSize(width: 800, height: 1400)
            m.canvasZoom = 1
            m.canvasOffset = CGPoint(x: -2000, y: 1000)
            let size = CGSize(width: 300, height: 180)
            let spot = m.canvasFreeSpot(near: .zero, size: size)
            let viewport = CGRect(x: 2000, y: -1000,
                                  width: 800, height: 1400)
            let rect = CGRect(origin: spot, size: size)
            let inside = viewport.contains(rect)
            let expanded = rect.insetBy(dx: -16, dy: -16)
            let overlap = m.canvasVisibleNodes.contains {
                expanded.intersects(CGRect(origin: $0.position, size: $0.size))
            }
            // This rectangle is between the occupied nodes and sampled grid
            // points. It proves that an inside free spot exists.
            let knownFree = CGRect(x: 2000, y: -722,
                                   width: size.width, height: size.height)
            let knownFreeExpanded = knownFree.insetBy(dx: -16, dy: -16)
            let knownFreeOverlap = m.canvasVisibleNodes.contains {
                knownFreeExpanded.intersects(
                    CGRect(origin: $0.position, size: $0.size))
            }
            FileHandle.standardError.write(Data(
                "snapshot: canvas-grid-gap inside=\(inside) overlap=\(overlap) knownFreeOverlap=\(knownFreeOverlap) position=\(Int(spot.x)),\(Int(spot.y)) expectedInside=true nodes=\(nodeIDs.count)\n".utf8))
        }
        // Canvas nearest-spot regression: the exact viewport fallback must
        // preserve the same near-to-world preference as the sampled grid.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_NEAREST_SPOT"] != nil {
            guard m.core != nil, m.projectId != nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-nearest-spot setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            m.canvasViewportSize = .zero
            m.canvasZoom = 1
            m.canvasOffset = .zero
            let positions = [CGPoint(x: -106, y: -1),
                             CGPoint(x: -79, y: 423)]
            for position in positions {
                guard let id = m.addCanvasNode(kind: .group, at: position),
                      let node = m.canvasNode(id: id),
                      node.position == position else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-nearest-spot setup=failed\n".utf8))
                    return
                }
            }
            m.canvasSelected = []
            m.canvasInspectorOpen = false
            m.canvasViewportSize = CGSize(width: 650, height: 660)
            m.canvasZoom = 1
            m.canvasOffset = CGPoint(x: 325, y: 30)
            let size = CGSize(width: 300, height: 180)
            let spot = m.canvasFreeSpot(near: .zero, size: size)
            let viewport = CGRect(x: -325, y: -30,
                                  width: 650, height: 660)
            let rect = CGRect(origin: spot, size: size)
            let expanded = rect.insetBy(dx: -16, dy: -16)
            let overlap = m.canvasVisibleNodes.contains {
                expanded.intersects(CGRect(origin: $0.position, size: $0.size))
            }
            let nearest = spot.x == 25 && spot.y == 195
            FileHandle.standardError.write(Data(
                "snapshot: canvas-nearest-spot nearest=\(nearest) inside=\(viewport.contains(rect)) overlap=\(overlap) position=\(Int(spot.x)),\(Int(spot.y)) expected=25,195\n".utf8))
        }
        // Canvas modifier regression: the documented Shift gesture must
        // add to the selection through the same production decision used by
        // the node tap, with real nodes and the real project Core.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_MODIFIERS"] != nil {
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            guard let firstID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 40, y: 40)),
                  let secondID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 520, y: 420)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-modifiers setup=failed\n".utf8))
                return
            }
            m.selectCanvasNode(firstID)
            let shiftAdditive = m.canvasSelectionAdditive(flags: [.shift])
            m.selectCanvasNode(secondID, additive: shiftAdditive)
            let shiftSelected = m.canvasSelected.contains(firstID)
                && m.canvasSelected.contains(secondID)
            m.selectCanvasNode(firstID)
            let commandAdditive = m.canvasSelectionAdditive(flags: [.command])
            m.selectCanvasNode(secondID, additive: commandAdditive)
            let commandSelected = m.canvasSelected.contains(firstID)
                && m.canvasSelected.contains(secondID)
            FileHandle.standardError.write(Data(
                "snapshot: canvas-modifiers shiftAdditive=\(shiftAdditive) commandAdditive=\(commandAdditive) shiftSelected=\(shiftSelected) commandSelected=\(commandSelected)\n".utf8))
        }
        // Canvas multi-select regression: use the same production selection
        // method as the node tap gesture, with real canvas nodes.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_MULTI_SELECT"] != nil {
            m.show(.canvas)
            guard let firstID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 40, y: 40)),
                  let secondID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 520, y: 420)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-multi-select setup=failed\n".utf8))
                return
            }
            m.selectCanvasNode(firstID)
            m.selectCanvasNode(secondID, additive: true)
            let count = m.canvasSelected.count
            let containsBoth = m.canvasSelected.contains(firstID)
                && m.canvasSelected.contains(secondID)
            m.selectCanvasNode(secondID, additive: true)
            let afterToggleCount = m.canvasSelected.count
            let firstRetained = m.canvasSelected.contains(firstID)
            FileHandle.standardError.write(Data(
                "snapshot: canvas-multi-select count=\(count) containsBoth=\(containsBoth) afterToggleCount=\(afterToggleCount) firstRetained=\(firstRetained) selected=\(m.canvasSelected.sorted())\n".utf8))
            if env["VALTZ_SNAPSHOT_CANVAS_INSPECTOR_MULTI"] != nil {
                guard let firstGeneration = m.addCanvasNode(
                          kind: .generation, target: "image",
                          at: CGPoint(x: 40, y: 800)),
                      let secondGeneration = m.addCanvasNode(
                          kind: .generation, target: "image",
                          at: CGPoint(x: 520, y: 800)),
                      let firstNode = m.canvasNode(id: firstGeneration),
                      let secondNode = m.canvasNode(
                          id: secondGeneration) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-multi setup=failed\n".utf8))
                    return
                }
                m.canvasSelected = [firstGeneration]
                m.canvasInspectorOpen = true
                let singleExpanded =
                    m.canvasDisplaySize(for: firstNode).width == 340
                m.selectCanvasNode(secondGeneration, additive: true)
                let multiExpandedCount = [firstNode, secondNode].filter {
                    m.canvasDisplaySize(for: $0).width == 340
                }.count
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-multi singleExpanded=\(singleExpanded) multiExpandedCount=\(multiExpandedCount) selected=\(m.canvasSelected.count)\n".utf8))
                if env["VALTZ_SNAPSHOT_CANVAS_INSPECTOR_TOGGLE"] != nil {
                    m.toggleCanvasInspector(for: firstGeneration)
                    let firstOpen = m.canvasInspectorOpen
                    let firstInspectorMatches =
                        m.canvasInspectorNodeID == firstGeneration
                    m.toggleCanvasInspector(for: firstGeneration)
                    let secondOpen = m.canvasInspectorOpen
                    let secondInspectorCleared =
                        m.canvasInspectorNodeID == nil
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-toggle firstOpen=\(firstOpen) firstInspectorMatches=\(firstInspectorMatches) secondOpen=\(secondOpen) secondInspectorCleared=\(secondInspectorCleared) selected=\(m.canvasSelected.count)\n".utf8))
                }
            }
        }
        // Canvas selected-group movement regression: two real canvas nodes
        // and the real project view state, with no mock model.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_MULTI_MOVE"] != nil {
            m.show(.canvas)
            guard let firstID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 40, y: 40)),
                  let secondID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 520, y: 420)),
                  let first = m.canvasNode(id: firstID),
                  let second = m.canvasNode(id: secondID) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-multi-move setup=failed\n".utf8))
                return
            }
            let firstBefore = first.position
            let secondBefore = second.position
            m.canvasSelected = [firstID, secondID]
            let delta = CGPoint(x: 80, y: 60)
            m.moveCanvasNode(firstID, to: CGPoint(
                x: firstBefore.x + delta.x, y: firstBefore.y + delta.y))
            let firstAfter = m.canvasNode(id: firstID)?.position
            let secondAfter = m.canvasNode(id: secondID)?.position
            let firstMoved = firstAfter.map {
                abs($0.x - (firstBefore.x + delta.x)) < 0.001
                    && abs($0.y - (firstBefore.y + delta.y)) < 0.001
            } ?? false
            let secondMoved = secondAfter.map {
                abs($0.x - (secondBefore.x + delta.x)) < 0.001
                    && abs($0.y - (secondBefore.y + delta.y)) < 0.001
            } ?? false
            m.persistCanvas()
            var persistedSecondMoved = false
            if let projectID = m.projectId, let core = m.core,
               let view = core.viewState(projectID)["view"] as? [String: Any],
               let canvas = view["canvas"] as? [String: Any],
               let savedNodes = canvas["nodes"] as? [[String: Any]],
               let saved = savedNodes.first(where: {
                   $0["id"] as? String == secondID
               }),
               let x = (saved["x"] as? NSNumber)?.doubleValue,
               let y = (saved["y"] as? NSNumber)?.doubleValue {
                persistedSecondMoved =
                    abs(x - (secondBefore.x + delta.x)) < 0.001
                    && abs(y - (secondBefore.y + delta.y)) < 0.001
            }
            let firstPosition = firstAfter.map {
                "\(Int($0.x)),\(Int($0.y))"
            } ?? "-"
            let secondPosition = secondAfter.map {
                "\(Int($0.x)),\(Int($0.y))"
            } ?? "-"
            FileHandle.standardError.write(Data(
                "snapshot: canvas-multi-move selected=\(m.canvasSelected.count) firstMoved=\(firstMoved) secondMoved=\(secondMoved) persistedSecondMoved=\(persistedSecondMoved) first=\(firstPosition) second=\(secondPosition)\n".utf8))
        }
        // Canvas removal regression: use the real core's generation graph.
        // A linked prompt is embedded now; simulate an older saved card to
        // keep covering removal of legacy canvas state.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_REMOVE"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-remove setup=failed\n".utf8))
                return
            }
            let promptReply = core.newPrompt(project: projectID)
            guard promptReply.ok,
                  let promptAsset = promptReply["asset"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-remove setup=failed\n".utf8))
                return
            }
            let added = core.generateNode(project: projectID, "add",
                                          ["target": "image"])
            guard added.ok,
                  let payload = added.payload["node"] as? [String: Any],
                  let generationID = payload["id"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-remove setup=failed\n".utf8))
                return
            }
            let linked = core.generateNode(project: projectID, "link",
                                           ["node": generationID,
                                            "asset": promptAsset])
            guard linked.ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-remove setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            let promptNodeID = "prompt:\(promptAsset)"
            for _ in 0..<40 where m.canvasGenerateNode(generationID) == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard m.canvasGenerateNode(generationID)?.prompt == promptAsset else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-remove setup=failed\n".utf8))
                return
            }
            guard !m.canvasVisibility.isNodeRemoved(promptNodeID) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-remove setup=failed alreadyRemoved\n".utf8))
                return
            }
            let matching = m.canvasNodes.filter { $0.id == promptNodeID }
            guard matching.count <= 1 else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-remove setup=failed duplicateLegacyCard\n".utf8))
                return
            }
            let embeddedCardAbsent = matching.isEmpty
            // Older projects may still contain this card. Keep it in the
            // model so the existing removal/persistence assertions remain
            // meaningful, even though it is hidden by the new UI rules.
            if embeddedCardAbsent {
                m.canvasNodes.append(.prompt(
                    promptAsset, at: CGPoint(x: 40, y: 400)))
            }
            guard m.canvasNodes.filter({ $0.id == promptNodeID }).count == 1,
                  m.canvasVisibleNode(id: promptNodeID) == nil else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-remove setup=failed legacyCard\n".utf8))
                return
            }
            m.persistCanvas()
            m.removeCanvasNode(promptNodeID)
            m.syncCanvasNodesFromGenerateNodes()
            let memoryContains = m.canvasNode(id: promptNodeID) != nil
            var persistedContains = false
            var removalSaved = false
            if let savedProject = m.projectId {
                let view = core.viewState(savedProject)["view"] as? [String: Any]
                let canvas = view?["canvas"] as? [String: Any]
                persistedContains = (canvas?["nodes"] as? [[String: Any]] ?? [])
                    .contains { $0["id"] as? String == promptNodeID }
                removalSaved = (canvas?["removedNodes"] as? [String] ?? [])
                    .contains(promptNodeID)
            }
            let recreated = memoryContains || persistedContains
            guard !memoryContains, !persistedContains,
                  removalSaved, !recreated else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-remove assertion=failed memory=\(memoryContains) persisted=\(persistedContains) removalSaved=\(removalSaved) recreated=\(recreated)\n".utf8))
                return
            }
            FileHandle.standardError.write(Data(
                "snapshot: canvas-remove node=\(promptNodeID) embeddedCardAbsent=\(embeddedCardAbsent) memory=\(memoryContains) persisted=\(persistedContains) removalSaved=\(removalSaved) recreated=\(recreated)\n".utf8))
            if env["VALTZ_SNAPSHOT_CANVAS_DELETE_INSPECTOR"] != nil {
                let generationNodeID = "gen:\(generationID)"
                guard m.canvasNode(id: generationNodeID) != nil else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-delete-inspector setup=failed\n".utf8))
                    return
                }
                m.canvasSelected = [generationNodeID]
                m.canvasInspectorOpen = true
                m.deleteCanvasGeneration(generationID)
                try? await Task.sleep(for: .milliseconds(250))
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-delete-inspector open=\(m.canvasInspectorOpen) selected=\(m.canvasSelected.sorted()) nodePresent=\(m.canvasNode(id: generationNodeID) != nil)\n".utf8))
            }
            if env["VALTZ_SNAPSHOT_CANVAS_DELETE_EXTERNAL"] != nil {
                guard let groupID = m.addCanvasNode(
                          kind: .group, at: CGPoint(x: 40, y: 400)) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-delete-external setup=failed\n".utf8))
                    return
                }
                m.persistCanvas()
                guard var view = core.viewState(projectID)["view"] as? [String: Any],
                      var canvas = view["canvas"] as? [String: Any],
                      var nodes = canvas["nodes"] as? [[String: Any]],
                      let index = nodes.firstIndex(where: {
                          $0["id"] as? String == groupID
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-delete-external setup=failed\n".utf8))
                    return
                }
                nodes[index]["x"] = 600.0
                nodes[index]["y"] = 400.0
                canvas["nodes"] = nodes
                view["canvas"] = canvas
                guard core.setViewState(projectID, view).ok else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-delete-external setup=failed\n".utf8))
                    return
                }
                m.deleteCanvasGeneration(generationID)
                try? await Task.sleep(for: .milliseconds(750))
                let generationNodeID = "gen:\(generationID)"
                let memoryGroupPosition = m.canvasNode(id: groupID)?.position
                var savedGroupPosition: CGPoint?
                var savedGenerationPresent = false
                if let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any],
                   let nodes = canvas["nodes"] as? [[String: Any]] {
                    savedGenerationPresent = nodes.contains(where: {
                        $0["id"] as? String == generationNodeID
                    })
                    if let saved = nodes.first(where: {
                        $0["id"] as? String == groupID
                    }), let x = (saved["x"] as? NSNumber)?.doubleValue,
                       let y = (saved["y"] as? NSNumber)?.doubleValue {
                        savedGroupPosition = CGPoint(x: x, y: y)
                    }
                }
                func matches(_ actual: CGPoint?) -> Bool {
                    guard let actual else { return false }
                    return abs(actual.x - 600) < 0.001
                        && abs(actual.y - 400) < 0.001
                }
                let memoryMatches = matches(memoryGroupPosition)
                let savedMatches = matches(savedGroupPosition)
                let memoryText = memoryGroupPosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                let savedText = savedGroupPosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                let memoryGenerationPresent =
                    m.canvasNode(id: generationNodeID) != nil
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-delete-external memoryGroup=\(memoryText) savedGroup=\(savedText) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches) generationPresent=\(memoryGenerationPresent) savedGenerationPresent=\(savedGenerationPresent)\n".utf8))
            }
            if env["VALTZ_SNAPSHOT_CANVAS_RESTORE_EXTERNAL"] != nil {
                let generationNodeID = "gen:\(generationID)"
                guard m.canvasNode(id: generationNodeID) != nil,
                      let groupID = m.addCanvasNode(
                          kind: .group, at: CGPoint(x: 40, y: 400)) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-restore-external setup=failed\n".utf8))
                    return
                }
                m.removeCanvasNode(generationNodeID)
                m.persistCanvas()
                guard var view = core.viewState(projectID)["view"] as? [String: Any],
                      var canvas = view["canvas"] as? [String: Any],
                      var nodes = canvas["nodes"] as? [[String: Any]],
                      let index = nodes.firstIndex(where: {
                          $0["id"] as? String == groupID
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-restore-external setup=failed\n".utf8))
                    return
                }
                nodes[index]["x"] = 600.0
                nodes[index]["y"] = 400.0
                canvas["nodes"] = nodes
                view["canvas"] = canvas
                guard core.setViewState(projectID, view).ok else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-restore-external setup=failed\n".utf8))
                    return
                }
                m.restoreCanvasNode(generationNodeID)
                try? await Task.sleep(for: .milliseconds(750))
                let memoryGroupPosition = m.canvasNode(id: groupID)?.position
                let restored = !m.canvasVisibility.isHidden(generationID)
                var savedGroupPosition: CGPoint?
                var savedRestored = false
                if let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any],
                   let nodes = canvas["nodes"] as? [[String: Any]] {
                    savedRestored = !(canvas["hiddenGenerations"] as? [String]
                        ?? []).contains(generationID)
                    if let saved = nodes.first(where: {
                        $0["id"] as? String == groupID
                    }), let x = (saved["x"] as? NSNumber)?.doubleValue,
                       let y = (saved["y"] as? NSNumber)?.doubleValue {
                        savedGroupPosition = CGPoint(x: x, y: y)
                    }
                }
                func matches(_ actual: CGPoint?) -> Bool {
                    guard let actual else { return false }
                    return abs(actual.x - 600) < 0.001
                        && abs(actual.y - 400) < 0.001
                }
                let memoryMatches = matches(memoryGroupPosition)
                let savedMatches = matches(savedGroupPosition)
                let memoryText = memoryGroupPosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                let savedText = savedGroupPosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-restore-external memoryGroup=\(memoryText) savedGroup=\(savedText) restored=\(restored) savedRestored=\(savedRestored) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if env["VALTZ_SNAPSHOT_CANVAS_DUPLICATE_EXTERNAL"] != nil {
                guard m.canvasNode(id: "gen:\(generationID)") != nil,
                      let groupID = m.addCanvasNode(
                          kind: .group, at: CGPoint(x: 40, y: 400)) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-duplicate-external setup=failed\n".utf8))
                    return
                }
                m.persistCanvas()
                let beforeIDs = Set(m.canvasGenerateNodes.map(\.id))
                guard var view = core.viewState(projectID)["view"] as? [String: Any],
                      var canvas = view["canvas"] as? [String: Any],
                      var nodes = canvas["nodes"] as? [[String: Any]],
                      let index = nodes.firstIndex(where: {
                          $0["id"] as? String == groupID
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-duplicate-external setup=failed\n".utf8))
                    return
                }
                nodes[index]["x"] = 600.0
                nodes[index]["y"] = 400.0
                canvas["nodes"] = nodes
                view["canvas"] = canvas
                guard core.setViewState(projectID, view).ok else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-duplicate-external setup=failed\n".utf8))
                    return
                }
                m.duplicateCanvasGeneration(generationID)
                var afterIDs = Set(m.canvasGenerateNodes.map(\.id))
                for _ in 0..<40 where afterIDs.count <= beforeIDs.count {
                    try? await Task.sleep(for: .milliseconds(100))
                    afterIDs = Set(m.canvasGenerateNodes.map(\.id))
                }
                let duplicated = afterIDs.count == beforeIDs.count + 1
                    && !afterIDs.isSubset(of: beforeIDs)
                let memoryGroupPosition = m.canvasNode(id: groupID)?.position
                var savedGroupPosition: CGPoint?
                var savedGenerationCount = 0
                if let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any],
                   let nodes = canvas["nodes"] as? [[String: Any]] {
                    savedGenerationCount = nodes.filter {
                        $0["generate"] as? String != nil
                    }.count
                    if let saved = nodes.first(where: {
                        $0["id"] as? String == groupID
                    }), let x = (saved["x"] as? NSNumber)?.doubleValue,
                       let y = (saved["y"] as? NSNumber)?.doubleValue {
                        savedGroupPosition = CGPoint(x: x, y: y)
                    }
                }
                let duplicatedSaved = savedGenerationCount == beforeIDs.count + 1
                func matches(_ actual: CGPoint?) -> Bool {
                    guard let actual else { return false }
                    return abs(actual.x - 600) < 0.001
                        && abs(actual.y - 400) < 0.001
                }
                let memoryMatches = matches(memoryGroupPosition)
                let savedMatches = matches(savedGroupPosition)
                let memoryText = memoryGroupPosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                let savedText = savedGroupPosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-duplicate-external memoryGroup=\(memoryText) savedGroup=\(savedText) duplicated=\(duplicated) duplicatedSaved=\(duplicatedSaved) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if env["VALTZ_SNAPSHOT_CANVAS_DUPLICATE_SOURCE_EXTERNAL"] != nil {
                let sourceNodeID = "gen:\(generationID)"
                guard let sourceBefore = m.canvasNode(id: sourceNodeID),
                      var view = core.viewState(projectID)["view"] as? [String: Any],
                      var canvas = view["canvas"] as? [String: Any],
                      var nodes = canvas["nodes"] as? [[String: Any]],
                      let index = nodes.firstIndex(where: {
                          $0["id"] as? String == sourceNodeID
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-duplicate-source-external setup=failed\n".utf8))
                    return
                }
                nodes[index]["x"] = 600.0
                nodes[index]["y"] = 400.0
                canvas["nodes"] = nodes
                view["canvas"] = canvas
                guard core.setViewState(projectID, view).ok else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-duplicate-source-external setup=failed\n".utf8))
                    return
                }
                m.duplicateCanvasGeneration(generationID)
                var duplicate: CanvasNode?
                for _ in 0..<40 {
                    duplicate = m.canvasNodes.first {
                        $0.kind == .generation && $0.generateNodeId != generationID
                    }
                    if duplicate != nil { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .milliseconds(500))
                let sourcePosition = m.canvasNode(id: sourceNodeID)?.position
                let duplicatePosition = duplicate.flatMap {
                    m.canvasNode(id: $0.id)?.position
                }
                var savedSourcePosition: CGPoint?
                if let savedView = core.viewState(projectID)["view"] as? [String: Any],
                   let savedCanvas = savedView["canvas"] as? [String: Any],
                   let savedNodes = savedCanvas["nodes"] as? [[String: Any]],
                   let saved = savedNodes.first(where: {
                       $0["id"] as? String == sourceNodeID
                   }), let x = (saved["x"] as? NSNumber)?.doubleValue,
                   let y = (saved["y"] as? NSNumber)?.doubleValue {
                    savedSourcePosition = CGPoint(x: x, y: y)
                }
                let sourceMatches = sourcePosition.map {
                    abs($0.x - 600) < 0.001 && abs($0.y - 400) < 0.001
                } ?? false
                let savedSourceMatches = savedSourcePosition.map {
                    abs($0.x - 600) < 0.001 && abs($0.y - 400) < 0.001
                } ?? false
                let duplicateText = duplicatePosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                let duplicateMatches: Bool
                if let duplicatePosition, let sourcePosition {
                    let sourceRect = CGRect(origin: sourcePosition,
                                            size: CGSize(width: 280, height: 180))
                    let duplicateRect = CGRect(origin: duplicatePosition,
                                               size: CGSize(width: 280, height: 180))
                    duplicateMatches = abs(duplicatePosition.x
                        - (sourcePosition.x + 40)) < 0.001
                        && !sourceRect.intersects(duplicateRect)
                } else {
                    duplicateMatches = false
                }
                let expectedDuplicateX = sourcePosition.map {
                    Int($0.x + 40)
                } ?? -1
                let sourceText = sourcePosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                let savedSourceText = savedSourcePosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-duplicate-source-external sourceBefore=\(Int(sourceBefore.position.x)),\(Int(sourceBefore.position.y)) source=\(sourceText) savedSource=\(savedSourceText) duplicate=\(duplicateText) expectedDuplicateX=\(expectedDuplicateX) duplicateMatches=\(duplicateMatches) sourceMatches=\(sourceMatches) savedSourceMatches=\(savedSourceMatches)\n".utf8))
            }
        }
        // Canvas reload regression: an external Core view-state update must
        // survive leaving and returning to the same project's canvas.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_RELOAD"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-reload setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            let useGeneration = env[
                "VALTZ_SNAPSHOT_CANVAS_RELOAD_GENERATION"] != nil
            let nodeID: String?
            if useGeneration {
                nodeID = m.addCanvasNode(
                    kind: .generation, target: "image",
                    at: CGPoint(x: 40, y: 40))
            } else {
                nodeID = m.addCanvasNode(
                    kind: .group, at: CGPoint(x: 40, y: 40))
            }
            guard let nodeID else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-reload setup=failed\n".utf8))
                return
            }
            if useGeneration {
                guard let generationID = m.canvasNode(id: nodeID)?
                    .generateNodeId else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-reload setup=failed\n".utf8))
                    return
                }
                for _ in 0..<40 where m.canvasGenerateNode(generationID) == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard m.canvasGenerateNode(generationID) != nil else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-reload setup=failed\n".utf8))
                    return
                }
            }
            m.canvasSelected = [nodeID]
            m.canvasZoom = 1.5
            m.canvasOffset = CGPoint(x: 20, y: 30)
            m.persistCanvas()
            m.show(.editor)
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(750))
            let roundTripSelection = m.canvasSelected.contains(nodeID)
            let roundTripZoom = m.canvasZoom
            let roundTripOffset = m.canvasOffset
            let exit = env["VALTZ_SNAPSHOT_CANVAS_RELOAD_EXIT"] ?? "editor"
            switch exit {
            case "gen": m.showGen()
            case "view": m.showViewOnly()
            default: m.show(.editor)
            }
            let external = CGPoint(x: 600, y: 400)
            guard var view = core.viewState(projectID)["view"] as? [String: Any],
                  var canvas = view["canvas"] as? [String: Any],
                  var nodes = canvas["nodes"] as? [[String: Any]],
                  let index = nodes.firstIndex(where: {
                      $0["id"] as? String == nodeID
                  }) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-reload setup=failed\n".utf8))
                return
            }
            nodes[index]["x"] = Double(external.x)
            nodes[index]["y"] = Double(external.y)
            canvas["nodes"] = nodes
            view["canvas"] = canvas
            guard core.setViewState(projectID, view).ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-reload setup=failed\n".utf8))
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(750))
            let memoryPosition = m.canvasNode(id: nodeID)?.position
            var savedPosition: CGPoint?
            if let view = core.viewState(projectID)["view"] as? [String: Any],
               let canvas = view["canvas"] as? [String: Any],
               let nodes = canvas["nodes"] as? [[String: Any]],
               let saved = nodes.first(where: {
                   $0["id"] as? String == nodeID
               }),
               let x = (saved["x"] as? NSNumber)?.doubleValue,
               let y = (saved["y"] as? NSNumber)?.doubleValue {
                savedPosition = CGPoint(x: x, y: y)
            }
            func matches(_ actual: CGPoint?) -> Bool {
                guard let actual else { return false }
                return abs(actual.x - external.x) < 0.001
                    && abs(actual.y - external.y) < 0.001
            }
            let memoryMatches = matches(memoryPosition)
            let savedMatches = matches(savedPosition)
            let memoryText = memoryPosition.map {
                "\(Int($0.x)),\(Int($0.y))"
            } ?? "-"
            let savedText = savedPosition.map {
                "\(Int($0.x)),\(Int($0.y))"
            } ?? "-"
            FileHandle.standardError.write(Data(
                "snapshot: canvas-reload exit=\(exit) memory=\(memoryText) saved=\(savedText) external=600,400 memoryMatches=\(memoryMatches) savedMatches=\(savedMatches) roundTripSelection=\(roundTripSelection) roundTripZoom=\(roundTripZoom) roundTripOffset=\(Int(roundTripOffset.x)),\(Int(roundTripOffset.y))\n".utf8))
        }
        // Canvas active-external regression: a Core view-state write made
        // while the canvas remains open must survive the next real refresh.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            guard let nodeID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 40, y: 40)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external setup=failed\n".utf8))
                return
            }
            m.persistCanvas()
            let localEdit = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_EDIT"] != nil
            let localAdd = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_ADD"] != nil
            let localTitle = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_TITLE"] != nil
            let localRemove = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_REMOVE"] != nil
            let localZoom = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_ZOOM"] != nil
            let localFit = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_FIT"] != nil
            let localConnect = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_CONNECT"] != nil
            let localDisconnect = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_DISCONNECT"] != nil
            let localLeave = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_LEAVE"] != nil
            let localPan = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_PAN"] != nil
            let localDrag = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_LOCAL_DRAG"] != nil
            var otherID: String?
            var addedID: String?
            if localEdit || localTitle || localRemove || localConnect
                || localDisconnect {
                guard let id = m.addCanvasNode(
                          kind: .group, at: CGPoint(x: 520, y: 420)) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-active-external setup=failed\n".utf8))
                    return
                }
                otherID = id
                if localDisconnect {
                    m.connectCanvas(from: nodeID, to: id)
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
            let dragStart = m.canvasNode(id: nodeID)?.position ?? .zero
            let race = env[
                "VALTZ_SNAPSHOT_CANVAS_ACTIVE_EXTERNAL_RACE"] != nil
            let external = CGPoint(x: 600, y: 400)
            guard var view = core.viewState(projectID)["view"] as? [String: Any],
                  var canvas = view["canvas"] as? [String: Any],
                  var nodes = canvas["nodes"] as? [[String: Any]],
                  let index = nodes.firstIndex(where: {
                      $0["id"] as? String == nodeID
                  }) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external setup=failed\n".utf8))
                return
            }
            nodes[index]["x"] = Double(external.x)
            nodes[index]["y"] = Double(external.y)
            canvas["nodes"] = nodes
            view["canvas"] = canvas
            if race {
                // Start the real Core read, then write before its MainActor
                // continuation can synchronize and persist the canvas.
                m.refreshCanvasGenerateNodes()
            }
            guard core.setViewState(projectID, view).ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external setup=failed\n".utf8))
                return
            }
            if localEdit {
                guard let otherID else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-active-external setup=failed\n".utf8))
                    return
                }
                m.moveCanvasNode(otherID, to: CGPoint(x: 100, y: 100))
                m.persistCanvas()
            } else if localAdd {
                addedID = m.addCanvasNode(
                    kind: .group, at: CGPoint(x: 100, y: 100))
                guard addedID != nil else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-active-external setup=failed\n".utf8))
                    return
                }
            } else if localTitle {
                guard let otherID else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-active-external setup=failed\n".utf8))
                    return
                }
                m.updateCanvasNodeTitle(otherID, "round40_local_title")
            } else if localRemove {
                guard let otherID else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-active-external setup=failed\n".utf8))
                    return
                }
                m.removeCanvasNode(otherID)
            } else if localZoom {
                m.setCanvasZoom(1.5)
            } else if localFit {
                m.canvasViewportSize = CGSize(width: 1200, height: 800)
                m.fitCanvas()
            } else if localConnect {
                guard let otherID else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-active-external setup=failed\n".utf8))
                    return
                }
                m.connectCanvas(from: nodeID, to: otherID)
            } else if localDisconnect {
                guard let otherID else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-active-external setup=failed\n".utf8))
                    return
                }
                m.disconnectCanvas(from: nodeID, to: otherID)
            } else if localLeave {
                m.leaveCanvas(persist: true)
            } else if localPan {
                let panStart = m.canvasPanStartOffset()
                m.canvasOffset = CGPoint(x: panStart.x + 120,
                                         y: panStart.y + 80)
                m.persistCanvas()
            } else if localDrag {
                let dragDestination = CGPoint(x: dragStart.x + 12,
                                              y: dragStart.y + 8)
                m.moveCanvasNode(nodeID, to: dragDestination)
                m.persistCanvas()
            } else if !race {
                try? await Task.sleep(for: .milliseconds(100))
                m.reloadAssets(force: true)
            }
            try? await Task.sleep(for: .milliseconds(750))
            let memoryPosition = m.canvasNode(id: nodeID)?.position
            let localPosition = otherID.flatMap {
                m.canvasNode(id: $0)?.position
            }
            let localMoved = localPosition.map {
                abs($0.x - 100) < 0.001 && abs($0.y - 100) < 0.001
            } ?? false
            var savedPosition: CGPoint?
            if let view = core.viewState(projectID)["view"] as? [String: Any],
               let canvas = view["canvas"] as? [String: Any],
               let nodes = canvas["nodes"] as? [[String: Any]],
               let saved = nodes.first(where: {
                   $0["id"] as? String == nodeID
               }),
               let x = (saved["x"] as? NSNumber)?.doubleValue,
               let y = (saved["y"] as? NSNumber)?.doubleValue {
                savedPosition = CGPoint(x: x, y: y)
            }
            func matches(_ actual: CGPoint?) -> Bool {
                guard let actual else { return false }
                return abs(actual.x - external.x) < 0.001
                    && abs(actual.y - external.y) < 0.001
            }
            let memoryMatches = matches(memoryPosition)
            let savedMatches = matches(savedPosition)
            let memoryText = memoryPosition.map {
                "\(Int($0.x)),\(Int($0.y))"
            } ?? "-"
            let savedText = savedPosition.map {
                "\(Int($0.x)),\(Int($0.y))"
            } ?? "-"
            FileHandle.standardError.write(Data(
                "snapshot: canvas-active-external race=\(race) memory=\(memoryText) saved=\(savedText) external=600,400 memoryMatches=\(memoryMatches) savedMatches=\(savedMatches) externalOnly=\(memoryMatches && savedMatches)\n".utf8))
            if localEdit {
                let localText = localPosition.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-local local=\(localText) localMoved=\(localMoved) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localAdd {
                let memoryAdded = addedID.map {
                    m.canvasNode(id: $0) != nil
                } ?? false
                var savedAdded = false
                if let addedID,
                   let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any],
                   let nodes = canvas["nodes"] as? [[String: Any]] {
                    savedAdded = nodes.contains(where: {
                        $0["id"] as? String == addedID
                    })
                }
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-add added=\(addedID != nil) memoryAdded=\(memoryAdded) savedAdded=\(savedAdded) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localTitle {
                let memoryTitle = otherID.flatMap {
                    m.canvasNode(id: $0)?.title
                } ?? "-"
                var savedTitle = "-"
                if let otherID,
                   let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any],
                   let nodes = canvas["nodes"] as? [[String: Any]] {
                    savedTitle = nodes.first(where: {
                        $0["id"] as? String == otherID
                    })?["title"] as? String ?? "-"
                }
                let titleSaved = savedTitle == "round40_local_title"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-title memoryTitle=\(memoryTitle) savedTitle=\(savedTitle) titleSaved=\(titleSaved) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localRemove {
                let memoryRemoved = otherID.map {
                    m.canvasNode(id: $0) == nil
                } ?? false
                var savedRemoval = false
                if let otherID,
                   let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any],
                   let nodes = canvas["nodes"] as? [[String: Any]] {
                    savedRemoval = !nodes.contains(where: {
                        $0["id"] as? String == otherID
                    }) && (canvas["removedNodes"] as? [String] ?? [])
                        .contains(otherID)
                }
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-remove memoryRemoved=\(memoryRemoved) savedRemoval=\(savedRemoval) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localZoom {
                let memoryZoom = m.canvasZoom
                var savedZoom: Double?
                if let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any] {
                    savedZoom = (canvas["zoom"] as? NSNumber)?.doubleValue
                }
                let zoomSaved = savedZoom.map {
                    abs($0 - 1.5) < 0.001
                } ?? false
                let savedZoomText = savedZoom.map { String($0) } ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-zoom memoryZoom=\(memoryZoom) savedZoom=\(savedZoomText) zoomSaved=\(zoomSaved) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localFit {
                let memoryZoom = m.canvasZoom
                let memoryOffset = m.canvasOffset
                var savedZoom: Double?
                var savedOffset: CGPoint?
                if let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any] {
                    savedZoom = (canvas["zoom"] as? NSNumber)?.doubleValue
                    if let offset = canvas["offset"] as? [Double],
                       offset.count == 2 {
                        savedOffset = CGPoint(x: offset[0], y: offset[1])
                    }
                }
                let transformSaved = savedZoom.map {
                    abs($0 - Double(memoryZoom)) < 0.001
                } == true && savedOffset.map {
                    abs($0.x - memoryOffset.x) < 0.001
                        && abs($0.y - memoryOffset.y) < 0.001
                } == true
                let savedZoomText = savedZoom.map { String($0) } ?? "-"
                let memoryOffsetText = "\(Int(memoryOffset.x)),\(Int(memoryOffset.y))"
                let savedOffsetText = savedOffset.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-fit memoryZoom=\(memoryZoom) savedZoom=\(savedZoomText) memoryOffset=\(memoryOffsetText) savedOffset=\(savedOffsetText) transformSaved=\(transformSaved) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localConnect {
                let memoryEdge = otherID.map { id in
                    m.canvasManualEdges.contains(where: {
                        $0.from == nodeID && $0.to == id
                    })
                } ?? false
                var savedEdge = false
                if let otherID,
                   let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any] {
                    savedEdge = (canvas["edges"] as? [[String: Any]] ?? [])
                        .contains(where: {
                            $0["from"] as? String == nodeID
                                && $0["to"] as? String == otherID
                        })
                }
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-connect memoryEdge=\(memoryEdge) savedEdge=\(savedEdge) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localDisconnect {
                let memoryDisconnected = otherID.map { id in
                    !m.canvasManualEdges.contains(where: {
                        $0.from == nodeID && $0.to == id
                    })
                } ?? false
                var savedDisconnected = false
                if let otherID,
                   let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any] {
                    savedDisconnected = !(canvas["edges"] as? [[String: Any]] ?? [])
                        .contains(where: {
                            $0["from"] as? String == nodeID
                                && $0["to"] as? String == otherID
                        })
                }
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-disconnect memoryDisconnected=\(memoryDisconnected) savedDisconnected=\(savedDisconnected) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localLeave {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-leave suspended=\(m.canvasSuspended) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localPan {
                let memoryOffset = m.canvasOffset
                var savedOffset: CGPoint?
                if let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any],
                   let offset = canvas["offset"] as? [Double], offset.count == 2 {
                    savedOffset = CGPoint(x: offset[0], y: offset[1])
                }
                let expectedOffset = CGPoint(x: 120, y: 80)
                let offsetSaved = savedOffset.map {
                    abs($0.x - expectedOffset.x) < 0.001
                        && abs($0.y - expectedOffset.y) < 0.001
                } ?? false
                let memoryOffsetText = "\(Int(memoryOffset.x)),\(Int(memoryOffset.y))"
                let savedOffsetText = savedOffset.map {
                    "\(Int($0.x)),\(Int($0.y))"
                } ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-pan memoryOffset=\(memoryOffsetText) savedOffset=\(savedOffsetText) offsetSaved=\(offsetSaved) memoryMatches=\(memoryMatches) savedMatches=\(savedMatches)\n".utf8))
            }
            if localDrag {
                let expectedPosition = CGPoint(x: external.x + 12,
                                               y: external.y + 8)
                func dragMatches(_ actual: CGPoint?) -> Bool {
                    guard let actual else { return false }
                    return abs(actual.x - expectedPosition.x) < 0.001
                        && abs(actual.y - expectedPosition.y) < 0.001
                }
                let memoryDragMatches = dragMatches(memoryPosition)
                let savedDragMatches = dragMatches(savedPosition)
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-active-external-drag memoryPosition=\(memoryText) savedPosition=\(savedText) expected=\(Int(expectedPosition.x)),\(Int(expectedPosition.y)) memoryDragMatches=\(memoryDragMatches) savedDragMatches=\(savedDragMatches)\n".utf8))
            }
            return
        }
        // Canvas group title refresh regression: an external Core view-state
        // edit must replace the card's draft when the node ID is unchanged.
        if let m = model,
           env["VALTZ_SNAPSHOT_CANVAS_GROUP_TITLE_REFRESH"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-group-title-refresh setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            m.canvasViewportSize = CGSize(width: 1200, height: 800)
            guard let nodeID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 40, y: 40)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-group-title-refresh setup=failed\n".utf8))
                return
            }
            let initialTitle = "round29_group_initial"
            m.updateCanvasNodeTitle(nodeID, initialTitle)
            try? await Task.sleep(for: .milliseconds(750))
            func fieldValues() -> [(placeholder: String, value: String)] {
                let roots = NSApp.windows.filter(\.isVisible).compactMap {
                    $0.contentView?.superview ?? $0.contentView
                }
                return roots.flatMap { root in
                    Self.fields(in: root).map {
                        (placeholder: $0.placeholderString ?? "-",
                         value: $0.stringValue)
                    }
                }
            }
            func hasValue(_ value: String, in fields: [(placeholder: String,
                                                           value: String)]) -> Bool {
                fields.contains { $0.value == value }
            }
            let initialFields = fieldValues()
            guard hasValue(initialTitle, in: initialFields) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-group-title-refresh setup=failed fields=\(initialFields)\n".utf8))
                return
            }
            let externalTitle = "round29_group_external"
            guard var view = core.viewState(projectID)["view"] as? [String: Any],
                  var canvas = view["canvas"] as? [String: Any],
                  var nodes = canvas["nodes"] as? [[String: Any]],
                  let index = nodes.firstIndex(where: {
                      $0["id"] as? String == nodeID
                  }) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-group-title-refresh setup=failed\n".utf8))
                return
            }
            nodes[index]["title"] = externalTitle
            canvas["nodes"] = nodes
            view["canvas"] = canvas
            guard core.setViewState(projectID, view).ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-group-title-refresh setup=failed\n".utf8))
                return
            }
            m.refreshCanvasGenerateNodes()
            for _ in 0..<40 where
                m.canvasNode(id: nodeID)?.title != externalTitle {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(750))
            let finalFields = fieldValues()
            let memoryTitle = m.canvasNode(id: nodeID)?.title ?? "-"
            var savedTitle = "-"
            if let view = core.viewState(projectID)["view"] as? [String: Any],
               let canvas = view["canvas"] as? [String: Any],
               let nodes = canvas["nodes"] as? [[String: Any]],
               let saved = nodes.first(where: {
                   $0["id"] as? String == nodeID
               }) {
                savedTitle = saved["title"] as? String ?? "-"
            }
            FileHandle.standardError.write(Data(
                "snapshot: canvas-group-title-refresh initialVisible=\(hasValue(initialTitle, in: initialFields)) oldVisible=\(hasValue(initialTitle, in: finalFields)) newVisible=\(hasValue(externalTitle, in: finalFields)) memoryTitle=\(memoryTitle) savedTitle=\(savedTitle) fields=\(finalFields)\n".utf8))
            if env["VALTZ_SNAPSHOT_CANVAS_GROUP_TITLE_EDIT"] != nil {
                let roots = NSApp.windows.filter(\.isVisible).compactMap {
                    $0.contentView?.superview ?? $0.contentView
                }
                guard let window = NSApp.windows.first(where: \.isVisible),
                      let root = roots.first,
                      let titleField = Self.fields(in: root).first(where: {
                          $0.stringValue == externalTitle
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-group-title-edit setup=failed\n".utf8))
                    return
                }
                window.makeFirstResponder(titleField)
                titleField.currentEditor()?.selectAll(nil)
                (window.firstResponder as? NSTextView)?.insertText(
                    "round29_group_local", replacementRange: NSRange(
                        location: NSNotFound, length: 0))
                (window.firstResponder as? NSTextView)?.insertNewline(nil)
                try? await Task.sleep(for: .milliseconds(750))
                let localFields = fieldValues()
                let localMemoryTitle =
                    m.canvasNode(id: nodeID)?.title ?? "-"
                var localSavedTitle = "-"
                if let view = core.viewState(projectID)["view"] as? [String: Any],
                   let canvas = view["canvas"] as? [String: Any],
                   let nodes = canvas["nodes"] as? [[String: Any]],
                   let saved = nodes.first(where: {
                       $0["id"] as? String == nodeID
                   }) {
                    localSavedTitle = saved["title"] as? String ?? "-"
                }
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-group-title-edit localVisible=\(hasValue("round29_group_local", in: localFields)) localMemoryTitle=\(localMemoryTitle) localSavedTitle=\(localSavedTitle)\n".utf8))
            }
            if env["VALTZ_SNAPSHOT_CANVAS_GROUP_TITLE_DRAFT"] != nil {
                let roots = NSApp.windows.filter(\.isVisible).compactMap {
                    $0.contentView?.superview ?? $0.contentView
                }
                guard let window = NSApp.windows.first(where: \.isVisible),
                      let root = roots.first,
                      let titleField = Self.fields(in: root).first(where: {
                          $0.stringValue == externalTitle
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-group-title-draft setup=failed\n".utf8))
                    return
                }
                window.makeFirstResponder(titleField)
                titleField.currentEditor()?.selectAll(nil)
                (window.firstResponder as? NSTextView)?.insertText(
                    "round29_group_draft", replacementRange: NSRange(
                        location: NSNotFound, length: 0))
                try? await Task.sleep(for: .milliseconds(250))
                let draftBefore = titleField.stringValue
                guard draftBefore == "round29_group_draft",
                      var view = core.viewState(projectID)["view"] as? [String: Any],
                      var canvas = view["canvas"] as? [String: Any],
                      var nodes = canvas["nodes"] as? [[String: Any]],
                      let index = nodes.firstIndex(where: {
                          $0["id"] as? String == nodeID
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-group-title-draft setup=failed\n".utf8))
                    return
                }
                nodes[index]["x"] = 600.0
                nodes[index]["y"] = 400.0
                canvas["nodes"] = nodes
                view["canvas"] = canvas
                guard core.setViewState(projectID, view).ok else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-group-title-draft setup=failed\n".utf8))
                    return
                }
                m.refreshCanvasGenerateNodes()
                for _ in 0..<40 {
                    if let position = m.canvasNode(id: nodeID)?.position,
                       abs(position.x - 600) < 0.001,
                       abs(position.y - 400) < 0.001 { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .milliseconds(750))
                let draftFields = fieldValues()
                let draftPreserved =
                    titleField.stringValue == "round29_group_draft"
                    && hasValue("round29_group_draft", in: draftFields)
                let draftMemoryTitle =
                    m.canvasNode(id: nodeID)?.title ?? "-"
                let draftPosition = m.canvasNode(id: nodeID)?.position
                let positionMatches = draftPosition.map {
                    abs($0.x - 600) < 0.001 && abs($0.y - 400) < 0.001
                } ?? false
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-group-title-draft draftPreserved=\(draftPreserved) draftAfter=\(titleField.stringValue) memoryTitle=\(draftMemoryTitle) positionMatches=\(positionMatches)\n".utf8))
            }
            return
        }
        // Canvas connection source removal regression: removing a source
        // while its draft is active must not leave an edge to a missing card.
        if let m = model,
           env["VALTZ_SNAPSHOT_CANVAS_CONNECTION_SOURCE_REMOVED"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-connection-source-removed setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            m.canvasViewportSize = CGSize(width: 1200, height: 800)
            guard let sourceID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 40, y: 40)),
                  let targetID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 600, y: 400)),
                  let source = m.canvasNode(id: sourceID),
                  let target = m.canvasNode(id: targetID) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-connection-source-removed setup=failed\n".utf8))
                return
            }
            m.beginCanvasConnection(from: source)
            let draftStarted = m.canvasConnecting?.from == sourceID
            m.removeCanvasNode(sourceID)
            let draftClearedOnRemove = m.canvasConnecting == nil
            let targetPoint = m.canvasScreenPoint(forWorld: CGPoint(
                x: target.position.x + target.size.width / 2,
                y: target.position.y + target.size.height / 2))
            m.finishCanvasConnection(at: targetPoint)
            // Also cover callers that invoke the connection operation directly.
            m.connectCanvas(from: sourceID, to: targetID)
            try? await Task.sleep(for: .milliseconds(250))
            let memoryIDs = m.canvasManualEdges.filter {
                $0.from == sourceID || $0.to == sourceID
            }.map(\.id).sorted()
            var savedIDs: [String] = []
            if let view = core.viewState(projectID)["view"] as? [String: Any],
               let canvas = view["canvas"] as? [String: Any],
               let edges = canvas["edges"] as? [[String: Any]] {
                savedIDs = edges.filter { edge in
                    edge["from"] as? String == sourceID
                        || edge["to"] as? String == sourceID
                }.compactMap { $0["id"] as? String }.sorted()
            }
            let invalidEdge = !memoryIDs.isEmpty || !savedIDs.isEmpty
            FileHandle.standardError.write(Data(
                "snapshot: canvas-connection-source-removed draftStarted=\(draftStarted) draftClearedOnRemove=\(draftClearedOnRemove) memory=\(memoryIDs) saved=\(savedIDs) invalidEdge=\(invalidEdge)\n".utf8))
            return
        }
        // Canvas prompt refresh regression: an external Core text edit must
        // replace the card's draft instead of leaving stale words on screen.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_PROMPT_REFRESH"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-prompt-refresh setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            m.canvasViewportSize = CGSize(width: 1200, height: 800)
            guard let nodeID = m.addCanvasNode(
                      kind: .prompt, at: CGPoint(x: 40, y: 40)),
                  let assetID = m.canvasNode(id: nodeID)?.assetId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-prompt-refresh setup=failed\n".utf8))
                return
            }
            let original = "round27_original_prompt"
            let external = "round27_external_prompt"
            guard core.setPromptText(project: projectID, asset: assetID,
                                     text: original).ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-prompt-refresh setup=failed\n".utf8))
                return
            }
            m.reloadAssets(force: true)
            try? await Task.sleep(for: .milliseconds(750))
            func textValues() -> [String] {
                let roots = NSApp.windows.filter(\.isVisible).compactMap {
                    $0.contentView?.superview ?? $0.contentView
                }
                return roots.flatMap { root in
                    Self.views(NSTextView.self, in: root).map(\.string)
                }
            }
            let initialValues = textValues()
            let initialVisible = initialValues.contains {
                $0.contains(original)
            }
            guard core.setPromptText(project: projectID, asset: assetID,
                                     text: external).ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-prompt-refresh setup=failed\n".utf8))
                return
            }
            m.reloadAssets(force: true)
            try? await Task.sleep(for: .milliseconds(750))
            let finalValues = textValues()
            let oldVisible = finalValues.contains { $0.contains(original) }
            let newVisible = finalValues.contains { $0.contains(external) }
            let assetText = m.asset(id: assetID)?.text ?? "-"
            FileHandle.standardError.write(Data(
                "snapshot: canvas-prompt-refresh initialVisible=\(initialVisible) oldVisible=\(oldVisible) newVisible=\(newVisible) assetText=\(assetText) values=\(finalValues.filter { $0.contains("round27") })\n".utf8))
            if env["VALTZ_SNAPSHOT_CANVAS_PROMPT_EDIT"] != nil {
                let local = "round27_local_edit"
                guard let window = NSApp.windows.first(where: \.isVisible),
                      let root = window.contentView?.superview
                        ?? window.contentView,
                      let editor = Self.views(NSTextView.self, in: root)
                        .first(where: { $0.string.contains(external) }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-prompt-edit setup=failed\n".utf8))
                    return
                }
                window.makeFirstResponder(editor)
                editor.selectAll(nil)
                editor.insertText(local, replacementRange: NSRange(
                    location: NSNotFound, length: 0))
                try? await Task.sleep(for: .milliseconds(750))
                let localValues = textValues()
                let localVisible = localValues.contains {
                    $0.contains(local)
                }
                let localAssetText = m.asset(id: assetID)?.text ?? "-"
                m.undoProject()
                try? await Task.sleep(for: .milliseconds(750))
                let undoValues = textValues()
                let undoVisible = undoValues.contains {
                    $0.contains(external)
                }
                let undoAssetText = m.asset(id: assetID)?.text ?? "-"
                m.redoProject()
                try? await Task.sleep(for: .milliseconds(750))
                let redoValues = textValues()
                let redoVisible = redoValues.contains { $0.contains(local) }
                let redoAssetText = m.asset(id: assetID)?.text ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-prompt-edit localVisible=\(localVisible) localAssetText=\(localAssetText) undoVisible=\(undoVisible) undoAssetText=\(undoAssetText) redoVisible=\(redoVisible) redoAssetText=\(redoAssetText)\n".utf8))
            }
            return
        }
        // Canvas inspector refresh regression: settings edited in Core must
        // replace local fields even when the generation node ID is unchanged.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_INSPECTOR_REFRESH"] != nil {
            guard let core = m.core, let projectID = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-refresh setup=failed\n".utf8))
                return
            }
            let secondsClear = env[
                "VALTZ_SNAPSHOT_CANVAS_INSPECTOR_SECONDS_CLEAR"] != nil
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            m.canvasViewportSize = CGSize(width: 1200, height: 800)
            guard let nodeID = m.addCanvasNode(
                      kind: .generation,
                      target: secondsClear ? "video" : "image",
                      at: CGPoint(x: 40, y: 40)),
                  let generationID = m.canvasNode(id: nodeID)?.generateNodeId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-refresh setup=failed\n".utf8))
                return
            }
            var initialSettings: [String: Any] = [
                "width": 111, "height": 222, "seed": 333,
            ]
            if secondsClear { initialSettings["seconds"] = 4.2 }
            guard core.generateNode(project: projectID, "set",
                                    ["node": generationID,
                                     "settings": initialSettings]).ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-refresh setup=failed\n".utf8))
                return
            }
            m.refreshCanvasGenerateNodes()
            for _ in 0..<40 {
                let gen = m.canvasGenerateNode(generationID)
                if gen?.width == 111 && gen?.height == 222
                    && gen?.seed == 333 { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard let initialGen = m.canvasGenerateNode(generationID),
                  initialGen.width == 111 && initialGen.height == 222
                    && initialGen.seed == 333
                    && (!secondsClear || initialGen.seconds == 4.2) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-refresh setup=failed\n".utf8))
                return
            }
            m.canvasSelected = [nodeID]
            m.canvasInspectorOpen = true
            try? await Task.sleep(for: .milliseconds(750))
            func fieldValues() -> [(placeholder: String, value: String)] {
                let roots = NSApp.windows.filter(\.isVisible).compactMap {
                    $0.contentView?.superview ?? $0.contentView
                }
                return roots.flatMap { root in
                    Self.fields(in: root).map {
                        (placeholder: $0.placeholderString ?? "-",
                         value: $0.stringValue)
                    }
                }
            }
            func hasValue(_ value: String, in fields: [(placeholder: String,
                                                           value: String)]) -> Bool {
                fields.contains { $0.value == value }
            }
            let initialFields = fieldValues()
            guard hasValue("111", in: initialFields),
                  hasValue("222", in: initialFields),
                  hasValue("333", in: initialFields),
                  (!secondsClear || hasValue("4.2", in: initialFields)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-refresh setup=failed fields=\(initialFields)\n".utf8))
                return
            }
            var externalSettings: [String: Any] = [
                "width": 444, "height": 555, "seed": 666,
            ]
            if secondsClear { externalSettings["seconds"] = 8.4 }
            guard core.generateNode(project: projectID, "set",
                                    ["node": generationID,
                                     "settings": externalSettings]).ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-refresh setup=failed\n".utf8))
                return
            }
            m.refreshCanvasGenerateNodes()
            for _ in 0..<40 {
                if m.canvasGenerateNode(generationID)?.width == 444
                    && (!secondsClear
                        || m.canvasGenerateNode(generationID)?.seconds == 8.4) {
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(250))
            let finalFields = fieldValues()
            let currentGen = m.canvasGenerateNode(generationID)
            let oldWidthVisible = hasValue("111", in: finalFields)
            let newWidthVisible = hasValue("444", in: finalFields)
            let oldHeightVisible = hasValue("222", in: finalFields)
            let newHeightVisible = hasValue("555", in: finalFields)
            let oldSeedVisible = hasValue("333", in: finalFields)
            let newSeedVisible = hasValue("666", in: finalFields)
            FileHandle.standardError.write(Data(
                "snapshot: canvas-inspector-refresh oldWidthVisible=\(oldWidthVisible) newWidthVisible=\(newWidthVisible) oldHeightVisible=\(oldHeightVisible) newHeightVisible=\(newHeightVisible) oldSeedVisible=\(oldSeedVisible) newSeedVisible=\(newSeedVisible) modelWidth=\(currentGen?.width ?? -1) modelHeight=\(currentGen?.height ?? -1) modelSeed=\(currentGen?.seed ?? -1) fields=\(finalFields)\n".utf8))
            if env["VALTZ_SNAPSHOT_CANVAS_INSPECTOR_PICKER"] != nil {
                let roots = NSApp.windows.filter(\.isVisible).compactMap {
                    $0.contentView?.superview ?? $0.contentView
                }
                let segments = roots.flatMap {
                    Self.views(NSSegmentedControl.self, in: $0)
                }
                let descriptions = segments.map { control in
                    let labels = (0..<control.segmentCount).map {
                        control.label(forSegment: $0) ?? "-"
                    }.joined(separator: "|")
                    return "\(labels):selected=\(control.selectedSegment)"
                }
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-picker controls=\(descriptions)\n".utf8))
                guard let control = segments.first(where: {
                    $0.segmentCount == 3
                }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-picker setup=failed\n".utf8))
                    return
                }
                let initialPreference =
                    m.canvasGenerateNode(generationID)?.preference ?? "-"
                let oldIndex = control.selectedSegment
                let newIndex = (oldIndex + 1) % control.segmentCount
                control.selectedSegment = newIndex
                control.performClick(nil)
                try? await Task.sleep(for: .milliseconds(750))
                let localPreference =
                    m.canvasGenerateNode(generationID)?.preference ?? "-"
                let localIndex = control.selectedSegment
                let externalPreference = localPreference == "quality"
                    ? "speed" : "quality"
                guard core.generateNode(project: projectID, "set",
                                        ["node": generationID,
                                         "settings": [
                                            "preference": externalPreference
                                         ]]).ok else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-picker setup=failed\n".utf8))
                    return
                }
                m.refreshCanvasGenerateNodes()
                for _ in 0..<40 {
                    if m.canvasGenerateNode(generationID)?.preference
                        == externalPreference { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .milliseconds(250))
                let current = m.canvasGenerateNode(generationID)
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-picker initial=\(initialPreference) local=\(localPreference) external=\(externalPreference) model=\(current?.preference ?? "-") oldIndex=\(oldIndex) localIndex=\(localIndex) externalIndex=\(control.selectedSegment) labels=\(descriptions)\n".utf8))
            }
            if env["VALTZ_SNAPSHOT_CANVAS_INSPECTOR_DRAFT"] != nil {
                let roots = NSApp.windows.filter(\.isVisible).compactMap {
                    $0.contentView?.superview ?? $0.contentView
                }
                guard let window = NSApp.windows.first(where: \.isVisible),
                      let root = roots.first,
                      let widthField = Self.fields(in: root).first(where: {
                          $0.stringValue == "444"
                      }),
                      let heightField = Self.fields(in: root).first(where: {
                          $0.stringValue == "555"
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-draft setup=failed\n".utf8))
                    return
                }
                window.makeFirstResponder(widthField)
                widthField.currentEditor()?.selectAll(nil)
                (window.firstResponder as? NSTextView)?.insertText(
                    "888", replacementRange: NSRange(
                        location: NSNotFound, length: 0))
                try? await Task.sleep(for: .milliseconds(250))
                let draftBefore = widthField.stringValue
                guard draftBefore == "888",
                      core.generateNode(project: projectID, "set",
                                        ["node": generationID,
                                         "settings": ["height": 777,
                                                      "seed": 999]]).ok else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-draft setup=failed\n".utf8))
                    return
                }
                m.refreshCanvasGenerateNodes()
                for _ in 0..<40 {
                    let gen = m.canvasGenerateNode(generationID)
                    if gen?.height == 777 && gen?.seed == 999 { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .milliseconds(250))
                let current = m.canvasGenerateNode(generationID)
                let draftPreserved = widthField.stringValue == "888"
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-draft draftPreserved=\(draftPreserved) draftAfter=\(widthField.stringValue) heightAfter=\(heightField.stringValue) modelWidth=\(current?.width ?? -1) modelHeight=\(current?.height ?? -1) modelSeed=\(current?.seed ?? -1)\n".utf8))
            }
            if env["VALTZ_SNAPSHOT_CANVAS_INSPECTOR_CLEAR"] != nil {
                func clearField(_ value: String) -> Bool {
                    let roots = NSApp.windows.filter(\.isVisible).compactMap {
                        $0.contentView?.superview ?? $0.contentView
                    }
                    guard let window = NSApp.windows.first(where: \.isVisible),
                          let root = roots.first,
                          let field = Self.fields(in: root).first(where: {
                              $0.stringValue == value
                          }) else { return false }
                    window.makeFirstResponder(field)
                    field.currentEditor()?.selectAll(nil)
                    (window.firstResponder as? NSTextView)?.delete(nil)
                    (window.firstResponder as? NSTextView)?.insertNewline(nil)
                    return field.stringValue.isEmpty
                }
                guard clearField("444") else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-clear setup=failed width\n".utf8))
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
                guard clearField("555") else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-clear setup=failed height\n".utf8))
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
                guard clearField("666") else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-clear setup=failed seed\n".utf8))
                    return
                }
                if secondsClear {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard clearField("8.4") else {
                        FileHandle.standardError.write(Data(
                            "snapshot: canvas-inspector-clear setup=failed seconds\n".utf8))
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(750))
                let current = m.canvasGenerateNode(generationID)
                let got = core.generateNode(project: projectID, "get",
                                            ["node": generationID])
                var coreWidth = -1
                var coreHeight = -1
                var coreSeed: Int64 = -2
                var coreSeconds = -1.0
                if let node = got.payload["node"] as? [String: Any] {
                    coreWidth = (node["width"] as? NSNumber)?.intValue ?? -1
                    coreHeight = (node["height"] as? NSNumber)?.intValue ?? -1
                    coreSeed = (node["seed"] as? NSNumber)?.int64Value ?? -2
                    coreSeconds = (node["seconds"] as? NSNumber)?.doubleValue ?? -1
                }
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-clear modelWidth=\(current?.width ?? -1) modelHeight=\(current?.height ?? -1) modelSeed=\(current?.seed ?? -2) coreWidth=\(coreWidth) coreHeight=\(coreHeight) coreSeed=\(coreSeed) fields=\(fieldValues())\n".utf8))
                if secondsClear {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-seconds-clear modelSeconds=\(current?.seconds ?? -1) coreSeconds=\(coreSeconds)\n".utf8))
                }
            }
            if env["VALTZ_SNAPSHOT_CANVAS_INSPECTOR_EDIT"] != nil {
                let roots = NSApp.windows.filter(\.isVisible).compactMap {
                    $0.contentView?.superview ?? $0.contentView
                }
                guard let window = NSApp.windows.first(where: \.isVisible),
                      let root = roots.first,
                      let widthField = Self.fields(in: root).first(where: {
                          $0.stringValue == "444"
                      }) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-inspector-edit setup=failed\n".utf8))
                    return
                }
                window.makeFirstResponder(widthField)
                widthField.currentEditor()?.selectAll(nil)
                (window.firstResponder as? NSTextView)?.insertText(
                    "777", replacementRange: NSRange(
                        location: NSNotFound, length: 0))
                (window.firstResponder as? NSTextView)?.insertNewline(nil)
                try? await Task.sleep(for: .milliseconds(750))
                let localFields = fieldValues()
                let localVisible = hasValue("777", in: localFields)
                let localModelWidth =
                    m.canvasGenerateNode(generationID)?.width ?? -1
                m.undoProject()
                try? await Task.sleep(for: .milliseconds(750))
                let undoFields = fieldValues()
                let undoVisible = hasValue("444", in: undoFields)
                let undoModelWidth =
                    m.canvasGenerateNode(generationID)?.width ?? -1
                m.redoProject()
                try? await Task.sleep(for: .milliseconds(750))
                let redoFields = fieldValues()
                let redoVisible = hasValue("777", in: redoFields)
                let redoModelWidth =
                    m.canvasGenerateNode(generationID)?.width ?? -1
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-inspector-edit localVisible=\(localVisible) localModelWidth=\(localModelWidth) undoVisible=\(undoVisible) undoModelWidth=\(undoModelWidth) redoVisible=\(redoVisible) redoModelWidth=\(redoModelWidth)\n".utf8))
            }
            return
        }
        // Canvas project round-trip regression: save a named package while
        // the canvas is open, close it, and reopen that real file.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_PROJECT_CHECK"] != nil {
            guard let core = m.core, let projectID = m.projectId,
                  let path = env["VALTZ_SNAPSHOT_CANVAS_PROJECT_PATH"] else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-project-check setup=failed\n".utf8))
                return
            }
            try? await Task.sleep(for: .milliseconds(750))
            let view = core.viewState(projectID)["view"] as? [String: Any]
            let saved = view?["canvas"] as? [String: Any]
            let savedNodes = saved?["nodes"] as? [[String: Any]] ?? []
            let memoryNodes = m.canvasNodes
            let savedPositions = savedNodes.compactMap { d -> (String, CGPoint)? in
                guard let id = d["id"] as? String,
                      let x = (d["x"] as? NSNumber)?.doubleValue,
                      let y = (d["y"] as? NSNumber)?.doubleValue else { return nil }
                return (id, CGPoint(x: x, y: y))
            }
            let positionsMatch = savedPositions.count == memoryNodes.count
                && savedPositions.allSatisfy { id, position in
                    guard let node = memoryNodes.first(where: { $0.id == id }) else {
                        return false
                    }
                    return abs(node.position.x - position.x) < 0.001
                        && abs(node.position.y - position.y) < 0.001
                }
            FileHandle.standardError.write(Data(
                "snapshot: canvas-project-check pathMatch=\(m.projectPath == path) screen=\(m.screen.rawValue) savedCount=\(savedNodes.count) memoryCount=\(memoryNodes.count) positionsMatch=\(positionsMatch) zoom=\(m.canvasZoom) offset=\(Int(m.canvasOffset.x)),\(Int(m.canvasOffset.y))\n".utf8))
        }
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_PROJECT_ROUNDTRIP"] != nil {
            guard let core = m.core, let oldProject = m.projectId,
                  let path = env["VALTZ_SNAPSHOT_CANVAS_PROJECT_PATH"] else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-project-roundtrip setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            guard let nodeID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 40, y: 40)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-project-roundtrip setup=failed\n".utf8))
                return
            }
            m.canvasZoom = 1.5
            m.canvasOffset = CGPoint(x: 20, y: 30)
            m.persistCanvas()
            guard m.save(as: URL(fileURLWithPath: path)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-project-roundtrip setup=failed\n".utf8))
                return
            }
            let savedProject = m.projectId ?? oldProject
            let savedMode = (core.viewState(savedProject)["view"]
                as? [String: Any])?["mode"] as? String
            let saveOnly = env["VALTZ_SNAPSHOT_CANVAS_PROJECT_SAVE_ONLY"] != nil
            if !saveOnly {
                m.retireProject(savedProject, path: path, anonymous: false)
                m.projectId = nil
                withAnimation { m.resetSession() }
                m.openProject(path: path)
                for _ in 0..<40 where m.projectId == nil
                    || m.screen != .canvas || m.canvasNode(id: nodeID) == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .milliseconds(750))
            }
            let position = m.canvasNode(id: nodeID)?.position
            let positionText = position.map {
                "\(Int($0.x)),\(Int($0.y))"
            } ?? "-"
            let reopenedMode = (core.viewState(m.projectId ?? savedProject)["view"]
                as? [String: Any])?["mode"] as? String
            FileHandle.standardError.write(Data(
                "snapshot: canvas-project-roundtrip saveOnly=\(saveOnly) savedMode=\(savedMode ?? "-") reopenedMode=\(reopenedMode ?? "-") screen=\(m.screen.rawValue) nodePresent=\(m.canvasNode(id: nodeID) != nil) position=\(positionText) zoom=\(m.canvasZoom) offset=\(Int(m.canvasOffset.x)),\(Int(m.canvasOffset.y))\n".utf8))
        }
        // Direct project switch without an explicit canvas save: the old
        // project's view-state must retain its unsaved canvas state.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_PROJECT_SWITCH"] != nil {
            guard let core = m.core, var oldProject = m.projectId,
                  let otherPath = env["VALTZ_SNAPSHOT_CANVAS_PROJECT_SWITCH_PATH"],
                  let oldPath = env["VALTZ_SNAPSHOT_CANVAS_PROJECT_SWITCH_OLD_PATH"] else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-project-switch setup=failed\n".utf8))
                return
            }
            if m.isAnonymous {
                guard m.save(as: URL(fileURLWithPath: oldPath)) else {
                    FileHandle.standardError.write(Data(
                        "snapshot: canvas-project-switch save-old=failed\n".utf8))
                    return
                }
                oldProject = m.projectId ?? oldProject
            }
            m.show(.canvas)
            try? await Task.sleep(for: .milliseconds(250))
            guard let nodeID = m.addCanvasNode(
                      kind: .group, at: CGPoint(x: 40, y: 40)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-project-switch setup=failed\n".utf8))
                return
            }
            // Use the production movement and zoom setters. Both changes
            // remain in memory until the project is closed.
            m.canvasViewportSize = CGSize(width: 1200, height: 800)
            let expectedPosition = CGPoint(x: 90, y: 100)
            m.moveCanvasNode(nodeID, to: expectedPosition)
            m.setCanvasZoom(1.5, at: CGPoint(x: 100, y: 100), persist: false)
            let expectedZoom = m.canvasZoom
            let expectedOffset = m.canvasOffset
            if env["VALTZ_SNAPSHOT_CANVAS_PROJECT_SWITCH_CLEAN"] != nil {
                // Save the project's document without writing the canvas:
                // view-state changes do not mark Core's undo log dirty.
                m.saveDocument()
            }
            let beforeState = core.projectState(oldProject)["state"] as? [String: Any]
            let beforeSwitchView = core.viewState(oldProject)["view"] as? [String: Any]
            let beforeSwitchCanvas = beforeSwitchView?["canvas"] as? [String: Any]
            let beforeSwitchNodes = beforeSwitchCanvas?["nodes"] as? [[String: Any]] ?? []
            FileHandle.standardError.write(Data(
                "snapshot: canvas-project-switch before nodes=\(beforeSwitchNodes.count) zoom=\((beforeSwitchCanvas?["zoom"] as? NSNumber)?.doubleValue ?? -1) memoryZoom=\(expectedZoom) memoryPosition=\(Int(expectedPosition.x)),\(Int(expectedPosition.y)) dirty=\(m.document.dirty) coreDirty=\(beforeState?["dirty"] as? Bool ?? false) untitled=\(m.document.untitled) anonymous=\(m.isAnonymous) suspended=\(m.canvasSuspended) loaded=\(m.canvasLoadedProject == oldProject)\n".utf8))
            let other = core.createProject(path: otherPath, name: "Other")
            guard other.ok else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-project-switch create=failed message=\(other.message)\n".utf8))
                return
            }
            m.closeProject(.open) {
                m.openProject(path: otherPath)
            }
            for _ in 0..<40 where m.projectId == oldProject || m.projectId == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let oldStillOpen = core.viewState(oldProject).ok
            FileHandle.standardError.write(Data(
                "snapshot: canvas-project-switch closed oldOpen=\(oldStillOpen) new=\(m.projectId ?? "-") screen=\(m.screen.rawValue)\n".utf8))
            // close_project removes the old workspace. Reopen the real
            // package before inspecting its persisted view-state.
            let reopened = core.openProject(path: oldPath)
            guard reopened.ok,
                  let reopenedProject = reopened["project"] as? String else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-project-switch reopen=failed message=\(reopened.message)\n".utf8))
                return
            }
            let oldView = core.viewState(reopenedProject)["view"] as? [String: Any]
            let oldCanvas = oldView?["canvas"] as? [String: Any]
            FileHandle.standardError.write(Data(
                "snapshot: canvas-project-switch after-old-view nodes=\((oldCanvas?["nodes"] as? [[String: Any]] ?? []).count) reopened=\(reopenedProject) recovered=\(reopened["recovered"] as? Bool ?? false)\n".utf8))
            let savedNodes = oldCanvas?["nodes"] as? [[String: Any]] ?? []
            let savedNode = savedNodes.first(where: { $0["id"] as? String == nodeID })
            let savedPoint = savedNode.map { d -> CGPoint in
                let x = (d["x"] as? NSNumber)?.doubleValue ?? -1
                let y = (d["y"] as? NSNumber)?.doubleValue ?? -1
                return CGPoint(x: x, y: y)
            }
            let savedZoom = (oldCanvas?["zoom"] as? NSNumber)?.doubleValue ?? -1
            let savedOffset = (oldCanvas?["offset"] as? [Any])?.compactMap {
                ($0 as? NSNumber)?.doubleValue
            }
            let positionMatches = savedPoint.map {
                abs($0.x - expectedPosition.x) < 0.001
                    && abs($0.y - expectedPosition.y) < 0.001
            } ?? false
            let zoomMatches = abs(savedZoom - expectedZoom) < 0.001
            let offsetMatches = savedOffset?.count == 2 && {
                abs(savedOffset![0] - expectedOffset.x) < 0.001
                    && abs(savedOffset![1] - expectedOffset.y) < 0.001
            }()
            let positionText = savedPoint.map {
                "\(Int($0.x)),\(Int($0.y))"
            } ?? "-"
            let offsetText = savedOffset.map {
                "\(Int($0[0])),\(Int($0[1]))"
            } ?? "-"
            FileHandle.standardError.write(Data(
                "snapshot: canvas-project-switch old=\(oldProject) new=\(m.projectId ?? "-") nodePresent=\(savedNode != nil) position=\(positionText) zoom=\(savedZoom) offset=\(offsetText) expectedPosition=\(Int(expectedPosition.x)),\(Int(expectedPosition.y)) expectedZoom=\(expectedZoom) positionMatches=\(positionMatches) zoomMatches=\(zoomMatches) offsetMatches=\(offsetMatches)\n".utf8))
        }
        // Canvas project-isolation regression: create a real view-state
        // node, then Start Over in the same anonymous session.
        if let m = model, env["VALTZ_SNAPSHOT_CANVAS_RESET"] != nil {
            guard m.isAnonymous, let oldProject = m.projectId else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-reset setup=failed\n".utf8))
                return
            }
            m.show(.canvas)
            guard let nodeID = m.addCanvasNode(
                kind: .group, at: CGPoint(x: 40, y: 40)) else {
                FileHandle.standardError.write(Data(
                    "snapshot: canvas-reset setup=failed\n".utf8))
                return
            }
            m.startOver()
            for _ in 0..<40 where m.projectId == oldProject {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // Let the replacement project's canvas reload finish.
            try? await Task.sleep(for: .milliseconds(750))
            let memoryIDs = m.canvasNodes.map(\.id).sorted()
            var persistedIDs: [String] = []
            if let newProject = m.projectId, let core = m.core {
                let view = core.viewState(newProject)["view"] as? [String: Any]
                let canvas = view?["canvas"] as? [String: Any]
                persistedIDs = (canvas?["nodes"] as? [[String: Any]] ?? [])
                    .compactMap { $0["id"] as? String }.sorted()
            }
            let leaked = memoryIDs.contains(nodeID)
                || persistedIDs.contains(nodeID)
            FileHandle.standardError.write(Data(
                "snapshot: canvas-reset old=\(oldProject) new=\(m.projectId ?? "-") node=\(nodeID) memory=\(memoryIDs) persisted=\(persistedIDs) leaked=\(leaked)\n".utf8))
        }
        // busy= the button greyed; went= a new session begun;
        // downloads= what runs on through it.
        if let m = model, env["VALTZ_SNAPSHOT_START_OVER"] != nil {
            let old = m.projectPath
            let busy = m.isBusy
            let modeBefore = m.projectMode ?? m.screen.rawValue
            m.startOver()
            let gone = !FileManager.default.fileExists(atPath: old)
            let modeAfter = m.projectMode ?? m.screen.rawValue
            FileHandle.standardError.write(Data(
                "snapshot: startOver busy=\(busy) went=\(m.projectPath != old) oldPackageGone=\(gone) mode=\(modeBefore)>\(modeAfter) downloads=\(Self.downloadSummary(m))\n".utf8))
        }
        // The editor's window closed as ⌘W closes it: asked about
        // first (VALTZ_SNAPSHOT_CLOSE answers), Cancel keeping it.
        // "cancel" | "discard" | "save:<path>": that close's answer
        // (the run's own quit takes VALTZ_SNAPSHOT_CLOSE's).
        // Several editor WINDOWS (EditorWindows), in turn: "new" another
        // window (File › New Window), "open:<pkg>" / "create:<pkg>" as
        // Open… and New Project… place one, "front:<i>" window i in front,
        // "cmdw" File › Close's ⌘W, "close:<i>" window i's close button,
        // "prompt:<words>" words in the front one's box, "attach:<file>"
        // a file staged in its row (an asset: it holds work), "stage" its
        // newest picture on its stage, "markup:<ops>" its markup toolbar's
        // MARKUP_OPS steps ("|" between), "cmdv" ⌘V posted to its window,
        // "menupaste" Edit › Paste down its responder chain (printing
        // `snapshot: windows-paste target=`), "unfocus" no view with its
        // keyboard, "focusprompt" the keyboard in its prompt, "markups"
        // what its stage holds of markup (`snapshot: windows-markups
        // open= ready= stage= canvas= selected= banner= layers=<id>:
        // <kind@x,y+...>`), "wait:<s>" -- each printing `snapshot: windows
        // <step> count= visible= front= menu= item= active= sessions=
        // list=<i>:<title>:<anon|named>:<shown>:<assets>` (item: File ›
        // Close's title).
        if let spec = env["VALTZ_SNAPSHOT_WINDOWS"] {
            let ws = EditorWindows.shared
            for step in spec.split(separator: ";").map(String.init) {
                let kv = step.split(separator: ":", maxSplits: 1)
                    .map(String.init)
                let arg = kv.count > 1 ? kv[1] : ""
                let at = Int(arg).flatMap {
                    ws.models.indices.contains($0) ? ws.models[$0] : nil
                }
                switch kv[0] {
                case "new": ws.newWindow(.anonymous)
                case "open": ws.open(URL(fileURLWithPath: arg))
                case "create": ws.create(URL(fileURLWithPath: arg))
                case "front": at?.bringToFront()
                case "cmdw": ws.closeWindowOrProject()
                case "close": at?.editorWindow?.performClose(nil)
                case "prompt": ws.menuModel.setPrompt(arg)
                case "attach":
                    ws.menuModel.addReferences([URL(fileURLWithPath: arg)])
                case "cmdv":
                    // ⌘V posted to the front one's window, as typed.
                    let m = ws.menuModel
                    if let w = m.editorWindow,
                       let ev = NSEvent.keyEvent(
                           with: .keyDown, location: .zero,
                           modifierFlags: [.command], timestamp: 0,
                           windowNumber: w.windowNumber, context: nil,
                           characters: "v", charactersIgnoringModifiers: "v",
                           isARepeat: false, keyCode: 9) {
                        NSApp.postEvent(ev, atStart: false)
                    }
                case "menupaste":
                    // Edit › Paste as the menu sends it: down the front
                    // window's responder chain, to whatever takes it.
                    let m = ws.menuModel
                    let sel = #selector(NSText.paste(_:))
                    var target = "-"
                    var r: NSResponder? = m.editorWindow?.firstResponder
                    while let x = r, !x.responds(to: sel) { r = x.nextResponder }
                    if let x = r {
                        target = String(describing: type(of: x))
                        _ = NSApp.sendAction(sel, to: x, from: nil)
                    } else if let d = m.editorWindow?.delegate,
                              d.responds(to: sel) {
                        target = String(describing: type(of: d))
                        let item = NSMenuItem(title: "Paste", action: sel,
                                              keyEquivalent: "v")
                        let ok = (d as? NSMenuItemValidation)?
                            .validateMenuItem(item) ?? false
                        target += ok ? ":enabled" : ":disabled"
                        if ok { _ = NSApp.sendAction(sel, to: d, from: nil) }
                    }
                    FileHandle.standardError.write(Data(
                        "snapshot: windows-paste target=\(target)\n".utf8))
                case "unfocus":
                    ws.menuModel.editorWindow?.makeFirstResponder(nil)
                case "focusprompt":
                    let m = ws.menuModel
                    m.focusPrompt(m.modality)
                case "markups":
                    // What the front one's stage holds of markup.
                    let m = ws.menuModel
                    let st = m.stageStack
                    let f = st?.canvas.flatMap { c in
                        c.fw.map { "\($0)x\(c.fh ?? 0)" } } ?? "-"
                    var layers: [String] = []
                    for l in st?.layerStack ?? [] {
                        guard let mk = l.markup else { continue }
                        let objs = mk.objects.map {
                            "\($0.kind.rawValue)@\(Int($0.x0)),\(Int($0.y0))"
                        }.joined(separator: "+")
                        let raster = mk.raster.isEmpty ? "" : "+raster"
                        layers.append("\(l.id):\(objs.isEmpty ? "-" : objs)\(raster)")
                    }
                    let sel = m.markup.selection.map(\.kind.rawValue)
                        .joined(separator: "+")
                    let line: String = "snapshot: windows-markups "
                        + "open=\(m.markupOpen) ready=\(m.markupReady) "
                        + "stage=\(st?.name ?? "-"):\(st?.kind ?? "-") "
                        + "canvas=\(f) projects=\(m.projectViews.count) "
                        + "selected=\(sel.isEmpty ? "-" : sel) "
                        + "banner=\(m.banner ?? "-") "
                        + "layers=\(layers.joined(separator: ","))\n"
                    FileHandle.standardError.write(Data(line.utf8))
                case "stage":
                    // The front one's newest picture on its stage.
                    let m = ws.menuModel
                    if let a = m.assets.last(where: {
                        $0.head > 0 && !$0.isDrawn && $0.kind == "image"
                    }) {
                        m.putOnStage(a)
                    }
                case "markup":
                    // Its markup toolbar's steps, as MARKUP_OPS's ("|").
                    let m = ws.menuModel
                    m.markupOpen = true
                    try? await Task.sleep(for: .milliseconds(300))
                    for op in arg.split(separator: "|") {
                        await ValtzApp.markupStep(m, String(op))
                        try? await Task.sleep(for: .milliseconds(450))
                    }
                case "wait":
                    try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
                default: break
                }
                try? await Task.sleep(for: .seconds(1.5))
                let front = ws.models.firstIndex { $0 === ws.front }
                    .map(String.init) ?? "-"
                let list = ws.models.enumerated().map { i, m in
                    let w = m.editorWindow
                    let shown = w == nil ? "-"
                        : w!.isMiniaturized ? "mini"
                        : w!.isVisible ? "shown" : "hidden"
                    let title: String = m.windowTitle
                        .replacingOccurrences(of: " ", with: "_")
                    let kind: String = m.isAnonymous ? "anon" : "named"
                    let mode: String = m.projectMode ?? m.screen.rawValue
                    return "\(i):\(title):\(kind):\(shown):\(m.assets.count):\(mode)"
                }.joined(separator: ",")
                let sessions = ((try? FileManager.default
                    .contentsOfDirectory(atPath: AppModel.sessionRoot.path))
                    ?? []).filter { !$0.hasSuffix(".lock") }.count
                let editors = NSApp.windows.filter {
                    ws.isEditor($0) && $0.isVisible
                }.count
                // File › Close's title as the menu has it now.
                var item = "-"
                for top in NSApp.mainMenu?.items ?? [] {
                    // As it opens: SwiftUI brings a menu up to date then.
                    if let sm = top.submenu {
                        sm.delegate?.menuNeedsUpdate?(sm)
                        sm.update()
                    }
                    for i in top.submenu?.items ?? []
                    where i.keyEquivalent == "w"
                        && i.keyEquivalentModifierMask == .command {
                        item = i.title.replacingOccurrences(of: " ",
                                                            with: "_")
                    }
                }
                let menu: String = ws.several ? "Close_Window"
                    : "Close_Project"
                let active: Bool = NSApp.isActive
                let count: Int = ws.models.count
                let line: String = "snapshot: windows \(step) count=\(count) "
                    + "visible=\(editors) front=\(front) menu=\(menu) "
                    + "item=\(item) active=\(active) sessions=\(sessions) "
                    + "list=\(list)\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
        }
        if let m = model, let a = env["VALTZ_SNAPSHOT_CLOSE_WINDOW"],
           let w = m.editorWindow {
            let guarded = w.delegate is WindowCloseGuard
            m.snapshotCloseAnswer = a
            w.performClose(nil)
            m.snapshotCloseAnswer = nil
            try? await Task.sleep(for: .seconds(1))
            FileHandle.standardError.write(Data(
                "snapshot: close-window answer=\(a) guarded=\(guarded) open=\(m.editorWindow?.isVisible == true) confirmed=\(m.closeConfirmed)\n".utf8))
        }
        // The stage's compare mode ("difference"), once a result
        // has landed to compare.
        if let m = model, let name = env["VALTZ_SNAPSHOT_STAGE_MODE"],
           let mode = CompareMode(rawValue: name) {
            for _ in 0..<Int(delay * 4) where !m.canAdjust {
                try? await Task.sleep(for: .milliseconds(250))
            }
            m.setStageMode(mode)
        }
        // Once a result has landed: attach a picture, then click
        // badges ("0,0") -- the base toggle against a result.
        if let m = model, env["VALTZ_SNAPSHOT_THEN_ATTACH"] != nil
            || env["VALTZ_SNAPSHOT_THEN_CLICK_BADGE"] != nil {
            for _ in 0..<Int(delay * 4) where !m.canAdjust {
                try? await Task.sleep(for: .milliseconds(250))
            }
            if let f = env["VALTZ_SNAPSHOT_THEN_ATTACH"] {
                let url = URL(fileURLWithPath: f)
                m.addReferences([url])
                for _ in 0..<100 where m.asset(forFile: url) == nil {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            for n in (env["VALTZ_SNAPSHOT_THEN_CLICK_BADGE"] ?? "")
                .split(separator: ",").compactMap({ Int($0) }) {
                try? await Task.sleep(for: .milliseconds(400))
                m.toggleBase(picture: n)
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        // Save… as an export ("exr:/tmp/out.exr"), as the save
        // panel's format menu would, of the asset on the stage (the
        // newest picture or video put there when the stage has
        // another kind).
        if let m = model, let spec = env["VALTZ_SNAPSHOT_EXPORT"],
           let colon = spec.firstIndex(of: ":") {
            let choice = ExportChoice(rawValue: String(spec[..<colon]))
                ?? .original
            let dest = URL(fileURLWithPath:
                String(spec[spec.index(after: colon)...]))
            let kind = choice.video ? "video" : "image"
            if m.currentAsset?.kind != kind,
               let last = m.assets.last(where: {
                   $0.kind == kind && $0.head > 0
               }) {
                m.putOnStage(last)
            }
            try? FileManager.default.removeItem(at: dest)
            m.save(to: dest, as: choice,
                   promptAndSeed: env["VALTZ_SNAPSHOT_SAVE_PROMPT"] == "on")
            // VALTZ_SNAPSHOT_EXPORT_WAIT=<s>: the snapshot that long
            // after it starts, while it runs (a clip's export on the
            // stage), not once it is saved.
            if let wait = env["VALTZ_SNAPSHOT_EXPORT_WAIT"]
                .flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(wait))
                let size = m.exportShow?.preview.map {
                    "\($0.width)x\($0.height)" } ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: exporting caption=\(m.exportCaption) preview=\(size)\n".utf8))
                if env["VALTZ_SNAPSHOT_EXPORT_STOP"] != nil {
                    m.stopExport()
                    try? await Task.sleep(for: .seconds(1.5))
                    FileHandle.standardError.write(Data(
                        "snapshot: export-stopped showing=\(m.exportShow != nil) exists=\(FileManager.default.fileExists(atPath: dest.path))\n".utf8))
                }
            }
            for _ in 0..<Int(delay * 4) where
                env["VALTZ_SNAPSHOT_EXPORT_WAIT"] == nil &&
                !FileManager.default.fileExists(atPath: dest.path) {
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .milliseconds(500))
            FileHandle.standardError.write(Data(
                "snapshot: export \(choice.rawValue) -> \(dest.path) exists=\(FileManager.default.fileExists(atPath: dest.path)) choices=\(m.exportChoices.map(\.rawValue))\n".utf8))
        }
        // Save… through its panel: "jpeg:60:/tmp/out.jpg" (the
        // format, its quality -- a JPEG's 1...100, PNG's or TIFF's
        // depth 8 or 16 -- and the file), chosen in the panel as a
        // person would, then Save pressed. With VALTZ_SNAPSHOT_SHARE
        // the share menu opens first (captured a moment) and its
        // Save… item runs it.
        let saveSpec = (env["VALTZ_SNAPSHOT_SAVE"] ?? "")
            .split(separator: ":", maxSplits: 2).map(String.init)
        if saveSpec.count == 3 {
            let dest = URL(fileURLWithPath: saveSpec[2])
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.createDirectory(
                at: dest.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            ShareButton.scriptedDestination = dest
            ShareButton.script = { panel, options in
                // A click on the Format menu, as a pointer makes it:
                // does its menu open?
                FileHandle.standardError.write(Data(
                    "snapshot: panel sheetParent=\(panel.sheetParent.map { String(describing: type(of: $0)) } ?? "-") visible=\(panel.isVisible) accessoryWindow=\(panel.accessoryView?.window.map { "\(type(of: $0))#\($0.windowNumber)" } ?? "-") panel#\(panel.windowNumber)\n".utf8))
                if env["VALTZ_SNAPSHOT_SAVE_CLICK"] != nil,
                   let acc = panel.accessoryView,
                   let w = acc.window {
                    ValtzApp.clickFirstControl(in: acc, window: w)
                }
                let f = ExportChoice(rawValue: saveSpec[0]) ?? .original
                options.setFormat(f)
                if f.hasDepth { options.setDeep(saveSpec[1] == "16") }
                if let q = Double(saveSpec[1]), f == .jpeg {
                    options.setQuality(q)
                }
                // VALTZ_SNAPSHOT_SAVE_PROMPT=on|off: its Prompt and Seed.
                if let on = env["VALTZ_SNAPSHOT_SAVE_PROMPT"] {
                    options.setPromptAndSeed(on == "on")
                }
                // A movie's encoding, as its rows set it:
                // "rate=bitrate,bitrate=8,peak=12,keyframes=2,bframes=0,
                // profile=main,level=4.1,entropy=cavlc,prores=422lt,
                // hevc=main,quality=60"; the accessory drawn to
                // <snapshot>-save.png.
                if let spec = env["VALTZ_SNAPSHOT_SAVE_VIDEO"],
                   let rows = options.video {
                    var v = rows.settings
                    for part in spec.split(separator: ",") {
                        let kv = part.split(separator: "=").map(String.init)
                        guard kv.count == 2 else { continue }
                        let n = Double(kv[1]) ?? 0
                        switch kv[0] {
                        case "rate":
                            v.rate = VideoEncodingSettings.Rate(
                                rawValue: kv[1]) ?? v.rate
                        case "bitrate": v.bitrate = n
                        case "peak": v.peak = n
                        case "quality": v.quality = n
                        case "keyframes": v.keyframes = n
                        case "bframes": v.bFrames = n != 0
                        case "profile": v.profile = kv[1]
                        case "level": v.level = kv[1]
                        case "entropy": v.entropy = kv[1]
                        case "hevc": v.hevcProfile = kv[1]
                        case "prores":
                            if f == .prores4444 { v.prores4444 = kv[1] }
                            else { v.prores422 = kv[1] }
                        default: break
                        }
                    }
                    rows.set(v)
                    options.apply()
                }
                Task { @MainActor in
                    // Long enough to capture the panel.
                    try? await Task.sleep(for: .seconds(3))
                    if let acc = panel.accessoryView,
                       let snap = env["VALTZ_SNAPSHOT"],
                       let rep = acc.bitmapImageRepForCachingDisplay(
                           in: acc.bounds) {
                        acc.cacheDisplay(in: acc.bounds, to: rep)
                        let out = (snap as NSString).deletingPathExtension
                            + "-save.png"
                        try? rep.representation(using: .png,
                                                properties: [:])?
                            .write(to: URL(fileURLWithPath: out))
                    }
                    let video = options.videoEncoding.map { j in
                        j.keys.sorted().map { k in "\(k)=\(j[k]!)" }
                            .joined(separator: ",")
                    } ?? "-"
                    FileHandle.standardError.write(Data(
                        "snapshot: save video=\(video) levels=\(options.video?.levelChoices ?? "-")\n".utf8))
                    FileHandle.standardError.write(Data(
                        "snapshot: save panel \(type(of: panel)) choice=\(options.choice.rawValue) quality=\(options.jpegQuality.map(String.init) ?? "-") estimate=\(options.estimate.map(String.init) ?? "-") name=\(panel.nameFieldStringValue) promptSeed=\(options.writesPromptAndSeed ? "on" : options.promptAndSeed ? "greyed" : "off") seed=\(options.madeFrom.map { $0.seed.map(String.init) ?? "none" } ?? "-") promptNote=\(options.promptNoteText.replacingOccurrences(of: " ", with: "_"))\n".utf8))
                    // As Save would: NSSavePanel.ok(_:) throws when
                    // not sent by its button.
                    if let parent = panel.sheetParent {
                        parent.endSheet(panel, returnCode: .OK)
                    } else {
                        NSApp.stopModal(withCode: .OK)
                    }
                }
            }
        }
        if let m = model, env["VALTZ_SNAPSHOT_SHARE"] != nil {
            m.shareRequest += 1
            try? await Task.sleep(for: .milliseconds(2500))
            let menu = ShareButton.openedMenu
            let file = NSApp.mainMenu?.items.dropFirst().first?.submenu
            // As it is about to open: SwiftUI brings its items up to
            // date then, not before.
            if let file { file.delegate?.menuNeedsUpdate?(file) }
            FileHandle.standardError.write(Data(
                "snapshot: share menu \(menu?.items.map(\.title) ?? []) file=\(file?.items.map { $0.title + ($0.keyEquivalent.isEmpty ? "" : "⌘" + $0.keyEquivalent) } ?? [])\n".utf8))
            menu?.cancelTracking()
            // "sheet": its Share… then -- the system's sheet.
            if env["VALTZ_SNAPSHOT_SHARE"] == "sheet",
               let i = menu?.items.lastIndex(where: { !$0.isSeparatorItem }) {
                try? await Task.sleep(for: .milliseconds(300))
                ValtzApp.fromRunLoop { menu?.performActionForItem(at: i) }
            } else if saveSpec.count == 3 {
                try? await Task.sleep(for: .milliseconds(300))
                // From the run loop, as a click is: run from this
                // task, the panel's modal loop would hold the main
                // queue -- and every main-actor task -- until it
                // closed.
                ValtzApp.fromRunLoop { menu?.performActionForItem(at: 0) }
            }
        } else if let m = model, saveSpec.count == 3 {
            ValtzApp.fromRunLoop { ShareButton.save(m) }
        }
        if saveSpec.count == 3 {
            let dest = URL(fileURLWithPath: saveSpec[2])
            for _ in 0..<Int(delay * 4) where
                !FileManager.default.fileExists(atPath: dest.path) {
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .milliseconds(500))
            let size = (try? FileManager.default.attributesOfItem(
                atPath: dest.path)[.size] as? Int) ?? -1
            FileHandle.standardError.write(Data(
                "snapshot: saved \(dest.path) bytes=\(size)\n".utf8))
        }
        // Pictures onto the compare's sides, as a drop on A or B makes
        // it (the asset list's rows, and their bases): "b:<asset>"
        // compares an asset as B, "a:base:<asset>" the picture it was
        // made from as A ("newest" the newest generated picture,
        // "newest-edit" the newest with a base); "stage:<asset>" a
        // made clip's or song's Show on Stage ("newest-video",
        // "newest-audio"); "return" puts the current state back in A.
        if let m = model, let spec = env["VALTZ_SNAPSHOT_COMPARE"] {
            let made = m.assets.filter(\.isGeneration)
                .sorted { $0.created > $1.created }
            @MainActor func pick(_ arg: String) -> AssetDTO? {
                switch arg {
                case "newest": made.first { $0.kind == "image" }
                case "newest-video": made.first { $0.kind == "video" }
                case "newest-audio": made.first { $0.kind == "audio" }
                case "newest-edit": made.first { m.baseEntry(of: $0) != nil }
                default: m.asset(id: arg)
                }
            }
            for step in spec.split(separator: ";") {
                try? await Task.sleep(for: .milliseconds(600))
                if step == "return" {
                    m.returnToCurrent()
                    continue
                }
                // "draw:<file.png>": the window drawn (AppKit's).
                if step.hasPrefix("draw:") {
                    Self.drawWindow(to: String(step.dropFirst(5)))
                    continue
                }
                let p = step.split(separator: ":").map(String.init)
                guard p.count >= 2, let a = pick(p.last ?? "") else {
                    continue
                }
                if p[0] == "stage" {
                    m.showMadeOnStage(a)
                    continue
                }
                // The list's click while comparing ("view:<id>": not
                // viewed but one of the sides, said), and a composition
                // made active from it ("listactive:<id>": the compare
                // ended) -- printing `compareOn= stage= viewed= banner=`.
                if p[0] == "view" || p[0] == "listactive" {
                    if p[0] == "view" {
                        if !m.refusedForCompare(a) { m.viewAsset(a) }
                    } else {
                        m.activateFromList(a)
                    }
                    try? await Task.sleep(for: .milliseconds(900))
                    let stage = m.stageAssetId.flatMap { m.asset(id: $0)?.name }
                        ?? "-"
                    let viewed = m.viewedAsset.flatMap { m.asset(id: $0)?.name }
                        ?? "-"
                    FileHandle.standardError.write(Data(
                        "snapshot: compare \(step) compareOn=\(m.compareOn) b=\(m.stage.b != nil) stage=\(stage.replacingOccurrences(of: " ", with: "_")) viewed=\(viewed) banner=\((m.banner ?? "-").replacingOccurrences(of: " ", with: "_"))\n".utf8))
                    continue
                }
                let slot: StageSlot = p[0] == "a" ? .a : .b
                let took: Bool
                if p.count == 3 && p[1] == "base" {
                    took = m.baseEntry(of: a).map {
                        m.dropOnCompare($0.url, in: slot)
                    } ?? false
                } else {
                    took = m.dropOnCompare(URL(string: AppModel
                        .assetPrefix + a.id)!, in: slot)
                }
                FileHandle.standardError.write(Data(
                    "snapshot: compare \(step) took=\(took)\n".utf8))
            }
            try? await Task.sleep(for: .milliseconds(600))
        }
        // Toggles in turn, animated as their buttons are --
        // "inspector:2,generate:3": the inspector 2 s after this
        // point, then the generation card's drawer 3 s after that
        // (inspector | editor | compare | generate | adjust | crop | trim). Each prints
        // its time, to find it in a filmed run.
        if let m = model, let steps = env["VALTZ_SNAPSHOT_TOGGLES"] {
            for step in steps.split(separator: ",") {
                let p = step.split(separator: ":").map(String.init)
                guard p.count == 2, let w = Double(p[1]) else { continue }
                try? await Task.sleep(for: .seconds(w))
                FileHandle.standardError.write(Data(
                    "snapshot: toggle \(p[0]) at \(Date().timeIntervalSince1970)\n".utf8))
                withAnimation(AppModel.motion) {
                    if p[0] == "inspector" {
                        m.inspectorOpen.toggle()
                    } else if p[0] == "editor" {
                        m.toggleImmersivePrompt()
                    } else if p[0] == "compare" {
                        m.toggleCompare()
                        FileHandle.standardError.write(Data(
                            "snapshot: compare on=\(m.compareOn) b=\(m.stage.b.map { "\($0.width)x\($0.height)" } ?? "-") mode=\(m.stage.mode)\n".utf8))
                    } else if p[0] == "appearance" {
                        // The bulb: light <-> dark, faded.
                        m.setAppearance(dark: !m.appearsDark,
                                        animated: true)
                        // A transition is kept under kCATransition.
                        let fades = NSApp.windows.filter(\.isVisible)
                            .compactMap { w in
                                (w.contentView?.superview?.layer
                                    ?? w.contentView?.layer)?
                                    .animation(forKey: kCATransition)
                                    .map { "\($0.duration)s" }
                            }
                        FileHandle.standardError.write(Data(
                            "snapshot: appearance dark=\(m.appearsDark) fades=\(fades.joined(separator: ","))\n".utf8))
                    } else if let panel = ComposerPanel.allCases.first(
                        where: { "\($0)" == p[0] }) {
                        m.openPanel = m.openPanel == panel ? nil : panel
                    }
                }
            }
        }
        if let m = model, env["VALTZ_SNAPSHOT_DRAG_READY"] != nil {
            m.stageDragReady = true
        }
        // The search's target first (VALTZ_SNAPSHOT_SEARCH_TARGET=ui|
        // layers|assets, its magnifier's menu), then its words; then
        // VALTZ_SNAPSHOT_SEARCH_STEPS="next;next;prev" its ‹ › -- each
        // printing `snapshot: search <step> target= matches= current=
        // timeline= inspector=`.
        if let m = model, let t = env["VALTZ_SNAPSHOT_SEARCH_TARGET"],
           let target = SearchTarget(rawValue: t) {
            m.setSearchTarget(target)
        }
        if let m = model, let q = env["VALTZ_SNAPSHOT_SEARCH"] {
            m.searchText = q
            // Found as the field's change finds them (RootView's onChange),
            // a pass later.
            try? await Task.sleep(for: .milliseconds(400))
            let say = { (step: String) in
                let cur = m.searchCurrentId.map { id in
                    m.asset(id: id)?.name ?? m.stageStack?.layerStack
                        .first { l in l.id == id }?.title ?? id
                } ?? "-"
                FileHandle.standardError.write(Data(
                    "snapshot: search \(step) target=\(m.searchTarget.rawValue) matches=\(m.searchMatches.count) current=\(m.searchIndex + 1):\(cur.replacingOccurrences(of: " ", with: "_")) timeline=\(m.timelineOpen) inspector=\(m.inspectorOpen ? m.inspectorTab.rawValue : "-")\n".utf8))
            }
            say("query")
            for step in (env["VALTZ_SNAPSHOT_SEARCH_STEPS"] ?? "")
                .split(separator: ";").map(String.init) {
                switch step {
                case "next": m.stepSearch(1)
                case "prev": m.stepSearch(-1)
                default: break
                }
                try? await Task.sleep(for: .milliseconds(300))
                say(step)
            }
        }
        // The title bar's zoom group: "in,in,out,fit,actual" -- each
        // step printed with the card it leaves (`snapshot: zoom-step`).
        if let m = model, let z = env["VALTZ_SNAPSHOT_ZOOM"] {
            for step in z.split(separator: ",") {
                switch step {
                case "in": m.zoom(.zoomIn)
                case "out": m.zoom(.zoomOut)
                case "fit": m.zoom(.fit)
                case "actual": m.zoom(.actualSize)
                case "unfit": m.toggleFit()
                default: break
                }
                try? await Task.sleep(for: .milliseconds(200))
                let v = m.currentViewer
                FileHandle.standardError.write(Data(
                    "snapshot: zoom-step \(step) zoom=\(v.zoomText) fit=\(v.fitting) \(Self.cardSummary(m))\n".utf8))
            }
        }
        // A pan of the stage ("-4000,2500": points, as a drag or a
        // trackpad moves it -- through the canvas's own pan, in 20
        // steps), then where the picture is in the view. Not mouse
        // events: a test window is never active, and its first click
        // would only activate it.
        if let spec = env["VALTZ_SNAPSHOT_PAN"],
           let win = NSApp.windows.first(where: {
               $0.isVisible && Self.find(CompareCanvas.self,
                                         in: $0.contentView ?? NSView()) != nil
           }),
           let canvas = Self.find(CompareCanvas.self,
                                  in: win.contentView ?? NSView()) {
            let d = spec.split(separator: ",").compactMap { Double($0) }
            if d.count == 2 {
                for _ in 0..<20 {
                    canvas.panBy(dx: d[0] / 20, dy: d[1] / 20)
                }
                try? await Task.sleep(for: .milliseconds(300))
                let shown = canvas.shownRectA
                let seen = shown.intersection(canvas.bounds)
                FileHandle.standardError.write(Data(
                    "snapshot: shown=\(Int(shown.minX)),\(Int(shown.minY)) \(Int(shown.width))x\(Int(shown.height)) in \(Int(canvas.bounds.width))x\(Int(canvas.bounds.height)), visible \(Int(seen.width))x\(Int(seen.height)) pt\n".utf8))
            }
        } else if let spec = env["VALTZ_SNAPSHOT_PAN"],
                  let clip = ClipZoomView.shown, clip.window != nil {
            // A clip on the stage: its zoom view's pan.
            let d = spec.split(separator: ",").compactMap { Double($0) }
            if d.count == 2 {
                for _ in 0..<20 {
                    clip.panBy(dx: d[0] / 20, dy: d[1] / 20)
                }
                try? await Task.sleep(for: .milliseconds(300))
                let shown = clip.frameRect
                let seen = shown.intersection(clip.bounds)
                FileHandle.standardError.write(Data(
                    "snapshot: shown=\(Int(shown.minX)),\(Int(shown.minY)) \(Int(shown.width))x\(Int(shown.height)) in \(Int(clip.bounds.width))x\(Int(clip.bounds.height)), visible \(Int(seen.width))x\(Int(seen.height)) pt clip\n".utf8))
            }
        }
        // A screen ("log"), or Settings on a page ("capabilities",
        // "storage", "general") -- then the snapshot is of that window.
        if let m = model, let s = env["VALTZ_SNAPSHOT_SCREEN"],
           let screen = AppScreen(rawValue: s) {
            m.show(screen)
            // Its animated switch done before anything after it -- and the
            // capture, which caught the bar and the page apart.
            try? await Task.sleep(for: .seconds(0.8 * AppModel.animationScale))
        }
        // The LOG searched (with VALTZ_SNAPSHOT_SCREEN=log): "wait:<s>;
        // query:<words>;next;prev" -- the title bar's field, ‹ › -- each
        // printing `snapshot: log-search <step> rows= query= matches=
        // current=`.
        if let m = model, let spec = env["VALTZ_SNAPSHOT_LOG_SEARCH"] {
            let log = m.logState
            for step in spec.split(separator: ";").map(String.init) {
                let kv = step.split(separator: ":", maxSplits: 1)
                    .map(String.init)
                let arg = kv.count == 2 ? kv[1] : ""
                switch kv[0] {
                case "wait":
                    try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
                case "query": log.query = arg
                case "next": log.nextMatch()
                case "prev": log.previousMatch()
                default: break
                }
                // The text view finds them a pass later.
                try? await Task.sleep(for: .milliseconds(400))
                FileHandle.standardError.write(Data(
                    "snapshot: log-search \(step) rows=\(log.rows.count) query=\(log.query) matches=\(log.matches) current=\(log.current.map { String($0 + 1) } ?? "-")\n".utf8))
            }
        }
        // The LoRA TRAINER driven (VALTZ_SNAPSHOT_EXPERIMENTAL=trainer,
        // _SCREEN=trainer): "add:<file|folder>;name:N;trigger:T;steps:N;
        // res:512;select:<n>;caption:<words>;preview:<n>;start;
        // until:train|done@<s>;wait:<s>;save;previewnow;stop;load:<run>;
        // nav;draw:<file.png>" -- each printing `snapshot: trainer <step>
        // items= selected= phase= done= total= loss= checkpoints=
        // previews= job= runs= blocker= shown=`.
        if let m = model, let spec = env["VALTZ_SNAPSHOT_TRAINER"] {
            let t = m.trainer
            t.reload()
            for step in spec.split(separator: ";").map(String.init) {
                let kv = step.split(separator: ":", maxSplits: 1)
                    .map(String.init)
                let arg = kv.count == 2 ? kv[1] : ""
                switch kv[0] {
                case "model": t.choose(arg)
                case "meaning": t.triggerMeaning = arg
                case "autocaption": t.autoCaption = arg != "off"
                case "captionmissing": t.captionMissing()
                case "answer": t.answerMeaning(arg)
                case "add": t.add([URL(fileURLWithPath: arg)])
                case "name": t.name = arg
                case "frames": t.frames = Int(arg) ?? t.frames
                case "windows": t.windows = Int(arg) ?? t.windows
                case "trigger": t.trigger = arg
                case "steps":
                    t.length = .steps
                    t.steps = Int(arg) ?? 30
                case "save-every": t.saveEvery = Int(arg) ?? 0
                case "res":
                    t.resolutions = Set(arg.split(separator: ",")
                        .compactMap { Int($0) })
                case "select":
                    if let n = Int(arg), t.items.indices.contains(n) {
                        t.showSample(t.items[n].id)
                    }
                case "caption":
                    if let id = t.selected { t.setCaption(id, arg) }
                case "preview":
                    if let n = Int(arg), t.previews.indices.contains(n) {
                        t.showPreview(t.previews[n])
                    }
                case "start": t.start()
                case "save": t.command("save")
                case "previewnow": t.command("preview")
                case "stop": t.stop()
                case "pause": t.pause()
                case "end": t.endRun()
                case "drag":
                    // "x,y>x2,y2": posted to the window, points from its
                    // top left -- an island's edge dragged.
                    let ends = arg.split(separator: ">").map {
                        $0.split(separator: ",").compactMap { Double($0) }
                    }
                    if ends.count == 2, ends[0].count == 2, ends[1].count == 2 {
                        await Self.postDrag(from: (ends[0][0], ends[0][1]),
                                            to: (ends[1][0], ends[1][1]))
                    }
                case "tab": t.tab = arg == "samples" ? .samples : .settings
                case "zoom":
                    t.zoom(arg == "in" ? .zoomIn : arg == "out" ? .zoomOut
                           : arg == "actual" ? .actualSize : .fit)
                case "search": t.query = arg
                case "scroll": t.scrollTo = arg
                case "stage":
                    t.stageShows = arg == "preview" ? .preview : .sample
                case "range":
                    let r = arg.split(separator: "-").compactMap { Double($0) }
                    t.lossRange = r.count == 2 ? r[0]...r[1] : nil
                case "load":
                    if let r = t.runs.first(where: { $0.name == arg }) {
                        t.load(r)
                    }
                case "nav": m.toggleNav()
                case "wait":
                    try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
                case "until":
                    let w = arg.split(separator: "@").map(String.init)
                    let limit = Date().addingTimeInterval(
                        Double(w.count > 1 ? w[1] : "120") ?? 120)
                    while Date() < limit {
                        if w[0] == "captioned" ? !t.captioning
                            : w[0] == "asked" ? t.askingMeaning
                            : w[0] == "done" ? !t.training
                            : t.phase == w[0] { break }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                case "draw":
                    try? await Task.sleep(for: .milliseconds(400))
                    Self.drawWindow(to: arg)
                default: break
                }
                try? await Task.sleep(for: .milliseconds(200))
                FileHandle.standardError.write(Data("""
                    snapshot: trainer \(step) items=\(t.items.count) \
                    selected=\(t.selectedItem?.name ?? "-") phase=\(t.phase) \
                    done=\(t.done) total=\(t.total) \
                    loss=\(t.losses.last.map { String(format: "%.4f", $0) } ?? "-") \
                    checkpoints=\(t.checkpoints.count) \
                    previews=\(t.previews.count) job=\(t.job ?? "-") \
                    runs=\(t.runs.map(\.name).joined(separator: ",")) \
                    blocker=\(t.blocker ?? "-") \
                    shown=\(t.stagePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "-") \
                    stage=\(t.stageShows == .sample ? "sample" : "preview") \
                    island=\(Int(t.islandWidth)) progress=\(Int(t.progressHeight)) \
                    asking=\(t.askingMeaning) captioning=\(t.captionQueue.count + (t.captioningNow == nil ? 0 : 1)) captioner=\(t.captioner) uncaptioned=\(t.uncaptioned.count) captions=\(t.items.prefix(3).map { $0.captionedBy.isEmpty ? "-" : $0.caption }.joined(separator: " | ")) \
                    lr=\(t.learningRate) model=\(t.modelId) rank=\(t.rank) clips=\(t.items.filter(\.isClip).count) refs=\(t.items.map(\.references.count).reduce(0, +)) \
                    query=\(t.query) found=\(t.shownItems.map(\.name).joined(separator: ",")) tab=\(t.tab == .samples ? "samples" : "settings") \
                    zoom=\(t.stageZoom.map { String(format: "%.2f", $0) } ?? "fit")@\(String(format: "%.3f", t.stageScale)) \
                    outcome=\(t.outcome ?? "-") screen=\(m.screen.rawValue) \
                    flops=\(Self.flopsSummary(m.monitor.load.flops))

                    """.utf8))
            }
        }
    }
}
