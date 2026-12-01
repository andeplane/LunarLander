import type { DigSite } from '../terrain/Excavations';
import {
  type Deposit,
  type Landmarks,
  loadCollection,
  loadValley,
  minerals,
  newStory,
  saveCollection,
  saveValley,
  uncoverStrokes,
  type ValleyStory,
} from './valleySave';

export {
  type Bearing,
  type Collection,
  type Deposit,
  type Landmarks,
  loadCollection,
  type Mineral,
  minerals,
  uncoverStrokes,
  type ValleyStory,
} from './valleySave';

export const oxygenCapacity = 180;
export const cargoCapacity = 3;
export const distance = (a: DigSite, b: DigSite) => Math.hypot(a.x - b.x, a.z - b.z);

export function survey(
  base: DigSite,
  findGround: (x: number, z: number) => DigSite,
  rotation = 0
): Deposit[] {
  return [32, 56, 74, 91].map((radius, i) => {
    const angle = rotation + [0, 1.2, -1.65, 2.65][i];
    const point = findGround(base.x + Math.sin(angle) * radius, base.z - Math.cos(angle) * radius);
    const roll = Math.random();
    const mineral =
      roll < 0.46 ? 'monazite' : roll < 0.81 ? 'xenotime' : roll < 0.95 ? 'gold' : 'diamond';
    return { x: point.x, z: point.z, mineral, strokes: 0, location: 'ground' };
  });
}

export class Expedition {
  phase: 'base' | 'drive' | 'eva' | 'lost' = 'base';
  oxygen = oxygenCapacity;
  report = 'Drive to a survey signal. Step out, dig, and bring the sample back in your rover.';
  bottlePacked = false;
  constructor(
    readonly base: DigSite,
    public sites: Deposit[],
    readonly collection = loadCollection(),
    readonly landmarks: Landmarks = { cable: base, hatch: base, destination: base },
    readonly story: ValleyStory = newStory(),
    private readonly persistent = false
  ) {}

  static open(base: DigSite, makeSites: () => Deposit[], makeLandmarks: () => Landmarks) {
    const saved = loadValley();
    if (saved)
      return new Expedition(
        saved.base,
        saved.sites,
        saved.collection,
        saved.landmarks,
        saved.story,
        true
      );
    const landmarks = makeLandmarks();
    const mission = new Expedition(
      base,
      makeSites(),
      loadCollection(),
      landmarks,
      newStory(),
      true
    );
    mission.save();
    return mission;
  }

  private save() {
    if (this.persistent)
      saveValley({
        base: this.base,
        sites: this.sites,
        collection: this.collection,
        landmarks: this.landmarks,
        story: this.story,
      });
  }

  get cargoUsed() {
    return this.cargo.length + Number(this.bottlePacked);
  }
  get glassArchived() {
    return this.sites.some((site) => site.mineral === 'glass' && site.location === 'base');
  }

  /** This identified deposit is the practical payoff for analyzing the orange glass. */
  get assaySite(): Deposit | undefined {
    return this.sites.find((site) => site.rich);
  }

  private identifyVein() {
    const remaining = this.sites.filter(
      (site) => site.mineral !== 'glass' && site.location !== 'base'
    );
    const rich =
      remaining.find((site) => site.mineral === 'xenotime') ??
      remaining.find((site) => site.mineral === 'monazite') ??
      remaining[0];
    if (rich) rich.rich = true;
  }

  refreshSurvey(ordinarySites: Deposit[]) {
    if (
      this.phase !== 'base' ||
      !this.sites.every((site) => site.mineral === 'glass' || site.location === 'base')
    )
      return false;
    const glass = this.sites.find((site) => site.mineral === 'glass');
    this.sites = glass ? [...ordinarySites, glass] : ordinarySites;
    if (this.story.assayed) this.identifyVein();
    this.save();
    return true;
  }

  recordBearing(rover: DigSite): string {
    if (this.phase !== 'drive') return 'Take readings from the rover.';
    const bearings = this.story.bearings;
    if (bearings.length >= 2) return 'Both bearings are plotted. Search where the lines meet.';
    const cable = this.landmarks.cable;
    const range = distance(rover, cable);
    if (range < 3) return 'Signal overhead. Step out to search the regolith.';
    const angle = Math.atan2(cable.x - rover.x, rover.z - cable.z);
    const first = bearings[0];
    if (first && (distance(first, rover) < 15 || Math.abs(Math.sin(angle - first.angle)) < 0.25))
      return 'Drive at least 15 m across the first bearing for a second reading.';
    const increment = Math.PI / 180;
    bearings.push({ x: rover.x, z: rover.z, angle: Math.round(angle / increment) * increment });
    this.save();
    return first
      ? 'Two bearings plotted. Search where they cross.'
      : 'Bearing plotted. Take the second reading from another ridge.';
  }

