import Foundation

/// Text constants of analysis_main's report (colorchecker_calibration.py:109,
/// route_c41.py:77-86 and route_ecn2.py:84-86), extracted from the engine
/// sources by packaging/calibration_packs/report_text.py.
enum CalibrationText {
    static let lightNote = CalibrationReportText.lightNote
    static let c41Footnote = CalibrationReportText.c41Footnote
    static let c41SameMaster = CalibrationReportText.c41SameMaster
    static let c41Scope = CalibrationReportText.c41Scope

    static let ecn2Footnote = CalibrationReportText.ecn2Footnote
    static let ecn2SameMaster = CalibrationReportText.ecn2SameMaster
    static let ecn2Scope = CalibrationReportText.ecn2Scope

    /// analysis_main:114-118 rule_text, with LOO_MARGIN rendered by the extractor.
    static func ruleText(firstStage: String, lastStage: String) -> String {
        CalibrationHTMLFormat.substitute(
            CalibrationReportText.ruleTemplate, [firstStage, lastStage])
    }

    static func sameMaster(route: String) -> String {
        route == "c41" ? c41SameMaster : ecn2SameMaster
    }

    static func scope(route: String) -> String {
        route == "c41" ? c41Scope : ecn2Scope
    }

    static func footnote(route: String) -> String {
        route == "c41" ? c41Footnote : ecn2Footnote
    }
}

/// The data report.html is rendered from; reportHTML (CalibrationReportHTML.swift)
/// turns it into the page. The picture paths are resolved for reading.
public struct CalibrationReport {
    public let route: String
    public let outDir: String
    public let reportJSON: JSONObject
    public let engineOutput: JSONObject
    public let chartCheckPath: String
    public let rollFrames: [(name: String, before: String, after: String)]
    /// The colour matrix results of a C-41 run for report.html's node 3
    /// sections (report.json leaves them out).
    var matrices: [JSONValue] = []
    let project: String
    let base: String
}

/// Everything report.json and the files it names need
/// (colorchecker_calibration.py:1375-1397).
struct CalibrationReportInputs {
    let route: String
    let args: CalibrationWorkerArgs
    let output: JSONObject
    let rollPath: String
    let chartPath: String
    let outPath: String
    let jobs: Int
    let base: String
    let project: String
    let packRoot: String
    let rollMismatch: [JSONObject]
    let rollFrames: [(name: String, before: String, after: String)]
    /// Fitted node 2 Gamma and target Gamma of a C-41 run (output gamma /
    /// target_gamma; args defaults when absent).
    let fittedGamma: Double
    let targetGamma: Double
    let matrixFiles: [String]
    let environment: [String: String]
}

