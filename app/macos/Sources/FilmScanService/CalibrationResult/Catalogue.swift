import CScanCore
import Darwin
import Foundation

/// The calibration catalogue: registry facts about stocks, papers, cameras,
/// lights and DCTL files, loaded from `calibration/catalogue.json` (written
/// by packaging/calibration_packs/catalogue.py from the engine's registries)
/// and from the shipped DCTL text at run time.
///
/// Mirrors calibration.stock_groups, stock_label, guess_stock, cameras,
/// paper_label, default_light and colorchecker_calibration.parse_controls.
public struct CalibrationCatalogue: Sendable {
    public struct Stock: Equatable, Sendable {
        public let key: String
        public let displayName: String
        public let label: String
        public let route: String
        public let available: Bool
        public let reason: String
        public let paper: String?
        public let paperToken: String?
        public let paperLabel: String
        public let defaultLight: String
        public let cubePrefix: String?
        public let stem: String?
    }

    public struct Group: Equatable, Sendable {
        public let key: String
        public let label: String
    }

    public struct GuessRule: Equatable, Sendable {
        public let stock: String
        public let names: [String]
    }

    public struct NamedPair: Equatable, Sendable {
        public let name: String
        public let value: String
    }

    public struct Light: Equatable, Sendable {
        public let label: String
        public let token: String
    }

    public struct PublishedCamera: Equatable, Sendable {
        public let name: String
        public let label: String
    }

    public struct DctlFile: Equatable, Sendable {
        public let key: String
        public let label: String
        public let path: String
    }

    /// Stock entry ({key, name, available, reason}).
    public struct StockChoice: Equatable, Sendable {
        public let key: String
        public let name: String
        public let available: Bool
        public let reason: String

        public init(key: String, name: String, available: Bool, reason: String) {
            self.key = key
            self.name = name
            self.available = available
            self.reason = reason
        }

        public var jsonObject: JSONObject {
            var out = JSONObject()
            out["key"] = .string(key)
            out["name"] = .string(name)
            out["available"] = .bool(available)
            out["reason"] = .string(reason)
            return out
        }

        public var jsonValue: JSONValue { .object(jsonObject) }
    }

    /// Group entry ({key, label, stocks}).
    public struct StockGroup: Equatable, Sendable {
        public let key: String
        public let label: String
        public let stocks: [StockChoice]

        public var jsonObject: JSONObject {
            var out = JSONObject()
            out["key"] = .string(key)
            out["label"] = .string(label)
            out["stocks"] = .array(stocks.map(\.jsonValue))
            return out
        }

        public var jsonValue: JSONValue { .object(jsonObject) }
    }

    /// colorchecker_calibration.parse_controls record for one DEFINE_UI_PARAMS.
    public struct Control: Equatable, Sendable {
        public let name: String
        public let label: String
        public let type: String
        public let defaultValue: Double
        public let min: Double?
        public let max: Double?
        public let step: Double?
        public let ids: [String]
        public let labels: [String]
    }

    /// Report constants taken from the engine: HELD_OUT,
    /// COMPILED_TOL and the route caveat texts.
    public struct ReportInfo: Equatable, Sendable {
        public let heldOut: String
        public let compiledTolerance: Double
        public let dmax: Double
        public let caveatsC41: [String]
        public let caveatsECN2: [String]
        public let caveatsECN2Crosstalk: [String]
    }

    /// Colour-conversion constants the patch colours need (colour-science
    /// matrices and thresholds, and the ECN-2 ADX16 decode tables).
    public struct ColourConstants: Equatable, Sendable {
        public let p3ToSRGB: [Double]
        public let p3RGBToXYZ: [Double]
        public let p3XYZToRGB: [Double]
        public let srgbXYZToRGB: [Double]
        public let p3Whitepoint: [Double]
        public let srgbEncodeThreshold: Double
        public let srgbDecodeThreshold: Double
        public let acesToXYZD65: [Double]
        public let cddToCID: [Double]
        public let expToACES: [Double]
        public let lut1D: [[Double]]
        public let refPt: Double
        public let adxScale: [Double]
        public let adxCv0: Double
    }

    public static let format = "filmscan.calibration.catalogue"
    public static let version = 1

