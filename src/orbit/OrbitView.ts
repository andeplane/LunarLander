import {
  AmbientLight,
  CanvasTexture,
  DirectionalLight,
  Group,
  type InterleavedBufferAttribute,
  MathUtils,
  Matrix3,
  Matrix4,
  PerspectiveCamera,
  Quaternion,
  Scene,
  Sprite,
  SpriteMaterial,
  SRGBColorSpace,
  Vector3,
  WebGLRenderer,
} from 'three';
import { LineMaterial } from 'three/addons/lines/LineMaterial.js';
import { LineSegments2 } from 'three/addons/lines/LineSegments2.js';
import { LineSegmentsGeometry } from 'three/addons/lines/LineSegmentsGeometry.js';
import { MAX_PIXEL_RATIO } from '../core/EngineSettings';
import { LANDER_CONFIG } from '../lander/config';
import { DESCENT_NOZZLE_RADIUS, LanderVisuals } from '../lander/LanderVisuals';
import { DescentPlume } from './DescentPlume';
import { FlightTerrain } from './FlightTerrain';
import {
  type FlightPath,
  type FlightState,
  groundClearance,
  MOON_RADIUS,
  type OrbitPoint,
} from './flight';
import { LunarBackdrop, SUN_DIRECTION } from './LunarBackdrop';
import { RCSJets } from './RCSJets';

type ViewMode = 'map' | 'flight';
const radians = Math.PI / 180;
const UP = new Vector3(0, 1, 0);

/** Sprite labels sit beside their orbit points and retain their size when zooming. */
function marker(label: string, color: string) {
  const canvas = document.createElement('canvas');
  canvas.width = 192;
  canvas.height = 64;
  const ctx = canvas.getContext('2d');
  if (ctx) {
    ctx.translate(16, 32);
    ctx.strokeStyle = color;
    ctx.lineWidth = 4;
    ctx.fillStyle = '#111b20';
    ctx.beginPath();
    ctx.arc(0, 0, 8, 0, Math.PI * 2);
    ctx.fill();
    ctx.stroke();
    ctx.font = 'bold 26px monospace';
    ctx.lineWidth = 6;
    ctx.strokeStyle = '#10181c';
    ctx.strokeText(label, 16, 8);
    ctx.fillStyle = color;
    ctx.fillText(label, 16, 8);
  }
  const map = new CanvasTexture(canvas);
  map.colorSpace = SRGBColorSpace;
  const sprite = new Sprite(new SpriteMaterial({ map, depthTest: false, depthWrite: false }));
  sprite.center.set(16 / 192, 0.5);
  sprite.renderOrder = 4;
  return sprite;
}

