// Notifications push (facultatives, comptes connectés) : abonnement de CET appareil.
// L'appareil donne au serveur une adresse push (Google, Mozilla, Apple ou Microsoft selon le
// navigateur) et deux clés publiques ; les messages sont chiffrés pour lui seul.
import * as api from './api.js';

function b64urlToBytes(s) {
  const b64 = s.replace(/-/g, '+').replace(/_/g, '/');
  const bin = atob(b64 + '='.repeat((4 - (b64.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

function bytesToB64url(buf) {
  let s = '';
  for (const b of new Uint8Array(buf)) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

const isIos = () => /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const isStandalone = () => matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;

/**
 * 'ok' | 'denied' (bloquées par l'utilisateur) | 'ios-install' (iPhone : installer l'appli d'abord)
 * | 'unsupported' | 'off' (pas configuré côté serveur)
 */
export async function pushSupport() {
  const { vapidKey } = await api.getConfig();
  if (!vapidKey) return 'off';
  if (!('serviceWorker' in navigator) || !('PushManager' in window) || !('Notification' in window)) {
    return isIos() && !isStandalone() ? 'ios-install' : 'unsupported';
  }
  if (Notification.permission === 'denied') return 'denied';
  return 'ok';
}

async function registration() {
  const timeout = new Promise((_, reject) => setTimeout(() => reject(new Error('sw_timeout')), 10_000));
  return Promise.race([navigator.serviceWorker.ready, timeout]);
}

function sameKey(sub, key) {
  const current = sub.options?.applicationServerKey;
  return !current || bytesToB64url(current) === bytesToB64url(key);
}

async function deviceSubscription(create) {
  const { vapidKey } = await api.getConfig();
  const key = b64urlToBytes(vapidKey);
  const reg = await registration();
  let sub = await reg.pushManager.getSubscription();
  if (sub && !sameKey(sub, key)) {
    // clés du serveur changées : on recrée l'abonnement
    await sub.unsubscribe().catch(() => {});
    sub = null;
  }
  if (!sub && create) sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key });
  return sub;
}

async function register(sub) {
  await api.pushSubscribe(sub.endpoint, bytesToB64url(sub.getKey('p256dh')), bytesToB64url(sub.getKey('auth')));
}

/** À appeler depuis un clic : demande la permission puis enregistre l'appareil. */
export async function enablePush() {
  const permission = await Notification.requestPermission();
  if (permission !== 'granted') throw Object.assign(new Error('permission'), { code: permission === 'denied' ? 'denied' : 'dismissed' });
  const sub = await deviceSubscription(true);
  await register(sub);
}

/** Au démarrage (connecté) : garde l'abonnement de l'appareil à jour côté serveur. */
export async function syncPush() {
  if ((await pushSupport()) !== 'ok' || Notification.permission !== 'granted') return;
  const sub = await deviceSubscription(false);
  if (sub) await register(sub);
}

/** À la déconnexion : cet appareil ne reçoit plus les notifications du compte. */
export async function forgetDevice() {
  if (!('serviceWorker' in navigator) || !('PushManager' in window)) return;
  const reg = await registration();
  const sub = await reg.pushManager.getSubscription();
  if (!sub) return;
  await api.pushUnsubscribe(sub.endpoint).catch(() => {});
  await sub.unsubscribe().catch(() => {});
}
