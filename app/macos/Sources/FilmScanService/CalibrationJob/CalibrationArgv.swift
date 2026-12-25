import Foundation

/// The options of colorchecker_calibration.py:1086 analysis_main's argparse
/// parser after parsing.
struct CalibrationWorkerArgs {
    var rollDir: String = ""
    var chart: String = ""
    var stock: String = ""
    var sensor: String = ""
    var paper: String?
    var corners: [String] = []
    var window: Double = 0.45
    var exclude: [Int] = []
    var light: String = "daylight"
    var method: String = "chart"
    var gamma: Double?
    var gain: Double = 0.0
    var master: Double?
    var noLocus = false
    var crosstalk = false
    var out: String?
    var noRollPass = false
    var jobs: Int?
    var noBatchJac = false
    var previewOnly = false
}

/// What argparse writes before it exits: the usage block and the error line on
/// a parse error (exit code "2"), or the help text (-h, exit code "0").
struct CalibrationArgparseExit: Error {
    let lines: [String]
    let code: String
}

/// argparse for analysis_main's parser: option abbreviations, `--opt=value`,
/// nargs counts, type conversion, required options and the error wording.
enum CalibrationArgparse {
    static let prog = "calibrate_worker.py"

    private enum ValueType { case text, float, int }
    private enum Nargs { case flag, one, star, exact(Int) }

    private struct Option {
        let strings: [String]
        let nargs: Nargs
        let type: ValueType
        let choices: [String]
        let required: Bool
        let dest: String
        /// argparse _get_action_name for an option with one long string.
        var display: String { strings[strings.count - 1] }

        init(strings: [String], nargs: Nargs, type: ValueType, required: Bool, dest: String,
             choices: [String] = []) {
            self.strings = strings
            self.nargs = nargs
            self.type = type
            self.required = required
            self.dest = dest
            self.choices = choices
        }
    }

    // Add order (colorchecker_calibration.py:1087-1107); -h/--help first.
    private static let options: [Option] = [
        Option(strings: ["-h", "--help"], nargs: .flag, type: .text, required: false, dest: "help"),
        Option(strings: ["--roll-dir"], nargs: .one, type: .text, required: true, dest: "roll-dir"),
        Option(strings: ["--chart"], nargs: .one, type: .text, required: true, dest: "chart"),
        Option(strings: ["--stock"], nargs: .one, type: .text, required: true, dest: "stock"),
        Option(strings: ["--sensor"], nargs: .one, type: .text, required: true, dest: "sensor"),
        Option(strings: ["--paper"], nargs: .one, type: .text, required: false, dest: "paper"),
        Option(strings: ["--corners"], nargs: .exact(4), type: .text, required: true, dest: "corners"),
        Option(strings: ["--window"], nargs: .one, type: .float, required: false, dest: "window"),
        Option(strings: ["--exclude"], nargs: .star, type: .int, required: false, dest: "exclude"),
        Option(strings: ["--light"], nargs: .one, type: .text, required: false, dest: "light"),
        Option(strings: ["--method"], nargs: .one, type: .text, required: false, dest: "method",
               choices: ["chart", "greys"]),
        Option(strings: ["--gamma"], nargs: .one, type: .float, required: false, dest: "gamma"),
        Option(strings: ["--gain"], nargs: .one, type: .float, required: false, dest: "gain"),
        Option(strings: ["--master"], nargs: .one, type: .float, required: false, dest: "master"),
        Option(strings: ["--no-locus"], nargs: .flag, type: .text, required: false, dest: "no-locus"),
        Option(strings: ["--crosstalk"], nargs: .flag, type: .text, required: false, dest: "crosstalk"),
        Option(strings: ["--out"], nargs: .one, type: .text, required: false, dest: "out"),
        Option(strings: ["--no-roll-pass"], nargs: .flag, type: .text, required: false, dest: "no-roll-pass"),
        Option(strings: ["--jobs"], nargs: .one, type: .int, required: false, dest: "jobs"),
        Option(strings: ["--no-batch-jac"], nargs: .flag, type: .text, required: false, dest: "no-batch-jac"),
        Option(strings: ["--preview-only"], nargs: .flag, type: .text, required: false, dest: "preview-only"),
    ]

