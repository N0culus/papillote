// Éléments d'interface partagés entre les vues.
import { h, toast } from '../utils.js';
import { currentUser, firstName, signInWithGoogle, signOut } from '../auth.js';
import { installHeaderButton } from '../install.js';

export function googleButton(label = 'Se connecter avec Google', cls = 'btn btn-ghost btn-small') {
  return h(
    'button',
    {
      class: cls,
      type: 'button',
      onclick: async (e) => {
        e.currentTarget.disabled = true;
        try {
          await signInWithGoogle();
        } catch {
          e.currentTarget.disabled = false;
          toast('Connexion impossible pour le moment.', 'error');
        }
      },
    },
    h('span', { class: 'g-logo', 'aria-hidden': 'true' }, 'G'),
    label,
  );
}

function accountArea() {
  const user = currentUser();
  if (!user) return h('div', { class: 'account' }, googleButton('Se connecter'));
  return h(
    'div',
    { class: 'account' },
    h('a', { class: 'account-name', href: '#/', title: 'Mes listes' }, `👤 ${firstName(user) || 'Mon compte'}`),
    h(
      'button',
      {
        class: 'btn btn-ghost btn-small',
        type: 'button',
        onclick: async () => {
          await signOut();
          toast('Tu es déconnecté·e');
        },
      },
      'Déconnexion',
    ),
  );
}

/** Crée en-tête + <main> + pied de page dans root, renvoie <main>. */
export function shell(root, { headerRight = null } = {}) {
  const header = h(
    'header',
    { class: 'site-header' },
    h(
      'a',
      { class: 'brand', href: '#/', 'aria-label': 'Papillote, accueil' },
      h('img', { src: 'assets/logo.svg', alt: '', width: 44, height: 29 }),
      h('span', null, 'Papillote'),
    ),
    h('div', { class: 'header-right' }, headerRight, installHeaderButton(), accountArea()),
  );
  const main = h('main', { id: 'main', class: 'container', tabindex: '-1' });
  const footer = h(
    'footer',
    { class: 'site-footer' },
    'Papillote — gratuit, sans pub. Fait avec ♥ pour garder les surprises. ',
    h('a', { href: 'confidentialite.html' }, 'Confidentialité'),
  );
  root.append(header, main, footer);
  return main;
}

export function skeletonCards(n = 3) {
  return h(
    'div',
    { class: 'grid', 'aria-hidden': 'true' },
    Array.from({ length: n }, () =>
      h('div', { class: 'card skeleton-card' }, h('div', { class: 'skeleton sk-img' }), h('div', { class: 'skeleton sk-line' }), h('div', { class: 'skeleton sk-line short' })),
    ),
  );
}

export function errorState({ title, message, retry }) {
  return h(
    'section',
    { class: 'empty', role: 'alert' },
    h('div', { class: 'empty-emoji', 'aria-hidden': 'true' }, '🍬'),
    h('h2', null, title),
    h('p', null, message),
    h(
      'div',
      { class: 'row center' },
      retry ? h('button', { class: 'btn btn-primary', type: 'button', onclick: retry }, 'Réessayer') : null,
      h('a', { class: 'btn btn-ghost', href: '#/' }, 'Retour à l’accueil'),
    ),
  );
}
