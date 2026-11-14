import { defineConfig } from 'vitest/config'
import { fileURLToPath } from 'node:url'

export default defineConfig({
  test: {
    // Each file gets its own PGlite instance; forks keep them isolated.
    pool: 'forks',
    include: ['tests/**/*.test.ts'],
    testTimeout: 20_000,
    // `beforeEach` boots a fresh PGlite and runs the migrations. Several forks doing that at
    // once has intermittently blown the 10s default — on a different file each run — so the
    // hook budget is set well clear of it rather than left implicit.
    hookTimeout: 30_000,
  },
  resolve: {
    alias: { '@': fileURLToPath(new URL('./src', import.meta.url)) },
  },
})
