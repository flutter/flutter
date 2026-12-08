---
name: check-downstream-android-apps
description: >
  Validates local flutter/flutter Android changes (Flutter Gradle Plugin,
  flutter_tools Android build logic, AGP/Gradle/Kotlin/NDK/SDK constraints, or
  Android embedding changes) against curated open-source downstream Flutter
  Android apps, and optionally dry-runs documented migration guides locally.
  Use whenever assessing Android breaking changes or backward compatibility
  during PR development, testing Gradle build/lint/release behavior on real
  production apps, or verifying Android migration documentation before shipping.
  Do NOT use for Flutter's in-repo tests or flutter/tests Dart-only customer
  testing suites.
---

# Check Downstream Android Apps

Build and verify curated external open-source Flutter Android apps against a
local `flutter/flutter` checkout. This complements Flutter's `customer_testing`
suite (`flutter/tests`), which runs Dart `flutter test` suites rather than full
Android Gradle APK, App Bundle, and lint builds.

## Safety & External Repository Boundaries

- **Trusted target list only:** Gradle tasks and repository wrapper scripts
  execute arbitrary code. Clone and run builds only for repositories listed in
  [known_apps.md](references/known_apps.md) or explicitly named by the user,
  and inspect unfamiliar wrapper scripts before running them.
- **Clone outside `flutter/flutter`:** Keep downstream app checkouts in a
  sibling directory or scratch workspace outside the Flutter repository tree so
  tooling discovery and git status stay isolated.
- **No external mutations by default:** Do not push branches, file issues, or
  open pull requests on external third-party repositories unless the user
  explicitly requests it.

## Operating Modes

- **Mode 1: Diagnostic PR Check (Default — No Downstream Commits)**
  Point each target app at the local `flutter/flutter` checkout, run its
  Android verification entry point, isolate regressions against an unmodified
  base Flutter checkout when needed, and restore every tracked and gitignored
  edit inside the app directory (including `android/local.properties` and
  `pubspec.lock`).
- **Mode 2: Migration Dry-Run (Only When Explicitly Requested — Local Only)**
  For an intentional breaking change with migration docs (such as AGP flag
  defaults, Gradle/Kotlin/NDK floor bumps, or removed DSL hooks), apply the
  documented migration steps strictly as written inside the local app checkout
  to verify completeness. Report any missing or ambiguous step against the
  Flutter PR or migration doc rather than silently inventing workarounds. Keep
  changes local unless the user separately asks to prepare an external report
  or PR.

---

## 1. Prepare the Local `flutter/flutter` Checkout

1. Record the branch and head commit (`git status`, `git rev-parse HEAD`) and
   confirm the working tree contains the intended change.
2. Save the absolute SDK paths:
   ```bash
   FLUTTER_DIR="$(git rev-parse --show-toplevel)"
   FLUTTER_BIN="$FLUTTER_DIR/bin/flutter"
   "$FLUTTER_BIN" --version
   ```
   Confirm the version output matches your local branch and SHA.
3. **Tooling changes:** `bin/flutter` caches a compiled `flutter_tools` snapshot
   keyed on `git rev-parse HEAD` (and `pubspec.yaml` newer than `pubspec.lock`),
   so uncommitted edits to `flutter_tools` Dart sources do **not** auto-rebuild
   the snapshot. After any uncommitted `flutter_tools` Dart edit (including
   during Pathway A fix-and-retest loops), rebuild with
   [rebuilding-flutter-tool](../../../../skills/rebuilding-flutter-tool/SKILL.md)
   (or invoke `bin/flutter-dev`) before running downstream checks. Edits to the
   Flutter Gradle Plugin recompile automatically through Gradle `includeBuild`.
4. **Engine or Android embedding changes:** `bin/flutter` runs against
   pre-built engine artifacts unless local engine flags are supplied. If the
   change edits engine Java, Kotlin, JNI, or C++ sources, pass
   `--local-engine-src-path`, `--local-engine`, and `--local-engine-host` to
   every `flutter build` command (if no matching Android engine build exists,
   stop and tell the user before running misleading builds against a cached
   upstream engine).

---

## 2. Locate or Clone Downstream Apps

