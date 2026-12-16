import type * as THREE from 'three';
import type { InputManager } from '../core/InputManager';
import type { LanderAudio } from '../lander/LanderAudio';
import type { ChunkManager } from '../terrain/ChunkManager';
import type { RockGenerationConfig } from '../types';

/** Shared world references and callbacks supplied when installing the lander mode. */
export interface LanderOptions {
  camera: THREE.PerspectiveCamera;
  scene: THREE.Scene;
  inputManager: InputManager;
  chunkManager: ChunkManager;
  rockConfig: RockGenerationConfig;
  rockLibrarySize: number;
  requestRender: () => void;
  onExitToMenu: () => void;
  onPause: () => void;
  audio: LanderAudio;
}
