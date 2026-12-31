import Accelerate
import Foundation

// The deprecated Accelerate entry points open the same libLAPACK/libBLAS
// symbols the new headers declare.
@_silgen_name("cblas_dgemm")
private func lapackDgemm(
    _ order: Int32, _ transA: Int32, _ transB: Int32,
    _ m: Int32, _ n: Int32, _ k: Int32, _ alpha: Double,
    _ a: UnsafePointer<Double>, _ lda: Int32,
    _ b: UnsafePointer<Double>, _ ldb: Int32, _ beta: Double,
    _ c: UnsafeMutablePointer<Double>, _ ldc: Int32
)

@_silgen_name("dgesv_")
private func lapackGesv(
    _ n: UnsafePointer<Int32>, _ nrhs: UnsafePointer<Int32>,
    _ a: UnsafeMutablePointer<Double>, _ lda: UnsafePointer<Int32>,
    _ ipiv: UnsafeMutablePointer<Int32>, _ b: UnsafeMutablePointer<Double>,
    _ ldb: UnsafePointer<Int32>, _ info: UnsafeMutablePointer<Int32>
)

@_silgen_name("dgesdd_")
private func lapackGesdd(
    _ jobz: UnsafePointer<CChar>, _ m: UnsafePointer<Int32>,
    _ n: UnsafePointer<Int32>, _ a: UnsafeMutablePointer<Double>,
    _ lda: UnsafePointer<Int32>, _ s: UnsafeMutablePointer<Double>,
    _ u: UnsafeMutablePointer<Double>, _ ldu: UnsafePointer<Int32>,
    _ vt: UnsafeMutablePointer<Double>, _ ldvt: UnsafePointer<Int32>,
    _ work: UnsafeMutablePointer<Double>, _ lwork: UnsafePointer<Int32>,
    _ iwork: UnsafeMutablePointer<Int32>, _ info: UnsafeMutablePointer<Int32>
)

private let cblasRowMajor: Int32 = 101      // CblasRowMajor
private let cblasNoTrans: Int32 = 111       // CblasNoTrans
private let cblasTrans: Int32 = 112         // CblasTrans

