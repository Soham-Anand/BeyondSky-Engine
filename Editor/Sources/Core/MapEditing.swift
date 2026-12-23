/// Changes the editor can make to any selected object: move, rotate, scale, delete
/// and duplicate.

import BeyondSky
import Foundation

public extension MapDocument {
    // MARK: Position

    /// Where an item is.
    func position(of item: SelectionItem) -> Vec3? {
        switch item {
        case .prop(let id): return props.first { $0.id == id }?.transform.position
        case .road(let id):
            guard let road = roads.first(where: { $0.id == id }), !road.points.isEmpty else { return nil }
            return road.points.reduce(Vec3.zero) { $0 + $1.position } / Float(road.points.count)
        case .roadPoint(let road, let point):
            return roads.first { $0.id == road }?.points.first { $0.id == point }?.position
        case .spawn(let id): return spawnPoints.first { $0.id == id }?.position
        case .checkpoint(let id): return checkpoints.first { $0.id == id }?.position
        case .camera(let id): return cameraPoints.first { $0.id == id }?.position
        case .trigger(let id): return triggerZones.first { $0.id == id }?.position
        case .racingLine: return nil
        }
    }

    /// The full transform of an item, for the gizmo. Items without rotation or scale
    /// report what they have.
    func transform(of item: SelectionItem) -> Transform? {
        switch item {
        case .prop(let id): return props.first { $0.id == id }?.transform
        case .spawn(let id):
            return spawnPoints.first { $0.id == id }.map { Transform(position: $0.position, rotation: .heading($0.heading)) }
        case .checkpoint(let id):
            return checkpoints.first { $0.id == id }.map {
                Transform(position: $0.position, rotation: .heading($0.heading), scale: Vec3($0.width, 1, 1))
            }
        case .trigger(let id):
            return triggerZones.first { $0.id == id }.map {
                Transform(position: $0.position, rotation: .heading($0.heading), scale: $0.size)
            }
        default:
            return position(of: item).map { Transform(position: $0) }
        }
    }

    /// Moves an item by an offset.
    mutating func move(_ item: SelectionItem, by offset: Vec3) {
        switch item {
        case .prop(let id):
            if let index = props.firstIndex(where: { $0.id == id }) { props[index].transform.position += offset }
        case .road(let id):
            if let index = roads.firstIndex(where: { $0.id == id }) {
                for point in roads[index].points.indices { roads[index].points[point].position += offset }
            }
        case .roadPoint(let road, let point):
            if let r = roads.firstIndex(where: { $0.id == road }),
               let p = roads[r].points.firstIndex(where: { $0.id == point }) {
                roads[r].points[p].position += offset
            }
        case .spawn(let id):
            if let index = spawnPoints.firstIndex(where: { $0.id == id }) { spawnPoints[index].position += offset }
        case .checkpoint(let id):
            if let index = checkpoints.firstIndex(where: { $0.id == id }) { checkpoints[index].position += offset }
        case .camera(let id):
            if let index = cameraPoints.firstIndex(where: { $0.id == id }) {
                cameraPoints[index].position += offset
                cameraPoints[index].target += offset
            }
        case .trigger(let id):
            if let index = triggerZones.firstIndex(where: { $0.id == id }) { triggerZones[index].position += offset }
        case .racingLine:
            break
        }
    }

    /// Applies a gizmo result to an item. Only the parts the item supports are used.
    mutating func setTransform(_ item: SelectionItem, _ transform: Transform) {
        switch item {
        case .prop(let id):
            if let index = props.firstIndex(where: { $0.id == id }) { props[index].transform = transform }
        case .spawn(let id):
            if let index = spawnPoints.firstIndex(where: { $0.id == id }) {
                spawnPoints[index].position = transform.position
                spawnPoints[index].heading = transform.forward.heading
            }
        case .checkpoint(let id):
            if let index = checkpoints.firstIndex(where: { $0.id == id }) {
                checkpoints[index].position = transform.position
                checkpoints[index].heading = transform.forward.heading
                checkpoints[index].width = max(1, transform.scale.x)
            }
        case .trigger(let id):
            if let index = triggerZones.firstIndex(where: { $0.id == id }) {
                triggerZones[index].position = transform.position
                triggerZones[index].heading = transform.forward.heading
                triggerZones[index].size = Vec3(max(0.5, transform.scale.x), max(0.5, transform.scale.y),
                                                max(0.5, transform.scale.z))
            }
        default:
            if let current = position(of: item) { move(item, by: transform.position - current) }
        }
    }

    // MARK: Delete and duplicate

