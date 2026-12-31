import Foundation

/// One decode request the picture queue hands to the background pool.
public struct ConvertPictureJob: Equatable, Sendable {
    public let files: [String]
    public let mode: String
    public let quality: String
    /// nil mirrors Python's `None` (the selected frame's full-resolution decode).
    public let maxSide: Int?

    public init(files: [String], mode: String, quality: String, maxSide: Int?) {
        self.files = files
        self.mode = mode
        self.quality = quality
        self.maxSide = maxSide
    }
}

/// The picture cache and decode queue of the Convert flow.
///
/// All methods run on the loop thread. Decodes run on the loop's background
/// pool, at most `ConvertConstants.pictureThreads` in flight; results post
/// back to the loop, store pixels, publish `convert` and pump again.
public final class ConvertPictureQueue: ConvertPictures {
    public typealias Decoder = (ConvertPictureJob) throws -> Picture
    public typealias Submit = (
        _ work: @escaping () throws -> Picture,
        _ onDone: @escaping (Picture) -> Void,
        _ onError: @escaping (String) -> Void
    ) -> Void

    private struct PictureKey: Hashable {
        let files: [String]
    }

    private enum JobState {
        case inflight
        case done
        case failed
    }

    private struct RefKey: Hashable {
        let source: String
        let key: PictureKey
        let mirror: Bool
        let turns: Int
    }

    /// A dictionary with Python's insertion order: updating a key keeps its
    /// place, removing and re-adding moves it to the end.
    private struct OrderedMap<Value> {
        private(set) var order: [PictureKey] = []
        private var storage: [PictureKey: Value] = [:]

        var keys: [PictureKey] { order }
        var values: [Value] { order.map { storage[$0]! } }
        var isEmpty: Bool { order.isEmpty }

        subscript(key: PictureKey) -> Value? {
            get { storage[key] }
            set {
                if let value = newValue {
                    if storage[key] == nil { order.append(key) }
                    storage[key] = value
                } else if storage.removeValue(forKey: key) != nil {
                    order.removeAll { $0 == key }
                }
            }
        }

        mutating func removeAll() {
            order.removeAll()
            storage.removeAll()
        }
    }

    private let decoder: Decoder
    private let submitWork: Submit
    private let publishWork: () -> Void
    private let imageFolder: ImageFolder

    /// The flow that owns this queue, for its live view state and `tileSide`
    /// update when a true decode is submitted.
    weak var flow: ConvertFlow?

    private var context: ConvertPictureContext?
    private var tileSide = ConvertConstants.tileMaxSide

    private var picGen = 0
    private var picInflight = 0
    private var quickInflightCount = 0
    private var fullInflightKey: PictureKey?
    private var fullSelGen = 0

    private var tilePic = OrderedMap<Picture>()
    private var tileKind: [PictureKey: String] = [:]
    private var canvasPic = OrderedMap<Picture>()
    private var canvasKind: [PictureKey: String] = [:]
    private var canvasTrue = Set<PictureKey>()
    private var canvasTrueState: [PictureKey: JobState] = [:]
    private var fullPic = OrderedMap<Picture>()
    private var fullSizes = OrderedMap<ConvertFrameSize>()
    private var fullFailed = Set<PictureKey>()
    private var tileLoadedStep: [PictureKey: Int] = [:]
    private var trueRequestedSide: [PictureKey: Int] = [:]
    private var quickState: [PictureKey: JobState] = [:]
    private var trueState: [PictureKey: JobState] = [:]
    private var refCache: [RefKey: ImageRef] = [:]

    public convenience init(loop: Loop, imageFolder: ImageFolder = .shared) {
        self.init(
            decoder: { job in
                try Pictures.decode(
                    files: job.files, mode: job.mode, quality: job.quality,
                    maxSide: job.maxSide)
            },
            submit: { work, onDone, onError in
                loop.submit(work, onDone: onDone, onError: onError)
            },
            publish: {
                loop.publish("convert")
            },
            imageFolder: imageFolder)
    }

