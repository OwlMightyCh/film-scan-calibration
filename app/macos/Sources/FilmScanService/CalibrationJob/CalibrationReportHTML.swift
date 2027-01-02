import Foundation

/// The calibration report page (colorchecker_calibration.py:971 build_html and
/// the report fragments of route_c41.py and route_ecn2.py). Every byte matches
/// the engine's page from the same report data.
enum CalibrationReportPage {
    static func build(_ report: CalibrationReport) throws -> String {
        let route = report.route
        let R = report.reportJSON
        let inputs = R["inputs"]?.objectValue ?? JSONObject()
        let rec = R["recommended"]?.objectValue ?? JSONObject()
        let recName = rec["name"]?.stringValue ?? ""
        let stages = R["stages"]?.arrayValue ?? []
        let light = R["light"]?.objectValue ?? JSONObject()
        let settings = R["settings"]?.objectValue ?? JSONObject()
        let bracket = R["bracket"]?.objectValue ?? JSONObject()
        let crosstalk = route == "ecn2" && PythonValue.truthy(inputs["crosstalk"])
        let ctl = try controls(route: route, crosstalk: crosstalk, project: report.project,
                               base: report.base)
        let title = pageTitle(route: route, inputs: inputs)
        let footnote = route == "c41" ? CalibrationReportText.c41Footnote
            : CalibrationReportText.ecn2Footnote
        let sameMaster = route == "c41" ? CalibrationReportText.c41SameMaster
            : CalibrationReportText.ecn2SameMaster
        let scope = route == "c41" ? CalibrationReportText.c41Scope : CalibrationReportText.ecn2Scope
        let rollText = route == "c41" ? CalibrationReportText.c41RollText
            : CalibrationReportText.ecn2RollText

        var h: [String] = []
        h.append("<!doctype html><html lang='en'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width,initial-scale=1'>")
        h.append("<title>\(F.escape(title))</title><style>\(CalibrationReportText.css)</style></head><body>")
        h.append("<h1>\(F.escape(title))</h1>")

        var itemRows = inputRows(route: route, R: R, inputs: inputs, light: light, ctl: ctl,
                                 crosstalk: crosstalk)
        itemRows.append(("Jobs", PythonValue.str(inputs["jobs"])))
        itemRows.append(("Roll anchor", PythonValue.str(R["roll_anchor"])))
        itemRows.append(("Generated", PythonValue.str(R["generated"])))
        if let revision = R["git_revision"], PythonValue.truthy(revision) {
            itemRows.append(("Git revision", PythonValue.str(revision)))
        } else {
            itemRows.append(("Git revision", "unavailable"))
        }
        h.append(F.table(["Item", "Value"], itemRows.map { [.text($0.0), .text($0.1)] }))

        h.append("<h2>Settings to enter</h2>" + recLine(route: route, rec: rec, crosstalk: crosstalk))
        if recName == "S0" {
            h.append("<p><b>\(CalibrationReportText.noGain).</b> The tables show the defaults.</p>")
        }
        h.append(contentsOf: settingsHTML(route: route, R: R, inputs: inputs, settings: settings,
                                          ctl: ctl, crosstalk: crosstalk,
                                          matrices: report.matrices))
        h.append("<p>\(F.escape(scope))</p>")
        h.append("<p>\(F.escape(sameMaster))</p>")

        h.append("<h2>Stage comparison</h2>")
        h.append(stageComparison(route: route, stages: stages, recName: recName, ctl: ctl,
                                 crosstalk: crosstalk))
        h.append("<p class='mut'>\(F.escape(footnote))</p>")
        h.append(F.substitute(CalibrationReportText.ruleLine, [
            F.escape(PythonValue.str(R["rule"])),
        ]))

        h.append("<h2>Settings of every stage</h2>")
        h.append(stageSettings(route: route, stages: stages, ctl: ctl, crosstalk: crosstalk))
        h.append("<h2>Per patch</h2>")
        h.append(patchTable(route: route, patches: R["patches"]?.arrayValue ?? [], recName: recName))
        h.append("<p class='mut'>\(F.escape(sameMaster))</p>")

        h.append(F.format(CalibrationReportText.lightSensitivityNote, [
            .raw("\(bracket["cases"]?.arrayValue?.count ?? 0)"),
            .text(F.escape(light["central"]?.stringValue ?? "")),
        ]))
        let cases = bracket["cases"]?.arrayValue ?? []
        var caseRows: [[F.Cell]] = []
        for item in cases {
            let c = item.objectValue ?? JSONObject()
            let usable = c["usable"] != nil ? PythonValue.str(c["usable"]) : "-"
            let error = PythonValue.truthy(c["error"]) ? PythonValue.str(c["error"]) : ""
            caseRows.append([.text(PythonValue.str(c["case"])), .text(F.f2(c["exposure"], digits: 3)),
                             .text(usable), .text(error)])
        }
        h.append(F.table(["Case", "Exposure solved (log10)", "Usable patches", "Error"], caseRows))
        var sliderRows: [[F.Cell]] = []
        if let sliders = bracket["recommended_sliders"]?.objectValue {
            for (name, value) in sliders.pairs {
                let v = value.objectValue ?? JSONObject()
                sliderRows.append([
                    .text(F.setupLabel(ctl, name)),
                    .text(F.fval(ctl, name, v["central"])),
                    .text(F.fval(ctl, name, v["min"])),
                    .text(F.fval(ctl, name, v["max"])),
                    .text(F.f2(v["spread"], digits: 3)),
                ])
            }
        }
        h.append(F.table(["Slider (\(recName))", "Central", "Min", "Max", "Spread"], sliderRows))
        h.append(F.format(CalibrationReportText.commonSetNote,
                           [.raw(PythonValue.str(bracket["common_set_size"]))]))
        if let rangeValue = bracket["in_sample_mean_range"], !rangeValue.isNull,
           let rangeObject = rangeValue.objectValue {
            var rangeRows: [[F.Cell]] = []
            for (stage, value) in rangeObject.pairs {
                let v = value.objectValue ?? JSONObject()
                rangeRows.append([.text(stage), .text(F.f2(v["min"])), .text(F.f2(v["max"]))])
            }
            h.append(F.table(["Stage", "In-sample mean dE on the common set, min", "max"], rangeRows))
        } else {
            h.append(CalibrationReportText.rangeSuppressedNote)
        }
        if let outside = bracket["target_outside"], !outside.isNull {
            h.append(F.format(CalibrationReportText.targetOutsideNote,
                               [.raw(PythonValue.str(outside))]))
        }
        h.append("<p>\(F.escape(CalibrationReportText.lightNote))</p>")

        if let alternatives = R["alternatives"]?.arrayValue, !alternatives.isEmpty {
            h.append(F.substitute(CalibrationReportText.alternativesNote, [F.escape(recName)]))
            var altRows: [[F.Cell]] = []
            for item in alternatives {
                let a = item.objectValue ?? JSONObject()
                var row = alternativesCells(route: route, ctl: ctl, row: a)
                if let shift = a["shift"]?.objectValue, !shift.isEmpty {
                    row.append(shift.pairs.map { index, value in
                        "\(F.setupLabel(ctl, index)) " + String(format: "%+.3f", PythonValue.floatOrNil(value) ?? 0)
                    }.joined(separator: ", "))
                } else {
                    row.append("-")
                }
                altRows.append(F.textCells(row))
            }
            h.append(F.table(["Group", "Alternative", "Target max dE2000 (patch)", "Largest control shift", "Control shifts"], altRows))
        }

        h.append("<h2>Flags</h2>")
        if let flags = R["flags"]?.arrayValue, !flags.isEmpty {
            let rows = flags.map { item -> [F.Cell] in
                let f = item.objectValue ?? JSONObject()
                return [.text(PythonValue.str(f["flag"])), .text(PythonValue.str(f["where"])),
                        .text(PythonValue.str(f["detail"]))]
            }
            h.append(F.table(["Flag", "Where", "Detail"], rows))
        } else {
            h.append("<p>none</p>")
        }
        let compiledCheck = R["compiled_check"]?.objectValue ?? JSONObject()
        h.append("<h2>Compiled check</h2><p>\(F.escape(PythonValue.str(compiledCheck["text"])))</p>")

        let caveatList = CalibrationResultReader.caveatList(
            route: route == "c41" ? "c41" : "ecn2", crosstalk: crosstalk,
            c41: CalibrationReportText.c41Caveats,
            ecn2: CalibrationReportText.ecn2Caveats,
            xt: CalibrationReportText.ecn2XtCaveats)
        h.append("<h2>Caveats</h2><ul>" + caveatList.map { "<li>\(F.escape($0))</li>" }.joined() + "</ul>")

        h.append("<h2>Chart check</h2>")
        if route == "ecn2" {
            h.append("<p class='mut'>\(F.escape(CalibrationReportText.ecn2PreviewNote))</p>")
        }
        let chartURI = try Imaging.pngDataURI(path: report.chartCheckPath)
        h.append("<img alt='chart check' src='\(chartURI)'>")

        if !report.rollFrames.isEmpty {
            h.append("<h2>Roll frames (before | after)</h2><p class='mut'>\(rollText)</p>")
            var mm: [(String, [String])] = []
            for item in R["roll_mismatch"]?.arrayValue ?? [] {
                guard let m = item.objectValue else { continue }
                let keys = (m["keys"]?.arrayValue ?? []).map { PythonValue.str($0) }
                mm.append((PythonValue.str(m["frame"]), keys))
            }
            var mmByName: [String: [String]] = [:]
            for entry in mm { mmByName[entry.0] = entry.1 }
            if !mm.isEmpty {
                let text = mm.map { "\($0.0) (\($0.1.joined(separator: ", ")))" }
                    .joined(separator: "; ")
                h.append(F.format(CalibrationReportText.rollMismatchManyNote, [
                    .raw("\(mm.count)"), .text(F.escape(text)),
                ]))
            }
            let embedWidth = CalibrationReportText.embedWidth
            for frame in report.rollFrames {
                let before = try Imaging.pngDataURI(path: frame.before, width: embedWidth)
                let after = try Imaging.pngDataURI(path: frame.after, width: embedWidth)
                let detail: String
                if let keys = mmByName[frame.name] {
                    detail = F.substitute(CalibrationReportText.rollMismatchOneNote, [
                        F.escape(keys.joined(separator: ", ")),
                    ])
                } else {
                    detail = ""
                }
                h.append("<h3>\(F.escape(frame.name))</h3>\(detail)<div class='pair'><img alt='before' src='\(before)'><img alt='after' src='\(after)'></div>")
            }
        }
        h.append("</body></html>")
        return h.joined(separator: "\n")
    }

