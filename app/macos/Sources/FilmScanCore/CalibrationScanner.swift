import Foundation
import Observation

/// The print table choice: sends `calibrate.scanner_changed` and shows
/// the person's choice until the service reports that table, or answers that it
/// still shows the other one. A strength value the service does not have yet is
/// sent before the switch.
@MainActor
@Observable
public final class CalibrationScannerController {
    public static let op = "calibrate.scanner_changed"
    public nonisolated static let tokens = ["own", "sp3000", "premier"]

    /// `completion` gets the table the service shows after the call, or nil when
    /// the call failed.
    public typealias Transport = @MainActor (
        _ op: String,
        _ scanner: String,
        _ completion: @escaping @MainActor (_ shown: String?) -> Void
    ) -> Void

    /// The token shown in the picker: the person's latest choice while a switch
    /// is under way, otherwise the service's scanner.
    public private(set) var selection: String

    @ObservationIgnored private let transport: Transport
    @ObservationIgnored private var pending: String?
    @ObservationIgnored private var reported: String
    @ObservationIgnored private var generation = 0

    public init(savedValue: String = "own", transport: @escaping Transport) {
        let value = Self.token(savedValue) ?? "own"
        self.selection = value
        self.reported = value
        self.transport = transport
    }

    /// A scanner token the service accepts: `own`, `sp3000` or `premier`.
    public nonisolated static func token(_ raw: String?) -> String? {
        guard let raw, tokens.contains(raw) else { return nil }
        return raw
    }

    /// Switch the Print table: settle the shared strength, show the choice at
    /// once, and send `calibrate.scanner_changed`.
    public func choose(_ token: String, settling strength: CalibrationStrengthController? = nil) {
        guard let token = Self.token(token), token != selection else { return }
        strength?.settle()
        selection = token
        pending = token
        generation += 1
        let call = generation
        transport(Self.op, token) { [weak self] shown in
            self?.answered(call: call, shown: shown)
        }
    }

    /// The reply can come before the snapshot with the new table, so a carried
    /// out switch waits for `sync`. A refused or failed one returns to the table
    /// on the page. Replies to earlier choices do not count.
    private func answered(call: Int, shown: String?) {
        guard call == generation, let choice = pending, shown != choice else { return }
        pending = nil
        selection = Self.token(shown) ?? reported
    }

    /// Follow the service's reported scanner. A stale value never pulls a
    /// switch under way back; the reported choice settles it.
    public func sync(from reported: String) {
        guard let value = Self.token(reported) else { return }
        self.reported = value
        if pending == value {
            pending = nil
        }
        if pending == nil {
            selection = value
        }
    }

    /// Adopt a freshly loaded result's scanner and drop any switch under way.
    public func reset(to reported: String) {
        pending = nil
        generation += 1
        let value = Self.token(reported) ?? "own"
        self.reported = value
        selection = value
    }
}
