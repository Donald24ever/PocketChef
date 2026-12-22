export interface Env {
  GEMINI_API_KEY: string;
  FIREBASE_PROJECT_ID: string;
  GEMINI_MODEL: string;
  RATE_KV: KVNamespace;
}

const ALLOWED_MODELS = new Set(["gemini-3.1-flash-lite"]);
const RATE_LIMIT = 20;
const RATE_WINDOW_SECONDS = 60;
// A 12 MB photo becomes ~16 MB after base64 + JSON wrapping. Leave headroom
// for the envelope, but cap abusive payloads before they reach the API key.
const MAX_BODY_BYTES = 20 * 1024 * 1024;
const JWKS_URL =
  "https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com";

/**
 * Pass-through proxy in front of the Gemini API.
 *
 * The Flutter app posts the same body it would send Gemini directly (plus a
 * Firebase ID token in `Authorization`); this Worker verifies that token,
 * enforces a per-user rate limit, forwards the body to Gemini with the
 * server-held key, and returns Gemini's response verbatim. No API key ever
 * ships inside the app binary.
 */
export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method !== "POST") {
      return json(405, { error: "method_not_allowed" });
    }

    // Content-Length can be spoofed, so this is only an early rejection. The
    // actual body is measured again after authentication below.
    const declaredLength = Number(request.headers.get("content-length") ?? 0);
    if (Number.isFinite(declaredLength) && declaredLength > MAX_BODY_BYTES) {
      return json(413, { error: "payload_too_large" });
    }

    // 1. Require a signed-in Firebase user (guests use anonymous auth).
    const authz = request.headers.get("authorization") ?? "";
    const idToken = authz.startsWith("Bearer ") ? authz.slice(7) : "";
    let uid: string;
    try {
      uid = await verifyFirebaseToken(idToken, env.FIREBASE_PROJECT_ID);
    } catch {
      return json(401, { error: "unauthenticated" });
    }

    // 2. Per-user rate limit.
    if (await isRateLimited(uid, env.RATE_KV)) {
      return json(429, { error: "rate_limited" });
    }

    // 3. Only allow approved models.
    const model =
      new URL(request.url).searchParams.get("model") ?? env.GEMINI_MODEL;
    if (!ALLOWED_MODELS.has(model)) {
      return json(400, { error: "bad_model" });
    }

    // 4. Parse, size-check and validate the minimal Gemini envelope. Even an
    // authenticated caller must not be able to spend quota on arbitrary JSON.
    const body = await request.text();
    if (new TextEncoder().encode(body).byteLength > MAX_BODY_BYTES) {
      return json(413, { error: "payload_too_large" });
    }
    let payload: unknown;
    try {
      payload = JSON.parse(body);
    } catch {
      return json(400, { error: "invalid_body" });
    }
    if (!isGeminiPayload(payload)) {
      return json(400, { error: "invalid_body" });
    }

    // 5. Forward the validated body; the key stays server-side. Bound the
    // upstream call so a hung Gemini request cannot burn the client's timeout.
    const controller = new AbortController();
    const upstreamTimeout = setTimeout(() => controller.abort(), 60_000);
    let upstream: Response;
    try {
      upstream = await fetch(
        `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`,
        {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
            "x-goog-api-key": env.GEMINI_API_KEY,
          },
          body,
          signal: controller.signal,
        },
      );
    } catch {
      return json(504, { error: "upstream_timeout" });
    } finally {
      clearTimeout(upstreamTimeout);
    }

    return new Response(await upstream.text(), {
      status: upstream.status,
      headers: { "content-type": "application/json" },
    });
  },
} satisfies ExportedHandler<Env>;

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

