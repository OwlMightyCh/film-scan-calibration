import Foundation

/// The Review, shutter, job-end and Done parts of the Convert flow.
/// ConvertStagesMeasure owns the Measure half and reaches this class through
/// its `rest` seam; the two share the measure ask state through that
/// reference.
public final class ConvertStagesReview: ConvertStages {
    weak var measure: ConvertStagesMeasure?

    // Pending ask owned by this half.
    private var pendingAskKind: String?
    private var pendingAskID: JSONValue?

    // Shutter ask.
    private var shutter: JSONObject?
    private var shutterText = ""

    // Review ask and crop pictures.
    private var reviewAsk: JSONObject?
    private var approveAsk: JSONObject?
    private var reviewVisible = false
    private var reviewSkipped = false
    private var reviewAnswered = false
    private var reviewAck = false
    private var reviewError: JSONValue?
    private var reviewGen = 0
    private var cropQueue: [(name: String, path: String, box: [Int])] = []
    private var cropPending = 0
    private var cropImages: [String: JSONValue] = [:]
    private var cropMessages: [String: String] = [:]

    /// Test seam; nil runs the real ScanCore frame crop. Returns the result
    /// object (`{"image": <ref>}`).
    var anchorCropWork: ((String, [Int]) throws -> JSONObject)?

    public init() {}

    // MARK: - ConvertStages hooks

    public func snapshot(_ flow: ConvertFlow) -> ConvertStagesSnapshot {
        var ask: JSONValue = .null
        if let kind = pendingAskKind {
            var pending = JSONObject()
            pending["kind"] = .string(kind)
            pending["id"] = pendingAskID ?? .null
            ask = .object(pending)
        }
        return ConvertStagesSnapshot(
            measure: .null, review: reviewSnapshot(flow), ask: ask,
            done: doneSnapshot(flow))
    }

    public func onAsk(_ askID: JSONValue?, kind: String?, payload: JSONObject,
                      flow: ConvertFlow) {
        var payload = payload
        var resolvedID: JSONValue? = (askID != nil && !askID!.isNull) ? askID : nil
        var resolvedKind = kind
        if resolvedID == nil {
            if let value = payload["id"], !value.isNull { resolvedID = value }
        }
        if resolvedKind == nil {
            if let value = payload["kind"], !value.isNull {
                resolvedKind = value.stringValue ?? pythonString(value)
            }
        }
        if let id = resolvedID, !payload.contains("id") { payload["id"] = id }
        if let kindText = resolvedKind, !payload.contains("kind") {
            payload["kind"] = .string(kindText)
        }
        if resolvedKind == "rois" {
            handleRoiAsk(askID: resolvedID, payload: payload, flow: flow)
            return
        }
        if resolvedKind == "shutter" {
            let label: String
            if payload.contains("label") {
                label = ConvertPy.str(payload["label"] ?? .null)
            } else {
                label = ""
            }
            var entry = JSONObject()
            entry["id"] = resolvedID ?? (payload["id"] ?? .null)
            entry["label"] = .string(label)
            entry["error"] = payload["error"] ?? .null
            shutter = entry
            shutterText = ""
            pendingAskKind = "shutter"
            pendingAskID = resolvedID ?? payload["id"]
            flow.publish()
            return
        }
        if resolvedKind == "approve" {
            prepareReview(ask: payload, flow: flow)
            pendingAskKind = "approve"
            pendingAskID = resolvedID ?? payload["id"]
            measure?.waitingApprove = false
            flow.publish()
            return
        }
        pendingAskKind = resolvedKind ?? "None"
        pendingAskID = resolvedID ?? payload["id"]
        flow.publish()
    }

    public func jobEnded(_ outcome: String, _ payload: JSONObject?,
                         flow: ConvertFlow) {
        if outcome == "done" {
            flow.result = payload ?? JSONObject()
            flow.doneAvailable = true
            if let app = flow.app {
                if let elapsed = app.jobElapsed {
                    flow.elapsed = elapsed
                }
                if let approved = app.approvedValues, flow.approvedValues == nil {
                    flow.approvedValues = ConvertText.jsonable(.object(approved))
                }
            }
        } else if outcome == "failed" {
            flow.result = nil
            flow.doneAvailable = false
        }
        flow.jobPrepared = false
        clearPending()
        measure?.clearPendingAsk()
        shutter = nil
        shutterText = ""
        reviewVisible = false
        measure?.waitingApprove = false
        flow.publish()
    }

    public func stateChanged(_ newState: String, old: State?, event: Event?,
                             flow: ConvertFlow) {
        switch newState {
        case "CONVERT_BAKING":
            if reviewAsk == nil { reviewSkipped = true }
            reviewVisible = false
            measure?.waitingApprove = false
            clearPending()
        case "CONVERT_SETUP":
            clearPending()
            shutter = nil
            shutterText = ""
            reviewVisible = false
            measure?.waitingApprove = false
            reviewAsk = nil
            approveAsk = nil
        case "CONVERT_DONE", "CONVERT_FAILED":
            clearPending()
            shutter = nil
            shutterText = ""
            reviewVisible = false
            measure?.waitingApprove = false
        default:
            break
        }
    }

    public func phase(_ name: String, flow: ConvertFlow) {}
    public func frameStarted(_ frame: Int, flow: ConvertFlow) {}

    public func resetAll(flow: ConvertFlow) {
        clearPending()
        shutter = nil
        shutterText = ""
        reviewAsk = nil
        approveAsk = nil
        reviewVisible = false
        reviewSkipped = false
        reviewAnswered = false
        flow.approvedValues = nil
    }

    public func resetForFolder(flow: ConvertFlow) {
        reviewAsk = nil
        approveAsk = nil
        reviewVisible = false
        reviewAnswered = false
        reviewSkipped = false
        reviewAck = false
        clearPending()
        shutter = nil
        shutterText = ""
    }

    public func resetForJob(flow: ConvertFlow) {
        clearPending()
        shutter = nil
        shutterText = ""
        measure?.waitingApprove = false
        reviewVisible = false
        reviewAsk = nil
        approveAsk = nil
        reviewSkipped = false
        reviewAnswered = false
        reviewAck = false
        reviewError = nil
        cropImages.removeAll()
        cropMessages.removeAll()
        cropQueue.removeAll()
        cropPending = 0
        reviewGen += 1
    }

    public func closeExposureDialog(flow: ConvertFlow) {
        shutter = nil
        shutterText = ""
        if pendingAskKind == "shutter" { clearPending() }
    }

    public func cancelTimers() {}

