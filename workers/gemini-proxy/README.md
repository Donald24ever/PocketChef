# PocketChef Gemini proxy (Cloudflare Worker)

A pass-through proxy in front of the Gemini API so the mobile app never carries
an API key. No Firebase Blaze plan required.

**Deployed:** `https://pocketchef-gemini-proxy.pocketchef-ai.workers.dev`
(account `Dontwice92@gmail.com's Account`, `workers.dev` subdomain
`pocketchef-ai`, KV namespace `98251ea636564a27a862ba38e04c4284`).

- Verifies the caller's **Firebase ID token** against Google's public JWKS.
- Rate-limits per user (KV: 20 requests / 60s).
- Allows only approved models (`gemini-3.1-flash-lite`).
- Rejects request bodies over 20 MB (a 12 MB photo grows to ~16 MB as base64
  JSON), before they reach the upstream API.
- Holds the Gemini key in a **Worker secret**.

## One-time setup

```sh
cd workers/gemini-proxy
npm install
npx wrangler login

# 1. Rate-limit store
npx wrangler kv namespace create RATE_KV
#    copy the printed id into wrangler.toml -> [[kv_namespaces]] id

# 2. Gemini key (never commit it)
npx wrangler secret put GEMINI_API_KEY   # paste the AIza... value

# 2b. (optional) override the project id if not pocketchef-54131
#     edit [vars] FIREBASE_PROJECT_ID in wrangler.toml

# 2. Deploy
npx wrangler deploy
```

The deploy output prints the URL, e.g.
`https://pocketchef-gemini-proxy.<your-subdomain>.workers.dev`.

## Local development

```sh
npx wrangler dev          # http://localhost:8787
```

## Smoke test (expect 401 with no token)

```sh
curl -i -X POST "https://<your-worker>.workers.dev/?model=gemini-3.1-flash-lite" \
  -H "Content-Type: application/json" \
  -d '{"contents":[{"parts":[{"text":"hi"}]}]}'
```

## Build the app against it

```sh
flutter build appbundle --release \
  --dart-define=GEMINI_PROXY_URL=https://<your-worker>.workers.dev
```

No `GEMINI_API_KEY` dart-define is used. Do not grep release binaries for
`AIza`: the Firebase API key also starts with that prefix, so the check would
always fail (or give false assurance on iOS). The release workflow validates
the build inputs instead: required defines present, HTTPS proxy URL, and no
direct Gemini key define.

## Hardening (optional)

- Create the KV namespace so rate limits are shared across edge locations.
- Add **Cloudflare Turnstile** or tighten the rate limit if abuse appears.
- The Firebase project id is not secret; it is validated against the token.