    private typealias F = CalibrationHTMLFormat

    // MARK: - Route data

    private static func controls(route: String, crosstalk: Bool, project: String, base: String) throws
        -> CalibrationControlTable {
        func path(_ parts: String...) -> String {
            CalibrationEnv.pyJoin([project] + parts)
        }
        if route == "c41" {
            let xt = try CalibrationControlTable.load(
                path: path("dctl", "output", "Density Crosstalk.dctl"), base: base)
            let pa = try CalibrationControlTable.load(
                path: path("dctl", "output", "Print Adjustment.dctl"), base: base)
            return xt.merging(pa)
        }
        let pl = try CalibrationControlTable.load(
            path: path("dctl", "output", "Printer Lights ADX.dctl"), base: base)
        guard crosstalk else { return pl }
        let xt = try CalibrationControlTable.load(
            path: path("dctl", "experimental", "Density Crosstalk ADX16.dctl"), base: base)
        var extra = CalibrationControlTable()
        for name in CalibrationReportText.ecn2Diag + CalibrationReportText.ecn2Offd {
            if let control = xt[name] { extra.add(name, control) }
        }
        return pl.merging(extra)
    }

    private static func pageTitle(route: String, inputs: JSONObject) -> String {
        let stock = route == "c41" ? PythonValue.str(inputs["stock"]) : PythonValue.str(inputs["stock_name"])
        return "ColorChecker calibration (experimental model matching): \(stock)"
    }