    public let format: String
    public let version: Int
    public let projectRoot: String
    public let groups: [Group]
    public let stocks: [Stock]
    public let guess: [GuessRule]
    public let paperTokens: [NamedPair]
    public let paperLabels: [NamedPair]
    public let lights: [Light]
    public let publishedCameras: [PublishedCamera]
    public let ecn2Cube: String
    public let dctl: [String: [DctlFile]]
    public let report: ReportInfo
    public let colour: ColourConstants

    private let stockIndex: [String: Stock]

    // MARK: - Loading

    /// Load the catalogue for a checkout or bundle. `cataloguePath` overrides
    /// the search; otherwise FILMSCAN_CALIBRATION_CATALOGUE, then
    /// <projectRoot>/calibration/catalogue.json, the bundle's
    /// Resources/calibration/catalogue.json, and <projectRoot>/app/calibration.
    public static func load(
        projectRoot: String? = nil,
        cataloguePath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> CalibrationCatalogue {
        let root: String
        if let given = projectRoot, !given.isEmpty {
            let expanded = PyPath.expandUser(
                given, home: Paths.homeDirectory(environment: environment))
            root = PyPath.realPath(expanded)
        } else {
            root = try Paths.projectRoot(environment: environment)
        }
        let path = resolvePath(
            projectRoot: root, cataloguePath: cataloguePath, environment: environment)
        return try load(contentsOf: path, projectRoot: root)
    }

    static func resolvePath(
        projectRoot: String,
        cataloguePath: String?,
        environment: [String: String]
    ) -> String {
        let home = Paths.homeDirectory(environment: environment)
        func expand(_ path: String) -> String {
            let expanded = PyPath.expandUser(path, home: home)
            return isDirectory(expanded) ? PyPath.join(expanded, "catalogue.json") : expanded
        }
        if let explicit = cataloguePath, !explicit.isEmpty {
            return expand(explicit)
        }
        if let configured = environment["FILMSCAN_CALIBRATION_CATALOGUE"], !configured.isEmpty {
            return expand(configured)
        }
        var candidates = [PyPath.join(projectRoot, "calibration/catalogue.json")]
        if let resources = Bundle.main.resourceURL {
            candidates.append(
                resources.appendingPathComponent("calibration/catalogue.json").path)
        }
        candidates.append(PyPath.join(projectRoot, "app/calibration/catalogue.json"))
        for candidate in candidates where PyPath.isRegularFile(candidate) {
            return candidate
        }
        return candidates[0]
    }

    public static func load(contentsOf path: String, projectRoot: String) throws -> CalibrationCatalogue {
        guard PyPath.isRegularFile(path) else {
            throw ServiceError.os(PyPath.osErrorText(errno: ENOENT, filename: path))
        }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw ServiceError.os("\(error)")
        }
        let parsed: JSONValue
        do {
            parsed = try JSONCodec.parse(String(decoding: data, as: UTF8.self))
        } catch let error as JSONParseError {
            throw ServiceError.value(error.message)
        }
        guard case .object(let object) = parsed else {
            throw ServiceError.value("calibration catalogue is not a JSON object")
        }
        let foundFormat = try requireString(object, "format", "catalogue")
        guard foundFormat == format else {
            throw ServiceError.value("calibration catalogue format \(foundFormat) is not \(format)")
        }
        let foundVersion = try requireInt(object, "version", "catalogue")
        guard foundVersion == version else {
            throw ServiceError.value("calibration catalogue version \(foundVersion) is not \(version)")
        }

        guard let groupValues = object["groups"]?.arrayValue else {
            throw ServiceError.value("calibration catalogue: groups must be an array")
        }
        var groups: [Group] = []
        for item in groupValues {
            guard case .object(let entry) = item else {
                throw ServiceError.value("calibration catalogue: group is not an object")
            }
            groups.append(Group(
                key: try requireString(entry, "key", "group"),
                label: try requireString(entry, "label", "group")))
        }

        guard let stockValues = object["stocks"]?.arrayValue else {
            throw ServiceError.value("calibration catalogue: stocks must be an array")
        }
        var stocks: [Stock] = []
        for item in stockValues {
            guard case .object(let entry) = item else {
                throw ServiceError.value("calibration catalogue: stock is not an object")
            }
            stocks.append(Stock(
                key: try requireString(entry, "key", "stock"),
                displayName: try requireString(entry, "display_name", "stock"),
                label: try requireString(entry, "label", "stock"),
                route: try requireString(entry, "route", "stock"),
                available: try requireBool(entry, "available", "stock"),
                reason: try requireString(entry, "reason", "stock"),
                paper: try optionalString(entry, "paper", "stock"),
                paperToken: try optionalString(entry, "paper_token", "stock"),
                paperLabel: try requireString(entry, "paper_label", "stock"),
                defaultLight: try requireString(entry, "default_light", "stock"),
                cubePrefix: try optionalString(entry, "cube_prefix", "stock"),
                stem: try optionalString(entry, "stem", "stock")))
        }

        guard let guessValues = object["guess"]?.arrayValue else {
            throw ServiceError.value("calibration catalogue: guess must be an array")
        }
        var guess: [GuessRule] = []
        for item in guessValues {
            guard case .object(let entry) = item else {
                throw ServiceError.value("calibration catalogue: guess entry is not an object")
            }
            let stock = try requireString(entry, "stock", "guess")
            guard let names = entry["names"]?.arrayValue else {
                throw ServiceError.value("calibration catalogue: guess names must be an array")
            }
            var list: [String] = []
            for name in names {
                guard case .string(let text) = name else {
                    throw ServiceError.value("calibration catalogue: guess name must be a string")
                }
                list.append(text)
            }
            guess.append(GuessRule(stock: stock, names: list))
        }

        let paperTokens = try requirePairs(object["papers"]?["tokens"], "papers.tokens")
        let paperLabels = try requirePairs(object["papers"]?["labels"], "papers.labels")

        guard let lightValues = object["lights"]?.arrayValue else {
            throw ServiceError.value("calibration catalogue: lights must be an array")
        }
        var lights: [Light] = []
        for item in lightValues {
            guard case .object(let entry) = item else {
                throw ServiceError.value("calibration catalogue: light is not an object")
            }
            lights.append(Light(
                label: try requireString(entry, "label", "light"),
                token: try requireString(entry, "token", "light")))
        }

        guard let cameraValues = object["published_cameras"]?.arrayValue else {
            throw ServiceError.value("calibration catalogue: published_cameras must be an array")
        }
        var published: [PublishedCamera] = []
        for item in cameraValues {
            guard case .object(let entry) = item else {
                throw ServiceError.value("calibration catalogue: camera is not an object")
            }
            published.append(PublishedCamera(
                name: try requireString(entry, "name", "camera"),
                label: try requireString(entry, "label", "camera")))
        }

        let ecn2Cube = try requireString(object, "ecn2_cube", "catalogue")

        guard let dctlObject = object["dctl"]?.objectValue else {
            throw ServiceError.value("calibration catalogue: dctl must be an object")
        }
        var dctl: [String: [DctlFile]] = [:]
        for (route, value) in dctlObject.pairs {
            guard let entries = value.arrayValue else {
                throw ServiceError.value("calibration catalogue: dctl.\(route) must be an array")
            }
            var files: [DctlFile] = []
            for item in entries {
                guard case .object(let entry) = item else {
                    throw ServiceError.value("calibration catalogue: dctl entry is not an object")
                }
                files.append(DctlFile(
                    key: try requireString(entry, "key", "dctl"),
                    label: try requireString(entry, "label", "dctl"),
                    path: try requireString(entry, "path", "dctl")))
            }
            dctl[route] = files
        }

        guard let reportObject = object["report"]?.objectValue else {
            throw ServiceError.value("calibration catalogue: report must be an object")
        }
        guard let caveatsObject = reportObject["caveats"]?.objectValue else {
            throw ServiceError.value("calibration catalogue: report.caveats must be an object")
        }
        let reportInfo = ReportInfo(
            heldOut: try requireString(reportObject, "held_out", "report"),
            compiledTolerance: try requireDouble(reportObject, "compiled_tol", "report"),
            dmax: try requireDouble(reportObject, "dmax", "report"),
            caveatsC41: try requireStrings(caveatsObject["c41"], "report.caveats.c41"),
            caveatsECN2: try requireStrings(caveatsObject["ecn2"], "report.caveats.ecn2"),
            caveatsECN2Crosstalk: try requireStrings(
                caveatsObject["ecn2_crosstalk"], "report.caveats.ecn2_crosstalk"))

        guard let colourObject = object["colour"]?.objectValue else {
            throw ServiceError.value("calibration catalogue: colour must be an object")
        }
        guard let adxObject = colourObject["adx"]?.objectValue else {
            throw ServiceError.value("calibration catalogue: colour.adx must be an object")
        }
        guard let lutValues = adxObject["lut_1d"]?.arrayValue else {
            throw ServiceError.value("calibration catalogue: colour.adx.lut_1d must be an array")
        }
        var lut: [[Double]] = []
        for row in lutValues {
            let numbers = try requireDoubles(row, nil, "colour.adx.lut_1d")
            guard numbers.count == 2 else {
                throw ServiceError.value("calibration catalogue: colour.adx.lut_1d row needs 2 numbers")
            }
            lut.append(numbers)
        }
        let colour = ColourConstants(
            p3ToSRGB: try requireDoubles(colourObject["p3_to_srgb"], 9, "colour.p3_to_srgb"),
            p3RGBToXYZ: try requireDoubles(colourObject["p3_rgb_to_xyz"], 9, "colour.p3_rgb_to_xyz"),
            p3XYZToRGB: try requireDoubles(colourObject["p3_xyz_to_rgb"], 9, "colour.p3_xyz_to_rgb"),
            srgbXYZToRGB: try requireDoubles(
                colourObject["srgb_xyz_to_rgb"], 9, "colour.srgb_xyz_to_rgb"),
            p3Whitepoint: try requireDoubles(
                colourObject["p3_whitepoint"], 3, "colour.p3_whitepoint"),
            srgbEncodeThreshold: try requireDouble(
                colourObject, "srgb_encode_threshold", "colour"),
            srgbDecodeThreshold: try requireDouble(
                colourObject, "srgb_decode_threshold", "colour"),
            acesToXYZD65: try requireDoubles(
                colourObject["aces_to_xyz_d65"], 9, "colour.aces_to_xyz_d65"),
            cddToCID: try requireDoubles(adxObject["cdd_to_cid"], 9, "colour.adx.cdd_to_cid"),
            expToACES: try requireDoubles(adxObject["exp_to_aces"], 9, "colour.adx.exp_to_aces"),
            lut1D: lut,
            refPt: try requireDouble(adxObject, "ref_pt", "colour.adx"),
            adxScale: try requireDoubles(adxObject["scale"], 3, "colour.adx.scale"),
            adxCv0: try requireDouble(adxObject, "cv0", "colour.adx"))

        return CalibrationCatalogue(
            format: foundFormat, version: foundVersion, projectRoot: projectRoot,
            groups: groups, stocks: stocks, guess: guess,
            paperTokens: paperTokens, paperLabels: paperLabels,
            lights: lights, publishedCameras: published,
            ecn2Cube: ecn2Cube, dctl: dctl, report: reportInfo, colour: colour)
    }

