# Releasing Kynetix

## 1. Back up the upload key first
`android/upload-keystore.jks` and `android/key.properties` (which holds its password) were generated on this machine on 2026-10-16. Both are git-ignored, so they exist only here.

- **Copy both files to a password manager or another safe place now.** If you lose them, Play App Signing can reset the upload key, but that takes a support request and days.
- Never commit them, and never share them.

## 2. Build for Play

On this PC every release build (bundle or APK) is signed with the upload key, because `android/key.properties` exists (see `android/app/build.gradle.kts`; there is no flag to switch this). A Play install is signed by Google's app signing key, so nothing built here installs over it: test on the phone with the side-by-side QA copy (`flutter build apk --release --split-per-abi --target-platform android-arm64 --android-project-arg=kynetixQa=true`, package `com.kynetix.app.qa`). Never uninstall the Play app to make room: that wipes the meals kept on the phone.

```powershell
# 1. Bump version in pubspec.yaml: name+code, the code above the last upload (1.1.0+16 after 1.0.0+15).
# 2. Build (obfuscated; keep the symbols per version code to read crash stack traces):
flutter build appbundle --release --obfuscate --split-debug-info=build/symbols/<versionCode>
# 3. Check it carries the upload key (SHA-1 0C:ED:B7:D7:9F:FF:19:FC:52:7E:24:0C:97:D8:51:F9:B2:B3:B7:46):
keytool -printcert -jarfile build/app/outputs/bundle/release/app-release.aab
# 4. Stop Gradle's Java daemons (they hold about 3 GB):
Get-Process java,javaw,kotlin-daemon -EA 0 | Stop-Process -Force
```

Copy `build/symbols/<versionCode>` somewhere safe (it is git-ignored). Play gets the Java/Kotlin mapping inside the bundle.

If a build fails inside a plugin right after upgrading it, with Kotlin errors like "Unresolved reference" for types the plugin does define, the plugin's incremental build cache is stale: delete `build/<plugin>` (for example `build/mobile_scanner`) and build again. (Seen 2026-12-21 after mobile_scanner 7.4 to 7.5.)

Google sign-in can only be tried on a build with the real package and a registered signing key (the QA app signs in with email only), so after touching sign-in, test it from Play's internal testing track before production.

## 3. Release on Play

**Test and release > Production > Create new release**: upload `build/app/outputs/bundle/release/app-release.aab`, keep the release name Play suggests (`<versionCode> (<versionName>)`), write release notes (under 500 characters, plain words, no dashes), **Next**, read every error and warning, **Save**, then send it for review / start the rollout. Watch **Quality > Android vitals** for the first days.

From 1.2.1 the app checks Google Play for updates on launch and when it comes back to the foreground (only when Play installed it). An ordinary release shows Play's own update dialog, downloads in the background and then offers "Restart". For a fix everyone must take now, release with `python tool/play/publish.py ... --priority 5` (4 or 5 = Play's full-screen update; Play Console has no field for this, only the API). Installs older than 1.2.1 have no prompt; Play's auto-update moves them.

Backend changes ship separately: a push to `main` applies new `supabase/migrations` and redeploys the edge functions (see `supabase/`), so push and check those before the app that needs them.

## 4. Play Console answers

The store listing, App content, Data safety and Health apps answers live in [`docs/PLAY_LAUNCH_GUIDE.md`](../../docs/PLAY_LAUNCH_GUIDE.md) (Parts 5 to 8). Keep them in step with [`PRIVACY_POLICY.md`](PRIVACY_POLICY.md). Account deletion: in the app (Settings > Delete account) and on the web at https://dhruvgupta-24.github.io/Kynetix/delete-account/. Audience: 13+ (teens get teen mode with a parent's OK).
