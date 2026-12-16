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
  if (prograde) {
    ctx.fillStyle = ctx.strokeStyle;
    ctx.beginPath();
    ctx.arc(0, 0, 1, 0, TAU);
    ctx.fill();
  }
}

type CueName = 'PRO' | 'RET' | 'UP';
type Cue = { name: CueName; x: number; y: number; aft: boolean; arrow: boolean };
const BLUE = '#84ccff';
const MINT = '#9dffd1';

function cue(name: CueName, direction: DisplayPoint, sign = 1): Cue {
  const x = sign * direction.x;
  const y = -sign * direction.y;
  const aft = sign * direction.z < 0;
  if (!aft) return { name, x: R * x, y: R * y, aft, arrow: false };
  const side = Math.hypot(x, y);
  // Exactly aft has no preferred turn direction. Park the symbol on the bottom bezel.
  return side < 0.005
    ? { name, x: 0, y: 89, aft, arrow: false }
    : { name, x: (89 * x) / side, y: (89 * y) / side, aft, arrow: true };
}

interface Caption {
  text: string;
  x: number;
  y: number;
  half: number;
  color: string;
}

function cueColor(group: Cue[]) {
  return group.length > 1 ? '#edf4f6' : group[0].name === 'UP' ? BLUE : MINT;
}

function addCaption(group: Cue[], marks: Cue[], captions: Caption[]) {
  const first = group[0];
  const text = group.map((m) => m.name).join('/') + (first.aft ? ' AFT' : '');
  const half = text.length * 2.85 + 2;
  const inward = first.y > 10 ? -1 : 1;
  // Prefer a caption above/below its symbol. Allow more clearance for two
  // vectors on opposite sides of the same near-horizon bearing.
  for (let row = 1; row <= 24; row++) {
    const dy = Math.ceil(row / 2) * 13 * (row % 2 ? inward : -inward);
    const y = Math.max(-85, Math.min(85, first.y + dy));
    const limit = Math.sqrt(96 ** 2 - (Math.abs(y) + 4.5) ** 2) - half;
    const x = Math.max(-limit, Math.min(limit, first.x));
    if (Math.abs(x) < half + 22 && Math.abs(y - 2) < 7) continue; // Preserve the fixed reticle.
    if (marks.some((m) => Math.abs(x - m.x) < half + 7 && Math.abs(y - m.y) < 10)) continue;
    if (captions.some((c) => Math.abs(x - c.x) < half + c.half + 2 && Math.abs(y - c.y) < 11))
      continue;
    captions.push({
      text,
      x,
      y,
      half,
      color: cueColor(group),
    });
    break;
  }
}

/** Preserve each projected direction. Co-located targets share a caption instead of
 * placing two labels at the same position, notably RET and UP in a vertical descent. */
export function navigationCues(frame: Frame) {
  const marks = [cue('UP', frame.up)];
  if (frame.prograde) marks.push(cue('PRO', frame.prograde), cue('RET', frame.prograde, -1));
  const groups: Cue[][] = [];
  for (const mark of marks) {
    const same = groups.find(
      ([g]) => g.aft === mark.aft && Math.hypot(g.x - mark.x, g.y - mark.y) < 10
    );
    if (same) same.push(mark);
    else groups.push([mark]);
  }

  const captions: Caption[] = [];
  for (const group of groups) addCaption(group, marks, captions);
  return { groups, captions };
}

function drawRimArrow(ctx: CanvasRenderingContext2D, group: Cue[]) {
  const first = group[0];
  if (first.aft && group.some((m) => m.arrow)) {
    const bearing = group.find((m) => m.arrow) ?? first;
    ctx.save();
    ctx.rotate(Math.atan2(bearing.y, bearing.x));
    ctx.strokeStyle = cueColor(group);
    ctx.lineWidth = 1.7;
    ctx.setLineDash([2, 1.4]);
    ctx.beginPath();
    ctx.moveTo(93, -4);
    ctx.lineTo(97, 0);
    ctx.lineTo(93, 4);
    ctx.stroke();
    ctx.restore();
  }
}

function drawSymbol(ctx: CanvasRenderingContext2D, mark: Cue, group: Cue[]) {
  ctx.save();
  ctx.translate(mark.x, mark.y);
  ctx.strokeStyle = mark.name === 'UP' ? BLUE : MINT;
  ctx.lineWidth = 1.8;
  ctx.shadowColor = '#061710';
  ctx.shadowBlur = 2;
  const size = mark.aft ? 3.6 : 5.5;
  if (mark.name === 'UP') {
    // Enclose a coincident velocity ring so both shapes remain visible.
    const r = group.length > 1 ? size + 4 : size;
    ctx.beginPath();
    ctx.moveTo(0, -r);
    ctx.lineTo(r, 0);
    ctx.lineTo(0, r);
    ctx.lineTo(-r, 0);
    ctx.closePath();
    ctx.stroke();
  } else vectorSymbol(ctx, mark.name === 'PRO', size);
  ctx.restore();
}

function drawCues(ctx: CanvasRenderingContext2D, frame: Frame) {
  const { groups, captions } = navigationCues(frame);
  for (const group of groups) {
    drawRimArrow(ctx, group);
    for (const mark of group) drawSymbol(ctx, mark, group);
  }
  ctx.font = 'bold 9px ui-monospace, monospace';
  for (const caption of captions) label(ctx, caption.text, caption.x, caption.y, caption.color);
}

export class Navball {
  private readonly ctx: CanvasRenderingContext2D;
  private accessibleLabel = '';

  constructor(private readonly canvas: HTMLCanvasElement) {
    const ctx = canvas.getContext('2d');
    if (!ctx) throw new Error('Flight attitude display needs a 2D canvas');
    this.ctx = ctx;
    canvas.setAttribute('role', 'img');
    canvas.title =
      'Steer until the target meets the gold center dot. UP is upright. Turn toward a dashed rim arrow to bring an aft target into view.';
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
    drawCues(ctx, frame);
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
