{{flutter_js}}
{{flutter_build_config}}

// index.html pins <base href="/"> (CSP base-uri 'self'); these keep every
// Flutter resource at / as well, for deep URLs such as /w or /regalo/x.
const ghFlutterConfig = {
  entrypointBaseUrl: '/',
  assetBase: '/',
  canvasKitBaseUrl: '/canvaskit/',
  // Flutter 3.47.7 selects pinned family/vN/file.woff2 paths from its
  // fallback table. Keep the revision in the URL for immutable caching.
  fontFallbackBaseUrl: '/fallback-fonts/',
};

// Service worker propio (ADR 0014): guarda esta versión (núcleo y el motor que
// usa este navegador) para abrir la web
// aunque no se llegue a web.gifthuddle.app. Se registra después de cargar,
// para no competir con el arranque. Antes retira lo ajeno: el
// flutter_service_worker.js vacío de versiones antiguas y las cachés que no
// son `gh-*`. tool/sw_manifest.mjs --kill pone el interruptor a false: entonces
// da de baja también el nuestro y borra sus cachés (nunca IndexedDB).
const ghServiceWorker = true;
let ghSend = function () {};
(function () {
  if (!('serviceWorker' in navigator) || !window.isSecureContext) return;
  const container = navigator.serviceWorker;

  // Every same-origin resource this page loaded, late arrivals included (a slow
  // engine file, a deferred module): the service worker caches what this
  // browser really uses.
  const loaded = new Set();
  let reported = 0;
  function note(name) {
    let url;
    try {
      url = new URL(name, document.baseURI);
    } catch (_) {
      return;
    }
    if (url.origin !== location.origin || url.search) return;
    loaded.add(url.pathname);
  }
  function scan() {
    if (!window.performance || !performance.getEntriesByType) return;
    for (const entry of performance.getEntriesByType('resource')) note(entry.name);
  }
  if (window.performance && performance.setResourceTimingBufferSize) {
    performance.setResourceTimingBufferSize(1000);
  }
  let pending = null;
  function flush() {
    if (pending) return;
    pending = setTimeout(function () {
      pending = null;
      scan();
      if (loaded.size === reported) return;
      send('GH_USED');
    }, 2000);
  }
  if (window.PerformanceObserver) {
    try {
      new PerformanceObserver(function (list) {
        for (const entry of list.getEntries()) note(entry.name);
        flush();
      }).observe({ type: 'resource', buffered: true });
    } catch (_) {}
  }

  // The app program this browser loaded, named by the loader's own build
  // config: no list of engine files here, it follows Flutter.
  function programPaths() {
    const builds =
      (window._flutter && _flutter.buildConfig && _flutter.buildConfig.builds) || [];
    const out = [];
    for (const build of builds) {
      for (const key of ['mainWasmPath', 'jsSupportRuntimePath', 'mainJsPath']) {
        const name = build && build[key];
        if (typeof name !== 'string') continue;
        let url;
        try {
          url = new URL(name, document.baseURI);
        } catch (_) {
          continue;
        }
        if (loaded.has(url.pathname) && out.indexOf(url.pathname) < 0) {
          out.push(url.pathname);
        }
      }
    }
    return out;
  }

  function send(type) {
    container.ready
      .then(function (registration) {
        const worker = registration.active;
        if (!worker) return;
        scan();
        reported = loaded.size;
        const paths = Array.from(loaded).slice(0, 300);
        if (type === 'GH_BOOT') {
          worker.postMessage({ type: 'GH_BOOT', program: programPaths(), paths: paths });
        } else {
          worker.postMessage({ type: 'GH_USED', paths: paths });
        }
      })
      .catch(function () {});
  }
  ghSend = send;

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
          // Warms the cache with what is already loaded; the version is only
          // promised offline after the boot report of the first frame.
          send('GH_USED');
        })
        .catch(function () {});
    }, 3000);
  }
  if (document.readyState === 'complete') {
    start();
  } else {
    window.addEventListener('load', start, { once: true });
  }
})();

// Flutter drew its first frame: by then the page has loaded everything it
// needs to start, the program included. Two frames to be past the first one.
function ghFirstFrame() {
  requestAnimationFrame(function () {
    requestAnimationFrame(function () {
      ghSend('GH_BOOT');
    });
  });
}

// El fondo mientras carga el motor. index.html pone el de siempre según el
// sistema; con el diseño Víspera en este navegador va el suyo (que además
// puede ser claro u oscuro por elección), para que no parpadee al arrancar.
(function () {
  try {
    const read = function (key) {
      return JSON.parse(localStorage.getItem('flutter.appearance.' + key));
    };
    // «vispera» en el color es lo que guardaban las versiones hasta la 1.1.1.
    if (read('design') !== 'vispera' && read('accent') !== 'vispera') return;
    const mode = read('themeMode');
    const dark =
      mode === 'dark' ||
      (mode !== 'light' && matchMedia('(prefers-color-scheme: dark)').matches);
    // El fondo oscuro va teñido del color elegido; sin él, el de «Bosque».
    const stored = read('accent') === 'vispera' ? null : read('launchDark');
    const tinted = /^#[0-9A-F]{6}$/i.test(stored) ? stored : '#101D19';
    const background = dark ? tinted : '#FFFFFF';
    document.documentElement.style.background = background;
    document.body.style.background = background;
  } catch (_) {}
})();

_flutter.loader.load({
  config: ghFlutterConfig,
  onEntrypointLoaded: function (engineInitializer) {
    return engineInitializer
      .initializeEngine(ghFlutterConfig)
      .then(function (appRunner) {
        return appRunner.runApp();
      })
      .then(ghFirstFrame);
  },
});