    public func registerOps(on ctx: Context, flow: ConvertFlow) {
        let stages = self
        func boolOp(
            _ name: String, params: [String] = [], required: Int = 0,
            errorName: String, _ body: @escaping (OpArgs) throws -> Bool
        ) {
            ctx.register(
                "convert." + name, params: params, required: required,
                onLoop: true, bound: true, errorName: errorName
            ) { args in
                .bool(try body(args))
            }
        }
        boolOp("set_shutter_text", params: ["text"],
               errorName: "ConvertFlow.set_shutter_text") { args in
            stages.setShutterText(args.raw("text"), flow: flow)
        }
        boolOp("answer_shutter", params: ["text"],
               errorName: "ConvertFlow.answer_shutter") { args in
            stages.answerShutter(args.value("text"), flow: flow)
        }
        boolOp("cancel_shutter", errorName: "ConvertFlow.cancel_shutter") { _ in
            stages.cancelShutter(flow: flow)
        }
        boolOp("set_ack", params: ["checked"],
               errorName: "ConvertFlow.set_ack") { args in
            stages.setAck(args.has("checked") ? (args.raw("checked") ?? .null) : nil,
                          flow: flow)
        }
        boolOp("review_answer", params: ["action"],
               errorName: "ConvertFlow.review_answer") { args in
            let action: JSONValue = args.has("action")
                ? (args.raw("action") ?? .null) : .string("bake")
            return stages.reviewAnswer(action, flow: flow)
        }
        boolOp("approve", params: ["action"],
               errorName: "ConvertFlow.review_answer") { args in
            let action: JSONValue = args.has("action")
                ? (args.raw("action") ?? .null) : .string("bake")
            return stages.reviewAnswer(action, flow: flow)
        }
        boolOp("cancel_conversion",
               errorName: "ConvertFlow.cancel_conversion") { _ in
            stages.cancelConversion(flow: flow)
        }
        ctx.register(
            "convert.reset", onLoop: true, bound: true,
            errorName: "ConvertFlow.reset"
        ) { _ in
            flow.reset()
            return .null
        }
    }

    // MARK: - Shared lookups

    private func effectiveRequest(_ flow: ConvertFlow) -> JSONObject {
        if let job = flow.jobRequest, !job.isEmpty { return job }
        if let last = flow.lastRequest, !last.isEmpty { return last }
        return JSONObject()
    }

    private func clearPending() {
        pendingAskKind = nil
        pendingAskID = nil
    }

    /// The pending ask of this stage.
    func clearPendingAsk() {
        clearPending()
    }

    // MARK: - Review

    private struct AnchorSpec {
        var key: String
        var name: String
        var file: String
        var label: String
    }

    private func anchorSpecs(_ request: JSONObject) -> [AnchorSpec] {
        let flats = request["flats"]
        var noPlain = false
        if flats == nil {
            noPlain = true
        } else if let value = flats {
            switch value {
            case .null:
                noPlain = true
            case .bool(let flag):
                noPlain = !flag
            case .array(let items):
                noPlain = items.isEmpty
            case .string(let text):
                let lowered = text.lowercased()
                noPlain = lowered == "none" || lowered == "no-flats"
            default:
                noPlain = false
            }
        }
        var specs: [AnchorSpec] = []
        if !noPlain {
            specs.append(AnchorSpec(key: "plain", name: "Flat",
                                    file: "plain.exr", label: "plain"))
        }
        let dminRaw: JSONValue
        if let value = request["dmin_frame"], value.isTruthy {
            dminRaw = value
        } else {
            dminRaw = .int(1)
        }
        let dmin = ConvertText.int(dminRaw) ?? 1
        specs.append(AnchorSpec(
            key: "dmin", name: "D-min",
            file: String(format: "%04d.exr", dmin),
            label: String(format: "%04d", dmin)))
        let dmaxRaw: JSONValue
        if let value = request["dmax_frame"], value.isTruthy {
            dmaxRaw = value
        } else {
            dmaxRaw = .int(0)
        }
        let dmax = ConvertText.int(dmaxRaw) ?? 0
        if dmax != 0 {
            specs.append(AnchorSpec(
                key: "dmax", name: "D-max",
                file: String(format: "%04d.exr", dmax),
                label: String(format: "%04d", dmax)))
        }
        return specs
    }

    private func stringList(_ value: JSONValue?) -> [String] {
        guard let value = value, value.isTruthy else { return [] }
        let items: [JSONValue]
        switch value {
        case .array(let list):
            items = list
        case .object(let object):
            items = object.keys.map { .string($0) }
        case .string(let text):
            items = text.unicodeScalars.map { .string(String($0)) }
        default:
            items = []
        }
        return items.map { ConvertPy.str($0) }
    }

    private func reviewRecordFrames() -> [String] {
        let ask = reviewAsk ?? JSONObject()
        let recordFrames: JSONObject
        if let record = ask["record"], record.isTruthy,
           let object = record.objectValue,
           let frames = object["frames"], let framesObject = frames.objectValue {
            recordFrames = framesObject
        } else {
            recordFrames = JSONObject()
        }
        var order: [String] = []
        for name in ["plain", "dmin", "dmax"] where recordFrames[name] != nil {
            order.append(name)
        }
        for (name, _) in recordFrames.pairs where !order.contains(name) {
            order.append(name)
        }
        return order
    }

    private func reviewAnchorCount(_ flow: ConvertFlow) -> Int {
        let frames = reviewRecordFrames()
        if !frames.isEmpty { return frames.count }
        return anchorSpecs(effectiveRequest(flow)).count
    }

    private func reviewNFrames(_ flow: ConvertFlow) -> Int {
        let ask = reviewAsk ?? JSONObject()
        if flow.jobFrameCount != 0 { return flow.jobFrameCount }
        if let value = ask["frames"], value.isTruthy,
           let number = ConvertText.int(value) {
            return number
        }
        return 0
    }

    private func reviewExisting(_ flow: ConvertFlow) -> JSONObject {
        let request = effectiveRequest(flow)
        if let existing = request["existing"], let object = existing.objectValue {
            return object
        }
        return JSONObject()
    }

    private func isKeepBoth(_ existing: JSONObject) -> Bool {
        if case .string(let action)? = existing["action"],
           action == "keep_both" {
            return true
        }
        return false
    }

    private func reviewSuffix(_ existing: JSONObject) -> String {
        guard isKeepBoth(existing) else { return "" }
        if let value = existing["suffix"], value.isTruthy {
            return ConvertPy.str(value)
        }
        return ""
    }

    private func reviewRecordName(_ flow: ConvertFlow,
                                  existing: JSONObject) -> String {
        let request = effectiveRequest(flow)
        var rollName = ""
        if let value = request["roll"], value.isTruthy {
            rollName = ConvertPy.str(value)
        }
        if isKeepBoth(existing), let record = existing["record"], record.isTruthy {
            return ConvertPy.str(record)
        }
        return (rollName.isEmpty ? "roll" : rollName) + ".json"
    }

    private func reviewFramePaths() -> [String: String] {
        var paths: [String: String] = [:]
        for frame in measure?.roiFrames ?? [] {
            guard let nameValue = frame["name"], nameValue.isTruthy,
                  let pathValue = frame["path"], pathValue.isTruthy else {
                continue
            }
            paths[ConvertPy.str(nameValue)] = ConvertPy.str(pathValue)
        }
        return paths
    }

