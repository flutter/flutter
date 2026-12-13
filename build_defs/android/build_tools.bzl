# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""What `flutter build apk` needs of the build and the machine, for the tests that run it.

flutter_tools' Android integration tests (test/integration.shard's
android_*, gradle_*, flutter_build_apk_* and deferred_components_* files)
run `flutter create` and `flutter build apk|appbundle|aar` through the tool
from the tests' SDK facsimile. The tool then wants:

- The Android SDK (`ANDROID_HOME`; `ANDROID_SDK_ROOT` too): the checkout's own,
  third_party/android_tools/sdk (@android_tools), with the platforms,
  build-tools and NDK the templates name -- as a writable view under the
  test's home (the SDK's entries symlinked; build-tools, cmake, ndk and
  platforms as directories of their versions' symlinks), since a build
  installs into the SDK what a project asks for and it lacks: the Flutter
  Gradle plugin runs sdkmanager for a project's NDK version
  (FlutterPluginUtils.kt's tool NDK provisioning), the Android Gradle
  plugin downloads a missing platform (android_plugin_*_mismatch_test ask
  for NDK 21 and platform 30). The runfiles' SDK is read-only in the
  sandbox; each test's installs land in its own view, from the network.
- A JDK (`JAVA_HOME`): the engine's own, @openjdk, which Gradle 9 runs on.
- The engine's Android artifacts in the facsimile's cache: gen_snapshot for
  each target CPU and AOT mode (`bin/cache/artifacts/engine/android-<cpu>-<mode>/linux-x64`,
  what `flutter precache --android` downloads) and the embedding as the
  Maven artifacts the Gradle plugin resolves --
  `io.flutter:flutter_embedding_<mode>` and `io.flutter:<abi>_<mode>` at
  version `1.0.0-<engine.stamp>`, from `$FLUTTER_STORAGE_BASE_URL/download.flutter.io`.
  The facsimile's engine.stamp is the engine's revision (bin/internal's
  versioned set, @engine_version: the facsimile that carries the engine's
  directories), which is what the build names its jars and poms by, so
  `engine_maven_repository` lays them under `1.0.0-<revision>` (or under
  another version a facsimile with another stamp asks for: `version`), and
  `android_build_tools` exports `FLUTTER_STORAGE_BASE_URL` as a `file:` URL
  to that directory: Gradle reads Maven repositories from `file:` URLs as
  from https ones.
  `android_engine_artifacts` declares the builds of all of it -- the
  engine for three CPUs in three modes, through in_configuration -- the
  first time, hours; cached afterwards.
- The network. The Android Gradle plugin, Kotlin and the libraries an app
  depends on come from Google's and Maven Central's repositories at build
  time, and the Gradle wrapper fetches its distribution; nothing of that is
  in the checkout, and a pinned mirror of it would be a gigabyte the Java
  tests' Maven lock (build_defs/java) is not. So these tests keep network
  access (`network = True`, no `block-network`), by design: they
  are the one part of the test suite that reaches the network for its
  build inputs, and their timing and reliability depend on it.
- A Gradle home (`GRADLE_USER_HOME`). By default each test's own, under
  its home directory and empty when the test starts: the first build of
  every test fetches Gradle's distribution and the libraries, unpacks and
  generates what Gradle keeps of itself, and compiles the build scripts
  again. With `--//build_defs/android:gradle_home=<directory>` the tests
  share that directory instead, as the builds of a machine share
  `~/.gradle` -- Gradle locks its caches between processes -- and only the
  first build to need a thing pays for it. The directory is outside the
  sandboxes, so the command line makes it writable there as well:

      bazel test --//build_defs/android:gradle_home=/a/directory \
          --sandbox_writable_path=/a/directory ...

  (dev/bots does, under its Bazel home: BazelShard.shareGradleHome). The
  directory's name is in the tests' launchers, so a result of theirs is
  cached for a directory of that name -- which a bot's tasks all have, the
  task's temporary directory being at one path on every bot. Two things
  stay each test's own in a shared home. Its daemons: a test's processes
  end with it, and a client must not be handed the daemon of another
  test's sandbox, so the registry of daemons is under the test's home
  (`org.gradle.daemon.registry.base`, through `JAVA_OPTS`, which gradlew
  passes to the client). And `user.home` in the daemon (the comments
  below): a shared `gradle.properties` cannot name a home per test, so an
  init script of the shared home sets the property from each build's
  `HOME`.

    android_engine_artifacts(name = "android_engine")   # in //engine/src/flutter/build/archives
    android_build_tools(name = "android_build_tools", maven = "//engine/src/flutter/build/archives:android_engine_maven")
    dart_package_tests(..., tools = [":android_build_tools"], network = True)

Two of the tool's test directories are about versions the checkout does not
have: test/android_java17_integration.shard builds with a JDK 17, and
test/android_preview_integration.shard against a preview SDK
(`compileSdk { version = preview("Baklava") }`). Their shards' builders name
both as dependencies (.ci.yaml: `open_jdk`, `android_sdk`), and the recipe
puts them in the task's environment. `android_host_build_tools` is
`android_build_tools` over that: the SDK's view is laid over the machine's
ANDROID_HOME (or ANDROID_SDK_ROOT), JAVA_HOME stays the machine's, and the
launcher stops with what is missing when the test was not handed them
(`--test_env=JAVA_HOME --test_env=ANDROID_HOME`). The versions stay where
they are bumped, in .ci.yaml; nothing of the two is an input of the test,
so its target is `external` -- run every time, as its shard runs it.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@engine_version//:version.bzl", "ENGINE_VERSION")
load("//build_defs/config:configuration.bzl", "in_configuration")
load("//build_defs/dart:dart_test.bzl", "ToolEnvironmentInfo")
load("//build_defs/dist:local_engine.bzl", "bundle_directory")

_ANDROID = "//engine/src/flutter/shell/platform/android"
_PLATFORMS = "//engine/src/flutter/build/bazel/toolchains"

# The target CPUs `flutter build apk` builds for by default (android-arm,
# android-arm64, android-x64), their platforms and their ABIs' Maven names.
CPUS = {
    "arm": struct(platform = _PLATFORMS + ":android_arm", abi = "armeabi_v7a"),
    "arm64": struct(platform = _PLATFORMS + ":android_arm64", abi = "arm64_v8a"),
    "x64": struct(platform = _PLATFORMS + ":android_x64", abi = "x86_64"),
}

MODES = ["debug", "profile", "release"]

def _repository_root(file):
    """The runfiles path of the repository a file of another repository lies in (../<repository>)."""
    path = file.short_path
    if not path.startswith("../"):
        fail("%s is this repository's; a repository root was wanted" % path)
    return "/".join(path.split("/", 2)[:2])

def _engine_maven_repository_impl(ctx):
    out = ctx.actions.declare_directory(ctx.label.name)
    args = ctx.actions.args()
    args.add(ctx.file._script)
    args.add("--output", out.path)
    args.add("--engine-version", ENGINE_VERSION)
    args.add("--version", ctx.attr.version)
    args.add_all(ctx.files.srcs)
    ctx.actions.run(
        executable = ctx.executable._python,
        arguments = [args],
        inputs = depset([ctx.file._script] + ctx.files.srcs, transitive = [ctx.attr._python_runtime[DefaultInfo].files]),
        outputs = [out],
        env = {"PYTHONDONTWRITEBYTECODE": "1"},
        mnemonic = "EngineMavenRepository",
        progress_message = "Laying the engine's Maven repository %s" % ctx.label,
    )
    return [DefaultInfo(files = depset([out]))]

engine_maven_repository = rule(
    implementation = _engine_maven_repository_impl,
    doc = "The Android embedding's Maven artifacts (jars and poms of the build) as a Maven repository under " +
          "download.flutter.io/, at the version the facsimile's engine.stamp asks for: the engine's revision, " +
          "which the build names them by, unless `version` says otherwise.",
    attrs = {
        "srcs": attr.label_list(
            allow_files = [".jar", ".pom"],
            doc = "The build's embedding and ABI jars (shell/platform/android's embedding_jars, abi_jars) and " +
                  "poms (pom_embedding, pom_libflutter), each mode's and CPU's through in_configuration.",
        ),
        "version": attr.string(
            default = ENGINE_VERSION,
            doc = "What follows `1.0.0-` in the artifacts' version: the facsimile's engine.stamp -- the engine's " +
                  "revision (bin/internal's versioned stamps, the default) or a facsimile's fixed word.",
        ),
        "_script": attr.label(default = "//build_defs/android:engine_maven.py", allow_single_file = True),
        "_python": attr.label(
            default = "@cpython3//:bin/python3",
            executable = True,
            cfg = "exec",
            allow_single_file = True,
        ),
        "_python_runtime": attr.label(default = "@cpython3//:runtime"),
    },
)

def android_engine_artifacts(name, cpus = CPUS, modes = MODES, target_compatible_with = None):
    """The engine's Android artifacts for the tests' SDK facsimile: gen_snapshot per CPU and AOT mode, the embedding as a Maven repository.

    Declares, for each CPU and mode, the embedding's and the ABI's jars and
    poms built under that configuration (in_configuration with the CPU's
    platform, the mode, `-c opt`, full LTO in profile and release, and
    --no-stripped: the Android builders' configurations,
    android_<mode>_<cpu>), gathered as `<name>_maven`; and for each CPU and
    AOT mode (profile, release) gen_snapshot's archive laid as a directory,
    `<name>_<cpu>_<mode>_gen_snapshot`, for the cache's
    `artifacts/engine/android-<cpu>-<mode>/linux-x64`.

    Args:
      name: the prefix of every target.
      cpus: the CPUs (CPUS).
      modes: the runtime modes (MODES).
      target_compatible_with: the constraints every target is compatible with,
        if any (the Linux host's: the JDK overlay knows no macOS bundle layout yet).
    """
    maven = []
    compatibility = {"target_compatible_with": target_compatible_with} if target_compatible_with else {}
    for cpu, spec in cpus.items():
        for mode in modes:
            prefix = "%s_%s_%s" % (name, cpu, mode)
            targets = {"abi_jars": "abi_jars", "pom_libflutter": "pom_libflutter"}
            if cpu == "arm64":
                # The embedding (one jar and pom per mode, the same for every
                # CPU) from one CPU's build.
                targets |= {"embedding_jars": "embedding_jars", "pom_embedding": "pom_embedding"}

            # The Android builders' configuration of the mode
            # (ci/builders/configs.bazelrc's android_<mode>_<cpu>): -c opt
            # in debug too, LTO in profile and release (full LTO: the
            # Android builders pass no --thin-lto), and --no-stripped
            # throughout -- the jar carries the unstripped libflutter.so,
            # whose symbols an app's build extracts into its bundle and
            # strips itself (the tool checks a release bundle for them).
            configuration = dict(
                compilation_mode = "opt",
                lto = "false" if mode == "debug" else "true",
                platform = spec.platform,
                runtime_mode = mode,
                stripped = "false",
                thin_lto = "false",
                **compatibility
            )
            for suffix, target in targets.items():
                in_configuration(
                    name = prefix + "_" + suffix,
                    target = _ANDROID + ":" + target,
                    **configuration
                )
                maven.append(":%s_%s" % (prefix, suffix))
            if mode != "debug":
                in_configuration(
                    name = prefix + "_gen_snapshot_zip",
                    target = _ANDROID + ":gen_snapshot",
                    **configuration
                )
                bundle_directory(
                    name = prefix + "_gen_snapshot",
                    bundles = [":" + prefix + "_gen_snapshot_zip"],
                    **compatibility
                )
    engine_maven_repository(
        name = name + "_maven",
        srcs = maven,
        **compatibility
    )

def _build_tools(ctx, sdk_source, files, values, checks):
    """The providers of android_build_tools and android_host_build_tools.

    Args:
      ctx: the rule's context (its `maven` and `_gradle_home`).
      sdk_source: the SDK the writable view is laid over, as the launcher's
        shell names it.
      files: the runfiles besides the Maven repository.
      values: the variables exported before the common ones, in order.
      checks: shell lines run before the view is laid.

    Returns:
      DefaultInfo and ToolEnvironmentInfo.
    """
    maven = ctx.file.maven
    values = dict(values)
    if maven != None:
        # The Gradle plugin's Maven repository for the embedding:
        # `$FLUTTER_STORAGE_BASE_URL/download.flutter.io` (FlutterPlugin.kt),
        # the directory engine_maven_repository lays. Without one (the
        # prebuilt engine: bin/cache's, published), the plugin fetches the
        # embedding of the facsimile's engine.stamp and engine.realm from the
        # storage, as a developer's build does; the shard has the network.
        values["FLUTTER_STORAGE_BASE_URL"] = "file://$root/" + maven.short_path

    # The Gradle home: the test's own, or the one the tests share (the
    # file's docstring).
    gradle_home = ctx.attr._gradle_home[BuildSettingInfo].value
    if gradle_home and not gradle_home.startswith("/"):
        fail("//build_defs/android:gradle_home names a directory by its absolute path, not \"%s\"" % gradle_home)
    if gradle_home:
        gradle_setup = [
            # In a shared Gradle home gradle.properties is every test's, so
            # an init script sets `user.home` from the build's own HOME (a
            # daemon takes each build's environment from its client) -- the
            # same line whoever writes it, written beside and moved into
            # place -- and the daemons register under the test's home, not
            # the shared one. (The option is quoted inside the value:
            # gradlew splits it as a shell does, and a home's path may hold
            # a space.)
            "mkdir -p \"$GRADLE_USER_HOME/init.d\"",
            "export JAVA_OPTS=\"\\\"-Dorg.gradle.daemon.registry.base=$HOME/gradle-daemon\\\"${JAVA_OPTS:+ $JAVA_OPTS}\"",
            "gradle_init_script=\"$(mktemp \"$GRADLE_USER_HOME/init.d/user_home.XXXXXX\")\"",
            "printf '%s\\n' \"if (System.getenv('HOME')) { System.setProperty('user.home', System.getenv('HOME')) }\" > \"$gradle_init_script\"",
            "mv -f \"$gradle_init_script\" \"$GRADLE_USER_HOME/init.d/user_home.gradle\"",
        ]
    else:
        gradle_setup = [
            "mkdir -p \"$GRADLE_USER_HOME\" && printf 'systemProp.user.home=%s\\n' \"$HOME\" > \"$GRADLE_USER_HOME/gradle.properties\"",
        ]
    return [
        DefaultInfo(
            runfiles = ctx.runfiles(files = files + ([maven] if maven != None else [])),
        ),
        ToolEnvironmentInfo(
            directories = {},
            values = values | {
                # The SDK's writable view, laid by the setup lines below --
                # under both of its names. The older one is still read: the
                # Android Gradle plugin stops a build whose project does not
                # name the SDK itself (a module's AAR build) when the two
                # variables name different directories, and a bot's own
                # ANDROID_SDK_ROOT reaches the tests (dev/bots passes the
                # host's three variables, for the tool's validator tests).
                "ANDROID_HOME": "$HOME/android-sdk",
                "ANDROID_SDK_ROOT": "$HOME/android-sdk",
                # A JVM takes `user.home` from the password database, not
                # from $HOME, and the Gradle wrapper (its distributions, the
                # dependency cache, the daemon) and the Android tools (the
                # debug keystore, analytics settings) default to directories
                # under it: the invoking user's real home, read-only in the
                # sandbox -- the wrapper dies at once on its lock file --
                # and shared between tests outside it. Both read these
                # variables first; under the test's own home, as the rest --
                # or, for Gradle's, the home the tests share.
                "GRADLE_USER_HOME": gradle_home or "$HOME/.gradle",
                "ANDROID_USER_HOME": "$HOME/.android",
            },
            setup = checks + [
                # ... and what reads `user.home` itself inside the Gradle
                # daemon -- the Kotlin daemon's run files (~/.kotlin/daemon
                # with the Kotlin the app templates name on 2026-12-09), the
                # Android tools' analytics on some paths -- gets the test's
                # home too, through a
                # property of the Gradle home that every build of the test
                # applies to the daemon's JVM (gradle.properties'
                # `systemProp.` entries), or through an init script where
                # the Gradle home is shared (gradle_setup, above).
            ] + gradle_setup + [
                # The SDK's writable view (see the file's docstring): what a
                # build installs lands beside the symlinks.
                "android_sdk_source=\"" + sdk_source + "\"",
                "mkdir -p \"$ANDROID_HOME\"",
                "for android_sdk_entry in \"$android_sdk_source\"/*; do",
                "  android_sdk_name=\"$(basename \"$android_sdk_entry\")\"",
                "  case \"$android_sdk_name\" in",
                "    build-tools|cmake|ndk|platforms)",
                "      mkdir -p \"$ANDROID_HOME/$android_sdk_name\"",
                "      for android_sdk_version in \"$android_sdk_entry\"/*; do ln -s \"$android_sdk_version\" \"$ANDROID_HOME/$android_sdk_name/$(basename \"$android_sdk_version\")\"; done;;",
                "    *) ln -s \"$android_sdk_entry\" \"$ANDROID_HOME/$android_sdk_name\";;",
                "  esac",
                "done",
            ],
        ),
    ]

def _android_build_tools_impl(ctx):
    return _build_tools(
        ctx,
        sdk_source = "$root/" + ctx.file.sdk.short_path,
        files = [ctx.file.sdk] + ctx.files.java_home,
        values = {"JAVA_HOME": "$root/" + _repository_root(ctx.files.java_home[0])},
        checks = [],
    )

def _android_host_build_tools_impl(ctx):
    name = "//%s:%s" % (ctx.label.package, ctx.label.name)
    return _build_tools(
        ctx,
        # The machine's SDK, read before the view's names replace it.
        sdk_source = "$ANDROID_HOST_SDK",
        files = [],
        values = {"ANDROID_HOST_SDK": "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"},
        checks = [
            "if [ -z \"${JAVA_HOME:-}\" ] || [ ! -x \"$JAVA_HOME/bin/java\" ]; then",
            "  echo \"" + name + ": JAVA_HOME names no JDK ('${JAVA_HOME:-}'): the test builds with the machine's; hand it on with --test_env=JAVA_HOME\" >&2",
            "  exit 1",
            "fi",
            "if [ -z \"$ANDROID_HOST_SDK\" ] || [ ! -d \"$ANDROID_HOST_SDK/platforms\" ]; then",
            "  echo \"" + name + ": neither ANDROID_HOME nor ANDROID_SDK_ROOT names an Android SDK ('$ANDROID_HOST_SDK'): the test builds with the machine's; hand it on with --test_env=ANDROID_HOME\" >&2",
            "  exit 1",
            "fi",
        ],
    )

android_build_tools = rule(
    implementation = _android_build_tools_impl,
    doc = "The environment of a test that runs `flutter build apk`: ANDROID_HOME (and ANDROID_SDK_ROOT) at a writable " +
          "view of the checkout's SDK, JAVA_HOME at the engine's JDK, FLUTTER_STORAGE_BASE_URL at the build's embedding (a file: URL) when " +
          "there is one, GRADLE_USER_HOME and ANDROID_USER_HOME under the test's home (GRADLE_USER_HOME at the " +
          "directory //build_defs/android:gradle_home names, when the tests share one); for dart_test's `tools`.",
    attrs = {
        "sdk": attr.label(
            default = "@android_tools//:android_sdk",
            allow_single_file = True,
            doc = "The Android SDK, one directory.",
        ),
        "java_home": attr.label_list(
            default = ["@openjdk//:home"],
            allow_files = True,
            doc = "The JDK's files; JAVA_HOME is their repository's root.",
        ),
        "maven": attr.label(
            allow_single_file = True,
            doc = "The engine's Maven repository (engine_maven_repository), one directory holding download.flutter.io/; " +
                  "none for the prebuilt engine, whose embedding the Gradle plugin fetches from the storage.",
        ),
        "_gradle_home": attr.label(default = "//build_defs/android:gradle_home"),
    },
)

android_host_build_tools = rule(
    implementation = _android_host_build_tools_impl,
    doc = "android_build_tools over the machine's own Android SDK and JDK, for the tests that are about a version the checkout " +
          "does not have (a JDK 17, a preview SDK): ANDROID_HOME, or ANDROID_SDK_ROOT, and JAVA_HOME of the test's environment, " +
          "which the command line hands on (`--test_env=JAVA_HOME --test_env=ANDROID_HOME`; dev/bots does). The SDK is seen " +
          "through the same writable view, and the rest is android_build_tools'. Nothing of the two is an input: such a test's " +
          "result says nothing about another machine, and its target says so (`external`).",
    attrs = {
        "maven": attr.label(
            allow_single_file = True,
            doc = "The engine's Maven repository (engine_maven_repository); none for the prebuilt engine.",
        ),
        "_gradle_home": attr.label(default = "//build_defs/android:gradle_home"),
    },
)
