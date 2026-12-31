import CScanCore
import Foundation

/// The calibration chart grid over sc_chart_grid_*: the geometry the
/// grid editor computes without the matplotlib window.
public final class CalibrateChartGrid {
    private var handle: OpaquePointer?
    private let lock = NSLock()
    public let window: Double

    public static func defaultCorners(width: Int, height: Int) throws -> [[Double]] {
        var values = [Double](repeating: 0, count: 8)
        try values.withUnsafeMutableBufferPointer { buffer in
            let code = sc_chart_grid_default_corners(
                Int32(truncatingIfNeeded: width), Int32(truncatingIfNeeded: height),
                buffer.baseAddress)
            try ScanCore.check(code, what: "scancore chart_grid_default_corners")
        }
        return (0..<4).map { [values[2 * $0], values[2 * $0 + 1]] }
    }

    /// Height x width x 3 float32 RGB pixels with four corner pairs and the
    /// patch window fraction.
    public init(pixels: FloatRGBImage, height: Int, width: Int,
                corners: [[Double]], window: Double) throws {
        var flat: [Double] = []
        for pair in corners {
            flat.append(contentsOf: pair)
        }
        guard flat.count == 8 else {
            throw ServiceError.value("corners must be four X,Y pairs")
        }
        var grid: OpaquePointer?
        let code = flat.withUnsafeBufferPointer { cornerBuffer in
            sc_chart_grid_from_pixels(
                pixels.pixels, Int32(truncatingIfNeeded: height),
                Int32(truncatingIfNeeded: width), cornerBuffer.baseAddress,
                window, &grid)
        }
        try ScanCore.check(code, what: "scancore chart_grid_from_pixels")
        guard let opened = grid else {
            throw ServiceError.runtime("scancore chart_grid_from_pixels: no grid returned")
        }
        self.handle = opened
        self.window = window
    }

    deinit {
        if let pointer = handle {
            sc_chart_grid_close(pointer)
        }
    }

    public func rotate() throws {
        let pointer = try openHandle()
        try ScanCore.check(sc_chart_grid_rotate(pointer), what: "scancore chart_grid_rotate")
    }

    public func flip() throws {
        let pointer = try openHandle()
        try ScanCore.check(sc_chart_grid_flip(pointer), what: "scancore chart_grid_flip")
    }

    /// Update the grid to new corners.
    public func setCorners(_ corners: [[Double]]) throws {
        var flat: [Double] = []
        for pair in corners {
            flat.append(contentsOf: pair)
        }
        guard flat.count == 8 else {
            throw ServiceError.value("corners must be four X,Y pairs")
        }
        let pointer = try openHandle()
        let code = flat.withUnsafeBufferPointer { buffer in
            sc_chart_grid_set_corners(pointer, buffer.baseAddress)
        }
        try ScanCore.check(code, what: "scancore chart_grid_set_corners")
    }

    private struct State {
        var corners: [[Double]]
        var rects: [[Int]]
        var inside: [Bool]
        var status: String
        var blocker: String?
        var degenerate: Bool
        var greyOK: Bool
    }

    private func readState() throws -> State {
        let pointer = try openHandle()
        let value = try ScanCore.callJSON("scancore chart_grid_state") { out in
            sc_chart_grid_state(pointer, out)
        }
        let object = value.objectValue ?? JSONObject()
        let corners: [[Double]] = (object["corners"]?.arrayValue ?? []).map { item in
            (item.arrayValue ?? []).map { $0.doubleValue ?? 0.0 }
        }
        let rects: [[Int]] = (object["windows"]?.arrayValue ?? []).map { item in
            (item.arrayValue ?? []).map { $0.intValue ?? 0 }
        }
        let inside: [Bool] = (object["inside"]?.arrayValue ?? []).map { $0.boolValue ?? false }
        let blocker: String?
        if let raw = object["blocker"], let text = raw.stringValue {
            blocker = text
        } else {
            blocker = nil
        }
        return State(
            corners: corners,
            rects: rects,
            inside: inside,
            status: object["status"]?.stringValue ?? "",
            blocker: blocker,
            degenerate: object["degenerate"]?.boolValue ?? false,
            greyOK: object["grey_ok"]?.boolValue ?? false)
    }

    private func openHandle() throws -> OpaquePointer {
        lock.lock()
        defer { lock.unlock() }
        guard let pointer = handle else {
            throw ServiceError.value("grid is closed")
        }
        return pointer
    }

    public var state: (corners: [[Double]], rects: [[Int]], inside: [Bool],
                       status: String, blocker: String?, degenerate: Bool,
                       greyOK: Bool) {
        let current = (try? readState()) ?? State(
            corners: [], rects: [], inside: [], status: "", blocker: nil,
            degenerate: false, greyOK: false)
        return (current.corners, current.rects, current.inside, current.status,
                current.blocker, current.degenerate, current.greyOK)
    }

    public var corners: [[Double]] { state.corners }
    public var rects: [[Int]] { state.rects }
    public var inside: [Bool] { state.inside }
    public var status: String { state.status }
    public var blocker: String? { state.blocker }
    public var degenerate: Bool { state.degenerate }
    public var greyOK: Bool { state.greyOK }
}
