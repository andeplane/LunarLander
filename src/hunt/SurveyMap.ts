import type { DigSite } from '../terrain/Excavations';
import type { TerrainHeightSampler } from '../terrain/heightSampler';
import type { Bearing, Expedition } from './Expedition';

const CHART_SIZE = 320;
const CENTRE = CHART_SIZE / 2;
const TILE_SNAP_METRES = 32;
const CONTOUR_METRES = 2;
const SIGNAL_COLOR = '#83dfd1';

interface Projection {
  sx: (x: number) => number;
  sz: (z: number) => number;
}

function markerPainter(ctx: CanvasRenderingContext2D, { sx, sz }: Projection) {
  return (point: DigSite, color: string, label: string, highlight = false) => {
    const dx = sx(point.x) - CENTRE,
      dz = sz(point.z) - CENTRE;
    const scale = Math.min(1, (CENTRE - 15) / Math.max(1, Math.abs(dx), Math.abs(dz)));
    const x = CENTRE + dx * scale,
      z = CENTRE + dz * scale;
    const radius = scale < 1 ? 8 : 10;
    ctx.fillStyle = '#102228';
    ctx.strokeStyle = color;
    ctx.lineWidth = 2.5;
    ctx.beginPath();
    ctx.arc(x, z, radius, 0, 2 * Math.PI);
    ctx.fill();
    ctx.stroke();
    ctx.font = 'bold 14px monospace';
    ctx.textAlign = 'center';
    ctx.fillStyle = color;
    ctx.fillText(label, x, z + 5);
    if (highlight) {
      ctx.strokeStyle = SIGNAL_COLOR;
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.arc(x, z, radius + 4, 0, 2 * Math.PI);
      ctx.stroke();
    }
  };
}

/** North (-Z) stays at the top. Relief, sites, and actors use the same metre grid. */
export class SurveyMap {
  readonly canvas = document.createElement('canvas');
  private readonly relief = document.createElement('canvas');
  expanded = false;
  private sampleStep = 0;
  private originX = Infinity;
  private originZ = Infinity;
  constructor(private readonly height: TerrainHeightSampler['heightAt']) {
    this.canvas.width = this.canvas.height = CHART_SIZE;
    this.canvas.setAttribute('aria-label', 'North-up lunar terrain and survey signals');
    this.relief.width = this.relief.height = 128;
  }

  private shade({ x, z }: DigSite, step: number) {
    this.sampleStep = step;
    this.originX = x;
    this.originZ = z;
    const ctx = this.relief.getContext('2d');
    if (!ctx) return;
    const n = this.relief.width;
    const layer = ctx.createImageData(n, n);
    const heights = new Float32Array((n + 1) ** 2);
    for (let j = 0; j <= n; j++)
      for (let i = 0; i <= n; i++)
        heights[j * (n + 1) + i] = this.height(x + i * step, z + j * step);
    for (let j = 0; j < n; j++) {
      for (let i = 0; i < n; i++) {
        const k = j * (n + 1) + i,
          h = heights[k];
        const east = heights[k + 1],
          south = heights[k + n + 1];
        const band = Math.floor(h / CONTOUR_METRES);
        const contour =
          band !== Math.floor(east / CONTOUR_METRES) || band !== Math.floor(south / CONTOUR_METRES);
        const value = Math.max(
          24,
          Math.min(137, 67 + ((east + south - 2 * h) * 130) / step - (contour ? 13 : 0))
        );
        layer.data.set([value * 0.78, value * 0.96, value, 255], (j * n + i) * 4);
      }
    }
    ctx.putImageData(layer, 0, 0);
  }

  draw(mission: Expedition, player: DigSite, rover: DigSite, bearing: number) {
    const ctx = this.canvas.getContext('2d');
    if (!ctx) return;
    // The enlarged rover chart spans 512 m, enough to triangulate across the valley.
    // EVA keeps the close-up scale so the last metres to a sample stay readable.
    const wide = this.expanded && mission.phase === 'drive';
    const pixelsPerMetre = mission.phase === 'eva' ? 8 : wide ? 0.625 : 2;
    const step = wide ? 6 : 2;
    const gridMetres = wide ? 50 : 40 / pixelsPerMetre;
    const grid: ChartGrid = { gridPixels: gridMetres * pixelsPerMetre, gridMetres };
    const projection: Projection = {
      sx: (x: number) => CENTRE + (x - player.x) * pixelsPerMetre,
      sz: (z: number) => CENTRE + (z - player.z) * pixelsPerMetre,
    };
    const tileWidth = this.relief.width * step;
    const halfTile = tileWidth / 2;
    const margin = halfTile - CENTRE / pixelsPerMetre - step;
    if (
      step !== this.sampleStep ||
      Math.abs(player.x - this.originX - halfTile) > margin ||
      Math.abs(player.z - this.originZ - halfTile) > margin
    ) {
      const snap = (v: number) => Math.round(v / TILE_SNAP_METRES) * TILE_SNAP_METRES - halfTile;
      this.shade({ x: snap(player.x), z: snap(player.z) }, step);
    }
    const { sx, sz } = projection;
    ctx.drawImage(
      this.relief,
      sx(this.originX - step / 2),
      sz(this.originZ - step / 2),
      tileWidth * pixelsPerMetre,
      tileWidth * pixelsPerMetre
    );
    drawGrid(ctx, player, projection, grid);
    drawBearings(ctx, mission.story.bearings, projection);
    drawSites(ctx, mission, rover, projection);
    drawCompass(ctx, bearing);
    drawScale(ctx, grid);
  }
}

