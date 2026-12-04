// Web Push sans dépendance : uniquement WebCrypto (inclus dans Deno).
//  - RFC 8291 : chiffrement du message pour l'appareil (ECDH P-256 + HKDF + AES-128-GCM),
//    seul l'appareil destinataire peut le lire (pas Google, Mozilla, Apple ni Microsoft).
//  - RFC 8188 : format "aes128gcm" (un seul enregistrement).
//  - RFC 8292 : authentification VAPID (jeton JWT ES256 signé par notre clé privée).

const enc = new TextEncoder();

// Octets sur un ArrayBuffer ordinaire (Uint8Array<ArrayBuffer> avec TypeScript récent).
export type Bytes = ReturnType<typeof Uint8Array.from>;

export function b64urlEncode(bytes: Bytes): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function b64urlDecode(text: string): Bytes {
  const s = text.replace(/-/g, "+").replace(/_/g, "/").replace(/=+$/, "");
  const bin = atob(s + "=".repeat((4 - (s.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

export function concat(...parts: Bytes[]): Bytes {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let i = 0;
  for (const p of parts) {
    out.set(p, i);
    i += p.length;
  }
  return out;
}

export async function hkdf(salt: Bytes, ikm: Bytes, info: Bytes, bytes: number): Promise<Bytes> {
  const key = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, key, bytes * 8));
}

export const RECORD_SIZE = 4096;
export const MAX_PAYLOAD = 3000; // bien sous la limite de 4 Ko des services push

/** Chiffre `plaintext` pour l'abonnement (p256dh, auth). `test` sert uniquement aux tests. */
export async function encrypt(
  plaintext: Bytes,
  p256dh: string,
  authSecret: string,
  test?: { salt: Bytes; keys: CryptoKeyPair },
): Promise<Bytes> {
  if (plaintext.length > MAX_PAYLOAD) throw new Error("payload too large");
  const uaPublic = b64urlDecode(p256dh);
  const auth = b64urlDecode(authSecret);
  if (uaPublic.length !== 65 || uaPublic[0] !== 4 || auth.length !== 16) throw new Error("bad subscription keys");

  const asKeys = test?.keys ??
    await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]) as CryptoKeyPair;
  const asPublic = new Uint8Array(await crypto.subtle.exportKey("raw", asKeys.publicKey));
  const uaKey = await crypto.subtle.importKey("raw", uaPublic, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const ecdh = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: uaKey }, asKeys.privateKey, 256));

  // RFC 8291 §3.4 : IKM = HKDF(auth, ecdh, "WebPush: info" 0x00 ua_public as_public, 32)
  const ikm = await hkdf(auth, ecdh, concat(enc.encode("WebPush: info\0"), uaPublic, asPublic), 32);
  const salt = test?.salt ?? crypto.getRandomValues(new Uint8Array(16));
  const cek = await hkdf(salt, ikm, enc.encode("Content-Encoding: aes128gcm\0"), 16);
  const nonce = await hkdf(salt, ikm, enc.encode("Content-Encoding: nonce\0"), 12);

  const key = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["encrypt"]);
  // 0x02 = délimiteur du dernier (et unique) enregistrement
  const cipher = new Uint8Array(
    await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, key, concat(plaintext, new Uint8Array([2]))),
  );

  // En-tête RFC 8188 : sel (16) | taille d'enregistrement (4) | longueur de keyid (1) | keyid
  const header = new Uint8Array(21);
  header.set(salt, 0);
  new DataView(header.buffer).setUint32(16, RECORD_SIZE);
  header[20] = asPublic.length;
  return concat(header, asPublic, cipher);
}

export type Vapid = { publicKey: string; privateKey: CryptoKey; subject: string };

/** Clés VAPID : publique = point non compressé (65 octets), privée = scalaire d (32 octets), en base64url. */
export async function importVapid(publicKey: string, privateKey: string, subject: string): Promise<Vapid> {
  const pub = b64urlDecode(publicKey);
  if (pub.length !== 65 || pub[0] !== 4 || b64urlDecode(privateKey).length !== 32) throw new Error("bad VAPID keys");
  if (!/^(mailto:|https:\/\/)/.test(subject)) throw new Error("bad VAPID subject");
  const jwk = {
    kty: "EC",
    crv: "P-256",
    x: b64urlEncode(pub.slice(1, 33)),
    y: b64urlEncode(pub.slice(33, 65)),
    d: privateKey,
  };
  const key = await crypto.subtle.importKey("jwk", jwk, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  return { publicKey, privateKey: key, subject };
}

/** En-tête Authorization VAPID pour un endpoint (valable 12 h). */
export async function vapidHeader(endpoint: string, vapid: Vapid, nowMs = Date.now()): Promise<string> {
  const aud = new URL(endpoint).origin;
  const head = b64urlEncode(enc.encode(JSON.stringify({ typ: "JWT", alg: "ES256" })));
  const claims = b64urlEncode(
    enc.encode(JSON.stringify({ aud, exp: Math.floor(nowMs / 1000) + 12 * 3600, sub: vapid.subject })),
  );
  const signature = new Uint8Array(
    await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, vapid.privateKey, enc.encode(`${head}.${claims}`)),
  );
  return `vapid t=${head}.${claims}.${b64urlEncode(signature)}, k=${vapid.publicKey}`;
}
