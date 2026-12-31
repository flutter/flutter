// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_core/flutter_tools_core.dart' show ArtifactDependency;

import '../base/common.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../cache.dart';
import '../experimental/extension_artifact_manager.dart';
import '../features.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart' show FlutterGlobalOptions;

/// The flutter precache command allows downloading of cache artifacts without
/// the use of device/artifact autodetection.
class PrecacheCommand extends FlutterCommand<FlutterCommandContext> {
  PrecacheCommand({
    required super.context,
    this._extensionArtifactManager,
    super.verboseHelp = false,
  }) {
    argParser.addFlag(
      'all-platforms',
      abbr: 'a',
      negatable: false,
      help: 'Precache artifacts for all host platforms.',
      aliases: const <String>['all'],
    );
    argParser.addFlag(
      'force',
      abbr: 'f',
      negatable: false,
      help: 'Force re-downloading of artifacts.',
    );
    argParser.addFlag(
      'android',
      help: 'Precache artifacts for Android development.',
      hide: !verboseHelp,
    );
    argParser.addFlag(
      'android_gen_snapshot',
      help: 'Precache gen_snapshot for Android development.',
      hide: !verboseHelp,
    );
    argParser.addFlag(
      'android_maven',
      help: 'Precache Gradle dependencies for Android development.',
      hide: !verboseHelp,
    );
    argParser.addFlag(
      'android_internal_build',
      help: 'Precache dependencies for internal Android development.',
      hide: !verboseHelp,
    );
    argParser.addFlag('ios', help: 'Precache artifacts for iOS development.');
    argParser.addFlag('web', help: 'Precache artifacts for web development.');
    argParser.addFlag('linux', help: 'Precache artifacts for Linux desktop development.');
    argParser.addFlag('windows', help: 'Precache artifacts for Windows desktop development.');
    argParser.addFlag('macos', help: 'Precache artifacts for macOS desktop development.');
    argParser.addFlag('fuchsia', help: 'Precache artifacts for Fuchsia development.');
    argParser.addFlag(
      'universal',
      defaultsTo: true,
      help: 'Precache artifacts required for any development platform.',
    );
    argParser.addFlag(
      'informative',
      defaultsTo: true,
      help: 'Precache engine_stamp.json.',
      negatable: false,
      hide: !verboseHelp,
    );
    argParser.addFlag(
      'flutter_runner',
      help: 'Precache the flutter runner artifacts.',
      hide: !verboseHelp,
    );
    argParser.addFlag(
      'use-unsigned-mac-binaries',
      help: 'Precache the unsigned macOS binaries when available.',
      hide: !verboseHelp,
    );
    argParser.addOption(
      'host-arch',
      allowed: const <String>['x64', 'arm64'],
      help: 'Override the architecture of host artifacts to precache.',
      hide: !verboseHelp,
    );
    final bool hideExtensionOptions = !verboseHelp && !context.featureFlags.isToolExtensionsEnabled;
    argParser.addFlag(
      'extension-artifacts',
      help: 'Precache artifacts for active tool extensions.',
      hide: hideExtensionOptions,
    );
    argParser.addMultiOption(
      'extension-target-platform',
      valueHelp: 'platform',
      help:
          'Precache tool extension artifacts for the specified target platform(s) '
          '(for example, "linux-arm64"). Implies --extension-artifacts.',
      hide: hideExtensionOptions,
    );
  }

  final ExtensionArtifactManager? _extensionArtifactManager;

  @override
  final name = 'precache';

  @override
  final description =
      "Populate the Flutter tool's cache of binary artifacts.\n\n"
      'If no explicit platform flags are provided, this command will download the artifacts '
      'for every platform enabled by the current host and Flutter configuration. '
      'Use "flutter config --list" to see explicit platform settings; "(Not set)" uses the '
      'default for the current host.';

  @override
  final String category = FlutterCommandCategory.sdk;

  @override
  bool get shouldUpdateCache => false;

