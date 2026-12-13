// The backend and the Vite server are separately supervised by Playwright.
import { createServer, preview } from 'vite'

const production = process.env.PLAYWRIGHT_PREVIEW === 'true'
const options = {
  host: '127.0.0.1',
  port: 4173,
  strictPort: true,
  proxy: { '/api': 'http://127.0.0.1:8417' },
}
const config = { envFile: false, server: options, preview: options, build: { outDir: 'dist-e2e' } }
if (production) await preview(config)
else await (await createServer(config)).listen()