    private func reviewFrameDims() -> [String: (Int, Int)] {
        var dims: [String: (Int, Int)] = [:]
        for frame in measure?.roiFrames ?? [] {
            guard let nameValue = frame["name"], nameValue.isTruthy,
                  let pathValue = frame["path"], pathValue.isTruthy else {
                continue
            }
            let widthRaw: JSONValue = (frame["width"]?.isTruthy ?? false)
                ? frame["width"]! : .int(0)
            let heightRaw: JSONValue = (frame["height"]?.isTruthy ?? false)
                ? frame["height"]! : .int(0)
            if let width = ConvertText.int(widthRaw),
               let height = ConvertText.int(heightRaw) {
                dims[ConvertPy.str(nameValue)] = (width, height)
            }
        }
        return dims
    }

    private func reviewPatchMeta(_ name: String, framePaths: [String: String],
                                 flow: ConvertFlow) -> JSONObject {
        let ask = reviewAsk ?? JSONObject()
        let recordFrames: JSONObject
        if let record = ask["record"], record.isTruthy,
           let object = record.objectValue,
           let frames = object["frames"], let framesObject = frames.objectValue {
            recordFrames = framesObject
        } else {
            recordFrames = JSONObject()
        }
        let frameRec: JSONObject
        if let value = recordFrames[name], value.isTruthy,
           let object = value.objectValue {
            frameRec = object
        } else {
            frameRec = JSONObject()
        }
        func channel(_ ch: String) -> JSONObject {
            if let value = frameRec[ch], value.isTruthy,
               let object = value.objectValue {
                return object
            }
            return JSONObject()
        }
        let channels = ["R", "G", "B"].map(channel)
        let base = channels[0]
        let request = effectiveRequest(flow)
        var specsByName: [String: AnchorSpec] = [:]
        for spec in anchorSpecs(request) { specsByName[spec.key] = spec }
        var filename = ""
        if let value = base["file"], value.isTruthy {
            filename = ConvertPy.str(value)
        } else if let spec = specsByName[name], !spec.file.isEmpty {
            filename = spec.file
        }
        var roiPx: JSONValue? = nil
        if let value = base["roi_px"], value.isTruthy {
            roiPx = value
        } else {
            for item in channels {
                if let value = item["roi_px"], value.isTruthy {
                    roiPx = value
                    break
                }
            }
        }
        let title: String
        if name == "plain" {
            title = "Flat"
        } else if name == "dmin" || name == "dmax" {
            title = ConvertText.anchorDisplayName(name)
        } else {
            title = ConvertText.templateLabel(
                ConvertText.anchorDisplayName(name), filename)
        }
        var flagged: [String] = []
        for ch in ["R", "G", "B"] {
            let item = channel(ch)
            if let value = item["bimodal"], value.isTruthy {
                flagged.append(ch)
            }
        }
        let verdictText: String
        let verdictStatus: String
        if !flagged.isEmpty {
            verdictText = "Bimodal (\(flagged.joined(separator: ", ")))"
            verdictStatus = "warn"
        } else {
            verdictText = "Clean"
            verdictStatus = "pass"
        }
        var roiList: [Int]? = nil
        var rectList: [Int]? = nil
        var sizeText = ""
        if let roiValue = roiPx, roiValue.isTruthy,
           let items = roiValue.arrayValue, items.count == 4 {
            do {
                var list: [Int] = []
                for item in items {
                    guard let number = ConvertText.int(item) else {
                        throw ConvertPy.valueError("invalid literal for int()")
                    }
                    list.append(number)
                }
                let x0 = list[0]
                let y0 = list[1]
                let x1 = list[2]
                let y1 = list[3]
                let size = "\(ConvertText.commaInt(x1 - x0)) \u{00D7} \(ConvertText.commaInt(y1 - y0)) px"
                let rect = try RoiModel.cornersToRect(corners: list)
                roiList = list
                sizeText = size
                rectList = rect
            } catch {
                roiList = nil
                rectList = nil
                sizeText = ""
            }
        }
        var out = JSONObject()
        out["name"] = .string(name)
        out["title"] = .string(title)
        out["filename"] = .string(filename)
        out["roi_px"] = roiList.map { .array($0.map { .int($0) }) } ?? .null
        out["rect"] = rectList.map { .array($0.map { .int($0) }) } ?? .null
        out["size_text"] = .string(sizeText)
        out["bimodal"] = .array(flagged.map { .string($0) })
        out["verdict_text"] = .string(verdictText)
        out["verdict_status"] = .string(verdictStatus)
        if let path = framePaths[name] {
            out["path"] = .string(path)
        } else {
            out["path"] = .null
        }
        return out
    }

    private func prepareReview(ask: JSONObject, flow: ConvertFlow) {
        reviewAsk = ask
        approveAsk = ask
        reviewVisible = true
        reviewSkipped = false
        reviewAnswered = false
        reviewAck = false
        reviewError = ask["error"]
        cropImages = [:]
        cropMessages = [:]
        cropQueue = []
        cropPending = 0
        reviewGen += 1
        let gen = reviewGen
        let framePaths = reviewFramePaths()
        let order = reviewRecordFrames()
        var queue: [(name: String, path: String, box: [Int])] = []
        for name in order {
            let meta = reviewPatchMeta(name, framePaths: framePaths, flow: flow)
            guard let pathValue = meta["path"], !pathValue.isNull,
                  let path = pathValue.stringValue, !path.isEmpty,
                  let roiValue = meta["roi_px"], !roiValue.isNull,
                  let items = roiValue.arrayValue, !items.isEmpty else {
                cropMessages[name] = "No preview"
                continue
            }
            let roi = items.compactMap { ConvertText.int($0) }
            queue.append((name: name, path: path, box: roi))
        }
        cropPending = queue.count
        cropQueue = queue
        submitNextCrop(gen: gen, flow: flow)
    }

    private func submitNextCrop(gen: Int? = nil, flow: ConvertFlow) {
        let currentGen = gen ?? reviewGen
        if !flow.alive || currentGen != reviewGen || cropQueue.isEmpty { return }
        let item = cropQueue.removeFirst()
        let name = item.name
        let path = item.path
        let box = item.box
        let work = anchorCropWork
        flow.ctx.loop.submit({
            if let work = work {
                return try work(path, box)
            }
            let ref = try Self.cropImage(path: path, box: box)
            var result = JSONObject()
            result["image"] = .object(ref.jsonObject)
            return result
        }, onDone: { [weak self, weak flow] result in
            guard let self, let flow = flow else { return }
            if currentGen != self.reviewGen { return }
            var ref: JSONValue? = result["image"]
            if ref == nil || ref!.isNull { ref = nil }
            if let ref = ref {
                self.cropImages[name] = ref
                self.cropMessages.removeValue(forKey: name)
            } else {
                self.cropMessages[name] = "No preview"
            }
            self.cropPending = max(0, self.cropPending - 1)
            flow.publish()
            self.submitNextCrop(gen: currentGen, flow: flow)
        }, onError: { [weak self, weak flow] _ in
            guard let self, let flow = flow else { return }
            if currentGen != self.reviewGen { return }
            self.cropMessages[name] = "No preview"
            self.cropPending = max(0, self.cropPending - 1)
            flow.publish()
            self.submitNextCrop(gen: currentGen, flow: flow)
        })
    }