export class OrbitView {
  private readonly renderer: WebGLRenderer;
  private readonly sky = new LunarBackdrop();
  private readonly terrain = new FlightTerrain();
  private readonly camera = new PerspectiveCamera();
  private readonly chart = new Scene();
  private readonly local = new Scene();
  private readonly craft = new LanderVisuals(undefined, false);
  private readonly rcsJets = new RCSJets();
  private readonly exhaust = new DescentPlume(DESCENT_NOZZLE_RADIUS);
  private readonly sun = new DirectionalLight(0xfff4dd, 2.15);
  private readonly trajectory = new LineSegmentsGeometry();
  private readonly coast = new LineSegments2(
    this.trajectory,
    new LineMaterial({ color: 0x77e4ce, linewidth: 2.4 })
  );
  private readonly occulted = new LineSegments2(
    this.trajectory,
    new LineMaterial({
      color: 0x304b50,
      linewidth: 3.3,
      opacity: 0.42,
      transparent: true,
      depthTest: false,
      depthWrite: false,
    })
  );
  private readonly labels = {
    craft: marker('LM', '#ffffff'),
    apoapsis: marker('AP', '#9cdacd'),
    periapsis: marker('PE', '#9cdacd'),
    impact: marker('IMPACT', '#ffad79'),
  };
  private readonly frame = new Matrix4();
  private readonly cameraBasis = new Matrix3();
  private readonly centreToEye = new Vector3();
  private readonly radial = new Vector3();
  private readonly lastRadial = new Vector3(1, 0, 0);
  private readonly localZ = new Vector3(0, 0, 1);
  private readonly localX = new Vector3();
  private readonly transport = new Quaternion();
  private readonly worldToLocal = new Quaternion();
  private lastElapsed = -1;
  private readonly target = new Vector3();
  private readonly eyeRay = new Vector3();
  private readonly worldMatrix = new Matrix4();
  private readonly vehicle = new Group();
  private mode: ViewMode = 'map';
  private mapYaw = 0.34;
  private mapPitch = 0.52;
  // Distance relative to the opening globe view. Zoom transfers focus to the LM.
  private mapRange = 1;
  private readonly mapFocus = new Vector3();
  private readonly mapDirection = new Vector3();
  private readonly mapSwing = new Quaternion();
  private readonly mapRotation = new Quaternion();
  private readonly vehicleCamera = new PerspectiveCamera();
  private flightYaw = 2.26;
  private flightPitch = 0.19;
  private flightRange = 17;
  private readonly pointers = new Map<number, { x: number; y: number }>();
  private lastPath: FlightPath | null = null;
  private readonly maxPixelRatio = Math.min(window.devicePixelRatio || 1, MAX_PIXEL_RATIO);
  private sampleStart = 0;
  private sampleFrames = 0;
  private width = 0;
  private height = 0;

  constructor(private readonly canvas: HTMLCanvasElement) {
    this.renderer = new WebGLRenderer({
      canvas,
      antialias: true,
      alpha: false,
      powerPreference: 'high-performance',
    });
    this.renderer.setPixelRatio(this.maxPixelRatio);
    this.renderer.autoClear = false;
    this.chart.add(this.coast, this.occulted, ...Object.values(this.labels));
    this.occulted.renderOrder = 1;
    this.coast.renderOrder = 2;
    // Render both passes after the depth-only globe (including Three's transparent queue).
    this.coast.material.transparent = true;
    this.coast.material.depthWrite = false;
    this.coast.frustumCulled = this.occulted.frustumCulled = false;
    this.vehicle.add(this.craft.group);
    this.craft.descentNozzle.add(this.exhaust.mesh);
    this.vehicle.add(this.rcsJets.group);
    this.craft.setExteriorVisible(true);
    this.vehicle.position.y = LANDER_CONFIG.gearHeight;
    this.local.add(this.vehicle, this.sun, new AmbientLight(0xb9c6d7, 1.1));
    canvas.style.touchAction = 'none';
    canvas.addEventListener('pointerdown', this.pointerDown);
    canvas.addEventListener('pointermove', this.pointerMove);
    canvas.addEventListener('pointerup', this.pointerUp);
    canvas.addEventListener('lostpointercapture', this.pointerUp);
    canvas.addEventListener('wheel', this.zoom, { passive: false });
  }

  private readonly pointerDown = (event: PointerEvent) => {
    if (event.button !== 0 || this.pointers.size >= 2) return;
    this.canvas.setPointerCapture(event.pointerId);
    this.pointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
  };
  private readonly pointerMove = (event: PointerEvent) => {
    const pointer = this.pointers.get(event.pointerId);
    if (!pointer) return;
    const dx = event.clientX - pointer.x,
      dy = event.clientY - pointer.y;
    const other = Array.from(this.pointers.values()).find((p) => p !== pointer);
    pointer.x = event.clientX;
    pointer.y = event.clientY;
    if (other) {
      const previous = Math.hypot(pointer.x - dx - other.x, pointer.y - dy - other.y);
      const distance = Math.hypot(pointer.x - other.x, pointer.y - other.y);
      if (previous > 2 && distance > 2) this.zoomBy(previous / distance);
      return;
    }
    if (this.mode === 'map') {
      this.mapYaw += dx * 0.006;
      this.mapPitch = MathUtils.clamp(this.mapPitch + dy * 0.006, -1.48, 1.48);
    } else {
      this.flightYaw -= dx * 0.008;
      this.flightPitch = MathUtils.clamp(this.flightPitch + dy * 0.006, -0.2, 1.3);
    }
  };
  private readonly pointerUp = (event: PointerEvent) => {
    this.pointers.delete(event.pointerId);
    if (this.canvas.hasPointerCapture(event.pointerId))
      this.canvas.releasePointerCapture(event.pointerId);
  };
  focusMoon() {
    this.mapRange = 1;
  }
  focusVessel() {
    this.mapRange = this.vesselScale(13);
  }

