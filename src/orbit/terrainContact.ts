import type { OrbitPoint } from './flight';
import { TERRAIN_MAX_HEIGHT, TERRAIN_MAX_SLOPE, terrainHeight } from './geology';
import { MOON_RADIUS } from './orbitalFrame';

const MESH_RESOLUTION_METRES = 0.1;
const CONTACT_BISECTIONS = 36;

/** t is a fraction of a physics step or an angle along a predicted orbit. */
interface Trajectory {
  end: number;
  minimumAt: number;
  minimumRadius: number;
  groundMetresPerUnit: number;
  radiusAt(t: number): number;
  heightAt(t: number): number;
}

interface Sample {
  t: number;
  radius: number;
}

// A near-vertical trajectory can cover the last vertical kilometre within
// centimetres of surface arc, so refine even very short angular intervals.
function refineContact(path: Trajectory, start: Sample, end: Sample) {
  if (end.radius > MOON_RADIUS + path.heightAt(end.t)) return null;
  let clear = start.t;
  let contact = end.t;
  for (let i = 0; i < CONTACT_BISECTIONS; i++) {
    const mid = (clear + contact) / 2;
    if (path.radiusAt(mid) > MOON_RADIUS + path.heightAt(mid)) clear = mid;
    else contact = mid;
  }
  return contact;
}

/** Search in flight order. An entire interval is clear if its minimum radius is
 * above all relief, or above the tallest ground reachable from its starting
 * height under the terrain's slope bound. This also finds intervening ridges
 * when both endpoints are clear. Sub-decimetre grazing is below mesh precision. */
export function firstGroundCrossing(path: Trajectory) {
  const { end, minimumAt, minimumRadius, groundMetresPerUnit, radiusAt, heightAt } = path;
  function search(lo: Sample, hi: Sample, knownHeight?: number): number | null {
    const rMin =
      minimumAt >= lo.t && minimumAt <= hi.t ? minimumRadius : Math.min(lo.radius, hi.radius);
    if (rMin > MOON_RADIUS + TERRAIN_MAX_HEIGHT) return null;
    const ground = knownHeight ?? heightAt(lo.t);
    if (lo.radius <= MOON_RADIUS + ground) return lo.t;
    const distance = (hi.t - lo.t) * groundMetresPerUnit;
    if (rMin > MOON_RADIUS + ground + distance * TERRAIN_MAX_SLOPE) return null;
    if (distance <= MESH_RESOLUTION_METRES) return refineContact(path, lo, hi);
    const t = (lo.t + hi.t) / 2;
    const mid = { t, radius: radiusAt(t) };
    return search(lo, mid, ground) ?? search(mid, hi);
  }
  return search({ t: 0, radius: radiusAt(0) }, { t: end, radius: radiusAt(end) });
}

export function contactFraction(s: OrbitPoint, displacement: OrbitPoint) {
  const { x: dx, y: dy, z: dz } = displacement;
  const distanceSquared = dx * dx + dy * dy + dz * dz;
  const closest = distanceSquared
    ? Math.max(0, Math.min(1, -(s.x * dx + s.y * dy + s.z * dz) / distanceSquared))
    : 0;
  const radiusAt = (t: number) => Math.hypot(s.x + t * dx, s.y + t * dy, s.z + t * dz);
  const minimum = radiusAt(closest);
  if (minimum > MOON_RADIUS + TERRAIN_MAX_HEIGHT) return null;
  const heightAt = (t: number) => {
    const x = s.x + t * dx,
      y = s.y + t * dy,
      z = s.z + t * dz;
    const r = Math.hypot(x, y, z);
    return terrainHeight(x / r, y / r, z / r);
  };
  const arcBound = (Math.sqrt(distanceSquared) * MOON_RADIUS) / minimum;
  return firstGroundCrossing({
    end: 1,
    minimumAt: closest,
    minimumRadius: minimum,
    groundMetresPerUnit: arcBound,
    radiusAt,
    heightAt,
  });
}
