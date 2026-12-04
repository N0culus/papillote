// Génère les clés des notifications push (à faire UNE fois, sur ton PC) :
//   docker run --rm -v "$PWD/scripts":/s:ro denoland/deno:latest run /s/push-keys.ts > ~/papillote-push.env
//   chmod 600 ~/papillote-push.env
// Produit :
//   VAPID_PUBLIC_KEY  : publique, à copier aussi dans config.js
//   VAPID_PRIVATE_KEY : SECRÈTE, uniquement dans les secrets Supabase
//   PUSH_CRON_SECRET  : SECRET partagé entre la base et la fonction d'envoi
// Puis : supabase secrets set --env-file ~/papillote-push.env

const b64url = (b: Uint8Array) =>
  btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
const pub = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));
const { d } = await crypto.subtle.exportKey("jwk", pair.privateKey);

console.log(`VAPID_PUBLIC_KEY=${b64url(pub)}`);
console.log(`VAPID_PRIVATE_KEY=${d}`);
console.log(`PUSH_CRON_SECRET=${b64url(crypto.getRandomValues(new Uint8Array(32)))}`);