  private vesselScale(metres: number) {
    const halfFov = Math.atan(Math.tan(20 * radians) * Math.min(1, this.camera.aspect));
    return (metres * Math.sin(halfFov * 0.78)) / MOON_RADIUS;
  }

  private readonly zoom = (event: WheelEvent) => {
    event.preventDefault();
    const pixels =
      event.deltaY * (event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? this.height : 1);
    const ratio = Math.exp(
      MathUtils.clamp(pixels, -500, 500) * (this.mode === 'map' ? 0.005 : 0.002)
    );
    this.zoomBy(ratio);
  };

  private zoomBy(ratio: number) {
    if (this.mode === 'map')
      this.mapRange = MathUtils.clamp(this.mapRange * ratio, this.vesselScale(6), 4);
    else this.flightRange = MathUtils.clamp(this.flightRange * ratio, 6, 240);
  }

  // Only scale the WebGL framebuffer. HUD text and the flight instrument keep
  // their native resolution. A long sample window ignores individual slow frames.
  private updateResolution(now: number) {
    if (!this.sampleStart || now - this.sampleStart > 4000) {
      this.sampleStart = now;
      this.sampleFrames = 0;
      return;
    }
    this.sampleFrames++;
    const elapsed = now - this.sampleStart;
    if (elapsed < 1200) return;
    const interval = elapsed / this.sampleFrames;
    const current = this.renderer.getPixelRatio();
    let next = current;
    if (interval > 42) next = Math.max(Math.min(this.maxPixelRatio, 0.65), current * 0.8);
    else if (interval < 19) next = Math.min(this.maxPixelRatio, current + 0.1);
    if (next !== current) this.renderer.setPixelRatio(next);
    this.sampleStart = now;
    this.sampleFrames = 0;
  }

  draw(state: FlightState, path: FlightPath, mode: ViewMode) {
    this.mode = mode;
    const width = this.canvas.clientWidth,
      height = this.canvas.clientHeight;
    if (!width || !height) return;
    this.updateResolution(performance.now());
    if (this.width !== width || this.height !== height) {
      this.renderer.setSize(width, height, false);
      this.width = width;
      this.height = height;
    }
    this.camera.aspect = width / height;
    this.updateLocalFrame(state);
    this.terrain.craftPosition.copy(state);
    this.exhaust.update(
      state.status === 'flying' && state.fuel > 0 ? state.throttle : 0,
      state.elapsed
    );
    this.renderer.clear();
    if (mode === 'map') this.drawChart(state, path);
    else this.drawFlight(state);
  }

