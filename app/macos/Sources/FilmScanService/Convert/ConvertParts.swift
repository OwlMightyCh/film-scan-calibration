import Foundation

/// Values the picture machinery needs on every change, computed by the flow
/// from its picture state (allowed flags, tile and canvas sizes, zoom and
/// view metrics).
public struct ConvertPictureContext: Equatable, Sendable {
    /// CaptureModel.mode: "pixelshift", "pixelshift_long" or "superpixel".
    public var mode: String
    public var pictureMode: String
    /// CaptureModel.order (the flat included).
    public var order: [String]
    /// CaptureModel.filesByKey.
    public var filesByKey: [String: [String]]
    /// CaptureModel.flat.
    public var flat: String?
    public var selectedKey: String?
    public var orientation: Orientation
    public var paused: Bool
    public var screenHidden: Bool
    public var sheetVisible: Bool
    public var tilePixels: Int
    public var previewWidth: Int
    public var dpr: Double
    /// JSON values as sent, like [0, 1] (nil for None).
    public var visibleFrames: [JSONValue]?
    public var alive: Bool
    public var picturesAllowed: Bool
    public var tileMaxSide: Int
    public var canvasMaxSide: Int
    public var tileSide: Int
    public var zoomActual: Bool
    public var zoomPercent: Int?
    /// Incremented on a reset and on a changed selection.
    public var selectionGeneration: Int
}

/// One capture set's tile values.
public struct ConvertTilePicture: Equatable, Sendable {
    /// Source: "canvas", "tile" or nil.
    public var source: String?
    /// Kind: the canvas kind when source is "canvas", else the tile kind.
    public var kind: String?
    /// True when the frame's true decode failed (no_preview and decode_failed).
    public var failed: Bool
    /// True when there is a base picture (not still decoding).
    public var hasBase: Bool
    /// The image ref object, with orientation applied; nil without base.
    public var image: JSONObject?

    public init(source: String?, kind: String?, failed: Bool, hasBase: Bool,
                image: JSONObject?) {
        self.source = source
        self.kind = kind
        self.failed = failed
        self.hasBase = hasBase
        self.image = image
    }
}

/// A frame size (as ints, before the portrait swap is applied).
public struct ConvertFrameSize: Equatable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// The selected set's preview values.
public struct ConvertPreviewPicture: Equatable, Sendable {
    /// True when a decoded picture backs the preview.
    public var hasBase: Bool
    /// Source: "full", "canvas" or "tile" (nil without base).
    public var source: String?
    /// The image ref, with orientation applied; nil without base.
    public var image: JSONObject?
    /// Message: "Decoding…" or "No preview".
    public var emptyMessage: String
    /// Status: "" or "Refining…".
    public var status: String
    /// Nil until a true decode reports a size; the
    /// portrait swap is already applied.
    public var fullSize: ConvertFrameSize?
    /// True when the frame's true decode failed.
    public var noPreview: Bool

    public init(hasBase: Bool, source: String? = nil, image: JSONObject? = nil,
                emptyMessage: String, status: String, fullSize: ConvertFrameSize? = nil,
                noPreview: Bool) {
        self.hasBase = hasBase
        self.source = source
        self.image = image
        self.emptyMessage = emptyMessage
        self.status = status
        self.fullSize = fullSize
        self.noPreview = noPreview
    }
}

