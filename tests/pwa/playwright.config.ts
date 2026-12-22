import { defineConfig } from '@playwright/test'

// Requires a production dist-e2e build with VITE_API_BASE_URL=/api.
export default defineConfig({
  testDir: '.',
  testMatch: 'offline.spec.ts',
  workers: 1,
  use: { browserName: 'chromium', serviceWorkers: 'allow', timezoneId: 'Asia/Shanghai' },
})