    private static let byOptionString: [String: Int] = {
        var map: [String: Int] = [:]
        for (index, option) in options.enumerated() {
            for string in option.strings { map[string] = index }
        }
        return map
    }()

    private struct OptionTuple {
        let option: Int?        // nil: an unknown optional
        let optionString: String
        let explicitArg: String?
    }

    private static let negativeNumber = try! NSRegularExpression(
        pattern: "^-\\d+$|^-\\d*\\.\\d+$")

    private static func isNegativeNumber(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        guard let first = scalars.first, first == "-" else { return false }
        var index = 1
        var digitsBefore = 0
        while index < scalars.count, scalars[index].value >= 0x30, scalars[index].value <= 0x39 {
            digitsBefore += 1
            index += 1
        }
        if index == scalars.count { return digitsBefore > 0 }
        guard scalars[index] == "." else { return false }
        index += 1
        var digitsAfter = 0
        while index < scalars.count, scalars[index].value >= 0x30, scalars[index].value <= 0x39 {
            digitsAfter += 1
            index += 1
        }
        return index == scalars.count && digitsAfter > 0
    }

    /// argparse _parse_optional: nil means the token is a positional argument.
    private static func parseOptional(_ arg: String) -> [OptionTuple]? {
        if arg.isEmpty { return nil }
        guard arg.hasPrefix("-") else { return nil }
        if let index = byOptionString[arg] {
            return [OptionTuple(option: index, optionString: arg, explicitArg: nil)]
        }
        if arg.count == 1 { return nil }
        let scalars = Array(arg.unicodeScalars)
        // Split at the first "=" when the option name before it is known.
        if let eq = scalars.firstIndex(of: "=") {
            let name = String(String.UnicodeScalarView(scalars[..<eq]))
            let explicit = String(String.UnicodeScalarView(scalars[(eq + 1)...]))
            if let index = byOptionString[name] {
                return [OptionTuple(option: index, optionString: name, explicitArg: explicit)]
            }
        }
        // _get_option_tuples
        var result: [OptionTuple] = []
        let doubleDash = scalars.count >= 2 && scalars[0] == "-" && scalars[1] == "-"
        if doubleDash {
            let eq = scalars.firstIndex(of: "=")
            let prefix = eq.map { String(String.UnicodeScalarView(scalars[..<$0])) } ?? arg
            let explicit = eq.map { String(String.UnicodeScalarView(scalars[($0 + 1)...])) }
            for (optionIndex, option) in options.enumerated() {
                for string in option.strings where string.hasPrefix(prefix) {
                    result.append(OptionTuple(option: optionIndex, optionString: string,
                                              explicitArg: explicit))
                }
            }
        } else {
            // Single-dash options concatenate with their argument (-hx).
            let eq = scalars.firstIndex(of: "=")
            let prefix = eq.map { String(String.UnicodeScalarView(scalars[..<$0])) } ?? arg
            let explicit = eq.map { String(String.UnicodeScalarView(scalars[($0 + 1)...])) }
            let shortPrefix = String(String.UnicodeScalarView(scalars.prefix(2)))
            let shortExplicit = String(String.UnicodeScalarView(scalars.dropFirst(2)))
            for (optionIndex, option) in options.enumerated() {
                for string in option.strings {
                    if string == shortPrefix {
                        result.append(OptionTuple(option: optionIndex, optionString: string,
                                                  explicitArg: shortExplicit))
                    } else if string.hasPrefix(prefix) {
                        result.append(OptionTuple(option: optionIndex, optionString: string,
                                                  explicitArg: explicit))
                    }
                }
            }
        }
        if !result.isEmpty { return result }
        if isNegativeNumber(arg) { return nil }
        if arg.contains(" ") { return nil }
        return [OptionTuple(option: nil, optionString: arg, explicitArg: nil)]
    }

    private enum NargsError: Error {
        case message(String)
    }

    /// argparse _match_argument against a pattern of 'A' (positional-looking
    /// tokens) and 'O' (option-looking tokens).
    private static func matchArgument(_ option: Option, pattern: [Character]) throws -> Int {
        switch option.nargs {
        case .flag:
            return 0
        case .one:
            if pattern.first == "A" { return 1 }
            throw NargsError.message("expected one argument")
        case .star:
            var count = 0
            while count < pattern.count, pattern[count] == "A" { count += 1 }
            return count
        case .exact(let wanted):
            var count = 0
            while count < pattern.count, count < wanted,
                  pattern[count] == "A" || pattern[count] == "O" {
                count += 1
            }
            if count < wanted {
                throw NargsError.message("expected \(wanted) arguments")
            }
            return wanted
        }
    }

