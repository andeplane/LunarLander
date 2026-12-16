import {
  BackSide,
  type Camera,
  Frustum,
  Group,
  Matrix4,
  MeshStandardMaterial,
  type PerspectiveCamera,
  ShaderMaterial,
  Sphere,
  Vector3,
} from 'three';
import {
  getSharedPebbleStamps,
  getSharedStoneDetailMap,
  type MoonMaterial,
} from '../shaders/MoonMaterial';
import { pebbleReliefVertex } from '../shaders/pebbleRelief';
import { MEDIUM_PEBBLE_FREQUENCY } from '../shaders/regolithTiling';
import { instanceBuffer, makeStoneBatch, type StoneBatch } from './pebbleBatch';
import {
  type ChipPrototype,
  FIELD,
  FIELD_STRIDE,
  INSTANCE_STRIDE,
  PEBBLE_DETAILS,
  PEBBLE_SHAPES,
  PebbleField,
  type PebbleWindow,
} from './pebbleField';
import {
  coversPebbleView,
  PEBBLE_ARRIVAL_SECONDS,
  PEBBLE_TEXTURE_PX,
  PEBBLE_TILE_SIZE,
  type PebbleView,
  paddedPebbleView,
  pebbleInWindow,
  pebbleView,
} from './pebbleLod';

/** Write terrain normal XYZ (any positive length) followed by the visible triangle's Y. */
export type PebbleGroundSampler = (
  x: number,
  z: number,
  out: Float32Array,
  offset: number
) => boolean;

const MOVE_STEP = 0.35;
const TURN_THRESHOLD = 0.994;
const SHADOW_STEP = 0.25;
const MOTION_MARGIN = 0.11;
const SHADOW_BOUNDS = { padding: 1.45, radiusScale: 8 };
const DRAW_BOUNDS = 1.5;
const MIN_DISTANCE = 0.001;
// Each pair gives the lower exit threshold and higher entry threshold in pixels.
const LEVELS = { coarse: [9, 12], medium: [16, 21], close: [59, 76] } as const;
const CLOSE_LEVEL = 3;
const GROUND_HEIGHT = 3;
const RANGE_MARGIN = 8;
const SECONDS_PER_MS = 0.001;
const DEGREES_PER_TURN = 360;
const DEFAULT_VIEWPORT = 720;

interface Upload {
  camera: Vector3;
  view: PerspectiveCamera | undefined;
  projection: number;
  groundChanged: boolean;
}

interface Frame extends Upload {
  aspect: number;
  moved: boolean;
  wasActive: boolean;
}

function detailLevel(pixels: number, previous: number) {
  if (pixels > LEVELS.close[previous === CLOSE_LEVEL ? 0 : 1]) return CLOSE_LEVEL;
  if (pixels > LEVELS.medium[previous >= 2 ? 0 : 1]) return 2;
  return Number(pixels > LEVELS.coarse[previous >= 1 ? 0 : 1]);
}

export class PebbleSurface {
  readonly root = new Group();
  private readonly maxRadius =
    getSharedPebbleStamps().reduce((r, s) => Math.max(r, s.radius), 0) / MEDIUM_PEBBLE_FREQUENCY;

  /** Conservative horizontal reach of any mark, including streaming and shadow margins. */
  groundReach(focal: number) {
    return 12 + (2 * focal * this.maxRadius * 1.08) / PEBBLE_TEXTURE_PX;
  }

  private readonly eye = new Vector3();
  private readonly shadowEye = new Vector3();
  private readonly strength = { value: 1 };
  private readonly ground = new Float32Array(4);
  private readonly batches = new Map<number, StoneBatch>();
  private readonly groups: number[][] = Array.from(
    { length: PEBBLE_SHAPES * PEBBLE_DETAILS.length },
    () => []
  );
  private field = new Float32Array(0) as Float32Array;
  private shapes: ChipPrototype[] = [];
  private levels = new Uint8Array(0);
  private worker?: Worker;
  private fallback?: PebbleField;
  private dirty = false;
  private disposed = false;
  private pending: Promise<void> | null = null;
  private finishRequest?: () => void;
  private readonly forward = new Vector3();
  private readonly previousForward = new Vector3();
  private readonly previousEye = new Vector3();
  private readonly frustum = new Frustum();
  private readonly viewProjection = new Matrix4();
  private readonly bounds = new Sphere();
  private previousAspect = -1;
  private previousProjection = -1;
  private instanceCount = 0;
  private readonly material = new MeshStandardMaterial({ roughness: 1 });
  private readonly caster: ShaderMaterial;
  private active = false;
  private revision = -1;
  private window?: PebbleView;
  private readonly projection = { value: DEFAULT_VIEWPORT };
  private readonly time = { value: 0 };
  private fadingUntil = 0;

