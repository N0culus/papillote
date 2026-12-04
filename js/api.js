// Couche d'accès à Supabase : uniquement des appels RPC + l'Edge Function.
// IMPORTANT : on ne logue jamais les arguments (ils contiennent des secrets).


const MESSAGES = {
  not_found: 'Lien introuvable, ou élément supprimé entre-temps.',
  invalid_input: 'Certaines informations ne sont pas valides. Vérifie les champs.',
  already_taken: 'Oups, quelqu’un vient de le prendre !',
  own_list: 'C’est ta liste : la surprise serait gâchée !',
  auth_required: 'Connecte-toi d’abord.',
  already_claimed: 'Cette liste est déjà rattachée à un autre compte.',
  limit_reached: 'Limite atteinte (100 articles par liste, 100 réservations par article, 300 par liste).',
  rate_limited: 'Trop de listes créées en peu de temps. Réessaie dans une heure.',
  service_full: 'Papillote est complet pour le moment. Réessaie plus tard.',
  network: 'Connexion impossible. Vérifie ta connexion et réessaie.',
  unknown: 'Une erreur est survenue. Réessaie dans un instant.',
};

export class ApiError extends Error {
  constructor(code) {
    super(MESSAGES[code] ?? MESSAGES.unknown);
    this.code = MESSAGES[code] ? code : 'unknown';
  }
}

export class ConfigError extends Error {}

let client = null;
let config = null;

async function loadConfig() {
  let mod;
  try {
    mod = await import('../config.js');
  } catch {
    throw new ConfigError('config.js introuvable');
  }
  const { SUPABASE_URL: url, SUPABASE_ANON_KEY: key, VAPID_PUBLIC_KEY: vapidKey = '' } = mod;
  if (!url || !key || /VOTRE/i.test(url + key)) throw new ConfigError('config.js non rempli');
  try {
    if (new URL(url).protocol !== 'https:') throw new Error();
  } catch {
    throw new ConfigError('SUPABASE_URL invalide');
  }
  return { url: url.replace(/\/+$/, ''), key, vapidKey: /^[A-Za-z0-9_-]{80,100}$/.test(vapidKey) ? vapidKey : '' };
}

export async function getConfig() {
  if (!config) config = await loadConfig();
  return config;
}

export async function getClient() {
  if (client) return client;
  const { url, key } = await getConfig();
  // supabase-js est hébergé dans le dépôt (js/vendor/supabase), chargé par index.html
  const createClient = globalThis.supabase?.createClient;
  if (typeof createClient !== 'function') throw new Error('supabase-js indisponible');
  client = createClient(url, key, {
    // Session conservée dans ce navigateur ; PKCE : le retour de Google arrive en ?code=...
    // (compatible avec le routage par hash).
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true, flowType: 'pkce', storageKey: 'papillote.auth' },
    realtime: { params: { eventsPerSecond: 5 } },
  });
  return client;
}

async function rpc(name, args) {
  const sb = await getClient();
  let res;
  try {
    res = await sb.rpc(name, args);
  } catch {
    throw new ApiError('network');
  }
  if (res.error) {
    const msg = (res.error.message ?? '').trim();
    if (MESSAGES[msg]) throw new ApiError(msg);
    throw new ApiError(/fetch|network/i.test(msg) ? 'network' : 'unknown');
  }
  return res.data;
}

// ---- Propriétaire -----------------------------------------------------------

export const createList = (title, occasion) =>
  rpc('create_list', { p_title: title, p_occasion: occasion });

export const ownerGetList = (ownerSecret) => rpc('owner_get_list', { p_owner_secret: ownerSecret });

export const ownerUpdateList = (ownerSecret, title, occasion) =>
  rpc('owner_update_list', { p_owner_secret: ownerSecret, p_title: title, p_occasion: occasion });

export const ownerDeleteList = (ownerSecret) =>
  rpc('owner_delete_list', { p_owner_secret: ownerSecret });