enum CalibrationReportBuilder {
    /// route_c41.Setup.inputs_record / route_ecn2.Ecn2Route.inputs_record.
    static func inputsRecord(_ inputs: CalibrationReportInputs) throws -> JSONObject {
        let args = inputs.args
        let corners = try cornersJSON(args.corners)
        var record = JSONObject()
        record["roll_dir"] = .string(inputs.rollPath)
        record["chart_file"] = .string(inputs.chartPath)
        if inputs.route == "ecn2" {
            record["route"] = .string("ecn2")
            record["stock"] = .string(args.stock)
            record["stock_name"] = .string(try ecn2DisplayName(inputs))
            record["sensor"] = .string(args.sensor)
            record["corners"] = .array(corners)
            record["window"] = jsonNumber(args.window)
            record["exclude"] = .array(args.exclude.map { .int($0) })
            record["light"] = .string(args.light)
            let controls = try CalibrationControlTable.load(
                path: CalibrationEnv.pyJoin([
                    inputs.project, "dctl", "output", "Printer Lights ADX.dctl",
                ]), base: inputs.base)
            guard let exposureControl = controls["exposure"],
                  let greyControl = controls["greylift"] else {
                throw ServiceError.runtime("Printer Lights ADX.dctl: missing exposure or grey lift control")
            }
            record["exposure"] = jsonNumber(args.exposure ?? exposureControl.defaultValue)
            let greyIndex = Int(greyControl.defaultValue)
            var greyIdent = greyIndex < greyControl.ids.count ? greyControl.ids[greyIndex] : ""
            if let raw = args.greyLift { greyIdent = "GL_" + raw.uppercased() }
            guard let greyLiftIndex = greyControl.ids.firstIndex(of: greyIdent),
                  greyLiftIndex < greyControl.labels.count else {
                throw ServiceError.runtime("Grey Lift \(greyIdent) absent from Printer Lights ADX.dctl")
            }
            record["grey_lift"] = .string(greyControl.labels[greyLiftIndex])
            record["locus"] = .bool(!args.noLocus)
            record["jobs"] = .int(inputs.jobs)
            record["batch_jacobian"] = .bool(!args.noBatchJac)
            if args.crosstalk {
                let info = try CalibrationCrosstalk.parse(
                    project: inputs.project, stock: args.stock, base: inputs.base)
                record["crosstalk"] = .bool(true)
                record["crosstalk_node"] = .string(CalibrationCrosstalk.node)
                record["crosstalk_chain"] = .string(CalibrationCrosstalk.chain)
                record["crosstalk_stock"] = .string(info.label)
                record["hold_neutral"] = .bool(false)
                record["crosstalk_pivot_apd"] = .array(info.pivot.map { jsonNumber($0) })
                record["crosstalk_neutral_direction"] = .array(info.neutral.map { jsonNumber($0) })
                record["crosstalk_sn"] = .array(info.sn.map { row in
                    .array(row.map { jsonNumber($0) })
                })
                record["layer_basis"] = .string(CalibrationCrosstalk.layerBasis)
            }
        } else {
            record["stock"] = .string(args.stock)
            record["sensor"] = .string(args.sensor)
            record["paper"] = args.paper.map { .string($0) } ?? .null
            record["corners"] = .array(corners)
            record["window"] = jsonNumber(args.window)
            record["exclude"] = .array(args.exclude.map { .int($0) })
            record["light"] = .string(args.light)
            record["gamma"] = jsonNumber(inputs.fittedGamma)
            record["gain"] = jsonNumber(args.gain)
            record["locus"] = .bool(!args.noLocus)
            record["jobs"] = .int(inputs.jobs)
            record["batch_jacobian"] = .bool(!args.noBatchJac)
            record["pivot"] = .double(0.22)
            record["literal_pow"] = .bool(false)
            record["hold_neutral"] = .bool(false)
            record["route"] = .string("c41")
            record["method"] = .string("greys")
            if inputs.fittedGamma != inputs.targetGamma {
                record["target_gamma"] = jsonNumber(inputs.targetGamma)
            }
        }
        return record
    }

    /// setup.files() with sha256: the shipped cubes and DCTLs of the route.
    static func filesRecord(_ inputs: CalibrationReportInputs) throws -> JSONObject {
        let args = inputs.args
        let project = inputs.project
        var entries: [(String, String)] = []
        if inputs.route == "ecn2" {
            entries.append((
                "adx16_cube",
                CalibrationEnv.pyJoin([project, "builds", args.sensor, "ecn2", "Vision3 to ADX16.cube"])))
            entries.append((
                "printer_lights_dctl",
                CalibrationEnv.pyJoin([project, "dctl", "output", "Printer Lights ADX.dctl"])))
            if args.crosstalk {
                entries.append((
                    "density_crosstalk_adx16_dctl",
                    CalibrationEnv.pyJoin([project, "dctl", "experimental", "Density Crosstalk ADX16.dctl"])))
            }
        } else {
            let prefix = try c41CubePrefix(inputs)
            entries.append((
                "status_m_cube",
                CalibrationEnv.pyJoin([
                    project, "builds", args.sensor, "c41", prefix + "_StatusM.cube",
                ])))
            entries.append((
                "print_cube",
                CalibrationEnv.pyJoin([
                    project, "builds", "print", "DisplayP3",
                    prefix + "_" + (args.paper ?? "") + "_DisplayP3.cube",
                ])))
            entries.append((
                "density_crosstalk_dctl",
                CalibrationEnv.pyJoin([project, "dctl", "output", "Density Crosstalk.dctl"])))
            entries.append((
                "print_adjustment_dctl",
                CalibrationEnv.pyJoin([project, "dctl", "output", "Print Adjustment.dctl"])))
        }
        var record = JSONObject()
        for (key, path) in entries {
            let digest = try CalibrationEnv.sha256FileHex(
                CalibrationEnv.accessPath(path, base: inputs.base))
            var entry = JSONObject()
            entry["path"] = .string(path)
            entry["sha256"] = .string(digest)
            record[key] = .object(entry)
        }
        return record
    }