  digStory(part: 'cable' | 'hatch', boots: DigSite) {
    const key = part === 'cable' ? 'cableStrokes' : 'hatchStrokes';
    if (
      this.phase !== 'eva' ||
      this.hand ||
      distance(boots, this.landmarks[part]) > 4.5 ||
      this.story[key] >= uncoverStrokes ||
      (part === 'hatch' && this.story.cableStrokes < uncoverStrokes)
    )
      return false;
    this.story[key]++;
    this.save();
    return true;
  }

  visitShelter(boots: DigSite) {
    if (
      this.phase !== 'eva' ||
      this.story.hatchStrokes < uncoverStrokes ||
      distance(boots, this.landmarks.hatch) > 6
    )
      return false;
    if (!this.story.visited) {
      this.story.visited = true;
      this.save();
    }
    return true;
  }

  toggleBottle() {
    if (
      this.phase !== 'base' ||
      !this.story.visited ||
      this.story.cacheInstalled ||
      (!this.bottlePacked && this.cargoUsed >= cargoCapacity)
    )
      return false;
    this.bottlePacked = !this.bottlePacked;
    return true;
  }
  installCache(boots: DigSite) {
    if (
      this.phase !== 'eva' ||
      !this.story.visited ||
      this.story.cacheInstalled ||
      !this.bottlePacked ||
      distance(boots, this.landmarks.hatch) > 6
    )
      return false;
    this.story.cacheInstalled = true;
    this.bottlePacked = false;
    this.oxygen = oxygenCapacity;
    this.save();
    return true;
  }
  refillCache(boots: DigSite) {
    if (
      this.phase !== 'eva' ||
      !this.story.cacheInstalled ||
      distance(boots, this.landmarks.hatch) > 6
    )
      return false;
    this.oxygen = oxygenCapacity;
    return true;
  }
  assayGlass() {
    if (this.phase !== 'base' || !this.glassArchived || this.story.assayed) return false;
    this.story.assayed = true;
    this.identifyVein();
    const site = this.assaySite;
    this.report = site
      ? `The orange grains are volcanic glass. The matching signature identifies a rich ${minerals[site.mineral].name.toLowerCase()} deposit at signal ${this.sites.indexOf(site) + 1}. One cargo slot yields two specimens.`
      : 'The orange soil contains beads of ancient volcanic glass. This survey is complete. The next survey will mark a rich deposit.';
    this.save();
    return true;
  }

  get cargo() {
    return this.sites.filter((site) => site.location === 'cargo');
  }
  get hand() {
    return this.sites.find((site) => site.location === 'hand');
  }

  launch() {
    this.phase = 'drive';
  }

  tick(seconds: number) {
    if (this.phase === 'base' || this.phase === 'lost') return false;
    this.oxygen = Math.max(0, this.oxygen - seconds);
    if (this.oxygen > 0) return false;
    for (const site of this.sites) {
      if (site.location !== 'base') site.location = 'ground';
    }
    this.phase = 'lost';
    this.bottlePacked = false;
    this.save();
    return true;
  }

  returnToStation() {
    if (this.phase !== 'lost') return;
    this.phase = 'base';
    this.oxygen = oxygenCapacity;
    this.report = 'Suit oxygen replenished. Unsecured samples remain at their dig sites.';
  }

  dock(rover: DigSite) {
    if (this.phase !== 'drive' || distance(rover, this.base) > 9) return;
    const cargo = this.cargo;
    const rich = this.story.assayed ? this.assaySite : undefined;
    for (const site of cargo) {
      this.collection[site.mineral] += site === rich ? 2 : 1;
      site.location = 'base';
    }
    this.phase = 'base';
    this.oxygen = oxygenCapacity;
    this.report = cargo.length
      ? `Archived ${cargo.map((site) => (site === rich ? `2 × ${minerals[site.mineral].name}` : minerals[site.mineral].name)).join(', ')}. Oxygen refilled.`
      : 'Oxygen refilled. The rover is ready.';
    if (this.persistent) this.save();
    else saveCollection(this.collection);
  }

  nearbySite(boots: DigSite) {
    return this.sites.find((site) => site.location === 'ground' && distance(site, boots) <= 2.7);
  }

  workSite(boots: DigSite, rover: DigSite) {
    const site = this.nearbySite(boots);
    if (
      this.phase !== 'eva' ||
      !site ||
      this.hand ||
      this.cargoUsed >= cargoCapacity ||
      distance(site, rover) > 14
    )
      return;
    if (site.strokes < uncoverStrokes) {
      site.strokes++;
      this.save();
      return site;
    }
    site.location = 'hand';
  }

  load(rover: DigSite, boots: DigSite) {
    const sample = this.hand;
    if (
      this.phase === 'eva' &&
      sample &&
      distance(rover, boots) <= 3.6 &&
      this.cargoUsed < cargoCapacity
    )
      sample.location = 'cargo';
  }
}
