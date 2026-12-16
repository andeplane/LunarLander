import type { PerspectiveCamera, Scene } from 'three';
import type { InputManager } from '../core/InputManager';
import type { PlayerSettings } from '../core/PlayerSettings';
import type { RockManager } from '../environment/RockManager';
import type { LanderAudio } from '../lander/LanderAudio';
import type { SunShadows } from '../rendering/SunShadows';
import type { ChunkManager } from '../terrain/ChunkManager';

export interface RoverOptions {
  camera: PerspectiveCamera;
  canvas: HTMLCanvasElement;
  shadows: SunShadows;
  scene: Scene;
  input: InputManager;
  chunks: ChunkManager;
  rocks: RockManager;
  onPause: () => void;
  settings: PlayerSettings;
  requestRender: () => void;
  audio: LanderAudio;
}
