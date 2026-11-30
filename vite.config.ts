import { defineConfig } from 'vite'
import { resolve } from 'node:path'

/**
 * Determine the base path for GitHub Pages deployment
 * - If VITE_BASE_PATH is set, use it
 * - If GITHUB_REPOSITORY is set (GitHub Actions), extract repo name and use /repo-name/
 * - Otherwise, default to / for local development
 */
function getBasePath(): string {
  // Check for explicit base path environment variable
  if (process.env.VITE_BASE_PATH) {
    return process.env.VITE_BASE_PATH
  }
  
  // In GitHub Actions, extract repo name from GITHUB_REPOSITORY
  // Format: owner/repo-name
  if (process.env.GITHUB_REPOSITORY) {
    const repoName = process.env.GITHUB_REPOSITORY.split('/')[1]
    return `/${repoName}/`
  }
  
  // Default to root for local development
  return '/'
}

export default defineConfig({
  base: getBasePath(),
  // TypeScript is handled automatically by Vite
  // Asset handling is configured by default
  build: {
    rollupOptions: {
      input: {
        main: resolve(__dirname, 'index.html'),
        orbit: resolve(__dirname, 'orbit.html'),
        benchmark: resolve(__dirname, 'benchmark.html'),
        surfaceLab: resolve(__dirname, 'surface-lab.html'),
      },
    },
  },
  server: {
    port: 3000,
    // Opt-in: `VITE_OPEN=true npm run dev` opens a browser tab. Off by default so
    // automated/headless runs never take over the developer's browser.
    open: process.env.VITE_OPEN === 'true'
  }
})
