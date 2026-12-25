import Foundation
import Observation

/// Orders a Resolve slider's change calls (`calibrate.strength_changed` for the
/// matrix strength, `calibrate.gamma_changed` for Gamma): at most one unanswered
/// call, the newest value next, and a final `live: false` call at the end of a
/// drag or key press. Positions count in steps of `step` (hundredths).
@MainActor
@Observable
public final class CalibrationStrengthController {
    public typealias Transport = @MainActor (
        _ op: String,
        _ argument: String,
        _ value: Double,
        _ live: Bool,
        _ completion: @escaping @MainActor () -> Void
    ) -> Void

    public let op: String
    public let argument: String
    public let lower: Int
    public let upper: Int
    public let step: Double

    /// The slider position in steps of `step`: 0...100 for strength (per cent),
    /// 50...200 for Gamma on the Print Adjustment slider.
    public private(set) var units: Int

    @ObservationIgnored private let transport: Transport
    @ObservationIgnored private let fallback: Int
    @ObservationIgnored private var inFlight = false
    @ObservationIgnored private var pendingLive: Int?
    @ObservationIgnored private var pendingFinal: Int?
    @ObservationIgnored private var interacting = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var generation = 0

    public init(
        op: String,
        argument: String,
        lower: Int,
        upper: Int,
        step: Double,
        savedValue: Double,
        fallback: Int,
        transport: @escaping Transport
    ) {
        self.op = op
        self.argument = argument
        self.lower = lower
        self.upper = upper
        self.step = step > 0 ? step : 0.01
        self.transport = transport
        self.fallback = fallback
        self.units = 0
        self.units = position(for: savedValue)
    }

    /// The matrix strength slider: 0 to 1 in hundredths.
    public convenience init(savedValue: Double = 1.0, transport: @escaping Transport) {
        self.init(
            op: "calibrate.strength_changed",
            argument: "strength",
            lower: 0,
            upper: 100,
            step: 0.01,
            savedValue: savedValue,
            fallback: 100,
            transport: transport
        )
    }

    /// The Gamma slider: the bounds and step of the report's Print Adjustment
    /// slider, from `gamma_link`.
    public static func gamma(
        link: CalibrationGammaLink?,
        savedValue: Double? = nil,
        transport: @escaping Transport
    ) -> CalibrationStrengthController {
        let step = (link?.step ?? 0.01) > 0 ? (link?.step ?? 0.01) : 0.01
        let lower = Int(((link?.min ?? 0.5) / step).rounded())
        let upper = Int(((link?.max ?? 2.0) / step).rounded())
        let fallback = Int((1.0 / step).rounded())
        return CalibrationStrengthController(
            op: "calibrate.gamma_changed",
            argument: "gamma",
            lower: lower,
            upper: max(lower + 1, upper),
            step: step,
            savedValue: savedValue ?? link?.value ?? 1.0,
            fallback: fallback,
            transport: transport
        )
    }

    /// The current slider value (strength 0...1 or Gamma 0.50...2.00).
    public var value: Double {
        Self.scaled(units, step: step)
    }

    /// A call is unanswered or queued.
    public var isBusy: Bool {
        inFlight || pendingLive != nil || pendingFinal != nil
    }

    /// Whether the slider sits on `value`'s position (within one step).
    public func isAt(_ value: Double) -> Bool {
        position(for: value) == units
    }

    /// The slider position of `value` in steps, clamped to the bounds.
    public func position(for value: Double) -> Int {
        guard value.isFinite else { return clamp(fallback) }
        return clamp(Int((value / step).rounded()))
    }

    /// Adopt a freshly loaded result's saved value and drop pending calls.
    public func reset(to savedValue: Double) {
        generation += 1
        inFlight = false
        pendingLive = nil
        pendingFinal = nil
        interacting = false
        dirty = false
        units = position(for: savedValue)
    }

    /// Follow the service's saved value while no call is under way and the
    /// person is not dragging.
    public func sync(from savedValue: Double) {
        guard !interacting, !isBusy else { return }
        units = position(for: savedValue)
    }

    /// Closing the result drops pending calls.
    public func cancel() {
        generation += 1
        inFlight = false
        pendingLive = nil
        pendingFinal = nil
        interacting = false
        dirty = false
    }

    /// Before a Print table switch: send the shown value as the final call when
    /// the service does not have it yet, ahead of the switch. Both tables share it.
    public func settle() {
        let unsent = dirty || pendingLive != nil || pendingFinal != nil
        cancel()
        guard unsent else { return }
        pendingFinal = units
        sendFinal()
    }

    public func beginInteraction() {
        interacting = true
    }

    /// A slider movement while dragging or pressing a key.
    public func sliderChanged(to value: Int) {
        let next = clamp(value)
        units = next
        interacting = true
        dirty = true
        pendingFinal = nil
        if inFlight {
            pendingLive = next
        } else {
            pendingLive = nil
            sendLive(next)
        }
    }

    /// The end of a drag or key press: one call with `live: false`.
    public func sliderEnded() {
        interacting = false
        guard dirty else { return }
        dirty = false
        pendingLive = nil
        pendingFinal = units
        if !inFlight {
            sendFinal()
        }
    }

    /// Reset to a fitted or saved value: one final `live: false` call with it,
    /// queued behind any unanswered call.
    public func restore(to value: Double) {
        let next = position(for: value)
        units = next
        interacting = false
        dirty = false
        pendingLive = nil
        pendingFinal = next
        if !inFlight {
            sendFinal()
        }
    }

    private func sendLive(_ position: Int) {
        inFlight = true
        let token = generation
        transport(op, argument, Self.scaled(position, step: step), true) { [weak self] in
            self?.finished(token: token)
        }
    }

    private func sendFinal() {
        guard let position = pendingFinal else { return }
        pendingFinal = nil
        inFlight = true
        let token = generation
        transport(op, argument, Self.scaled(position, step: step), false) { [weak self] in
            self?.finished(token: token)
        }
    }

    private func finished(token: Int) {
        guard token == generation else { return }
        inFlight = false
        if pendingFinal != nil {
            sendFinal()
        } else if let live = pendingLive {
            pendingLive = nil
            sendLive(live)
        }
    }

    private func clamp(_ value: Int) -> Int {
        min(max(value, lower), upper)
    }

    private static func scaled(_ position: Int, step: Double) -> Double {
        (Double(position) * step * 1_000_000).rounded() / 1_000_000
    }
}