  private drawChart(state: FlightState, path: FlightPath) {
    const c = this.camera;
    c.fov = 40;
    // At wide scales orbit the Moon; as the player zooms in, centre the
    // camera on the moving vessel and orbit it in its local horizon frame.
    const halfAngle = Math.atan(Math.tan((c.fov * radians) / 2) * Math.min(1, c.aspect));
    const distance = Math.max(6 / MOON_RADIUS, this.mapRange / Math.sin(halfAngle * 0.78));
    const follow = 1 - MathUtils.smoothstep(distance, 1.45, 3.35);
    const cosPitch = Math.cos(this.mapPitch);
    this.mapDirection.set(
      Math.cos(this.mapYaw) * cosPitch,
      Math.sin(this.mapPitch),
      Math.sin(this.mapYaw) * cosPitch
    );
    this.mapSwing.setFromRotationMatrix(this.frame);
    this.mapRotation.identity().slerp(this.mapSwing, follow);
    this.mapDirection.applyQuaternion(this.mapRotation);
    this.mapFocus.copy(state).multiplyScalar(follow / MOON_RADIUS);
    if (follow === 1)
      this.mapFocus.addScaledVector(this.radial, (LANDER_CONFIG.gearHeight + 0.8) / MOON_RADIUS);
    c.position.copy(this.mapFocus).addScaledVector(this.mapDirection, distance);
    this.centreToEye.copy(c.position).multiplyScalar(MOON_RADIUS);
    const clearance = groundClearance(this.centreToEye);
    if (clearance < 0.85) {
      this.centreToEye.setLength(this.centreToEye.length() + 0.85 - clearance);
      c.position.copy(this.centreToEye).divideScalar(MOON_RADIUS);
    }
    c.up.copy(UP).applyQuaternion(this.mapRotation);
    c.lookAt(this.mapFocus);
    c.updateProjectionMatrix();
    c.updateMatrixWorld();
    this.cameraBasis.setFromMatrix4(c.matrixWorld);
    this.sky.draw(this.renderer, c, this.cameraBasis);
    this.terrain.draw(this.renderer, c, this.centreToEye, this.cameraBasis);
    this.terrain.matchChartDepth(c);
    if (this.lastPath !== path) {
      this.lastPath = path;
      const count = Math.max(0, path.points.length - 1);
      const previous = this.trajectory.getAttribute('instanceStart');
      if (!previous || previous.count < count) {
        this.trajectory.dispose();
        this.trajectory.setPositions(new Float32Array(Math.max(1, count) * 6));
      }
      const start = this.trajectory.getAttribute('instanceStart') as InterleavedBufferAttribute;
      const end = this.trajectory.getAttribute('instanceEnd') as InterleavedBufferAttribute;
      for (let i = 0; i < count; i++) {
        const a = path.points[i],
          b = path.points[i + 1];
        start.setXYZ(i, a.x / MOON_RADIUS, a.y / MOON_RADIUS, a.z / MOON_RADIUS);
        end.setXYZ(i, b.x / MOON_RADIUS, b.y / MOON_RADIUS, b.z / MOON_RADIUS);
      }
      start.data.needsUpdate = true;
      this.trajectory.instanceCount = count;
    }
    this.placeLabel(this.labels.craft, state);
    this.placeLabel(this.labels.apoapsis, path.apoapsis);
    this.placeLabel(this.labels.periapsis, path.periapsis);
    this.placeLabel(this.labels.impact, path.impact);
    const vesselRange = this.eyeRay.copy(this.centreToEye).sub(state).length();
    this.labels.craft.visible = vesselRange > 450;
    const trackAlpha = MathUtils.smoothstep(vesselRange, 80, 400);
    this.coast.material.opacity = trackAlpha;
    this.occulted.material.opacity = trackAlpha * 0.42;
    this.renderer.render(this.chart, c);
    if (vesselRange < 4500) {
      const localCamera = this.vehicleCamera;
      localCamera.copy(c, false);
      this.worldToLocal.setFromRotationMatrix(this.frame).invert();
      localCamera.position.copy(this.centreToEye).sub(state).applyQuaternion(this.worldToLocal);
      localCamera.quaternion.premultiply(this.worldToLocal);
      localCamera.near = 0.08;
      localCamera.far = vesselRange + 100;
      localCamera.updateProjectionMatrix();
      localCamera.updateMatrixWorld();
      this.drawVehicle(state, localCamera, true);
    }
  }

  private placeLabel(sprite: Sprite, position: OrbitPoint | null) {
    sprite.visible = position !== null;
    if (!position) return;
    sprite.position.copy(position).divideScalar(MOON_RADIUS);
    const cameraSpaceZ = -this.target
      .copy(sprite.position)
      .applyMatrix4(this.camera.matrixWorldInverse).z;
    const metresPerPixel =
      (2 * cameraSpaceZ * Math.tan((this.camera.fov * radians) / 2)) / this.height;
    sprite.scale.set(84 * metresPerPixel, 28 * metresPerPixel, 1);
    // Only dim markers whose sightline actually goes through the solid Moon.
    this.eyeRay.copy(sprite.position).sub(this.camera.position);
    const closest = MathUtils.clamp(
      -this.camera.position.dot(this.eyeRay) / this.eyeRay.lengthSq(),
      0,
      1
    );
    sprite.material.opacity =
      this.target.copy(this.camera.position).addScaledVector(this.eyeRay, closest).lengthSq() <
      0.99998
        ? 0.45
        : 1;
  }