1. Read [known_apps.md](references/known_apps.md) for the curated app list,
   live `blob/HEAD` build-file links, JDK expectations, and verification
   commands. Read each app's actual build files and CI workflow after checking
   it out rather than assuming version pins or flags have not moved.
2. **Locate existing checkouts first:** Check sibling directories beside the
   Flutter checkout (depth-limited, for example
   `find .. -maxdepth 2 -name pubspec.yaml`). Never run unbounded filesystem
   sweeps from `/`.
3. **Clone missing apps only with a clear destination:** If a requested app is
   not checked out locally, ask the user where to place external clones (or use
   the directory they already specified) and clone outside `flutter/flutter`
   with `git clone --depth=1 <repo_url> <dest>`.
4. **Pre-flight backup on reused checkouts:**
   - Run `git status` and confirm there is no unrelated work in progress.
   - Stay on the app's default branch (fast-forwarding when clean unless the
     user asked to test a pinned SHA) and record `git rev-parse HEAD`.
   - Check whether `android/local.properties` exists; if it does, copy it to a
     temporary path outside the app repo before running `flutter pub get`.
     Because `android/local.properties` is gitignored, `git restore .` will not
     revert it.

---

## 3. Resolve Dependencies & Toolchain Without Global Side Effects

1. **Bypass repo-local Flutter shims:** Real apps often pin Flutter via Hermit
   (`./bin/flutter`), FVM, Nix (`shell.nix`), `mise`, or `asdf`. Always invoke
   `"$FLUTTER_BIN"` directly instead of a version-manager shim. When running a
   repository wrapper script that invokes bare `flutter` from `PATH`, prepend
   `"$FLUTTER_DIR/bin"` only for that command and confirm `which flutter`
   resolves to `"$FLUTTER_BIN"`.
2. **Avoid inherited git env leaks:** If running inside a hook or automation
   wrapper, run `unset GIT_DIR GIT_WORK_TREE` before invoking Flutter or Gradle
   so commands target the app checkout rather than `flutter/flutter`.
3. **Verify and scope the JDK without changing global config:** Check the app's
   Gradle wrapper distribution and Android CI job for its supported JDK major
   version (older Gradle releases fail on newer host JDKs). Flutter resolves its
   Gradle JDK in order: `config.jdk-dir` > Android Studio's bundled JBR >
   `JAVA_HOME` > `PATH`, and passes that resolved JDK to child Gradle builds
   (overriding shell `JAVA_HOME`). Inspect the effective JDK with
   `"$FLUTTER_BIN" config --machine` (or `"$FLUTTER_BIN" doctor -v`) rather
   than `config --list`, which hides Android Studio's JBR. Use command-scoped
   `JAVA_HOME` (or `-Dorg.gradle.java.home=...`) for direct `./gradlew` or
   `tools/gradle` calls (and for `flutter` only when neither `config.jdk-dir`
   nor an Android Studio JBR is resolved). Do not run `flutter config --jdk-dir`
   without asking; if the resolved machine JDK is incompatible with the target
   app's Gradle version, report it as an environment blocker or ask before
   changing the user's global Flutter config.
4. **Resolve packages and initialize `android/local.properties` (fail fast):**
   ```bash
   "$FLUTTER_BIN" pub get
   ```
   This writes `flutter.sdk` into `android/local.properties` and generates
   `.dart_tool/package_config.json` so the app's Gradle settings script
   includes the local Flutter Gradle Plugin. `sdk.dir`, `flutter.versionCode`,
   `flutter.versionName`, and `android/gradlew` are populated on the first
   `"$FLUTTER_BIN" build ...` invocation (including
   `"$FLUTTER_BIN" build apk --config-only`), so run that before invoking
   `./gradlew` or `tools/gradle` directly on a fresh clone.
   - **Never continue with `--no-pub` after a failed `pub get`:** If the app
     lacks its own `.dart_tool/package_config.json`, `flutter assemble` can
     walk up to an unrelated `.dart_tool/package_config.json` in a parent
     directory and crash with a missing package-root error.
   - If `pub get` fails only on an `environment.sdk`/`environment.flutter`
     bound or dev-only lint dependency conflict unrelated to the Android
     change, record the exact solver error and confirm before making a
     transient `pubspec.yaml` override in Mode 2.
