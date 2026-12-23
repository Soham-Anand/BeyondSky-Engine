/// Tools for placing gameplay markers, and checks that a map is ready to play.

import Foundation

public enum MarkerTools {
    /// A starting grid of `count` slots, two per row, behind `distance` along the road.
    public static func spawnGrid(
        on road: RoadGeometry, count: Int, startDistance: Float = 20, rowSpacing: Float = 8
    ) -> [SpawnPoint] {
        guard road.isUsable, count > 0 else { return [] }
        return (0..<count).map { slot in
            let row = slot / 2
            let side: Float = slot % 2 == 0 ? -1 : 1
            let along = startDistance - Float(row) * rowSpacing - (slot % 2 == 0 ? 0 : rowSpacing * 0.5)
            let frame = road.frame(atDistance: road.closed ? along : max(0, along))
            let sideways = side * min(frame.width * 0.25, 2.5)
            return SpawnPoint(name: "Grid \(slot + 1)",
                              position: frame.position + frame.right * sideways,
                              heading: frame.forward.heading)
        }
    }

    /// `count` checkpoints evenly spread along a road, in driving order.
    public static func checkpoints(along road: RoadGeometry, count: Int) -> [Checkpoint] {
        guard road.isUsable, count > 0 else { return [] }
        let step = road.closed ? road.length / Float(count) : road.length / Float(max(1, count))
        return (0..<count).map { index in
            let distance = road.closed ? Float(index) * step : Float(index + 1) * step - step * 0.5
            let frame = road.frame(atDistance: distance)
            return Checkpoint(position: frame.position, heading: frame.forward.heading, width: frame.width + 4)
        }
    }
}

/// One problem found by `MapValidator`.
public struct MapIssue: Sendable, Equatable, Identifiable {
    public enum Severity: Sendable { case warning, error }

    public var id: String { "\(severity)-\(message)" }
    public var severity: Severity
    public var message: String
    /// The object the problem is about, if any (so the editor can select it).
    public var objectID: UUID?
}

public enum MapValidator {
    public static func validate(_ document: MapDocument, roads: [UUID: RoadGeometry]) -> [MapIssue] {
        var issues: [MapIssue] = []

        if document.spawnPoints.isEmpty {
            issues.append(MapIssue(severity: .error, message: "The map has no spawn point. Add one in Markers mode."))
        }
        if document.roads.isEmpty {
            issues.append(MapIssue(severity: .warning, message: "The map has no roads."))
        }
        for road in document.roads where road.points.count < 2 {
            issues.append(MapIssue(severity: .warning, message: "\(road.name) needs at least two points.", objectID: road.id))
        }

        if let terrain = document.terrain {
            for spawn in document.spawnPoints where !terrain.contains(x: spawn.position.x, z: spawn.position.z) {
                issues.append(MapIssue(severity: .error, message: "\(spawn.name) is outside the terrain.", objectID: spawn.id))
            }
        }

        // Checkpoints must come in driving order along the road they sit on.
        if document.checkpoints.count >= 2, let road = roads.values.first(where: \.isUsable) {
            let distances = document.checkpoints.compactMap { road.nearest(to: $0.position)?.distanceAlong }
            if distances.count == document.checkpoints.count {
                var outOfOrder = 0
                for index in 1..<distances.count where distances[index] <= distances[index - 1] {
                    outOfOrder += 1
                }
                // On a loop, one wrap-around back to the start is expected.
                if outOfOrder > (road.closed ? 1 : 0) {
                    issues.append(MapIssue(severity: .warning,
                                           message: "Checkpoints are not in driving order along the road."))
                }
            }
        }
        for checkpoint in document.checkpoints {
            let onARoad = roads.values.contains { road in
                guard let hit = road.nearest(to: checkpoint.position) else { return false }
                return hit.isOnRoad
            }
            if !onARoad {
                issues.append(MapIssue(severity: .warning, message: "A checkpoint is not on a road.", objectID: checkpoint.id))
            }
        }

        for line in document.racingLines {
            guard let road = roads[line.roadID], road.isUsable else {
                issues.append(MapIssue(severity: .error, message: "\(line.name) follows a road that no longer exists.",
                                       objectID: line.id))
                continue
            }
            let points = RacingLineBuilder.build(road: road, line: line)
            let off = points.contains { point in
                guard let hit = road.nearest(to: point.position) else { return true }
                return abs(hit.lateral) > hit.frame.width * 0.5 + 0.01
            }
            if off {
                issues.append(MapIssue(severity: .warning, message: "\(line.name) leaves the road.", objectID: line.id))
            }
        }

        for zone in document.triggerZones where zone.size.x <= 0 || zone.size.y <= 0 || zone.size.z <= 0 {
            issues.append(MapIssue(severity: .warning, message: "\(zone.name) has no size.", objectID: zone.id))
        }
        return issues
    }
}
