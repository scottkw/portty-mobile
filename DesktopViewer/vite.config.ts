import { defineConfig } from 'vitest/config'
import { viteSingleFile } from 'vite-plugin-singlefile'

// One self-contained HTML file: Xcode flattens resources into the .app root,
// so a relative assets/ tree would break (RESEARCH Pitfall 1).
export default defineConfig({
  plugins: [viteSingleFile()],
  build: {
    outDir: 'build/viewer',
    emptyOutDir: true,
    // The polyfill calls fetch(); the page must hold no network call at all (bundle check).
    modulePreload: { polyfill: false },
  },
  test: {
    environment: 'jsdom',
    setupFiles: ['src/__tests__/setup.ts'],
    // Lists every file and test, so logs name the suite that ran (the plan's verify greps bridge.test).
    reporters: ['verbose'],
  },
})