5. **Testing `android.newDsl=true` explicitly:** On Flutter versions that still
   run `DisableNewDslMigration`, deleting `android.newDsl=false` from
   `android/gradle.properties` causes `flutter` (`Upgrading gradle.properties`)
   to silently re-append `android.newDsl=false`. Set `android.newDsl=true`
   explicitly when testing AGP's new DSL, and note that `android.newDsl=true`
   also requires `android.builtInKotlin=true` (and no `:app` or plugin
   applying `org.jetbrains.kotlin.android`).

---

## 4. Run Android Verification

1. Run the verification command documented for the app in
   [known_apps.md](references/known_apps.md) (for example, debug APK build,
   Android JVM unit tests, and Android Lint when configured).
2. Add a release APK or App Bundle check (`--release` or `appbundle`) whenever
   the Flutter change touches R8/ProGuard shrinking, resource shrinking,
   signing, ABI or density splits, multidex, deferred components, release
   build-type wiring, or native-asset stripping. Check
   [known_apps.md](references/known_apps.md) for any unsigned-release flag the
   app requires so signing guards do not look like Flutter regressions.
3. **Retry obvious transient download errors once:** If Gradle fails strictly
   on a network or SDK component fetch error (`Could not resolve`,
   `Could not GET`, `InstallFailedException`), retry the failing command once
   before treating it as a product failure.
4. When a failure persists and output is truncated, re-run only the failing
   task with `--stacktrace` (or `"$FLUTTER_BIN" build ... --verbose`) to
   capture the root cause.

---

## 5. Diagnose Failures & Decide Next Steps

Do not assume every downstream failure is caused by the branch under test.

1. Classify the failure:
   - **Flutter regression:** Stack trace originates in Flutter Gradle Plugin
     wiring, tool code generation, template/constraint rules, or engine
     artifacts.
   - **Environment / SDK blocker:** Unsupported JDK, missing Android
     SDK/NDK/CMake component, or offline artifact download failure.
   - **App-side drift:** Pre-existing lint failure, incompatible `pubspec.yaml`
     SDK constraint, or broken upstream `main` commit.
2. **Confirm attribution against an unmodified base when uncertain:** Re-run
   the same failing command at the exact same app commit SHA using a clean
   merge-base or `master` checkout of `flutter/flutter` (in a separate worktree
   so the branch under test stays untouched).
3. Present the diagnosis to the user and pick a pathway:
   - **Pathway A — Fix or add a compatibility shim in `flutter/flutter`:**
     When the break is unintended or affects supported Gradle/plugin setups,
     fix it in `flutter/flutter`, add a focused in-repo regression test, and
     re-run the failing app build.
   - **Pathway B — Accept the breaking change and tighten migration docs
     (Mode 2):** Dry-run the written migration guide in the local app checkout,
     record every missing or unclear step against the Flutter PR or migration
     doc, and re-verify.
   - **Pathway C — Share a minimal repro downstream:** When the app relies on
     undocumented internal plugin tasks or removed upstream Gradle behavior,
     draft a concise diagnostic note locally (app SHA, Flutter SHA, exact
     command, failing output, and minimal workaround) and wait for explicit
     user approval before contacting maintainers or opening any external issue
     or PR.

---

## 6. Clean Up & Report

1. Restore every downstream checkout after Mode 1 (and after Mode 2 unless the
   user explicitly asks to keep local edits for inspection):
   - Revert tracked modifications (`git restore .`).
   - Restore the backed-up `android/local.properties` if one existed before
     step 3; otherwise remove the generated `android/local.properties`, any
     untracked `android/build/` output or crash logs (`flutter_*.log`), and any
     override file created during the check.
   - Run `git status --short` to confirm no stray modifications remain.
2. Summarize results in one compact table with columns:
   `App | App SHA | Flutter SHA | JDK | Commands | Status | Notes / Cleanup`
   Use clear statuses: `PASS`, `FAIL (regression)`, `FAIL (pre-existing)`, or
   `BLOCKED (env/pub)`. Include exact error excerpts for non-passing apps, any
   migration-doc gaps observed in Mode 2, and confirmation that each checkout
   was restored.