    private static func inputRows(
        route: String, R: JSONObject, inputs: JSONObject, light: JSONObject,
        ctl: CalibrationControlTable, crosstalk: Bool
    ) -> [(String, String)] {
        var rows: [(String, String)] = []
        let lightText = "\(PythonValue.str(light["label"])), central \(PythonValue.str(light["central"]))"
        if route == "c41" {
            rows.append(("Roll", PythonValue.str(inputs["roll_dir"])))
            rows.append(("Chart frame", PythonValue.str(inputs["chart_file"])))
            rows.append(("Stock", PythonValue.str(inputs["stock"])))
            rows.append(("Sensor", PythonValue.str(inputs["sensor"])))
            rows.append(("Paper", PythonValue.str(inputs["paper"])))
            rows.append(("Light set", lightText))
            let locusStock: String
            if let pa = R["settings"]?.objectValue?["print_adjustment"]?.objectValue,
               let value = pa["Locus Stock"] {
                locusStock = PythonValue.str(value)
            } else {
                locusStock = ""
            }
            rows.append(("Node 2 master", "Gamma \(F.f2(inputs["gamma"])), Gain \(F.f2(inputs["gain"], digits: 3)), Locus Stock \(locusStock)"))
            if let uv = R["uv_omitted_weight"]?.objectValue, !uv.isEmpty {
                let text = uv.pairs.map { "\($0.0) " + String(format: "%.2f%%", 100 * (PythonValue.floatOrNil($0.1) ?? 0)) }
                    .joined(separator: ", ")
                rows.append(("Layer exposure below 380 nm left out (central light, flat reflector)", text))
            }
            if let ir = R["ir_omitted_weight"]?.objectValue, !ir.isEmpty {
                let text = ir.pairs.map { "\($0.0) " + String(format: "%.2f%%", 100 * (PythonValue.floatOrNil($0.1) ?? 0)) }
                    .joined(separator: ", ")
                rows.append(("Layer exposure above 700 nm left out (central light, flat reflector)", text))
            }
            if let bands = R["unmeasured_band"]?.objectValue {
                for (layer, value) in bands.pairs {
                    rows.append(("Untraced band, \(layer) layer (chosen prior)",
                                 bandText(value.objectValue ?? JSONObject())))
                }
            }
            return rows
        }
        rows.append(("Route", CalibrationReportText.ecn2RouteLabel))
        rows.append(("Roll", PythonValue.str(inputs["roll_dir"])))
        rows.append(("Chart frame", PythonValue.str(inputs["chart_file"])))
        rows.append(("Stock", PythonValue.str(inputs["stock_name"])))
        rows.append(("Sensor", PythonValue.str(inputs["sensor"])))
        rows.append(("Light set", lightText))
        let locusLabel = locusStockLabel(inputs: inputs, ctl: ctl)
        rows.append(("Printer Lights settings held",
                     "Exposure \(F.f2(inputs["exposure"], digits: 2)), Grey Lift \(PythonValue.str(inputs["grey_lift"])), Locus Stock \(locusLabel)"))
        if crosstalk {
            let stock = PythonValue.str(inputs["crosstalk_stock"])
            rows.append((CalibrationReportText.ecn2XtNode,
                         "Stock \(stock), Hold Neutral Off, Layer Basis per stage; chain \(CalibrationReportText.ecn2XtChain)"))
        }
        rows.append(("N5 exposure relative to the model's mid-grey (stops)",
                     F.f2(R["n5_exposure_stops"], digits: 2)))
        if let uv = R["uv_omitted_weight"]?.objectValue {
            let text = uv.pairs.map { key, value in
                if value.isNull { return "\(key) untraced" }
                return "\(key) " + String(format: "%.2f%%", 100 * (PythonValue.floatOrNil(value) ?? 0))
            }.joined(separator: ", ")
            rows.append(("Layer exposure below 380 nm left out (central light, flat reflector)", text))
        }
        return rows
    }

