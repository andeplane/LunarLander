import { describe, expect, it } from 'vitest';
import {
  type Deposit,
  Expedition,
  roverLoadRange,
  roverWorkRange,
  uncoverStrokes,
} from './Expedition';
import { drivingGuidance, roomGuidance, sampleAction, shelterAction } from './huntActions';

const home = { x: 0, z: 0 };
const cable = { x: 0, z: -60 };
const hatch = { x: 8, z: -60 };
const destination = { x: 86, z: -109 };
const landmarks = { cable, hatch, destination };
const lowOxygenSeconds = 44;

function fieldMission() {
  const sample: Deposit = { ...cable, mineral: 'diamond', strokes: 0, location: 'ground' };
  const glass: Deposit = { ...destination, mineral: 'glass', strokes: 0, location: 'ground' };
  return new Expedition(home, [sample, glass], { landmarks });
}

describe('field survey prompts', () => {
  it('directs the rover to ordinary samples before the story deposit', () => {
    const mission = fieldMission();
    expect(drivingGuidance(mission, destination)).toMatch(/^Signal 1 /);
    mission.sites[0].location = 'base';
    expect(drivingGuidance(mission, destination)).toMatch(/^Return to base/);
  });

  it('uses the closer shelter during a low oxygen warning only after installation', () => {
    const mission = fieldMission();
    mission.oxygen = lowOxygenSeconds;
    expect(drivingGuidance(mission, hatch)).toMatch(/^Return to base/);
    mission.story.cacheInstalled = true;
    expect(drivingGuidance(mission, hatch)).toMatch(/^Low oxygen/);
    expect(drivingGuidance(mission, home)).toMatch(/^Return to base/);
  });

  it('opens the hatch even when hands are full, but leaves digging unavailable', () => {
    const mission = fieldMission();
    expect(shelterAction(mission, cable, home)?.kind).toBe('cable');
    expect(shelterAction(mission, hatch, home)).toBeUndefined();
    mission.story.cableStrokes = uncoverStrokes;
    expect(shelterAction(mission, hatch, home)?.kind).toBe('hatch');
    mission.sites[0].location = 'hand';
    expect(shelterAction(mission, hatch, home)).toBeUndefined();
    mission.story.hatchStrokes = uncoverStrokes;
    expect(shelterAction(mission, hatch, home)?.kind).toBe('enter');
  });

  it('keeps the exposed cable hint out of the way when boarding nearby', () => {
    const mission = fieldMission();
    mission.story.cableStrokes = uncoverStrokes;
    expect(shelterAction(mission, cable, home)?.kind).toBe('follow');
    expect(shelterAction(mission, cable, cable)).toBeUndefined();
  });

  it('enables work and loading at the same reach as the expedition', () => {
    const mission = fieldMission();
    const parked = { ...cable, x: roverWorkRange };
    const near = { ...cable, x: roverLoadRange };
    expect(sampleAction(mission, cable, home).kind).toBe('walk');
    expect(sampleAction(mission, cable, parked).action).toBe('Dig');
    mission.sites[0].strokes = uncoverStrokes;
    expect(sampleAction(mission, cable, parked).action).toBe('Pick up sample');
    mission.sites[0].location = 'hand';
    expect(sampleAction(mission, cable, parked).kind).toBe('walk');
    expect(sampleAction(mission, cable, near).kind).toBe('load');
  });

  it('asks for the bottle before asking the player to park nearby', () => {
    const mission = fieldMission();
    const outside = { canUnload: false };
    expect(roomGuidance(mission, outside)).toContain('needs a bottle');
    mission.bottlePacked = true;
    expect(roomGuidance(mission, outside)).toMatch(/^Park the rover/);
    mission.story.cacheInstalled = true;
    expect(roomGuidance(mission, outside)).not.toContain('bottle');
  });
});