    init(
        decoder: @escaping Decoder,
        submit: @escaping Submit,
        publish: @escaping () -> Void,
        imageFolder: ImageFolder = .shared
    ) {
        self.decoder = decoder
        self.submitWork = submit
        self.publishWork = publish
        self.imageFolder = imageFolder
    }

    // MARK: - Context

    public func setContext(_ context: ConvertPictureContext) {
        if let previous = self.context, previous.orientation != context.orientation {
            refCache.removeAll()
        }
        self.context = context
        tileSide = context.tileSide
    }

    /// The flow's live view state when the queue is installed in one, else
    /// the context last handed over.
    private func liveContext() -> ConvertPictureContext? {
        if let flow = flow { return flow.pictureContext() }
        return context
    }

    private func liveAlive(_ ctx: ConvertPictureContext) -> Bool {
        if let flow = flow { return flow.alive }
        return ctx.alive
    }

    private func key(_ ctx: ConvertPictureContext, _ name: String) -> PictureKey {
        PictureKey(files: ctx.filesByKey[name] ?? [])
    }

    private func selectedKey(_ ctx: ConvertPictureContext) -> PictureKey? {
        guard let name = ctx.selectedKey, ctx.filesByKey[name] != nil else {
            return nil
        }
        return PictureKey(files: ctx.filesByKey[name] ?? [])
    }

    private func currentKeys(_ ctx: ConvertPictureContext) -> [PictureKey] {
        ctx.order.compactMap { name in
            guard let files = ctx.filesByKey[name] else { return nil }
            return PictureKey(files: files)
        }
    }

    private func isCurrent(_ key: PictureKey, _ ctx: ConvertPictureContext) -> Bool {
        currentKeys(ctx).contains(key)
    }

    private func normalPictureFiles(_ files: [String]) -> [String] {
        files.count >= 3 ? Array(files.prefix(3)) : files
    }

    private func publish() {
        publishWork()
    }

    // MARK: - ConvertPictures state

    public func reset() {
        picGen += 1
        tilePic.removeAll()
        tileKind.removeAll()
        canvasPic.removeAll()
        canvasKind.removeAll()
        canvasTrue.removeAll()
        canvasTrueState.removeAll()
        fullPic.removeAll()
        fullSizes.removeAll()
        fullFailed.removeAll()
        quickState.removeAll()
        trueState.removeAll()
        tileSide = ConvertConstants.tileMaxSide
        tileLoadedStep.removeAll()
        trueRequestedSide.removeAll()
        refCache.removeAll()
        picInflight = 0
        quickInflightCount = 0
        fullInflightKey = nil
        fullSelGen = liveContext()?.selectionGeneration ?? 0
    }

    public var inflight: Int { picInflight }

    public var quickInflight: Int { quickInflightCount }

    public var fullInflight: Bool { fullInflightKey != nil }

    public var pictureBytes: Int { pictureBytesCount() }

    public func priorities() -> [[String]] {
        guard let ctx = liveContext() else { return [] }
        return prioritizedKeys(ctx).map { $0.files }
    }

    /// Next wanted jobs: kinds "quick", "true", "canvas_true" and "full".
    public func nextWantedJobs() -> [(kind: String, files: [String])] {
        guard let ctx = liveContext() else { return [] }
        guard ctx.picturesAllowed else { return [] }
        let ordered = prioritizedKeys(ctx)
        if ordered.isEmpty { return [] }
        var out: [(kind: String, files: [String])] = []
        if !quickPhaseDone(ordered) {
            for item in ordered where quickState[item] == nil {
                out.append(("quick", item.files))
            }
            return out
        }
        let initialMissing = ordered.filter { item in
            trueState[item] == nil
                && (tileLoadedStep[item] ?? 0) < ConvertConstants.tileMaxSide
        }
        if !initialMissing.isEmpty {
            for item in initialMissing {
                out.append(("true", item.files))
            }
            return out
        }
        if ordered.contains(where: { item in
            trueState[item] == .inflight
                && (trueRequestedSide[item] ?? ConvertConstants.tileMaxSide)
                    <= ConvertConstants.tileMaxSide
        }) {
            return out
        }
        for item in ordered where trueState[item] == nil {
            out.append(("true", item.files))
        }
        if let selected = selectedKey(ctx) {
            if trueState[selected] == .done && !canvasTrue.contains(selected)
                && canvasTrueState[selected] == nil
            {
                out.append(("canvas_true", selected.files))
            }
            if needsFullRes(ctx) && fullPic[selected] == nil && fullInflightKey == nil
                && !fullFailed.contains(selected)
            {
                out.append(("full", selected.files))
            }
        }
        return out
    }