    private static func locusStockLabel(inputs: JSONObject, ctl: CalibrationControlTable) -> String {
        guard let control = ctl["stock"] else { return "" }
        if PythonValue.truthy(inputs["locus"]) {
            let ident = "LS_VISION3_" + (inputs["stock"]?.stringValue ?? "").uppercased()
            if let index = control.ids.firstIndex(of: ident), index < control.labels.count {
                return control.labels[index]
            }
        }
        return control.labels.first ?? ""
    }

    /// route_c41.py:529 band_text.
    private static func bandText(_ b: JSONObject) -> String {
        let ratio = b["ratio_at_380"]?.objectValue ?? JSONObject()
        let first = PythonValue.floatOrNil(b["first_traced_nm"]) ?? 0
        let references = (b["references"]?.arrayValue ?? []).map { PythonValue.str($0) }
        let text = String(
            format: CalibrationReportText.c41BandText,
            first, Int32(references.count),
            PythonValue.floatOrNil(ratio["median"]) ?? 0,
            PythonValue.floatOrNil(ratio["min"]) ?? 0,
            PythonValue.floatOrNil(ratio["max"]) ?? 0,
            100 * (PythonValue.floatOrNil(b["prior_share"]) ?? 0),
            100 * (PythonValue.floatOrNil(b["held_share"]) ?? 0))
        var out = text
        if references.contains("Fujicolor100") {
            out += CalibrationReportText.c41BandTextFujicolor
        }
        return out + CalibrationReportText.c41BandTextAlternatives
    }