  /// Some flags are umbrella names that expand to include multiple artifacts.
  static const _expandedArtifacts = <String, List<String>>{
    'android': <String>['android_gen_snapshot', 'android_maven', 'android_internal_build'],
  };

  /// Returns a reverse mapping of _expandedArtifacts, from child artifact name
  /// to umbrella name.
  Map<String, String> _umbrellaForArtifactMap() {
    return <String, String>{
      for (final MapEntry<String, List<String>> entry in _expandedArtifacts.entries)
        for (final String childArtifactName in entry.value) childArtifactName: entry.key,
    };
  }

  /// Returns the name of all artifacts that were explicitly chosen via flags.
  ///
  /// If an umbrella is chosen, its children will be included as well.
  Set<String> _explicitArtifactSelections() {
    final Map<String, String> umbrellaForArtifact = _umbrellaForArtifactMap();
    final selections = <String>{};
    bool explicitlySelected(String name) => boolArg(name) && argResults!.wasParsed(name);
    for (final DevelopmentArtifact artifact in DevelopmentArtifact.values) {
      final String? umbrellaName = umbrellaForArtifact[artifact.name];
      if (explicitlySelected(artifact.name) ||
          (umbrellaName != null && explicitlySelected(umbrellaName))) {
        selections.add(artifact.name);
      }
    }
    return selections;
  }

