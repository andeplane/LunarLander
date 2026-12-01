import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  type Deposit,
  Expedition,
  loadCollection,
  oxygenCapacity,
  uncoverStrokes,
} from './Expedition';

const home = { x: 0, z: 0 };
const boots = { x: 30, z: 0 };
const parked = { x: 32, z: 0 };
function sample(x = boots.x): Deposit {
  return { x, z: 0, strokes: 0, mineral: 'diamond', location: 'ground' };
}
function sortie(...sites: Deposit[]) {
  const mission = new Expedition(home, sites);
  mission.launch();
  mission.phase = 'eva';
  return mission;
}
afterEach(() => vi.unstubAllGlobals());

describe('lunar sample recovery', () => {
  it('requires the rover at the signal and boots within reach for each cut', () => {
    const site = sample(),
      mission = sortie(site);
    mission.workSite(boots, home);
    mission.workSite(home, parked);
    expect(site.strokes).toBe(0);
    for (let i = 0; i < uncoverStrokes; i++) {
      expect(mission.workSite(boots, parked)).toBe(site);
      expect(mission.hand).toBeUndefined();
    }
    mission.workSite(boots, parked);
    expect(mission.hand).toBe(site);
    mission.load(home, boots);
    expect(mission.cargo).toHaveLength(0);
    mission.load(parked, boots);
    mission.launch();
    mission.dock(parked);
    expect(mission.collection.diamond).toBe(0);
    expect(mission.cargo).toEqual([site]);
    mission.tick(40);
    const store = new Map();
    vi.stubGlobal('localStorage', storeStorage(store));
    mission.dock(home);
    mission.dock(home);
    expect(mission.cargo).toHaveLength(0);
    expect(mission.oxygen).toBe(oxygenCapacity);
    expect(loadCollection().diamond).toBe(1);
    expect(mission.tick(1000)).toBe(false);
  });
  it('returns loose and stowed finds to their sites after a rescue while preserving archived finds', () => {
    const sites = [sample(10), sample(20), sample(30)];
    const mission = sortie(...sites);
    sites[0].location = 'base';
    sites[1].location = 'cargo';
    sites[2].location = 'hand';
    mission.collection.diamond = 1;
    expect(mission.tick(oxygenCapacity)).toBe(true);
    expect(mission.phase).toBe('lost');
    expect(mission.tick(30)).toBe(false);
    expect(mission.oxygen).toBe(0);
    mission.returnToStation();
    expect(mission.phase).toBe('base');
    expect(mission.oxygen).toBe(oxygenCapacity);
    expect(sites.map((site) => site.location)).toEqual(['base', 'ground', 'ground']);
    expect(mission.collection.diamond).toBe(1);
  });
  it('loads valid counts when an older or damaged archive is missing entries', () => {
    vi.stubGlobal('localStorage', { getItem: () => '{"diamond":2,"gold":-1,"monazite":"broken"}' });
    expect(loadCollection()).toEqual({ diamond: 2, gold: 0, monazite: 0, xenotime: 0, glass: 0 });
  });
});
function storeStorage(map: Map<string, string>) {
  return {
    getItem: (key: string) => map.get(key),
    setItem: (key: string, value: string) => map.set(key, value),
  };
}

