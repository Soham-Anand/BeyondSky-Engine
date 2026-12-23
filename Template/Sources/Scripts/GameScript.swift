import BeyondSky
import Foundation

/// Gameplay scripting for __PROJECT_NAME__.
///
/// Edit this file to customize what happens when your scene loads and on every
/// 60 Hz physics tick. By default, `GameScript` tracks checkpoint gates, lap times,
/// trigger zones, and spawns AI opponent cars if the map has a racing line and multiple
/// spawn points.
@MainActor
final class GameScript {
    private(set) var currentLap: Int = 1
    private(set) var nextCheckpointIndex: Int = 0
    private(set) var currentLapTime: Double = 0
    private(set) var bestLapTime: Double?
    private(set) var bannerMessage: String = ""

    private var bannerTimer: Float = 0
    private var activeTriggers: Set<UUID> = []
    private var aiCars: [(entity: Entity, follower: RacingLineFollower)] = []

    /// Called whenever a `.bsmap` scene finishes loading.
    func onSceneLoaded(
        world: World,
        document: MapDocument,
        roads: [RoadGeometry],
        surface: MapSurface,
        playerCar: Entity?
    ) {
        currentLap = 1
        nextCheckpointIndex = 0
        currentLapTime = 0
        bestLapTime = nil
        activeTriggers.removeAll()
        aiCars.removeAll()

        // If the map has a racing line and extra spawn slots on the grid, spawn AI drivers.
        if let line = document.racingLines.first,
           let road = document.road(withID: line.roadID),
           document.spawnPoints.count > 1 {
            let geometry = RoadGeometry(road: road)
            let samples = RacingLineBuilder.build(road: geometry, line: line)
            if !samples.isEmpty {
                let playerVisual = playerCar.flatMap { world.get(VehicleComponent.self, for: $0) }
                let carAsset = playerVisual?.assetID ?? ProceduralAssets.car
                let carScale = playerVisual?.assetScale ?? .one
                let carRotation = playerVisual?.assetRotation ?? .identity
                let wheelRig = playerVisual?.wheelRig
                let carConfig = playerVisual?.vehicle.configuration ?? VehicleConfiguration()
                for spawn in document.spawnPoints.dropFirst().prefix(3) {
                    let vehicle = RaycastVehicle(
                        configuration: carConfig,
                        position: spawn.position,
                        heading: spawn.heading,
                        surface: surface,
                        dropHeight: 0.3
                    )
                    let entity = world.createEntity()
                    world.set(
                        TransformComponent(Transform(position: vehicle.state.position, rotation: vehicle.state.orientation)),
                        for: entity
                    )
                    world.set(
                        VehicleComponent(vehicle: vehicle, assetID: carAsset, assetScale: carScale,
                                         assetRotation: carRotation, wheelRig: wheelRig),
                        for: entity
                    )
                    let follower = RacingLineFollower(points: samples, closed: road.closed)
                    aiCars.append((entity: entity, follower: follower))
                }
            }
        }

        showBanner("Scene loaded: \(document.name)", duration: 3.0)
    }

    /// Called once per 60 Hz fixed simulation tick.
    func onFixedUpdate(
        world: World,
        document: MapDocument,
        surface: MapSurface,
        playerCar: Entity?,
        deltaTime: Float
    ) {
        currentLapTime += Double(deltaTime)

        if bannerTimer > 0 {
            bannerTimer -= deltaTime
            if bannerTimer <= 0 {
                bannerMessage = ""
            }
        }

        // Update AI drivers
        for index in aiCars.indices {
            let entity = aiCars[index].entity
            guard var component = world.get(VehicleComponent.self, for: entity) else { continue }
            component.input = aiCars[index].follower.drive(component.vehicle.state)
            world.set(component, for: entity)
        }

        guard let playerCar,
              let carState = world.get(VehicleComponent.self, for: playerCar)?.vehicle.state else {
            return
        }

        checkCheckpoints(carPosition: carState.position, checkpoints: document.checkpoints)
        checkTriggerZones(carPosition: carState.position, triggers: document.triggerZones)
    }

    // MARK: - Gameplay events

    private func checkCheckpoints(carPosition: Vec3, checkpoints: [Checkpoint]) {
        guard !checkpoints.isEmpty, nextCheckpointIndex < checkpoints.count else { return }
        let gate = checkpoints[nextCheckpointIndex]
        let dx = carPosition.x - gate.position.x
        let dz = carPosition.z - gate.position.z
        let horizontalDistance = (dx * dx + dz * dz).squareRoot()
        let verticalDistance = abs(carPosition.y - gate.position.y)

        if horizontalDistance <= max(gate.width * 0.65, 6.0) && verticalDistance <= 6.0 {
            nextCheckpointIndex += 1
            if nextCheckpointIndex >= checkpoints.count {
                let completedTime = currentLapTime
                if let best = bestLapTime {
                    bestLapTime = min(best, completedTime)
                } else {
                    bestLapTime = completedTime
                }
                onLapCompleted(lap: currentLap, lapTime: completedTime, bestLapTime: bestLapTime!)
                currentLap += 1
                nextCheckpointIndex = 0
                currentLapTime = 0
            } else {
                onCheckpointPassed(index: nextCheckpointIndex, total: checkpoints.count)
            }
        }
    }

    private func checkTriggerZones(carPosition: Vec3, triggers: [TriggerZone]) {
        for zone in triggers {
            let localOffset = Quat.heading(-zone.heading).rotate(carPosition - zone.position)
            let half = zone.size * 0.5
            let inside = abs(localOffset.x) <= half.x
                && localOffset.y >= -1.0 && localOffset.y <= zone.size.y
                && abs(localOffset.z) <= half.z

            if inside {
                if activeTriggers.insert(zone.id).inserted {
                    onTriggerEntered(zone: zone)
                }
            } else {
                activeTriggers.remove(zone.id)
            }
        }
    }

    func onCheckpointPassed(index: Int, total: Int) {
        showBanner("Checkpoint \(index)/\(total)", duration: 1.5)
    }

    func onLapCompleted(lap: Int, lapTime: Double, bestLapTime: Double) {
        showBanner(String(format: "Lap %d: %.2fs (Best: %.2fs)", lap, lapTime, bestLapTime), duration: 4.0)
    }

    func onTriggerEntered(zone: TriggerZone) {
        let label = zone.tag.isEmpty ? zone.name : "\(zone.name) [\(zone.tag)]"
        showBanner("Entered \(label)", duration: 2.0)
    }

    func showBanner(_ text: String, duration: Float = 2.5) {
        bannerMessage = text
        bannerTimer = duration
    }
}
