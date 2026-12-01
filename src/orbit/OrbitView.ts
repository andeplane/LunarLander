import {
  AmbientLight,
  CanvasTexture,
  ConeGeometry,
  DirectionalLight,
  DoubleSide,
  Group,
  type InterleavedBufferAttribute,
  MathUtils,
  Matrix3,
  Matrix4,
  Mesh,
  MeshBasicMaterial,
  PerspectiveCamera,
  Quaternion,
  RingGeometry,
  Scene,
  SphereGeometry,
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
import { LanderVisuals } from '../lander/LanderVisuals';
import {
  altitude,
  type FlightPath,
  type FlightState,
  MOON_RADIUS,
  type OrbitPoint,
} from './flight';
import { LunarBackdrop, SUN_DIRECTION } from './LunarBackdrop';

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
  private readonly camera = new PerspectiveCamera();
  private readonly chart = new Scene();
  private readonly local = new Scene();
  private readonly craft = new LanderVisuals(undefined, false);
  private readonly exhaust = new Mesh(
    new ConeGeometry(0.55, 1, 16, 1, true),
    new MeshBasicMaterial({
      color: 0xe8ae70,
      transparent: true,
      opacity: 0.42,
      depthWrite: false,
      side: DoubleSide,
    })
  );
  private readonly shadow = new Mesh(
    new RingGeometry(0.02, 1, 32),
    new MeshBasicMaterial({
      color: 0x11121a,
      transparent: true,
      opacity: 0.3,
      depthWrite: false,
      side: DoubleSide,
    })
  );
  private readonly sun = new DirectionalLight(0xfff4dd, 2.15);
  private readonly occluder = new Mesh(
    new SphereGeometry(1, 128, 80),
    new MeshBasicMaterial({ colorWrite: false })
  );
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
  private mapRange = 1;
  private flightYaw = 2.26;
  private flightPitch = 0.19;
  private flightRange = 17;
  private drag: { id: number; x: number; y: number } | null = null;
  private lastPath: FlightPath | null = null;
  private width = 0;
  private height = 0;

  constructor(private readonly canvas: HTMLCanvasElement) {
    this.renderer = new WebGLRenderer({
      canvas,
      antialias: true,
      alpha: false,
      powerPreference: 'high-performance',
    });
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, MAX_PIXEL_RATIO));
    this.renderer.autoClear = false;
    this.chart.add(this.occluder, this.coast, this.occulted, ...Object.values(this.labels));
    this.occulted.renderOrder = 1;
    this.coast.renderOrder = 2;
    // Render both passes after the depth-only globe (including Three's transparent queue).
    this.coast.material.transparent = true;
    this.coast.material.depthWrite = false;
    this.coast.frustumCulled = this.occulted.frustumCulled = false;
    this.vehicle.add(this.craft.group, this.exhaust);
    this.craft.setExteriorVisible(true);
    this.vehicle.position.y = LANDER_CONFIG.gearHeight;
    this.shadow.rotation.x = -Math.PI / 2;
    this.local.add(this.vehicle, this.shadow, this.sun, new AmbientLight(0xb9c6d7, 1.1));
    canvas.style.touchAction = 'none';
    canvas.addEventListener('pointerdown', this.pointerDown);
    canvas.addEventListener('pointermove', this.pointerMove);
    canvas.addEventListener('pointerup', this.pointerUp);
    canvas.addEventListener('lostpointercapture', this.pointerUp);
    canvas.addEventListener('wheel', this.zoom, { passive: false });
  }

  private readonly pointerDown = (event: PointerEvent) => {
    if (this.drag || event.button !== 0) return;
    this.canvas.setPointerCapture(event.pointerId);
    this.drag = { id: event.pointerId, x: event.clientX, y: event.clientY };
  };
  private readonly pointerMove = (event: PointerEvent) => {
    if (!this.drag || event.pointerId !== this.drag.id) return;
    const dx = event.clientX - this.drag.x,
      dy = event.clientY - this.drag.y;
    this.drag.x = event.clientX;
    this.drag.y = event.clientY;
    if (this.mode === 'map') {
      this.mapYaw += dx * 0.006;
      this.mapPitch = MathUtils.clamp(this.mapPitch + dy * 0.006, -1.48, 1.48);
    } else {
      this.flightYaw -= dx * 0.008;
      this.flightPitch = MathUtils.clamp(this.flightPitch + dy * 0.006, -0.2, 1.3);
    }
  };
  private readonly pointerUp = (event: PointerEvent) => {
    if (event.pointerId !== this.drag?.id) return;
    this.drag = null;
    if (this.canvas.hasPointerCapture(event.pointerId))
      this.canvas.releasePointerCapture(event.pointerId);
  };
  private readonly zoom = (event: WheelEvent) => {
    event.preventDefault();
    const ratio = Math.exp(MathUtils.clamp(event.deltaY, -150, 150) * 0.0015);
    if (this.mode === 'map') this.mapRange = MathUtils.clamp(this.mapRange * ratio, 0.82, 3.5);
    else this.flightRange = MathUtils.clamp(this.flightRange * ratio, 9, 36);
  };

  draw(state: FlightState, path: FlightPath, mode: ViewMode) {
    this.mode = mode;
    const width = this.canvas.clientWidth,
      height = this.canvas.clientHeight;
    if (!width || !height) return;
    if (this.width !== width || this.height !== height) {
      this.renderer.setSize(width, height, false);
      this.width = width;
      this.height = height;
    }
    this.camera.aspect = width / height;
    this.updateLocalFrame(state);
    this.renderer.clear();
    if (mode === 'map') this.drawChart(state, path);
    else this.drawFlight(state);
  }

  private drawChart(state: FlightState, path: FlightPath) {
    const c = this.camera;
    c.fov = 40;
    c.near = 0.02;
    c.far = 100;
    // Fit the whole sphere to the shorter edge even in portrait.
    const halfAngle = Math.atan(Math.tan((c.fov * radians) / 2) * Math.min(1, c.aspect));
    const d = this.mapRange / Math.sin(halfAngle * 0.78);
    c.position
      .set(
        Math.cos(this.mapYaw) * Math.cos(this.mapPitch),
        Math.sin(this.mapPitch),
        Math.sin(this.mapYaw) * Math.cos(this.mapPitch)
      )
      .multiplyScalar(d);
    c.up.copy(UP);
    c.lookAt(0, 0, 0);
    c.updateProjectionMatrix();
    c.updateMatrixWorld();
    this.centreToEye.copy(c.position).multiplyScalar(MOON_RADIUS);
    this.cameraBasis.setFromMatrix4(c.matrixWorld);
    this.sky.draw(this.renderer, c, this.centreToEye, this.cameraBasis);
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
    this.renderer.render(this.chart, c);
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
    const h = Math.max(0, altitude(state));
    c.fov = 46;
    c.near = 0.1;
    c.far = 160;
    const range = this.flightRange * Math.max(1, 0.9 / c.aspect);
    c.position.set(
      Math.sin(this.flightYaw) * Math.cos(this.flightPitch) * range,
      LANDER_CONFIG.gearHeight + 2 + Math.sin(this.flightPitch) * range,
      Math.cos(this.flightYaw) * Math.cos(this.flightPitch) * range
    );
    c.position.y = Math.max(c.position.y, 0.85 - h);
    c.up.copy(UP);
    c.lookAt(0, LANDER_CONFIG.gearHeight + 0.8, 0);
    c.updateProjectionMatrix();
    c.updateMatrixWorld();
    this.centreToEye
      .copy(c.position)
      .applyMatrix4(this.frame)
      .addScaledVector(this.radial, MOON_RADIUS + h);
    this.worldMatrix.multiplyMatrices(this.frame, c.matrixWorld);
    this.cameraBasis.setFromMatrix4(this.worldMatrix);
    this.sky.draw(this.renderer, c, this.centreToEye, this.cameraBasis);
    this.worldToLocal.setFromRotationMatrix(this.frame).invert();
    this.vehicle.quaternion.copy(state.orientation).premultiply(this.worldToLocal);
    this.exhaust.visible = state.throttle > 0.01;
    const length = state.throttle * 3;
    this.exhaust.scale.set(0.6 + state.throttle * 0.4, length, 0.6 + state.throttle * 0.4);
    this.exhaust.position.y = -1.6 - length / 2;
    this.sun.position.set(
      SUN_DIRECTION.dot(this.localX),
      SUN_DIRECTION.dot(this.radial),
      SUN_DIRECTION.dot(this.localZ)
    );
    this.shadow.visible = h < 30;
    this.shadow.position.set(0, -h + 0.015, 0);
    this.shadow.scale.setScalar(2 + h * 0.08);
    this.shadow.material.opacity = 0.33 * Math.max(0, 1 - h / 30);
    this.renderer.render(this.local, c);
  }

  dispose() {
    this.canvas.removeEventListener('pointerdown', this.pointerDown);
    this.canvas.removeEventListener('pointermove', this.pointerMove);
    this.canvas.removeEventListener('pointerup', this.pointerUp);
    this.canvas.removeEventListener('lostpointercapture', this.pointerUp);
    this.canvas.removeEventListener('wheel', this.zoom);
    this.craft.dispose();
    this.trajectory.dispose();
    this.coast.material.dispose();
    this.occulted.material.dispose();
    this.occluder.geometry.dispose();
    this.occluder.material.dispose();
    for (const s of Object.values(this.labels)) {
      s.material.map?.dispose();
      s.material.dispose();
    }
    this.shadow.geometry.dispose();
    this.shadow.material.dispose();
    this.exhaust.geometry.dispose();
    this.exhaust.material.dispose();
    this.sky.dispose();
    this.renderer.dispose();
  }
}
