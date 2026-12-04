// Installation de Papillote comme une appli (PWA) : bouton « Installer » quand le navigateur
// le permet (Android, Chrome/Edge sur ordinateur), sinon mode d'emploi (iPhone/iPad, autres).
import { h, toast } from './utils.js';

const K_LATER = 'papillote.install.later';
const LATER_MS = 30 * 24 * 3600 * 1000; // « Plus tard » : on ne remontre la carte qu'après 30 jours

let deferred = null; // événement beforeinstallprompt mis de côté
const listeners = new Set();
const changed = () => listeners.forEach((fn) => fn());

export const isIos = () =>
  /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
export const isStandalone = () =>
  matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
const isAndroid = () => /Android/i.test(navigator.userAgent);

window.addEventListener('beforeinstallprompt', (e) => {
  e.preventDefault(); // on affiche notre propre bouton à la place du bandeau du navigateur
  deferred = e;
  changed();
});
window.addEventListener('appinstalled', () => {
  deferred = null;
  toast('Papillote est installée : retrouve-la sur ton écran d’accueil 🎉', 'success');
  changed();
});

/** 'prompt' (bouton natif) | 'ios' | 'android' (via le menu) | null (installée ou impossible) */
export function installMode() {
  if (isStandalone()) return null;
  if (deferred) return 'prompt';
  if (isIos()) return 'ios';
  if (isAndroid()) return 'android';
  return null;
}

export function onInstallChange(fn) {
  listeners.add(fn);
  return () => listeners.delete(fn);
}

function laterActive() {
  try {
    return Date.now() - Number(localStorage.getItem(K_LATER) || 0) < LATER_MS;
  } catch {
    return false;
  }
}

function setLater() {
  try {
    localStorage.setItem(K_LATER, String(Date.now()));
  } catch {
    /* stockage indisponible */
  }
}

function steps(mode) {
  if (mode === 'ios') {
    return h(
      'ol',
      { class: 'install-steps' },
      h('li', null, 'Touche le bouton ', h('strong', null, 'Partager'), ' ', h('span', { class: 'ios-share', 'aria-hidden': 'true' }, '⬆'), ' (le carré avec une flèche : en bas dans Safari, en haut sur iPad).'),
      h('li', null, 'Fais défiler et choisis ', h('strong', null, '« Sur l’écran d’accueil »'), '.'),
      h('li', null, 'Touche ', h('strong', null, '« Ajouter »'), ', puis ouvre Papillote depuis son icône.'),
    );
  }
  return h(
    'ol',
    { class: 'install-steps' },
    h('li', null, 'Ouvre le menu du navigateur ', h('strong', null, '⋮'), ' (en haut ou en bas à droite).'),
    h('li', null, 'Choisis ', h('strong', null, '« Installer l’application »'), ' ou ', h('strong', null, '« Ajouter à l’écran d’accueil »'), '.'),
  );
}

/** Lance l'installation : fenêtre du navigateur si possible, sinon mode d'emploi. */
export async function install() {
  const mode = installMode();
  if (mode === 'prompt') {
    const e = deferred;
    deferred = null; // un événement ne sert qu'une fois
    e.prompt();
    await e.userChoice.catch(() => null);
    changed();
    return;
  }
  if (!mode || typeof HTMLDialogElement === 'undefined') return;
  const dlg = h(
    'dialog',
    { class: 'dialog', 'aria-labelledby': 'install-title' },
    h('h2', { id: 'install-title' }, '📲 Installer Papillote'),
    h('p', null, 'En quelques secondes, Papillote s’ouvre comme une vraie appli, depuis une icône sur ton écran d’accueil.'),
    steps(mode),
    mode === 'ios' ? h('p', { class: 'hint' }, 'Sur iPhone, c’est aussi nécessaire pour recevoir les notifications.') : null,
    h('div', { class: 'row end' }, h('button', { class: 'btn btn-primary', type: 'button', onclick: () => dlg.close() }, 'Compris')),
  );
  dlg.addEventListener('close', () => dlg.remove());
  document.body.appendChild(dlg);
  dlg.showModal();
}

/** Petit bouton pour l'en-tête (toujours accessible tant que l'appli n'est pas installée). */
export function installHeaderButton() {
  const slot = h('span', { class: 'install-slot' });
  const render = () => {
    slot.replaceChildren(
      installMode()
        ? h('button', { class: 'btn btn-ghost btn-small', type: 'button', onclick: install, title: 'Installer Papillote sur cet appareil' }, '📲 Installer')
        : '',
    );
  };
  render();
  onInstallChange(() => slot.isConnected && render());
  return slot;
}

/**
 * Carte de mise en avant (accueil, liste partagée). Masquée si l'appli est installée,
 * impossible à installer, ou si l'utilisateur a choisi « Plus tard » récemment.
 * hint : phrase supplémentaire (ex. conseil de connexion pour un invité).
 */
export function installCard({ hint = null } = {}) {
  const box = h('div', { class: 'install-slot-card' });
  const render = () => {
    const mode = installMode();
    if (!mode || laterActive()) return box.replaceChildren();
    box.replaceChildren(
      h(
        'section',
        { class: 'card panel install-card', 'aria-labelledby': 'install-card-title' },
        h('div', { class: 'install-icon', 'aria-hidden': 'true' }, h('img', { src: 'assets/icon-192.png', alt: '', width: 56, height: 56 })),
        h(
          'div',
          { class: 'install-body' },
          h('h2', { id: 'install-card-title' }, 'Papillote sur ton écran d’accueil'),
          h('p', null, 'Installe l’appli : une icône comme les autres, en plein écran, et tes listes à portée de pouce. Gratuit, sans store, rien à télécharger.'),
          hint ? h('p', { class: 'hint' }, hint) : null,
          h(
            'div',
            { class: 'row wrap' },
            h('button', { class: 'btn btn-primary', type: 'button', onclick: install }, mode === 'prompt' ? '📲 Installer l’appli' : '📲 Comment l’installer'),
            h('button', { class: 'link-btn', type: 'button', onclick: () => (setLater(), render()) }, 'Plus tard'),
          ),
        ),
      ),
    );
  };
  render();
  onInstallChange(() => box.isConnected && render());
  return box;
}
