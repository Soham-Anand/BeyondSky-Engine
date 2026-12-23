/// The fixed-timestep clock.
///
/// The engine's simulation runs in constant steps. Real elapsed time accumulates in
/// the clock and is drained in whole steps, which is what makes the simulation
/// reproducible (see ADR-0008). The fractional remainder is exposed as `alpha`, which
/// the renderer uses to interpolate between the last two simulation states so the
/// visuals stay smooth on a display that isn't running at the simulation rate.

import Foundation

/// Accumulates real time and hands out fixed simulation steps.
public struct FrameClock: Sendable {
    /// The duration of one simulation step, in seconds.
    public let fixedDeltaTime: Float

    /// The maximum number of steps consumed in a single frame.
    ///
    /// This is the "spiral of death" guard. If the machine cannot keep up, the
    /// simulation slows down rather than running an ever-growing backlog.
    public let maximumStepsPerFrame: Int

    private var accumulator: Double = 0
    private var lastTimestamp: UInt64 = 0
    private var started = false

    /// The total number of simulation steps taken since the clock was created.
    public private(set) var tick: UInt64 = 0

    /// The interpolation factor between the last two simulation states, in `0...1`.
    public private(set) var alpha: Float = 0

    public init(fixedDeltaTime: Float = 1.0 / 60.0, maximumStepsPerFrame: Int = 5) {
        self.fixedDeltaTime = fixedDeltaTime
        self.maximumStepsPerFrame = maximumStepsPerFrame
    }

    /// The monotonic time origin, in seconds.
    public static func now() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1e9
    }

    /// Advances the clock to the current time and reports how many simulation steps
    /// should run this frame.
    ///
    /// - Returns: the number of fixed steps to execute.
    @discardableResult
    public mutating func advance(to timestamp: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Int {
        if !started {
            started = true
            lastTimestamp = timestamp
            return 0
        }

        let delta = Double(timestamp &- lastTimestamp) / 1e9
        lastTimestamp = timestamp

        // A negative delta would mean the clock went backwards, which happens when the
        // process is suspended. Clamping to zero keeps the simulation stable.
        accumulator += max(0, delta)

        var steps = 0
        let stepDuration = Double(fixedDeltaTime)

        while accumulator >= stepDuration, steps < maximumStepsPerFrame {
            accumulator -= stepDuration
            steps += 1
        }

        if steps == maximumStepsPerFrame, accumulator >= stepDuration {
            // We hit the clamp. Drop the backlog rather than compounding it, and say so.
            accumulator = 0
            DiagnosticHub.shared.warning("Clock", "Simulation step clamp hit; dropping backlog")
        }

        tick &+= UInt64(steps)
        alpha = Float(accumulator / stepDuration)

        return steps
    }

    /// The real time since the last advance, in seconds.
    public var lastFrameDelta: Double {
        Double(lastTimestamp) / 1e9
    }

    /// Resets the clock, discarding any accumulated time.
    public mutating func reset() {
        accumulator = 0
        started = false
        alpha = 0
    }
}
