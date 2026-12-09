import XCTest
@testable import QuietMoonCore

final class SurfaceMapTests: XCTestCase {
    private func smallMap(resolution: Int = 128) -> SurfaceMapConfig {
        SurfaceMapConfig(resolution: resolution)
    }

    /// Dropping small craters from a band must not change the ones that are kept.
    func testBandMinRadiusKeepsTheSameCraters() {
        let params = CraterParams()
        for (name, lo, hi) in sizeBands(400, 400, params) {
            for cell in [(0, 0), (3, -2), (-7, 11)] {
                let all = generateBand(gridX: cell.0, gridZ: cell.1, chunkWidth: 400, chunkDepth: 400, params: params,
                                       bandName: name, bandMin: lo, bandMax: hi)
                let cut = lo + 0.3 * (hi - lo)
                let kept = generateBand(gridX: cell.0, gridZ: cell.1, chunkWidth: 400, chunkDepth: 400, params: params,
                                        bandName: name, bandMin: lo, bandMax: hi, minRadius: cut)
                let expected = all.filter { $0.radius >= cut }
                XCTAssertEqual(kept.count, expected.count, "band \(name) cell \(cell)")
                for (a, b) in zip(kept, expected) {
                    XCTAssertEqual(a.centerX, b.centerX)
                    XCTAssertEqual(a.centerZ, b.centerZ)
                    XCTAssertEqual(a.radius, b.radius)
                    XCTAssertEqual(a.freshness, b.freshness)
                    XCTAssertEqual(a.depth, b.depth)
                }
            }
        }
    }

    /// A level centres on a snapped grid, with the camera near its middle.
    func testOriginSnapsAroundTheCamera() {
        let config = SurfaceMapConfig.default
        for level in config.texelSizes.indices {
            let step = config.snapStep(level: level), extent = config.extent(level: level)
            for camera in [(0.0, 0.0), (1234.5, -987.6), (-40_321.0, 15_000.2)] {
                let o = config.origin(level: level, cameraX: camera.0, cameraZ: camera.1)
                XCTAssertEqual((o.x / step).rounded(), o.x / step, accuracy: 1e-9)
                XCTAssertEqual((o.z / step).rounded(), o.z / step, accuracy: 1e-9)
                XCTAssertLessThanOrEqual(abs(camera.0 - (o.x + extent / 2)), step / 2 + 1e-9)
                XCTAssertLessThanOrEqual(abs(camera.1 - (o.z + extent / 2)), step / 2 + 1e-9)
                // Texel edges stay on world multiples of the texel size
                let t = config.texelSizes[level]
                XCTAssertEqual((o.x / t).rounded(), o.x / t, accuracy: 1e-9)
            }
        }
    }

    /// With every crater large enough for the texel grid, the stored slope is the slope of
    /// the exact height function (the one chunk meshes and physics use) across each texel.
    func testSlopesMatchTheHeightSampler() {
        var terrain = TerrainConfig.default
        terrain.crater.minRadius = 6
        let config = smallMap()
        let t = config.texelSizes[0]
        let minX = 512.0, minZ = -768.0
        let map = generateSurfaceMapLevel(terrain: terrain, map: config, level: 0, minX: minX, minZ: minZ)
        let sampler = TerrainHeightSampler(config: terrain)
        var steepest = 0.0
        for row in stride(from: 3, to: config.resolution, by: 7) {
            for col in stride(from: 2, to: config.resolution, by: 5) {
                let x0 = minX + Double(col) * t, z0 = minZ + Double(row) * t
                let h00 = sampler.height(x0, z0), h10 = sampler.height(x0 + t, z0)
                let h01 = sampler.height(x0, z0 + t), h11 = sampler.height(x0 + t, z0 + t)
                let sx = ((h10 - h00) + (h11 - h01)) / (2 * t), sz = ((h01 - h00) + (h11 - h10)) / (2 * t)
                let texel = map.texel(col, row)
                XCTAssertEqual(texel.slopeX * config.slopeRange, sx, accuracy: 3e-4, "col \(col) row \(row)")
                XCTAssertEqual(texel.slopeZ * config.slopeRange, sz, accuracy: 3e-4, "col \(col) row \(row)")
                steepest = max(steepest, abs(sx), abs(sz))
            }
        }
        XCTAssertGreaterThan(steepest, 0.02, "the sampled area should not be flat")
    }