  private updateLocalFrame(state: FlightState) {
    // Parallel-transport the observer's horizontal axis. Geographic east flips
    // at a pole, while the external camera should move smoothly overhead.
    if (state.elapsed < this.lastElapsed) {
      this.lastRadial.set(1, 0, 0);
      this.localZ.set(0, 0, 1);
    }
    this.lastElapsed = state.elapsed;
    this.radial.copy(state).normalize();
    this.transport.setFromUnitVectors(this.lastRadial, this.radial);
    this.localZ.applyQuaternion(this.transport);
    this.localX.crossVectors(this.radial, this.localZ).normalize();
    this.localZ.crossVectors(this.localX, this.radial).normalize();
    this.lastRadial.copy(this.radial);
    this.frame.makeBasis(this.localX, this.radial, this.localZ);
  }

  private drawFlight(state: FlightState) {
    const c = this.camera;
    c.fov = 46;
    c.near = 0.1;
    c.far = 160;
    const range = this.flightRange * Math.max(1, 0.9 / c.aspect);
    c.position.set(
      Math.sin(this.flightYaw) * Math.cos(this.flightPitch) * range,
      LANDER_CONFIG.gearHeight + 2 + Math.sin(this.flightPitch) * range,
      Math.cos(this.flightYaw) * Math.cos(this.flightPitch) * range
    );
    this.centreToEye.copy(c.position).applyMatrix4(this.frame).add(state);
    const lift = Math.max(0, 0.85 - groundClearance(this.centreToEye));
    c.position.y += lift;
    this.centreToEye.addScaledVector(this.radial, lift);
    c.up.copy(UP);
    c.lookAt(0, LANDER_CONFIG.gearHeight + 0.8, 0);
    c.updateProjectionMatrix();
    c.updateMatrixWorld();
    this.worldMatrix.multiplyMatrices(this.frame, c.matrixWorld);
    this.cameraBasis.setFromMatrix4(this.worldMatrix);
    this.sky.draw(this.renderer, c, this.cameraBasis);
    this.terrain.draw(this.renderer, c, this.centreToEye, this.cameraBasis);
    this.drawVehicle(state, c, true);
  }

  private drawVehicle(state: FlightState, c: PerspectiveCamera, terrainDepthIntact = false) {
    this.rcsJets.update(state);
    this.worldToLocal.setFromRotationMatrix(this.frame).invert();
    this.vehicle.quaternion.copy(state.orientation).premultiply(this.worldToLocal);
    this.sun.position.set(
      SUN_DIRECTION.dot(this.localX),
      SUN_DIRECTION.dot(this.radial),
      SUN_DIRECTION.dot(this.localZ)
    );
    if (!terrainDepthIntact || !this.terrain.matchNearDepth(c)) this.renderer.clearDepth();
    this.renderer.render(this.local, c);
  }

  dispose() {
    this.canvas.removeEventListener('pointerdown', this.pointerDown);
    this.canvas.removeEventListener('pointermove', this.pointerMove);
    this.canvas.removeEventListener('pointerup', this.pointerUp);
    this.canvas.removeEventListener('lostpointercapture', this.pointerUp);
    this.canvas.removeEventListener('wheel', this.zoom);
    this.craft.dispose();
    this.rcsJets.dispose();
    this.trajectory.dispose();
    this.coast.material.dispose();
    this.occulted.material.dispose();
    for (const s of Object.values(this.labels)) {
      s.material.map?.dispose();
      s.material.dispose();
    }
    this.exhaust.dispose();
    this.terrain.dispose();
    this.sky.dispose();
    this.renderer.dispose();
  }
}