  constructor(
    private readonly groundMaterial: MoonMaterial,
    private readonly sample: PebbleGroundSampler,
    private readonly requestRender: () => void = () => {}
  ) {
    const uniforms = {
      uPebbleEye: { value: this.eye },
      uPebbleProjection: this.projection,
      uPebbleStrength: this.strength,
      uPebbleTime: this.time,
    };
    this.material.defines = { ...groundMaterial.defines, MOON_PEBBLE_STONE: '' };
    this.material.onBeforeCompile = (shader, renderer) => {
      groundMaterial.onBeforeCompile(shader, renderer);
      Object.assign(shader.uniforms, uniforms, {
        uChipDetail: { value: getSharedStoneDetailMap() },
      });
      shader.vertexShader =
        pebbleReliefVertex +
        shader.vertexShader
          .replace(
            '#include <beginnormal_vertex>',
            'vec3 objectNormal; vec3 chip = chipPosition(objectNormal);'
          )
          .replace('#include <begin_vertex>', 'vec3 transformed = chip;');
      shader.fragmentShader = `uniform sampler2D uChipDetail;\nvarying vec3 vChipSurface;\n${shader.fragmentShader}`;
    };
    this.material.customProgramCacheKey = () => `${groundMaterial.customProgramCacheKey()}/stone`;
    this.caster = new ShaderMaterial({
      uniforms: { ...uniforms, uWarp: { value: new Vector3() } },
      vertexShader:
        pebbleReliefVertex +
        `
        uniform vec3 uWarp;
        void main() {
          vec3 n;
          vec3 world = chipPosition(n);
          vec2 delta = world.xz - uWarp.xy;
          world.y -= dot(delta, delta) * uWarp.z;
          gl_Position = projectionMatrix * viewMatrix * vec4(world, 1.0);
        }`,
      fragmentShader: 'void main() { gl_FragColor = vec4(1.0); }',
      side: BackSide,
      colorWrite: false,
    });
    this.caster.allowOverride = false;
    this.root.name = 'Raised regolith pebbles';
    this.root.visible = false;
  }

  /** Keep one worker request in flight and coalesce intervening views. */
  private requestWindow() {
    const requested = this.window;
    if (this.pending || this.disposed || !requested) return;
    this.pending = new Promise<void>((resolve) => {
      this.finishRequest = resolve;
    });
    const receive = (result: PebbleWindow) => {
      if (this.disposed) return;
      if (result.shapes) this.shapes = result.shapes;
      this.finishRequest?.();
      this.pending = null;
      // Keep the overlapping part of a late reply during fast flight. Waiting for
      // an exact match could starve a moving camera of stones indefinitely.
      this.acceptField(result.stones);
      this.dirty = true;
      this.requestRender();
      if (requested !== this.window) this.requestWindow();
    };
    const useFallback = () => {
      this.worker?.terminate();
      this.worker = undefined;
      this.fallback ??= new PebbleField(getSharedPebbleStamps());
      receive(this.fallback.window(requested));
    };
    if (typeof Worker === 'undefined' || this.fallback) {
      useFallback();
      return;
    }
    try {
      const first = !this.worker;
      this.worker ??= new Worker(new URL('./pebbleField.worker.ts', import.meta.url), {
        type: 'module',
      });
      this.worker.onmessage = ({ data }: MessageEvent<PebbleWindow>) => receive(data);
      this.worker.onerror = useFallback;
      this.worker.postMessage({
        view: requested,
        stamps: first ? getSharedPebbleStamps() : undefined,
      });
    } catch {
      useFallback();
    }
  }

  private acceptField(next: Float32Array) {
    const old = this.field,
      levels = new Uint8Array(next.length / FIELD_STRIDE);
    // The worker knows which slots in the last reply belonged to this same
    // world tile and stamp. Carry over samples, birth times and tier hysteresis.
    for (let i = 0; i < next.length; i += FIELD_STRIDE) {
      const prev = next[i + FIELD.arrival] * FIELD_STRIDE;
      if (prev < 0) {
        next[i + FIELD.arrival] = -1;
      } else {
        next[i + FIELD.y] = old[prev + FIELD.y];
        next[i + FIELD.arrival] = old[prev + FIELD.arrival];
        next[i + FIELD.slopeX] = old[prev + FIELD.slopeX];
        next[i + FIELD.slopeZ] = old[prev + FIELD.slopeZ];
        levels[i / FIELD_STRIDE] = this.levels[prev / FIELD_STRIDE];
      }
    }
    this.field = next;
    this.levels = levels;
  }