  @override
  Future<void> validateCommand() {
    _expandedArtifacts.forEach((String umbrellaName, List<String> childArtifactNames) {
      if (!argResults!.arguments.contains('--no-$umbrellaName')) {
        return;
      }
      for (final childArtifactName in childArtifactNames) {
        if (argResults!.arguments.contains('--$childArtifactName')) {
          throwToolExit('--$childArtifactName requires --$umbrellaName');
        }
      }
    });

    final bool extensionsExplicitlyDisabled =
        argResults!.wasParsed('extension-artifacts') && !boolArg('extension-artifacts');
    final List<String> rawExtensionPlatforms = stringsArg('extension-target-platform');
    if (extensionsExplicitlyDisabled && rawExtensionPlatforms.isNotEmpty) {
      throwToolExit('--extension-target-platform requires --extension-artifacts');
    }
    for (final rawPlatform in rawExtensionPlatforms) {
      final String trimmed = rawPlatform.trim();
      if (!ArtifactDependency.isValidSinglePathSegment(trimmed)) {
        throwToolExit(
          'Invalid value "$rawPlatform" for --extension-target-platform: '
          'expected a single path segment.',
        );
      }
    }

    return super.validateCommand();
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final FlutterCommandContext(
      :Cache cache,
      :FeatureFlags featureFlags,
      :Logger logger,
      :Platform platform,
    ) = context;
    final bool extensionsParsed = argResults!.wasParsed('extension-artifacts');
    final bool extensionsFlag = boolArg('extension-artifacts');
    final bool extensionsExplicitlyDisabled = extensionsParsed && !extensionsFlag;
    final globalExtensionsDisabled = globalResults?[FlutterGlobalOptions.kExtensionsFlag] == false;
    final explicitExtensionPlatforms = <String>{
      for (final String targetPlatform in stringsArg('extension-target-platform'))
        targetPlatform.trim(),
    };
    final bool explicitlyRequestedExtensions =
        (extensionsParsed && extensionsFlag) || explicitExtensionPlatforms.isNotEmpty;

    if (explicitlyRequestedExtensions && globalExtensionsDisabled) {
      throwToolExit(
        'Cannot precache extension artifacts when tool extensions are disabled via '
        '"--no-${FlutterGlobalOptions.kExtensionsFlag}".',
      );
    }
    if (explicitlyRequestedExtensions &&
        (!featureFlags.isToolExtensionsEnabled || _extensionArtifactManager == null)) {
      throwToolExit(
        'Tool extensions are not enabled. Enable them with '
        '"flutter config --enable-tool-extensions".',
      );
    }

    // Re-lock the cache.
    if (platform.environment['FLUTTER_ALREADY_LOCKED'] != 'true') {
      await cache.lock();
    }
    final bool force = boolArg('force');
    final bool includeAllPlatforms = boolArg('all-platforms');
    final Set<String> explicitlyEnabled = _explicitArtifactSelections();
    final bool extensionsOnly =
        explicitlyRequestedExtensions && !includeAllPlatforms && explicitlyEnabled.isEmpty;

    if (force && !extensionsOnly) {
      cache.clearStampFiles();
    }

    if (includeAllPlatforms) {
      cache.includeAllPlatforms = true;
    }
    if (boolArg('use-unsigned-mac-binaries')) {
      cache.useUnsignedMacBinaries = true;
    }
    final String? hostArch = stringArg('host-arch');
    if (hostArch != null) {
      final HostPlatform? overridePlatform = HostPlatform.fromOsAndArch(
        platform.operatingSystem,
        hostArch,
      );
      if (overridePlatform == null) {
        throwToolExit(
          'Unsupported host architecture "$hostArch" for OS "${platform.operatingSystem}"',
        );
      }
      cache.osUtils.hostPlatformOverride = overridePlatform;
    }

    final Map<String, String> umbrellaForArtifact = _umbrellaForArtifactMap();
    final requiredArtifacts = <DevelopmentArtifact>{};
    final bool downloadDefaultArtifacts = explicitlyEnabled.isEmpty && !extensionsOnly;
    final bool cacheUpToDate;
    if (extensionsOnly) {
      cacheUpToDate = true;
    } else {
      cache.platformOverrideArtifacts = explicitlyEnabled;

      // If the user did not provide any artifact flags, then download
      // all artifacts that correspond to an enabled platform.
      for (final DevelopmentArtifact artifact in DevelopmentArtifact.values) {
        if (artifact.feature != null && !featureFlags.isEnabled(artifact.feature!)) {
          continue;
        }

        final String argumentName = umbrellaForArtifact[artifact.name] ?? artifact.name;
        if (includeAllPlatforms || boolArg(argumentName) || downloadDefaultArtifacts) {
          requiredArtifacts.add(artifact);
        }
      }
      cacheUpToDate = await cache.isUpToDate();
      if (!cacheUpToDate) {
        await cache.updateAll(requiredArtifacts);
      }
    }

    var downloadedExtensionArtifacts = false;
    if (_extensionArtifactManager != null &&
        !extensionsExplicitlyDisabled &&
        !globalExtensionsDisabled) {
      final Set<String>? targetPlatforms;
      if (explicitExtensionPlatforms.isNotEmpty) {
        targetPlatforms = explicitExtensionPlatforms;
      } else if (explicitlyRequestedExtensions || includeAllPlatforms || downloadDefaultArtifacts) {
        // Built-in DevelopmentArtifact flags do not enumerate out-of-tree extension
        // target platforms, so pass null on default, --all-platforms, or
        // --extension-artifacts runs to let active extensions precache their own
        // target platforms for this host.
        targetPlatforms = null;
      } else {
        targetPlatforms = <String>{
          for (final DevelopmentArtifact artifact in requiredArtifacts)
            if (artifact != DevelopmentArtifact.universal &&
                artifact != DevelopmentArtifact.informative)
              switch (umbrellaForArtifact[artifact.name] ?? artifact.name) {
                'macos' => 'darwin',
                final String platform => platform,
              },
        };
      }
      if (targetPlatforms == null || targetPlatforms.isNotEmpty) {
        final Map<String, ResolvedExtensionArtifact> resolved = await _extensionArtifactManager
            .ensureArtifactsDownloaded(
              failOnError: explicitlyRequestedExtensions,
              force: force,
              targetPlatforms: targetPlatforms,
            );
        downloadedExtensionArtifacts = resolved.values.any(
          (ResolvedExtensionArtifact artifact) => artifact.downloaded,
        );
      }
    }
    if (cacheUpToDate && !downloadedExtensionArtifacts) {
      logger.printStatus('Already up-to-date.');
    }
    return FlutterCommandResult.success();
  }
}