    private init(
        format: String, version: Int, projectRoot: String,
        groups: [Group], stocks: [Stock], guess: [GuessRule],
        paperTokens: [NamedPair], paperLabels: [NamedPair],
        lights: [Light], publishedCameras: [PublishedCamera],
        ecn2Cube: String, dctl: [String: [DctlFile]],
        report: ReportInfo, colour: ColourConstants
    ) {
        self.format = format
        self.version = version
        self.projectRoot = projectRoot
        self.groups = groups
        self.stocks = stocks
        self.guess = guess
        self.paperTokens = paperTokens
        self.paperLabels = paperLabels
        self.lights = lights
        self.publishedCameras = publishedCameras
        self.ecn2Cube = ecn2Cube
        self.dctl = dctl
        self.report = report
        self.colour = colour
        var index: [String: Stock] = [:]
        for stock in stocks { index[stock.key] = stock }
        self.stockIndex = index
    }

    private static func requireDouble(_ object: JSONObject, _ key: String, _ context: String) throws -> Double {
        guard let value = object[key], let number = value.doubleValue else {
            throw ServiceError.value("calibration catalogue: \(context).\(key) must be a number")
        }
        return number
    }

    private static func requireDoubles(_ value: JSONValue?, _ count: Int?, _ context: String) throws -> [Double] {
        guard let items = value?.arrayValue else {
            throw ServiceError.value("calibration catalogue: \(context) must be an array")
        }
        if let count, items.count != count {
            throw ServiceError.value("calibration catalogue: \(context) needs \(count) numbers")
        }
        var out: [Double] = []
        for item in items {
            guard let number = item.doubleValue else {
                throw ServiceError.value("calibration catalogue: \(context) must hold numbers")
            }
            out.append(number)
        }
        return out
    }