  /** The lab awaits the current camera window before recording a timing or revealing its initial view. */
  async ready() {
    while (this.pending) await this.pending;
  }

  private sampleGround(at: number, { groundChanged }: Upload) {
    const field = this.field;
    const x = field[at + FIELD.x],
      z = field[at + FIELD.z];
    if (groundChanged || !Number.isFinite(field[at + FIELD.y])) {
      if (!this.sample(x, z, this.ground, 0)) {
        field[at + FIELD.y] = NaN;
        return false;
      }
      field[at + FIELD.y] = this.ground[GROUND_HEIGHT];
      field[at + FIELD.slopeX] = -this.ground[0] / this.ground[1];
      field[at + FIELD.slopeZ] = -this.ground[2] / this.ground[1];
    }
    return true;
  }

  private groupStone(at: number, frame: Upload) {
    const { camera, view, projection } = frame;
    const field = this.field;
    const x = field[at + FIELD.x],
      z = field[at + FIELD.z],
      radius = field[at + FIELD.radius];
    const dx = x - camera.x,
      dz = z - camera.z;
    if (!this.sampleGround(at, frame)) return;
    const dy = field[at + FIELD.y] - camera.y;
    const width = radius * Math.max(field[at + FIELD.widthX], field[at + FIELD.widthZ]);
    // The shader finishes the blend before an instance leaves this padded draw list.
    const distanceSq = dx * dx + dy * dy + dz * dz;
    const reach = (width * projection) / PEBBLE_TEXTURE_PX + MOVE_STEP;
    if (distanceSq > reach * reach) return;
    const distance = Math.sqrt(distanceSq);
    const pixels = (width * projection) / Math.max(distance, MIN_DISTANCE);
    // Keep a wider fringe for cast shadows. Only stones that can enter the picture
    // before the next update need a close-up mesh.
    const motionMargin = MOVE_STEP + MOTION_MARGIN * distance;
    if (view) {
      this.bounds.center.set(x, field[at + FIELD.y], z);
      this.bounds.radius =
        SHADOW_BOUNDS.padding + SHADOW_BOUNDS.radiusScale * radius + motionMargin;
      if (!this.frustum.intersectsSphere(this.bounds)) return;
    }
    if (field[at + FIELD.arrival] < 0) {
      field[at + FIELD.arrival] = this.time.value;
      this.fadingUntil = this.time.value + PEBBLE_ARRIVAL_SECONDS;
    }
    const i = at / FIELD_STRIDE;
    let level = detailLevel(pixels, this.levels[i]);
    if (level > 0 && view) {
      this.bounds.radius = DRAW_BOUNDS * radius + motionMargin;
      if (!this.frustum.intersectsSphere(this.bounds)) level--;
    }
    this.levels[i] = level;
    this.groups[field[at + FIELD.shape] + level * PEBBLE_SHAPES].push(at);
  }

  private uploadBatch(key: number) {
    const field = this.field;
    const stones = this.groups[key];
    let batch = this.batches.get(key);
    if (!batch && !stones.length) return;
    if (!batch) {
      batch = makeStoneBatch({
        source: this.shapes[key],
        count: stones.length,
        material: this.material,
        caster: this.caster,
      });
      this.root.add(batch.surface, batch.shadow);
      this.batches.set(key, batch);
    }
    batch.surface.visible = batch.shadow.visible = stones.length > 0;
    batch.geometry.instanceCount = stones.length;
    this.instanceCount += stones.length;
    if (!stones.length) return;
    if (stones.length > batch.buffer.count) {
      batch.geometry.dispose();
      batch.buffer = instanceBuffer(batch.geometry, stones.length);
    }
    const data = batch.buffer.array;
    for (let i = 0; i < stones.length; i++) {
      const src = stones[i],
        dst = i * INSTANCE_STRIDE;
      for (let j = 0; j < INSTANCE_STRIDE; j++) data[dst + j] = field[src + j];
    }
    batch.buffer.clearUpdateRanges();
    batch.buffer.addUpdateRange(0, stones.length * INSTANCE_STRIDE);
    batch.buffer.needsUpdate = true;
  }