/// The picture seam of the Convert flow: decoding, the tile/canvas/full caches
/// and the image refs live behind this protocol. All methods run on the loop
/// thread.
///
/// The flow owns the CaptureModel, selection, orientation, zoom and view
/// metrics, pause/resume and the tile side, and hands a
/// `ConvertPictureContext` via `setContext(_:)` before every call that reads
/// it. The methods are:
///
/// - `reset()` drops every decoded picture and stale gen.
/// - `pump()` starts the wanted decodes.
/// - `priorities()` returns the prioritized frames (capture file lists).
/// - `nextWantedJobs()` returns the next wanted jobs as (kind, files) pairs;
///   kinds are "quick", "true", "canvas_true" and "full".
/// - `tile(_:files:hint:)` returns the tile's source, kind, image, no_preview,
///   decode_failed and decoding, with orientation applied.
/// - `preview(_:files:hint:)` returns the preview's image, empty_message,
///   status, full_size, refining and no_preview, with orientation applied and
///   the full frame size.
/// - `setZoom` / `setViewMetrics` mirror the zoom and view-metric context
///   changes.
/// - `pause()` / `resume()` pause and resume previews.
/// - `rollSheetPictures()` is the roll sheet's frame number -> image ref or
///   null; `rollSheetSources()` its sources.
/// - `inflight`, `quickInflight`, `fullInflight` and `pictureBytes` report
///   the in-flight counts, whether a full decode is in flight, and the byte
///   total.
public protocol ConvertPictures: AnyObject {
    func setContext(_ context: ConvertPictureContext)
    func reset()
    func pump()
    func priorities() -> [[String]]
    func nextWantedJobs() -> [(kind: String, files: [String])]
    func tile(_ key: String, files: [String], hint: String) -> ConvertTilePicture
    func preview(_ key: String, files: [String], hint: String) -> ConvertPreviewPicture
    func setZoom(actual: Bool, percent: Int?)
    func setViewMetrics(tilePixels: Int, previewWidth: Int, dpr: Double,
                        visibleFrames: [JSONValue]?, sheetVisible: Bool,
                        screenHidden: Bool)
    func pause()
    func resume()
    func rollSheetPictures() -> JSONValue
    func rollSheetSources() -> JSONValue
    var inflight: Int { get }
    var quickInflight: Int { get }
    var fullInflight: Bool { get }
    var pictureBytes: Int { get }
}

/// The test stand-in: nothing is decoded, as before any answer arrives.
public final class NothingDecodedConvertPictures: ConvertPictures {
    public private(set) var context: ConvertPictureContext?

    public init() {}

    private func current() -> ConvertPictureContext? {
        context
    }

    public func setContext(_ context: ConvertPictureContext) {
        self.context = context
    }

    public func reset() {}
    public func pump() {}

    /// No decoder runs, so no jobs are ever wanted; the flow then settles as
    /// it does once the decodes have finished.
    public func nextWantedJobs() -> [(kind: String, files: [String])] { [] }

    /// Prioritized frames from the context alone.
    public func priorities() -> [[String]] {
        guard let context = current() else { return [] }
        let keys = context.order
        func files(_ key: String) -> [String] { context.filesByKey[key] ?? [] }
        var seen: [[String]] = []
        if let selected = context.selectedKey, context.filesByKey[selected] != nil {
            seen.append(files(selected))
        }
        var visibleIDs: [Int] = []
        if let visible = context.visibleFrames {
            for value in visible {
                if let number = ConvertText.int(value) {
                    visibleIDs.append(number)
                } else if case .string(let text) = value,
                          !text.isEmpty,
                          text.unicodeScalars.allSatisfy({
                              $0.properties.generalCategory == .decimalNumber
                          }),
                          let number = ConvertText.int(value) {
                    visibleIDs.append(number)
                }
            }
            if visibleIDs.isEmpty && !keys.isEmpty {
                visibleIDs = Array(0..<keys.count)
            }
        } else {
            visibleIDs = Array(0..<keys.count)
        }
        if visibleIDs.isEmpty && !keys.isEmpty {
            visibleIDs = Array(0..<keys.count)
        }
        for index in visibleIDs where index >= 0 && index < keys.count {
            let fk = files(keys[index])
            if !seen.contains(fk) { seen.append(fk) }
        }
        for key in keys {
            let fk = files(key)
            if !seen.contains(fk) { seen.append(fk) }
        }
        let current = Set(context.order.filter { context.filesByKey[$0] != nil }
            .map { files($0) })
        return seen.filter { current.contains($0) }
    }

    public func tile(_ key: String, files: [String], hint: String) -> ConvertTilePicture {
        ConvertTilePicture(source: nil, kind: nil, failed: false, hasBase: false, image: nil)
    }