    private static func requireStrings(_ value: JSONValue?, _ context: String) throws -> [String] {
        guard let items = value?.arrayValue else {
            throw ServiceError.value("calibration catalogue: \(context) must be an array")
        }
        var out: [String] = []
        for item in items {
            guard case .string(let text) = item else {
                throw ServiceError.value("calibration catalogue: \(context) must hold strings")
            }
            out.append(text)
        }
        return out
    }

    private static func requireString(_ object: JSONObject, _ key: String, _ context: String) throws -> String {
        guard let value = object[key], case .string(let text) = value else {
            throw ServiceError.value("calibration catalogue: \(context).\(key) must be a string")
        }
        return text
    }

    private static func optionalString(_ object: JSONObject, _ key: String, _ context: String) throws -> String? {
        guard let value = object[key], !value.isNull else { return nil }
        guard case .string(let text) = value else {
            throw ServiceError.value("calibration catalogue: \(context).\(key) must be a string or null")
        }
        return text
    }

    private static func requireBool(_ object: JSONObject, _ key: String, _ context: String) throws -> Bool {
        guard let value = object[key], case .bool(let flag) = value else {
            throw ServiceError.value("calibration catalogue: \(context).\(key) must be a boolean")
        }
        return flag
    }

    private static func requireInt(_ object: JSONObject, _ key: String, _ context: String) throws -> Int {
        guard let value = object[key], case .int(let number) = value else {
            throw ServiceError.value("calibration catalogue: \(context).\(key) must be an integer")
        }
        return number
    }