    /// Removes items. Deleting a road also removes racing lines that follow it.
    mutating func delete(_ items: [SelectionItem]) {
        for item in items {
            switch item {
            case .prop(let id): props.removeAll { $0.id == id }
            case .road(let id):
                roads.removeAll { $0.id == id }
                racingLines.removeAll { $0.roadID == id }
            case .roadPoint(let road, let point):
                if let index = roads.firstIndex(where: { $0.id == road }) {
                    roads[index].points.removeAll { $0.id == point }
                    if roads[index].points.count < 3 { roads[index].closed = false }
                }
            case .spawn(let id): spawnPoints.removeAll { $0.id == id }
            case .checkpoint(let id): checkpoints.removeAll { $0.id == id }
            case .camera(let id): cameraPoints.removeAll { $0.id == id }
            case .trigger(let id): triggerZones.removeAll { $0.id == id }
            case .racingLine(let id): racingLines.removeAll { $0.id == id }
            }
        }
    }

    /// Copies items, shifted a little so the copy is visible. Returns the new items.
    mutating func duplicate(_ items: [SelectionItem], offset: Vec3 = Vec3(2, 0, 2)) -> [SelectionItem] {
        var created: [SelectionItem] = []
        for item in items {
            switch item {
            case .prop(let id):
                guard var copy = props.first(where: { $0.id == id }) else { continue }
                copy.id = UUID()
                copy.transform.position += offset
                props.append(copy)
                created.append(.prop(copy.id))
            case .road(let id):
                guard var copy = roads.first(where: { $0.id == id }) else { continue }
                copy.id = UUID()
                copy.name += " Copy"
                copy.points = copy.points.map { point in
                    var p = point
                    p.id = UUID()
                    p.position += offset
                    return p
                }
                roads.append(copy)
                created.append(.road(copy.id))
            case .roadPoint(let road, let point):
                guard let r = roads.firstIndex(where: { $0.id == road }),
                      let p = roads[r].points.firstIndex(where: { $0.id == point }) else { continue }
                var copy = roads[r].points[p]
                copy.id = UUID()
                copy.position += offset
                roads[r].points.insert(copy, at: p + 1)
                created.append(.roadPoint(road: road, point: copy.id))
            case .spawn(let id):
                guard var copy = spawnPoints.first(where: { $0.id == id }) else { continue }
                copy.id = UUID()
                copy.position += offset
                spawnPoints.append(copy)
                created.append(.spawn(copy.id))
            case .checkpoint(let id):
                guard let index = checkpoints.firstIndex(where: { $0.id == id }) else { continue }
                var copy = checkpoints[index]
                copy.id = UUID()
                copy.position += offset
                checkpoints.insert(copy, at: index + 1)
                created.append(.checkpoint(copy.id))
            case .camera(let id):
                guard var copy = cameraPoints.first(where: { $0.id == id }) else { continue }
                copy.id = UUID()
                copy.position += offset
                copy.target += offset
                cameraPoints.append(copy)
                created.append(.camera(copy.id))
            case .trigger(let id):
                guard var copy = triggerZones.first(where: { $0.id == id }) else { continue }
                copy.id = UUID()
                copy.position += offset
                triggerZones.append(copy)
                created.append(.trigger(copy.id))
            case .racingLine(let id):
                guard var copy = racingLines.first(where: { $0.id == id }) else { continue }
                copy.id = UUID()
                copy.name += " Copy"
                racingLines.append(copy)
                created.append(.racingLine(copy.id))
            }
        }
        return created
    }

    // MARK: Roads

    /// Where a new point should go so the road passes through `point` in the right order.
    /// Returns the index to insert at.
    func roadInsertionIndex(for point: Vec3, roadID: UUID) -> Int? {
        guard let road = roads.first(where: { $0.id == roadID }) else { return nil }
        if road.points.count < 2 { return road.points.count }
        let geometry = RoadGeometry(road: road)
        guard let hit = geometry.nearest(to: point) else { return road.points.count }

        // The control segment the nearest point lies on.
        let (sample, _) = geometry.spline.locate(distance: hit.distanceAlong)
        let segment = geometry.spline.segmentIndices[sample]

        // Clicking past either end of an open road extends it instead.
        if !road.closed {
            if hit.distanceAlong <= 0.01 { return 0 }
            if hit.distanceAlong >= geometry.length - 0.01 { return road.points.count }
        }
        return segment + 1
    }

    /// The road a point belongs to, plus its index.
    func roadPointIndex(road: UUID, point: UUID) -> (road: Int, point: Int)? {
        guard let r = roads.firstIndex(where: { $0.id == road }),
              let p = roads[r].points.firstIndex(where: { $0.id == point }) else { return nil }
        return (r, p)
    }
}
