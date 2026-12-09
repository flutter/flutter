// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/context/tool_dependencies.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_features.dart';
import 'package:flutter_tools/src/flutter_features_config.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';

FlutterFeatureFlags _createDefaultFeatureFlags() {
  return FlutterFeatureFlags(
    flutterVersion: FakeFlutterVersion(),
    featuresConfig: _FakeFeaturesConfig(),
    platform: FakePlatform(),
  );
}

Future<FeatureFlags> _bootstrapFeatureFlags(FileSystem fs) async {
  final ToolDependencies dependencies = await ToolDependencies.bootstrap(
    analytics: const NoOpAnalytics(),
    flutterRoot: '/flutter',
    flutterVersion: FakeFlutterVersion(),
    fs: fs,
    logger: BufferLogger.test(),
    platform: FakePlatform(),
    processManager: FakeProcessManager.empty(),
    signals: FakeSignals(),
    templateRenderer: FakeTemplateRenderer(),
  );
  return dependencies.featureFlags;
}

void main() {
  group('Features', () {
    test('setting has safe defaults', () {
      const featureSetting = FeatureChannelSetting();

      expect(featureSetting.available, false);
      expect(featureSetting.enabledByDefault, false);
    });

    test('has safe defaults', () {
      const feature = Feature(name: 'example');

      expect(feature.name, 'example');
      expect(feature.environmentOverride, null);
      expect(feature.configSetting, null);
      expect(feature.warningMessageOnDisable, null);
    });

    test('retrieves the correct setting for each branch', () {
      const masterSetting = FeatureChannelSetting(available: true);
      const betaSetting = FeatureChannelSetting(available: true);
      const stableSetting = FeatureChannelSetting(available: true);
      const feature = Feature(
        name: 'example',
        master: masterSetting,
        beta: betaSetting,
        stable: stableSetting,
      );

      expect(feature.getSettingForChannel('master'), masterSetting);
      expect(feature.getSettingForChannel('beta'), betaSetting);
      expect(feature.getSettingForChannel('stable'), stableSetting);
      expect(feature.getSettingForChannel('unknown'), masterSetting);
    });

    test('reads from configuration if available', () {
      const exampleFeature = Feature(
        name: 'example',
        master: FeatureChannelSetting(available: true),
      );

      final flags = FlutterFeatureFlags(
        flutterVersion: FakeFlutterVersion(),
        featuresConfig: _FakeFeaturesConfig()..cannedResponse[exampleFeature] = true,
        platform: FakePlatform(),
      );
      expect(flags.isEnabled(exampleFeature), true);
    });

    test('returns false if not available', () {
      const exampleFeature = Feature(name: 'example');

      final flags = FlutterFeatureFlags(
        flutterVersion: FakeFlutterVersion(),
        featuresConfig: _FakeFeaturesConfig()..cannedResponse[exampleFeature] = true,
        platform: FakePlatform(),
      );
      expect(flags.isEnabled(exampleFeature), false);
    });

    test('explicitSetting distinguishes explicit configuration from channel defaults', () {
      const defaultOnFeature = Feature(
        name: 'default-on',
        master: FeatureChannelSetting(available: true, enabledByDefault: true),
      );
      const defaultOffFeature = Feature(
        name: 'default-off',
        master: FeatureChannelSetting(available: true),
      );
      const unavailableFeature = Feature(name: 'unavailable');

      final config = _FakeFeaturesConfig();
      final flags = FlutterFeatureFlags(
        flutterVersion: FakeFlutterVersion(),
        featuresConfig: config,
        platform: FakePlatform(),
      );

      expect(flags.explicitSetting(defaultOnFeature), isNull);
      expect(flags.explicitSetting(defaultOffFeature), isNull);

      config.cannedResponse[defaultOnFeature] = false;
      config.cannedResponse[defaultOffFeature] = true;
      config.cannedResponse[unavailableFeature] = true;

      expect(flags.explicitSetting(defaultOnFeature), isFalse);
      expect(flags.explicitSetting(defaultOffFeature), isTrue);
      expect(flags.explicitSetting(unavailableFeature), isNull);
    });

    test('explicitSetting reads global config and env var for hcpp across channels', () {
      for (final channel in const <String>['master', 'beta', 'stable']) {
        final unconfigured = FlutterFeatureFlags(
          flutterVersion: FakeFlutterVersion(branch: channel),
          featuresConfig: FlutterFeaturesConfig(
            globalConfig: FakeConfig(),
            platform: FakePlatform(),
            projectManifest: null,
          ),
          platform: FakePlatform(),
        );
        expect(unconfigured.explicitSetting(hcpp), isNull, reason: 'unconfigured on $channel');

        final globalDisabled = FlutterFeatureFlags(
          flutterVersion: FakeFlutterVersion(branch: channel),
          featuresConfig: FlutterFeaturesConfig(
            globalConfig: FakeConfig(<String, Object?>{'enable-hcpp': false}),
            platform: FakePlatform(),
            projectManifest: null,
          ),
          platform: FakePlatform(),
        );
        expect(globalDisabled.explicitSetting(hcpp), isFalse, reason: 'global false on $channel');

        final envEnabledPlatform = FakePlatform(
          environment: const <String, String>{'FLUTTER_ENABLE_HCPP': 'true'},
        );
        final envEnabled = FlutterFeatureFlags(
          flutterVersion: FakeFlutterVersion(branch: channel),
          featuresConfig: FlutterFeaturesConfig(
            globalConfig: FakeConfig(),
            platform: envEnabledPlatform,
            projectManifest: null,
          ),
          platform: envEnabledPlatform,
        );
        expect(envEnabled.explicitSetting(hcpp), isTrue, reason: 'env true on $channel');

        final envDisabledPlatform = FakePlatform(
          environment: const <String, String>{'FLUTTER_ENABLE_HCPP': 'false'},
        );
        final envDisabled = FlutterFeatureFlags(
          flutterVersion: FakeFlutterVersion(branch: channel),
          featuresConfig: FlutterFeaturesConfig(
            globalConfig: FakeConfig(),
            platform: envDisabledPlatform,
            projectManifest: null,
          ),
          platform: envDisabledPlatform,
        );
        expect(envDisabled.explicitSetting(hcpp), isFalse, reason: 'env false on $channel');
      }
    });

    test('explicitSetting respects channel availability after withFlutterVersion', () {
      const masterOnlyFeature = Feature(
        name: 'master-only',
        configSetting: 'enable-master-only',
        master: FeatureChannelSetting(available: true),
      );
      final masterFlags = FlutterFeatureFlags(
        flutterVersion: FakeFlutterVersion(),
        featuresConfig: FlutterFeaturesConfig(
          globalConfig: FakeConfig(<String, Object?>{'enable-master-only': true}),
          platform: FakePlatform(),
          projectManifest: null,
        ),
        platform: FakePlatform(),
      );

      expect(masterFlags.explicitSetting(masterOnlyFeature), isTrue);
      final FlutterFeatureFlags stableFlags = masterFlags.withFlutterVersion(
        FakeFlutterVersion(branch: 'stable'),
      );
      expect(stableFlags.explicitSetting(masterOnlyFeature), isNull);
    });

    FileSystem createFsWithPubspec() {
      final FileSystem fs = MemoryFileSystem.test();
      fs.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('''
        flutter:
          config:
            enable-foo: true
            enable-bar: false
            enable-baz: true
      ''');
      return fs;
    }

    test('FeatureFlags is influenced by the CWD', () async {
      final FeatureFlags resolvedFlags = await _bootstrapFeatureFlags(createFsWithPubspec());

      // Try a few flags that don't actually exist, but we want to check configuration more e2e-y.
      expect(
        resolvedFlags.isEnabled(
          const Feature(
            name: 'foo',
            configSetting: 'enable-foo',
            master: FeatureChannelSetting(available: true),
          ),
        ),
        isTrue,
        reason: 'enable-foo: true is in pubspec.yaml',
      );

      expect(
        resolvedFlags.isEnabled(
          const Feature.fullyEnabled(name: 'bar', configSetting: 'enable-bar'),
        ),
        isFalse,
        reason: 'enable-bar: false is in pubspec.yaml',
      );

      expect(
        resolvedFlags.isEnabled(const Feature(name: 'baz', configSetting: 'enable-baz')),
        isFalse,
        reason: 'Is not available',
      );

      expect(
        resolvedFlags.explicitSetting(
          const Feature(
            name: 'foo',
            configSetting: 'enable-foo',
            master: FeatureChannelSetting(available: true),
          ),
        ),
        isTrue,
      );
      expect(
        resolvedFlags.explicitSetting(
          const Feature.fullyEnabled(name: 'bar', configSetting: 'enable-bar'),
        ),
        isFalse,
      );
      expect(
        resolvedFlags.explicitSetting(
          const Feature.fullyEnabled(name: 'unset', configSetting: 'enable-unset'),
        ),
        isNull,
      );
      expect(
        resolvedFlags.explicitSetting(const Feature(name: 'baz', configSetting: 'enable-baz')),
        isNull,
      );
    });

    FileSystem createFsWithPubspecInParentDir() {
      final FileSystem fs = MemoryFileSystem.test();
      // Create pubspec.yaml in the root directory
      fs.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('''
        flutter:
          config:
            enable-foo: true
            enable-bar: false
      ''');
      // Create a subdirectory and set it as the current directory
      final Directory subdir = fs.currentDirectory.childDirectory('lib').childDirectory('src');
      subdir.createSync(recursive: true);
      fs.currentDirectory = subdir;
      return fs;
    }

    test(
      'FeatureFlags finds pubspec.yaml in parent directory when CWD is a subdirectory',
      () async {
        // This test verifies that findProjectRoot is used to locate pubspec.yaml
        // even when the current directory is a subdirectory of the project.
        final FeatureFlags resolvedFlags = await _bootstrapFeatureFlags(
          createFsWithPubspecInParentDir(),
        );

        expect(
          resolvedFlags.isEnabled(
            const Feature(
              name: 'foo',
              configSetting: 'enable-foo',
              master: FeatureChannelSetting(available: true),
            ),
          ),
          isTrue,
          reason: 'enable-foo: true should be found in pubspec.yaml in parent directory',
        );

        expect(
          resolvedFlags.isEnabled(
            const Feature.fullyEnabled(name: 'bar', configSetting: 'enable-bar'),
          ),
          isFalse,
          reason: 'enable-bar: false should be found in pubspec.yaml in parent directory',
        );
      },
    );

    test('Test feature flags match feature flags', () {
      final FeatureFlags flags = _createDefaultFeatureFlags();
      final FeatureFlags testFeatureFlags = TestFeatureFlags();

      expect(flags.allFeatures.length, equals(testFeatureFlags.allFeatures.length));

      final List<String> featureNames = flags.allFeatures
          .map((Feature feature) => feature.name)
          .toList();
      final List<String> testFeatureNames = testFeatureFlags.allFeatures
          .map((Feature feature) => feature.name)
          .toList();

      expect(featureNames, unorderedEquals(testFeatureNames));
    });

    test('Feature runtime IDs are valid', () {
      // Verify features' runtime IDs can be encoded into a Dart define.
      final runtimeIdPattern = RegExp(r'^[a-zA-Z_]+$');
      assert(runtimeIdPattern.hasMatch('multi_window'));
      assert(!runtimeIdPattern.hasMatch('multi-window'));

      final Iterable<String> runtimeIds = _createDefaultFeatureFlags().allFeatures
          .map((Feature feature) => feature.runtimeId)
          .nonNulls;

      expect(
        runtimeIds,
        everyElement(matches(runtimeIdPattern)),
        reason: 'Feature runtime ID must contain only alphabetical or underscore characters',
      );
    });

    test('withFlutterVersion updates FlutterVersion while preserving config and platform', () {
      const masterDefaultFeature = Feature(
        name: 'master default',
        master: FeatureChannelSetting(available: true, enabledByDefault: true),
        stable: FeatureChannelSetting(available: true),
      );
      const masterOnlyFeature = Feature(
        name: 'master only',
        master: FeatureChannelSetting(available: true),
      );
      const configuredFeature = Feature.fullyEnabled(name: 'configured');

      final masterVersion = FakeFlutterVersion();
      final stableVersion = FakeFlutterVersion(branch: 'stable');
      final config = _FakeFeaturesConfig()
        ..cannedResponse[masterOnlyFeature] = true
        ..cannedResponse[configuredFeature] = false;
      final platform = FakePlatform(environment: <String, String>{'TERM': 'dumb'});
      final masterFlags = FlutterFeatureFlags(
        flutterVersion: masterVersion,
        featuresConfig: config,
        platform: platform,
      );

      final FlutterFeatureFlags stableFlags = masterFlags.withFlutterVersion(stableVersion);
      expect(masterFlags.isEnabled(masterDefaultFeature), isTrue);
      expect(masterFlags.isEnabled(masterOnlyFeature), isTrue);
      expect(stableFlags.isEnabled(masterDefaultFeature), isFalse);
      expect(stableFlags.isEnabled(masterOnlyFeature), isFalse);
      expect(stableFlags.isEnabled(configuredFeature), isFalse);
      expect(stableFlags.isCliAnimationEnabled, isFalse);
    });
  });

  group('Linux Destkop', () {
    test('is fully enabled', () {
      expect(flutterLinuxDesktopFeature, _isFullyEnabled);
      expect(_createDefaultFeatureFlags().allEnabledFeatures, contains(flutterLinuxDesktopFeature));
    });

    test('can be configured', () {
      expect(flutterLinuxDesktopFeature.configSetting, 'enable-linux-desktop');
      expect(flutterLinuxDesktopFeature.environmentOverride, 'FLUTTER_LINUX');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: flutterLinuxDesktopFeature);
      expect(checkFlags.isLinuxEnabled, isTrue);
    });
  });

  group('MacOS Desktop', () {
    test('is fully enabled', () {
      expect(flutterMacOSDesktopFeature, _isFullyEnabled);
      expect(_createDefaultFeatureFlags().allEnabledFeatures, contains(flutterMacOSDesktopFeature));
    });

    test('can be configured', () {
      expect(flutterMacOSDesktopFeature.configSetting, 'enable-macos-desktop');
      expect(flutterMacOSDesktopFeature.environmentOverride, 'FLUTTER_MACOS');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: flutterMacOSDesktopFeature);
      expect(checkFlags.isMacOSEnabled, isTrue);
    });
  });

  group('Windows Desktop', () {
    test('is fully enabled', () {
      expect(flutterWindowsDesktopFeature, _isFullyEnabled);
      expect(
        _createDefaultFeatureFlags().allEnabledFeatures,
        contains(flutterWindowsDesktopFeature),
      );
    });

    test('can be configured', () {
      expect(flutterWindowsDesktopFeature.configSetting, 'enable-windows-desktop');
      expect(flutterWindowsDesktopFeature.environmentOverride, 'FLUTTER_WINDOWS');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: flutterWindowsDesktopFeature);
      expect(checkFlags.isWindowsEnabled, isTrue);
    });
  });

  group('Web', () {
    test('is fully enabled', () {
      expect(flutterWebFeature, _isFullyEnabled);
      expect(_createDefaultFeatureFlags().allEnabledFeatures, contains(flutterWebFeature));
    });

    test('can be configured', () {
      expect(flutterWebFeature.configSetting, 'enable-web');
      expect(flutterWebFeature.environmentOverride, 'FLUTTER_WEB');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: flutterWebFeature);
      expect(checkFlags.isWebEnabled, isTrue);
    });
  });

  group('Android', () {
    test('is fully enabled', () {
      expect(flutterAndroidFeature, _isFullyEnabled);
      expect(_createDefaultFeatureFlags().allEnabledFeatures, contains(flutterAndroidFeature));
    });

    test('can be configured', () {
      expect(flutterAndroidFeature.configSetting, 'enable-android');
      expect(flutterAndroidFeature.environmentOverride, isNull);
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: flutterAndroidFeature);
      expect(checkFlags.isAndroidEnabled, isTrue);
    });
  });

  group('iOS', () {
    test('is fully enabled', () {
      expect(flutterIOSFeature, _isFullyEnabled);
      expect(_createDefaultFeatureFlags().allEnabledFeatures, contains(flutterIOSFeature));
    });

    test('can be configured', () {
      expect(flutterIOSFeature.configSetting, 'enable-ios');
      expect(flutterIOSFeature.environmentOverride, isNull);
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: flutterIOSFeature);
      expect(checkFlags.isIOSEnabled, isTrue);
    });
  });

  group('Fuchsia', () {
    test('is only available on master', () {
      expect(
        flutterFuchsiaFeature,
        allOf(<Matcher>[
          _onChannelIs('master', available: true, enabledByDefault: false),
          _onChannelIs('stable', available: false, enabledByDefault: false),
          _onChannelIs('beta', available: false, enabledByDefault: false),
        ]),
      );
    });

    test('can be configured', () {
      expect(flutterFuchsiaFeature.configSetting, 'enable-fuchsia');
      expect(flutterFuchsiaFeature.environmentOverride, 'FLUTTER_FUCHSIA');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: flutterFuchsiaFeature);
      expect(checkFlags.isFuchsiaEnabled, isTrue);
    });
  });

  group('Custom Devices', () {
    test('is always available but not enabled by default', () {
      expect(
        flutterCustomDevicesFeature,
        allOf(<Matcher>[
          _onChannelIs('master', available: true, enabledByDefault: false),
          _onChannelIs('stable', available: true, enabledByDefault: false),
          _onChannelIs('beta', available: true, enabledByDefault: false),
        ]),
      );
    });

    test('can be configured', () {
      expect(flutterCustomDevicesFeature.configSetting, 'enable-custom-devices');
      expect(flutterCustomDevicesFeature.environmentOverride, 'FLUTTER_CUSTOM_DEVICES');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: flutterCustomDevicesFeature);
      expect(checkFlags.areCustomDevicesEnabled, isTrue);
    });
  });

  group('CLI Animations', () {
    test('is always enabled', () {
      expect(cliAnimation, _isFullyEnabled);
      expect(_createDefaultFeatureFlags().allEnabledFeatures, contains(cliAnimation));
    });

    test('can be disabled by TERM=dumb', () {
      final features = FlutterFeatureFlags(
        flutterVersion: FakeFlutterVersion(),
        featuresConfig: _FakeFeaturesConfig(),
        platform: FakePlatform(environment: <String, String>{'TERM': 'dumb'}),
      );

      expect(features.isCliAnimationEnabled, isFalse);
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: cliAnimation);
      expect(checkFlags.isCliAnimationEnabled, isTrue);
    });
  });

  group('Native Assets', () {
    test('is available on master', () {
      expect(
        nativeAssets,
        allOf(<Matcher>[
          _onChannelIs('master', available: true, enabledByDefault: true),
          _onChannelIs('stable', available: true, enabledByDefault: true),
          _onChannelIs('beta', available: true, enabledByDefault: true),
        ]),
      );
    });

    test('can be configured', () {
      expect(nativeAssets.configSetting, 'enable-native-assets');
      expect(nativeAssets.environmentOverride, 'FLUTTER_NATIVE_ASSETS');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: nativeAssets);
      expect(checkFlags.isNativeAssetsEnabled, isTrue);
    });
  });

  group('Swift Package Manager', () {
    test('is available on all channels', () {
      expect(
        swiftPackageManager,
        allOf(<Matcher>[
          _onChannelIs('master', available: true, enabledByDefault: true),
          _onChannelIs('stable', available: true, enabledByDefault: true),
          _onChannelIs('beta', available: true, enabledByDefault: true),
        ]),
      );
    });

    test('can be configured', () {
      expect(swiftPackageManager.configSetting, 'enable-swift-package-manager');
      expect(swiftPackageManager.environmentOverride, 'FLUTTER_SWIFT_PACKAGE_MANAGER');
      expect(swiftPackageManager.warningMessageOnDisable, kSwiftPackageManagerDisabledWarning);
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: swiftPackageManager);
      expect(checkFlags.isSwiftPackageManagerEnabled, isTrue);
    });
  });

  group('macosArm64Only', () {
    test('is available on all channels, disabled by default', () {
      expect(
        macOSArm64Only,
        allOf(<Matcher>[
          _onChannelIs('master', available: true, enabledByDefault: false),
          _onChannelIs('stable', available: true, enabledByDefault: false),
          _onChannelIs('beta', available: true, enabledByDefault: false),
        ]),
      );
    });

    test('can be configured', () {
      expect(macOSArm64Only.configSetting, 'enable-macos-arm64-only');
      expect(macOSArm64Only.environmentOverride, 'FLUTTER_MACOS_ARM64_ONLY');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: macOSArm64Only);
      expect(checkFlags.isMacOSArm64OnlyEnabled, isTrue);
    });
  });

  group('hcpp', () {
    test('is available on all channels, enabled by default on master and beta', () {
      expect(
        hcpp,
        allOf(<Matcher>[
          _onChannelIs('master', available: true, enabledByDefault: true),
          _onChannelIs('beta', available: true, enabledByDefault: true),
          _onChannelIs('stable', available: true, enabledByDefault: false),
        ]),
      );
    });

    test('can be configured', () {
      expect(hcpp.configSetting, 'enable-hcpp');
      expect(hcpp.environmentOverride, 'FLUTTER_ENABLE_HCPP');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: hcpp);
      expect(checkFlags.isHcppEnabled, isTrue);
    });
  });

  group('Tool Extensions', () {
    test('is available only on master', () {
      expect(
        toolExtensionsFeature,
        allOf(<Matcher>[
          _onChannelIs('master', available: true, enabledByDefault: false),
          _onChannelIs('stable', available: false, enabledByDefault: false),
          _onChannelIs('beta', available: false, enabledByDefault: false),
        ]),
      );
    });

    test('can be configured', () {
      expect(toolExtensionsFeature.configSetting, 'enable-tool-extensions');
      expect(toolExtensionsFeature.environmentOverride, 'FLUTTER_TOOL_EXTENSIONS');
    });

    test('forwards to isEnabled', () {
      final checkFlags = _TestIsGetterForwarding(shouldInvoke: toolExtensionsFeature);
      expect(checkFlags.isToolExtensionsEnabled, isTrue);
    });
  });
}