    private static func requirePairs(_ value: JSONValue?, _ context: String) throws -> [NamedPair] {
        guard let object = value?.objectValue else {
            throw ServiceError.value("calibration catalogue: \(context) must be an object")
        }
        var pairs: [NamedPair] = []
        for (name, entry) in object.pairs {
            guard case .string(let text) = entry else {
                throw ServiceError.value("calibration catalogue: \(context).\(name) must be a string")
            }
            pairs.append(NamedPair(name: name, value: text))
        }
        return pairs
    }

    private static func isDirectory(_ path: String) -> Bool {
        var info = stat()
        let status = path.withCString { stat($0, &info) }
        return status == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    // MARK: - Stock choices

    public func stock(_ key: String) -> Stock? {
        stockIndex[key]
    }

    public func stockGroups() -> [StockGroup] {
        groups.map { group in
            let choices = stocks
                .filter { $0.available && $0.route == group.key }
                .map { StockChoice(key: $0.key, name: $0.label, available: true, reason: "") }
            return StockGroup(key: group.key, label: group.label, stocks: choices)
        }
    }

    public func stockGroupsJSON() -> JSONValue {
        .array(stockGroups().map(\.jsonValue))
    }

    public func stockLabel(key: String, name: String) -> String {
        stockIndex[key]?.route == "ecn2" ? "Vision3 \(key)" : name
    }

    /// colorchecker_calibration_gui.guess_stock: the stock whose name stands
    /// as whole words in the folder name; nil without one, or with two.
    public func guessStock(_ folderName: String) -> String? {
        var names: [String: String] = [:]
        for rule in guess {
            for name in rule.names {
                names[CalibrationCatalogue.joinWords(CalibrationCatalogue.guessWords(name)[...])] = rule.stock
            }
        }
        let words = CalibrationCatalogue.guessWords(folderName)
        var found = Set<String>()
        for first in words.indices {
            for last in first..<words.count {
                if let stock = names[CalibrationCatalogue.joinWords(words[first...last])] { found.insert(stock) }
            }
        }
        return found.count == 1 ? found.first : nil
    }

    /// The words of a name, lower case; the parentheses of a display name
    /// hold a film code, not a part of the name.
    private static func guessWords(_ text: String) -> [[UInt8]] {
        let scalars = Array(text.lowercased().unicodeScalars)
        var words: [[UInt8]] = []
        var word: [UInt8] = []
        var at = 0
        while at < scalars.count {
            let value = scalars[at].value
            if (48...57).contains(value) || (97...122).contains(value) {
                word.append(UInt8(value))
            } else {
                if !word.isEmpty { words.append(word); word = [] }
                if value == 40,
                   let end = scalars[at...].firstIndex(where: { $0.value == 41 || $0.value == 10 }),
                   scalars[end].value == 41 {
                    at = end
                }
            }
            at += 1
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    /// The words as one text; a border between two digits stays, so "2 50D"
    /// is not "250D".
    private static func joinWords(_ words: ArraySlice<[UInt8]>) -> String {
        func isDigit(_ byte: UInt8?) -> Bool { byte.map { (48...57).contains($0) } ?? false }
        var out: [UInt8] = []
        for word in words {
            if isDigit(out.last), isDigit(word.first) { out.append(32) }
            out += word
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// colorchecker_calibration_gui.camera_choices,
    /// then camera ordering. C-41 needs the Status M cube and the
    /// camera's SSF file; ECN-2 needs builds/<name>/ecn2/Vision3 to ADX16.cube.
    public func cameras(_ stock: String) -> [String] {
        guard let entry = stockIndex[stock] else { return [] }
        let builds = PyPath.join(projectRoot, "builds")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: builds) else {
            return []
        }
        var found: [String] = []
        for name in names {
            if name.hasPrefix("_") { continue }
            let folder = PyPath.join(builds, name)
            guard CalibrationCatalogue.isDirectory(folder) else { continue }
            if entry.route == "ecn2" {
                let cube = PyPath.join(folder, ecn2Cube)
                if PyPath.isRegularFile(cube) { found.append(name) }
            } else {
                guard let prefix = entry.cubePrefix else { continue }
                let cube = PyPath.join(root: folder, "c41", "\(prefix)_StatusM.cube")
                let ssf = PyPath.join(projectRoot, "data/cameras/\(name)_ssf.json")
                if PyPath.isRegularFile(cube) && PyPath.isRegularFile(ssf) {
                    found.append(name)
                }
            }
        }
        let available = Set(found)
        var ordered: [String] = []
        var used = Set<String>()
        for camera in publishedCameras.map(\.name)
        where available.contains(camera) && !used.contains(camera) {
            ordered.append(camera)
            used.insert(camera)
        }
        for name in found.sorted(by: PyFile.stringLess) where !used.contains(name) {
            ordered.append(name)
        }
        return ordered
    }

    // MARK: - Papers and lights

    /// colorchecker_calibration_gui.paper_text
    /// without its "Paper: " prefix.
    public func paperLabel(_ stock: String?) throws -> String {
        guard let stock, !stock.isEmpty else { return "-" }
        guard let entry = stockIndex[stock] else {
            throw ServiceError("KeyError", PyText.pythonReprString(stock))
        }
        return entry.paperLabel
    }

    public func paperText(_ stock: String?) throws -> String {
        "Paper: " + (try paperLabel(stock))
    }

    /// colorchecker_calibration_gui.paper_or_none: print paper token of a
    /// C-41 stock, nil for an ECN-2 stock.
    public func paperOrNone(_ stock: String?) throws -> String? {
        guard let stock else {
            throw ServiceError("KeyError", "None")
        }
        guard let entry = stockIndex[stock] else {
            throw ServiceError("KeyError", PyText.pythonReprString(stock))
        }
        return entry.route == "ecn2" ? nil : entry.paperToken
    }

    public func defaultLight(_ stock: String?) -> String {
        guard let stock, let entry = stockIndex[stock] else { return "daylight" }
        return entry.defaultLight
    }

    /// calibration.colour_matrix_cube_path: the stock's cube for scanner when
    /// the calibration accepts the stock, the table is offered and the cube
    /// exists.
    public func colourMatrixCubePath(
        _ stock: String?, scanner: String = "own"
    ) -> String? {
        guard scanner == "own" || scanner == "sp3000" else { return nil }
        guard let stock, !stock.isEmpty, let entry = stockIndex[stock],
              entry.route == "c41", entry.available, let prefix = entry.cubePrefix else {
            return nil
        }
        let paper = entry.paperToken ?? ""
        let tables: [(String, String)] =
            (paper == "Minilab" || paper == "MinilabSP3000")
                ? [("own", "Minilab"), ("sp3000", "MinilabSP3000")]
                : [("own", paper)]
        guard let token = tables.first(where: { $0.0 == scanner })?.1 else { return nil }
        let path = PyPath.join(
            projectRoot, "builds/print/DisplayP3/\(prefix)_\(token)_DisplayP3.cube")
        return PyPath.isRegularFile(path) ? path : nil
    }

    /// calibration.colour_matrix_available.
    public func colourMatrixAvailable(_ stock: String?, scanner: String = "own") -> Bool {
        colourMatrixCubePath(stock, scanner: scanner) != nil
    }

    // MARK: - DCTL text

    public func path(_ relative: String) -> String {
        PyPath.join(projectRoot, relative)
    }

    public func dctlFiles(route: String) -> [DctlFile] {
        dctl[route] ?? []
    }

    public func dctlFile(route: String, key: String) -> DctlFile? {
        dctl[route]?.first { $0.key == key }
    }

    /// {} when the file is missing or unreadable.
    public func parseDctl(route: String, key: String) -> [Control] {
        guard let file = dctlFile(route: route, key: key) else { return [] }
        let full = path(file.path)
        guard PyPath.isRegularFile(full) else { return [] }
        return (try? CalibrationCatalogue.parseControls(path: full)) ?? []
    }

    /// colorchecker_calibration.parse_controls: DEFINE_UI_PARAMS records in
    /// file order.
    public static func parseControls(path: String) throws -> [Control] {
        guard PyPath.isRegularFile(path) else {
            throw ServiceError.os(PyPath.osErrorText(errno: ENOENT, filename: path))
        }
        let raw: String
        do {
            raw = String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self)
        } catch {
            throw ServiceError.os("\(error)")
        }
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let name = PyPath.posixPathString(path).split(separator: "/").last.map(String.init) ?? path
        var controls: [Control] = []
        var indexByKey: [String: Int] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let parsed = parseUILine(String(line)) else { continue }
            let control = try buildControl(
                fileName: name, controlName: parsed.name, label: parsed.label,
                type: parsed.type, rest: parsed.rest)
            if let position = indexByKey[control.name] {
                controls[position] = control
            } else {
                indexByKey[control.name] = controls.count
                controls.append(control)
            }
        }
        if controls.isEmpty {
            throw ServiceError.runtime("ABORT: \(name): no DEFINE_UI_PARAMS found")
        }
        return controls
    }

    private static func parseUILine(
        _ line: String
    ) -> (name: String, label: String, type: String, rest: String)? {
        let scalars = Array(line.unicodeScalars)
        let prefix = Array("DEFINE_UI_PARAMS(".unicodeScalars)
        guard scalars.count > prefix.count else { return nil }
        for index in 0..<prefix.count where scalars[index] != prefix[index] {
            return nil
        }
        var end = scalars.count
        while end > 0 && PyText.isWhitespace(scalars[end - 1]) { end -= 1 }
        guard end > prefix.count, scalars[end - 1] == ")" else { return nil }
        let close = end - 1
        var cursor = prefix.count
        func skipSpace() {
            while cursor < close && PyText.isWhitespace(scalars[cursor]) { cursor += 1 }
        }
        func isWord(_ scalar: Unicode.Scalar) -> Bool {
            let value = scalar.value
            return (value >= 48 && value <= 57) || (value >= 65 && value <= 90)
                || (value >= 97 && value <= 122) || value == 95
        }
        skipSpace()
        let nameStart = cursor
        while cursor < close, isWord(scalars[cursor]) { cursor += 1 }
        guard cursor > nameStart else { return nil }
        let name = String(String.UnicodeScalarView(scalars[nameStart..<cursor]))
        skipSpace()
        guard cursor < close, scalars[cursor] == "," else { return nil }
        cursor += 1
        skipSpace()
        let labelStart = cursor
        while cursor < close, scalars[cursor] != "," { cursor += 1 }
        guard cursor > labelStart, cursor < close else { return nil }
        let label = PyText.strip(
            String(String.UnicodeScalarView(scalars[labelStart..<cursor])))
        cursor += 1
        skipSpace()
        let typeStart = cursor
        let typePrefix = Array("DCTLUI_".unicodeScalars)
        guard close - cursor > typePrefix.count else { return nil }
        for index in 0..<typePrefix.count
        where scalars[cursor + index] != typePrefix[index] { return nil }
        cursor += typePrefix.count
        let tailStart = cursor
        while cursor < close, isWord(scalars[cursor]) { cursor += 1 }
        guard cursor > tailStart else { return nil }
        let type = String(String.UnicodeScalarView(scalars[typeStart..<cursor]))
        skipSpace()
        guard cursor < close, scalars[cursor] == "," else { return nil }
        cursor += 1
        skipSpace()
        let rest = String(String.UnicodeScalarView(scalars[cursor..<close]))
        return (name, label, type, rest)
    }

    private static func buildControl(
        fileName: String, controlName: String, label: String, type: String, rest: String
    ) throws -> Control {
        func parseNumber(_ text: String) throws -> Double {
            guard let value = PyText.parseFloatString(text), value.isFinite || !text.isEmpty else {
                throw ServiceError.value(
                    "could not convert string to float: \(PyText.pythonReprString(text))")
            }
            return value
        }
        switch type {
        case "DCTLUI_SLIDER_FLOAT":
            let parts = pythonSplit(rest, ",")
            guard parts.count == 4 else {
                throw ServiceError.runtime(
                    "ABORT: \(fileName): slider \(controlName) has \(parts.count) numbers")
            }
            let values = try parts.map { try parseNumber($0) }
            return Control(
                name: controlName, label: label, type: type, defaultValue: values[0],
                min: values[1], max: values[2], step: values[3], ids: [], labels: [])
        case "DCTLUI_CHECK_BOX":
            let value = try parseNumber(PyText.strip(rest))
            return Control(
                name: controlName, label: label, type: type, defaultValue: value,
                min: nil, max: nil, step: nil, ids: [], labels: [])
        case "DCTLUI_COMBO_BOX":
            let lists = braceGroups(rest)
            guard lists.count == 2 else {
                throw ServiceError.runtime(
                    "ABORT: \(fileName): combo \(controlName) has \(lists.count) lists")
            }
            let ids = pythonSplit(lists[0], ",").map(PyText.strip)
            let labels = pythonSplit(lists[1], ",").map(PyText.strip)
            guard ids.count == labels.count else {
                throw ServiceError.runtime(
                    "ABORT: \(fileName): combo \(controlName) has \(ids.count) identifiers and \(labels.count) labels")
            }
            let first = pythonSplit(rest, ",").first ?? ""
            let value = try parseNumber(first)
            return Control(
                name: controlName, label: label, type: type, defaultValue: value,
                min: nil, max: nil, step: nil, ids: ids, labels: labels)
        default:
            throw ServiceError.runtime(
                "ABORT: \(fileName): control \(controlName) has unknown type \(type)")
        }
    }

    private static func pythonSplit(_ text: String, _ separator: Character) -> [String] {
        let separatorScalar = separator.unicodeScalars.first!
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == separatorScalar {
                parts.append(String(current))
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        parts.append(String(current))
        return parts
    }

    private static func braceGroups(_ text: String) -> [String] {
        var groups: [String] = []
        let scalars = Array(text.unicodeScalars)
        var index = 0
        while index < scalars.count {
            if scalars[index] == "{" {
                var end = index + 1
                while end < scalars.count && scalars[end] != "}" { end += 1 }
                if end < scalars.count {
                    groups.append(String(String.UnicodeScalarView(scalars[(index + 1)..<end])))
                    index = end + 1
                    continue
                }
            }
            index += 1
        }
        return groups
    }
}
