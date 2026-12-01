import { Vector3 } from 'three';
import type { FlightState } from './flight';

type InstrumentState = Pick<FlightState, 'x' | 'y' | 'z' | 'vx' | 'vy' | 'vz' | 'orientation'>;
type DisplayPoint = { x: number; y: number; z: number };
const RAD = Math.PI / 180;
const TAU = 2 * Math.PI;
const R = 84;
const CARDINALS = ['N', 'E', 'S', 'W'];

/** Display x is right, y is up and z is distance toward the visible hemisphere. */
export function instrumentFrame(s: InstrumentState) {
  const inverse = s.orientation.clone().conjugate();
  const project = (world: Vector3) => {
    const body = world.applyQuaternion(inverse);
    return new Vector3(body.x, body.z, body.y);
  };
  const radial = new Vector3(s.x, s.y, s.z).normalize();
  // Geographic east = north pole × radial. At either pole use the east
  // direction approached along the prime meridian (world +X longitude zero).
  const east = new Vector3(radial.z, 0, -radial.x);
  if (east.lengthSq() < 1e-20) east.set(0, 0, -1);
  east.normalize();
  const north = radial.clone().cross(east).normalize();
  const velocity = new Vector3(s.vx, s.vy, s.vz);
  return {
    up: project(radial),
    east: project(east),
    north: project(north),
    prograde: velocity.lengthSq() > 1e-12 ? project(velocity.normalize()) : null,
  };
}
type Frame = ReturnType<typeof instrumentFrame>;

export function headingDegrees(frame: Frame) {
  return (Math.round(Math.atan2(frame.east.z, frame.north.z) / RAD) + 360) % 360;
}

// Local directions are stored as east, elevation and north components.
function localDirection(heading: number, pitch: number) {
  const latitude = pitch * RAD;
  const longitude = heading * RAD;
  return new Vector3(
    Math.sin(longitude) * Math.cos(latitude),
    Math.sin(latitude),
    Math.cos(longitude) * Math.cos(latitude)
  );
}

function graticule() {
  const lines: { points: Vector3[]; color: string; width: number }[] = [];
  for (let heading = 0; heading < 360; heading += 30) {
    const points: Vector3[] = [];
    for (let pitch = -90; pitch <= 90; pitch += 5) points.push(localDirection(heading, pitch));
    lines.push({ points, color: heading % 90 === 0 ? '#b8d3cc80' : '#b8d3cc32', width: 0.9 });
  }
  for (let pitch = -75; pitch <= 75; pitch += 15) {
    const points: Vector3[] = [];
    for (let heading = 0; heading <= 360; heading += 5) points.push(localDirection(heading, pitch));
    lines.push({
      points,
      color: pitch === 0 ? '#ffe2a9' : pitch % 30 === 0 ? '#d5e3d99c' : '#d5e3d946',
      width: pitch === 0 ? 1.8 : 0.9,
    });
  }
  return lines;
}
const GRID = graticule();

function onDisplay(direction: Vector3, frame: Frame): DisplayPoint {
  const { east, up, north } = frame;
  return {
    x: east.x * direction.x + up.x * direction.y + north.x * direction.z,
    y: east.y * direction.x + up.y * direction.y + north.y * direction.z,
    z: east.z * direction.x + up.z * direction.y + north.z * direction.z,
  };
}

function drawGround(ctx: CanvasRenderingContext2D, up: DisplayPoint) {
  ctx.fillStyle = '#654637';
  ctx.fillRect(-R, -R, 2 * R, 2 * R);
  // The horizon projects to a half ellipse with minor radius |up.z|. The
  // opposite half of the sky outline is the visible limb of the sphere.
  ctx.save();
  ctx.rotate(Math.atan2(-up.y, up.x));
  ctx.fillStyle = '#285363';
  ctx.beginPath();
  ctx.arc(0, 0, R, -Math.PI / 2, Math.PI / 2);
  for (let step = 0; step <= 40; step++) {
    const a = (step * Math.PI) / 40;
    ctx.lineTo(-up.z * R * Math.sin(a), R * Math.cos(a));
  }
  ctx.closePath();
  ctx.fill();
  ctx.restore();
}