    private static func floorDiv(_ value: Int, _ divisor: Int) -> Int {
        let quotient = value / divisor
        let remainder = value % divisor
        return (remainder != 0 && ((remainder < 0) != (divisor < 0)))
            ? quotient - 1 : quotient
    }

    private static func ceilDiv(_ value: Int, _ divisor: Int) -> Int {
        -floorDiv(-value, divisor)
    }

    /// Anchor crop as a PNG image reference.
    static func cropImage(path: String, box: [Int]) throws -> ImageRef {
        let frame = try RoiFrame(path: path)
        let preview = try frame.previewRGB()
        let width = preview.width
        let height = preview.height
        let pixels = preview.pixels
        guard box.count == 4, width > 0, height > 0,
              pixels.count >= width * height * 3 else {
            throw ServiceError.value("anchor crop: frame has no pixels")
        }
        let x0 = box[0]
        let y0 = box[1]
        let x1 = box[2]
        let y1 = box[3]
        let step = max(1, preview.step)
        let sx0 = max(0, min(width - 1, floorDiv(x0, step)))
        let sy0 = max(0, min(height - 1, floorDiv(y0, step)))
        let sx1 = max(sx0 + 1, min(width, ceilDiv(x1, step)))
        let sy1 = max(sy0 + 1, min(height, ceilDiv(y1, step)))
        var cropW = sx1 - sx0
        var cropH = sy1 - sy0
        var crop = [UInt8](repeating: 0, count: max(0, cropW * cropH * 3))
        if cropW <= 0 || cropH <= 0 {
            cropW = width
            cropH = height
            crop = Array(pixels.prefix(width * height * 3))
        } else {
            for row in 0..<cropH {
                let source = ((sy0 + row) * width + sx0) * 3
                let target = row * cropW * 3
                crop.replaceSubrange(
                    target..<(target + cropW * 3),
                    with: pixels[source..<(source + cropW * 3)])
            }
        }
        if cropW < 320 && cropH < 320 {
            let factor = max(1, min(8, 320 / max(1, cropW)))
            if factor > 1 {
                let outW = cropW * factor
                let outH = cropH * factor
                var scaled = [UInt8](repeating: 0, count: outW * outH * 3)
                var rowPixels = [UInt8](repeating: 0, count: outW * 3)
                for row in 0..<cropH {
                    for col in 0..<cropW {
                        let source = (row * cropW + col) * 3
                        let red = crop[source]
                        let green = crop[source + 1]
                        let blue = crop[source + 2]
                        for k in 0..<factor {
                            let index = (col * factor + k) * 3
                            rowPixels[index] = red
                            rowPixels[index + 1] = green
                            rowPixels[index + 2] = blue
                        }
                    }
                    for k in 0..<factor {
                        let target = (row * factor + k) * outW * 3
                        scaled.replaceSubrange(
                            target..<(target + outW * 3), with: rowPixels)
                    }
                }
                crop = scaled
                cropW = outW
                cropH = outH
            }
        }
        return try Images.imageRef(
            rgb: crop, width: cropW, height: cropH, nameHint: "anchor_crop")
    }

    @discardableResult
    func setAck(_ raw: JSONValue?, flow: ConvertFlow) -> Bool {
        var checked = raw ?? .null
        if let object = checked.objectValue {
            checked = object["checked"] ?? .bool(false)
        }
        guard let ask = reviewAsk else { return false }
        let warnings = stringList(ask["warnings"])
        if (ask["blocked"]?.isTruthy ?? false) || warnings.isEmpty {
            return false
        }
        reviewAck = checked.isTruthy
        flow.publish()
        return true
    }

    private func currentApproveAsk() -> JSONObject {
        if let ask = approveAsk, !ask.isEmpty { return ask }
        if let ask = reviewAsk, !ask.isEmpty { return ask }
        return JSONObject()
    }

    private func deriveRoiAnswerFromRecord() {
        if let answer = measure?.roiAnswer, !answer.isEmpty { return }
        let ask = currentApproveAsk()
        let frames: JSONObject
        if let record = ask["record"], record.isTruthy,
           let object = record.objectValue,
           let framesValue = object["frames"], let framesObject = framesValue.objectValue {
            frames = framesObject
        } else {
            frames = JSONObject()
        }
        var boxes = JSONObject()
        for (name, frameValue) in frames.pairs {
            guard let frame = frameValue.objectValue else { continue }
            let channel: JSONObject
            if let r = frame["R"], r.isTruthy, let object = r.objectValue {
                channel = object
            } else {
                channel = JSONObject()
            }
            guard let roiPx = channel["roi_px"], roiPx.isTruthy else { continue }
            if let rect = try? RoiModel.cornersToRect(corners: roiPx) {
                boxes[name] = .array(rect.map { .int($0) })
            }
        }
        if !boxes.isEmpty {
            measure?.roiAnswer = boxes
        }
    }

    @discardableResult
    func reviewAnswer(_ raw: JSONValue?, flow: ConvertFlow) -> Bool {
        var actionValue = raw ?? .null
        if let object = actionValue.objectValue {
            actionValue = object["action"] ?? .string("bake")
        }
        guard flow.alive, let ask = reviewAsk, reviewVisible else { return false }
        if reviewAnswered { return false }
        let action: String = actionValue.isTruthy ? ConvertPy.str(actionValue) : ""
        if action != "bake" && action != "back" && action != "cancel" {
            return false
        }
        let warnings = stringList(ask["warnings"])
        let blocked = ask["blocked"]
        if action == "bake" {
            if blocked?.isTruthy ?? false { return false }
            if !warnings.isEmpty && !reviewAck { return false }
            var approved = JSONObject()
            approved["dmin"] = .object(ask["dmin"]?.objectValue ?? JSONObject())
            if let gain = ask["gain"]?.objectValue {
                approved["gain"] = .object(gain)
            } else {
                approved["gain"] = .null
            }
            approved["dmax_above_base"] = ask["dmax_above_base"] ?? .null
            approved["warnings"] = .array(warnings.map { .string($0) })
            flow.approvedValues = ConvertText.jsonable(.object(approved))
        }
        reviewAnswered = true
        clearPending()
        reviewVisible = false
        if action == "back" {
            deriveRoiAnswerFromRecord()
            approveAsk = nil
            reviewAsk = nil
            measure?.roiBack = true
            measure?.waitingApprove = false
            approveCall("back", flow: flow)
            measure?.enterRoiBack(payload: nil, errorAsk: false, flow: flow)
            measure?.roiBack = true
            flow.publish()
            return true
        }
        if action == "cancel" {
            approveAsk = nil
            reviewAsk = nil
            measure?.waitingApprove = false
            approveCall("cancel", flow: flow)
            flow.publish()
            return true
        }
        measure?.waitingApprove = false
        approveCall("bake", flow: flow)
        flow.publish()
        return true
    }