    /// route_c41.separation_text, from report.json's colour_separation value.
    static func separationText(_ value: JSONValue?) -> String {
        guard let q = value?.objectValue else {
            return F.substitute(CalibrationReportText.c41SeparationError, ["not computed"])
        }
        if let error = q["error"] {
            return F.substitute(CalibrationReportText.c41SeparationError, [PythonValue.str(error)])
        }
        let filmOverModel = PythonValue.floatOrNil(q["film_over_model"]) ?? 0
        let filmOverNoOverlap = PythonValue.floatOrNil(q["film_over_no_overlap"]) ?? 0
        let nPatches = PythonValue.intOrNil(q["n_patches"]) ?? 0
        let nAbove = PythonValue.intOrNil(q["n_above_no_overlap"]) ?? 0
        return String(format: CalibrationReportText.c41SeparationValue,
                      filmOverModel, filmOverNoOverlap, Int32(nPatches), Int32(nAbove))
    }

    /// settings_html's paragraph for the separation figure.
    static func separationParagraph(_ value: JSONValue?) -> String {
        "<p>\(F.escape(separationText(value)))</p>"
    }

    private static func recLine(route: String, rec: JSONObject, crosstalk: Bool) -> String {
        let name = rec["name"]?.stringValue ?? ""
        let text = F.escape(rec["text"]?.stringValue ?? "")
        let basis = F.escape(rec["basis_label"]?.stringValue ?? "")
        if route == "c41" {
            return "<p>Recommended stage: <b>\(name)</b> (\(text); Layer Basis \(basis)).</p>"
        }
        if crosstalk {
            return "<p>Recommended stage: <b>\(name)</b> (\(text); \(basis)).</p>"
        }
        return "<p>Recommended stage: <b>\(name)</b> (\(text)).</p>"
    }

