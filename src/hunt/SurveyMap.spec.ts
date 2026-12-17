import { afterEach, expect, it, vi } from 'vitest';
import { type Deposit, Expedition } from './Expedition';
import { SurveyMap } from './SurveyMap';

/** Record chart-space coordinates without rasterizing a relief map in the Node test runner. */
function chart() {
  const ctx = {
    arc: vi.fn(),
    beginPath: vi.fn(),
    closePath: vi.fn(),
    createImageData: (w: number, h: number) => ({ data: new Uint8ClampedArray(w * h * 4) }),
    drawImage: vi.fn(),
    fill: vi.fn(),
    fillRect: vi.fn(),
    fillText: vi.fn(),
    lineTo: vi.fn(),
    moveTo: vi.fn(),
    putImageData: vi.fn(),
    restore: vi.fn(),
    rotate: vi.fn(),
    save: vi.fn(),
    setLineDash: vi.fn(),
    stroke: vi.fn(),
    translate: vi.fn(),
  };
  vi.stubGlobal('document', {
    createElement: () => ({ getContext: () => ctx, setAttribute: vi.fn() }),
  });
  return { ctx, map: new SurveyMap(() => 0) };
}

afterEach(() => vi.unstubAllGlobals());

it('holds the bearing origin and direction in lunar coordinates when the rover moves and EVA zooms in', () => {
  const { ctx, map } = chart();
  const home = { x: 0, z: 0 };
  const mission = new Expedition(home, []);
  mission.story.bearings.push({ x: 10, z: 5, angle: Math.PI / 2 });
  mission.launch();
  map.draw(mission, home, home, -Math.PI / 2);
  expect(ctx.fillRect).toHaveBeenCalledWith(177, 167, 6, 6);
  expect(ctx.moveTo).toHaveBeenCalledWith(180, 170);
  expect(ctx.lineTo).toHaveBeenCalledWith(180 + Math.hypot(20, 10) + 320, expect.closeTo(170));
  mission.phase = 'eva';
  const boots = { x: 4, z: 1 };
  map.draw(mission, boots, home, Math.PI);
  expect(ctx.fillRect).toHaveBeenCalledWith(205, 189, 6, 6);
  expect(ctx.moveTo).toHaveBeenCalledWith(208, 192);
  expect(ctx.lineTo).toHaveBeenCalledWith(208 + Math.hypot(48, 32) + 320, expect.closeTo(192));
});

it('keeps glass unmarked and adds the shelter and refill marker only as discovered', () => {
  const { ctx, map } = chart();
  const home = { x: 0, z: 0 };
  const sites: Deposit[] = [
    { x: 10, z: 10, strokes: 0, location: 'ground', mineral: 'monazite' },
    { x: 30, z: 20, strokes: 0, location: 'ground', mineral: 'glass' },
  ];
  const mission = new Expedition(home, sites);
  mission.launch();
  const labels = () => {
    ctx.fillText.mockClear();
    map.draw(mission, home, home, 0);
    return ctx.fillText.mock.calls.map(([label]) => label);
  };
  expect(labels()).toEqual(['1', 'B', 'N ↑', '20 m']);
  mission.story.visited = true;
  expect(labels()).toContain('H');
  mission.story.cacheInstalled = true;
  expect(labels()).toContain('O₂');
});

it('fits the distant shelter at its true position on the enlarged rover chart and restores the close EVA scale', () => {
  const { ctx, map } = chart();
  const home = { x: 0, z: 0 };
  const hatch = { x: 0, z: -215 };
  const mission = new Expedition(home, [], {
    landmarks: { cable: hatch, hatch, destination: hatch },
  });
  mission.story.visited = true;
  mission.launch();
  map.expanded = true;
  map.draw(mission, home, home, 0);
  expect(ctx.fillText).toHaveBeenCalledWith('H', 160, 160 - 215 * 0.625 + 5);
  expect(ctx.fillText).toHaveBeenCalledWith('50 m', 10, 300);
  expect(ctx.fillRect).toHaveBeenCalledWith(10, 305, 31.25, 2);
  mission.phase = 'eva';
  map.draw(mission, home, home, 0);
  expect(ctx.fillText).toHaveBeenCalledWith('5 m', 10, 300);
  expect(ctx.putImageData).toHaveBeenCalledTimes(2);
});

it('clips the rich marker and its ring together and reuses the relief during a small move', () => {
  const { ctx, map } = chart();
  const home = { x: 0, z: 0 };
  const site: Deposit = {
    x: 100,
    z: -50,
    strokes: 0,
    location: 'ground',
    mineral: 'gold',
    rich: true,
  };
  const mission = new Expedition(home, [site]);
  mission.story.assayed = true;
  mission.launch();
  map.draw(mission, home, home, 0);
  expect(ctx.arc).toHaveBeenCalledWith(305, 87.5, 8, 0, 2 * Math.PI);
  expect(ctx.arc).toHaveBeenCalledWith(305, 87.5, 12, 0, 2 * Math.PI);
  map.draw(mission, { x: 30, z: -10 }, home, 0);
  expect(ctx.arc).toHaveBeenCalledWith(300, 80, 10, 0, 2 * Math.PI);
  expect(ctx.arc).toHaveBeenCalledWith(300, 80, 14, 0, 2 * Math.PI);
  expect(ctx.putImageData).toHaveBeenCalledTimes(1);
});
