import Foundation

private let countLineRegex = try! NSRegularExpression(pattern: #"^\s*\((\d+)/(\d+)\)\s*(.*)"#)
private let durationRegex = try! NSRegularExpression(
    pattern: #"\(\s*([0-9]+(?:\.[0-9]+)?)\s*s(?:ec(?:onds?)?)?\s*\)"#)
private let bracketLabelRegex = try! NSRegularExpression(pattern: #"^\s*\[([^\]]+)\]"#)
private let arrowDestRegex = try! NSRegularExpression(pattern: #"->\s*([^\s(]+)"#)
private let exrFileRegex = try! NSRegularExpression(
    pattern: #"\b(plain|\d{4})\.exr\b"#, options: [.caseInsensitive])
private let bracketFrameRegex = try! NSRegularExpression(pattern: #"\[(\d{4})\]"#)

private func regexGroups(_ regex: NSRegularExpression, _ text: String,
                         from: Int = 0) -> [String]? {
    let ns = text as NSString
    let range = NSRange(location: from, length: ns.length - from)
    guard let match = regex.firstMatch(in: text, options: [], range: range) else {
        return nil
    }
    var groups: [String] = []
    for index in 0..<match.numberOfRanges {
        let groupRange = match.range(at: index)
        if groupRange.location == NSNotFound {
            groups.append("")
        } else {
            groups.append(ns.substring(with: groupRange))
        }
    }
    return groups
}

private func regexFirstMatch(_ regex: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
    let ns = text as NSString
    return regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length))
}

private func groups(_ text: String, _ match: NSTextCheckingResult) -> [String] {
    let ns = text as NSString
    var out: [String] = []
    for index in 0..<match.numberOfRanges {
        let range = match.range(at: index)
        out.append(range.location == NSNotFound ? "" : ns.substring(with: range))
    }
    return out
}

private func decimalValue(_ text: String) -> Int? {
    if text.isEmpty { return nil }
    var value = 0
    for scalar in text.unicodeScalars {
        var digit: Int?
        if scalar.value >= 0x30 && scalar.value <= 0x39 {
            digit = Int(scalar.value - 0x30)
        } else if scalar.properties.generalCategory == .decimalNumber,
                  let number = scalar.properties.numericValue,
                  number >= 0, number <= 9, number == number.rounded(.towardZero) {
            digit = Int(number)
        }
        guard let digit = digit else { return nil }
        let (next, overflow) = value.multipliedReportingOverflow(by: 10)
        if overflow { return nil }
        let (sum, addOverflow) = next.addingReportingOverflow(digit)
        if addOverflow { return nil }
        value = sum
    }
    return value
}

func canonicalLabel(_ value: String?) -> String? {
    guard let value = value, !value.isEmpty else { return nil }
    let text = PyText.strip(value)
    let low = text.lowercased()
    if low == "plain" { return "plain" }
    if let number = decimalValue(text) {
        return String(format: "%04d", number)
    }
    var base = ConvertText.pathName(text)
    if base.lowercased().hasSuffix(".exr") {
        base = String(base.dropLast(4))
    }
    if base.lowercased() == "plain" { return "plain" }
    if let number = decimalValue(base) {
        return String(format: "%04d", number)
    }
    return nil
}

/// 'plain' or '0001' named by a count line or
/// a log line, else nil.
public func parseFrameLabel(_ text: String?) -> String? {
    guard let text = text else { return nil }
    if let first = regexFirstMatch(bracketLabelRegex, text) {
        let values = groups(text, first)
        if let label = canonicalLabel(values[1]) {
            return label
        }
    }
    if let first = regexFirstMatch(arrowDestRegex, text) {
        let values = groups(text, first)
        if let label = canonicalLabel(values[1]) {
            return label
        }
    }
    if let first = regexFirstMatch(exrFileRegex, text) {
        let values = groups(text, first)
        return canonicalLabel(values[1])
    }
    return nil
}

/// Per-frame seconds when the event states one.
public func parseDuration(_ text: String?) -> Double? {
    guard let text = text else { return nil }
    guard let first = regexFirstMatch(durationRegex, text) else { return nil }
    let values = groups(text, first)
    return Double(values[1])
}

/// (label, duration) from a count line.
public func parseCountText(_ text: String?) -> (label: String?, duration: Double?) {
    (parseFrameLabel(text), parseDuration(text))
}

/// '0023.exr' when the message or a failure
/// log line names a frame.
public func parseFailedFrame(_ message: String?, lines: [String] = []) -> String? {
    var texts: [String] = [message ?? ""]
    let failureWords = ["error", "fail", "refus", "not written", "incomplete",
                        "abort", "exception", "traceback", "interrupt"]
    for line in lines.reversed() {
        let low = line.lowercased()
        if failureWords.contains(where: { low.contains($0) }) {
            texts.append(line)
        }
    }
    for text in texts {
        if let first = regexFirstMatch(bracketFrameRegex, text) {
            let values = groups(text, first)
            return values[1] + ".exr"
        }
        if let first = regexFirstMatch(exrFileRegex, text) {
            let values = groups(text, first)
            if values[1].lowercased() != "plain" {
                return values[1] + ".exr"
            }
        }
    }
    return nil
}

public func frameNumber(_ label: String?) -> Int? {
    guard let label = label else { return nil }
    if let number = decimalValue(label) {
        return number
    }
    if let first = regexFirstMatch(exrFileRegex, label) {
        let values = groups(label, first)
        if let number = decimalValue(values[1]) {
            return number
        }
    }
    return nil
}

/// Elapsed time as "m:ss".
public func formatElapsed(_ seconds: Double?) -> String {
    var total = 0
    if let seconds = seconds, seconds.isFinite {
        total = max(0, Int(seconds))
    }
    return String(format: "%d:%02d", total / 60, total % 60)
}

private struct OrderedOptionalDoubles {
    private(set) var order: [String] = []
    private var values: [String: Double?] = [:]

    var isEmpty: Bool { order.isEmpty }
    var count: Int { order.count }
    var labels: [String] { order }

    func contains(_ label: String) -> Bool {
        values[label] != nil
    }

    func value(_ label: String) -> Double? {
        values[label] ?? nil
    }

    mutating func set(_ label: String, _ duration: Double?) {
        if values[label] == nil {
            order.append(label)
        }
        values[label] = .some(duration)
    }

    func pairs() -> [(String, Double?)] {
        order.map { ($0, values[$0] ?? nil) }
    }

    func dict() -> JSONObject {
        var out = JSONObject()
        for label in order {
            if let duration = values[label] ?? nil {
                out[label] = .double(duration)
            } else {
                out[label] = .null
            }
        }
        return out
    }

    mutating func reset() {
        order = []
        values = [:]
    }
}

/// Mutable record of one conversion job's
/// protocol events.
public final class ConvertProgress {
    public private(set) var phase: String?
    public private(set) var phases: [String] = []
    private var anchorDone = OrderedOptionalDoubles()
    public private(set) var anchorOrder: [String] = []
    public private(set) var anchorActive: Set<String> = []
    public private(set) var anchorFailed: String?
    private var bakeDone = OrderedOptionalDoubles()
    public private(set) var bakeOrder: [String] = []
    public private(set) var bakeActive: Set<String> = []
    public private(set) var bakeFailed: String?
    public private(set) var started: Set<Int> = []
    public private(set) var startedOrder: [Int] = []
    public private(set) var anchorCounts: (Int, Int) = (0, 0)
    public private(set) var bakeCounts: (Int, Int) = (0, 0)

    public init() {}

    public func reset() {
        phase = nil
        phases = []
        anchorDone.reset()
        anchorOrder = []
        anchorActive = []
        anchorFailed = nil
        bakeDone.reset()
        bakeOrder = []
        bakeActive = []
        bakeFailed = nil
        started = []
        startedOrder = []
        anchorCounts = (0, 0)
        bakeCounts = (0, 0)
    }

    public var anchorDoneDict: JSONObject { anchorDone.dict() }
    public var bakeDoneDict: JSONObject { bakeDone.dict() }

    // MARK: - Signals

    public func onPhase(_ name: String) {
        let text = name
        if !text.isEmpty && (phases.isEmpty || phases.last != text) {
            phases.append(text)
        }
        if !text.isEmpty {
            phase = text
        }
    }

    private func currentStage(_ text: String = "") -> String {
        if phase == "bake" { return "bake" }
        if phase == "anchor" || phase == "measure" { return "anchor" }
        if text.contains(".export-") { return "bake" }
        if text.contains(".anchor-") { return "anchor" }
        return (phase?.isEmpty ?? true) ? "bake" : phase!
    }

    public func onFrameStarted(_ frame: Int) {
        let num = frame
        if bakeFramesDone().contains(num) { return }
        if !started.contains(num) {
            started.insert(num)
            startedOrder.append(num)
        }
    }

    private func markDone(_ stage: String, _ label: String, _ duration: Double?) {
        if stage == "bake" {
            bakeDone.set(label, duration)
            if !bakeOrder.contains(label) { bakeOrder.append(label) }
            bakeActive.remove(label)
            if let num = frameNumber(label) { started.remove(num) }
        } else {
            anchorDone.set(label, duration)
            if !anchorOrder.contains(label) { anchorOrder.append(label) }
            anchorActive.remove(label)
        }
    }

    public func onCount(_ k: Int, _ n: Int, _ text: String) {
        let stage = currentStage(text)
        let (label, duration) = parseCountText(text)
        if stage == "bake" {
            bakeCounts = (k, n)
        } else {
            anchorCounts = (k, n)
        }
        if let label = label {
            markDone(stage, label, duration)
        }
    }

    public func onLog(_ line: String) {
        let scalars = Array(line.unicodeScalars)
        var start = 0
        while start < scalars.count && PyText.isWhitespace(scalars[start]) { start += 1 }
        let stripped = String(String.UnicodeScalarView(scalars[start...]))
        if stripped.hasPrefix("plan:") || stripped.hasPrefix("native path:") {
            return
        }
        if let first = regexFirstMatch(countLineRegex, line) {
            let values = groups(line, first)
            if parseFrameLabel(values[3]) != nil,
               let k = Int(values[1]), let n = Int(values[2]) {
                onCount(k, n, values[3])
                return
            }
        }
        guard let label = parseFrameLabel(line) else { return }
        let low = line.lowercased()
        if ["discard", "removed", "not started"].contains(where: { low.contains($0) }) {
            return
        }
        let stage: String
        if phase == "anchor" || phase == "bake" {
            stage = phase!
        } else {
            if low.contains(".export-") || low.contains("staging") || low.contains("worker") {
                stage = "bake"
            } else if low.contains(".anchor-") || low.contains("temporary")
                        || low.contains("anchor") || label == "plain" {
                stage = "anchor"
            } else {
                stage = bakeDone.isEmpty ? "anchor" : "bake"
            }
        }
        let duration = parseDuration(line)
        if low.contains("error") || low.contains("failed") {
            if parseFailedFrame(line) != nil {
                if stage == "bake" {
                    bakeFailed = label
                } else {
                    anchorFailed = label
                }
            }
            return
        }
        if ["baked", "done", "wrote", "->"].contains(where: { low.contains($0) }) {
            markDone(stage, label, duration)
        } else if ["merging", "baking", "start"].contains(where: { low.contains($0) }) {
            if stage == "bake" {
                if !bakeDone.contains(label) { bakeActive.insert(label) }
            } else if !anchorDone.contains(label) {
                anchorActive.insert(label)
            }
        }
    }

    // MARK: - Views

    public func anchorDoneCount(_ labels: [String]? = nil) -> Int {
        if let labels = labels {
            return labels.filter { anchorDone.contains($0) }.count
        }
        return anchorDone.count
    }

    public func bakeFramesDone() -> Set<Int> {
        var out = Set<Int>()
        for label in bakeDone.labels {
            if let num = frameNumber(label) { out.insert(num) }
        }
        return out
    }

    public func bakeFramesActive() -> Set<Int> {
        let done = bakeFramesDone()
        return started.filter { !done.contains($0) }
    }

    public func bakeFailedFrame() -> Int? {
        frameNumber(bakeFailed)
    }

    public func bakeDurations() -> [(Int, Double)] {
        var order: [Int] = []
        var values: [Int: Double] = [:]
        for label in bakeDone.labels {
            guard let num = frameNumber(label),
                  let duration = bakeDone.value(label) else { continue }
            if values[num] == nil { order.append(num) }
            values[num] = duration
        }
        return order.map { ($0, values[$0]!) }
    }

    public func stagedCount() -> Int {
        bakeOrder.count
    }

    public func activeWorkerCount(_ request: JSONObject?) -> Int {
        if let workers = request?["workers"], case .int(let number) = workers, number > 0 {
            return number
        }
        let count = ConvertPlan.framesFor(request ?? JSONObject())
        return count > 0 ? count : 1
    }
}
