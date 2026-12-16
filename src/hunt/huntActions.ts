import type { DigSite } from '../terrain/Excavations';
import {
  cargoCapacity,
  type Deposit,
  distance,
  type Expedition,
  minerals,
  roverLoadRange,
  roverWorkRange,
  uncoverStrokes,
} from './Expedition';

const LOW_OXYGEN_SECONDS = 45;
const SHELTER_REACH = 2.8;

export function drivingGuidance(mission: Expedition, car: DigSite) {
  const home = distance(car, mission.base);
  const shelter = distance(car, mission.landmarks.hatch);
  const low = mission.oxygen < LOW_OXYGEN_SECONDS;
  if (low && mission.story.cacheInstalled && shelter < home)
    return `Low oxygen. Shelter O₂ · ${Math.round(shelter)} m. Refill at the rack.`;

  const nearest = mission.sites
    .filter((site) => site.location === 'ground' && site.mineral !== 'glass')
    .sort((a, b) => distance(car, a) - distance(car, b))[0];
  if (low || !nearest || mission.cargoUsed >= cargoCapacity)
    return `Return to base B · ${Math.round(home)} m`;
  return `Signal ${mission.sites.indexOf(nearest) + 1} · ${Math.round(distance(car, nearest))} m. Park nearby to dig.`;
}

/** An open hatch takes priority even when carrying a specimen. */
export function shelterAction(m: Expedition, boots: DigSite, car: DigSite) {
  const hatch = distance(boots, m.landmarks.hatch) <= SHELTER_REACH;
  if (hatch && m.story.hatchStrokes >= uncoverStrokes)
    return {
      kind: 'enter',
      action: 'Enter shelter',
      guidance: 'A handwheel is set into the hatch.',
    } as const;
  if (m.hand) return;
  const cable = distance(boots, m.landmarks.cable) <= SHELTER_REACH;
  if (cable && m.story.cableStrokes < uncoverStrokes)
    return {
      kind: 'cable',
      action: 'Uncover cable',
      guidance: 'A strip of foil protrudes through the dust.',
    } as const;
  if (hatch && m.story.cableStrokes >= uncoverStrokes)
    return {
      kind: 'hatch',
      action: 'Clear hatch',
      guidance: 'The buried conduit ends at a metal plate.',
    } as const;
  if (cable && distance(boots, car) > roverLoadRange)
    return {
      kind: 'follow',
      action: '',
      guidance: 'Follow the exposed cable to its far end.',
    } as const;
}

function excavationPrompt(mission: Expedition, site: Deposit) {
  if (site.strokes >= uncoverStrokes)
    return {
      kind: 'work',
      site,
      action: 'Pick up sample',
      guidance: `${minerals[site.mineral].name} exposed`,
    } as const;
  const label =
    site.mineral === 'glass'
      ? 'Orange grains in the soil'
      : `Excavating signal ${mission.sites.indexOf(site) + 1}`;
  return {
    kind: 'work',
    site,
    action: 'Dig',
    guidance: `${label} · ${site.strokes}/${uncoverStrokes}`,
  } as const;
}

/** Resolve the prompt before applying an action so it describes this input frame. */
export function sampleAction(mission: Expedition, boots: DigSite, car: DigSite) {
  const range = distance(car, boots);
  const atCar = range <= roverLoadRange;
  const hand = mission.hand;
  if (hand) {
    const guidance = `Carry ${minerals[hand.mineral].name} to the rover · ${Math.round(range)} m`;
    if (atCar) return { kind: 'load', action: 'Load sample', guidance } as const;
    return { kind: 'walk', action: '', guidance } as const;
  }
  const site = mission.nearbySite(boots);
  const full = mission.cargoUsed >= cargoCapacity;
  if (site && !full && distance(car, site) <= roverWorkRange)
    return excavationPrompt(mission, site);

  const guidance = full
    ? 'Cargo full. Drive back to base B.'
    : site
      ? `Park the rover within ${roverWorkRange} m of this signal.`
      : 'Walk to a numbered survey stake. W/S walk · A/D turn.';
  if (atCar) return { kind: 'board', action: 'Board rover', guidance } as const;
  return { kind: 'walk', action: '', guidance } as const;
}

export function roomGuidance(mission: Expedition, { canUnload }: { canUnload: boolean }) {
  const clue =
    'The crew sketched the notch between the twin spires. Look for orange soil at their feet.';
  if (mission.story.cacheInstalled) return clue;
  if (!mission.bottlePacked)
    return `${clue} The oxygen rack needs a bottle from the field station.`;
  if (!canUnload)
    return `Park the rover within ${roverWorkRange} m of the hatch to unload its oxygen bottle.`;
  return clue;
}
