# PocketChef

Scan your kitchen — cook what you already have.

Flutter (3.47.x) + Riverpod 3 + go_router 18. All data is local demo data; no network
required to run.

## Features

- **Smart scan → pantry**: photograph ingredients, review detections, and get recipes
  built around what you have.
- **Nigerian Kitchen**: 27 hand-authored Nigerian dishes with full heritage teaching —
  state/region of origin, cultural significance, traditional occasions, historical
  background, recommended sides and drinks. Curated. Home sections, a dedicated
  `/nigerian` screen with regional index + AI food matching (tap yam/plantain/beans/
  palm oil/egusi/pepper/tomatoes/onion/fish/chicken), and a "story behind your meal"
  card on every Nigerian recipe.
- **Meal planning**: drop meals onto days, auto-plan the week, reshuffle, shop from one
  list.
- **Privacy & security** (production-seams + working demo):
  - Strong-password policy (length, case, digits, common-password and email-reuse
    checks) enforced at sign-in.
  - Brute-force lockout: 5 failed attempts locks the account for 15 minutes.
  - Email-verification flow with one-time codes (demo codes shown in the UI).
  - Session management with token refresh; security audit log of every sensitive action.
  - Biometric unlock (Face ID / Touch ID) and two-factor toggles — wired as seams for
    `local_auth` + Firebase Auth in a real deployment.
  - GDPR / UK DPA data controls: export your data and delete your account.

## Food photography

Every recipe carries a real, licensed photograph of the finished dish (no AI-generated
or illustrated food). URLs are stored on the `Recipe` model (`imageUrl`) and rendered by
`RecipeImage` (`lib/core/widgets/recipe_image.dart`), which shows a shimmer while loading,
fades the photo in, and falls back to a neutral "Image currently unavailable" placeholder
if a photo cannot be reached. On the recipe page the instructions stay hidden until the
hero photo has loaded.

- General dishes: TheMealDB (real meal photography, recipe API).
- Nigerian dishes: Wikimedia Commons (authentic Jollof, Egusi, Efo Riro, Afang, Banga,
  Ogbono, Akara, Moi Moi, Ofada, Yam Porridge, Pounded Yam, Amala, Eba, Suya, and the
  swallows/soups), retrieved and verified via the Commons API.
- All 39 URLs were verified to return HTTP 200 with an image content type.

Most Wikimedia Commons files are CC BY-SA and require attribution. The in-app
**Photo credits** screen (`/legal/credits`, linked from Profile and the welcome screen)
lists the per-file author, licence and source URL for all 39 photos
(`lib/data/seed/photo_credits.dart`, generated from the Commons API). Three images come
from TheMealDB and are credited to TheMealDB. Photos are disk-cached via
`cached_network_image`.

## Security posture

- Enforced: password policy, account lockout, email verification, session refresh,
  audit logging, encryption posture for data in transit/at rest (TLS 1.2+, device
  keychain in production).
- `firestore.rules` (repo root) documents the production backend rules: owner-scoped
  reads/writes, validated payloads, append-only audit logs, and a deny-by-default
  catch-all. Deploy with `firebase deploy --only firestore:rules`.
- Real backends light up automatically when the app is built with Firebase values via
  `--dart-define` (see `lib/core/config/app_config.dart`): Firebase Authentication
  (email/password, Google, anonymous guests) replaces the demo repository, and per-user
  documents mirror to Firestore under `users/{uid}`. Google sign-in additionally needs the
  OAuth web client id (`GOOGLE_WEB_CLIENT_ID`). Built without these values, the app runs
  fully offline on local demo data — the release APK builds without any secrets.

## Build with backends

The Gemini API key is **never** shipped in the app. Ingredient detection goes
through a backend proxy (see `workers/gemini-proxy/`) that holds the key as a
server-side secret, so release builds only carry the proxy URL:

```sh
flutter build apk --release \
  --dart-define=APP_ENV=production \
  --dart-define=GEMINI_PROXY_URL=https://<region>-<project>.cloudfunctions.net/geminiProxy \
  --dart-define=FIREBASE_API_KEY=... \
  --dart-define=FIREBASE_PROJECT_ID=... \
  --dart-define=FIREBASE_APP_ID=... \
  --dart-define=FIREBASE_MESSAGING_SENDER_ID=... \
  --dart-define=FIREBASE_STORAGE_BUCKET=... \
  --dart-define=FIREBASE_AUTH_DOMAIN=...
```

The same defines apply to iOS (the release workflow passes all of them to both
platforms):

```sh
flutter build ios --release --no-codesign \
  --dart-define=APP_ENV=production \
  --dart-define=GEMINI_PROXY_URL=https://<worker>.workers.dev \
  --dart-define=FIREBASE_API_KEY=... \
  # ...the remaining FIREBASE_* and GOOGLE_WEB_CLIENT_ID defines
```

CI validates that required production defines are present, rejects non-HTTPS
proxy URLs, and never passes `GEMINI_API_KEY` to a release build. A generic
`AIza` binary grep is deliberately not used: the Firebase API key legitimately
has that prefix. Release artifacts are only produced when signing secrets are
configured.

`GOOGLE_WEB_CLIENT_ID` is optional — the `google-services` Gradle plugin's
`default_web_client_id` resource supplies it on Android.

## Upload to Google Play

Once the signed AAB exists, upload it with one command:

```sh
./bin/upload_to_play
```

This uploads `build/app/outputs/bundle/release/app-release.aab` to Play's
`internal` track. Production uploads default to `draft`, and metadata/screenshots
are not changed unless explicitly requested.

One-time setup:

1. Use Ruby 3.3+ and run `bundle install`. `./bin/upload_to_play` will
   automatically use a `ruby:3.3` Docker container if the local Ruby is older.
2. Create a Google Play service account, enable the Google Play Developer API,
   and grant it release access in Play Console → Users and permissions.
3. Save its JSON key as `fastlane/play-store-key.json` (gitignored), or export
   `GOOGLE_PLAY_SERVICE_ACCOUNT_JSON`.
4. Create the app manually in Play Console once; `supply` cannot create apps.

Common variants:

```sh
./bin/upload_to_play validate_only:true
./bin/upload_to_play track:closed
./bin/upload_to_play track:open
./bin/upload_to_play track:production rollout:0.01
PLAY_AAB="$HOME/Downloads/app-release.aab" ./bin/upload_to_play
```

See `fastlane/README.md` for the full service-account and track details.

## Verify

```sh
flutter analyze
flutter test
```