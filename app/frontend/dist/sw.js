/* HA Backup Server – Service Worker (wird beim Build aus sw.template.js erzeugt).
 * Cacht ausschließlich die App-Shell und statische Assets. /api/* und /health
 * werden nie abgefangen oder gecacht – das Dashboard zeigt offline den letzten
 * Stand aus der Session (sessionStorage) bzw. einen klaren Offline-Hinweis. */
const SW_VERSION = '6a01dc3513fd'
const PRECACHE = ["/assets/index-C_ASqFVA.css","/assets/index-D_uApu5w.js","/favicon.svg","/icons/apple-touch-icon-180.png","/icons/favicon-32.png","/icons/icon-192.png","/icons/icon-512.png","/icons/icon-maskable-512.png","/index.html","/manifest.webmanifest"]
const CACHE_NAME = `habackup-shell-${SW_VERSION}`
const PREFIX = 'habackup-shell-'

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches
      .open(CACHE_NAME)
      .then((cache) =>
        Promise.all(
          PRECACHE.map((url) =>
            fetch(new Request(url, { cache: 'reload' })).then((res) => {
              if (!res.ok) throw new Error(`Precache fehlgeschlagen: ${url} (${res.status})`)
              return cache.put(url, res)
            }),
          ),
        ),
      )
      .then(() => self.skipWaiting()),
  )
})

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys
            .filter((key) => key.startsWith(PREFIX) && key !== CACHE_NAME)
            .map((key) => caches.delete(key)),
        ),
      )
      .then(() => self.clients.claim()),
  )
})

const OFFLINE_HTML = `<!doctype html>
<html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>HA Backup Server – offline</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#f2f5f7;color:#14232d;font:16px/1.5 system-ui,sans-serif;padding:24px;text-align:center}main{max-width:420px;background:#fff;border:1px solid #dbe4ea;border-radius:18px;padding:26px}h1{font-size:1.25rem;margin:0 0 8px}p{margin:0;color:#5d6c79}</style>
</head><body><main><h1>HA Backup Server ist offline</h1><p>Die App-Shell konnte nicht geladen werden. Bitte Verbindung prüfen und erneut öffnen.</p></main></body></html>`

self.addEventListener('fetch', (event) => {
  const req = event.request
  if (req.method !== 'GET') return
  const url = new URL(req.url)
  if (url.origin !== self.location.origin) return
  // API und Health niemals abfangen oder cachen.
  if (url.pathname === '/api' || url.pathname.startsWith('/api/') || url.pathname === '/health') return

  if (req.mode === 'navigate') {
    event.respondWith(
      fetch(req)
        .then((res) => {
          if (res && res.ok) {
            const copy = res.clone()
            caches.open(CACHE_NAME).then((cache) => cache.put('/index.html', copy))
          }
          return res
        })
        .catch(() =>
          caches
            .match('/index.html')
            .then((cached) => cached || new Response(OFFLINE_HTML, { status: 503, headers: { 'Content-Type': 'text/html; charset=utf-8' } })),
        ),
    )
    return
  }

  const isStatic =
    url.pathname.startsWith('/assets/') ||
    url.pathname.startsWith('/icons/') ||
    ['/favicon.svg', '/favicon-32.png', '/manifest.webmanifest'].includes(url.pathname)
  if (!isStatic) return

  event.respondWith(
    caches.match(req).then(
      (cached) =>
        cached ||
        fetch(req).then((res) => {
          if (res && res.ok && res.type === 'basic') {
            const copy = res.clone()
            caches.open(CACHE_NAME).then((cache) => cache.put(req, copy))
          }
          return res
        }),
    ),
  )
})
