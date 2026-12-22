import { defineConfig, devices } from '@playwright/test'
import { resolve } from 'node:path'

const preview = process.env.PLAYWRIGHT_PREVIEW === 'true'
const backend = process.env.PLAYWRIGHT_BACKEND === 'true'
const migration = preview || process.env.PLAYWRIGHT_MIGRATION === 'true'
const matrix = process.env.PLAYWRIGHT_MATRIX === 'true'
const baseURL = 'http://127.0.0.1:4173'
const shanghai = 'Asia/Shanghai'
const pacific = 'America/Los_Angeles'
const smoke = '**/preview.spec.ts'
const webServer = {
  command: backend
    ? 'node scripts/serve-web.mjs'
    : preview
      ? 'pnpm run preview --host 127.0.0.1 --port 4173 --strictPort --outDir dist-e2e'
      : 'pnpm run dev --host 127.0.0.1 --port 4173 --strictPort --force',
  env: {
    VITE_USE_MOCK: migration || backend ? 'false' : 'true',
    VITE_API_BASE_URL: '/api',
    // The mock catalog has fewer than the production threshold of 60 notices.
    ...(migration || backend ? {} : { VITE_VIRTUAL_FEED_MIN_ITEMS: '31' }),
  },
  url: baseURL,
  reuseExistingServer: !process.env.CI && !migration && !backend,
}

export default defineConfig({
  testDir: './tests/e2e',
  fullyParallel: false,
  workers: 1,
  forbidOnly: Boolean(process.env.CI),
  retries: process.env.CI && !backend ? 2 : 0,
  reporter: process.env.CI ? 'github' : 'list',
  use: { baseURL, trace: 'on-first-retry', serviceWorkers: preview ? 'allow' : 'block' },
  projects: backend
    ? [
        {
          name: 'fastapi',
          testMatch: '**/backend.spec.ts',
          use: { ...devices['Desktop Chrome'], timezoneId: shanghai },
        },
      ]
    : migration
      ? [
          {
            name: 'md3',
            testMatch: '**/md3.spec.ts',
            use: { ...devices['Desktop Chrome'], timezoneId: shanghai },
          },
          {
            name: 'preview-chromium',
            testMatch: smoke,
            use: { ...devices['Desktop Chrome'], timezoneId: pacific },
          },
          ...(matrix
            ? [
                {
                  name: 'firefox',
                  testMatch: smoke,
                  use: { ...devices['Desktop Firefox'], timezoneId: shanghai },
                },
                {
                  name: 'webkit',
                  testMatch: smoke,
                  use: { ...devices['Desktop Safari'], timezoneId: pacific },
                },
                {
                  name: 'mobile-webkit',
                  testMatch: smoke,
                  use: { ...devices['iPhone 13'], timezoneId: shanghai },
                },
                {
                  name: 'preview-android',
                  testMatch: smoke,
                  use: { ...devices['Pixel 7'], timezoneId: pacific },
                },
              ]
            : []),
        ]
      : [
          {
            name: 'chromium',
            testIgnore: ['**/md3.spec.ts', smoke, '**/backend.spec.ts'],
            use: { ...devices['Desktop Chrome'] },
          },
          {
            name: 'mobile-chromium',
            testIgnore: ['**/md3.spec.ts', smoke, '**/backend.spec.ts'],
            use: { ...devices['Pixel 7'] },
          },
        ],
  webServer: backend
    ? [
        {
          cwd: resolve(process.env.NOTIFAI_BACKEND || '../backend'),
          command: 'uv run --offline --no-sync python scripts/export_examples.py --serve',
          url: 'http://127.0.0.1:8417/api/health',
          reuseExistingServer: false,
          gracefulShutdown: { signal: 'SIGTERM', timeout: 5000 },
        },
        webServer,
      ]
    : webServer,
})