    public func pump() {
        guard let ctx = liveContext() else { return }
        guard liveAlive(ctx), ctx.picturesAllowed else { return }
        invalidateStaleVisibleTiles(ctx)
        let wanted = nextWantedJobs()
        if wanted.isEmpty { return }
        for job in wanted {
            if picInflight >= ConvertConstants.pictureThreads { break }
            let item = PictureKey(files: job.files)
            switch job.kind {
            case "full":
                if fullInflightKey != nil || fullPic[item] != nil { continue }
                submitFull(item, ctx: ctx)
            case "canvas_true":
                if canvasTrueState[item] != nil || canvasTrue.contains(item) { continue }
                submitCanvasTrue(item, ctx: ctx)
            case "quick":
                if quickState[item] != nil { continue }
                submitQuick(item, ctx: ctx)
            case "true":
                if trueState[item] != nil { continue }
                submitTrue(item, ctx: ctx)
            default:
                continue
            }
        }
    }

    public func tile(_ name: String, files: [String], hint: String) -> ConvertTilePicture {
        guard let ctx = liveContext() else {
            return ConvertTilePicture(
                source: nil, kind: nil, failed: false, hasBase: false, image: nil)
        }
        let item = PictureKey(files: files)
        let failed = trueState[item] == .failed
        guard let base = displayTileBase(item) else {
            return ConvertTilePicture(
                source: nil, kind: nil, failed: failed, hasBase: false, image: nil)
        }
        let image = refTurned(
            source: base.source, key: item, picture: base.picture, hint: hint, ctx: ctx)
        let kind = base.source == "canvas" ? canvasKind[item] : tileKind[item]
        return ConvertTilePicture(
            source: base.source, kind: kind, failed: failed, hasBase: true, image: image)
    }

    public func preview(
        _ name: String, files: [String], hint: String
    ) -> ConvertPreviewPicture {
        guard let ctx = liveContext() else {
            return ConvertPreviewPicture(
                hasBase: false, source: nil, image: nil, emptyMessage: "Decoding\u{2026}",
                status: "", fullSize: nil, noPreview: false)
        }
        let item = PictureKey(files: files)
        if trueState[item] == .failed {
            return ConvertPreviewPicture(
                hasBase: false, source: nil, image: nil, emptyMessage: "No preview",
                status: "", fullSize: nil, noPreview: true)
        }
        let emptyMessage = "Decoding\u{2026}"
        let needsFull = needsFullRes(ctx)
        if needsFull, let full = fullPic[item] {
            let image = refTurned(
                source: "full", key: item, picture: full, hint: hint, ctx: ctx)
            return ConvertPreviewPicture(
                hasBase: true, source: "full", image: image,
                emptyMessage: emptyMessage, status: "",
                fullSize: fullFrameSize(item, ctx: ctx), noPreview: false)
        }
        var source = "canvas"
        var base = canvasPic[item]
        if base == nil {
            source = "tile"
            base = tilePic[item]
        }
        guard let picture = base else {
            return ConvertPreviewPicture(
                hasBase: false, source: nil, image: nil, emptyMessage: emptyMessage,
                status: "", fullSize: nil, noPreview: false)
        }
        let status: String
        if needsFull {
            status = fullFailed.contains(item) ? "" : "Refining\u{2026}"
        } else {
            status = canvasKind[item] == "true" ? "" : "Refining\u{2026}"
        }
        let image = refTurned(
            source: source, key: item, picture: picture, hint: hint, ctx: ctx)
        return ConvertPreviewPicture(
            hasBase: true, source: source, image: image, emptyMessage: emptyMessage,
            status: status, fullSize: fullFrameSize(item, ctx: ctx), noPreview: false)
    }