export const ownerUpsertItem = (ownerSecret, item) =>
  rpc('owner_upsert_item', {
    p_owner_secret: ownerSecret,
    p_item_id: item.id ?? null,
    p_title: item.title,
    p_url: item.url || null,
    p_price: item.price ?? null,
    p_note: item.note || null,
    p_image_url: item.image_url || null,
    p_kind: item.kind,
    p_favorite: !!item.favorite,
    p_size: item.size || null,
    p_color: item.color || null,
  });

export const ownerSetFavorite = (ownerSecret, itemId, on) =>
  rpc('owner_set_favorite', { p_owner_secret: ownerSecret, p_item_id: itemId, p_on: on });

export const ownerDeleteItem = (ownerSecret, itemId) =>
  rpc('owner_delete_item', { p_owner_secret: ownerSecret, p_item_id: itemId });

export const ownerReorderItems = (ownerSecret, itemIds) =>
  rpc('owner_reorder_items', { p_owner_secret: ownerSecret, p_item_ids: itemIds });

// ---- Invités ----------------------------------------------------------------

export const sharedGetList = (shareSecret) => rpc('shared_get_list', { p_share_secret: shareSecret });

export const sharedReserve = (shareSecret, itemId, name, amount = null) =>
  rpc('shared_reserve', {
    p_share_secret: shareSecret,
    p_item_id: itemId,
    p_name: name,
    p_amount: amount,
  });

// ---- Partage géré par le propriétaire (aucune info de réservation) -------------

export const ownerGetAccess = (ownerSecret) => rpc('owner_get_access', { p_owner_secret: ownerSecret });
export const ownerInvite = (ownerSecret, email) => rpc('owner_invite', { p_owner_secret: ownerSecret, p_email: email });
export const ownerCancelInvite = (ownerSecret, email) =>
  rpc('owner_cancel_invite', { p_owner_secret: ownerSecret, p_email: email });
export const ownerRemoveMember = (ownerSecret, userId) =>
  rpc('owner_remove_member', { p_owner_secret: ownerSecret, p_user_id: userId });
export const ownerRotateShareSecret = (ownerSecret) =>
  rpc('owner_rotate_share_secret', { p_owner_secret: ownerSecret });

// ---- Comptes -------------------------------------------------------------------

export const myLists = () => rpc('my_lists', {});
export const claimList = (ownerSecret) => rpc('claim_list', { p_owner_secret: ownerSecret });
export const joinList = (shareSecret) => rpc('join_list', { p_share_secret: shareSecret });
export const leaveList = (shareSecret) => rpc('leave_list', { p_share_secret: shareSecret });
/** Supprime définitivement le compte connecté et ses listes. */
export const deleteMyAccount = () => rpc('delete_my_account', {});

// ---- Notifications push (comptes connectés) -------------------------------------

export const pushSubscribe = (endpoint, p256dh, auth) =>
  rpc('push_subscribe', { p_endpoint: endpoint, p_p256dh: p256dh, p_auth: auth });
export const pushUnsubscribe = (endpoint) => rpc('push_unsubscribe', { p_endpoint: endpoint });
export const setListNotify = (shareSecret, on) =>
  rpc('set_list_notify', { p_share_secret: shareSecret, p_on: on });

/** cancelToken peut être null : la base accepte alors le compte qui a réservé. */
export const sharedCancel = (shareSecret, reservationId, cancelToken) =>
  rpc('shared_cancel_reservation', {
    p_share_secret: shareSecret,
    p_reservation_id: reservationId,
    p_cancel_token: cancelToken,
  });

// ---- Aperçu de lien produit (jamais bloquant) ---------------------------------

/** Renvoie { title, image, price } ou null si l'info n'a pas pu être récupérée. */
export async function fetchProductInfo(url) {
  try {
    const sb = await getClient();
    const { data, error } = await sb.functions.invoke('fetch-product-info', { body: { url } });
    if (error || !data || !data.ok) return null;
    return { title: data.title ?? null, image: data.image ?? null, price: data.price ?? null };
  } catch {
    return null;
  }
}