  private upload(frame: Upload) {
    const { view } = frame;
    if (view) {
      this.viewProjection.multiplyMatrices(view.projectionMatrix, view.matrixWorldInverse);
      this.frustum.setFromProjectionMatrix(this.viewProjection);
    }
    for (const group of this.groups) group.length = 0;
    for (let at = 0; at < this.field.length; at += FIELD_STRIDE) this.groupStone(at, frame);
    this.instanceCount = 0;
    for (let key = 0; key < this.groups.length; key++) this.uploadBatch(key);
  }

  update(
    camera: Vector3,
    revision: number,
    enabled = true,
    view?: Camera | null,
    viewportHeight = DEFAULT_VIEWPORT,
    minGround = -Infinity,
    maxGround = Infinity
  ) {
    const wasActive = this.active;
    const wasVisible = this.root.visible;
    const newStrength = this.groundMaterial.getParam('pebbleHeight');
    const strengthChanged = newStrength !== this.strength.value;
    this.strength.value = newStrength;
    this.eye.copy(camera);
    this.time.value = performance.now() * SECONDS_PER_MS;
    this.active = enabled && this.groundMaterial.getParam('enableDetail') && newStrength > 0;
    if (!this.active) {
      this.root.visible = false;
      return wasActive;
    }
    const { perspective, projection } = this.cameraProjection(view, viewportHeight);
    const footprint = pebbleView(
      Math.floor(camera.x / PEBBLE_TILE_SIZE),
      Math.floor(camera.z / PEBBLE_TILE_SIZE),
      projection,
      perspective,
      minGround - camera.y,
      maxGround - camera.y
    );
    if (!pebbleInWindow(footprint, 0, 0, this.maxRadius, RANGE_MARGIN)) {
      this.root.visible = this.active = false;
      return wasVisible;
    }
    const moved = !this.window || !coversPebbleView(this.window, footprint);
    if (moved) {
      this.window = paddedPebbleView(footprint);
      this.requestWindow();
    }
    const aspect = perspective?.aspect ?? 0;
    const frame = {
      camera,
      view: perspective,
      projection,
      moved,
      wasActive,
      aspect,
      groundChanged: revision !== this.revision,
    };
    const rebuild = this.needsUpload(frame);
    if (rebuild) {
      this.dirty = false;
      this.upload(frame);
      this.revision = revision;
      this.previousProjection = projection;
      this.previousAspect = aspect;
      this.previousEye.copy(camera);
      this.previousForward.copy(this.forward);
    }
    this.root.visible = this.instanceCount > 0;
    if (!this.root.visible && !wasVisible) return false;
    return this.updateShadows(camera, { rebuild, strengthChanged });
  }

  private updateShadows(
    camera: Vector3,
    { rebuild, strengthChanged }: { rebuild: boolean; strengthChanged: boolean }
  ) {
    const changed =
      rebuild ||
      strengthChanged ||
      (this.instanceCount > 0 && this.time.value <= this.fadingUntil) ||
      this.shadowEye.distanceToSquared(camera) > SHADOW_STEP ** 2;
    if (changed) this.shadowEye.copy(camera);
    return changed;
  }

  private needsUpload({
    camera,
    view,
    projection,
    groundChanged,
    moved,
    wasActive,
    aspect,
  }: Frame) {
    return (
      this.dirty ||
      !wasActive ||
      moved ||
      groundChanged ||
      aspect !== this.previousAspect ||
      projection !== this.previousProjection ||
      this.previousEye.distanceToSquared(camera) > MOVE_STEP ** 2 ||
      (view !== undefined && this.previousForward.dot(this.forward) < TURN_THRESHOLD)
    );
  }

  private cameraProjection(view: Camera | null | undefined, viewportHeight: number) {
    const perspective = (view as PerspectiveCamera | undefined)?.isPerspectiveCamera
      ? (view as PerspectiveCamera)
      : undefined;
    let projection = viewportHeight;
    if (perspective) {
      perspective.getWorldDirection(this.forward);
      const tanHalfFov =
        Math.tan((perspective.fov * Math.PI) / DEGREES_PER_TURN) / perspective.zoom;
      projection = viewportHeight / tanHalfFov;
    } else {
      this.forward.set(0, 0, 0);
    }
    this.projection.value = projection;
    return { perspective, projection };
  }

  dispose() {
    this.root.removeFromParent();
    this.disposed = true;
    this.worker?.terminate();
    this.finishRequest?.();
    this.pending = null;
    this.fallback = undefined;
    for (const b of this.batches.values()) b.geometry.dispose();
    this.batches.clear();
    this.material.dispose();
    this.caster.dispose();
  }
}
