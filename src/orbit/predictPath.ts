import type { FlightPath, FlightState } from './flight';
import { TERRAIN_MAX_HEIGHT, TERRAIN_MIN_HEIGHT, terrainHeight } from './geology';
import { CHART_RADIUS, groundFrame, LUNAR_MU, MOON_RADIUS, velocities } from './orbitalFrame';
import { firstGroundCrossing } from './terrainContact';

const TAU = 2 * Math.PI;
const MIN_TANGENTIAL_SPEED = 1e-8;
const MIN_APSIS_ECCENTRICITY = 1e-5;
const PATH_SEGMENTS = 240;

function positive(angle: number) {
  return ((angle % TAU) + TAU) % TAU;
}

function osculatingOrbit(s: FlightState) {
  const r = Math.hypot(s.x, s.y, s.z);
  const { radial: up, downrange } = groundFrame(s);
  const { radial, tangent } = velocities(s);
  const momentum = r * Math.abs(tangent);
  const p = (momentum * momentum) / LUNAR_MU;
  // In the current radial / downrange basis, r(theta) = p / (1 + ec*cos + es*sin).
  const ec = p / r - 1;
  const es = (-momentum * radial) / LUNAR_MU;
  const ecc = Math.hypot(ec, es);
  const periRadius = p / (1 + ecc);
  // Energy remains well conditioned as angular momentum tends to zero.
  const inverseAxis = 2 / r - (radial * radial + tangent * tangent) / LUNAR_MU;
  const apoRadius = inverseAxis > 0 ? 2 / inverseAxis - periRadius : null;
  const phase = Math.atan2(es, ec);
  // Half-angle form avoids cancellation for a nearly radial trajectory (ec ≈ -1).
  const radiusAt = (theta: number) =>
    p / (p / r - 2 * ec * Math.sin(theta / 2) ** 2 + es * Math.sin(theta));
  const point = ({ theta, radius }: { theta: number; radius: number }) => {
    const c = Math.cos(theta);
    const sn = Math.sin(theta);
    return {
      x: radius * (up.x * c + downrange.x * sn),
      y: radius * (up.y * c + downrange.y * sn),
      z: radius * (up.z * c + downrange.z * sn),
    };
  };
  return { r, up, radial, tangent, p, ec, es, ecc, periRadius, apoRadius, phase, radiusAt, point };
}
type Orbit = ReturnType<typeof osculatingOrbit>;

// With vanishing angular momentum the ellipse collapses to a line through the centre.
function plotVertical(path: FlightPath, { radial, up, r }: Orbit) {
  const energy = (radial * radial) / 2 - LUNAR_MU / r;
  const apex = energy < 0 ? -LUNAR_MU / energy : null;
  path.apoAltitude = apex === null ? null : apex - MOON_RADIUS;
  if (radial > 0 && (apex === null || apex > CHART_RADIUS)) {
    path.points.push(up.clone().multiplyScalar(CHART_RADIUS));
    return;
  }
  if (radial > 0 && apex !== null) {
    path.apoapsis = up.clone().multiplyScalar(apex);
    path.points.push(path.apoapsis);
  }
  path.impact = up.clone().multiplyScalar(MOON_RADIUS + terrainHeight(up.x, up.y, up.z));
  path.points.push(path.impact);
}

function crossing({ r, p, ec, es }: Orbit, radius: number, direction: 'inbound' | 'outbound') {
  // Solve for tan(theta/2). Subtracting near-equal angles around pi would
  // lose the short arc between the craft and terrain on a steep approach.
  const c = (p * (radius - r)) / (r * radius);
  const a = c - 2 * ec;
  const b = 2 * es;
  const discriminant = b * b - 4 * a * c;
  if (discriminant < 0) return Infinity;
  const q = -(b + (b >= 0 ? 1 : -1) * Math.sqrt(discriminant)) / 2;
  let next = Infinity;
  for (const t of [q / a, c / q]) {
    const theta = 2 * Math.atan(t);
    const radialSign = ec * Math.sin(theta) - es * Math.cos(theta);
    if (direction === 'inbound' ? radialSign < 0 : radialSign >= 0) {
      next = Math.min(next, positive(theta));
    }
  }
  return next;
}

function plotLimit(orbit: Orbit, path: FlightPath) {
  const { apoRadius, periRadius, phase, point, radiusAt } = orbit;
  let end = TAU;
  if (apoRadius === null || apoRadius > CHART_RADIUS)
    end = Math.min(end, crossing(orbit, CHART_RADIUS, 'outbound'));
  if (periRadius > MOON_RADIUS + TERRAIN_MAX_HEIGHT) return end;
  // Stop the search at the deepest possible terrain. Beyond that point the
  // craft must already have struck, even when the mean sphere is still clear.
  if (periRadius <= MOON_RADIUS + TERRAIN_MIN_HEIGHT)
    end = Math.min(end, crossing(orbit, MOON_RADIUS + TERRAIN_MIN_HEIGHT, 'inbound'));
  const hit = firstGroundCrossing({
    end,
    minimumAt: positive(phase),
    minimumRadius: periRadius,
    groundMetresPerUnit: MOON_RADIUS,
    radiusAt,
    heightAt(theta) {
      const direction = point({ theta, radius: 1 });
      return terrainHeight(direction.x, direction.y, direction.z);
    },
  });
  if (hit === null) return end;
  path.impact = point({ theta: hit, radius: radiusAt(hit) });
  return hit;
}

function plotApsides(path: FlightPath, orbit: Orbit, end: number) {
  const { ecc, phase, periRadius, apoRadius, point } = orbit;
  if (ecc <= MIN_APSIS_ECCENTRICITY) return;
  if (positive(phase) <= end) path.periapsis = point({ theta: phase, radius: periRadius });
  if (positive(phase + Math.PI) <= end && apoRadius !== null && apoRadius <= CHART_RADIUS)
    path.apoapsis = point({ theta: phase + Math.PI, radius: apoRadius });
}

/** Sample the osculating conic (engines off), starting at the craft and ending at the
 * first impact, one revolution, or the outgoing five-radius chart boundary. */
export function predictPath(s: FlightState): FlightPath {
  const orbit = osculatingOrbit(s);
  const { periRadius, apoRadius, radiusAt, point } = orbit;
  const path: FlightPath = {
    points: [{ x: s.x, y: s.y, z: s.z }],
    impact: null,
    periapsis: null,
    apoapsis: null,
    periAltitude: periRadius - MOON_RADIUS,
    apoAltitude: apoRadius === null ? null : apoRadius - MOON_RADIUS,
  };
  if (s.status !== 'flying') return path;
  if (orbit.tangent < MIN_TANGENTIAL_SPEED) {
    plotVertical(path, orbit);
    return path;
  }
  const end = plotLimit(orbit, path);
  for (let i = 1; i <= PATH_SEGMENTS; i++) {
    const theta = (end * i) / PATH_SEGMENTS;
    const radius = radiusAt(theta);
    path.points.push(i === PATH_SEGMENTS && path.impact ? path.impact : point({ theta, radius }));
  }
  plotApsides(path, orbit, end);
  return path;
}