    public func preview(_ key: String, files: [String], hint: String) -> ConvertPreviewPicture {
        ConvertPreviewPicture(
            hasBase: false, source: nil, image: nil, emptyMessage: "Decoding\u{2026}",
            status: "", fullSize: nil, noPreview: false)
    }

    public func setZoom(actual: Bool, percent: Int?) {
        context?.zoomActual = actual
        context?.zoomPercent = percent
    }

    public func setViewMetrics(tilePixels: Int, previewWidth: Int, dpr: Double,
                               visibleFrames: [JSONValue]?, sheetVisible: Bool,
                               screenHidden: Bool) {
        context?.tilePixels = tilePixels
        context?.previewWidth = previewWidth
        context?.dpr = dpr
        context?.visibleFrames = visibleFrames
        context?.sheetVisible = sheetVisible
        context?.screenHidden = screenHidden
    }

    public func pause() { context?.paused = true }
    public func resume() { context?.paused = false }

    /// roll_sheet_pictures: every frame number maps to null before decoding.
    public func rollSheetPictures() -> JSONValue {
        guard let context = current() else { return .object(JSONObject()) }
        var out = JSONObject()
        let frames = context.order.filter { $0 != context.flat }
        for (index, _) in frames.enumerated() {
            out[String(index + 1)] = .null
        }
        return .object(out)
    }

    /// roll_sheet_sources: first three files of each frame and the mode.
    public func rollSheetSources() -> JSONValue {
        guard let context = current() else {
            var empty = JSONObject()
            empty["files"] = .object(JSONObject())
            empty["mode"] = .string("pixelshift")
            return .object(empty)
        }
        var files = JSONObject()
        let frames = context.order.filter { $0 != context.flat }
        for (index, key) in frames.enumerated() {
            let fk = context.filesByKey[key] ?? []
            let chosen = fk.count >= 3 ? Array(fk.prefix(3)) : fk
            files[String(index + 1)] = .array(chosen.map { .string($0) })
        }
        var out = JSONObject()
        out["files"] = .object(files)
        out["mode"] = .string(context.pictureMode)
        return .object(out)
    }

    public var inflight: Int { 0 }
    public var quickInflight: Int { 0 }
    public var fullInflight: Bool { false }
    public var pictureBytes: Int { 0 }
}

/// The snapshot sections and hooks of the Measure, Review, shutter and Done
/// parts. The flow calls these from its reset,
/// folder load, state changes and job end.
public struct ConvertStagesSnapshot {
    public var measure: JSONValue
    public var review: JSONValue
    public var ask: JSONValue
    public var done: JSONValue

    public init(measure: JSONValue, review: JSONValue, ask: JSONValue,
                done: JSONValue) {
        self.measure = measure
        self.review = review
        self.ask = ask
        self.done = done
    }
}

public protocol ConvertStages: AnyObject {
    /// The measure, review, pending ask and done snapshots.
    func snapshot(_ flow: ConvertFlow) -> ConvertStagesSnapshot
    /// Routes the ask to the measure, review and shutter state.
    func onAsk(_ askID: JSONValue?, kind: String?, payload: JSONObject, flow: ConvertFlow)
    func jobEnded(_ outcome: String, _ payload: JSONObject?, flow: ConvertFlow)
    /// State changes for the stages' fields.
    func stateChanged(_ newState: String, old: State?, event: Event?, flow: ConvertFlow)
    func phase(_ name: String, flow: ConvertFlow)
    func frameStarted(_ frame: Int, flow: ConvertFlow)
    /// Reset, folder-load and job-preparation resets of the stage fields.
    func resetAll(flow: ConvertFlow)
    func resetForFolder(flow: ConvertFlow)
    func resetForJob(flow: ConvertFlow)
    func closeExposureDialog(flow: ConvertFlow)
    /// Cancels the measure timer (shutdown, reset).
    func cancelTimers()
    /// Registers the Measure, Review and job-wide operations.
    func registerOps(on ctx: Context, flow: ConvertFlow)
}

