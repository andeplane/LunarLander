import type { DigSite } from '../terrain/Excavations';

export const minerals = {
  monazite: { name: 'Monazite', color: '#e2a267' },
  xenotime: { name: 'Xenotime', color: '#aebb88' },
  gold: { name: 'Native gold', color: '#ffce48' },
  diamond: { name: 'Diamond', color: '#99e5f4' },
  glass: { name: 'Orange volcanic glass', color: '#ff813e' },
} as const;
export type Mineral = keyof typeof minerals;
export type Collection = Record<Mineral, number>;
export interface Deposit extends DigSite {
  mineral: Mineral;
  rich?: true;
  strokes: number;
  location: 'ground' | 'hand' | 'cargo' | 'base';
}
export interface Landmarks {
  cable: DigSite;
  hatch: DigSite;
  destination: DigSite;
}
export interface Bearing extends DigSite {
  /** Clockwise from north (-Z), in radians. */
  angle: number;
}
export interface ValleyStory {
  bearings: Bearing[];
  cableStrokes: number;
  hatchStrokes: number;
  visited: boolean;
  cacheInstalled: boolean;
  assayed: boolean;
}
export interface ValleySave {
  base: DigSite;
  sites: Deposit[];
  landmarks: Landmarks;
  collection: Collection;
  story: ValleyStory;
}

export const uncoverStrokes = 3;
const archiveKey = 'rover.mineral-collection.v1';
const valleyKey = 'rover.lost-expedition.v1';

function read(key: string): unknown {
  try {
    return JSON.parse(localStorage.getItem(key) ?? 'null');
  } catch {
    return null;
  }
}

function record(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

function readCollection(value: unknown): Collection {
  const counts: Collection = { monazite: 0, xenotime: 0, gold: 0, diamond: 0, glass: 0 };
  if (record(value)) {
    for (const key of Object.keys(counts) as Mineral[]) {
      const n = value[key];
      if (typeof n === 'number' && Number.isSafeInteger(n) && n > 0) counts[key] = n;
    }
  }
  return counts;
}

export function loadCollection(): Collection {
  const saved = read(valleyKey);
  return readCollection(
    record(saved) && record(saved.collection) ? saved.collection : read(archiveKey)
  );
}

export function newStory(): ValleyStory {
  return {
    bearings: [],
    cableStrokes: 0,
    hatchStrokes: 0,
    visited: false,
    cacheInstalled: false,
    assayed: false,
  };
}

function point(value: unknown): value is DigSite {
  return record(value) && Number.isFinite(value.x) && Number.isFinite(value.z);
}

function strokes(value: unknown) {
  return typeof value === 'number' && Number.isInteger(value)
    ? Math.min(uncoverStrokes, Math.max(0, value))
    : 0;
}

function readSite(value: unknown): Deposit | undefined {
  if (
    !record(value) ||
    !point(value) ||
    typeof value.mineral !== 'string' ||
    !Object.keys(minerals).includes(value.mineral)
  )
    return;
  const archived = value.location === 'base';
  return {
    x: value.x,
    z: value.z,
    mineral: value.mineral as Mineral,
    ...(value.rich === true && value.mineral !== 'glass' ? { rich: true as const } : {}),
    strokes: archived ? uncoverStrokes : strokes(value.strokes),
    // A resumed expedition starts in the vault. Only specimens already delivered are secured.
    location: archived ? 'base' : 'ground',
  };
}

function readStory(value: unknown, glassArchived: boolean): ValleyStory {
  const story = newStory();
  if (!record(value)) return story;
  if (Array.isArray(value.bearings)) {
    for (const b of value.bearings.slice(0, 2)) {
      if (record(b) && point(b) && typeof b.angle === 'number' && Number.isFinite(b.angle))
        story.bearings.push({ x: b.x, z: b.z, angle: b.angle });
    }
  }
  story.cacheInstalled = value.cacheInstalled === true;
  story.visited = story.cacheInstalled || value.visited === true;
  story.hatchStrokes = story.visited ? uncoverStrokes : strokes(value.hatchStrokes);
  story.cableStrokes = story.hatchStrokes ? uncoverStrokes : strokes(value.cableStrokes);
  story.assayed = glassArchived && value.assayed === true;
  return story;
}

export function loadValley(): ValleySave | undefined {
  const data = read(valleyKey);
  if (
    !record(data) ||
    !point(data.base) ||
    !Array.isArray(data.sites) ||
    data.sites.length < 2 ||
    data.sites.length > 32 ||
    !record(data.landmarks) ||
    !point(data.landmarks.cable) ||
    !point(data.landmarks.hatch) ||
    !point(data.landmarks.destination)
  )
    return;
  const sites: Deposit[] = [];
  for (const entry of data.sites) {
    const site = readSite(entry);
    if (!site) return;
    sites.push(site);
  }
  const glass = sites[sites.length - 1];
  if (glass.mineral !== 'glass' || sites.slice(0, -1).some((s) => s.mineral === 'glass')) return;
  return {
    base: data.base,
    sites,
    landmarks: {
      cable: data.landmarks.cable,
      hatch: data.landmarks.hatch,
      destination: data.landmarks.destination,
    },
    collection: readCollection(data.collection),
    story: readStory(data.story, glass.location === 'base'),
  };
}

export function saveValley(save: ValleySave) {
  try {
    localStorage.setItem(valleyKey, JSON.stringify(save));
  } catch {
    /* Progress remains available during the current game. */
  }
}

export function saveCollection(collection: Collection) {
  try {
    localStorage.setItem(archiveKey, JSON.stringify(collection));
  } catch {
    /* Progress remains available during the current game. */
  }
}