final class _FakeFeaturesConfig implements FlutterFeaturesConfig {
  final cannedResponse = <Feature, bool?>{};

  @override
  bool? isEnabled(Feature feature) => cannedResponse[feature];
}

Matcher _onChannelIs(String channel, {required bool available, required bool enabledByDefault}) {
  return _FeaturesMatcher(
    channel: channel,
    available: available,
    enabledByDefault: enabledByDefault,
  );
}

Matcher get _isFullyEnabled {
  return allOf(const <_FeaturesMatcher>[
    _FeaturesMatcher(channel: 'master', available: true, enabledByDefault: true),
    _FeaturesMatcher(channel: 'stable', available: true, enabledByDefault: true),
    _FeaturesMatcher(channel: 'beta', available: true, enabledByDefault: true),
  ]);
}

final class _FeaturesMatcher extends Matcher {
  const _FeaturesMatcher({
    required this.channel,
    required this.available,
    required this.enabledByDefault,
  });

  final String channel;
  final bool available;
  final bool enabledByDefault;

  @override
  Description describe(Description description) {
    description = description.add('feature on the "$channel" channel ');
    if (available) {
      description = description.add('is available ');
    } else {
      description = description.add('is not available');
    }
    description = description.add('and is ');
    if (enabledByDefault) {
      description = description.add('is enabled by default');
    } else {
      description = description.add('is not enabled by default');
    }
    return description;
  }

  @override
  bool matches(Object? item, Map<Object?, Object?> matchState) {
    if (item is! Feature) {
      return false;
    }
    final FeatureChannelSetting setting = switch (channel) {
      'master' => item.master,
      'stable' => item.stable,
      'beta' => item.beta,
      _ => throw StateError('Invalid channel: "$channel"'),
    };
    if (setting.available != available) {
      return false;
    }
    if (setting.enabledByDefault != enabledByDefault) {
      return false;
    }
    return true;
  }
}

final class _TestIsGetterForwarding with FlutterFeatureFlagsIsEnabled {
  _TestIsGetterForwarding({required this.shouldInvoke});

  final Feature shouldInvoke;
  @override
  final Platform platform = FakePlatform();

  @override
  bool isEnabled(Feature feature) {
    return feature == shouldInvoke;
  }

  @override
  bool? explicitSetting(Feature feature) => null;

  @override
  List<Feature> get allFeatures => throw UnimplementedError();

  @override
  List<Feature> get allConfigurableFeatures => throw UnimplementedError();

  @override
  Iterable<Feature> get allEnabledFeatures => throw UnimplementedError();
}
