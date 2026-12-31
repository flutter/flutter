# Known Downstream Open-Source Flutter Android Apps

Use this list when running [check-downstream-android-apps](../SKILL.md).

> [!NOTE]
> Local checkout locations vary by machine. Do not hardcode user-specific paths;
> search adjacent workspace directories or ask the user where clones live.

> [!TIP]
> Links below use `blob/HEAD` so they track each repository's default branch
> and fail with 404 if a file moves instead of serving stale snapshots. Read
> the files in your cloned checkout before invoking Gradle rather than assuming
> pinned AGP, Gradle, Kotlin, JDK, or Flutter SDK versions have not changed.
> Keep this file limited to public technical facts; do not add private contact
> details or internal communication channels.

## 1. `block/buzz-mobile`

- **Repository:** [block/buzz-mobile](https://github.com/block/buzz-mobile)
  (default branch `main`, `Apache-2.0`)
- **Coverage profile:** Tracks recent stable Flutter releases on an older
  Gradle / AGP line using the legacy `kotlin-android` plugin ID and
  `kotlinOptions`, with `android.builtInKotlin=false` and
  `android.newDsl=false`. Exercises a custom `compileFlutterBuild*` task hook
  that reads `dart-defines`, native/JNI and Dart build-hook dependencies
  (`cronet_http`, `jni`, `sqlite3`, local `packages/buzz_secp256k1`), a broad
  Android plugin matrix (camera, video, ML Kit, scanner, biometrics, Sentry),
  and Android JVM unit tests.
- **Authoritative build files:**
  - [`pubspec.yaml`](https://github.com/block/buzz-mobile/blob/HEAD/pubspec.yaml)
  - [`android/settings.gradle.kts`](https://github.com/block/buzz-mobile/blob/HEAD/android/settings.gradle.kts)
  - [`android/app/build.gradle.kts`](https://github.com/block/buzz-mobile/blob/HEAD/android/app/build.gradle.kts)
  - [`android/gradle.properties`](https://github.com/block/buzz-mobile/blob/HEAD/android/gradle.properties)
  - [`android/gradle/wrapper/gradle-wrapper.properties`](https://github.com/block/buzz-mobile/blob/HEAD/android/gradle/wrapper/gradle-wrapper.properties)
  - [`.github/workflows/ci.yml`](https://github.com/block/buzz-mobile/blob/HEAD/.github/workflows/ci.yml)
  - [`Justfile`](https://github.com/block/buzz-mobile/blob/HEAD/Justfile)
- **Environment & build caveats:**
  - **Hermit shim:** CI installs Flutter, `just`, and `cmake` via Hermit
    (`./bin/hermit`). Invoke `"$FLUTTER_BIN"` directly rather than running
    `just mobile-build-android` with an activated Hermit shell, otherwise the
    build uses Hermit's pinned Flutter instead of your local checkout. Ensure
    `cmake` is available on `PATH` (for example, `$ANDROID_HOME/cmake/<ver>/bin`
    if installed via the Android SDK).
  - **AGP / Gradle / Kotlin floor on newer Flutter SDKs:** Because this app
    tracks an older stable Flutter and Gradle 8 / AGP 8 line, testing against
    Flutter 3.50+ (which enforces Gradle 9.3.1+ and AGP 9.1.1+) fails the
    dependency version checker unmodified; Mode 2 dry-runs require upgrading
    Gradle, AGP, and Kotlin, migrating `kotlinOptions` to `compilerOptions`,
    and enabling `buildFeatures { resValues = true }` for AGP 9+.
  - **JDK ceiling:** Check `.github/workflows/ci.yml` for the pinned JDK major
    version before running Gradle; older Gradle lines reject newer host JDKs
    (CI currently pins JDK 17).
  - **Firebase env vars:** All `BUZZ_FIREBASE_*` variables are optional. Leave
    all of them unset for diagnostic builds; setting only a subset intentionally
    fails Gradle configuration.
  - **Worktree overrides:** `android/worktree.properties` is optional and
    gitignored; leave it absent for standard diagnostic builds (and delete it
    during cleanup if generated).
  - **Unsigned release builds:** `assembleRelease` and `bundleRelease` throw a
    `GradleException` if upload keystore credentials are missing unless
    `BUZZ_ANDROID_RELEASE_SIGNING=external` is exported (with all
    `BUZZ_ANDROID_UPLOAD_*` variables unset).
- **Android verification commands** (with `FLUTTER_BIN` pointing at the local
  `<flutter_repo>/bin/flutter`, a compatible resolved Flutter JDK checked via
  `"$FLUTTER_BIN" config --machine`, and `JAVA_HOME` matching CI for direct
  `./gradlew` runs):
  ```bash
  "$FLUTTER_BIN" pub get
  "$FLUTTER_BIN" build apk --debug --no-pub
  (cd android && ./gradlew :app:testDebugUnitTest --console=plain)
  ```
  Optional unsigned release check (for shrinking, split, signing, or release
  wiring changes):
  ```bash
  BUZZ_ANDROID_RELEASE_SIGNING=external "$FLUTTER_BIN" build apk --release --no-pub
  ```

## 2. `zulip/zulip-flutter`

- **Repository:** [zulip/zulip-flutter](https://github.com/zulip/zulip-flutter)
  (default branch `main`, `Apache-2.0`)
- **Coverage profile:** Tracks Flutter's `main` channel closely on the
  leading-edge AGP / Gradle / Kotlin line without applying `kotlin-android` in
  `android/app/build.gradle.kts`, while keeping `android.builtInKotlin=false`
  and `android.newDsl=false` opt-out flags (each linked to its upstream Flutter
  tracking issue in `android/gradle.properties`). Exercises strict Android Lint
  (`checkAllWarnings = true`, `warningsAsErrors = true`, lint baseline), a local
  Pigeon plugin (`packages/zulip_plugin`), Patrol instrumentation runner wiring,
  explicit `local.properties` reads for `flutter.versionCode` and
  `flutter.versionName`, and both release APK and App Bundle builds.
- **Authoritative build files:**
  - [`pubspec.yaml`](https://github.com/zulip/zulip-flutter/blob/HEAD/pubspec.yaml)
  - [`android/settings.gradle.kts`](https://github.com/zulip/zulip-flutter/blob/HEAD/android/settings.gradle.kts)
  - [`android/app/build.gradle.kts`](https://github.com/zulip/zulip-flutter/blob/HEAD/android/app/build.gradle.kts)
  - [`android/gradle.properties`](https://github.com/zulip/zulip-flutter/blob/HEAD/android/gradle.properties)
  - [`android/gradle/wrapper/gradle-wrapper.properties`](https://github.com/zulip/zulip-flutter/blob/HEAD/android/gradle/wrapper/gradle-wrapper.properties)
  - [`.github/workflows/ci.yml`](https://github.com/zulip/zulip-flutter/blob/HEAD/.github/workflows/ci.yml)
  - [`tools/check`](https://github.com/zulip/zulip-flutter/blob/HEAD/tools/check)
  - [`tools/gradle`](https://github.com/zulip/zulip-flutter/blob/HEAD/tools/gradle)
  - [`tools/customer-testing/setup.sh`](https://github.com/zulip/zulip-flutter/blob/HEAD/tools/customer-testing/setup.sh)
- **Environment & build caveats:**
  - **JDK pin:** Check `.github/workflows/ci.yml` for the Android job's JDK
    major version (CI currently pins JDK 17).
  - **`tools/check` scoping and `PATH`:** `tools/check` invokes bare `flutter`
    from `PATH`, and `tools/check android` exits early unless `--all` is passed
    (otherwise it runs only when files under `android/` differ from upstream
    `main`). Prepend `"$FLUTTER_DIR/bin"` to `PATH` only for the command.
  - **Wrapper generation before lint:** The `android` suite runs
    `flutter build apk --config-only` first so `android/gradlew` exists before
    `tools/gradle -q :app:lint`.
  - **Release signing:** Omitting `-Psigned` signs release APK and App Bundle
    outputs with the debug keystore automatically, so no signing credentials
    are needed.
  - **Relationship to `flutter/tests`:** Its `tools/customer-testing/setup.sh`
    entry exists only for Dart `flutter test` coverage (not Android Gradle
    builds or lint).
- **Android verification commands** (with `FLUTTER_DIR` pointing at the local
  `flutter/flutter` root, a compatible resolved Flutter JDK checked via
  `"$FLUTTER_DIR/bin/flutter" config --machine`, and `JAVA_HOME` matching CI
  for direct `tools/gradle` invocations inside `tools/check`):
  Full CI Android lane (`--config-only`, `:app:lint`, release APK, release AAB):
  ```bash
  PATH="$FLUTTER_DIR/bin:$PATH" "$FLUTTER_DIR/bin/flutter" pub get
  PATH="$FLUTTER_DIR/bin:$PATH" TERM=dumb tools/check --all --output ci android
  ```
  Faster debug APK iteration:
  ```bash
  "$FLUTTER_DIR/bin/flutter" pub get
  "$FLUTTER_DIR/bin/flutter" build apk --debug --no-pub
  ```

## Criteria for Adding Apps

When expanding this catalog, prefer repositories that are:

1. Public, actively maintained, and OSI-licensed.
2. Buildable locally for Android without private credentials (or with a
   documented unsigned-release toggle in the repo's Gradle config).
3. Additive in Android build-surface coverage — for example, Groovy Gradle DSL,
   product flavors, add-to-app modules, enabled AGP built-in Kotlin / new DSL,
   or R8 full-mode configurations.
