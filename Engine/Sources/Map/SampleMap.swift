/// A ready-made map: a coastal island with a road around it.
///
/// It is used for the editor's "sample island" starter map, for the game template and
/// for tests. It is built entirely from a seed, so it is identical on every machine.

import Foundation

public extension MapDocument {
    /// Builds the sample island.
    static func sample(seed: UInt32 = 7) -> MapDocument {
        var document = MapDocument(name: "Coastal Island")
        // Ids come from the seed too, so the same seed gives an identical map.
        var ids = DeterministicRandom(seed: UInt64(seed) &+ 0xB5D)

        // MARK: Land and sea
        let size: Float = 640
        let resolution = 161
        var terrain = TerrainField(size: size, resolution: resolution)

        for row in 0..<resolution {
            for column in 0..<resolution {
                let x = terrain.worldX(column)
                let z = terrain.worldZ(row)
                let distance = (x * x + z * z).squareRoot() / (size * 0.5)

                // A wobbly coastline: the noise pushes the shoreline in and out.
                let warp = TerrainNoise.fractal(x: x * 0.006, z: z * 0.006, octaves: 3, seed: seed) - 0.5
                let island = 1 - smoothstep(0.42, 0.92, distance + warp * 0.35)

                let hills = TerrainNoise.fractal(x: x * 0.008 + 40, z: z * 0.008, octaves: 5, seed: seed &+ 1)
                let detail = TerrainNoise.fractal(x: x * 0.05, z: z * 0.05, octaves: 3, seed: seed &+ 2)

                let land = 4 + hills * 38 * island + detail * 2.5
                let seaFloor = -12 + hills * 4
                terrain.heights[terrain.index(x: column, z: row)] =
                    lerp(seaFloor, land, smoothstep(0.05, 0.45, island))
            }
        }

        // MARK: Road
        let pointCount = 14
        var flat: [Vec3] = []
        for index in 0..<pointCount {
            let angle = Float(index) / Float(pointCount) * 2 * .pi
            let radius = 140 + 32 * sin(3 * angle + 0.7)
                + 22 * (TerrainNoise.value(x: Float(index) * 1.7, z: 3, seed: seed &+ 9) - 0.5)
            flat.append(Vec3(cos(angle) * radius, 0, sin(angle) * radius))
        }
        // The road's height follows the land, smoothed so it never lurches up and down.
        var heights = flat.map { max(terrain.height(x: $0.x, z: $0.z), 3) }
        for _ in 0..<3 {
            heights = heights.indices.map { index in
                let previous = heights[(index - 1 + heights.count) % heights.count]
                let next = heights[(index + 1) % heights.count]
                return (previous + heights[index] * 2 + next) / 4
            }
        }
        let roadPoints = flat.indices.map { index in
            RoadPoint(id: ids.nextUUID(),
                      position: Vec3(flat[index].x, clamp(heights[index], 3, 24), flat[index].z), width: 10)
        }
        let road = RoadObject(id: ids.nextUUID(), name: "Coast Road", points: roadPoints, closed: true,
                              barriers: true, shoulder: 4)
        document.roads = [road]

        let geometry = RoadGeometry(road: road)
        terrain.conform(to: geometry, shoulder: road.shoulder, blend: 22)

        // MARK: Paint
        for row in 0..<resolution {
            for column in 0..<resolution {
                let x = terrain.worldX(column)
                let z = terrain.worldZ(row)
                let height = terrain.heights[terrain.index(x: column, z: row)]
                let flatness = terrain.normal(x: x, z: z).y

                var sand = (1 - smoothstep(0.8, 3.0, height)) * smoothstep(0.7, 0.92, flatness)
                var rock = smoothstep(0.78, 0.55, flatness) + smoothstep(26, 34, height) * 0.8
                let patch = TerrainNoise.fractal(x: x * 0.02, z: z * 0.02, octaves: 3, seed: seed &+ 5)
                var dirt = smoothstep(0.62, 0.8, patch) * 0.7 * smoothstep(0.7, 0.9, flatness)

                if let hit = geometry.nearest(to: Vec3(x, height, z)),
                   hit.horizontalDistance < hit.frame.width * 0.5 + road.shoulder + 2 {
                    dirt = max(dirt, 0.7)
                    sand *= 0.3
                    rock *= 0.3
                }

                sand = saturate(sand)
                rock = saturate(rock)
                dirt = saturate(dirt)
                let grass = max(0, 1 - sand - rock - dirt)
                let total = grass + rock + sand + dirt
                let weights = [grass, rock, sand, dirt].map { $0 / max(total, 1e-5) }

                var bytes = weights.map { UInt8(clamp(($0 * 255).rounded(), 0, 255)) }
                // Make the four bytes add up to exactly 255.
                let sum = bytes.reduce(0) { $0 + Int($1) }
                let strongest = weights.indices.max { weights[$0] < weights[$1] } ?? 0
                bytes[strongest] = UInt8(clamp(Int(bytes[strongest]) + 255 - sum, 0, 255))

                let base = terrain.index(x: column, z: row) * 4
                for layer in 0..<4 { terrain.splat[base + layer] = bytes[layer] }
            }
        }
        document.terrain = terrain

        document.environment.waterEnabled = true
        document.environment.waterLevel = 0

        // MARK: Scenery
        func scatter(_ layer: ScatterLayer, keep: (PropObject) -> Bool, seed: UInt64) {
            document.scatterLayers.append(layer)
            let made = FoliageScatter.generate(center: .zero, radius: 235, layer: layer,
                                               document: document, roads: [geometry], seed: seed)
            document.props.append(contentsOf: made.filter(keep))
        }

        func surface(_ prop: PropObject) -> TerrainLayer {
            terrain.dominantLayer(x: prop.transform.position.x, z: prop.transform.position.z)
        }

        scatter(ScatterLayer(id: ids.nextUUID(), name: "Pines", assetID: ProceduralAssets.pine, density: 2.4,
                             minimumSpacing: 5.5, minimumScale: 0.8, maximumScale: 1.5),
                keep: { surface($0) == .grass }, seed: 101)
        scatter(ScatterLayer(id: ids.nextUUID(), name: "Palms", assetID: ProceduralAssets.palm, density: 0.9,
                             minimumSpacing: 7, minimumScale: 0.9, maximumScale: 1.3),
                keep: { surface($0) == .sand }, seed: 202)
        scatter(ScatterLayer(id: ids.nextUUID(), name: "Rocks", assetID: ProceduralAssets.rock, density: 1.2,
                             minimumSpacing: 4, minimumScale: 0.6, maximumScale: 2.6, alignToSlope: true),
                keep: { surface($0) != .sand }, seed: 303)
        return document
    }
}
