import type { Camera, Scene } from 'three';
import { Color, type InstancedMesh, MeshBasicMaterial, Vector3 } from 'three';
import type { RockManager } from '../environment/RockManager';
import { ROCK_HIDDEN_PX } from '../environment/rockScreenLod';
import { Chunk } from './Chunk';
import type { ChunkLod } from './ChunkLod';
import type { ChunkConfig } from './ChunkManager';
import type { ChunkWorkerResult } from './ChunkWorker';
import type { Excavations } from './Excavations';
import { parseGridKey, projectToScreenSpace } from './LodUtils';
import type { TerrainGenerator } from './TerrainGenerator';

/** Keep terrain and rocks in sync when the view or the wireframe setting changes. */
export class ChunkRendering {
  // Reusable vector for rock bounding sphere world-space center (avoids per-rock allocation)
  private readonly rockWorldCenter: Vector3 = new Vector3();

  debugMode: boolean;

  constructor(
    private readonly config: ChunkConfig,
    private readonly chunks: ReadonlyMap<string, Chunk>,
    private readonly terrainGenerator: TerrainGenerator,
    private readonly rockManager: RockManager
  ) {
    this.debugMode = config.debugWireframe ?? false;
  }

  /**
   * Create a new chunk
   */
  createChunk(scene: Scene, gridKey: string): Chunk {
    const [gridX, gridZ] = parseGridKey(gridKey);
    const worldX = gridX * this.config.chunkWidth;
    const worldZ = gridZ * this.config.chunkDepth;

    const chunk = new Chunk(gridKey, worldX, worldZ, this.config.lodLevels.length);
    chunk.addToScene(scene);

    return chunk;
  }

  installTerrainLevel(
    chunk: Chunk,
    result: ChunkWorkerResult,
    excavations: Excavations,
    lod: ChunkLod,
    camera: Camera | null
  ) {
    const { gridKey, lodLevel } = result;
    // Create terrain mesh via TerrainGenerator
    const terrainMesh = this.terrainGenerator.createTerrainMesh(result, this.debugMode, gridKey);

    for (const [site, cut] of excavations.depths) {
      const { x, z } = chunk.lod.position;
      const { chunkWidth, chunkDepth, lodLevels } = this.config;
      if (excavations.touches(site, x, z, chunkWidth, chunkDepth))
        excavations.apply(
          terrainMesh.geometry,
          lodLevels[lodLevel],
          x,
          z,
          chunkWidth,
          chunkDepth,
          site,
          cut
        );
    }

    // Store original indices for edge stitching. The same array the geometry
    // wraps is stored: stitching swaps in separately cached index arrays and
    // never mutates this one, so no defensive copy is needed.
    this.terrainGenerator.storeOriginalIndices(gridKey, lodLevel, result.index);

    // Add terrain mesh to chunk
    const distance = lod.computeLodDistance(lodLevel, camera);
    chunk.addTerrainMesh(terrainMesh, lodLevel, distance);
  }

  replaceLevelRocks(chunk: Chunk, result: ChunkWorkerResult, streamBoulders: boolean): boolean {
    const { gridKey, lodLevel } = result;
    // Replace any existing rock meshes for this LOD level so a repeated
    // result never leaves duplicated rock instances behind
    chunk.clearRockMeshes(lodLevel);

    // Create rock meshes via RockManager (if placements exist)
    if (!streamBoulders && result.rockPlacements && result.rockPlacements.length > 0) {
      const rockMeshes = this.rockManager.createRockMeshes(result.rockPlacements);
      for (const rockMesh of rockMeshes) {
        chunk.addRockMesh(rockMesh, lodLevel);

        // Apply debug material if debug mode is active
        if (this.debugMode) {
          rockMesh.material = this.wireframeMaterial(gridKey);
        }
      }
      return true;
    }
    return false;
  }

  /**
   * Generate a color from a grid key (for debug visualization)
   */
  private generateChunkColor(gridKey: string): Color {
    let hash = 0;
    for (let i = 0; i < gridKey.length; i++) {
      hash = gridKey.charCodeAt(i) + ((hash << 5) - hash);
    }

    const r = (((hash & 0xff0000) >> 16) % 200) + 55;
    const g = (((hash & 0x00ff00) >> 8) % 200) + 55;
    const b = ((hash & 0x0000ff) % 200) + 55;

    return new Color(r / 255, g / 255, b / 255);
  }