    public func setZoom(actual: Bool, percent: Int?) {
        context?.zoomActual = actual
        context?.zoomPercent = percent
    }

    public func setViewMetrics(
        tilePixels: Int, previewWidth: Int, dpr: Double, visibleFrames: [JSONValue]?,
        sheetVisible: Bool, screenHidden: Bool
    ) {
        context?.tilePixels = tilePixels
        context?.previewWidth = previewWidth
        context?.dpr = dpr
        context?.visibleFrames = visibleFrames
        context?.sheetVisible = sheetVisible
        context?.screenHidden = screenHidden
    }

    public func pause() {
        context?.paused = true
    }

    public func resume() {
        context?.paused = false
    }

    public func rollSheetPictures() -> JSONValue {
        guard let ctx = liveContext() else { return .object(JSONObject()) }
        var out = JSONObject()
        let frames = ctx.order.filter { $0 != ctx.flat }
        for (index, name) in frames.enumerated() {
            let number = index + 1
            let item = key(ctx, name)
            if let base = displayTileBase(item) {
                let image = refTurned(
                    source: base.source, key: item, picture: base.picture,
                    hint: "sheet-\(number)", ctx: ctx)
                out[String(number)] = image.map { .object($0) } ?? .null
            } else {
                out[String(number)] = .null
            }
        }
        return .object(out)
    }

    public func rollSheetSources() -> JSONValue {
        guard let ctx = liveContext() else {
            var empty = JSONObject()
            empty["files"] = .object(JSONObject())
            empty["mode"] = .string("pixelshift")
            return .object(empty)
        }
        var files = JSONObject()
        let frames = ctx.order.filter { $0 != ctx.flat }
        for (index, name) in frames.enumerated() {
            let fk = ctx.filesByKey[name] ?? []
            let chosen = fk.count >= 3 ? Array(fk.prefix(3)) : fk
            files[String(index + 1)] = .array(chosen.map { .string($0) })
        }
        var out = JSONObject()
        out["files"] = .object(files)
        out["mode"] = .string(ctx.pictureMode)
        return .object(out)
    }

    // MARK: - Wanted jobs

    private func prioritizedKeys(_ ctx: ConvertPictureContext) -> [PictureKey] {
        let keys = ctx.order
        var seen: [PictureKey] = []
        var seenSet = Set<PictureKey>()
        func add(_ item: PictureKey) {
            if seenSet.insert(item).inserted { seen.append(item) }
        }
        if let selected = selectedKey(ctx) { add(selected) }
        var visibleIds: [Int] = []
        if let visible = ctx.visibleFrames {
            visibleIds = visible.compactMap { prioritizedId($0) }
        } else {
            visibleIds = Array(0..<keys.count)
        }
        if visibleIds.isEmpty && !keys.isEmpty {
            visibleIds = Array(0..<keys.count)
        }
        for idx in visibleIds where idx >= 0 && idx < keys.count {
            add(key(ctx, keys[idx]))
        }
        for name in keys {
            add(key(ctx, name))
        }
        let current = Set(currentKeys(ctx))
        return seen.filter { current.contains($0) }
    }