async function isRateLimited(uid: string, kv: KVNamespace): Promise<boolean> {
  // Fixed window: refreshing the TTL on every call would keep a busy user
  // permanently limited. Concurrency is still best-effort with KV, but the
  // window itself no longer slides.
  const bucket = Math.floor(Date.now() / 1000 / RATE_WINDOW_SECONDS);
  const key = `rl:${uid}:${bucket}`;
  const current = parseInt((await kv.get(key)) ?? "0", 10);
  if (current >= RATE_LIMIT) return true;
  await kv.put(key, String(current + 1), { expirationTtl: RATE_WINDOW_SECONDS });
  return false;
}

function isGeminiPayload(payload: unknown): payload is { contents: unknown[] } {
  if (!payload || typeof payload !== "object") return false;
  const contents = (payload as { contents?: unknown }).contents;
  if (!Array.isArray(contents) || contents.length === 0 || contents.length > 20) {
    return false;
  }
  return contents.every((content) => {
    if (!content || typeof content !== "object") return false;
    const parts = (content as { parts?: unknown }).parts;
    if (!Array.isArray(parts) || parts.length === 0 || parts.length > 20) {
      return false;
    }
    return parts.every((part) => {
      if (!part || typeof part !== "object") return false;
      const candidate = part as {
        text?: unknown;
        inline_data?: { mime_type?: unknown; data?: unknown };
      };
      if (typeof candidate.text === "string") return true;
      const inline = candidate.inline_data;
      return (
        !!inline &&
        typeof inline.mime_type === "string" &&
        typeof inline.data === "string"
      );
    });
  });
}

interface Jwk {
  kid: string;
  kty: string;
  n: string;
  e: string;
}

let jwksCache: { keys: Jwk[]; expires: number } | null = null;

async function getJwks(): Promise<{ keys: Jwk[] }> {
  const now = Date.now();
  if (jwksCache && jwksCache.expires > now) return jwksCache;
  const res = await fetch(JWKS_URL);
  const data = (await res.json()) as { keys: Jwk[] };
  const cacheControl = res.headers.get("cache-control") ?? "";
  const match = /max-age=(\d+)/.exec(cacheControl);
  const ttl = match ? parseInt(match[1], 10) * 1000 : 3_600_000;
  jwksCache = { keys: data.keys, expires: now + ttl };
  return jwksCache;
}

async function verifyFirebaseToken(
  token: string,
  projectId: string,
): Promise<string> {
  const parts = token.split(".");
  if (parts.length !== 3) throw new Error("malformed token");
  const [h, p, s] = parts;

  const header = JSON.parse(b64urlString(h)) as { alg: string; kid: string };
  const payload = JSON.parse(b64urlString(p)) as {
    aud: string;
    iss: string;
    sub: string;
    exp: number;
  };

  if (header.alg !== "RS256") throw new Error("bad alg");

  const { keys } = await getJwks();
  const jwk = keys.find((k) => k.kid === header.kid);
  if (!jwk) throw new Error("unknown kid");

  const key = await crypto.subtle.importKey(
    "jwk",
    jwk as unknown as JsonWebKey,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const valid = await crypto.subtle.verify(
    "RSASSA-PKCS1-v1_5",
    key,
    b64urlBytes(s),
    new TextEncoder().encode(`${h}.${p}`),
  );
  if (!valid) throw new Error("bad signature");

  const now = Math.floor(Date.now() / 1000);
  if (typeof payload.exp !== "number" || payload.exp < now) {
    throw new Error("expired");
  }
  if (payload.aud !== projectId) throw new Error("bad aud");
  if (payload.iss !== `https://securetoken.google.com/${projectId}`) {
    throw new Error("bad iss");
  }
  if (!payload.sub) throw new Error("no sub");
  return payload.sub;
}

function b64urlString(value: string): string {
  return new TextDecoder().decode(b64urlBytes(value));
}

function b64urlBytes(value: string): Uint8Array {
  const padded = value.replace(/-/g, "+").replace(/_/g, "/");
  const binary = atob(padded + "=".repeat((4 - (padded.length % 4)) % 4));
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes;
}
