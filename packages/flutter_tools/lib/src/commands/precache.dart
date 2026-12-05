// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/common.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../cache.dart';
import '../features.dart';
import '../runner/flutter_command.dart';

/// The flutter precache command allows downloading of cache artifacts without
/// the use of device/artifact autodetection.
class PrecacheCommand extends FlutterCommand {
  PrecacheCommand({
    super.verboseHelp = false,
    required this._cache,
    required this._platform,
    required this._logger,
    required this._featureFlags,
    required super.toolContext,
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
  }

  final Cache _cache;
  final Logger _logger;
  final Platform _platform;
  final FeatureFlags _featureFlags;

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
  /// Artifacts without a precache flag, because most users never need them.
  ///
  /// They are only precached with `--all-platforms`. Commands that need them,
  /// like `flutter build windows --target-platform`, download them on demand.
  static const _onDemandArtifacts = <DevelopmentArtifact>{DevelopmentArtifact.desktopCrossArch};

  /// Whether the feature flag for cross-building on this host's OS is enabled.
  ///
  /// This gates [DevelopmentArtifact.desktopCrossArch], which only contains
  /// targets of the host's OS.
  bool get _isHostCrossBuildEnabled {
    if (_platform.isWindows) {
      return _featureFlags.isWindowsCrossBuildEnabled;
    }
    return false;
  }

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
      if (_onDemandArtifacts.contains(artifact)) {
        continue;
      }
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

    return super.validateCommand();
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    // Re-lock the cache.
    if (_platform.environment['FLUTTER_ALREADY_LOCKED'] != 'true') {
      await _cache.lock();
    }
    if (boolArg('force')) {
      _cache.clearStampFiles();
    }

    final bool includeAllPlatforms = boolArg('all-platforms');
    if (includeAllPlatforms) {
      _cache.includeAllPlatforms = true;
    }
    if (boolArg('use-unsigned-mac-binaries')) {
      _cache.useUnsignedMacBinaries = true;
    }
    final String? hostArch = stringArg('host-arch');
    if (hostArch != null) {
      final HostPlatform? overridePlatform = HostPlatform.fromOsAndArch(
        _platform.operatingSystem,
        hostArch,
      );
      if (overridePlatform == null) {
        throwToolExit(
          'Unsupported host architecture "$hostArch" for OS "${_platform.operatingSystem}"',
        );
      }
      _cache.osUtils.hostPlatformOverride = overridePlatform;
    }
    final Set<String> explicitlyEnabled = _explicitArtifactSelections();
    _cache.platformOverrideArtifacts = explicitlyEnabled;

    // If the user did not provide any artifact flags, then download
    // all artifacts that correspond to an enabled platform.
    final bool downloadDefaultArtifacts = explicitlyEnabled.isEmpty;
    final Map<String, String> umbrellaForArtifact = _umbrellaForArtifactMap();
    final requiredArtifacts = <DevelopmentArtifact>{};
    for (final DevelopmentArtifact artifact in DevelopmentArtifact.values) {
      if (artifact.feature != null && !_featureFlags.isEnabled(artifact.feature!)) {
        continue;
      }

      if (_onDemandArtifacts.contains(artifact)) {
        if (includeAllPlatforms && _isHostCrossBuildEnabled) {
          requiredArtifacts.add(artifact);
        }
        continue;
      }

      final String argumentName = umbrellaForArtifact[artifact.name] ?? artifact.name;
      if (includeAllPlatforms || boolArg(argumentName) || downloadDefaultArtifacts) {
        requiredArtifacts.add(artifact);
      }
    }
    if (!await _cache.isUpToDate()) {
      await _cache.updateAll(requiredArtifacts);
    } else {
      _logger.printStatus('Already up-to-date.');
    }
    return FlutterCommandResult.success();
  }
}