describe('the lost expedition valley', () => {
  const cable = { x: 0, z: -60 },
    hatch = { x: 8, z: -60 },
    destination = { x: 86, z: -109 };
  const landmarks = () => ({ cable, hatch, destination });
  const makeSites = (): Deposit[] => [
    { ...sample(), mineral: 'xenotime' },
    { ...sample(40), mineral: 'monazite' },
    { ...sample(50), mineral: 'gold' },
    { ...sample(60), mineral: 'diamond' },
    { ...sample(), ...destination, mineral: 'glass' },
  ];
  function open() {
    return Expedition.open(home, makeSites, landmarks);
  }
  function discover(mission: Expedition) {
    mission.launch();
    mission.phase = 'eva';
    for (let i = 0; i < uncoverStrokes; i++) mission.digStory('cable', cable);
    for (let i = 0; i < uncoverStrokes; i++) mission.digStory('hatch', hatch);
    expect(mission.visitShelter(hatch)).toBe(true);
    mission.launch();
    mission.dock(home);
  }
  it('rejects near-coincident and near-parallel bearings and remembers a useful cross bearing', () => {
    vi.stubGlobal('localStorage', storeStorage(new Map()));
    const mission = open();
    mission.launch();
    mission.recordBearing(home);
    for (const p of [
      { x: 3, z: 0 },
      { x: 0, z: -25 },
      { x: 0, z: -80 },
    ])
      mission.recordBearing(p);
    expect(mission.story.bearings).toHaveLength(1);
    mission.recordBearing({ x: 38, z: -15 });
    expect(mission.story.bearings).toHaveLength(2);
    expect(open().story.bearings).toEqual(mission.story.bearings);
    expect(mission.story.bearings[0].angle).toBe(0);
    expect(mission.story.bearings[1].angle).toBeLessThan(0);
  });
  it('migrates the vault once and recovers the same valley, excavations and secure cargo after reload', () => {
    const storage = new Map([['rover.mineral-collection.v1', JSON.stringify({ gold: 4 })]]);
    vi.stubGlobal('localStorage', storeStorage(storage));
    const mission = open();
    const loose = mission.sites[0],
      banked = mission.sites[1];
    mission.phase = 'eva';
    mission.workSite(loose, loose);
    banked.location = 'cargo';
    mission.launch();
    mission.dock(home);
    storage.set('rover.mineral-collection.v1', JSON.stringify({ gold: 16 }));
    const unexpected = () => {
      throw new Error('Re-rolled valley on resume');
    };
    const resumed = Expedition.open({ x: 999, z: 999 }, unexpected, unexpected);
    expect(resumed.base).toEqual(home);
    expect(resumed.landmarks).toEqual(landmarks());
    expect(resumed.collection.gold).toBe(4);
    expect(resumed.collection.monazite).toBe(1);
    expect(resumed.sites[0]).toMatchObject({ strokes: 1, location: 'ground' });
    expect(resumed.sites[1].location).toBe('base');
  });
  it('recovers a fresh layout from malformed data and still works with storage disabled', () => {
    vi.stubGlobal('localStorage', {
      getItem: (key: string) =>
        key.includes('lost-expedition') ? '{invalid json' : '{"diamond":3}',
      setItem: () => {
        throw new Error('storage unavailable');
      },
    });
    const mission = open();
    expect(mission.landmarks).toEqual(landmarks());
    expect(mission.collection.diamond).toBe(3);
    discover(mission);
    expect(mission.story.visited).toBe(true);
  });

  it('requires an opened shelter and one stowed cylinder, then offers permanent on-site oxygen', () => {
    vi.stubGlobal('localStorage', storeStorage(new Map()));
    const mission = open();
    expect(mission.toggleBottle()).toBe(false);
    mission.phase = 'eva';
    expect(mission.digStory('cable', home)).toBe(false);
    expect(mission.digStory('hatch', hatch)).toBe(false);
    expect(mission.visitShelter(hatch)).toBe(false);
    discover(mission);
    expect(mission.toggleBottle()).toBe(true);
    expect(mission.cargoUsed).toBe(1);
    mission.sites[0].location = 'cargo';
    mission.sites[1].location = 'cargo';
    mission.phase = 'eva';
    expect(mission.workSite(mission.sites[2], mission.sites[2])).toBeUndefined();
    expect(mission.sites[2].strokes).toBe(0);
    expect(mission.installCache(home)).toBe(false);
    expect(mission.bottlePacked).toBe(true);
    mission.tick(100);
    expect(mission.installCache(hatch)).toBe(true);
    expect(mission.oxygen).toBe(oxygenCapacity);
    expect(mission.cargoUsed).toBe(2);
    const resumed = open();
    resumed.phase = 'eva';
    resumed.tick(30);
    expect(resumed.installCache(hatch)).toBe(false);
    expect(resumed.refillCache(home)).toBe(false);
    expect(resumed.refillCache(hatch)).toBe(true);
    expect(resumed.oxygen).toBe(oxygenCapacity);
  });
  it('leaves a replacement cylinder at base after a rescue', () => {
    vi.stubGlobal('localStorage', storeStorage(new Map()));
    const mission = open();
    discover(mission);
    mission.toggleBottle();
    mission.launch();
    mission.tick(oxygenCapacity);
    mission.returnToStation();
    expect(mission.bottlePacked).toBe(false);
    expect(mission.story.visited).toBe(true);
    expect(mission.toggleBottle()).toBe(true);
  });
  it('identifies an available vein when the first survey signal was already mined', () => {
    vi.stubGlobal('localStorage', storeStorage(new Map()));
    const mission = open();
    mission.sites[0].location = 'cargo';
    mission.sites[mission.sites.length - 1].location = 'cargo';
    mission.launch();
    mission.dock(home);
    expect(mission.assayGlass()).toBe(true);
    expect(mission.assaySite).toBe(mission.sites[1]);
    const resumed = open();
    expect(resumed.assaySite).toBe(resumed.sites[1]);
    resumed.sites[1].location = 'cargo';
    resumed.launch();
    resumed.dock(home);
    expect(resumed.collection.monazite).toBe(2);
    expect(resumed.assaySite).toBe(resumed.sites[1]);
  });

  it('banks a bench-identified vein once and renews the ordinary survey while keeping the glass specimen', () => {
    vi.stubGlobal('localStorage', storeStorage(new Map()));
    const mission = open();
    expect(mission.assayGlass()).toBe(false);
    const glass = mission.sites[mission.sites.length - 1];
    glass.location = 'cargo';
    mission.launch();
    expect(mission.assayGlass()).toBe(false);
    mission.dock(home);
    expect(mission.glassArchived).toBe(true);
    expect(mission.assayGlass()).toBe(true);
    expect(mission.assaySite).toBe(mission.sites[0]);
    expect(mission.assayGlass()).toBe(false);
    const resumed = open();
    expect(resumed.story.assayed).toBe(true);
    for (const site of resumed.sites.filter((site) => site.mineral !== 'glass')) {
      resumed.launch();
      resumed.phase = 'eva';
      for (let i = 0; i <= uncoverStrokes; i++) resumed.workSite(site, site);
      resumed.load(site, site);
      resumed.launch();
      resumed.dock(home);
    }
    expect(resumed.collection.xenotime).toBe(2);
    const next = makeSites().slice(0, -1);
    expect(resumed.refreshSurvey(next)).toBe(true);
    expect(resumed.glassArchived).toBe(true);
    expect(open().sites).toEqual(resumed.sites);
    expect(resumed.collection.glass).toBe(1);
  });
});
