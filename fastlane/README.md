# Fastlane — Google Play upload

Upload the signed release AAB with one command:

```sh
bundle exec fastlane android upload_play
```

or, using the wrapper script:

```sh
./bin/upload_to_play
```

By default this uploads `build/app/outputs/bundle/release/app-release.aab` to the
`internal` track with `completed` status. Metadata, images, and screenshots are
not touched. Production uploads default to `draft` status.

## One-time setup

1. Use Ruby 3.3+ and install the pinned Fastlane version:

   ```sh
   ruby -v
   bundle install
   ```

   `./bin/upload_to_play` checks this automatically. If the local Ruby is older
   (as on current macOS system Ruby), the script runs Fastlane in a `ruby:3.3`
   Docker container instead. Start Docker Desktop first if you use that path.

2. Create a Google Play service account:
   - In Play Console → **Account Details**, note the Cloud project ID.
   - Enable the **Google Play Developer API** for that project.
   - Create a service account in Google Cloud IAM and download its JSON key.
   - In Play Console → **Users and permissions**, invite the service-account
     email with release permissions.

3. Provide credentials either as a file:

   ```sh
   cp ~/Downloads/play-store-key.json fastlane/play-store-key.json
   ```

   or as an environment variable:

   ```sh
   export GOOGLE_PLAY_SERVICE_ACCOUNT_JSON="$(cat ~/Downloads/play-store-key.json)"
   ```

   `fastlane/play-store-key.json` is gitignored. Never commit the key.

4. Google Play requires at least one app to have been created manually in the
   console before `supply` can upload builds.

## Common commands

```sh
# Upload to internal testing (default)
./bin/upload_to_play

# Validate credentials and AAB against Google Play without publishing
./bin/upload_to_play validate_only:true

# Closed testing (Play's "alpha" track)
./bin/upload_to_play track:closed

# Open testing (Play's "beta" track)
./bin/upload_to_play track:open

# Production as a 1% staged rollout
./bin/upload_to_play track:production rollout:0.01

# Upload a downloaded CI artifact from a custom path
PLAY_AAB="$HOME/Downloads/app-release.aab" ./bin/upload_to_play
```

Track aliases: `internal`, `closed`/`alpha`, `open`/`beta`, `production`.
Release status defaults to `completed` except on `production`, where it defaults
to `draft`. Override with `status:completed` when ready.

To include Fastlane-managed listing metadata/screenshots later, pass
`with_metadata:true` and populate `fastlane/metadata/android/`.
