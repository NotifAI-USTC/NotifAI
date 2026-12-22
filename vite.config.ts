import { createHash } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { defineConfig, loadEnv } from 'vite'
import vue from '@vitejs/plugin-vue'
import vuetify from 'vite-plugin-vuetify'
import { isValidApiBaseUrl } from './src/utils/apiBaseUrl'

function digest(content: string | Uint8Array) {
  return createHash('sha256').update(content).digest('base64')
}

export default defineConfig(({ command, mode }) => {
  const env = loadEnv(mode, process.cwd(), 'VITE_')
  const mockRequested = process.env.VITE_USE_MOCK ?? env.VITE_USE_MOCK
  const apiBaseUrl = (process.env.VITE_API_BASE_URL ?? env.VITE_API_BASE_URL)?.trim()
  const fingerprintConfig = process.env.ANDROID_APP_LINK_SHA256?.trim()
  const fingerprints = fingerprintConfig
    ? [...new Set(fingerprintConfig.split(/[\s,]+/).map((value) => value.toUpperCase()))]
    : []
  const hasApiBaseUrl = isValidApiBaseUrl(apiBaseUrl, 'https://build.notifai.invalid')
  if (command === 'build') {
    if (fingerprints.some((value) => !/^(?:[0-9A-F]{2}:){31}[0-9A-F]{2}$/.test(value))) {
      throw new Error('ANDROID_APP_LINK_SHA256 必须为以冒号分隔的 SHA-256 证书指纹')
    }
    if (mockRequested === 'true') {
      throw new Error('VITE_USE_MOCK=true 仅允许用于开发服务器，生产构建已终止')
    }
    if (!apiBaseUrl) {
      throw new Error('生产构建必须配置 VITE_API_BASE_URL')
    }
    if (!hasApiBaseUrl) {
      throw new Error('VITE_API_BASE_URL 必须是不含凭据、查询参数或片段的 HTTP(S) 地址或根相对路径')
    }
  }

  const atomHref =
    mockRequested !== 'true' && hasApiBaseUrl
      ? `${apiBaseUrl.replace(/\/+$/, '')}/atom.xml`
      : undefined

  return {
    plugins: [
      vue(),
      vuetify({ autoImport: true }),
      {
        name: 'notifai:offline-shell',
        apply: 'build',
        enforce: 'post',
        generateBundle: {
          order: 'post',
          handler(_, bundle) {
            // Include lazy route chunks, but never unrelated public files or runtime requests.
            const files: Record<string, string> = {}
            for (const name of Object.keys(bundle).sort()) {
              if (name !== 'index.html' && !name.startsWith('assets/')) continue
              if (name.endsWith('.map')) continue
              const item = bundle[name]!
              files[name] = digest(item.type === 'chunk' ? item.code : item.source)
            }
            if (!files['index.html']) this.error('离线启动缺少 index.html')
            for (const file of [
              'layers.css',
              'manifest.webmanifest',
              'favicon.svg',
              'icons/icon.svg',
              'icons/install-192.png',
              'icons/install-512.png',
              'icons/police-record.png',
            ]) {
              files[file] = digest(readFileSync(`public/${file}`))
            }
            const release = { version: digest(JSON.stringify(files)), files }
            this.emitFile({
              type: 'asset',
              fileName: 'offline-assets.js',
              source: `self.notifaiRelease = ${JSON.stringify(release)};`,
            })
          },
        },
      },
      {
        name: 'notifai:android-app-links',
        apply: 'build',
        generateBundle() {
          if (!fingerprints.length) return
          this.emitFile({
            type: 'asset',
            fileName: '.well-known/assetlinks.json',
            source: JSON.stringify([
              {
                relation: ['delegate_permission/common.handle_all_urls'],
                target: {
                  namespace: 'android_app',
                  package_name: 'cc.enthusjast.notifai',
                  sha256_cert_fingerprints: fingerprints,
                },
              },
            ]),
          })
        },
      },
      {
        name: 'notifai:atom-discovery',
        transformIndexHtml() {
          if (!atomHref) return
          return [
            {
              tag: 'link',
              attrs: {
                rel: 'alternate',
                type: 'application/atom+xml',
                title: 'NotifAI-USTC 校园通知',
                href: atomHref,
              },
            },
          ]
        },
      },
    ],
    optimizeDeps: {
      include: [
        'vuetify/components/VOverlay',
        'vuetify/components/VDialog',
        'vuetify/components/VMenu',
        'vuetify/components/VSelect',
        'vuetify/components/VTooltip',
        'vuetify/components/VBtnGroup',
        'vuetify/components/VSheet',
        'vuetify/components/VSlideGroup',
        'vuetify/components/transitions',
      ],
    },
    resolve: {
      alias: {
        '@': '/src',
      },
    },
    build: {
      chunkSizeWarningLimit: 600,
    },
    server: {
      port: 5173,
      open: false,
      warmup: {
        clientFiles: ['./src/main.ts', './src/views/*.vue', './src/components/*.vue'],
      },
    },
  }
})