    private func approveCall(_ action: String, flow: ConvertFlow) {
        if let app = flow.app {
            app.approveAnswer(action)
            return
        }
        let ask = currentApproveAsk()
        if let askID = ask["id"], !askID.isNull {
            _ = flow.answer(askID, .string(action))
        }
        if action == "bake" {
            _ = flow.requestState("CONVERT_BAKING")
        } else if action == "back" {
            _ = flow.requestState("CONVERT_ROI")
        } else if action == "cancel" {
            _ = flow.requestState("CONVERT_SETUP")
            flow.app?.cancelJob()
        }
    }

    /// The `rois` ask while waiting for approve.
    private func handleRoiAsk(askID: JSONValue?, payload: JSONObject,
                              flow: ConvertFlow) {
        if let framesValue = payload["frames"], framesValue.isTruthy {
            let items = ConvertStagesMeasure.pythonList(framesValue)
            let objects = items.compactMap { $0.objectValue }
            if !objects.isEmpty { measure?.roiFrames = objects }
        }
        guard measure?.waitingApprove == true else {
            clearPending()
            flow.publish()
            return
        }
        if payload["error"]?.isTruthy ?? false {
            approveAsk = nil
            reviewAsk = nil
            reviewVisible = false
            reviewAnswered = false
            reviewSkipped = false
            reviewAck = false
            measure?.waitingApprove = false
            measure?.enterRoiBack(payload: payload, errorAsk: true, flow: flow)
            pendingAskKind = "rois"
            if payload.contains("id") {
                pendingAskID = payload["id"] ?? .null
            } else {
                pendingAskID = askID ?? .null
            }
        } else {
            if let answer = measure?.roiAnswer, !answer.isEmpty {
                var corners = JSONObject()
                for (name, boxValue) in answer.pairs {
                    guard let box = boxValue.arrayValue else { continue }
                    let ints = box.compactMap { ConvertText.int($0) }
                    if let cornerList = try? RoiModel.rectToCorners(
                        box: .array(ints.map { .int($0) })) {
                        corners[name] = .array(cornerList.map { .int($0) })
                    }
                }
                let answerID: JSONValue
                if payload.contains("id") {
                    answerID = payload["id"] ?? .null
                } else {
                    answerID = askID ?? .null
                }
                _ = flow.answer(answerID, .object(corners))
            }
            clearPending()
        }
        flow.publish()
    }

    // MARK: - Shutter

    private func shutterParts() -> (label: String, filename: String,
                                    channel: String?) {
        let label: String
        if let raw = shutter?["label"], !raw.isNull {
            if raw.isTruthy { label = ConvertPy.str(raw) } else { label = "" }
        } else {
            label = ""
        }
        var filename: String
        if let match = Self.firstMatch("frame\\s+([^\\s,]+)", label) {
            filename = match
        } else if let match = Self.firstMatch(
            "([A-Za-z0-9_.\\-]+\\.[A-Za-z0-9]+)", label) {
            filename = match
        } else {
            filename = PyText.strip(label)
        }
        var channel: String? = nil
        if let match = Self.firstMatch("channel\\s+([RGBrgb])", label) {
            channel = match.uppercased()
        }
        return (label, filename, channel)
    }