    /// argparse parse_args; throws CalibrationArgparseExit with the lines
    /// argparse prints (usage block and error, or help) before exiting.
    static func parse(_ argv: [String], environment: [String: String] = ProcessInfo.processInfo.environment) throws -> CalibrationWorkerArgs {
        var pattern: [Character] = []
        var optionIndices: [Int: [OptionTuple]] = [:]
        var index = 0
        while index < argv.count {
            let token = argv[index]
            if token == "--" {
                pattern.append("-")
                index += 1
                while index < argv.count {
                    pattern.append("A")
                    index += 1
                }
                break
            }
            if let tuples = parseOptional(token) {
                optionIndices[index] = tuples
                pattern.append("O")
            } else {
                pattern.append("A")
            }
            index += 1
        }

        var args = CalibrationWorkerArgs()
        var seen = Set<Int>()
        var extras: [String] = []

        func fail(_ message: String) -> CalibrationArgparseExit {
            CalibrationArgparseExit(lines: errorLines(message, environment: environment), code: "2")
        }

        func convert(_ option: Option, _ raw: String) throws -> JSONValue {
            switch option.type {
            case .text:
                return .string(raw)
            case .float:
                guard let value = PyText.parseFloatString(raw) else {
                    throw NargsError.message(
                        "argument \(option.display): invalid float value: \(PyText.pythonReprString(raw))")
                }
                return .double(value)
            case .int:
                guard let value = parsePythonInt(raw) else {
                    throw NargsError.message(
                        "argument \(option.display): invalid int value: \(PyText.pythonReprString(raw))")
                }
                return .int(value)
            }
        }

        func takeAction(_ optionIndex: Int, _ rawValues: [String]) throws {
            let option = options[optionIndex]
            seen.insert(optionIndex)
            switch option.dest {
            case "help":
                throw helpExit(environment: environment)
            case "no-locus", "crosstalk", "no-roll-pass", "no-batch-jac", "preview-only":
                switch option.dest {
                case "no-locus": args.noLocus = true
                case "crosstalk": args.crosstalk = true
                case "no-roll-pass": args.noRollPass = true
                case "no-batch-jac": args.noBatchJac = true
                default: args.previewOnly = true
                }
            default:
                if option.dest == "exclude" {
                    var values: [Int] = []
                    for raw in rawValues {
                        let value = try convert(option, raw)
                        guard case .int(let number) = value else { continue }
                        values.append(number)
                    }
                    args.exclude = values
                    return
                }
                let value = try convert(option, rawValues.first ?? "")
                if !option.choices.isEmpty {
                    let raw = value.stringValue ?? ""
                    guard option.choices.contains(raw) else {
                        throw NargsError.message(
                            "argument \(option.display): invalid choice: \(PyText.pythonReprString(raw)) (choose from \(option.choices.joined(separator: ", ")))")
                    }
                }
                switch option.dest {
                case "roll-dir": args.rollDir = value.stringValue ?? ""
                case "chart": args.chart = value.stringValue ?? ""
                case "stock": args.stock = value.stringValue ?? ""
                case "sensor": args.sensor = value.stringValue ?? ""
                case "paper": args.paper = value.stringValue ?? ""
                case "corners": args.corners = rawValues
                case "window": args.window = value.doubleValue ?? 0
                case "light": args.light = value.stringValue ?? ""
                case "method": args.method = value.stringValue ?? "chart"
                case "gamma": args.gamma = value.doubleValue
                case "gain": args.gain = value.doubleValue ?? 0
                case "master": args.master = value.doubleValue ?? 0
                case "out": args.out = value.stringValue ?? ""
                case "jobs": args.jobs = value.intValue ?? 0
                default: break
                }
            }
        }

        var start = 0
        let sortedIndices = optionIndices.keys.sorted()
        let maxIndex = sortedIndices.last ?? -1
        do {
            while start <= maxIndex {
                let next = sortedIndices.first(where: { $0 >= start })!
                if start < next {
                    extras.append(contentsOf: argv[start..<next])
                    start = next
                }
                let tuples = optionIndices[start]!
                if tuples.count > 1 {
                    let matches = tuples.map { $0.optionString }.joined(separator: ", ")
                    throw fail("ambiguous option: \(argv[start]) could match \(matches)")
                }
                let tuple = tuples[0]
                guard let optionIndex = tuple.option else {
                    extras.append(argv[start])
                    start += 1
                    continue
                }
                let option = options[optionIndex]
                if let explicit = tuple.explicitArg {
                    let count: Int
                    do {
                        count = try matchArgument(option, pattern: ["A"])
                    } catch let error as NargsError {
                        if case .message(let text) = error {
                            throw fail("argument \(option.display): \(text)")
                        }
                        throw error
                    }
                    if count == 0 {
                        throw fail("argument \(option.display): ignored explicit argument \(PyText.pythonReprString(explicit))")
                    }
                    if count == 1 {
                        try takeAction(optionIndex, [explicit])
                        start += 1
                    } else {
                        throw fail("argument \(option.display): ignored explicit argument \(PyText.pythonReprString(explicit))")
                    }
                } else {
                    let selected = Array(pattern[(start + 1)...])
                    let count: Int
                    do {
                        count = try matchArgument(option, pattern: selected)
                    } catch let error as NargsError {
                        if case .message(let text) = error {
                            throw fail("argument \(option.display): \(text)")
                        }
                        throw error
                    }
                    let stop = start + 1 + count
                    try takeAction(optionIndex, Array(argv[(start + 1)..<stop]))
                    start = stop
                }
            }
        } catch let error as CalibrationArgparseExit {
            throw error
        } catch let error as NargsError {
            if case .message(let text) = error { throw fail(text) }
            throw error
        }
        if start < argv.count {
            extras.append(contentsOf: argv[start...])
        }

        var required: [String] = []
        for (index, option) in options.enumerated() where option.required && !seen.contains(index) {
            required.append(option.display)
        }
        if !required.isEmpty {
            throw fail("the following arguments are required: \(required.joined(separator: ", "))")
        }
        if !extras.isEmpty {
            throw fail("unrecognized arguments: \(extras.joined(separator: " "))")
        }
        return args
    }

