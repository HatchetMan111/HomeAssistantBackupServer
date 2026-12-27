import { createHash } from 'node:crypto'
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join, relative, resolve, sep } from 'node:path'
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

/**
 * Erzeugt nach dem Build dist/sw.js mit einer versionierten Precache-Liste
 * aller Shell-/Asset-Dateien (inkl. gehashter Vite-Chunks und PWA-Icons).
 */
function serviceWorkerPlugin() {
  let outDir = 'dist'
  return {
    name: 'habackup-service-worker',
    apply: 'build',
    configResolved(config) {
      outDir = resolve(config.root, config.build.outDir)
    },
    closeBundle() {
      const files = []
      const walk = (dir) => {
        for (const entry of readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
          const full = join(dir, entry.name)
          if (entry.isDirectory()) walk(full)
          else if (entry.isFile() && relative(outDir, full).split(sep).join('/') !== 'sw.js') files.push(full)
        }
      }
      walk(outDir)
      const urls = files.map((file) => '/' + relative(outDir, file).split(sep).join('/'))
      const hash = createHash('sha256')
      for (const file of files) {
        hash.update(relative(outDir, file).split(sep).join('/'))
        hash.update(readFileSync(file))
      }
      const version = hash.digest('hex').slice(0, 12)
      const template = readFileSync(resolve(__dirname, 'sw.template.js'), 'utf8')
      const sw = template.replace('__SW_VERSION__', version).replace('__SW_PRECACHE__', JSON.stringify(urls))
      writeFileSync(join(outDir, 'sw.js'), sw)
    },
  }
}

export default defineConfig({
  plugins: [react(), serviceWorkerPlugin()],
  server: {
    port: 5173,
    proxy: {
      '/api': 'http://127.0.0.1:8080',
      '/health': 'http://127.0.0.1:8080',
    },
  },
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    sourcemap: false,
  },
})
