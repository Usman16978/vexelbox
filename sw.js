const CACHE = 'vexelbox-v193';
const ASSETS = ['./index.html', './sticker-lab.html', './airdrop.html', './spy-vault.html', './shadowdrive.html', './shadow-core.html', './secret-chat.html', './device-access.html', './image-editor.html', './magic-image-editor.html', './qr-code-generator.html', './remove-metadata.html', './pdf-studio.html', './image-to-pdf.html', './merge-split-pdf.html', './pdf-editor.html', './compress-pdf.html', './pdf-word-converter.html', './invoice-generator.html', './video-tools.html', './ringtone-maker.html', './living-photo.html', './screen-recorder.html', './media-permission.js', './manifest.webmanifest', './favicon.svg', './logo.svg', './style.css', './nav.js', './footer.js', './enhance.js', './persist.js', './handoff.js', './state.js', './og-image.png', './apple-touch-icon.png'];

self.addEventListener('install', (e) => {
  self.skipWaiting();
  e.waitUntil(
    caches.open(CACHE).then((c) => c.addAll(ASSETS)).catch(() => {})
  );
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys().then((keys) =>
      Promise.all(keys.filter((k) => k !== CACHE && k !== 'web-demix2-models').map((k) => caches.delete(k)))
    )
  );
  self.clients.claim();
});

/* network-first: always fresh when online, cache when offline */
self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET') return;

  let url;
  try { url = new URL(req.url); } catch (_) { return; }
  if (url.origin !== location.origin) return;
  /* never intercept installer downloads, redirects or the AI worker/model assets */
  if (url.pathname.indexOf('/downloads/') === 0) return;
  if (url.pathname.indexOf('/ai/') === 0) return;
  if (url.pathname.indexOf('/models/') === 0) return;

  e.respondWith(
    fetch(req, { cache: 'no-store' })
      .then((res) => {
        if (res && res.status === 200 && res.type === 'basic') {
          const copy = res.clone();
          caches.open(CACHE).then((c) => c.put(req, copy)).catch(() => {});
        }
        return res;
      })
      .catch(() =>
        caches.match(req).then((hit) => hit || caches.match('./index.html'))
      )
  );
});
