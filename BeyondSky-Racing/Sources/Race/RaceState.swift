import BeyondSky

/// The race: laps, positions, timing, and the state machine around them.
struct RaceState {
    /// The phases of a race.
    enum Phase: Sendable {
        case idle
        case countdown
        case racing
        case finished
    }

    /// The current phase.
    private(set) var phase: Phase = .idle

    /// The lap the player is on.
    private(set) var currentLap: Int = 1
    /// The total number of laps.
    let totalLaps: Int = 2

    /// The time remaining on the countdown.
    private(set) var countdownRemaining: Float = 3

    /// The elapsed race time, in seconds.
    private(set) var elapsed: Float = 0
    /// The time of the current lap.
    private(set) var currentLapTime: Float = 0
    /// The time of the last completed lap.
    private(set) var lastLapTime: Float = 0
    /// The best lap time so far.
    private(set) var bestLapTime: Float = 0

    /// The cars in the race, in grid order.
    private(set) var cars: [CarState] = []

    /// The player's speed, in kilometres per hour.
    private(set) var playerSpeedKPH: Float = 0
    /// The player's gear.
    private(set) var playerGear: Int = 1
    /// The player's engine speed, in revolutions per minute.
    private(set) var playerRPM: Float = 900

    /// The circuit being raced.
    private(set) var circuit: Circuit?

    /// The state of one car.
    struct CarState: Sendable {
        var index: Int
        var isPlayer: Bool
        var lapProgress: Float = 0
        var lap: Int = 1
        var speed: Float = 0
        var position: Int = 1
    }

    mutating func reset(circuit: Circuit) {
        self.circuit = circuit
        phase = .countdown
        countdownRemaining = 3
        elapsed = 0
        currentLap = 1
        currentLapTime = 0
        lastLapTime = 0
        bestLapTime = 0
        cars = (0..<5).map { CarState(index: $0, isPlayer: $0 == 0) }
    }

    mutating func update(dt: Float) {
        switch phase {
        case .countdown:
            countdownRemaining -= dt
            if countdownRemaining <= 0 {
                phase = .racing
                countdownRemaining = 0
            }

        case .racing:
            elapsed += dt
            currentLapTime += dt
            updateCars(dt: dt)

        case .idle, .finished:
            break
        }
    }

    /// A placeholder for the vehicle simulation, which arrives with Week 9.
    ///
    /// Until then, the cars move at a plausible speed so the HUD, the timing and the
    /// telemetry window all have something real to display.
    private mutating func updateCars(dt: Float) {
        var random = DeterministicRandom(seed: "racers")

        for index in cars.indices {
            cars[index].lapProgress += dt * 0.02 * (1 + Float(index) * 0.03)
            if cars[index].lapProgress >= 1 {
                cars[index].lapProgress -= 1
                cars[index].lap += 1

                if cars[index].isPlayer {
                    lastLapTime = currentLapTime
                    currentLapTime = 0
                    if bestLapTime == 0 || lastLapTime < bestLapTime {
                        bestLapTime = lastLapTime
                    }
                    currentLap = min(cars[index].lap, totalLaps)
                }
            }

            cars[index].speed = 52 + random.nextFloat(in: -8...8)
        }

        // Positions, by progress.
        let sorted = cars.indices.sorted { cars[$0].lapProgress > cars[$1].lapProgress }
        for (rank, index) in sorted.enumerated() {
            cars[index].position = rank + 1
        }

        if let player = cars.first(where: { $0.isPlayer }) {
            playerSpeedKPH = player.speed * 3.6
            playerGear = max(1, min(6, Int(playerSpeedKPH / 55) + 1))
            let gearRatio = 0.35 + Float(playerGear) * 0.13
            playerRPM = 900 + playerSpeedKPH * gearRatio * 100
        }
    }

    /// The player's position in the race.
    var playerPosition: Int {
        cars.first(where: { $0.isPlayer })?.position ?? 1
    }

    /// Formats a time in seconds as `M:SS.mmm`.
    static func format(_ seconds: Float) -> String {
        guard seconds > 0 else { return "--:--.---" }
        let minutes = Int(seconds) / 60
        let remainder = seconds - Float(minutes * 60)
        return String(format: "%d:%06.3f", minutes, remainder)
    }
}
