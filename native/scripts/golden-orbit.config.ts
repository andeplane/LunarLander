// Runs native/scripts/golden-orbit.ts through Vite (see that file).
import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: { environment: 'node', include: ['native/scripts/golden-orbit.ts'], testTimeout: 120_000 },
});