    private static func settingsHTML(
        route: String, R: JSONObject, inputs: JSONObject, settings: JSONObject,
        ctl: CalibrationControlTable, crosstalk: Bool, matrices: [JSONValue]
    ) -> [String] {
        var h: [String] = []
        if route == "c41" {
            // route_c41.py:503 settings_html.
            for item in R["flags"]?.arrayValue ?? [] {
                guard let flag = item.objectValue,
                      flag["flag"]?.stringValue == "SLOPE_LIMIT" else { continue }
                h.append("<p class='bad'><b>\(F.escape(PythonValue.str(flag["detail"]))).</b></p>")
            }
            for item in R["flags"]?.arrayValue ?? [] {
                guard let flag = item.objectValue,
                      flag["flag"]?.stringValue == "CONTRAST_IN_GAMMA" else { continue }
                h.append("<p>Gamma: \(F.escape(PythonValue.str(flag["detail"]))).</p>")
            }
            for (title, key) in [("Density Crosstalk.dctl (node 1)", "density_crosstalk"),
                                 ("Print Adjustment.dctl (node 2)", "print_adjustment")] {
                let tableObject = settings[key]?.objectValue ?? JSONObject()
                let rows = tableObject.pairs.map { [F.Cell.text($0.0), .text(PythonValue.str($0.1))] }
                h.append("<h3>\(title)</h3>" + F.table(["Control", "Value"], rows))
            }
            for item in matrices {
                let wrapper = item.objectValue ?? JSONObject()
                let M = wrapper["result"]?.objectValue ?? JSONObject()
                let q = M["comparison"]?.objectValue?["mean_dE2000"]?.objectValue ?? JSONObject()
                h.append(CalibrationReportText.c41MatrixNodeHeading)
                let printCube = M["inputs"]?.objectValue?["print_cube"]
                h.append(F.substitute(CalibrationReportText.c41MatrixPrintTableHtml,
                                      [F.escape(PythonValue.str(printCube))]))
                let nodeB = M["settings"]?.objectValue?["node_B_density_crosstalk"]?.objectValue ?? JSONObject()
                h.append(F.table(["Control", "Value"],
                                 nodeB.pairs.map { [F.Cell.text($0.0), .text(PythonValue.str($0.1))] }))
                h.append(F.substitute(CalibrationReportText.c41MatrixComparisonHtml, [
                    F.f2(q["plain"]), F.f2(q["matrix"]), F.f2(q["matrix_left_out"]),
                ]))
                let warnings = (M["warnings"]?.arrayValue ?? []).map { PythonValue.str($0) }
                let warningText = warnings.isEmpty
                    ? CalibrationReportText.c41MatrixWarningsNone
                    : CalibrationReportText.c41MatrixWarningsPrefix
                        + F.escape(warnings.joined(separator: CalibrationReportText.c41MatrixWarningsJoin))
                h.append(F.substitute(CalibrationReportText.c41MatrixWarningsHtml, [warningText]))
                h.append(CalibrationReportText.c41MatrixLeaveOutHtml)
            }
            h.append(CalibrationReportText.c41MatrixShadowsNoteHtml)
            h.append(separationParagraph(R["colour_separation"]))
            return h
        }
        let xt = settings["density_crosstalk"]?.objectValue
        let hasXt = xt != nil && !(xt!.isEmpty)
        if let xt = xt, hasXt {
            let rows = xt.pairs.map { [F.Cell.text($0.0), .text(PythonValue.str($0.1))] }
            h.append("<h3>\(F.escape(CalibrationReportText.ecn2XtNode)): Density Crosstalk ADX16.dctl</h3>" + F.table(["Control", "Value"], rows))
        }
        let pl = settings["printer_lights"]?.objectValue ?? JSONObject()
        h.append("<h3>Printer Lights ADX.dctl</h3>" + F.table(
            ["Control", "Value"], pl.pairs.map { [F.Cell.text($0.0), .text(PythonValue.str($0.1))] }))
        let sensor = F.escape(inputs["sensor"]?.stringValue ?? "")
        if hasXt {
            h.append(F.substitute(CalibrationReportText.ecn2ChainWithCrosstalk,
                                  [sensor, F.escape(CalibrationReportText.ecn2XtChain)]))
        } else {
            h.append(F.substitute(CalibrationReportText.ecn2ChainPlain, [sensor]))
        }
        if let nt = R["n5_neutral_trims"]?.objectValue, !nt.isEmpty {
            let inRange = PythonValue.truthy(R["n5_neutral_trims_in_range"])
            let abS0 = R["n5_lab_ab_s0"]?.arrayValue ?? []
            let abRec = R["n5_lab_ab_recommended"]?.arrayValue ?? []
            let abNeutral = R["n5_lab_ab_neutral_trims"]?.arrayValue ?? []
            let converged = PythonValue.truthy(R["n5_neutral_solve_converged"])
            let exposure = F.f2(inputs["exposure"], digits: 2)
            let greyLift = PythonValue.str(inputs["grey_lift"])
            let rows: [[F.Cell]] = [
                [.text("Trim R / G / B density"),
                 .text("\(F.f2(nt["trimR"], digits: 3)) / \(F.f2(nt["trimG"], digits: 3)) / \(F.f2(nt["trimB"], digits: 3))" + (inRange ? "" : " (outside the slider range)"))],
                [.text("Neutral 5 a*, b* at S0"),
                 .text("\(F.f2(abS0.count > 0 ? abS0[0] : nil)), \(F.f2(abS0.count > 1 ? abS0[1] : nil))")],
                [.text("Neutral 5 a*, b* after the recommended trims"),
                 .text("\(F.f2(abRec.count > 0 ? abRec[0] : nil)), \(F.f2(abRec.count > 1 ? abRec[1] : nil))")],
                [.text("Neutral 5 a*, b* at these trims as entered"),
                 .text("\(F.f2(abNeutral.count > 0 ? abNeutral[0] : nil)), \(F.f2(abNeutral.count > 1 ? abNeutral[1] : nil))" + (converged ? "" : " (solve did not converge)"))],
                [.text("Conditions"),
                 .text("this frame's camera exposure, Exposure \(exposure), Grey Lift \(greyLift), Locus Stock \(locusStockLabel(inputs: inputs, ctl: ctl))")],
            ]
            h.append("<h3>Neutral 5 neutral trims (diagnostic)</h3>" + F.table(["Item", "Value"], rows))
            h.append("<p>\(F.escape(CalibrationReportText.ecn2N5Note))</p>")
        }
        return h
    }

