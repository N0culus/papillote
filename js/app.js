// Point d'entrée : vérifie la configuration puis démarre le routeur.
import { getClient, ConfigError } from './api.js';
import { initAuth, currentUser } from './auth.js';
import { syncPush } from './push.js';
import { startRouter, navigate } from './router.js';
import { homeView, notFoundView } from './views/home.js';
import { ownerView } from './views/owner.js';
import { sharedView } from './views/shared.js';
import { h, toast } from './utils.js';
import { shell } from './views/ui.js';

const root = document.getElementById('app');

// Lien d'évitement : un <a href="#main"> casserait le routage par hash.
document.getElementById('skip')?.addEventListener('click', () => document.getElementById('main')?.focus());

const routes = [
  { re: /^#\/o\/([A-Za-z0-9_-]{32,128})$/, view: ownerView },
  { re: /^#\/s\/([A-Za-z0-9_-]{32,128})$/, view: sharedView },
  { re: /^#?\/?$/, view: homeView },
];

function setupScreen(message) {
  shell(root).append(
    h(
      'section',
      { class: 'empty', role: 'alert' },
      h('div', { class: 'empty-emoji', 'aria-hidden': 'true' }, '🛠️'),
      h('h1', null, 'Papillote n’est pas encore configuré'),
      h('p', null, message),
      h('p', null, 'Copie config.example.js en config.js, colle l’URL du projet Supabase et la clé « anon », puis recharge la page. Le README explique tout pas à pas.'),
    ),
  );
}

// Rend l'appli installable et utilisable hors connexion (coquille uniquement, jamais les données).
if ('serviceWorker' in navigator) {
  window.addEventListener('load', () => navigator.serviceWorker.register('sw.js').catch(() => {}));
}

async function main() {
  try {
    await getClient();
  } catch (e) {
    if (e instanceof ConfigError) setupScreen(`Problème de configuration : ${e.message}.`);
    else setupScreen('Impossible de charger les bibliothèques nécessaires (supabase-js). Vérifie ta connexion internet.');
    return;
  }
  // Connexion/déconnexion : on réaffiche la page courante avec le nouvel utilisateur.
  let authError = null;
  try {
    authError = await initAuth(() => {
      if (currentUser()) syncPush().catch(() => {});
      navigate(location.hash || '#/');
    });
  } catch {
    authError = 'Impossible de vérifier ta connexion. Tu peux continuer sans compte.';
  }
  startRouter(root, routes, notFoundView);
  if (authError) toast(authError, 'error');
  // notifications déjà autorisées sur cet appareil : on garde l'abonnement à jour
  if (currentUser()) syncPush().catch(() => {});
}

main();
