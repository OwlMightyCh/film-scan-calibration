import Foundation

/// raw_to_exr_personal.py:348 fit_flat_model with numpy.linalg.lstsq's
/// minimum-norm least squares (SVD) for the small sample grids where the
/// normal equations are rank deficient (a superpixel flat's coarse grid).
enum NumpyFlatFit {
    static let eps = 2.220446049250313e-16

    static func designRow(xn: Double, yn: Double, degree: Int) -> [Double] {
        var row: [Double] = []
        row.reserveCapacity((degree + 1) * (degree + 2) / 2)
        for i in 0...degree {
            let xi = Foundation.pow(xn, Double(i))
            for j in 0...(degree - i) {
                row.append(xi * Foundation.pow(yn, Double(j)))
            }
        }
        return row
    }

    /// One-sided Jacobi SVD least squares: the minimum-norm solution.
    static func leastSquares(_ rows: [[Double]], _ b: [Double], columns n: Int) -> [Double] {
        let m = rows.count
        if m == 0 { return [Double](repeating: 0, count: n) }
        var w = [[Double]](repeating: [Double](repeating: 0, count: m), count: n)
        for r in 0..<m {
            let row = rows[r]
            for c in 0..<n { w[c][r] = row[c] }
        }
        var v = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        for i in 0..<n { v[i][i] = 1.0 }
        for _ in 0..<80 {
            var rotated = false
            for p in 0..<n {
                for q in (p + 1)..<n {
                    var alpha = 0.0
                    var beta = 0.0
                    var gamma = 0.0
                    w[p].withUnsafeBufferPointer { wp in
                        w[q].withUnsafeBufferPointer { wq in
                            for k in 0..<m {
                                let a = wp[k]
                                let bb = wq[k]
                                alpha += a * a
                                beta += bb * bb
                                gamma += a * bb
                            }
                        }
                    }
                    if gamma == 0 { continue }
                    let scale = (alpha * beta).squareRoot()
                    if scale == 0 || abs(gamma) <= eps * scale { continue }
                    rotated = true
                    let zeta = (beta - alpha) / (2.0 * gamma)
                    let t: Double
                    if zeta >= 0 {
                        t = 1.0 / (zeta + (1.0 + zeta * zeta).squareRoot())
                    } else {
                        t = -1.0 / (-zeta + (1.0 + zeta * zeta).squareRoot())
                    }
                    let c = 1.0 / (1.0 + t * t).squareRoot()
                    let s = c * t
                    for k in 0..<m {
                        let a = w[p][k]
                        let bb = w[q][k]
                        w[p][k] = c * a - s * bb
                        w[q][k] = s * a + c * bb
                    }
                    for k in 0..<n {
                        let a = v[p][k]
                        let bb = v[q][k]
                        v[p][k] = c * a - s * bb
                        v[q][k] = s * a + c * bb
                    }
                }
            }
            if !rotated { break }
        }
        var singular = [Double](repeating: 0, count: n)
        var maxSingular = 0.0
        for i in 0..<n {
            var norm = 0.0
            for k in 0..<m { norm += w[i][k] * w[i][k] }
            norm = norm.squareRoot()
            singular[i] = norm
            if norm > maxSingular { maxSingular = norm }
        }
        let cutoff = eps * Double(max(m, n)) * maxSingular
        var coeffs = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let s = singular[i]
            if s <= cutoff { continue }
            var dot = 0.0
            for k in 0..<m { dot += w[i][k] * b[k] }
            let factor = dot / (s * s)
            if factor == 0 { continue }
            for j in 0..<n { coeffs[j] += v[i][j] * factor }
        }
        return coeffs
    }

    /// fit_flat_model on one channel plane (height x width float32).
    static func fit(plane: [Float], height: Int, width: Int,
                    degree: Int = 4, subsample: Int = 4,
                    robustIters: Int = 1, clipSigma: Double = 3.0) -> FlatModel {
        var rows: [[Double]] = []
        var z: [Double] = []
        let ys = stride(from: 0, to: height, by: subsample)
        let xs = Array(stride(from: 0, to: width, by: subsample))
        for y in ys {
            let yn = (Double(y) / Double(max(height - 1, 1))) * 2.0 - 1.0
            for x in xs {
                let xn = (Double(x) / Double(max(width - 1, 1))) * 2.0 - 1.0
                rows.append(designRow(xn: xn, yn: yn, degree: degree))
                z.append(Double(plane[y * width + x]))
            }
        }
        let m = z.count
        let n = (degree + 1) * (degree + 2) / 2
        var mask = [Bool](repeating: false, count: m)
        for i in 0..<m { mask[i] = z[i].isFinite && z[i] > 0 }
        var coeffs = [Double](repeating: 0, count: n)
        for _ in 0...robustIters {
            var activeRows: [[Double]] = []
            var activeZ: [Double] = []
            var active = [Int]()
            activeRows.reserveCapacity(m)
            activeZ.reserveCapacity(m)
            for i in 0..<m where mask[i] {
                activeRows.append(rows[i])
                activeZ.append(z[i])
                active.append(i)
            }
            if active.isEmpty {
                coeffs = [Double](repeating: 0, count: n)
                break
            }
            coeffs = leastSquares(activeRows, activeZ, columns: n)
            var resid = [Double](repeating: 0, count: m)
            for i in 0..<m {
                var dot = 0.0
                let row = rows[i]
                for k in 0..<n { dot += row[k] * coeffs[k] }
                resid[i] = z[i] - dot
            }
            var sum = 0.0
            for i in active { sum += resid[i] }
            let mean = sum / Double(active.count)
            var variance = 0.0
            for i in active {
                let d = resid[i] - mean
                variance += d * d
            }
            let s = (variance / Double(active.count)).squareRoot()
            if s <= 0 { break }
            let limit = clipSigma * s
            var newMask = [Bool](repeating: false, count: m)
            var newCount = 0
            for i in 0..<m where mask[i] && abs(resid[i]) < limit {
                newMask[i] = true
                newCount += 1
            }
            if newCount == active.count || newCount < n * 4 { break }
            mask = newMask
        }
        return FlatModel(coeffs: coeffs, degree: degree)
    }
}