    private static func atLimitText(_ ctl: CalibrationControlTable, _ stage: JSONObject) -> String {
        let names = (stage["at_limit"]?.arrayValue ?? []).map { PythonValue.str($0) }
        return names.map { ctl[$0]?.label ?? $0 }.joined(separator: ", ")
    }

    private static func stageCells(route: String, _ s: JSONObject, crosstalk: Bool) -> [String] {
        let inside = s["in"]?.objectValue ?? JSONObject()
        let maxText = "\(F.f2(inside["max"])) (\(PythonValue.str(inside["max_patch"])))"
        var cells: [String] = []
        if route == "c41" {
            cells.append(PythonValue.str(s["basis_label"]))
            cells.append(PythonValue.str(s["n_params"]))
            cells.append(PythonValue.str(s["text"]))
            cells.append(F.f2(inside["mean"]))
            cells.append(F.f2(inside["colours"]))
            cells.append(F.f2(inside["greys"]))
            cells.append(maxText)
            cells.append(F.f2(s["rms_density"], digits: 3))
            cells.append(F.f2(s["rms_density_before"], digits: 3))
            cells.append(PythonValue.str(s["n_outside"]))
            cells.append(F.f2(s["loo_mean"]))
            cells.append(F.f2(s["loo_colours"]))
            cells.append(F.f2(s["loo_greys"]))
            return cells
        }
        if crosstalk {
            cells.append(PythonValue.str(s["basis_label"]))
        }
        cells.append(PythonValue.str(s["n_params"]))
        cells.append(PythonValue.str(s["text"]))
        cells.append(F.f2(inside["mean"]))
        cells.append(F.f2(inside["colours"]))
        cells.append(F.f2(inside["greys"]))
        cells.append(maxText)
        cells.append(F.f2(s["rms_density"], digits: 3))
        cells.append(F.f2(s["loo_mean"]))
        cells.append(F.f2(s["loo_colours"]))
        cells.append(F.f2(s["loo_greys"]))
        return cells
    }

    private static func stageComparison(
        route: String, stages: [JSONValue], recName: String, ctl: CalibrationControlTable,
        crosstalk: Bool
    ) -> String {
        var rows: [([F.Cell], Bool)] = []
        for item in stages {
            let s = item.objectValue ?? JSONObject()
            let name = PythonValue.str(s["name"])
            let first: F.Cell
            if name == recName {
                first = .raw("<b>\(name)</b>")
            } else if PythonValue.truthy(s["eligible"]) {
                first = .text(name)
            } else {
                first = .text("\(name) (not eligible: underdetermined)")
            }
            var cells: [F.Cell] = [first]
            cells.append(contentsOf: F.textCells(stageCells(route: route, s, crosstalk: crosstalk)))
            cells.append(.text(atLimitText(ctl, s)))
            rows.append((cells, name == recName))
        }
        let headers = CalibrationResultReader.stageHeaderList(
            route: route == "c41" ? "c41" : "ecn2", crosstalk: crosstalk,
            held: CalibrationReportText.heldOut)
        var rendered = F.table(headers, rows.map { $0.0 })
        for (cells, isRec) in rows where isRec {
            guard case .raw(let text) = cells[0] else { continue }
            let plain = "<tr><td>\(text)</td>"
            let marked = "<tr class='rec'><td>\(text)</td>"
            if let range = rendered.range(of: plain) {
                rendered.replaceSubrange(range, with: marked)
            }
        }
        return rendered
    }

    private static func stageSettings(
        route: String, stages: [JSONValue], ctl: CalibrationControlTable, crosstalk: Bool
    ) -> String {
        let names = stages.map { PythonValue.str($0["name"]) }
        var rows: [[F.Cell]] = []
        if route == "c41" {
            rows.append([.text("Layer Basis")] + stages.map { .text(PythonValue.str($0["basis_label"])) })
            for name in CalibrationReportText.c41Params {
                var row: [F.Cell] = [.text(F.setupLabel(ctl, name))]
                for s in stages {
                    row.append(.text(F.fval(ctl, name, s["values"]?[name])))
                }
                rows.append(row)
            }
        } else {
            let params = crosstalk ? CalibrationReportText.ecn2ParamsXt : CalibrationReportText.ecn2Params
            for name in params {
                var row: [F.Cell] = [.text(F.setupLabel(ctl, name))]
                for s in stages {
                    row.append(.text(F.fval(ctl, name, s["values"]?[name])))
                }
                rows.append(row)
            }
            if crosstalk {
                rows.insert([.text("Layer Basis")] + stages.map { .text(PythonValue.str($0["basis_label"])) }, at: 0)
            }
        }
        return F.table(["Control"] + names, rows)
    }