    /// Python's filter and `int()` of a visible_frames item: numbers (bool is
    /// an int) and strings of decimal digits.
    private func prioritizedId(_ value: JSONValue) -> Int? {
        switch value {
        case .bool(let flag):
            return flag ? 1 : 0
        case .int(let number):
            return number
        case .double(let number):
            guard number.isFinite else { return nil }
            let truncated = number.rounded(.towardZero)
            if truncated <= Double(Int.min) || truncated >= Double(Int.max) {
                return nil
            }
            return Int(exactly: truncated)
        case .string(let text):
            guard !text.isEmpty,
                  text.unicodeScalars.allSatisfy({
                      $0.properties.numericType == .decimal
                  })
            else { return nil }
            return ConvertText.int(value)
        default:
            return nil
        }
    }

    private func quickPhaseDone(_ ordered: [PictureKey]) -> Bool {
        if quickInflightCount > 0 { return false }
        return ordered.allSatisfy { item in
            guard let state = quickState[item] else { return false }
            return state == .done || state == .failed
        }
    }

    private func needsFullRes(_ ctx: ConvertPictureContext) -> Bool {
        if ctx.zoomActual { return true }
        if let percent = ctx.zoomPercent, percent >= 100 { return true }
        return false
    }

    private func visibleTileKeys(_ ctx: ConvertPictureContext) -> Set<PictureKey> {
        if !ctx.sheetVisible { return [] }
        guard let visible = ctx.visibleFrames else {
            return Set(ctx.order.filter { ctx.filesByKey[$0] != nil }.map { key(ctx, $0) })
        }
        var out = Set<PictureKey>()
        for tileId in visible {
            guard let idx = ConvertText.int(tileId),
                  idx >= 0, idx < ctx.order.count else { continue }
            let name = ctx.order[idx]
            if ctx.filesByKey[name] != nil {
                out.insert(key(ctx, name))
            }
        }
        return out
    }

    private func invalidateStaleVisibleTiles(_ ctx: ConvertPictureContext) {
        let wanted = ctx.tileMaxSide
        if wanted <= ConvertConstants.tileMaxSide { return }
        for item in visibleTileKeys(ctx) {
            if trueState[item] == .done
                && (tileLoadedStep[item] ?? 0) < wanted
            {
                trueState[item] = nil
            }
        }
    }

    private func fullFrameSize(
        _ item: PictureKey, ctx: ConvertPictureContext
    ) -> ConvertFrameSize? {
        guard var size = fullSizes[item] ?? fullSizes.values.first else {
            return nil
        }
        if ctx.orientation.portrait {
            size = ConvertFrameSize(width: size.height, height: size.width)
        }
        return size
    }

    // MARK: - Submitting

    private func submit(
        _ job: ConvertPictureJob,
        onDone: @escaping (Picture) -> Void,
        onError: @escaping (String) -> Void
    ) {
        let decoder = self.decoder
        submitWork({ try autoreleasepool { try decoder(job) } }, onDone, onError)
    }

    private func submitQuick(_ item: PictureKey, ctx: ConvertPictureContext) {
        let side = item == selectedKey(ctx) ? "canvas" : "tile"
        let maxSide = side == "canvas" ? ConvertConstants.canvasMaxSide
            : ConvertConstants.tileMaxSide
        quickState[item] = .inflight
        quickInflightCount += 1
        picInflight += 1
        let gen = picGen
        let job = ConvertPictureJob(
            files: normalPictureFiles(item.files), mode: ctx.pictureMode,
            quality: "quick", maxSide: maxSide)
        submit(
            job,
            onDone: { [weak self] result in
                self?.quickDone(gen: gen, key: item, side: side, result: result)
            },
            onError: { [weak self] _ in
                self?.quickFailed(gen: gen, key: item)
            })
    }