    /// Two levels that overlap hold the same texels where they overlap, so swapping in a
    /// regenerated level never shifts the picture.
    func testOverlappingLevelsAgree() {
        let config = smallMap()
        let t = config.texelSizes[0]
        let a = generateSurfaceMapLevel(map: config, level: 0, minX: 2048, minZ: 1024)
        let shiftColumns = 48, shiftRows = 32   // 96 m and 64 m: multiples of the tone lattice
        let b = generateSurfaceMapLevel(map: config, level: 0, minX: 2048 + Double(shiftColumns) * t,
                                        minZ: 1024 + Double(shiftRows) * t)
        var compared = 0
        for row in 0..<(config.resolution - shiftRows) {
            for col in 0..<(config.resolution - shiftColumns) {
                let i = ((row + shiftRows) * config.resolution + col + shiftColumns) * 4
                let j = (row * config.resolution + col) * 4
                for ch in 0..<4 {
                    XCTAssertLessThanOrEqual(abs(Int(a.texels[i + ch]) - Int(b.texels[j + ch])), 1,
                                             "col \(col) row \(row) channel \(ch)")
                }
                compared += 1
            }
        }
        XCTAssertGreaterThan(compared, 5000)
    }

    private func testCrater(radius: Double, freshness: Double) -> Crater {
        createCrater(centerX: 0, centerZ: 0, radius: radius, freshness: freshness, depthScale: 1,
                     freshDepthRatio: freshDepthRatio(radius, CraterParams()),
                     harmonics: [0.02, 0.01, 0.01, 0, 0, 0.005, 0, 0], params: CraterParams())
    }

    /// Only young craters carry bright ejecta: brightest on the walls and rim, gone a few radii out
    /// (when the crater has no rays).
    func testEjectaBelongsToYoungCraters() {
        var variety = SurfaceVariety.default
        variety.rayShare = 0   // blanket only
        XCTAssertEqual(ejectaYouth(freshness: 0.5), 0)
        XCTAssertEqual(ejectaYouth(freshness: 0.99), 1)
        let old = testCrater(radius: 50, freshness: 0.5)
        XCTAssertEqual(craterEjecta(old, 0, 0, variety: variety), 0)
        XCTAssertEqual(craterEjecta(old, 60, 10, variety: variety), 0)

        let young = testCrater(radius: 50, freshness: 0.99)
        XCTAssertGreaterThan(craterEjecta(young, 0, 0, variety: variety), 0.6)
        XCTAssertGreaterThan(craterEjecta(young, 0, 47, variety: variety), 0.9)
        XCTAssertGreaterThan(craterEjecta(young, 56, 0, variety: variety), 0.3)
        // The blanket thins with distance and ends within a few radii
        var last = 1.0
        for step in 0..<40 {
            let d = 52 + Double(step) * 5
            let e = craterEjecta(young, d * 0.6, d * 0.8, variety: variety)
            XCTAssertLessThanOrEqual(e, last + 1e-9)
            last = e
        }
        XCTAssertEqual(craterEjecta(young, 50 * 5, 0, variety: variety), 0)
    }

    /// Rays are streaks: at several radii they cover part of the circle, not all of it, and they end.
    func testRaysAreStreaks() {
        var variety = SurfaceVariety.default
        variety.rayShare = 1.01   // every young crater throws rays
        var rayed = 0
        for radius in [40.0, 90.0, 210.0] {
            let crater = testCrater(radius: radius, freshness: 0.995)
            guard let pattern = makeEjectaPattern(crater, variety) else { XCTFail("no pattern"); continue }
            XCTAssertFalse(pattern.rays.isEmpty)
            XCTAssertLessThanOrEqual(pattern.reach, radius * maxEjectaReachFactor(variety) + 1e-9)
            let ring = 5.2 * radius   // beyond any blanket
            var lit = 0
            let steps = 1440
            for i in 0..<steps {
                let a = 2 * Double.pi * Double(i) / Double(steps)
                if craterEjecta(crater, ring * cos(a), ring * sin(a), variety: variety) > 0.03 { lit += 1 }
            }
            if lit > 0 { rayed += 1 }
            XCTAssertLessThan(lit, steps * 7 / 10, "rays should leave much of the circle dark at radius \(radius)")
            let beyond = (variety.rayLength + 2) * radius
            for i in 0..<360 {
                let a = 2 * Double.pi * Double(i) / 360
                XCTAssertEqual(craterEjecta(crater, beyond * cos(a), beyond * sin(a), variety: variety), 0)
            }
        }
        XCTAssertGreaterThan(rayed, 0, "at least one crater should reach 5.2 radii with a ray")
    }

