import CScanCore
import Foundation

/// The route object a report was written with,
/// reconstructed from report.json's inputs for patch colours.
struct CalibrationRouteSetup: Sendable {
    enum Kind: Sendable {
        case c41
        case ecn2
    }

    let kind: Kind
    let stock: String
    let sensor: String
    let paper: String
    let locus: Bool
    let gamma: Double
    /// Node 2's Gamma of the target (route_c41.Setup.target_gamma): equal to
    /// gamma unless shared contrast moved film contrast into Gamma.
    let targetGamma: Double
    let gain: Double
    let exposure: Double
    let greyLift: String
    let crosstalk: Bool
    /// colorchecker Setup.basis_label("stock") for C-41; "Layer Basis on"
    /// for ECN-2 with crosstalk.
    let basisStockLabel: String
    let printCubePath: String
    let packRoot: String
    let projectRoot: String

    /// R2.printer_lights_dctl's pack default (calib_packs.packs): the cache
    /// folder when no pack root is passed explicitly.
    static func defaultPackRoot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = Paths.homeDirectory()
    ) -> String {
        if let configured = environment["FILMSCAN_CALIB_PACKS"], !configured.isEmpty {
            return configured
        }
        return PyPath.join(home, "Library/Caches/film-scan-calibration/calib")
    }

    private static func numericInput(_ value: JSONValue) -> Double? {
        try? PythonValue.float(value)
    }

    private static func valueOrZero(
        _ object: JSONObject, _ key: String, _ fallback: Double
    ) -> Double? {
        let raw = object[key] ?? .double(fallback)
        let chosen: JSONValue = raw.isTruthy ? raw : .double(0.0)
        return numericInput(chosen)
    }

    private static func withinBounds(_ value: Double, _ control: CalibrationCatalogue.Control) -> Bool {
        guard let low = control.min, let high = control.max, let step = control.step else {
            return false
        }
        if !(low <= value && value <= high) { return false }
        let rounded = PythonValue.round(value / step) * step
        return abs(rounded - value) <= 1e-9
    }

    private static func controlMap(
        _ controls: [CalibrationCatalogue.Control]
    ) -> [String: CalibrationCatalogue.Control] {
        var map: [String: CalibrationCatalogue.Control] = [:]
        for control in controls { map[control.name] = control }
        return map
    }

    /// The route; nil where Setup/Ecn2Route raise.
    static func build(
        route: JSONValue, inputs: JSONValue, catalogue: CalibrationCatalogue, packRoot: String
    ) -> CalibrationRouteSetup? {
        guard case .object(let inputsObject) = inputs else { return nil }
        guard let routeName = route.stringValue else { return nil }
        if routeName == "c41" { return buildC41(inputsObject, catalogue, packRoot) }
        if routeName == "ecn2" { return buildECN2(inputsObject, catalogue, packRoot) }
        return nil
    }

    private static func buildC41(
        _ inputs: JSONObject, _ catalogue: CalibrationCatalogue, _ packRoot: String
    ) -> CalibrationRouteSetup? {
        let stockRaw = inputs["stock"] ?? .null
        let sensorRaw = inputs["sensor"] ?? .null
        let paperRaw = inputs["paper"] ?? .null
        guard stockRaw.isTruthy, sensorRaw.isTruthy, paperRaw.isTruthy else { return nil }
        let stock = PythonValue.str(stockRaw)
        let sensor = PythonValue.str(sensorRaw)
        var paper = PythonValue.str(paperRaw)
        guard let entry = catalogue.stock(stock), entry.route == "c41",
              let stem = entry.stem, let prefix = entry.cubePrefix else { return nil }
        let spectral = PyPath.join(
            catalogue.projectRoot, "data/films/\(stem)_spectral_sensitivity.json")
        guard PyPath.isRegularFile(spectral) else { return nil }
        let statusm = PyPath.join(
            root: catalogue.projectRoot, "builds", sensor, "c41", "\(prefix)_StatusM.cube")
        func table(_ paper: String) -> String {
            PyPath.join(
                root: catalogue.projectRoot, "builds", "print", "DisplayP3",
                "\(prefix)_\(paper)_DisplayP3.cube")
        }
        if !PyPath.isRegularFile(table(paper)), let current = entry.paperToken {
            paper = current    // a report made with a table this copy does not carry
        }
        let printCube = table(paper)
        guard let xtFile = catalogue.dctlFile(route: "c41", key: "density_crosstalk"),
              let paFile = catalogue.dctlFile(route: "c41", key: "print_adjustment") else {
            return nil
        }
        let xtPath = catalogue.path(xtFile.path)
        let paPath = catalogue.path(paFile.path)
        for required in [statusm, printCube, xtPath, paPath]
        where !PyPath.isRegularFile(required) {
            return nil
        }
        guard let xtControls = try? CalibrationCatalogue.parseControls(path: xtPath),
              let paControls = try? CalibrationCatalogue.parseControls(path: paPath) else {
            return nil
        }
        let xtMap = controlMap(xtControls)
        let paMap = controlMap(paControls)
        let basisId = "LB_" + stem.uppercased()
        guard let basisControl = xtMap["basis"],
              let basisIndex = basisControl.ids.firstIndex(of: basisId),
              basisIndex < basisControl.labels.count else { return nil }
        let stockId = "LS_" + stem.uppercased()
        guard let stockControl = paMap["stock"], stockControl.ids.contains(stockId) else {
            return nil
        }
        let locus = (inputs["locus"] ?? .bool(true)).isTruthy
        guard let gamma = valueOrZero(inputs, "gamma", 1.0),
              let gain = valueOrZero(inputs, "gain", 0.0),
              let gammaControl = paMap["gamma"],
              let gainControl = paMap["gain"],
              withinBounds(gamma, gammaControl), withinBounds(gain, gainControl) else {
            return nil
        }
        let targetGamma: Double
        if let rawTarget = inputs["target_gamma"], rawTarget != .null {
            guard let parsed = numericInput(rawTarget) else { return nil }
            targetGamma = parsed
        } else {
            targetGamma = gamma
        }
        return CalibrationRouteSetup(
            kind: .c41, stock: stock, sensor: sensor, paper: paper, locus: locus,
            gamma: gamma, targetGamma: targetGamma, gain: gain, exposure: 0.0,
            greyLift: "", crosstalk: false,
            basisStockLabel: basisControl.labels[basisIndex],
            printCubePath: printCube, packRoot: packRoot, projectRoot: catalogue.projectRoot)
    }

    private static func buildECN2(
        _ inputs: JSONObject, _ catalogue: CalibrationCatalogue, _ packRoot: String
    ) -> CalibrationRouteSetup? {
        let stockRaw = inputs["stock"] ?? .null
        let sensorRaw = inputs["sensor"] ?? .null
        guard stockRaw.isTruthy, sensorRaw.isTruthy else { return nil }
        let stock = PythonValue.str(stockRaw)
        let sensor = PythonValue.str(sensorRaw)
        guard let entry = catalogue.stock(stock), entry.route == "ecn2" else { return nil }
        let cubePath = PyPath.join(
            root: catalogue.projectRoot, "builds", sensor, "ecn2", "Vision3 to ADX16.cube")
        guard PyPath.isRegularFile(cubePath),
              let plFile = catalogue.dctlFile(route: "ecn2", key: "printer_lights") else {
            return nil
        }
        let plPath = catalogue.path(plFile.path)
        guard PyPath.isRegularFile(plPath),
              let plControls = try? CalibrationCatalogue.parseControls(path: plPath) else {
            return nil
        }
        let plMap = controlMap(plControls)
        let stockId = "LS_VISION3_" + stock.uppercased()
        guard let stockControl = plMap["stock"], stockControl.ids.contains(stockId) else {
            return nil
        }
        guard let exposure = valueOrZero(inputs, "exposure", 0.0),
              let exposureControl = plMap["exposure"],
              withinBounds(exposure, exposureControl),
              let greyControl = plMap["greylift"] else { return nil }
        let greyLift: String
        if let rawLabel = inputs["grey_lift"], rawLabel != .null {
            let label = PythonValue.str(rawLabel)
            guard let index = greyControl.labels.firstIndex(of: label),
                  index < greyControl.ids.count else { return nil }
            greyLift = greyControl.ids[index]
        } else {
            let index = Int(greyControl.defaultValue)
            guard index >= 0, index < greyControl.ids.count else { return nil }
            greyLift = greyControl.ids[index]
        }
        let locus = (inputs["locus"] ?? .bool(true)).isTruthy
        guard let cubeSensor = readCubeSensor(cubePath) else { return nil }
        let sensorValue = cubeSensor.hasPrefix("none") ? "none" : cubeSensor
        guard sensorResolves(sensorValue, catalogue) else { return nil }
        let crosstalk = (inputs["crosstalk"] ?? .bool(false)).isTruthy
        if crosstalk {
            guard let xtFile = catalogue.dctlFile(route: "ecn2", key: "density_crosstalk") else {
                return nil
            }
            let xtPath = catalogue.path(xtFile.path)
            guard PyPath.isRegularFile(xtPath),
                  let xtControls = try? CalibrationCatalogue.parseControls(path: xtPath) else {
                return nil
            }
            let xtMap = controlMap(xtControls)
            for name in ["cRR", "cGG", "cBB", "cRG", "cRB", "cGR", "cGB", "cBR", "cBG",
                         "hold", "layer", "stock"] where xtMap[name] == nil {
                return nil
            }
            let xtId = "XS_VISION3_" + stock.uppercased()
            guard let xtStock = xtMap["stock"], xtStock.ids.contains(xtId) else { return nil }
        }
        return CalibrationRouteSetup(
            kind: .ecn2, stock: stock, sensor: sensor, paper: "", locus: locus,
            gamma: 1.0, targetGamma: 1.0, gain: 0.0, exposure: exposure,
            greyLift: greyLift, crosstalk: crosstalk,
            basisStockLabel: "Layer Basis on", printCubePath: "", packRoot: packRoot,
            projectRoot: catalogue.projectRoot)
    }

    /// route_ecn2.cube_sensor: the `# sensor:` header line of an ADX16 cube.
    private static func readCubeSensor(_ path: String) -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !line.hasPrefix("#") { break }
            var rest = line.dropFirst()
            while let first = rest.first, PyText.isWhitespace(first.unicodeScalars.first!) {
                rest = rest.dropFirst()
            }
            guard rest.hasPrefix("sensor:") else { continue }
            var value = rest.dropFirst("sensor:".count)
            while let first = value.first, PyText.isWhitespace(first.unicodeScalars.first!) {
                value = value.dropFirst()
            }
            while let last = value.last, PyText.isWhitespace(last.unicodeScalars.first!) {
                value = value.dropLast()
            }
            if value.isEmpty { continue }
            return String(value)
        }
        return nil
    }

    /// route_ecn2.sensor_arg followed by v3_scene_engine.resolve_sensor.
    private static func sensorResolves(
        _ value: String, _ catalogue: CalibrationCatalogue
    ) -> Bool {
        if value == "none" { return true }
        var argument = value
        if !value.contains("/") && !value.contains("\\") {
            let name = value.hasSuffix(".json") ? value : value + "_ssf.json"
            for folder in ["data/cameras", "data/sensors"] {
                let candidate = PyPath.join(catalogue.projectRoot, folder + "/" + name)
                if FileManager.default.fileExists(atPath: candidate) {
                    argument = candidate
                    break
                }
            }
        }
        if argument == "none" { return true }
        let cameras = PyPath.join(catalogue.projectRoot, "data/cameras")
        let path: String
        if argument.contains("/") || argument.contains("\\") {
            path = argument
        } else if argument.hasSuffix(".json") {
            let candidate = PyPath.join(cameras, argument)
            path = FileManager.default.fileExists(atPath: candidate) ? candidate : argument
        } else {
            path = PyPath.join(cameras, "\(argument)_ssf.json")
        }
        guard FileManager.default.fileExists(atPath: path) else { return false }
        var stem = CalibrationRollPath.name(argument)
        if stem.hasSuffix(".json") { stem = String(stem.dropLast(5)) }
        if stem.hasSuffix("_ssf") { stem = String(stem.dropLast(4)) }
        if stem == "monochrome" || stem == "print" || stem == "anchors" || stem.hasPrefix("_") {
            return false
        }
        return true
    }

    // MARK: - Rendering

    private static func requiredValueNames(_ setup: CalibrationRouteSetup) -> [String] {
        if setup.kind == .c41 {
            return ["cRR", "cRG", "cRB", "cGR", "cGG", "cGB", "cBR", "cBG", "cBB",
                    "gainR", "gainG", "gainB"]
        }
        var names = ["trimR", "trimG", "trimB"]
        if setup.crosstalk {
            names += ["cRR", "cRG", "cRB", "cGR", "cGG", "cGB", "cBR", "cBG", "cBB"]
        }
        return names
    }

    private static func renderValues(
        _ setup: CalibrationRouteSetup, _ values: JSONObject
    ) throws -> JSONObject {
        var out = JSONObject()
        for name in requiredValueNames(setup) {
            guard let raw = values[name] else {
                throw ServiceError.value("values item \(name) missing")
            }
            switch raw {
            case .bool(let flag):
                out[name] = .double(flag ? 1.0 : 0.0)
            case .int(let number):
                out[name] = .double(Double(number))
            case .double(let number) where number.isFinite:
                out[name] = .double(number)
            default:
                throw ServiceError.value("values item must be a number")
            }
        }
        return out
    }

    /// sc_calibrate_render on the 10^-D patch pixels, height 1 and width
    /// pixels.count; returns one [r, g, b] sRGB-encoded Display P3 triple per
    /// pixel.
    private static func renderP3(
        _ setup: CalibrationRouteSetup,
        pixels: [[Double]],
        before: Bool,
        values: JSONObject?,
        basis: String
    ) throws -> [[Int]] {
        guard !pixels.isEmpty else { return [] }
        var request = JSONObject()
        request["route"] = .string(setup.kind == .c41 ? "c41" : "ecn2")
        request["stock"] = .string(setup.stock)
        request["camera"] = .string(setup.sensor)
        request["before"] = .bool(before)
        request["project"] = .string(setup.projectRoot)
        request["pack"] = .string(setup.packRoot)
        if setup.kind == .c41 {
            request["paper"] = .string(setup.paper)
            request["locus"] = .bool(setup.locus)
            // route_c41.Setup.render_before uses target_gamma, render_after gamma.
            request["gamma"] = .double(before ? setup.targetGamma : setup.gamma)
            request["gain"] = .double(setup.gain)
        } else {
            request["exposure"] = .double(setup.exposure)
            request["grey_lift"] = .string(setup.greyLift)
            request["locus"] = .bool(setup.locus)
            request["crosstalk"] = .bool(setup.crosstalk)
        }
        if !before {
            guard let values = values else {
                throw ServiceError.value("values missing")
            }
            request["values"] = .object(values)
            request["basis"] = .string(basis)
        }
        let text = JSONCodec.encode(.object(request))
        var flat: [Float] = []
        flat.reserveCapacity(pixels.count * 3)
        for pixel in pixels {
            flat.append(Float(pixel[0]))
            flat.append(Float(pixel[1]))
            flat.append(Float(pixel[2]))
        }
        var out = [UInt8](repeating: 0, count: pixels.count * 3)
        let code = text.withCString { requestPointer in
            flat.withUnsafeBufferPointer { pixelBuffer in
                out.withUnsafeMutableBufferPointer { outBuffer in
                    sc_calibrate_render(
                        requestPointer, pixelBuffer.baseAddress, 1, Int32(pixels.count),
                        outBuffer.baseAddress)
                }
            }
        }
        if code != Int32(SC_OK) {
            throw ScanCore.error(forStatus: code, what: "render")
        }
        var triples: [[Int]] = []
        triples.reserveCapacity(pixels.count)
        for index in 0..<pixels.count {
            triples.append([
                Int(out[index * 3]), Int(out[index * 3 + 1]), Int(out[index * 3 + 2]),
            ])
        }
        return triples
    }

    // MARK: - Patch colours

    struct Colours {
        var before: [Int]?
        var target: [Int]?
        var after: [Int]?

        var beforeJSON: JSONValue { before.map { .array($0.map { .int($0) }) } ?? .null }
        var targetJSON: JSONValue { target.map { .array($0.map { .int($0) }) } ?? .null }
        var afterJSON: JSONValue { after.map { .array($0.map { .int($0) }) } ?? .null }
    }

    private static func floatTriple(_ raw: JSONValue) -> [Double]? {
        let source: JSONValue = raw.isTruthy ? raw : .array([])
        guard let items = source.arrayValue else { return nil }
        var out: [Double] = []
        for item in items {
            guard let value = try? PythonValue.float(item), value.isFinite else { return nil }
            out.append(value)
        }
        return out.count == 3 ? out : nil
    }

    /// Recommended values: (values, basis) or (nil, nil).
    private static func recommendedValues(
        _ report: JSONValue, _ routeName: JSONValue, _ setup: CalibrationRouteSetup
    ) throws -> (JSONObject?, String) {
        let recRaw = try PythonValue.get(report, "recommended")
        let rec: JSONValue = recRaw.isTruthy ? recRaw : .object(JSONObject())
        let recName = try PythonValue.get(rec, "name")
        let stages = try PythonValue.listOrEmpty(try PythonValue.get(report, "stages"))
        var found: JSONObject?
        for item in stages {
            guard case .object(let stage) = item else { continue }
            if (stage["name"] ?? .null) == recName {
                found = stage
                break
            }
        }
        guard let stage = found, case .object(let values)? = stage["values"] else {
            return (nil, "off")
        }
        var basis = "off"
        if routeName == .string("c41") {
            if stage["basis_label"] == .string(setup.basisStockLabel) { basis = "stock" }
        } else if routeName == .string("ecn2"), setup.crosstalk {
            if stage["basis_label"] == .string("Layer Basis on") { basis = "stock" }
        }
        return (values, basis)
    }

    static func compute(
        report: JSONValue, routeName: JSONValue, setup: CalibrationRouteSetup?,
        catalogue: CalibrationCatalogue
    ) throws -> [Colours] {
        let patches = try PythonValue.listOrEmpty(try PythonValue.get(report, "patches"))
        guard let setup = setup,
              routeName == .string("c41") || routeName == .string("ecn2") else {
            return patches.map { _ in Colours(before: nil, target: nil, after: nil) }
        }
        let (values, basis) = try recommendedValues(report, routeName, setup)
        let colour = catalogue.colour
        let dmax = catalogue.report.dmax

        var scans: [[Double]?] = []
        for item in patches {
            guard case .object(let patch) = item else {
                scans.append(nil)
                continue
            }
            scans.append(patch["scan_D"].flatMap { floatTriple($0) })
        }
        let validIndices = scans.indices.filter { scans[$0] != nil }
        let pixels = validIndices.map { index -> [Double] in
            scans[index]!.map { pow(10.0, -$0) }
        }
        var beforeTriples: [[Int]]? = nil
        var afterTriples: [[Int]]? = nil
        if !pixels.isEmpty {
            beforeTriples = try? renderP3(
                setup, pixels: pixels, before: true, values: nil, basis: "off")
            if let values = values,
               let encodedValues = try? renderValues(setup, values) {
                afterTriples = try? renderP3(
                    setup, pixels: pixels, before: false, values: encodedValues, basis: basis)
            }
        }
        var beforeMap: [Int: [Int]] = [:]
        var afterMap: [Int: [Int]] = [:]
        if let triples = beforeTriples {
            for (offset, faceIndex) in validIndices.enumerated() where offset < triples.count {
                beforeMap[faceIndex] = CalibrationColour.srgbFromEncodedP3(triples[offset], colour)
            }
        }
        if let triples = afterTriples {
            for (offset, faceIndex) in validIndices.enumerated() where offset < triples.count {
                afterMap[faceIndex] = CalibrationColour.srgbFromEncodedP3(triples[offset], colour)
            }
        }

        var out: [Colours] = []
        out.reserveCapacity(patches.count)
        for index in patches.indices {
            guard case .object(let patch) = patches[index] else {
                out.append(Colours())
                continue
            }
            var colours = Colours()
            if scans[index] != nil {
                colours.before = beforeMap[index]
                colours.after = afterMap[index]
            }
            if routeName == .string("c41") {
                if let k = patch["target_master_D"].flatMap({ floatTriple($0) }) {
                    do {
                        let cube = try CalibrationColour.loadCube(setup.printCubePath)
                        let lab = CalibrationColour.labFromPrintCube(
                            cube, k.map { $0 / dmax }, colour)
                        colours.target = CalibrationColour.srgbFromLab(lab, colour)
                    } catch {
                        colours.target = nil
                    }
                }
            } else if let apd = patch["target_node_APD"].flatMap({ floatTriple($0) }) {
                colours.target = CalibrationColour.ecn2TargetSRGB(apd, colour)
            }
            out.append(colours)
        }
        return out
    }
}