    // MARK: - Error text and usage

    private static func errorLines(_ message: String, environment: [String: String]) -> [String] {
        var lines = usageLines(environment: environment)
        lines.append("\(prog): error: \(message)")
        return lines
    }

    /// shutil.get_terminal_size().columns: COLUMNS when a positive integer,
    /// else the terminal (a pipe here) falls back to 80.
    static func terminalColumns(environment: [String: String]) -> Int {
        if let text = environment["COLUMNS"], let value = Int(text), value > 0 {
            return value
        }
        return 80
    }

    private static let usageParts = [
        "[-h]", "--roll-dir", "ROLL_DIR", "--chart", "CHART", "--stock", "STOCK",
        "--sensor", "SENSOR", "[--paper PAPER]", "--corners", "X,Y", "X,Y", "X,Y",
        "X,Y", "[--window WINDOW]", "[--exclude [EXCLUDE ...]]", "[--light LIGHT]",
        "[--method {chart,greys}]", "[--gamma GAMMA]", "[--gain GAIN]",
        "[--master MASTER]", "[--no-locus]",
        "[--crosstalk]", "[--out OUT]", "[--no-roll-pass]", "[--jobs JOBS]",
        "[--no-batch-jac]", "[--preview-only]",
    ]

    /// HelpFormatter._format_usage wrapped at the terminal width (80 by
    /// default).
    static func usageLines(environment: [String: String]) -> [String] {
        // HelpFormatter.__init__: width = shutil.get_terminal_size().columns - 2.
        let width = terminalColumns(environment: environment) - 2
        let prefix = "usage: "
        let actionUsage = usageParts.joined(separator: " ")
        let usage = prog + " " + actionUsage
        if prefix.count + usage.count <= width {
            return [prefix + usage]
        }
        // get_lines([prog] + opt_parts, indent, prefix)
        let indentLength = prefix.count + prog.count + 1
        let indent = String(repeating: " ", count: indentLength)
        let parts = [prog] + usageParts
        var lines: [String] = []
        var line: [String] = []
        var lineLength = prefix.count - 1
        for part in parts {
            if lineLength + 1 + part.count > width && !line.isEmpty {
                lines.append(indent + line.joined(separator: " "))
                line = []
                lineLength = indentLength - 1
            }
            line.append(part)
            lineLength += part.count + 1
        }
        if !line.isEmpty {
            lines.append(indent + line.joined(separator: " "))
        }
        if !lines.isEmpty {
            lines[0] = String(lines[0].dropFirst(indentLength))
        }
        return [prefix + lines.joined(separator: "\n")]
            .flatMap { $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
    }

    // MARK: - Help

    private static func helpExit(environment: [String: String]) -> CalibrationArgparseExit {
        CalibrationArgparseExit(lines: helpLines(environment: environment), code: "0")
    }

    /// argparse's help text for analysis_main's parser (HelpFormatter).
    static func helpLines(environment: [String: String]) -> [String] {
        var lines = usageLines(environment: environment)
        lines.append("")
        lines.append("Fit DCTL controls to a ColorChecker frame (C-41 print route or ECN-2 ADX16")
        lines.append("route).")
        lines.append("")
        lines.append("options:")
        lines.append("  -h, --help            show this help message and exit")
        lines.append("  --roll-dir ROLL_DIR")
        lines.append("  --chart CHART         frame stem (e.g. 0015) or a path to the EXR")
        lines.append("  --stock STOCK         key of portra_stocks.STOCKS (C-41) or of")
        lines.append("                        v3_scene_engine.STOCKS (ECN-2: 50D, 250D, 200T, 500T)")
        lines.append("  --sensor SENSOR       folder name under builds/")
        lines.append("  --paper PAPER         print cube token, e.g. PortraEndura (C-41 stocks only,")
        lines.append("                        required there)")
        lines.append("  --corners X,Y X,Y X,Y X,Y")
        lines.append("                        EXR pixel centres of patch 1, 6, 19 and 24, in that")
        lines.append("                        order")
        lines.append("  --window WINDOW       window side as a fraction of the patch pitch")
        lines.append("  --exclude [EXCLUDE ...]")
        lines.append("                        1-based patch numbers left out of every fit")
        lines.append("  --light LIGHT         daylight, D:<CCT>, A or P:<CCT> (Planckian)")
        lines.append("  --method {chart,greys}")
        lines.append("                        C-41 stocks only. chart: the stage fits on all")
        lines.append("                        patches; greys: tone and balance from the greys,")
        lines.append("                        colours left alone")
        lines.append("  --gamma GAMMA         C-41 stocks only (default 1; greys method: the")
        lines.append("                        paper's, minilab tables 0.80)")
        lines.append("  --gain GAIN           C-41 stocks only")
        lines.append("  --master MASTER       Printer Lights Master density (ECN-2 stocks only,")
        lines.append("                        default 0)")
        lines.append("  --no-locus            Locus Stock Off (default: the roll's stock)")
        lines.append("  --crosstalk           ECN-2 only: add the EXPERIMENTAL Density Crosstalk")
        lines.append("                        ADX16 stages")
        lines.append("  --out OUT")
        lines.append("  --no-roll-pass")
        lines.append("  --jobs JOBS           worker processes (default: performance cores - 2,")
        lines.append("                        memory capped)")
        lines.append("  --no-batch-jac        scipy's internal 2-point Jacobian instead of the")
        lines.append("                        batched one")
        lines.append("  --preview-only        write chart_check.png and print the patch table")
        return lines
    }
}

extension CalibrationWorkerArgs {
    /// route_c41.default_gamma and analysis_main's gamma default: the Gamma
    /// the engine receives when --gamma is unset.
    func resolvedGamma(route: String) -> Double {
        if let gamma = gamma { return gamma }
        if route == "c41", method == "greys", let paper = paper,
           let value = CalibrationReportText.c41PaperGamma[paper] {
            return value
        }
        return 1.0
    }
}

/// Python int(text) for base 10: surrounding whitespace, a sign, decimal
/// digits with single underscores between digits.
func parsePythonInt(_ text: String) -> Int? {
    PythonValue.parsePythonInt(text)
}
