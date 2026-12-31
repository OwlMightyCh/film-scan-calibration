import Foundation

/// The colour conversions behind the calibration results: the print
/// cube lookup and CIELAB of the C-41 model target, the ECN-2 ADX16 preview,
/// and the Display P3 -> sRGB swatch conversion. Constants come from the
/// catalogue's colour section (written from colour-science by catalogue.py).
enum CalibrationColour {
    /// A .cube payload in input-channel order: node(r, g, b) reads
    /// data[((b * size + g) * size + r) * 3], as engine.common.lut.read_cube.
    final class Cube: @unchecked Sendable {
        let size: Int
        let data: [Double]

        init(size: Int, data: [Double]) {
            self.size = size
            self.data = data
        }

        func node(_ r: Int, _ g: Int, _ b: Int) -> (Double, Double, Double) {
            let index = ((b * size + g) * size + r) * 3
            return (data[index], data[index + 1], data[index + 2])
        }
    }

    private static let cubeLock = NSLock()
    private static var cubes: [String: Cube] = [:]

    private static func cubeSize(_ path: String) -> Int? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = PyText.splitWhitespace(String(line))
                if parts.count >= 2 { return Int(parts[1]) }
                return nil
            }
        }
        return nil
    }

    /// sheet_model.cube / engine.common.lut.read_cube, cached per path.
    static func loadCube(_ path: String) throws -> Cube {
        cubeLock.lock()
        if let cached = cubes[path] {
            cubeLock.unlock()
            return cached
        }
        cubeLock.unlock()
        guard PyPath.isRegularFile(path) else {
            throw ServiceError.posix(ENOENT, path)
        }
        guard let size = cubeSize(path) else {
            throw ServiceError.value("Unexpected cube: \(path) has no LUT_3D_SIZE")
        }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        var values: [Double] = []
        values.reserveCapacity(size * size * size * 3)
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let parts = PyText.splitWhitespace(String(line))
            if parts.count != 3 { continue }
            guard let r = PyText.parseFloatString(parts[0]),
                  let g = PyText.parseFloatString(parts[1]),
                  let b = PyText.parseFloatString(parts[2]) else { continue }
            values.append(r)
            values.append(g)
            values.append(b)
        }
        guard values.count == size * size * size * 3 else {
            throw ServiceError.value(
                "Unexpected cube payload in \(path): (\(values.count / 3),)")
        }
        let cube = Cube(size: size, data: values)
        cubeLock.lock()
        if let existing = cubes[path] {
            cubeLock.unlock()
            return existing
        }
        cubes[path] = cube
        cubeLock.unlock()
        return cube
    }

    private static func latticeCell(_ point: [Double], _ size: Int) -> ([Int], [Double]) {
        var index = [0, 0, 0]
        var fraction = [0.0, 0.0, 0.0]
        for channel in 0..<3 {
            let x = min(max(point[channel], 0.0), 1.0) * Double(size - 1)
            let cell = min(Int(x.rounded(.down)), size - 2)
            index[channel] = cell
            fraction[channel] = x - Double(cell)
        }
        return (index, fraction)
    }

    /// engine.common.lut.tetralerp_unit for one point in [0, 1]^3.
    static func tetrahedral(_ cube: Cube, _ point: [Double]) -> [Double] {
        let (index, fraction) = latticeCell(point, cube.size)
        var order = [0, 1, 2]
        order.sort { fraction[$0] > fraction[$1] }
        let sorted = order.map { fraction[$0] }
        var step = [0, 0, 0]
        let start = cube.node(index[0], index[1], index[2])
        var out = [(1 - sorted[0]) * start.0, (1 - sorted[0]) * start.1, (1 - sorted[0]) * start.2]
        for k in 0..<3 {
            step[order[k]] = 1
            let corner = cube.node(index[0] + step[0], index[1] + step[1], index[2] + step[2])
            let weight = sorted[k] - (k < 2 ? sorted[k + 1] : 0.0)
            out[0] += weight * corner.0
            out[1] += weight * corner.1
            out[2] += weight * corner.2
        }
        return out
    }

    /// vector @ matrix^T (colour-science's RGB_to_RGB and the engine's
    /// `v @ matrix.T` calls): each row of `matrix` dotted with `vector`.
    private static func applyRows(_ vector: [Double], _ matrix: [Double]) -> [Double] {
        var out = [0.0, 0.0, 0.0]
        for row in 0..<3 {
            out[row] = vector[0] * matrix[row * 3]
                + vector[1] * matrix[row * 3 + 1]
                + vector[2] * matrix[row * 3 + 2]
        }
        return out
    }

    /// vector @ matrix (row-vector multiplication): each column of `matrix`
    /// dotted with `vector`.
    private static func rowTimes(_ vector: [Double], _ matrix: [Double]) -> [Double] {
        var out = [0.0, 0.0, 0.0]
        for column in 0..<3 {
            out[column] = vector[0] * matrix[column]
                + vector[1] * matrix[3 + column]
                + vector[2] * matrix[6 + column]
        }
        return out
    }

    private static func srgbDecode(_ value: Double, threshold: Double) -> Double {
        value <= threshold ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func srgbEncode(_ value: Double, threshold: Double) -> Double {
        value <= threshold ? 12.92 * value : 1.055 * pow(value, 1.0 / 2.4) - 0.055
    }

    private static func pythonRound(_ value: Double) -> Int {
        Int(value.rounded(.toNearestOrEven))
    }

    private static func byte(_ value: Double) -> Int {
        pythonRound(min(max(value, 0.0), 1.0) * 255.0)
    }

    /// Display P3 swatches converted to sRGB, encoded to bytes.
    static func srgbFromEncodedP3(_ rgb8: [Int], _ colour: CalibrationCatalogue.ColourConstants) -> [Int] {
        let p3 = rgb8.map { Double($0) / 255.0 }
        let linear = p3.map { srgbDecode($0, threshold: colour.srgbDecodeThreshold) }
        let converted = applyRows(linear, colour.p3ToSRGB)
        return converted.map {
            byte(srgbEncode($0, threshold: colour.srgbEncodeThreshold))
        }
    }

    /// lf.lab (C-41 print cube -> CIELAB with the Display P3 white point).
    static func labFromPrintCube(
        _ cube: Cube, _ k: [Double], _ colour: CalibrationCatalogue.ColourConstants
    ) -> [Double] {
        let clipped = k.map { min(max($0, 0.0), 1.0) }
        let rgb = tetrahedral(cube, clipped).map { min(max($0, 0.0), 1.0) }
        // locus_follow_dctl.lab: the inline sRGB decode threshold 0.04045.
        let linear = rgb.map {
            $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4)
        }
        let xyz = applyRows(linear, colour.p3RGBToXYZ)
        let white = colour.p3Whitepoint
        func f(_ value: Double, _ reference: Double) -> Double {
            let ratio = value / reference
            let threshold = pow(24.0 / 116.0, 3.0)
            if ratio > threshold {
                return pow(ratio, 1.0 / 3.0)
            }
            return (841.0 / 108.0) * ratio + 16.0 / 116.0
        }
        let fx = f(xyz[0], white[0])
        let fy = f(xyz[1], white[1])
        let fz = f(xyz[2], white[2])
        return [116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz)]
    }

    /// CIELAB converted to sRGB, encoded to bytes.
    static func srgbFromLab(_ lab: [Double], _ colour: CalibrationCatalogue.ColourConstants) -> [Int] {
        let (lightness, a, b) = (lab[0], lab[1], lab[2])
        let fy = (lightness + 16.0) / 116.0
        let fx = fy + a / 500.0
        let fz = fy - b / 200.0
        let white = colour.p3Whitepoint
        func luminance(_ f: Double, _ reference: Double) -> Double {
            if f > 24.0 / 116.0 {
                return reference * pow(f, 3.0)
            }
            return reference * (f - 16.0 / 116.0) * (108.0 / 841.0)
        }
        let xyz = [luminance(fx, white[0]), luminance(fy, white[1]), luminance(fz, white[2])]
        let linear = applyRows(xyz, colour.srgbXYZToRGB).map { min(max($0, 0.0), 1.0) }
        return linear.map { value in
            let encoded = srgbEncode(value, threshold: colour.srgbEncodeThreshold)
            return byte(encoded)
        }
    }

    private static func interpolate(
        _ x: Double, _ table: [[Double]]
    ) -> Double {
        guard let first = table.first, let last = table.last else { return x }
        if x < first[0] { return first[1] }
        if x > last[0] { return last[1] }
        for index in 0..<(table.count - 1) {
            let low = table[index]
            let high = table[index + 1]
            if x >= low[0] && x <= high[0] {
                let slope = (high[1] - low[1]) / (high[0] - low[0])
                return slope * (x - low[0]) + low[1]
            }
        }
        return last[1]
    }

    /// route_ecn2.Ecn2Route.preview_rgb for one target APD triple, encoded
    /// through pl.enc and converted to sRGB as _srgb_from_encoded_p3 does.
    static func ecn2TargetSRGB(
        _ apd: [Double], _ colour: CalibrationCatalogue.ColourConstants
    ) -> [Int] {
        let adx = colour.adxScale
        let cv = [
            apd[0] * adx[0] + colour.adxCv0,
            apd[1] * adx[1] + colour.adxCv0,
            apd[2] * adx[2] + colour.adxCv0,
        ]
        let cdd = cv.map { ($0 * 65535.0 - 1520.0) / 8000.0 }
        let cid = rowTimes(cdd, colour.cddToCID)
        var logE = [0.0, 0.0, 0.0]
        for channel in 0..<3 {
            let value = cid[channel]
            if value <= 0.6 {
                logE[channel] = interpolate(value, colour.lut1D)
            } else {
                logE[channel] = (100.0 / 55.0) * value - colour.refPt
            }
        }
        let exposes = logE.map { pow(10.0, $0) }
        let ap0 = rowTimes(exposes, colour.expToACES)
        let xyz = rowTimes(ap0, colour.acesToXYZD65)
        let x = applyRows(xyz, colour.p3XYZToRGB).map { max($0, 0.0) }
        let y = x.map { min(max($0 * (1.0 + $0 / 16.0) / (1.0 + $0), 0.0), 1.0) }
        let encoded = y.map { value -> Double in
            let e = value <= 0.0031308
                ? 12.92 * value
                : 1.055 * pow(value, 1.0 / 2.4) - 0.055
            return e
        }
        let p3 = encoded.map { byte($0) }
        return srgbFromEncodedP3(p3, colour)
    }
}