function drawGrid(ctx: CanvasRenderingContext2D, frame: Frame) {
  for (const line of GRID) {
    ctx.beginPath();
    let previous: DisplayPoint | undefined;
    for (const sample of line.points) {
      const p = onDisplay(sample, frame);
      if (previous && previous.z >= 0 !== p.z >= 0) {
        const t = previous.z / (previous.z - p.z);
        const x = R * (previous.x + t * (p.x - previous.x));
        const y = -R * (previous.y + t * (p.y - previous.y));
        if (previous.z >= 0) ctx.lineTo(x, y);
        else ctx.moveTo(x, y);
      }
      if (p.z >= 0) {
        if (!previous) ctx.moveTo(R * p.x, -R * p.y);
        else ctx.lineTo(R * p.x, -R * p.y);
      }
      previous = p;
    }
    ctx.strokeStyle = line.color;
    ctx.lineWidth = line.width;
    ctx.stroke();
  }
}

function label(ctx: CanvasRenderingContext2D, value: string, x: number, y: number, color: string) {
  ctx.strokeStyle = '#142127';
  ctx.lineWidth = 2.7;
  ctx.strokeText(value, x, y);
  ctx.fillStyle = color;
  ctx.fillText(value, x, y);
}

function drawLabels(ctx: CanvasRenderingContext2D, frame: Frame) {
  // Move the cardinal labels toward the near pole when looking straight up or down.
  const labelPitch = Math.abs(frame.up.z) > 0.88 ? Math.sign(frame.up.z) * 25 : 7;
  for (let i = 0; i < CARDINALS.length; i++) {
    const cardinal = onDisplay(localDirection(i * 90, labelPitch), frame);
    if (cardinal.z > 0.25) {
      ctx.font = 'bold 12px ui-monospace, monospace';
      label(ctx, CARDINALS[i], R * cardinal.x, -R * cardinal.y, '#fff0d2');
    }
    ctx.font = 'bold 9px ui-monospace, monospace';
    for (const pitch of [-60, -30, 30, 60]) {
      const tick = onDisplay(localDirection(i * 90 + 22.5, pitch + 3), frame);
      if (tick.z > 0.62 && tick.z < 0.99) {
        label(ctx, pitch > 0 ? `+${pitch}` : String(pitch), R * tick.x, -R * tick.y, '#edf5ea');
      }
    }
  }
}

function vectorSymbol(ctx: CanvasRenderingContext2D, prograde: boolean, size: number) {
  ctx.beginPath();
  ctx.arc(0, 0, size, 0, TAU);
  if (prograde) {
    for (let i = 0; i < 3; i++) {
      const a = -Math.PI / 2 + (i * TAU) / 3;
      ctx.moveTo(size * Math.cos(a), size * Math.sin(a));
      ctx.lineTo((size + 3) * Math.cos(a), (size + 3) * Math.sin(a));
    }
  } else {
    const d = size * 0.71;
    ctx.moveTo(-d, -d);
    ctx.lineTo(d, d);
    ctx.moveTo(-d, d);
    ctx.lineTo(d, -d);
  }
  ctx.stroke();
}

function marker(ctx: CanvasRenderingContext2D, direction: DisplayPoint, prograde: boolean) {
  const sign = prograde ? 1 : -1;
  const x = direction.x * sign;
  const y = -direction.y * sign;
  ctx.save();
  ctx.strokeStyle = '#9dffd1';
  ctx.lineWidth = 1.9;
  if (direction.z * sign >= 0) {
    ctx.translate(R * x, R * y);
    ctx.shadowColor = '#061710';
    ctx.shadowBlur = 2;
    vectorSymbol(ctx, prograde, 5.5);
  } else {
    const side = Math.hypot(x, y);
    // Exactly behind has no unique turn direction. Show the aft symbol without an arrow.
    const dx = side < 0.005 ? 0 : x / side;
    const dy = side < 0.005 ? 1 : y / side;
    ctx.translate(94 * dx, 94 * dy);
    if (side >= 0.005) {
      ctx.save();
      ctx.rotate(Math.atan2(dy, dx));
      ctx.setLineDash([2, 1.5]);
      ctx.beginPath();
      ctx.moveTo(-1, -5);
      ctx.lineTo(4, 0);
      ctx.lineTo(-1, 5);
      ctx.stroke();
      ctx.restore();
    }
    // Keep the label horizontal and inside the canvas, even at the extreme right/left.
    ctx.translate(-18 * dx, -18 * dy);
    ctx.font = 'bold 9px ui-monospace, monospace';
    label(ctx, 'AFT', 0, 0, '#b7ffda');
    ctx.translate(12 * dx, 12 * dy);
    ctx.strokeStyle = '#9dffd1';
    ctx.lineWidth = 1.5;
    vectorSymbol(ctx, prograde, 3.6);
  }
  ctx.restore();
}