  /**
   * Toggle debug wireframe mode
   */
  toggleDebugMode(): void {
    this.debugMode = !this.debugMode;

    // Update all existing terrain meshes
    for (const [gridKey, chunk] of this.chunks.entries()) {
      for (let lodLevel = 0; lodLevel < chunk.getLodLevelCount(); lodLevel++) {
        const mesh = chunk.getTerrainMesh(lodLevel);
        if (mesh) {
          const oldMaterial = mesh.material;

          // Only dispose debug materials (MeshBasicMaterial), never the shared MoonMaterial
          if (oldMaterial instanceof MeshBasicMaterial) {
            oldMaterial.dispose();
          }

          // Create new material
          mesh.material = this.debugMode
            ? this.wireframeMaterial(gridKey)
            : this.terrainGenerator.getMaterial();
        }
      }
    }

    for (const [gridKey, chunk] of this.chunks) {
      for (const mesh of chunk.boulders) this.setRockMaterial(mesh, gridKey);
      for (let level = 0; level < chunk.getLodLevelCount(); level++) {
        for (const mesh of chunk.getRockMeshes(level)) this.setRockMaterial(mesh, gridKey);
      }
    }

    console.log(`Debug wireframe mode: ${this.debugMode ? 'ON' : 'OFF'}`);
  }

  wireframeMaterial(gridKey: string) {
    return new MeshBasicMaterial({ wireframe: true, color: this.generateChunkColor(gridKey) });
  }

  setRockMaterial(mesh: InstancedMesh, gridKey: string) {
    if (mesh.material instanceof MeshBasicMaterial) mesh.material.dispose();
    mesh.material = this.debugMode
      ? this.wireframeMaterial(gridKey)
      : this.rockManager.getMaterial();
  }

  /**
   * Update rock material uniforms per-frame for curvature.
   * Syncs enableCurvature and planetRadius from terrain material.
   * Note: cameraPosition is automatically provided by Three.js.
   */
  updateRockMaterialUniforms(cameraPosition: Vector3): void {
    const rockMaterial = this.rockManager.getMaterial();

    // Sync curvature settings from terrain material
    const terrainMaterial = this.terrainGenerator.getMaterial();
    const enableCurvature = terrainMaterial.getParam('enableCurvature');
    const planetRadius = terrainMaterial.getParam('planetRadius');

    rockMaterial.setParam('enableCurvature', enableCurvature);
    rockMaterial.setParam('planetRadius', planetRadius);

    // Tighten per-mesh culling bounds from the actual camera distance
    // (the curvature drop the shader applies depends on it). Only the active
    // terrain mesh of each chunk is drawn, so only it needs a tight sphere.
    this.rockManager.updateCullingBounds(cameraPosition);
    for (const chunk of this.chunks.values()) {
      const terrainMesh = chunk.getTerrainMesh(chunk.currentLodLevel);
      if (terrainMesh) {
        this.terrainGenerator.updateCullingBounds(terrainMesh, cameraPosition);
      }
    }
  }

  /**
   * Skip a catalogue batch only after its largest possible footprint is below the fade cutoff.
   * The vertex shader handles each instance within a visible batch.
   */
  updateRockVisibility(cameraPosition: Vector3, fovRadians: number, screenHeight: number): void {
    const minScreenSize = this.config.lodDetailLevel;
    const focal = screenHeight / (2 * Math.tan(fovRadians / 2));

    for (const chunk of this.chunks.values()) {
      for (const mesh of chunk.boulders) {
        // LOD uses placement coordinates; the frustum sphere includes the camera-relative curvature drop.
        const sphere = mesh.userData.placementBounds ?? mesh.boundingSphere;
        if (!sphere) continue;
        this.rockWorldCenter.copy(sphere.center).add(chunk.lod.position).sub(cameraPosition);
        const reach = (mesh.userData.maxRockDiameter * focal) / ROCK_HIDDEN_PX + sphere.radius;
        mesh.visible = this.rockWorldCenter.lengthSq() <= reach * reach;
      }
      // Only the active LOD level's rocks can be visible; Chunk.setLodLevel()
      // has already hidden every other level's rock meshes.
      for (const rockMesh of chunk.getRockMeshes(chunk.currentLodLevel)) {
        // Ensure bounding sphere is computed
        if (!rockMesh.boundingSphere) {
          rockMesh.computeBoundingSphere();
        }

        if (!rockMesh.boundingSphere) {
          // No bounding sphere available, hide the mesh
          rockMesh.visible = false;
          continue;
        }

        // Transform bounding sphere center to world space (reusable vector)
        const worldCenter = this.rockWorldCenter
          .copy(rockMesh.boundingSphere.center)
          .applyMatrix4(rockMesh.matrixWorld);

        // Calculate distance from camera to bounding sphere center in world space
        const dx = cameraPosition.x - worldCenter.x;
        const dy = cameraPosition.y - worldCenter.y;
        const dz = cameraPosition.z - worldCenter.z;
        const distance = Math.sqrt(dx * dx + dy * dy + dz * dz);

        // Calculate screen space size of bounding sphere diameter
        const diameter = rockMesh.boundingSphere.radius * 2;
        const screenSize = projectToScreenSpace(diameter, distance, fovRadians, screenHeight);

        // Show rock if bounding sphere diameter is >= threshold
        rockMesh.visible = screenSize >= minScreenSize;
      }
    }
  }
}
