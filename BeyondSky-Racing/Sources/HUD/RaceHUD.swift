import BeyondSky
import CoreGraphics
import Foundation

/// The visual language of the HUD.
///
/// The scene is warm — golden hour, ocean, sun. So the interface is cool and
/// technical against it: cyan reads as sea, and it separates cleanly from the
/// orange of the light.
enum HUDTheme {
    /// The panel background.
    static let panel = SIMD4<Float>(0.043, 0.055, 0.098, 0.72)
    /// The primary text colour.
    static let text = SIMD4<Float>(0.949, 0.961, 0.969, 1.0)
    /// The dimmed text colour, used for secondary information.
    static let dim = SIMD4<Float>(0.949, 0.961, 0.969, 0.45)
    /// The accent colour.
    static let accent = SIMD4<Float>(0.298, 0.788, 0.941, 1.0)
    /// The warning colour.
    static let warning = SIMD4<Float>(1.0, 0.718, 0.012, 1.0)
    /// The danger colour.
    static let danger = SIMD4<Float>(0.902, 0.224, 0.275, 1.0)
}

/// The in-race heads-up display.
///
/// The HUD is drawn by the engine's overlay renderer, one batched draw call, on top
/// of the game. It is deliberately sparse: a racing telemetry overlay, not a
/// dashboard full of clutter.
struct RaceHUD {
    /// The state the HUD renders.
    private struct Display {
        var position: Int = 1
        var totalCars: Int = 5
        var lap: Int = 1
        var totalLaps: Int = 2
        var speedKPH: Float = 0
        var gear: Int = 1
        var rpm: Float = 900
        var currentLapTime: Float = 0
        var lastLapTime: Float = 0
        var bestLapTime: Float = 0
        var entityCount: Int = 0
        var framesPerSecond: Float = 60
        var renderScale: Float = 1
        var countdownRemaining: Float = 0
        var seed: String = ""
        var phase: RaceState.Phase = .idle
    }

    private var display = Display()

    /// Refreshes the HUD from the simulation.
    mutating func update(from race: RaceState, world: World) {
        display.position = race.playerPosition
        display.totalCars = race.cars.count
        display.lap = race.currentLap
        display.totalLaps = race.totalLaps
        display.speedKPH = race.playerSpeedKPH
        display.gear = race.playerGear
        display.rpm = race.playerRPM
        display.currentLapTime = race.currentLapTime
        display.lastLapTime = race.lastLapTime
        display.bestLapTime = race.bestLapTime
        display.entityCount = world.entityCount
        display.countdownRemaining = race.countdownRemaining
        display.phase = race.phase
    }

    /// Draws the HUD into the overlay.
    func draw(into overlay: OverlayRenderer, in size: CGSize) {
        let width = Float(size.width)
        let height = Float(size.height)

        drawSpeedCluster(into: overlay, width: width, height: height)
        drawTelemetryLine(into: overlay, width: width, height: height)
        drawTimingPanel(into: overlay, width: width, height: height)
        drawPositionAndLap(into: overlay, width: width, height: height)
        drawCentreMessage(into: overlay, width: width, height: height)
    }

    // MARK: Speed cluster

    private func drawSpeedCluster(into overlay: OverlayRenderer, width: Float, height: Float) {
        let speedText = String(format: "%.0f", display.speedKPH)
        let origin = CGPoint(x: CGFloat(width - 210), y: CGFloat(height - 190))

        overlay.text(
            speedText,
            at: origin,
            color: HUDTheme.text,
            scale: 3.4,
            alignment: .right
        )

        let speedWidth = overlay.width(of: speedText, scale: 3.4)
        overlay.text(
            "KM/H",
            at: CGPoint(x: CGFloat(width - 24), y: CGFloat(height - 118)),
            color: HUDTheme.dim,
            scale: 1.1,
            alignment: .right
        )

        // The gear, in a box beside the speed.
        let gearBox = CGRect(
            x: CGFloat(width - 118),
            y: CGFloat(height - 196),
            width: 64,
            height: 74
        )
        overlay.fill(rect: gearBox, color: HUDTheme.panel)
        overlay.stroke(rect: gearBox, thickness: 2, color: HUDTheme.accent)
        overlay.text(
            "\(display.gear)",
            at: CGPoint(x: gearBox.midX, y: gearBox.minY + 18),
            color: HUDTheme.accent,
            scale: 2.2,
            alignment: .center
        )

        // The rev counter arc.
        drawRevCounter(into: overlay, origin: CGPoint(x: CGFloat(width - 210), y: CGFloat(height - 120)))
        _ = speedWidth
    }

