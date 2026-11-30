// Service worker : sert uniquement à rendre l'appli installable et à afficher la coquille
// (HTML/CSS/JS) hors connexion. Il ne met JAMAIS en cache les données : les appels à Supabase
// (listes, réservations, temps réel) sont d'une autre origine et ne passent pas par ici.
// Stratégie "réseau d'abord" : on a toujours la dernière version quand on est en ligne.

const CACHE = 'papillote-shell-v3';
const SHELL = [
  './',
  'index.html',
  'config.js',
  'css/style.css',
  'js/app.js',
  'js/vendor/supabase/supabase.js',
  'js/vendor/supabase/591.supabase.js',
  'js/api.js',
  'js/auth.js',
  'js/realtime.js',
  'js/router.js',
  'js/store.js',
  'js/theme.js',
  'js/utils.js',
  'js/views/home.js',
  'js/views/owner.js',
  'js/views/shared.js',
  'js/views/ui.js',
  'assets/logo.svg',
  'assets/favicon.svg',
];

self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  const url = new URL(req.url);
  if (req.method !== 'GET' || url.origin !== self.location.origin) return; // Supabase, CDN, polices : réseau direct

  event.respondWith(
    fetch(req)
      .then((res) => {
        // jamais d'URL avec paramètres en cache (ex. ?code=... au retour de la connexion Google)
        if (res.ok && !url.search) {
          const copy = res.clone();
          caches.open(CACHE).then((c) => c.put(req, copy));
        }
        return res;
      })
      .catch(() => caches.match(req, { ignoreSearch: true }).then((hit) => hit || caches.match('index.html'))),
  );
});