/// colorchecker_calibration.py:488 grid_homography through chart_model.py:363
/// dlt_homography, with the same LAPACK/BLAS calls as ScanCore's
/// Chart/Homography.cpp so the chart-check geometry matches Python's.
enum CalibrationHomography {
    /// chart_model.py:338 pairwise summation (numpy's pairwise_sum).
    private static func pairwiseSum(_ values: [Double], _ start: Int, _ count: Int) -> Double {
        if count < 8 {
            var sum = 0.0
            for index in 0..<count { sum += values[start + index] }
            return sum
        }
        if count <= 128 {
            var r = [Double](repeating: 0, count: 8)
            for index in 0..<8 { r[index] = values[start + index] }
            var index = 8
            while index < count - (count % 8) {
                for k in 0..<8 { r[k] += values[start + index + k] }
                index += 8
            }
            let sum = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]))
            var total = sum
            while index < count {
                total += values[start + index]
                index += 1
            }
            return total
        }
        var n2 = count / 2
        n2 -= n2 % 8
        return pairwiseSum(values, start, n2) + pairwiseSum(values, start + n2, count - n2)
    }

    private static func numpyMean(_ values: [Double]) -> Double {
        pairwiseSum(values, 0, values.count) / Double(values.count)
    }

    typealias Mat3 = [Double]   // row-major 9

    private static func normalise(_ points: [(Double, Double)]) -> Mat3 {
        let xs = points.map { $0.0 }
        let ys = points.map { $0.1 }
        let cx = numpyMean(xs)
        let cy = numpyMean(ys)
        let rs = points.map { sqrt(($0.0 - cx) * ($0.0 - cx) + ($0.1 - cy) * ($0.1 - cy)) }
        let meanR = numpyMean(rs)
        let s = sqrt(2.0) / meanR
        return [s, 0.0, -s * cx, 0.0, s, -s * cy, 0.0, 0.0, 1.0]
    }

    /// numpy `np.c_[pts, ones] @ H.T` through cblas_dgemm.
    private static func applyH(_ h: Mat3, _ points: [(Double, Double)]) -> [(Double, Double)] {
        let n = points.count
        if n == 0 { return [] }
        var p = [Double](repeating: 0, count: n * 3)
        for i in 0..<n {
            p[i * 3] = points[i].0
            p[i * 3 + 1] = points[i].1
            p[i * 3 + 2] = 1.0
        }
        var out = [Double](repeating: 0, count: n * 3)
        p.withUnsafeBufferPointer { pb in
            h.withUnsafeBufferPointer { hb in
                out.withUnsafeMutableBufferPointer { ob in
                    lapackDgemm(cblasRowMajor, cblasNoTrans, cblasTrans,
                                Int32(n), 3, 3, 1.0,
                                pb.baseAddress!, 3, hb.baseAddress!, 3, 0.0,
                                ob.baseAddress!, 3)
                }
            }
        }
        var result: [(Double, Double)] = []
        result.reserveCapacity(n)
        for i in 0..<n {
            result.append((out[i * 3] / out[i * 3 + 2], out[i * 3 + 1] / out[i * 3 + 2]))
        }
        return result
    }

    /// numpy.linalg.inv for a 3x3 matrix through dgesv.
    private static func invert3(_ h: Mat3) -> Mat3 {
        var a = [Double](repeating: 0, count: 9)   // column-major
        for i in 0..<3 {
            for j in 0..<3 { a[j * 3 + i] = h[i * 3 + j] }
        }
        var b: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
        var n: Int32 = 3
        var nrhs: Int32 = 3
        var lda: Int32 = 3
        var ldb: Int32 = 3
        var ipiv = [Int32](repeating: 0, count: 3)
        var info: Int32 = 0
        lapackGesv(&n, &nrhs, &a, &lda, &ipiv, &b, &ldb, &info)
        if info != 0 {
            return [Double](repeating: .nan, count: 9)
        }
        var inverse = [Double](repeating: 0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 { inverse[i * 3 + j] = b[j * 3 + i] }
        }
        return inverse
    }

    /// numpy.linalg.svd(A)[2][-1]: the last row of Vt through dgesdd.
    private static func lastRightSingular(_ matrix: [Double], rows m: Int) -> Mat3 {
        let n = 9
        if m <= 0 { return [Double](repeating: 0, count: 9) }
        var af = [Double](repeating: 0, count: m * n)   // column-major
        for i in 0..<m {
            for j in 0..<n {
                af[j * m + i] = matrix[i * n + j]
            }
        }
        var jobz: CChar = 65   // 'A'
        var mm: Int32 = Int32(m)
        var nn: Int32 = Int32(n)
        var lda: Int32 = Int32(max(1, m))
        var ldu: Int32 = Int32(max(1, m))
        var ldvt: Int32 = Int32(n)
        let minmn = min(m, n)
        var s = [Double](repeating: 0, count: minmn)
        var u = [Double](repeating: 0, count: m * max(1, m))
        var vt = [Double](repeating: 0, count: n * n)
        var workq = 0.0
        var lwork: Int32 = -1
        var iwork = [Int32](repeating: 0, count: max(1, 8 * minmn))
        var info: Int32 = 0
        lapackGesdd(&jobz, &mm, &nn, &af, &lda, &s, &u, &ldu, &vt, &ldvt,
                    &workq, &lwork, &iwork, &info)
        if info != 0 { return [Double](repeating: .nan, count: 9) }
        lwork = Int32(workq)
        var work = [Double](repeating: 0, count: max(1, Int(lwork)))
        lapackGesdd(&jobz, &mm, &nn, &af, &lda, &s, &u, &ldu, &vt, &ldvt,
                    &work, &lwork, &iwork, &info)
        if info != 0 { return [Double](repeating: .nan, count: 9) }
        var out = [Double](repeating: 0, count: 9)
        for k in 0..<n {
            out[k] = vt[k * n + 8]
        }
        return out
    }

    private static func multiply3(_ a: Mat3, _ b: Mat3, transposeB: Bool = false) -> Mat3 {
        var out = [Double](repeating: 0, count: 9)
        a.withUnsafeBufferPointer { ab in
            b.withUnsafeBufferPointer { bb in
                out.withUnsafeMutableBufferPointer { ob in
                    lapackDgemm(cblasRowMajor, cblasNoTrans,
                                transposeB ? cblasTrans : cblasNoTrans,
                                3, 3, 3, 1.0, ab.baseAddress!, 3,
                                bb.baseAddress!, 3, 0.0, ob.baseAddress!, 3)
                }
            }
        }
        return out
    }

    /// chart_model.py:363 dlt_homography (normalised DLT).
    static func dltHomography(src: [(Double, Double)], dst: [(Double, Double)]) -> Mat3 {
        let ts = normalise(src)
        let td = normalise(dst)
        let s = applyH(ts, src)
        let d = applyH(td, dst)
        let count = min(s.count, d.count)
        let m = 2 * count
        var a = [Double](repeating: 0, count: m * 9)
        for i in 0..<count {
            let x = s[i].0, y = s[i].1
            let u = d[i].0, v = d[i].1
            let r0 = (2 * i) * 9
            let r1 = r0 + 9
            a[r0 + 0] = -x; a[r0 + 1] = -y; a[r0 + 2] = -1.0
            a[r0 + 6] = u * x; a[r0 + 7] = u * y; a[r0 + 8] = u
            a[r1 + 3] = -x; a[r1 + 4] = -y; a[r1 + 5] = -1.0
            a[r1 + 6] = v * x; a[r1 + 7] = v * y; a[r1 + 8] = v
        }
        let vlast = lastRightSingular(a, rows: m)
        let invTd = invert3(td)
        let tmp = multiply3(invTd, vlast)
        let res = multiply3(tmp, ts)
        let w = res[8]
        var h = [Double](repeating: 0, count: 9)
        for i in 0..<9 { h[i] = res[i] / w }
        return h
    }

    /// colorchecker_calibration.py:488 grid_homography: corners are patches
    /// 1, 6, 19 and 24 as (x, y) in pixel centres.
    static func gridHomography(_ corners: [(Double, Double)]) -> [Double] {
        let grid: [(Double, Double)] = [(0.0, 0.0), (5.0, 0.0), (0.0, 3.0), (5.0, 3.0)]
        return dltHomography(src: grid, dst: corners)
    }
}