    /// The generated level shows a young crater where the crater population has one.
    func testLevelCarriesEjectaOfARealYoungCrater() {
        let terrain = TerrainConfig.default
        let config = smallMap()
        let t = config.texelSizes[0]
        var target: Crater?
        search: for gx in -6...6 {
            for gz in -6...6 {
                for c in generateCratersForRegion(gridX: gx, gridZ: gz, chunkWidth: terrain.chunkWidth,
                                                  chunkDepth: terrain.chunkDepth, params: terrain.crater)
                where c.radius >= 8 && c.radius <= 40 && ejectaYouth(freshness: c.freshness) > 0.8 {
                    target = c
                    break search
                }
            }
        }
        guard let crater = target else { XCTFail("no young crater found near the origin"); return }
        let half = Double(config.resolution) * t / 2
        let minX = ((crater.centerX - half) / t).rounded() * t, minZ = ((crater.centerZ - half) / t).rounded() * t
        let map = generateSurfaceMapLevel(terrain: terrain, map: config, level: 0, minX: minX, minZ: minZ)
        let col = Int((crater.centerX - minX) / t), row = Int((crater.centerZ - minZ) / t)
        XCTAssertGreaterThan(map.texel(col, row).ejecta, 0.4)
        // Tone and ejecta stay in range everywhere
        for r in 0..<config.resolution {
            for c in 0..<config.resolution {
                let texel = map.texel(c, r)
                XCTAssertGreaterThanOrEqual(texel.ejecta, 0)
                XCTAssertLessThanOrEqual(texel.ejecta, 1)
                XCTAssertGreaterThan(texel.tone, -0.5)
                XCTAssertLessThan(texel.tone, 0.3)
            }
        }
    }

    /// Broad tone: bounded, and dark patches cover a real but minor share of the ground.
    func testTonePatches() {
        let variety = SurfaceVariety.default
        let field = SurfaceToneField(variety: variety)
        var dark = 0, total = 0
        for j in 0..<160 {
            for i in 0..<160 {
                let tone = field(Double(i - 80) * 250, Double(j - 80) * 250)
                XCTAssertGreaterThanOrEqual(tone, -variety.darkPatch - 1e-9)
                XCTAssertLessThanOrEqual(tone, variety.highland + 0.3 * variety.darkPatch + 1e-9)
                if tone < -0.5 * variety.darkPatch { dark += 1 }
                total += 1
            }
        }
        let share = Double(dark) / Double(total)
        XCTAssertGreaterThan(share, 0.03)
        XCTAssertLessThan(share, 0.6)
    }

    /// Coarse levels drop the undulation their texels cannot hold.
    func testCoarseLevelsAreBandLimited() {
        let terrain = TerrainConfig.default
        let fbm = FbmNoise(octaves: terrain.octaves, seed: terrain.seed, gain: terrain.gain, frequency: terrain.frequency,
                           amplitude: terrain.amplitude, lacunarity: terrain.lacunarity)
        XCTAssertEqual(surfaceOctaveWeights(fbm: fbm, texelSize: 2), [1, 1, 1, 1])
        let coarse = surfaceOctaveWeights(fbm: fbm, texelSize: 32)
        XCTAssertLessThan(coarse[0], 0.05)
        XCTAssertEqual(Array(coarse.dropFirst()), [0, 0, 0])
        // Unit weights reproduce the plain sum exactly
        XCTAssertEqual(fbm(12.5, -40.25, octaveWeights: [1, 1, 1, 1]), fbm(12.5, -40.25))
    }

    func testMipAveragesFourTexels() {
        let texels: [Int16] = [
            100, 0, 0, 0, 200, 0, 0, 0, 0, 40, 0, 0, 0, 80, 0, 0,
            300, 0, 0, 0, 400, 0, 0, 0, 0, 120, 0, 0, 0, 160, 0, 0,
            0, 0, 8, 0, 0, 0, 8, 0, 0, 0, 0, -4, 0, 0, 0, -4,
            0, 0, 8, 0, 0, 0, 8, 0, 0, 0, 0, -4, 0, 0, 0, -4,
        ]
        let mip = surfaceMapMip(texels, size: 4)
        XCTAssertEqual(mip, [250, 0, 0, 0, 0, 100, 0, 0, 0, 0, 8, 0, 0, 0, 0, -4])
    }
}