    private func submitTrue(_ item: PictureKey, ctx: ConvertPictureContext) {
        let side = item == selectedKey(ctx) ? "canvas" : "tile"
        let maxSide: Int
        if side == "canvas" {
            maxSide = ctx.canvasMaxSide
        } else {
            let wanted = ctx.tileMaxSide
            let loaded = tileLoadedStep[item] ?? 0
            if wanted > ConvertConstants.tileMaxSide
                && (loaded < ConvertConstants.tileMaxSide
                    || !visibleTileKeys(ctx).contains(item))
            {
                maxSide = ConvertConstants.tileMaxSide
            } else {
                maxSide = wanted
            }
            let current = flow?.tileSide ?? tileSide
            let updated = max(current, maxSide)
            tileSide = updated
            flow?.tileSide = updated
        }
        trueState[item] = .inflight
        trueRequestedSide[item] = max(0, maxSide)
        picInflight += 1
        let gen = picGen
        let job = ConvertPictureJob(
            files: normalPictureFiles(item.files), mode: ctx.pictureMode,
            quality: "true", maxSide: maxSide)
        submit(
            job,
            onDone: { [weak self] result in
                self?.trueDone(
                    gen: gen, key: item, side: side, maxSide: maxSide, result: result)
            },
            onError: { [weak self] _ in
                self?.trueFailed(gen: gen, key: item)
            })
    }

    private func submitCanvasTrue(_ item: PictureKey, ctx: ConvertPictureContext) {
        let maxSide = ctx.canvasMaxSide
        canvasTrueState[item] = .inflight
        picInflight += 1
        let gen = picGen
        let job = ConvertPictureJob(
            files: normalPictureFiles(item.files), mode: ctx.pictureMode,
            quality: "true", maxSide: maxSide)
        submit(
            job,
            onDone: { [weak self] result in
                self?.canvasTrueDone(gen: gen, key: item, result: result)
            },
            onError: { [weak self] _ in
                self?.canvasTrueFailed(gen: gen, key: item)
            })
    }

    private func submitFull(_ item: PictureKey, ctx: ConvertPictureContext) {
        fullInflightKey = item
        fullSelGen = ctx.selectionGeneration
        picInflight += 1
        let gen = picGen
        let selGen = ctx.selectionGeneration
        let job = ConvertPictureJob(
            files: normalPictureFiles(item.files), mode: ctx.pictureMode,
            quality: "true", maxSide: nil)
        submit(
            job,
            onDone: { [weak self] result in
                self?.fullDone(gen: gen, key: item, selGen: selGen, result: result)
            },
            onError: { [weak self] _ in
                self?.fullFailedJob(gen: gen, key: item, selGen: selGen)
            })
    }

    // MARK: - Completions

    private func quickDone(
        gen: Int, key item: PictureKey, side: String, result: Picture
    ) {
        quickInflightCount = max(0, quickInflightCount - 1)
        picInflight = max(0, picInflight - 1)
        guard let ctx = liveContext(), liveAlive(ctx) else { return }
        guard gen == picGen, isCurrent(item, ctx) else {
            pump()
            return
        }
        guard let pix = picturePixmap(key: item, picture: result) else {
            quickState[item] = .failed
            publish()
            pump()
            return
        }
        quickState[item] = .done
        storeTile(item, pix, kind: "quick")
        if side == "canvas" {
            storeCanvas(item, pix, kind: "quick")
        }
        publish()
        pump()
    }

    private func quickFailed(gen: Int, key item: PictureKey) {
        quickInflightCount = max(0, quickInflightCount - 1)
        picInflight = max(0, picInflight - 1)
        guard let ctx = liveContext(), liveAlive(ctx) else { return }
        guard gen == picGen, isCurrent(item, ctx) else {
            pump()
            return
        }
        quickState[item] = .failed
        publish()
        pump()
    }

    private func trueDone(
        gen: Int, key item: PictureKey, side: String, maxSide: Int, result: Picture
    ) {
        picInflight = max(0, picInflight - 1)
        guard let ctx = liveContext(), liveAlive(ctx) else { return }
        guard gen == picGen, isCurrent(item, ctx) else {
            pump()
            return
        }
        guard let pix = picturePixmap(key: item, picture: result) else {
            trueState[item] = .failed
            publish()
            pump()
            return
        }
        trueState[item] = .done
        storeTile(item, pix, kind: "true")
        tileLoadedStep[item] = max(tileLoadedStep[item] ?? 0, maxSide)
        if side == "canvas" {
            storeCanvas(item, pix, kind: "true")
        }
        trimPictures(keep: selectedKey(ctx))
        publish()
        pump()
    }