    private static func patchTable(route: String, patches: [JSONValue], recName: String) -> String {
        let heldOut = CalibrationReportText.heldOut
        var headers: [String]
        var rows: [[F.Cell]] = []
        if route == "c41" {
            headers = ["#", "Patch", "Measured Status M D (R G B)", "Target Status M D (R G B)",
                       "Target through master D (R G B)", "Corrected D (\(recName), R G B)",
                       "Residual D after the clamp (corrected - target through master)",
                       "Residual D before the clamp",
                       "dE before (S0)", "dE after (\(recName))", "dE " + heldOut, "Flags"]
            for item in patches {
                let p = item.objectValue ?? JSONObject()
                let flags = (p["flags"]?.arrayValue ?? []).map { PythonValue.str($0) }.joined(separator: " ")
                rows.append(F.textCells([
                    PythonValue.str(p["number"]), PythonValue.str(p["name"]),
                    F.f3(p["measured_D"]), F.f3(p["target_D"]), F.f3(p["target_master_D"]),
                    F.f3(p["corrected_D"]), F.f3(p["residual_D"]), F.f3(p["residual_before_D"]),
                    F.f2(p["de_s0"]), F.f2(p["de_rec"]), F.f2(p["de_loo"]), flags,
                ]))
            }
        } else {
            headers = ["#", "Patch", "Measured APD (R G B)", "Target APD (R G B)",
                       "Target through the node APD (R G B)", "Corrected APD (\(recName), R G B)",
                       "Residual D (corrected - target through the node)",
                       "dE before (S0)", "dE after (\(recName))", "dE " + heldOut, "Flags"]
            for item in patches {
                let p = item.objectValue ?? JSONObject()
                let flags = (p["flags"]?.arrayValue ?? []).map { PythonValue.str($0) }.joined(separator: " ")
                rows.append(F.textCells([
                    PythonValue.str(p["number"]), PythonValue.str(p["name"]),
                    F.f3(p["measured_APD"]), F.f3(p["target_APD"]), F.f3(p["target_node_APD"]),
                    F.f3(p["corrected_APD"]), F.f3(p["residual_D"]),
                    F.f2(p["de_s0"]), F.f2(p["de_rec"]), F.f2(p["de_loo"]), flags,
                ]))
            }
        }
        return F.table(headers, rows)
    }

    private static func bracketLimit(route: String, _ name: String) -> Double {
        if route == "c41" && CalibrationReportText.c41Trim.contains(name) {
            return CalibrationReportText.bracketSpreadMax / CalibrationReportText.dmax
        }
        return CalibrationReportText.bracketSpreadMax
    }

    /// cc.alternatives_cells.
    private static func alternativesCells(
        route: String, ctl: CalibrationControlTable, row: JSONObject
    ) -> [String] {
        let group = PythonValue.str(row["group"])
        let name = PythonValue.str(row["name"])
        if let error = row["error"] {
            return [group, name, "no target: \(PythonValue.str(error))", "-"]
        }
        let target = "\(F.f2(row["target_max_de2000"])) (\(PythonValue.str(row["target_patch"])))"
        var largest = "-"
        if let shift = row["shift"]?.objectValue, !shift.isEmpty {
            var bestName = ""
            var bestValue = 0.0
            var bestShift = 0.0
            var first = true
            for (control, value) in shift.pairs {
                let number = PythonValue.floatOrNil(value) ?? 0
                let scaled = abs(number) / bracketLimit(route: route, control)
                if first || scaled > bestValue {
                    first = false
                    bestName = control
                    bestValue = scaled
                    bestShift = number
                }
            }
            let label = ctl[bestName]?.label ?? bestName
            largest = "\(label) " + String(format: "%+.3f", bestShift)
        }
        return [group, name, target, largest]
    }

}

/// reportHTML (CalibrationJob.swift's call site).
func reportHTML(_ report: CalibrationReport) throws -> String {
    try CalibrationReportPage.build(report)
}
