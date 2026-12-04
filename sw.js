// Service worker : rend l'appli installable, affiche la coquille (HTML/CSS/JS) hors connexion,
// et affiche les notifications push (nouvelles idées dans une liste partagée). Il ne met JAMAIS en cache les données : les appels à Supabase
// (listes, réservations, temps réel) sont d'une autre origine et ne passent pas par ici.
// Stratégie "réseau d'abord" : on a toujours la dernière version quand on est en ligne.

const CACHE = 'papillote-shell-v6';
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
  'js/push.js',
  'js/install.js',
  'js/qr.js',
  'js/vendor/qrcode/qrcode.js',
  'assets/icon-192.png',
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

// ---- Notifications push -----------------------------------------------------------
// Le message arrive chiffré pour cet appareil ; le navigateur le déchiffre avant cet événement.
self.addEventListener('push', (event) => {
  let d = {};
  try {
    d = event.data ? event.data.json() : {};
  } catch {
    /* message illisible : notification générique */
  }
  const text = (v, max, fallback) => (typeof v === 'string' && v.trim() ? v.slice(0, max) : fallback);
  // seules des adresses internes à l'appli sont acceptées (#/s/... ou #/)
  const url = typeof d.url === 'string' && /^#\/[\w/-]*$/.test(d.url) ? d.url : '#/';
  event.waitUntil(
    self.registration.showNotification(text(d.title, 120, 'Papillote 🎁'), {
      body: text(d.body, 300, 'Du nouveau dans une liste partagée avec toi.'),
      icon: 'assets/icon-192.png',
      tag: text(d.tag, 64, 'papillote'),
      lang: 'fr',
      data: { url },
    }),
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const target = new URL(event.notification.data?.url ?? '#/', self.registration.scope).href;
  event.waitUntil(
    (async () => {
      const wins = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
      const win = wins.find((c) => c.url.startsWith(self.registration.scope));
      if (win) {
        try {
          await win.focus();
          await win.navigate(target);
          return;
        } catch {
          /* fenêtre non contrôlée : on en ouvre une nouvelle */
        }
      }
      await self.clients.openWindow(target);
    })(),
  );
});