    private func drawRevCounter(into overlay: OverlayRenderer, origin: CGPoint) {
        let radius: Float = 96
        let thickness: Float = 7
        let segments = 40

        let normalized = min(1, max(0, (display.rpm - 900) / 7200))

        for index in 0..<segments {
            let t = Float(index) / Float(segments)
            let angle = Float.pi * (1.15 - t * 1.3)
            let x = origin.x + CGFloat(cos(angle) * radius)
            let y = origin.y + CGFloat(sin(angle) * radius)

            let lit = t <= normalized
            let inRedline = t > 0.82

            let color: SIMD4<Float>
            if !lit {
                color = SIMD4<Float>(1, 1, 1, 0.10)
            } else if inRedline {
                color = HUDTheme.danger
            } else {
                color = HUDTheme.accent
            }

            let point = CGFloat(thickness)
            overlay.fill(
                rect: CGRect(x: x - point / 2, y: y - point / 2,
                             width: point, height: point),
                color: color
            )
        }
    }

    // MARK: Telemetry line

    private func drawTelemetryLine(into overlay: OverlayRenderer, width: Float, height: Float) {
        let fps = String(format: "%.0f", display.framesPerSecond)
        let text = "\(display.entityCount) entities · \(fps) fps · \(String(format: "%.1f", display.renderScale))× internal"

        overlay.fill(
            rect: CGRect(x: 24, y: CGFloat(height - 46), width: 470, height: 26),
            color: HUDTheme.panel
        )
        overlay.text(
            text,
            at: CGPoint(x: 34, y: CGFloat(height - 42)),
            color: HUDTheme.dim,
            scale: 1.0
        )
    }

    // MARK: Timing

    private func drawTimingPanel(into overlay: OverlayRenderer, width: Float, height: Float) {
        let origin = CGPoint(x: CGFloat(width - 230), y: 28)

        let rows: [(String, String, SIMD4<Float>)] = [
            ("LAP", "\(display.lap)/\(display.totalLaps)", HUDTheme.text),
            ("CURRENT", RaceState.format(display.currentLapTime), HUDTheme.text),
            ("LAST", RaceState.format(display.lastLapTime), HUDTheme.dim),
            ("BEST", RaceState.format(display.bestLapTime), HUDTheme.accent),
        ]

        for (index, row) in rows.enumerated() {
            let y = origin.y + CGFloat(index) * 26
            overlay.text(row.0, at: CGPoint(x: origin.x, y: y), color: HUDTheme.dim, scale: 1.0)
            overlay.text(
                row.1,
                at: CGPoint(x: origin.x + 190, y: y),
                color: row.2,
                scale: 1.2,
                alignment: .right
            )
        }
    }

    // MARK: Position and lap

    private func drawPositionAndLap(into overlay: OverlayRenderer, width: Float, height: Float) {
        overlay.text(
            "P\(display.position)",
            at: CGPoint(x: 28, y: 30),
            color: HUDTheme.text,
            scale: 2.6
        )

        let of = "/\(display.totalCars)"
        overlay.text(
            of,
            at: CGPoint(x: 28 + CGFloat(overlay.width(of: "P\(display.position)", scale: 2.6)), y: 40),
            color: HUDTheme.dim,
            scale: 1.2
        )
    }

    // MARK: Centre message

    private func drawCentreMessage(into overlay: OverlayRenderer, width: Float, height: Float) {
        switch display.phase {
        case .countdown:
            let value = Int(ceil(display.countdownRemaining))
            let text = value > 0 ? "\(value)" : "GO"
            overlay.text(
                text,
                at: CGPoint(x: CGFloat(width / 2), y: CGFloat(height / 2) - 60),
                color: display.countdownRemaining < 0.5 ? HUDTheme.accent : HUDTheme.text,
                scale: 4.0,
                alignment: .center
            )

        case .racing, .idle, .finished:
            break
        }
    }
}
