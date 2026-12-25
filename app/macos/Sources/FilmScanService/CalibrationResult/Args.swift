import Foundation

/// colorchecker_calibration.py analysis_argv: the
/// command-line arguments of one calibration run.
public enum CalibrationArgs {
    /// colorchecker_calibration_gui.analysis_argv.
    public static func analysisArgv(roll: String, choices: JSONObject) throws -> [String] {
        var args: [String] = [
            "--roll-dir", CalibrationRollPath.normalize(roll),
        ]
        guard let frame = choices["frame"] else { throw PythonValue.keyError("frame") }
        guard case .string(let frameText) = frame else {
            throw ServiceError.typeError(
                "expected str, bytes or os.PathLike object, not \(PythonValue.typeName(frame))")
        }
        args.append("--chart")
        args.append(CalibrationRollPath.normalize(frameText))
        for (name, flag) in [("stock", "--stock"), ("sensor", "--sensor")] {
            guard let value = choices[name] else { throw PythonValue.keyError(name) }
            args.append(flag)
            args.append(pythonString(value))
        }
        let paper = choices["paper"]
        let paperIsNone = paper == nil || paper!.isNull
        if let paper, !paper.isNull {
            args.append("--paper")
            args.append(pythonString(paper))
        }
        args.append("--corners")
        guard let cornersValue = choices["corners"] else { throw PythonValue.keyError("corners") }
        guard let corners = cornersValue.arrayValue else {
            throw ServiceError.typeError("'\(PythonValue.typeName(cornersValue))' object is not iterable")
        }
        for corner in corners {
            guard let pair = corner.arrayValue else {
                throw ServiceError.typeError("'\(PythonValue.typeName(corner))' object is not iterable")
            }
            if pair.count < 2 {
                throw ServiceError.typeError("not enough arguments for format string")
            }
            if pair.count > 2 {
                throw ServiceError.typeError("not all arguments converted during string formatting")
            }
            let x = try formatInt(pair[0])
            let y = try formatInt(pair[1])
            args.append("\(x),\(y)")
        }
        guard let light = choices["light"] else { throw PythonValue.keyError("light") }
        args.append("--light")
        args.append(pythonString(light))
        guard let window = choices["window"] else { throw PythonValue.keyError("window") }
        args.append("--window")
        args.append(pythonString(window))
        if (choices["method"] == .string("greys") || choices["method"] == .string("minilab"))
            && !paperIsNone {
            args.append("--method")
            args.append("greys")
        }
        if (choices["crosstalk"]?.isTruthy ?? false) && paperIsNone {
            args.append("--crosstalk")
        }
        return args
    }

    /// Python `"%d" % value`: truncates a float toward zero, bool is 0/1.
    private static func formatInt(_ value: JSONValue) throws -> String {
        switch value {
        case .int(let number):
            return String(number)
        case .bool(let flag):
            return flag ? "1" : "0"
        case .double(let number):
            if number.isNaN {
                throw ServiceError.value("cannot convert float NaN to integer")
            }
            if number.isInfinite {
                throw ServiceError("OverflowError", "cannot convert float infinity to integer")
            }
            if number >= -9.0e18 && number <= 9.0e18 {
                return String(Int(number))
            }
            return String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), number)
        default:
            throw ServiceError.typeError(
                "%d format: a real number is required, not \(PythonValue.typeName(value))")
        }
    }

    /// The analysis arguments plus --exclude and --out
    /// when the run excludes patches or targets a non-default output folder.
    public static func argv(
        roll: String, choices: JSONObject, exclude: [JSONValue] = [],
        outDir: String? = nil, home: String = Paths.homeDirectory()
    ) throws -> [String] {
        var args = try analysisArgv(roll: roll, choices: choices)
        if !exclude.isEmpty {
            args.append("--exclude")
            for value in exclude {
                args.append(pythonString(value))
            }
        }
        if !CalibrationSession.isDefaultOut(
            roll: roll, outDir: outDir, home: home) {
            args.append("--out")
            args.append(CalibrationRollPath.normalize(outDir ?? ""))
        }
        return args
    }
}