    private static func firstMatch(_ pattern: String, _ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else {
            return nil
        }
        let groupRange = match.range(at: 1)
        guard groupRange.location != NSNotFound,
              let swiftRange = Range(groupRange, in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    private func shutterSeconds(_ text: String) -> Double? {
        try? ShutterInput.parseShutter(text)
    }

    private func shutterSnapshot() -> JSONValue {
        guard let shutter = shutter else { return .null }
        let (label, filename, channel) = shutterParts()
        let text = shutterText
        let stripped = PyText.strip(text)
        let backendError = shutter["error"]
        let hasBackendError = backendError?.isTruthy ?? false
        var readout = ""
        var readoutStatus = "pass"
        var inlineError: JSONValue = .null
        var fieldError = false
        var continueEnabled = false
        var footerNote: JSONValue = .string(ConvertConstants.missingShutterNote)
        if stripped.isEmpty {
            if hasBackendError, let error = backendError {
                inlineError = .string(ConvertPy.str(error))
                fieldError = true
            }
        } else if let seconds = shutterSeconds(stripped) {
            readout = "= " + ConvertText.formatShutter(double: seconds)
            readoutStatus = "pass"
            inlineError = .null
            fieldError = false
            continueEnabled = true
            footerNote = .null
        } else {
            readout = "Invalid"
            readoutStatus = "error"
            inlineError = .string(ConvertConstants.missingShutterError)
            fieldError = true
        }
        var out = JSONObject()
        out["active"] = .bool(true)
        out["ask_id"] = shutter["id"] ?? .null
        out["label"] = .string(label)
        out["filename"] = .string(filename)
        if let channel = channel {
            out["channel"] = .string(channel)
        } else {
            out["channel"] = .null
        }
        out["title"] = .string("Missing exposure for \(filename)")
        out["intro"] = .string(
            "\(filename) has no readable exposure. Enter its shutter speed "
                + "for each missing channel. Accepts values such as 125, "
                + "1/30 or 2s.")
        out["row_label"] = .string(
            channel.map { "\($0) channel" } ?? "Shutter speed")
        out["accessible_name"] = .string(
            channel.map { "\($0) channel shutter speed" } ?? "Shutter speed")
        out["text"] = .string(text)
        out["readout"] = .string(readout)
        out["readout_status"] = .string(readoutStatus)
        out["inline_error"] = inlineError
        out["field_error"] = .bool(fieldError)
        out["continue_enabled"] = .bool(continueEnabled)
        out["footer_note"] = footerNote
        out["cancel_label"] = .string("Cancel conversion")
        out["continue_label"] = .string("Continue")
        if hasBackendError, let error = backendError {
            out["backend_error"] = .string(ConvertPy.str(error))
        } else {
            out["backend_error"] = .null
        }
        return ConvertText.jsonable(.object(out))
    }

    func shutterSnapshotValue() -> JSONValue {
        shutterSnapshot()
    }

    @discardableResult
    func setShutterText(_ text: JSONValue?, flow: ConvertFlow) -> Bool {
        guard shutter != nil else { return false }
        if let text = text, !text.isNull {
            shutterText = ConvertPy.str(text)
        } else {
            shutterText = ""
        }
        flow.publish()
        return true
    }

    @discardableResult
    func answerShutter(_ text: JSONValue?, flow: ConvertFlow) -> Bool {
        guard let shutter = shutter else { return false }
        if let text = text {
            shutterText = ConvertPy.str(text)
        }
        let stripped = PyText.strip(shutterText)
        guard shutterSeconds(stripped) != nil else {
            flow.publish()
            return false
        }
        var askID = shutter["id"]
        if askID == nil || askID!.isNull {
            askID = pendingAskID
        }
        _ = flow.answer(askID ?? .null, .string(stripped))
        self.shutter = nil
        shutterText = ""
        clearPending()
        _ = flow.requestState("CONVERT_MERGING_ANCHORS")
        flow.publish()
        return true
    }

    @discardableResult
    func cancelShutter(flow: ConvertFlow) -> Bool {
        guard shutter != nil else { return false }
        shutter = nil
        shutterText = ""
        if pendingAskKind == "shutter" { clearPending() }
        if let app = flow.app {
            app.requestCancel()
        } else {
            _ = flow.requestState("CONVERT_SETUP")
            flow.cancelBanner = "Conversion cancelled \u{00B7} Output unchanged"
        }
        flow.publish()
        return true
    }

    @discardableResult
    func cancelConversion(flow: ConvertFlow) -> Bool {
        if let app = flow.app {
            app.requestCancel()
            return true
        }
        clearPending()
        measure?.clearPendingAsk()
        shutter = nil
        shutterText = ""
        reviewVisible = false
        measure?.waitingApprove = false
        _ = flow.requestState("CONVERT_SETUP")
        flow.cancelBanner = "Conversion cancelled \u{00B7} Output unchanged"
        flow.publish()
        return true
    }

    @discardableResult
    // MARK: - Done

    private func orientationJSON(_ orientation: Orientation,
                                 includeDefault: Bool) -> JSONObject {
        var out = JSONObject()
        out["mirror"] = .bool(orientation.mirror)
        out["turns"] = .int(orientation.turns)
        out["label"] = .string(orientation.label)
        out["is_default"] = .bool(orientation.isDefault)
        out["portrait"] = .bool(orientation.portrait)
        if includeDefault {
            out["default"] = .bool(orientation.isDefault)
        }
        return out
    }

    private func reviewSnapshot(_ flow: ConvertFlow) -> JSONValue {
        guard let ask = reviewAsk else {
            var out = JSONObject()
            out["active"] = .bool(false)
            out["ask_id"] = .null
            out["skipped"] = .bool(reviewSkipped)
            out["frame_count"] = .int(flow.jobFrameCount)
            out["anchor_count"] = .int(0)
            out["blocked"] = .null
            out["blocked_banner"] = .null
            out["error"] = .null
            out["error_banner"] = .null
            out["portrait"] = .bool(false)
            out["patches"] = .array([])
            var values = JSONObject()
            values["dmin"] = .object(JSONObject())
            values["gain"] = .null
            values["dmax_above_base"] = .null
            out["values"] = .object(values)
            var table = JSONObject()
            table["columns"] = .array([.string("D-min"), .string("Gain")])
            table["rows"] = .array([])
            out["channel_table"] = .object(table)
            out["warnings"] = .array([])
            var ack = JSONObject()
            ack["shown"] = .bool(false)
            ack["label"] = .string("")
            ack["checked"] = .bool(false)
            ack["enabled"] = .bool(false)
            out["ack"] = .object(ack)
            out["output"] = .null
            out["footer"] = .null
            out["top_bar"] = .null
            out["answered"] = .bool(false)
            out["settled"] = .bool(true)
            out["image_pending"] = .int(0)
            return ConvertText.jsonable(.object(out))
        }
        let request = effectiveRequest(flow)
        let framePaths = reviewFramePaths()
        let dims = reviewFrameDims()
        let portrait = dims.values.contains { size in
            size.1 > size.0 && size.0 > 0
        }
        let order = reviewRecordFrames()
        var patches: [JSONValue] = []
        for name in order {
            let meta = reviewPatchMeta(name, framePaths: framePaths, flow: flow)
            let image = cropImages[name]
            let message = cropMessages[name]
            let state: String
            let msg: String
            if let image = image, !image.isNull {
                state = "image"
                msg = ""
            } else if let message = message, !message.isEmpty {
                state = message == "No preview" ? "no_preview" : "message"
                msg = message
            } else {
                state = "decoding"
                msg = "Decoding\u{2026}"
            }
            var patch = JSONObject()
            patch["name"] = .string(name)
            patch["title"] = meta["title"] ?? .string("")
            patch["filename"] = meta["filename"] ?? .string("")
            patch["roi_px"] = meta["roi_px"] ?? .null
            patch["rect"] = meta["rect"] ?? .null
            patch["size_text"] = meta["size_text"] ?? .string("")
            patch["bimodal"] = meta["bimodal"] ?? .array([])
            patch["verdict_text"] = meta["verdict_text"] ?? .string("")
            patch["verdict_status"] = meta["verdict_status"] ?? .string("")
            patch["image"] = image ?? .null
            patch["message"] = .string(msg)
            patch["state"] = .string(state)
            patch["tile_height"] = .int(portrait ? 270 : 150)
            patches.append(.object(patch))
        }
        let dmin = ask["dmin"]?.objectValue ?? JSONObject()
        let gain: JSONObject? = ask["gain"]?.objectValue
        let dmax: JSONValue? = ask["dmax_above_base"]
        let hasDmax = dmax != nil && !dmax!.isNull
        let warnings = stringList(ask["warnings"])
        let blocked = ask["blocked"]
        let error = ask["error"]
        let hasBlocked = blocked?.isTruthy ?? false
        let hasWarnings = !warnings.isEmpty && !hasBlocked
        var columns: [JSONValue] = [.string("D-min"), .string("Gain")]
        if hasDmax { columns.append(.string("D-max")) }
        var rows: [JSONValue] = []
        for ch in ["R", "G", "B"] {
            let dminValue = dmin[ch]
            let gainValue = gain?[ch]
            var row: [JSONValue] = [
                .string(ch),
                (dminValue != nil && !dminValue!.isNull)
                    ? .string(ConvertText.fmtFloat(dminValue, digits: 4))
                    : .string("-"),
                (gainValue != nil && !gainValue!.isNull)
                    ? .string(ConvertText.fmtFloat(gainValue, digits: 4, prefix: "\u{00D7}"))
                    : .string("-"),
            ]
            if hasDmax {
                let dmaxText: String
                if let dmaxObject = dmax?.objectValue {
                    let value = dmaxObject[ch]
                    if value != nil && !value!.isNull {
                        dmaxText = ConvertText.fmtFloat(value, digits: 2)
                    } else {
                        dmaxText = ConvertConstants.notMeasured
                    }
                } else {
                    dmaxText = ConvertText.fmtFloat(dmax, digits: 2)
                }
                row.append(.string(dmaxText))
            }
            rows.append(.array(row))
        }
        let existing = reviewExisting(flow)
        let suffix = reviewSuffix(existing)
        let recordName = reviewRecordName(flow, existing: existing)
        let nFrames = reviewNFrames(flow)
        var outDir = ""
        if let value = request["out_dir"], value.isTruthy {
            outDir = ConvertPy.str(value)
        }
        let firstName = nFrames != 0 ? "0001\(suffix).exr" : "-"
        let lastName = nFrames != 0
            ? String(format: "%04d", nFrames) + "\(suffix).exr" : "-"
        let orientation = ConvertText.orientationFromRequest(request) ?? Orientation()
        let anchorCount = reviewAnchorCount(flow)
        let backLabel = anchorCount > 1
            ? "Back to rectangles" : "Back to rectangle"
        let primaryLabel = "Convert " + ConvertText.plural(nFrames, "frame")
        let warningsPhrase = warnings.count == 1
            ? "1 warning" : ConvertText.plural(warnings.count, "warning")
        let ackLabel = "Convert in spite of the \(warningsPhrase)"
        var primaryEnabled: Bool
        var blockerReason: JSONValue = .null
        var blockerStatus: JSONValue = .null
        if hasBlocked {
            primaryEnabled = false
            blockerReason = .string(ConvertConstants.blockedBlocker)
            blockerStatus = .string("error")
        } else if hasWarnings {
            primaryEnabled = reviewAck && !reviewAnswered
        } else {
            primaryEnabled = !reviewAnswered
        }
        if !hasBlocked && reviewAnswered {
            primaryEnabled = false
        }
        var secondary: [JSONValue] = []
        var backEntry = JSONObject()
        backEntry["label"] = .string(backLabel)
        backEntry["variant"] = .string("default")
        secondary.append(.object(backEntry))
        var cancelEntry = JSONObject()
        cancelEntry["label"] = .string("Cancel")
        cancelEntry["variant"] = .string("default")
        secondary.append(.object(cancelEntry))
        var parts: [String] = [ConvertText.plural(nFrames, "frame")]
        if let familyValue = request["film_family"] {
            if !familyValue.isNull {
                let familyText = ConvertPy.str(familyValue)
                switch familyText.lowercased() {
                case "negative": parts.append("Negative")
                case "reversal": parts.append("Reversal")
                default: parts.append(familyText)
                }
            }
        }
        if !orientation.isDefault {
            parts.append(orientation.label)
        }
        var rollName = ""
        if let value = request["roll"], value.isTruthy {
            rollName = ConvertPy.str(value)
        }
        var output = JSONObject()
        output["folder"] = .string(outDir.isEmpty ? "-" : ConvertText.displayPath(outDir))
        output["out_dir"] = .string(outDir)
        output["first_name"] = .string(firstName)
        output["last_name"] = .string(lastName)
        output["frames_text"] = .string("\(firstName) to \(lastName)")
        output["record"] = .string(recordName)
        output["json_name"] = .string(recordName)
        output["suffix"] = .string(suffix)
        output["existing"] = ConvertText.jsonable(.object(existing))
        output["orientation"] = .object(
            orientationJSON(orientation, includeDefault: false))
        output["show_orientation"] = .bool(!orientation.isDefault)
        var footer = JSONObject()
        footer["primary_label"] = .string(primaryLabel)
        footer["primary_enabled"] = .bool(primaryEnabled)
        footer["blocker_reason"] = blockerReason
        footer["blocker_status"] = blockerStatus
        footer["secondary"] = .array(secondary)
        footer["back_label"] = .string(backLabel)
        footer["cancel_label"] = .string("Cancel")
        var topBar = JSONObject()
        topBar["title"] = .string(rollName)
        topBar["subtitle"] = .string(parts.joined(separator: " \u{00B7} "))
        var layout = JSONObject()
        layout["column_max_width"] = .int(820)
        layout["heading"] = .string("Anchor measurement")
        var values = JSONObject()
        values["dmin"] = ConvertText.jsonable(.object(dmin))
        values["gain"] = gain.map { ConvertText.jsonable(.object($0)) } ?? .null
        values["dmax_above_base"] = dmax.map { ConvertText.jsonable($0) } ?? .null
        var ack = JSONObject()
        ack["shown"] = .bool(hasWarnings)
        ack["label"] = .string(hasWarnings ? ackLabel : "")
        ack["checked"] = .bool(reviewAck)
        ack["enabled"] = .bool(hasWarnings)
        var channelTable = JSONObject()
        channelTable["columns"] = .array(columns)
        channelTable["rows"] = .array(rows)
        var out = JSONObject()
        out["active"] = .bool(reviewVisible && !reviewAnswered)
        out["ask_id"] = ask["id"] ?? .null
        out["skipped"] = .bool(reviewSkipped)
        out["frame_count"] = .int(nFrames)
        out["anchor_count"] = .int(anchorCount)
        if hasBlocked, let blocked = blocked {
            out["blocked"] = .string(ConvertPy.str(blocked))
            var banner = JSONObject()
            banner["status"] = .string("error")
            banner["title"] = .string("The anchor cannot be used")
            banner["detail"] = .string(ConvertPy.str(blocked))
            out["blocked_banner"] = .object(banner)
        } else {
            out["blocked"] = .null
            out["blocked_banner"] = .null
        }
        if let error = error, error.isTruthy {
            out["error"] = .string(ConvertPy.str(error))
            var banner = JSONObject()
            banner["status"] = .string("error")
            banner["title"] = .string(ConvertPy.str(error))
            banner["detail"] = .string("")
            out["error_banner"] = .object(banner)
        } else {
            out["error"] = .null
            out["error_banner"] = .null
        }
        out["portrait"] = .bool(portrait)
        out["patches"] = .array(patches)
        out["record_frames"] = .array(order.map { .string($0) })
        out["values"] = .object(values)
        out["channel_table"] = .object(channelTable)
        out["warnings"] = .array(warnings.map { .string($0) })
        out["ack"] = .object(ack)
        out["output"] = .object(output)
        out["footer"] = .object(footer)
        out["top_bar"] = .object(topBar)
        out["layout"] = .object(layout)
        out["answered"] = .bool(reviewAnswered)
        out["settled"] = .bool(cropPending == 0)
        out["image_pending"] = .int(cropPending)
        out["record_name"] = .string(recordName)
        return ConvertText.jsonable(.object(out))
    }

    private func filmFamilyDone(request: JSONObject, result: JSONObject,
                                outDir: String, anchorJSON: String?) -> String {
        var family = ""
        if let value = request["film_family"], value.isTruthy {
            family = ConvertPy.str(value).lowercased()
        }
        if family == "negative" || family == "reversal" {
            return family
        }
        let anchor: JSONValue?
        if let anchorJSON = anchorJSON, !anchorJSON.isEmpty {
            anchor = .string(anchorJSON)
        } else {
            anchor = request["anchor_json"]
        }
        let rollDir: String
        if let anchor = anchor, anchor.isTruthy {
            rollDir = PyPath.parent(ConvertPy.str(anchor))
        } else {
            rollDir = outDir
        }
        if Library.rollJSONPath(rollDir) != nil {
            let value = Library.rollFilmFamily(rollDir)
            if value == "negative" || value == "reversal" {
                return value
            }
        }
        return family == "reversal" ? "reversal" : "negative"
    }

    private func doneSnapshot(_ flow: ConvertFlow) -> JSONValue {
        let app = flow.app
        var result = flow.result ?? JSONObject()
        if result.isEmpty, let appResult = app?.result {
            result = appResult
        }
        var request = JSONObject()
        if let job = flow.jobRequest, !job.isEmpty {
            request = job
        } else if let last = flow.lastRequest, !last.isEmpty {
            request = last
        } else if let appJob = app?.jobRequest, !appJob.isEmpty {
            request = appJob
        } else if let appConvert = app?.convertRequest, !appConvert.isEmpty {
            request = appConvert
        }
        var outDirText = "."
        let outValue: JSONValue?
        if let resultOut = result["out_dir"], resultOut.isTruthy {
            outValue = resultOut
        } else if let requestOut = request["out_dir"], requestOut.isTruthy {
            outValue = requestOut
        } else {
            outValue = nil
        }
        if let outValue = outValue {
            outDirText = PyPath.posixPathString(
                PyPath.expandUser(ConvertPy.str(outValue)))
        }
        let outDir = outDirText
        let outDirName = ConvertText.pathName(outDir)
        var rollName: String
        if let rollValue = request["roll"], rollValue.isTruthy {
            rollName = ConvertPy.str(rollValue)
        } else {
            rollName = outDirName
        }
        var fileList: [String] = []
        if let files = result["files"], case .array(let items) = files,
           !items.isEmpty {
            fileList = items.map { ConvertPy.str($0) }
        } else {
            var countSource: JSONValue? = nil
            if let frames = result["frames"], frames.isTruthy {
                countSource = frames
            } else if flow.jobFrameCount != 0 {
                countSource = .int(flow.jobFrameCount)
            } else if let frames = request["_frames"], frames.isTruthy {
                countSource = frames
            }
            var count = 0
            if let source = countSource, let number = ConvertText.int(source) {
                count = number
            }
            if count > 0 {
                fileList = (1...count).map { String(format: "%04d.exr", $0) }
            }
        }
        let frameCount = fileList.count
        let anchorJSONValue = result["anchor_json"]
        let hasAnchor = anchorJSONValue?.isTruthy ?? false
        let jsonName: String
        let anchorPath: String
        if hasAnchor, let anchorValue = anchorJSONValue {
            let text = ConvertPy.str(anchorValue)
            jsonName = ConvertText.pathName(text)
            anchorPath = text
        } else {
            jsonName = "\(rollName).json"
            anchorPath = PyPath.join(outDir, jsonName)
        }
        let orientation = ConvertText.orientationFromRequest(request) ?? Orientation()
        let anchorArg: String? = hasAnchor && anchorJSONValue != nil
            ? ConvertPy.str(anchorJSONValue!) : nil
        let family = filmFamilyDone(
            request: request, result: result, outDir: outDir,
            anchorJSON: anchorArg)
        let isReversal = family == "reversal"
        var dminFrame = 1
        if let value = request["dmin_frame"], value.isTruthy {
            dminFrame = ConvertText.int(value) ?? 1
        }
        let dmin: JSONObject
        if let value = result["dmin_exr_scale"], value.isTruthy,
           let object = value.objectValue {
            dmin = object
        } else {
            dmin = JSONObject()
        }
        let gain: JSONObject
        if let value = result["gain"], value.isTruthy,
           let object = value.objectValue {
            gain = object
        } else {
            gain = JSONObject()
        }
        var rows: [JSONValue] = []
        for ch in ["R", "G", "B"] {
            let dminText = dmin[ch] != nil
                ? ConvertText.fmtFloat(dmin[ch], digits: 4) : "-"
            let gainText = gain[ch] != nil
                ? ConvertText.fmtFloat(gain[ch], digits: 4, prefix: "\u{00D7}") : "-"
            rows.append(.array([.string(ch), .string(dminText), .string(gainText)]))
        }
        var approved: JSONObject? = flow.approvedValues?.objectValue
        if approved == nil, let appValues = app?.approvedValues {
            approved = ConvertText.jsonable(.object(appValues)).objectValue
        }
        var dmaxText: JSONValue = .null
        if let approved = approved,
           let dmaxValue = approved["dmax_above_base"],
           let dmax = dmaxValue.objectValue {
            let parts = ["R", "G", "B"].map { ch in
                ConvertText.fmtFloat(dmax[ch], digits: 2)
            }
            dmaxText = .string(parts.joined(separator: " / ") + " D")
        }
        var elapsed: Double? = flow.elapsed
        if elapsed == nil, let appElapsed = app?.jobElapsed {
            elapsed = appElapsed
        }
        let elapsedText = elapsed != nil
            ? formatElapsed(elapsed) : "-"
        var parts: [String] = [
            ConvertText.plural(frameCount, "frame"),
            isReversal ? "Reversal" : "Negative",
        ]
        if !orientation.isDefault {
            parts.append(orientation.label)
        }
        let headerTitle = frameCount == 1
            ? "1 frame written" : "\(frameCount) frames written"
        var summary = JSONObject()
        summary["folder"] = .string(ConvertText.displayPath(outDir))
        summary["first"] = .string(fileList.first ?? "-")
        summary["last"] = .string(fileList.last ?? "-")
        summary["record"] = .string(jsonName)
        summary["time"] = .string(elapsedText)
        if !orientation.isDefault {
            summary["orientation"] = .string(orientation.label)
        }
        var table = JSONObject()
        table["columns"] = .array([.string("D-min"), .string("Gain")])
        table["rows"] = .array(rows)
        var footer = JSONObject()
        footer["primary_label"] = .string("Convert another")
        footer["primary_enabled"] = .bool(true)
        footer["secondary"] = isReversal ? .null : .string("Calibrate this roll")
        footer["secondary_enabled"] = .bool(!isReversal)
        footer["can_calibrate"] = .bool(!isReversal)
        footer["calibrate_label"] = isReversal
            ? .null : .string("Calibrate this roll")
        var topBar = JSONObject()
        topBar["title"] = .string(rollName)
        topBar["subtitle"] = .string(parts.joined(separator: " \u{00B7} "))
        var out = JSONObject()
        out["available"] = .bool(flow.doneAvailable || !result.isEmpty)
        out["title"] = .string(rollName)
        out["roll_name"] = .string(rollName)
        out["out_dir"] = .string(outDir)
        out["out_dir_display"] = .string(ConvertText.displayPath(outDir))
        out["files"] = .array(fileList.map { .string($0) })
        out["frame_count"] = .int(frameCount)
        out["json_name"] = .string(jsonName)
        out["anchor_path"] = .string(anchorPath)
        if let elapsed = elapsed {
            out["elapsed"] = .double(elapsed)
        } else {
            out["elapsed"] = .null
        }
        out["elapsed_text"] = .string(elapsedText)
        out["film_family"] = .string(family)
        out["is_reversal"] = .bool(isReversal)
        out["orientation"] = .object(
            orientationJSON(orientation, includeDefault: true))
        out["dmin_frame"] = .int(dminFrame)
        out["header_title"] = .string(headerTitle)
        out["anchor_rows"] = .array(rows)
        out["anchor_table"] = .object(table)
        out["dmin_exr_scale"] = ConvertText.jsonable(.object(dmin))
        out["gain"] = ConvertText.jsonable(.object(gain))
        if let approved = approved {
            out["dmax_above_base"] = ConvertText.jsonable(
                approved["dmax_above_base"] ?? .null)
        } else {
            out["dmax_above_base"] = .null
        }
        out["dmax_text"] = dmaxText
        out["approved_values"] = ConvertText.jsonable(
            .object(approved ?? JSONObject()))
        out["summary"] = .object(summary)
        out["footer"] = .object(footer)
        out["top_bar"] = .object(topBar)
        out["result"] = ConvertText.jsonable(.object(result))
        return ConvertText.jsonable(.object(out))
    }
}
