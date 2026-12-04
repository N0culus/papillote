// Tests du chiffrement Web Push (lancés par la CI : deno test).
//  1. Vecteur officiel de la RFC 8291 (annexe A) : octet pour octet.
//  2. Aller-retour avec des clés aléatoires, déchiffré comme le ferait le navigateur.
//  3. Jeton VAPID : structure, audience, expiration, signature vérifiable.

import { type Bytes, b64urlDecode, b64urlEncode, concat, encrypt, hkdf, importVapid, vapidHeader } from "./webpush.ts";

const enc = new TextEncoder();
const dec = new TextDecoder();

function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(msg);
}

async function ecdhPair(pubB64: string, privB64: string): Promise<CryptoKeyPair> {
  const pub = b64urlDecode(pubB64);
  const jwk = { kty: "EC", crv: "P-256", x: b64urlEncode(pub.slice(1, 33)), y: b64urlEncode(pub.slice(33)), d: privB64 };
  const alg = { name: "ECDH", namedCurve: "P-256" };
  return {
    privateKey: await crypto.subtle.importKey("jwk", jwk, alg, false, ["deriveBits"]),
    publicKey: await crypto.subtle.importKey("raw", pub, alg, true, []),
  };
}

// Déchiffrement côté appareil (ce que fait le navigateur), écrit indépendamment de encrypt().
async function decrypt(message: Bytes, ua: CryptoKeyPair, authSecret: Bytes): Promise<Bytes> {
  const salt = message.slice(0, 16);
  const idlen = message[20];
  const asPublic = message.slice(21, 21 + idlen);
  const uaPublic = new Uint8Array(await crypto.subtle.exportKey("raw", ua.publicKey));
  const asKey = await crypto.subtle.importKey("raw", asPublic, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const ecdh = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: asKey }, ua.privateKey, 256));
  const ikm = await hkdf(authSecret, ecdh, concat(enc.encode("WebPush: info\0"), uaPublic, asPublic), 32);
  const cek = await hkdf(salt, ikm, enc.encode("Content-Encoding: aes128gcm\0"), 16);
  const nonce = await hkdf(salt, ikm, enc.encode("Content-Encoding: nonce\0"), 12);
  const key = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["decrypt"]);
  const plain = new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: nonce }, key, message.slice(21 + idlen)));
  assert(plain[plain.length - 1] === 2, "délimiteur de fin absent");
  return plain.slice(0, -1);
}

Deno.test("RFC 8291 annexe A : vecteur de test officiel", async () => {
  const asKeys = await ecdhPair(
    "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8",
    "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw",
  );
  const out = await encrypt(
    enc.encode("When I grow up, I want to be a watermelon"),
    "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4",
    "BTBZMqHH6r4Tts7J_aSIgg",
    { salt: b64urlDecode("DGv6ra1nlYgDCS1FRnbzlw"), keys: asKeys },
  );
  const expected =
    "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN";
  assert(b64urlEncode(out) === expected, `chiffré différent du vecteur RFC :\n${b64urlEncode(out)}`);
});

Deno.test("aller-retour : l'appareil retrouve le message", async () => {
  const ua = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]) as CryptoKeyPair;
  const uaPublic = new Uint8Array(await crypto.subtle.exportKey("raw", ua.publicKey));
  const auth = crypto.getRandomValues(new Uint8Array(16));
  const msg = JSON.stringify({ title: "Papillote 🎁", body: "3 nouvelles idées dans « Noël »", url: "#/s/abc" });
  const out = await encrypt(enc.encode(msg), b64urlEncode(uaPublic), b64urlEncode(auth));
  assert(dec.decode(await decrypt(out, ua, auth)) === msg, "message déchiffré différent");

  // une autre clé d'appareil ne peut pas le lire
  const other = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]) as CryptoKeyPair;
  let refused = false;
  try {
    await decrypt(out, other, auth);
  } catch {
    refused = true;
  }
  assert(refused, "un autre appareil a pu déchiffrer");
});

Deno.test("clés d'abonnement invalides refusées", async () => {
  let refused = false;
  try {
    await encrypt(enc.encode("x"), "AAAA", "AAAA");
  } catch {
    refused = true;
  }
  assert(refused, "clés invalides acceptées");
});

Deno.test("VAPID : jeton ES256 valide pour le service push", async () => {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
  const jwk = await crypto.subtle.exportKey("jwk", pair.privateKey);
  const pub = b64urlEncode(new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey)));
  const vapid = await importVapid(pub, jwk.d!, "https://github.com/N0culus/papillote");

  const now = Date.UTC(2026, 11, 24);
  const header = await vapidHeader("https://fcm.googleapis.com/fcm/send/abc:def", vapid, now);
  const m = header.match(/^vapid t=([\w-]+)\.([\w-]+)\.([\w-]+), k=([\w-]+)$/);
  assert(m, `en-tête mal formé : ${header}`);
  assert(m[4] === pub, "clé publique absente de l'en-tête");
  const claims = JSON.parse(dec.decode(b64urlDecode(m[2])));
  assert(claims.aud === "https://fcm.googleapis.com", "audience incorrecte");
  assert(claims.exp === now / 1000 + 12 * 3600, "expiration incorrecte");
  assert(claims.sub === "https://github.com/N0culus/papillote", "sujet incorrect");
  const ok = await crypto.subtle.verify(
    { name: "ECDSA", hash: "SHA-256" },
    pair.publicKey,
    b64urlDecode(m[3]),
    enc.encode(`${m[1]}.${m[2]}`),
  );
  assert(ok, "signature VAPID invalide");
});
