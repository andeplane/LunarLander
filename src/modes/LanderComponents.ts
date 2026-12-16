import { LanderBody, type LanderStepSample } from '../lander/LanderBody';
import { LanderControls } from '../lander/LanderControls';
import { LanderHUD } from '../lander/LanderHUD';
import { type LanderScreenCallbacks, LanderScreens } from '../lander/LanderScreens';
import { LanderTouchControls } from '../lander/LanderTouchControls';
import { LanderVisuals } from '../lander/LanderVisuals';
import { MissionMarkers } from '../lander/MissionMarkers';
import type { PhysicsWorld } from '../physics/PhysicsWorld';
import { createHeightSampler, type TerrainHeightSampler } from '../terrain/heightSampler';
import { isTouchDevice } from '../utils/mobile';
import type { LanderOptions } from './LanderOptions';

interface LanderEvents {
  screens: LanderScreenCallbacks;
  onStep: (sample: LanderStepSample) => void;
  onSync: () => void;
}

/** Lazily allocate the instruments and craft when the mode first needs them. */
export class LanderComponents {
  readonly controls: LanderControls;
  body: LanderBody | null = null;
  visuals: LanderVisuals | null = null;
  markers: MissionMarkers | null = null;
  hud: LanderHUD | null = null;
  screens: LanderScreens | null = null;
  touchControls: LanderTouchControls | null = null;
  sampler: TerrainHeightSampler | null = null;

  constructor(
    private readonly options: LanderOptions,
    private readonly events: LanderEvents
  ) {
    this.controls = new LanderControls(options.inputManager);
  }

  ensure(physicsWorld: PhysicsWorld | null): void {
    if (!this.sampler) {
      this.sampler = createHeightSampler(this.options.chunkManager.getBaseTerrainArgs());
    }
    if (!this.markers) {
      this.markers = new MissionMarkers(this.options.scene);
    }
    if (!this.hud) {
      this.hud = new LanderHUD();
    }
    if (!this.screens) {
      this.screens = new LanderScreens(this.events.screens);
    }
    if (!this.touchControls && isTouchDevice()) {
      this.touchControls = new LanderTouchControls(this.controls);
    }
    if (!this.body && physicsWorld?.isReady()) {
      this.body = new LanderBody(physicsWorld.getWorld(), this.controls);
      this.visuals = new LanderVisuals();
      this.body.rig.add(this.visuals.group);
      this.body.setOnStep(this.events.onStep);
      this.body.setOnSync(this.events.onSync);
    }
  }

  dispose(): void {
    this.body?.dispose();
    this.visuals?.dispose();
    this.markers?.dispose();
    this.hud?.dispose();
    this.screens?.dispose();
    this.touchControls?.dispose();
  }
}
