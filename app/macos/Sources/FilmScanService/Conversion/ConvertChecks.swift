import CScanCore
import Foundation

/// raw_to_exr_personal.py's folder sequence checks, listings and exposure
/// checks.
enum ConvertChecks {
    static let rawExts = Cameras.rawExts
    static let tiffExts = Cameras.tiffExts

    static func decimalDigitString(_ scalar: Unicode.Scalar) -> String? {
        if scalar.value >= 0x30 && scalar.value <= 0x39 {
            return String(Character(scalar))
        }
        let props = scalar.properties
        if props.generalCategory == .decimalNumber,
           let value = props.numericValue, value >= 0, value <= 9,
           value == value.rounded(.towardZero) {
            return String(Int(value))
        }
        return nil
    }

    /// re.findall(r"\d+", stem): runs of Unicode decimal digits.
    static func digitRuns(_ text: String) -> [String] {
        var runs: [String] = []
        var current = ""
        for scalar in text.unicodeScalars {
            if let digit = decimalDigitString(scalar) {
                current += digit
            } else if !current.isEmpty {
                runs.append(current)
                current = ""
            }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    static func normalizeDigits(_ digits: String) -> String {
        let trimmed = digits.drop(while: { $0 == "0" })
        return trimmed.isEmpty ? "0" : String(trimmed)
    }

    static func compareNumericStrings(_ a: String, _ b: String) -> Int {
        let na = normalizeDigits(a)
        let nb = normalizeDigits(b)
        if na.count != nb.count { return na.count < nb.count ? -1 : 1 }
        if na == nb { return 0 }
        return ConversionDestination.pythonLess(na, nb) ? -1 : 1
    }

    /// sort_key: last number in the stem, then name.
    static func sortKey(_ path: String) -> (String, String) {
        let stem = ConvertPath.stem(path)
        let runs = digitRuns(stem)
        let number = runs.last.map(normalizeDigits) ?? "1000000000000000000"
        return (number, ConvertPath.name(path))
    }

    static func sortFiles(_ files: [String]) -> [String] {
        files.sorted { a, b in
            let ka = sortKey(a)
            let kb = sortKey(b)
            let cmp = compareNumericStrings(ka.0, kb.0)
            if cmp != 0 { return cmp < 0 }
            return ConversionDestination.pythonLess(ka.1, kb.1)
        }
    }

    /// raw_to_exr_personal.py:446 is_flat_frame (path or content match).
    static func isFlatFrame(_ path: String, flats: [String]) throws -> Bool {
        let resolvedPath = ConvertPath.resolved(path)
        for flat in flats {
            let expanded = ConvertPath.expanded(flat)
            let resolvedFlat = ConvertPath.resolved(expanded)
            if resolvedFlat == resolvedPath { return true }
            let flatSize = try ConvertFS.fileSize(resolvedFlat)
            let pathSize = try ConvertFS.fileSize(resolvedPath)
            if flatSize == pathSize {
                let a = try ConvertFS.sha256(resolvedFlat)
                let b = try ConvertFS.sha256(resolvedPath)
                if a == b { return true }
            }
        }
        return false
    }

    /// raw_to_exr_personal.py:461 list_scan_frames.
    static func listScanFrames(_ inDir: String, exts: [String],
                               flats: [String]? = nil) throws -> [String] {
        let entries = try ConvertFS.listDir(inDir)
        var files: [String] = []
        for name in entries {
            if name.hasPrefix(".") { continue }
            let suffix = ConvertPath.suffix(name).lowercased()
            if !exts.contains(suffix) { continue }
            let path = ConvertPath.join(inDir, name)
            if ConvertFS.isFile(path) { files.append(path) }
        }
        files = sortFiles(files)
        guard let flats = flats, !flats.isEmpty else { return files }
        var dropped: [String] = []
        for path in files {
            if try isFlatFrame(path, flats: flats) { dropped.append(path) }
        }
        return files.filter { !dropped.contains($0) }
    }

    static func lastThreeAsFlats(_ files: [String]) throws -> ([String], [String]) {
        if files.count < 6 {
            throw ConvertPy.systemExit(
                "Only \(files.count) frames: using the last three as flat frames "
                + "leaves fewer than one R, G, B triplet. Nothing written.")
        }
        return (Array(files.dropLast(3)), Array(files.suffix(3)))
    }

    /// raw_to_exr_personal.py:478 counter_stride.
    static func counterStride(_ counters: [Int]) -> Int {
        var steps: [Int] = []
        for i in 1..<counters.count where counters[i] > counters[i - 1] {
            steps.append(counters[i] - counters[i - 1])
        }
        if steps.isEmpty { return 1 }
        var counts: [Int: Int] = [:]
        for step in steps { counts[step, default: 0] += 1 }
        var best: Int?
        for (step, count) in counts {
            if let current = best {
                let currentCount = counts[current]!
                if count > currentCount || (count == currentCount && step < current) {
                    best = step
                }
            } else {
                best = step
            }
        }
        return best ?? 1
    }

    /// raw_to_exr_personal.py:494 counter_gaps.
    static func counterGaps(_ files: [String], _ counters: [Int]) -> (Int, [String], [String]) {
        let stride = counterStride(counters)
        var problems: [String] = []
        var gaps: [String] = []
        let letters = Array("RGB")
        for i in 1..<files.count {
            let prev = ConvertPath.name(files[i - 1])
            let cur = ConvertPath.name(files[i])
            let jump = counters[i] - counters[i - 1]
            if jump == stride { continue }
            if jump == 0 {
                problems.append("\(prev) and \(cur) share frame counter \(counters[i]): "
                                + "two files for one capture")
                continue
            }
            let whereText: String
            if i % 3 == 0 {
                whereText = "at a triplet boundary, before triplet \(i / 3 + 1)"
            } else {
                let before = String(letters[i % 3 - 1])
                let after = String(letters[i % 3])
                whereText = "inside triplet \(i / 3 + 1), between its \(before) and \(after) files"
            }
            let what: String
            if jump > 0 && jump % stride == 0 {
                let missing = jump / stride - 1
                what = "\(missing) capture(s) skipped"
            } else {
                what = "jump of \(jump) is not a multiple of the stride \(stride)"
            }
            gaps.append("\(what) between \(prev) and \(cur) "
                        + "(\(counters[i - 1]) -> \(counters[i])), \(whereText)")
        }
        return (stride, problems, gaps)
    }

    /// raw_to_exr_personal.py:524 check_sequence.
    static func checkSequence(_ files: [String],
                              printLog: (String) -> Void) throws -> Int {
        let groups = files.count / 3
        let leftover = files.count % 3
        if leftover != 0 {
            let tail = files.suffix(3).map { ConvertPath.name($0) }.joined(separator: ", ")
            throw ConvertPy.systemExit(
                "\(files.count) scan frames is not a whole number of R, G, B "
                + "triplets (\(leftover) left over). A capture is missing or a stray "
                + "file is present, and every triplet after it would merge the "
                + "wrong channels; nothing written. Last file(s) in the sequence: "
                + tail)
        }
        var allNumbers: [[String]] = []
        for path in files {
            let runs = digitRuns(ConvertPath.stem(path))
            if runs.isEmpty {
                allNumbers = []
                break
            }
            allNumbers.append(runs)
        }
        if allNumbers.isEmpty || files.count < 2 { return groups }
        var counters: [Int] = []
        for runs in allNumbers {
            let digits = runs.last ?? "0"
            counters.append((try? ConvertPy.parseIntText(digits)) ?? 0)
        }
        if Set(counters).count == 1 { return groups }
        let (stride, problems, gaps) = counterGaps(files, counters)
        if !problems.isEmpty {
            throw ConvertPy.systemExit(
                "Frame counters do not form an unbroken R, G, B sequence; nothing "
                + "written.\n  " + problems.joined(separator: "\n  "))
        }
        if !gaps.isEmpty {
            printLog("Warning: frame counters break the roll's stride of \(stride). "
                     + "Deleted captures leave the triplets aligned; captures that "
                     + "never landed would shift them. Confirm the R, G, B assignment "
                     + "listed below.\n  " + gaps.joined(separator: "\n  "))
        }
        return groups
    }

    /// raw_to_exr_personal.py:571 print_triplets.
    static func printTriplets(_ files: [String], groups: Int, flats: [String]?,
                              printLog: (String) -> Void) {
        var lines: [String] = []
        lines.append("  \(groups) triplet(s):")
        for i in 0..<groups {
            let r = ConvertPath.name(files[i * 3])
            let g = ConvertPath.name(files[i * 3 + 1])
            let b = ConvertPath.name(files[i * 3 + 2])
            lines.append("    [\(String(format: "%04d", i + 1))]  R=\(r)  G=\(g)  B=\(b)")
        }
        if let flats = flats, !flats.isEmpty {
            let names = flats.prefix(3).map { ConvertPath.name($0) }
            if names.count == 3 {
                lines.append("    [plain]  R=\(names[0])  G=\(names[1])  B=\(names[2])  "
                             + "(flat frames merged as plain.exr)")
            }
        }
        lines.append("")
        printLog(lines.joined(separator: "\n"))
    }

    /// raw_to_exr_personal.py:1380 print_long_frames.
    static func printLongFrames(_ files: [String], frames: Int, flats: [String]?,
                                printLog: (String) -> Void) {
        var lines: [String] = []
        lines.append("  \(frames) long-set frame(s):")
        for i in 0..<frames {
            let base = i * 6
            let r = ConvertPath.name(files[base])
            let g = ConvertPath.name(files[base + 1])
            let b = ConvertPath.name(files[base + 2])
            let lr = ConvertPath.name(files[base + 3])
            let lg = ConvertPath.name(files[base + 4])
            let lb = ConvertPath.name(files[base + 5])
            lines.append("    [\(String(format: "%04d", i + 1))]  R=\(r)  G=\(g)  B=\(b)")
            lines.append("            long R=\(lr)  G=\(lg)  B=\(lb)")
        }
        if let flats = flats, !flats.isEmpty {
            let names = flats.prefix(3).map { ConvertPath.name($0) }
            if names.count == 3 {
                lines.append("    [plain]  R=\(names[0])  G=\(names[1])  B=\(names[2])  "
                             + "(flat frames merged as plain.exr)")
            }
        }
        lines.append("")
        printLog(lines.joined(separator: "\n"))
    }

    /// raw_to_exr_personal.py:607 check_exposures_batch.
    static func checkExposuresBatch(_ files: [String], _ exifs: [String: ExifEntry],
                                    printLog: (String) -> Void) {
        var byChannel: [[(Double, JSONValue)]] = [[], [], []]
        for (i, path) in files.enumerated() {
            if let value = exifs[path]?.exposure, let number = ExifEntry.number(value) {
                let channel = i % 3
                if !byChannel[channel].contains(where: { $0.0 == number }) {
                    byChannel[channel].append((number, value))
                }
            }
        }
        let names = ["R", "G", "B"]
        for ch in 0..<3 where byChannel[ch].count > 1 {
            let values = byChannel[ch].sorted { $0.0 < $1.0 }.map { $0.1 }
            printLog("WARNING: \(names[ch])-lit frames have inconsistent exposures "
                     + "\(ConvertPy.repr(.array(values))) — density scale will drift mid-roll.")
        }
    }

    static let longPositions = ["R", "G", "B", "R long", "G long", "B long"]

    /// raw_to_exr_personal.py:1346 check_long_exposures.
    static func checkLongExposures(_ files: [String], _ exifs: [String: ExifEntry],
                                   printLog: (String) -> Void) throws {
        var byPos: [[(Double, JSONValue)]] = Array(repeating: [], count: 6)
        for (i, path) in files.enumerated() {
            if let value = exifs[path]?.exposure, let number = ExifEntry.number(value) {
                let pos = i % 6
                if !byPos[pos].contains(where: { $0.0 == number }) {
                    byPos[pos].append((number, value))
                }
            }
        }
        for pos in 0..<6 where byPos[pos].count > 1 {
            let values = byPos[pos].sorted { $0.0 < $1.0 }.map { $0.1 }
            printLog("WARNING: \(longPositions[pos]) frames have inconsistent exposures "
                     + "\(ConvertPy.repr(.array(values))) — density scale will drift mid-roll.")
        }
        var unknown = false
        var offset = 0
        while offset < files.count {
            for c in 0..<3 {
                let nPath = files[offset + c]
                let lPath = files[offset + 3 + c]
                let nExp = exifs[nPath]?.exposureValue
                let lExp = exifs[lPath]?.exposureValue
                if nExp == nil || lExp == nil {
                    unknown = true
                } else if lExp! <= 1.5 * nExp! {
                    let lValue = exifs[lPath]?.exposure ?? .null
                    let nValue = exifs[nPath]?.exposure ?? .null
                    throw ConvertPy.systemExit(
                        "\(ConvertPath.name(lPath)) (\(ConvertPy.str(lValue)) s) is not clearly "
                        + "longer than \(ConvertPath.name(nPath)) (\(ConvertPy.str(nValue)) s): "
                        + "long set is not longer than the normal set: sequence shifted or a "
                        + "long set is missing; nothing written.")
                }
            }
            offset += 6
        }
        if unknown {
            printLog("WARNING: an EXIF exposure is missing, so the long/normal order "
                     + "could not be verified.")
        }
    }

    /// raw_to_exr_personal.py:1335 check_long_tiffs.
    static func checkLongTiffs(_ files: [String]) throws {
        for path in files {
            if tiffExts.contains(ConvertPath.suffix(path).lowercased()) {
                throw ConvertPy.systemExit(
                    "\(ConvertPath.name(path)): TIFF input cannot take the long set, "
                    + "which needs raw clip semantics (1.0 = white level). Use the raw "
                    + "files or --no-long-set; nothing written.")
            }
        }
    }

    /// raw_to_exr_personal.py:1320 check_long_count.
    static func checkLongCount(_ files: [String]) throws -> Int {
        let frames = files.count / 6
        let leftover = files.count % 6
        if leftover != 0 {
            let tail = files.suffix(3).map { ConvertPath.name($0) }.joined(separator: ", ")
            throw ConvertPy.systemExit(
                "\(files.count) scan frames is not a whole number of long-set "
                + "frames (\(leftover) left over). Each frame needs a normal and a "
                + "long R, G, B set, six captures; a capture is missing or a stray "
                + "file is present, and every frame after it would merge the wrong "
                + "captures; nothing written. Last file(s) in the sequence: \(tail)")
        }
        return frames
    }
}
