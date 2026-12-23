/// Finding which object is under the mouse.

import BeyondSky
import Foundation

public enum Picking {
    /// Roughly how big each built-in asset is, for clicking on it.
    public static func pickRadius(for assetID: String) -> Float {
        switch assetID {
        case ProceduralAssets.pine: 3.2
        case ProceduralAssets.palm: 3.0
        case ProceduralAssets.arch: 5.0
        case ProceduralAssets.car: 2.3
        case ProceduralAssets.barrier: 1.1
        case ProceduralAssets.cone: 0.5
        case ProceduralAssets.sign: 1.2
        default: 1.2
        }
    }

    /// The height of a pick sphere's centre above an object's origin.
    public static func pickCenterHeight(for assetID: String) -> Float {
        switch assetID {
        case ProceduralAssets.pine: 3.5
        case ProceduralAssets.palm: 3.2
        case ProceduralAssets.arch: 3.0
        case ProceduralAssets.sign: 2.2
        default: pickRadius(for: assetID) * 0.6
        }
    }

    public struct Options: Sendable {
        public var props = true
        public var markers = true
        public var roadPoints = true
        public var roads = true

        public init(props: Bool = true, markers: Bool = true, roadPoints: Bool = true, roads: Bool = true) {
            self.props = props
            self.markers = markers
            self.roadPoints = roadPoints
            self.roads = roads
        }
    }

    /// The closest object a ray hits.
    public static func pick(ray: Ray, document: MapDocument, roads: [UUID: RoadGeometry],
                            options: Options = Options()) -> SelectionItem? {
        var best: (item: SelectionItem, distance: Float)?

        func consider(_ item: SelectionItem, sphere: Sphere, priority: Float = 0) {
            guard let distance = ray.intersection(with: sphere) else { return }
            let score = distance - priority
            if best == nil || score < best!.distance { best = (item, score) }
        }

        if options.roadPoints {
            for road in document.roads {
                for point in road.points {
                    // Points are small, so give them a head start over things behind them.
                    consider(.roadPoint(road: road.id, point: point.id),
                             sphere: Sphere(center: point.position, radius: 1.6), priority: 3)
                }
            }
        }
        if options.markers {
            for spawn in document.spawnPoints {
                consider(.spawn(spawn.id), sphere: Sphere(center: spawn.position + Vec3(0, 0.8, 0), radius: 2.2), priority: 2)
            }
            for checkpoint in document.checkpoints {
                consider(.checkpoint(checkpoint.id),
                         sphere: Sphere(center: checkpoint.position + Vec3(0, 3, 0), radius: 3), priority: 1)
            }
            for camera in document.cameraPoints {
                consider(.camera(camera.id), sphere: Sphere(center: camera.position, radius: 1.5), priority: 2)
            }
            for zone in document.triggerZones {
                let box = AABB(center: zone.position + Vec3(0, zone.size.y * 0.5, 0), halfExtents: zone.size * 0.5)
                if let distance = ray.intersection(with: box), best == nil || distance < best!.distance {
                    best = (.trigger(zone.id), distance)
                }
            }
        }
        if options.props {
            for prop in document.props {
                let scale = max(prop.transform.scale.x, prop.transform.scale.y, prop.transform.scale.z)
                let center = prop.transform.position + Vec3(0, pickCenterHeight(for: prop.assetID) * scale, 0)
                consider(.prop(prop.id), sphere: Sphere(center: center, radius: pickRadius(for: prop.assetID) * scale))
            }
        }
        if options.roads, best == nil {
            // Clicking the tarmac selects the road. Check where the ray meets the road height.
            for road in document.roads {
                guard let geometry = roads[road.id], geometry.isUsable else { continue }
                var t: Float = 0
                while t < 3000 {
                    let p = ray.point(at: t)
                    if let hit = geometry.nearest(to: p), hit.isOnRoad, abs(p.y - hit.surfaceHeight) < 0.6 {
                        if best == nil || t < best!.distance { best = (.road(road.id), t) }
                        break
                    }
                    t += 1
                }
            }
        }
        return best?.item
    }
}