    private func trueFailed(gen: Int, key item: PictureKey) {
        picInflight = max(0, picInflight - 1)
        guard let ctx = liveContext(), liveAlive(ctx) else { return }
        guard gen == picGen, isCurrent(item, ctx) else {
            pump()
            return
        }
        trueState[item] = .failed
        publish()
        pump()
    }

    private func canvasTrueDone(gen: Int, key item: PictureKey, result: Picture) {
        picInflight = max(0, picInflight - 1)
        guard let ctx = liveContext(), liveAlive(ctx) else { return }
        guard gen == picGen, isCurrent(item, ctx) else {
            pump()
            return
        }
        guard let pix = picturePixmap(key: item, picture: result) else {
            canvasTrueState[item] = .failed
            fallbackCanvasFromTile(item)
            publish()
            pump()
            return
        }
        canvasTrueState[item] = .done
        storeCanvas(item, pix, kind: "true")
        storeTile(item, pix, kind: "true")
        trimPictures(keep: selectedKey(ctx))
        publish()
        pump()
    }

    private func canvasTrueFailed(gen: Int, key item: PictureKey) {
        picInflight = max(0, picInflight - 1)
        guard let ctx = liveContext(), liveAlive(ctx) else { return }
        guard gen == picGen, isCurrent(item, ctx) else {
            pump()
            return
        }
        canvasTrueState[item] = .failed
        fallbackCanvasFromTile(item)
        publish()
        pump()
    }

    private func fullDone(
        gen: Int, key item: PictureKey, selGen: Int, result: Picture
    ) {
        picInflight = max(0, picInflight - 1)
        if fullInflightKey == item {
            fullInflightKey = nil
        }
        guard let ctx = liveContext(), liveAlive(ctx) else { return }
        guard gen == picGen, selectedKey(ctx) == item,
              selGen == ctx.selectionGeneration
        else {
            pump()
            return
        }
        guard let pix = picturePixmap(key: item, picture: result) else {
            fullFailed.insert(item)
            publish()
            pump()
            return
        }
        fullPic[item] = pix
        refCache.removeAll()
        trimPictures(keep: selectedKey(ctx))
        publish()
        pump()
    }

    private func fullFailedJob(gen: Int, key item: PictureKey, selGen: Int) {
        picInflight = max(0, picInflight - 1)
        if fullInflightKey == item {
            fullInflightKey = nil
        }
        guard let ctx = liveContext(), liveAlive(ctx) else { return }
        if gen == picGen, selectedKey(ctx) == item,
           selGen == ctx.selectionGeneration
        {
            fullFailed.insert(item)
            publish()
        }
        pump()
    }

    private func fallbackCanvasFromTile(_ item: PictureKey) {
        if canvasKind[item] == "true" { return }
        if tileKind[item] == "true", let tile = tilePic[item] {
            canvasPic[item] = tile
            canvasKind[item] = "true"
            canvasTrue.insert(item)
            refCache.removeAll()
        }
    }

    // MARK: - Stores

    private func picturePixmap(key item: PictureKey, picture: Picture) -> Picture? {
        if let fullSize = picture.fullSize {
            fullSizes[item] = ConvertFrameSize(
                width: fullSize.width, height: fullSize.height)
        }
        if picture.pixels.isEmpty { return nil }
        return picture
    }

    /// Store a tile: a quick picture never replaces a true one.
    private func storeTile(_ item: PictureKey, _ picture: Picture, kind: String) {
        if kind == "quick" && tileKind[item] == "true" { return }
        tilePic[item] = picture
        tileKind[item] = kind
        refCache.removeAll()
    }