interface ChartGrid {
  gridPixels: number;
  gridMetres: number;
}

function drawGrid(
  ctx: CanvasRenderingContext2D,
  player: DigSite,
  { sx, sz }: Projection,
  { gridPixels, gridMetres }: ChartGrid
) {
  ctx.strokeStyle = '#c7e6d62b';
  ctx.lineWidth = 1;
  ctx.beginPath();
  const lines = Math.ceil(CENTRE / gridPixels + 0.5);
  for (let i = -lines; i <= lines; i++) {
    const x = sx((Math.round(player.x / gridMetres) + i) * gridMetres);
    const z = sz((Math.round(player.z / gridMetres) + i) * gridMetres);
    ctx.moveTo(x, 0);
    ctx.lineTo(x, CHART_SIZE);
    ctx.moveTo(0, z);
    ctx.lineTo(CHART_SIZE, z);
  }
  ctx.stroke();
}

function drawBearings(
  ctx: CanvasRenderingContext2D,
  bearings: readonly Bearing[],
  { sx, sz }: Projection
) {
  // The saved directions are half-lines in world space. Let the canvas clip them
  // so panning, crossing a fix, and switching EVA scale all preserve the sighting.
  ctx.save();
  ctx.strokeStyle = SIGNAL_COLOR;
  ctx.lineWidth = 2;
  ctx.setLineDash([8, 5]);
  for (const reading of bearings) {
    const x = sx(reading.x);
    const z = sz(reading.z);
    const length = Math.hypot(x - CENTRE, z - CENTRE) + CHART_SIZE;
    ctx.beginPath();
    ctx.moveTo(x, z);
    ctx.lineTo(x + length * Math.sin(reading.angle), z - length * Math.cos(reading.angle));
    ctx.stroke();
    ctx.fillStyle = SIGNAL_COLOR;
    ctx.fillRect(x - 3, z - 3, 6, 6);
  }
  ctx.restore();
}

function drawSites(
  ctx: CanvasRenderingContext2D,
  mission: Expedition,
  rover: DigSite,
  projection: Projection
) {
  const mark = markerPainter(ctx, projection);
  mission.sites.forEach((site, i) => {
    if (site.location === 'ground' && site.mineral !== 'glass') {
      mark(site, '#ffd294', String(i + 1), mission.story.assayed && site === mission.assaySite);
    }
  });
  if (mission.story.visited) {
    mark(mission.landmarks.hatch, SIGNAL_COLOR, mission.story.cacheInstalled ? 'O₂' : 'H');
  }
  mark(mission.base, '#9bead6', 'B');
  if (mission.phase === 'eva') mark(rover, '#fff', 'R');
}

function drawCompass(ctx: CanvasRenderingContext2D, bearing: number) {
  ctx.save();
  ctx.translate(CENTRE, CENTRE);
  ctx.rotate(bearing);
  ctx.fillStyle = '#fff';
  ctx.strokeStyle = '#172429';
  ctx.lineWidth = 2;
  ctx.beginPath();
  ctx.moveTo(0, -11);
  ctx.lineTo(7, 8);
  ctx.lineTo(0, 5);
  ctx.lineTo(-7, 8);
  ctx.closePath();
  ctx.fill();
  ctx.stroke();
  ctx.restore();
}

function drawScale(ctx: CanvasRenderingContext2D, { gridPixels, gridMetres }: ChartGrid) {
  ctx.fillStyle = '#fff';
  ctx.textAlign = 'left';
  ctx.font = 'bold 16px monospace';
  ctx.fillText('N ↑', 10, 22);
  ctx.fillRect(10, 305, gridPixels, 2);
  ctx.font = '13px monospace';
  ctx.fillText(`${gridMetres} m`, 10, 300);
}
