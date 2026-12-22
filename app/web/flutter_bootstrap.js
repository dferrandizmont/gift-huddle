{{flutter_js}}
{{flutter_build_config}}

// index.html pins <base href="/"> (CSP base-uri 'self'); these keep every
// Flutter resource at / as well, for deep URLs such as /w or /regalo/x.
_flutter.loader.load({
  config: {
    entrypointBaseUrl: '/',
    assetBase: '/',
    canvasKitBaseUrl: '/canvaskit/',
    // Flutter 3.47.7 selects pinned family/vN/file.woff2 paths from its
    // fallback table. Keep the revision in the URL for immutable caching.
    fontFallbackBaseUrl: '/fallback-fonts/',
  },
});

// Service worker propio (ADR 0014): guarda esta versión (núcleo y el motor que
// usa este navegador) para abrir la web
// aunque no se llegue a web.gifthuddle.app. Se registra después de cargar,
// para no competir con el arranque. Antes retira lo ajeno: el
// flutter_service_worker.js vacío de versiones antiguas y las cachés que no
// son `gh-*`. tool/sw_manifest.mjs --kill pone el interruptor a false: entonces
// da de baja también el nuestro y borra sus cachés (nunca IndexedDB).
const ghServiceWorker = true;
(function () {
  if (!('serviceWorker' in navigator) || !window.isSecureContext) return;
  const container = navigator.serviceWorker;
  async function tidy() {
    for (const registration of await container.getRegistrations()) {
      const worker =
        registration.active || registration.waiting || registration.installing;
      const ours =
        worker && new URL(worker.scriptURL).pathname === '/sw.js';
      if (!ours || !ghServiceWorker) await registration.unregister();
    }
    if (!('caches' in window)) return;
    for (const name of await caches.keys()) {
      if (!name.startsWith('gh-') || !ghServiceWorker) await caches.delete(name);
    }
  }
  function start() {
    setTimeout(function () {
      tidy()
        .catch(function () {})
        .then(function () {
          if (!ghServiceWorker) return;
          return container.register('/sw.js', {
            scope: '/',
            updateViaCache: 'none',
          });
        })
        .then(function () {
          if (!ghServiceWorker) return;
          // Cuando haya uno activo, le dice qué ficheros cargó esta página
          // (su motor), para que guarde solo esos. Otra vez a los 15 s, por
          // si el motor terminó de cargar después.
          sendUsed();
          setTimeout(sendUsed, 15000);
        })
        .catch(function () {});
    }, 3000);
  }
  function sendUsed() {
    container.ready
      .then(function (registration) {
        const worker = registration.active;
        if (!worker || !window.performance) return;
        const paths = [];
        for (const entry of performance.getEntriesByType('resource')) {
          const url = new URL(entry.name, location.href);
          if (url.origin !== location.origin || url.search) continue;
          if (paths.indexOf(url.pathname) < 0) paths.push(url.pathname);
        }
        worker.postMessage({ type: 'GH_USED', paths: paths.slice(0, 300) });
      })
      .catch(function () {});
  }
  if (document.readyState === 'complete') {
    start();
  } else {
    window.addEventListener('load', start, { once: true });
  }
})();