    /// Store a canvas: a quick picture never replaces a true one.
    private func storeCanvas(_ item: PictureKey, _ picture: Picture, kind: String) {
        if kind == "quick" && canvasTrue.contains(item) { return }
        canvasPic[item] = picture
        canvasKind[item] = kind
        if kind == "true" {
            canvasTrue.insert(item)
        }
        refCache.removeAll()
    }

    private func pictureBytesCount() -> Int {
        var seen = Set<ObjectIdentifier>()
        var total = 0
        for store in [tilePic, canvasPic, fullPic] {
            for picture in store.values {
                let identity = ObjectIdentifier(picture)
                if !seen.insert(identity).inserted { continue }
                total += picture.width * picture.height * 4
            }
        }
        return total
    }

    private func trimPictures(keep: PictureKey?) {
        if pictureBytesCount() <= ConvertConstants.pictureByteLimit { return }

        func dropFull(_ item: PictureKey) -> Bool {
            guard fullPic[item] != nil else { return false }
            fullPic[item] = nil
            refCache.removeAll()
            return true
        }
        func dropCanvas(_ item: PictureKey) -> Bool {
            guard canvasPic[item] != nil else { return false }
            canvasPic[item] = nil
            canvasKind[item] = nil
            canvasTrue.remove(item)
            canvasTrueState[item] = nil
            refCache.removeAll()
            return true
        }
        func dropTile(_ item: PictureKey) -> Bool {
            guard tilePic[item] != nil else { return false }
            tilePic[item] = nil
            tileKind[item] = nil
            refCache.removeAll()
            return true
        }

        for item in fullPic.keys where item != keep {
            _ = dropFull(item)
            if pictureBytesCount() <= ConvertConstants.pictureByteLimit { return }
        }
        for item in canvasPic.keys where item != keep {
            _ = dropCanvas(item)
            if pictureBytesCount() <= ConvertConstants.pictureByteLimit { return }
        }
        for item in tilePic.keys where item != keep {
            _ = dropTile(item)
            if pictureBytesCount() <= ConvertConstants.pictureByteLimit { return }
        }
        for item in fullPic.keys where item == keep {
            _ = dropFull(item)
            if pictureBytesCount() <= ConvertConstants.pictureByteLimit { return }
        }
        for item in canvasPic.keys where item == keep {
            _ = dropCanvas(item)
            if pictureBytesCount() <= ConvertConstants.pictureByteLimit { return }
        }
    }

    // MARK: - Views

    private func displayTileBase(
        _ item: PictureKey
    ) -> (source: String, picture: Picture)? {
        if trueState[item] == .failed { return nil }
        if canvasTrue.contains(item), let picture = canvasPic[item] {
            return ("canvas", picture)
        }
        if tileKind[item] == "true", let picture = tilePic[item] {
            return ("tile", picture)
        }
        if let picture = tilePic[item] {
            return ("tile", picture)
        }
        if let picture = canvasPic[item] {
            return ("canvas", picture)
        }
        return nil
    }

    /// Cache keyed by source, set and orientation.
    private func refTurned(
        source: String, key item: PictureKey, picture: Picture, hint: String,
        ctx: ConvertPictureContext
    ) -> JSONObject? {
        let orientation = ctx.orientation
        let cacheKey = RefKey(
            source: source, key: item, mirror: orientation.mirror,
            turns: orientation.turns % 4)
        if let cached = refCache[cacheKey] { return cached.jsonObject }
        let turned: Picture
        if orientation == Orientation() {
            turned = picture
        } else {
            turned = orientation.apply(picture)
        }
        let written: ImageRef? = autoreleasepool {
            do {
                return try Images.imageRef(
                    rgb: turned.pixels, width: turned.width, height: turned.height,
                    nameHint: hint, folder: imageFolder)
            } catch {
                return nil
            }
        }
        guard let ref = written else { return nil }
        refCache[cacheKey] = ref
        return ref.jsonObject
    }
}
