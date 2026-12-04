// Edge Function Supabase : send-notifications
// Appelée UNIQUEMENT par la base (pg_cron -> _push_tick -> pg_net), avec un secret partagé.
// Reçoit { messages: [{ sub, endpoint, p256dh, auth, topic, title, body, url }] },
// chiffre chaque message pour son appareil, le signe (VAPID) et l'envoie au service push.
// Répond { sent, failed, gone: [ids d'abonnements expirés] } : la base les supprime.
//
// Sécurité :
//  - aucun accès à la base (pas de clé service_role) : elle ne fait qu'envoyer ;
//  - secret partagé comparé en temps constant ; sans lui, rien n'est envoyé ;
//  - destinations limitées aux services push des navigateurs (pas de SSRF possible) ;
//  - ne journalise jamais d'adresse ni de contenu, seulement des compteurs.
//
// Secrets (supabase secrets set ...) : VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, PUSH_CRON_SECRET
// Optionnel : VAPID_SUBJECT (par défaut l'adresse du dépôt GitHub).
// Déploiement : supabase functions deploy send-notifications --no-verify-jwt

import { encrypt, importVapid, MAX_PAYLOAD, type Vapid, vapidHeader } from "./webpush.ts";

const ENDPOINT_OK =
  /^https:\/\/(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|web\.push\.apple\.com|[a-z0-9-]+\.notify\.windows\.com)\/[!-~]+$/;
const MAX_BODY_BYTES = 2_000_000;
const MAX_MESSAGES = 2_000;
const CONCURRENCY = 10;
const TIMEOUT_MS = 10_000;
const TTL_SECONDS = 2 * 24 * 3600; // un téléphone éteint 2 jours reçoit encore la notification

type Message = {
  sub: string;
  endpoint: string;
  p256dh: string;
  auth: string;
  topic?: string;
  title: string;
  body: string;
  url: string;
};

const enc = new TextEncoder();

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

async function sameSecret(a: string, b: string): Promise<boolean> {
  if (!a || !b) return false;
  const [ha, hb] = await Promise.all([a, b].map((s) => crypto.subtle.digest("SHA-256", enc.encode(s))));
  const x = new Uint8Array(ha), y = new Uint8Array(hb);
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

function valid(m: unknown): m is Message {
  if (!m || typeof m !== "object") return false;
  const o = m as Record<string, unknown>;
  return typeof o.sub === "string" && /^[0-9a-f-]{36}$/.test(o.sub) &&
    typeof o.endpoint === "string" && o.endpoint.length <= 1000 && ENDPOINT_OK.test(o.endpoint) &&
    typeof o.p256dh === "string" && typeof o.auth === "string" &&
    typeof o.title === "string" && typeof o.body === "string" &&
    typeof o.url === "string" && /^#\/[\w/-]*$/.test(o.url) &&
    (o.topic === undefined || (typeof o.topic === "string" && /^[A-Za-z0-9_-]{1,32}$/.test(o.topic)));
}

let vapidCache: Promise<Vapid> | null = null;
function vapid(): Promise<Vapid> {
  vapidCache ??= importVapid(
    Deno.env.get("VAPID_PUBLIC_KEY") ?? "",
    Deno.env.get("VAPID_PRIVATE_KEY") ?? "",
    Deno.env.get("VAPID_SUBJECT") ?? "https://github.com/N0culus/papillote",
  );
  return vapidCache;
}

type Outcome = "sent" | "gone" | "failed";

async function sendOne(m: Message, keys: Vapid, auths: Map<string, Promise<string>>): Promise<Outcome> {
  try {
    const payload = enc.encode(JSON.stringify({
      title: m.title.slice(0, 120),
      body: m.body.slice(0, 300),
      url: m.url,
      tag: m.topic ?? "papillote",
    }));
    if (payload.length > MAX_PAYLOAD) return "failed";
    const body = await encrypt(payload, m.p256dh, m.auth);
    const origin = new URL(m.endpoint).origin;
    if (!auths.has(origin)) auths.set(origin, vapidHeader(m.endpoint, keys));

    const headers: Record<string, string> = {
      "Authorization": await auths.get(origin)!,
      "Content-Encoding": "aes128gcm",
      "Content-Type": "application/octet-stream",
      "TTL": String(TTL_SECONDS),
      "Urgency": "normal",
    };
    // même liste : une nouvelle notification remplace l'ancienne si l'appareil était hors ligne
    if (m.topic) headers["Topic"] = m.topic;

    const res = await fetch(m.endpoint, {
      method: "POST",
      headers,
      body,
      redirect: "manual",
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    await res.body?.cancel();
    if (res.status === 404 || res.status === 410) return "gone"; // abonnement expiré ou révoqué
    return res.status >= 200 && res.status < 300 ? "sent" : "failed";
  } catch {
    return "failed"; // clés d'abonnement invalides, réseau, délai dépassé...
  }
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method" }, 405);
  if (!(await sameSecret(req.headers.get("x-papillote-secret") ?? "", Deno.env.get("PUSH_CRON_SECRET") ?? ""))) {
    return json({ error: "forbidden" }, 403);
  }

  const raw = await req.text();
  if (raw.length > MAX_BODY_BYTES) return json({ error: "too_large" }, 413);
  let messages: unknown;
  try {
    messages = JSON.parse(raw)?.messages;
  } catch {
    return json({ error: "bad_json" }, 400);
  }
  if (!Array.isArray(messages) || messages.length > MAX_MESSAGES) return json({ error: "bad_input" }, 400);

  let keys: Vapid;
  try {
    keys = await vapid();
  } catch {
    vapidCache = null;
    console.error("Clés VAPID absentes ou invalides (supabase secrets set VAPID_PUBLIC_KEY=... VAPID_PRIVATE_KEY=...)");
    return json({ error: "not_configured" }, 500);
  }

  const auths = new Map<string, Promise<string>>();
  const gone: string[] = [];
  let sent = 0, failed = 0;
  const queue = messages.slice();
  const worker = async () => {
    for (let m = queue.shift(); m !== undefined; m = queue.shift()) {
      if (!valid(m)) {
        failed++;
        continue;
      }
      const r = await sendOne(m, keys, auths);
      if (r === "sent") sent++;
      else if (r === "gone") gone.push(m.sub);
      else failed++;
    }
  };
  await Promise.all(Array.from({ length: CONCURRENCY }, worker));

  console.log(`notifications : ${sent} envoyées, ${gone.length} expirées, ${failed} en échec`);
  return json({ sent, failed, gone });
});
