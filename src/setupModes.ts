import type { FlightController } from './camera/FlightController';
import type { Engine } from './core/Engine';
import type { InputManager } from './core/InputManager';
import { PlayerSettings } from './core/PlayerSettings';
import { LanderAudio } from './lander/LanderAudio';
import { ModeManager } from './modes/ModeManager';
import type { TerrainColliderManager } from './physics/TerrainColliderManager';
import { ROCK_LIBRARY_SIZE, type World } from './setupWorld';
import type { TouchControls } from './ui/TouchControls';

// Keep the global stylesheet between the menu and mode styles in the cascade.
import { GameMenu } from './ui/GameMenu';
import './style.css';
import { MenuMode } from './modes/MenuMode';
import { ExploreMode } from './modes/ExploreMode';
import { RoverMode } from './modes/RoverMode';
import { LanderMode } from './modes/LanderMode';

interface ModeSetup {
  engine: Engine;
  inputManager: InputManager;
  flightController: FlightController;
  canvas: HTMLCanvasElement;
  touchControls: TouchControls | null;
  world: World;
  setShaderPanelVisible: (visible: boolean) => void;
}

export function createModes({
  engine,
  inputManager,
  flightController,
  canvas,
  touchControls,
  world,
  setShaderPanelVisible,
}: ModeSetup) {
  const { terrainGenerator, rockManager, chunkManager, rockGeneration } = world;
  // Debug tools require ?debug=true
  const debugEnabled = new URLSearchParams(window.location.search).get('debug') === 'true';

  // --- Game modes (ADR-0001): Menu, Explore, Lander and Rover share one world ---
  let drivingColliders: TerrainColliderManager | undefined;
  const modeManager = new ModeManager(inputManager, (mode) => {
    const isExplore = mode === exploreMode;
    // A new mode is a camera cut: no easing from the previous view's exposure
    engine.resetViewAdaptation();
    if (drivingColliders) drivingColliders.surfaceDriving = mode instanceof RoverMode;
    // Debug UI and the O/I/C debug keys all require ?debug=true
    engine.setStatsVisible(debugEnabled && isExplore);
    engine.setDebugKeysEnabled(debugEnabled && mode !== landerMode && !(mode instanceof RoverMode));
    setShaderPanelVisible(debugEnabled && isExplore);
  });
  engine.setModeManager(modeManager);

  const settings = new PlayerSettings();
  const audio = new LanderAudio();
  function applyVideoSettings(): void {
    terrainGenerator.getMaterial().setParams({
      groundTextureLayers: settings.groundTexture,
      rockBump: settings.rockBump,
    });
    rockManager.getMaterial().setParam('rockBump', settings.rockBump);
    engine.getSunShadows().setRoverShadowQuality(settings.shadowQuality);
    engine.setRenderScale(settings.renderScale);
    engine.setViewAdaptationEnabled(settings.eyeAdaptation);
    engine.requestRender();
  }
  applyVideoSettings();
  const gameMenu = new GameMenu(settings, {
    canPause: () =>
      modeManager.getActiveMode() !== null && modeManager.getActiveMode() !== menuMode,
    setPaused: (paused) => {
      modeManager.setPaused(paused);
      inputManager.resetAll();
      audio.setPaused(paused);
    },
    resume: () => {
      if (modeManager.getActiveMode() === exploreMode) exploreMode.resumeMouseLook();
      const mode = modeManager.getActiveMode();
      if (mode instanceof RoverMode) mode.refreshCameraHint();
    },
    mainMenu: () => modeManager.switchTo(menuMode),
    applyVideo: applyVideoSettings,
    isMuted: () => audio.isMuted(),
    mute: (muted) => audio.setMuted(muted),
  });

  const exploreMode = new ExploreMode({
    camera: engine.getCamera(),
    flightController,
    inputManager,
    touchControls,
    canvas,
    requestRender: () => engine.requestRender(),
    onPause: () => gameMenu.pause(),
  });

  const landerMode = new LanderMode({
    camera: engine.getCamera(),
    scene: engine.getScene(),
    inputManager,
    chunkManager,
    rockConfig: rockGeneration,
    rockLibrarySize: ROCK_LIBRARY_SIZE,
    requestRender: () => engine.requestRender(),
    onExitToMenu: () => modeManager.switchTo(menuMode),
    onPause: () => gameMenu.pause(),
    audio,
  });

  const roverOptions = {
    audio,
    camera: engine.getCamera(),
    canvas,
    scene: engine.getScene(),
    input: inputManager,
    chunks: chunkManager,
    rocks: rockManager,
    shadows: engine.getSunShadows(),
    onPause: () => gameMenu.pause(),
    settings,
    requestRender: () => engine.requestRender(),
  };
  const roverMode = new RoverMode(roverOptions);
  const huntMode = new RoverMode(roverOptions, rockGeneration);

  const menuMode = new MenuMode(engine.getCamera(), {
    onSettings: () => gameMenu.showSettings(),
    onSelectExplore: () => modeManager.switchTo(exploreMode),
    onSelectHunt: () => {
      audio.unlock();
      modeManager.switchTo(huntMode);
    },
    onSelectRover: () => modeManager.switchTo(roverMode),
    onSelectLander: () => modeManager.switchTo(landerMode),
    getSurfaceLabHref: debugEnabled
      ? () => {
          const { x, y, z } = engine.getCamera().position;
          const patch = new URLSearchParams({ x: String(x), z: String(z) });
          const ground = chunkManager.getHeightAt(x, z);
          if (ground !== null) patch.set('d', String(y - ground));
          return `./surface-lab.html#${patch}`;
        }
      : undefined,
    requestRender: () => engine.requestRender(),
  });

  function setDrivingColliders(terrainColliderManager: TerrainColliderManager) {
    drivingColliders = terrainColliderManager;
    drivingColliders.surfaceDriving = modeManager.getActiveMode() instanceof RoverMode;
  }
  return {
    modeManager,
    menuMode,
    exploreMode,
    roverMode,
    huntMode,
    landerMode,
    setDrivingColliders,
  };
}