export class Navball {
  private readonly ctx: CanvasRenderingContext2D;
  private accessibleLabel = '';

  constructor(private readonly canvas: HTMLCanvasElement) {
    const ctx = canvas.getContext('2d');
    if (!ctx) throw new Error('Flight attitude display needs a 2D canvas');
    this.ctx = ctx;
    canvas.setAttribute('role', 'img');
  }

  update(state: InstrumentState) {
    const canvas = this.canvas;
    const ctx = this.ctx;
    const ratio = Math.min(window.devicePixelRatio || 1, 3);
    const width = Math.round(canvas.clientWidth * ratio);
    const height = Math.round(canvas.clientHeight * ratio);
    if (!width || !height) return;
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    const scale = Math.min(width, height) / 200;
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, width, height);
    ctx.setTransform(scale, 0, 0, scale, width / 2, height / 2);
    ctx.lineJoin = 'round';
    ctx.lineCap = 'round';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';

    const frame = instrumentFrame(state);
    ctx.fillStyle = '#121c22';
    ctx.strokeStyle = '#657078';
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.arc(0, 0, 98, 0, TAU);
    ctx.fill();
    ctx.stroke();
    ctx.beginPath();
    ctx.arc(0, 0, R, 0, TAU);
    ctx.save();
    ctx.clip();
    drawGround(ctx, frame.up);
    drawGrid(ctx, frame);
    const shade = ctx.createRadialGradient(-12, -18, 30, 0, 0, R);
    shade.addColorStop(0, 'transparent');
    shade.addColorStop(1, '#0a121d55');
    ctx.fillStyle = shade;
    ctx.fillRect(-R, -R, R * 2, R * 2);
    drawLabels(ctx, frame);
    ctx.restore();
    ctx.strokeStyle = '#859092';
    ctx.lineWidth = 1.3;
    ctx.beginPath();
    for (let i = 0; i < 36; i++) {
      const a = (i * TAU) / 36;
      const r = i % 3 === 0 ? 93 : 89;
      ctx.moveTo(86 * Math.sin(a), 86 * Math.cos(a));
      ctx.lineTo(r * Math.sin(a), r * Math.cos(a));
    }
    ctx.stroke();
    if (frame.prograde) {
      marker(ctx, frame.prograde, true);
      marker(ctx, frame.prograde, false);
    }
    ctx.strokeStyle = '#ffcd77';
    ctx.lineWidth = 2.5;
    ctx.beginPath();
    ctx.moveTo(-22, 1);
    ctx.lineTo(-12, 1);
    ctx.lineTo(-8, 5);
    ctx.moveTo(8, 5);
    ctx.lineTo(12, 1);
    ctx.lineTo(22, 1);
    ctx.stroke();
    ctx.fillStyle = ctx.strokeStyle;
    ctx.beginPath();
    ctx.arc(0, 0, 1.5, 0, TAU);
    ctx.fill();

    const pitch = Math.round(Math.asin(Math.min(1, Math.max(-1, frame.up.z))) / RAD);
    const heading = headingDegrees(frame);
    const bearing = Math.abs(pitch) === 90 ? '' : `, heading ${heading} degrees`;
    const speed = frame.prograde
      ? `${frame.prograde.z >= 0 ? 'Prograde' : 'Retrograde'} on the forward hemisphere.`
      : 'No velocity direction.';
    const description = `Thrust axis pitch ${pitch} degrees${bearing}. ${speed}`;
    if (description !== this.accessibleLabel) {
      this.accessibleLabel = description;
      canvas.setAttribute('aria-label', description);
    }
  }
}