    /// analysis_main:1396 report.json: json.dumps(rj, indent=1) of the ordered
    /// Python dictionary.
    static func reportJSONObject(_ inputs: CalibrationReportInputs) throws -> JSONObject {
        let output = inputs.output
        var rj = JSONObject()
        rj["recommended"] = output["recommended"] ?? .null
        rj["stages"] = output["stages"] ?? .null
        rj["patches"] = output["patches"] ?? .null
        rj["inputs"] = .object(try inputsRecord(inputs))
        rj["light"] = output["light"] ?? .null
        rj["roll_anchor"] = output["roll_anchor"] ?? .null
        rj["generated"] = .string(CalibrationEnv.generatedTimestamp())
        rj["git_revision"] = CalibrationEnv.gitRevision(
            root: inputs.project, buildInfo: CalibrationEnv.buildInfo(root: inputs.project))
        rj["settings"] = output["settings"] ?? .null
        rj["bracket"] = output["bracket"] ?? .null
        rj["alternatives"] = output["alternatives"] ?? .null
        rj["flags"] = output["flags"] ?? .null
        rj["compiled_check"] = output["compiled_check"] ?? .null
        let stages = output["stages"]?.arrayValue ?? []
        if inputs.route == "c41" {
            rj["rule"] = .string(CalibrationReportText.c41GreysRule)
        } else {
            let first = stages.first?["name"]?.stringValue ?? ""
            let last = stages.last?["name"]?.stringValue ?? ""
            rj["rule"] = .string(CalibrationText.ruleText(firstStage: first, lastStage: last))
        }
        rj["roll_mismatch"] = .array(inputs.rollMismatch.map { .object($0) })
        rj["files"] = .object(try filesRecord(inputs))
        rj["exposure_central"] = output["exposure_central"] ?? .null
        rj["same_master_statement"] = .string(CalibrationText.sameMaster(route: inputs.route))
        rj["scope"] = .string(CalibrationText.scope(route: inputs.route))
        rj["held_out_note"] = .string(CalibrationText.footnote(route: inputs.route))
        rj["light_note"] = .string(CalibrationText.lightNote)
        rj["roll_frame_files"] = .array(
            inputs.rollFrames.flatMap { [.string($0.before), .string($0.after)] })
        if let extra = output["extra"]?.objectValue {
            extra.forEachPair { key, value, _ in
                rj[key] = value
            }
        }
        if inputs.route == "c41" {
            rj["matrix_files"] = .array(inputs.matrixFiles.map { .string($0) })
        }
        return rj
    }

    /// Python json.dumps(..., indent=1) text, UTF-8 without a trailing newline.
    static func reportJSONText(_ rj: JSONObject) -> String {
        JSONCodec.encode(.object(rj), pretty: true, indent: 1, ensureASCII: true)
    }

    /// The route's cube name prefix from the C-41 setup pack manifest
    /// (calib_setup_pack.py route.prefix).
    private static func c41CubePrefix(_ inputs: CalibrationReportInputs) throws -> String {
        let rel = inputs.args.sensor + "/" + inputs.args.stock + "/setup"
        let folder = CalibrationEnv.findPackDir(
            inputs.packRoot, [rel], format: "filmscan.calib.setup", base: inputs.base)
        let manifestPath = CalibrationEnv.accessPath(
            PyFile.join(folder, "manifest.json"), base: inputs.base)
        guard let manifest = PyFile.readJSONObject(manifestPath),
              let route = manifest["route"]?.objectValue,
              let prefix = route["prefix"]?.stringValue else {
            throw ServiceError.runtime("calibration pack manifest has no route prefix: \(folder)")
        }
        return prefix
    }

    /// ECN-2 stock display name from its pack manifest (route_ecn2.py:326
    /// v3.STOCKS[stock]["display_name"], recorded by calib_ecn2_pack.py).
    private static func ecn2DisplayName(_ inputs: CalibrationReportInputs) throws -> String {
        let rel = inputs.args.sensor + "/ecn2/" + inputs.args.stock
        let folder = CalibrationEnv.findPackDir(
            inputs.packRoot, [rel], format: "filmscan.calib.ecn2", base: inputs.base)
        let manifestPath = CalibrationEnv.accessPath(
            PyFile.join(folder, "manifest.json"), base: inputs.base)
        guard let manifest = PyFile.readJSONObject(manifestPath),
              let name = manifest["display_name"]?.stringValue else {
            throw ServiceError.runtime("ecn2 pack manifest has no display_name: \(folder)")
        }
        return name
    }

    /// colorchecker_calibration.py:1056 parse_corners: float pairs from
    /// "X,Y" strings.
    static func cornersJSON(_ tokens: [String]) throws -> [JSONValue] {
        var out: [JSONValue] = []
        for token in tokens {
            let parts = token.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let x = PyText.parseFloatString(String(parts[0])),
                  let y = PyText.parseFloatString(String(parts[1])) else {
                throw ServiceError("SystemExit", "ABORT: corner \(PyText.pythonReprString(token)) is not X,Y")
            }
            out.append(.array([jsonNumber(x), jsonNumber(y)]))
        }
        return out
    }

    static func jsonNumber(_ value: Double) -> JSONValue {
        value.isFinite ? .double(value) : .null
    }
}
