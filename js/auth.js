// Comptes : connexion Google via Supabase Auth (flux PKCE).
// Le routage utilise le hash (#/...), donc le retour de Google arrive en "?code=..."
// sur la page sans hash : on mémorise la page de départ et on la restaure ensuite.

import { getClient, deleteMyAccount } from './api.js';
import { forgetDevice } from './push.js';

const RETURN_KEY = 'papillote.returnTo';
let current = null;

export const currentUser = () => current;

export function displayName(user = current) {
  const m = user?.user_metadata ?? {};
  return (m.full_name || m.name || user?.email || '').trim();
}

export function firstName(user = current) {
  return displayName(user).split(/\s+/)[0] ?? '';
}

/**
 * À appeler au démarrage. Termine une connexion en cours si on revient de Google,
 * nettoie l'URL, puis appelle onChange() quand l'utilisateur change (connexion/déconnexion).
 * Renvoie un message d'erreur si la connexion a échoué, sinon null.
 */
export async function initAuth(onChange) {
  const sb = await getClient();
  const params = new URLSearchParams(location.search);
  const error = params.get('error_description') || params.get('error');

  const { data } = await sb.auth.getSession(); // échange le ?code=... si présent
  current = data.session?.user ?? null;

  if (params.has('code') || params.has('error')) {
    let back = '#/';
    try {
      back = sessionStorage.getItem(RETURN_KEY) || '#/';
      sessionStorage.removeItem(RETURN_KEY);
    } catch {
      /* stockage indisponible */
    }
    if (!/^#\/[\w/-]*$/.test(back)) back = '#/';
    history.replaceState(null, '', `${location.pathname}${back}`);
  }

  sb.auth.onAuthStateChange((_event, session) => {
    const next = session?.user ?? null;
    if ((next?.id ?? null) === (current?.id ?? null)) {
      current = next; // simple rafraîchissement du jeton
      return;
    }
    current = next;
    onChange();
  });

  return error ? 'La connexion avec Google a échoué ou a été annulée.' : null;
}

export async function signInWithGoogle() {
  try {
    sessionStorage.setItem(RETURN_KEY, location.hash || '#/');
  } catch {
    /* on reviendra à l'accueil */
  }
  const sb = await getClient();
  const { error } = await sb.auth.signInWithOAuth({
    provider: 'google',
    options: { redirectTo: `${location.origin}${location.pathname}` },
  });
  if (error) throw error;
}

export async function signOut() {
  const sb = await getClient();
  // cet appareil ne doit plus recevoir les notifications de ce compte
  await forgetDevice().catch(() => {});
  await sb.auth.signOut();
}

/** Suppression définitive du compte (et de ses listes), puis déconnexion de cet appareil. */
export async function deleteAccount() {
  const sb = await getClient();
  await forgetDevice().catch(() => {});
  const result = await deleteMyAccount();
  // le compte n'existe plus côté serveur : on efface seulement la session locale
  await sb.auth.signOut({ scope: 'local' }).catch(() => {});
  return result;
}
