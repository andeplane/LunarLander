import type { Engine } from './core/Engine';
import { DEFAULT_PLANET_RADIUS } from './core/EngineSettings';
import { CelestialSystem } from './environment/CelestialSystem';
import { RockManager } from './environment/RockManager';
import { type ChunkConfig, ChunkManager } from './terrain/ChunkManager';
import { DEFAULT_LOD_LEVELS, LodDetailLevel } from './terrain/LodUtils';
import { TerrainGenerator } from './terrain/TerrainGenerator';
import type { CameraConfig, CraterGenerationConfig, RockGenerationConfig } from './types';
import type { LoadingManager } from './ui/LoadingManager';
import { ShaderUIController } from './ui/ShaderUIController';

// Camera configuration (from PRD section 9.2)
export const cameraConfig: CameraConfig = {
  fov: 70,
  near: 0.1,
  far: 100000,
  baseSpeed: 50, // 50 m/s default
  minSpeed: 1, // 1 m/s minimum
  maxSpeed: 1000, // 1000 m/s maximum
  acceleration: 5.0, // Smoothing factor
  mouseSensitivity: 0.002,
  minAltitudeAGL: 0.5, // Minimum altitude above ground (meters)
};

export const ROCK_LIBRARY_SIZE = 30;
export type World = ReturnType<typeof createWorld>;

export function createWorld(engine: Engine) {
  // Chunk configuration
  const chunkConfig: ChunkConfig = {
    renderDistance: 10, // Chunks to load in each direction
    chunkWidth: 400, // World units per chunk
    chunkDepth: 400, // World units per chunk
    lodLevels: [...DEFAULT_LOD_LEVELS], // Resolution levels (highest to lowest)
    lodDetailLevel: LodDetailLevel.Balanced, // Target screen-space triangle size
    workerCount: undefined, // Auto-detect from CPU cores (default: hardwareConcurrency - 1, capped at 8)
  };

  // Rock generation configuration: N(>D) = densityConstant * D^powerLawExponent
  // rocks per m² above diameter D on average, gathered into boulder fields
  // (see rockPlacement.ts). About 790 rocks per 400 m chunk at LOD 0, between
  // ~260 on open plains and ~1700 in the middle of a boulder field.
  const rockGeneration: RockGenerationConfig = {
    minDiameter: 0.33, // Smallest rock (meters) - sets the total count
    maxDiameter: 12.0, // Largest boulders (meters)
    densityConstant: 0.00048, // N(>1m) per m² averaged over fields and plains
    powerLawExponent: -2.1, // Size-frequency exponent (shallower than the -2.5 of block fields: keeps house-size boulders in view)
    // Diameter bands streamed ahead of the camera as their rocks grow on screen.
    lodMinDiameterScale: [1.0, 1.5, 2.5, 4.5, 9.0, 18.0, 40.0],
  };

  // Crater generation configuration, matched to counts on the lunar maria
  // (Minton et al. 2019, Apollo 15 site): equilibrium N(>r) = 8400 r^-2 per km²
  // up to r = 150 m and the steeper production slope above. Per 400 m chunk
  // that is ~1340 craters with r >= 1 m and ~13 with r >= 10 m; an r >= 250 m
  // crater turns up about every 12 km².
  const craterGeneration: CraterGenerationConfig = {
    seed: 42, // Deterministic seed for reproducible placement
    density: 8400, // Craters per km² with radius >= 1 m
    minRadius: 1, // Smallest craters (2 m diameter)
    maxRadius: 1000, // Largest craters (2 km diameter)
    powerLawExponent: -2, // Equilibrium size-frequency slope
    breakRadius: 150, // Equilibrium ends here ...
    steepExponent: -3.2, // ... and the production slope takes over
    depthRatio: 0.2, // Fresh rim-to-floor depth = 20% of diameter (12% below 50 m)
    rimHeight: 0.036, // Fresh crater rim = 3.6% of diameter (Pike 1977)
    rimWidth: 1.5, // Ejecta blanket reaches 2.5 radii from the center
    floorFlatness: 0, // No extra flattening (large craters flatten on their own)
    degradedDepthRatio: 0.05, // Oldest craters still countable: depth = 5% of diameter
    freshnessExponent: 3, // Ages spread evenly up to erasure
  };

  // Initialize terrain generator and rock manager
  const terrainGenerator = new TerrainGenerator({
    chunkWidth: chunkConfig.chunkWidth,
    chunkDepth: chunkConfig.chunkDepth,
    renderDistance: chunkConfig.renderDistance,
    planetRadius: DEFAULT_PLANET_RADIUS,
  });
  const rockManager = new RockManager(
    ROCK_LIBRARY_SIZE,
    chunkConfig.chunkWidth,
    chunkConfig.chunkDepth,
    chunkConfig.lodLevels,
    chunkConfig.renderDistance,
    DEFAULT_PLANET_RADIUS
  );

  // Initialize chunk manager (orchestrates terrain + rocks + craters)
  const chunkManager = new ChunkManager(
    engine.getScene(),
    chunkConfig,
    terrainGenerator,
    rockManager,
    rockGeneration,
    craterGeneration,
    () => engine.requestRender()
  );
  chunkManager.setCamera(engine.getCamera());
  engine.setChunkManager(chunkManager);
  chunkManager.enablePebbleRelief();

  return { chunkConfig, rockGeneration, terrainGenerator, rockManager, chunkManager };
}

export function createSky(
  engine: Engine,
  loadingManager: LoadingManager,
  chunkManager: ChunkManager
) {
  // Initialize celestial system (sun, Earth, skybox, lighting with Moon curvature)
  // Only override position values - all intensity/range defaults come from CelestialSystem
  const celestialSystem = new CelestialSystem(engine.getScene(), () => engine.requestRender(), {
    // Sun position - high in the sky, slightly to the side
    sunAzimuth: Math.PI * 0.3,
    sunElevation: Math.PI * 0.35,

    // Earth position - visible in the lunar sky
    earthAzimuth: Math.PI * 1.15,
    earthElevation: Math.PI * 0.25,

    // Loading callbacks for Earth textures (4 textures)
    onEarthTextureLoad: () => {
      loadingManager.onTextureLoaded();
    },
    onEarthTextureError: (path) => {
      loadingManager.onTextureError(path);
    },
  });
  // Set camera reference for spaceship light positioning
  celestialSystem.setCamera(engine.getCamera());
  engine.setCelestialSystem(celestialSystem);

  // Load the sky: the Milky Way glow (stars removed) and the stars as points
  celestialSystem.loadStarField(
    `${import.meta.env.BASE_URL}textures/star-points.bin`,
    `${import.meta.env.BASE_URL}textures/8k_stars_milky_way.jpg`
  );
  celestialSystem.loadSkyboxTexture(
    `${import.meta.env.BASE_URL}textures/milky-way-glow.jpg`,
    () => {
      loadingManager.onTextureLoaded();
    },
    () => {
      loadingManager.onTextureError('skybox');
    }
  );

  // Initialize shader UI controller (after celestial system so they can be synced)
  const shaderUI = new ShaderUIController(
    chunkManager.getMaterial(),
    () => engine.requestRender(),
    celestialSystem
  );
  // Shader panel stays hidden until Explore mode is entered (onModeChange)
  shaderUI.setVisible(false);

  return { celestialSystem, shaderUI };
}
