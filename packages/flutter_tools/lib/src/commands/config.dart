// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';

import '../android/android_sdk.dart';
import '../android/android_studio.dart';
import '../android/java.dart';
import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/process.dart';
import '../base/terminal.dart';
import '../convert.dart';
import '../experimental/config.dart';
import '../experimental/extension_arg_parser.dart';
import '../experimental/extension_manager.dart';
import '../features.dart';
import '../ios/code_signing.dart';
import '../ios/plist_parser.dart';
import '../reporting/unified_analytics.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart';
import '../version.dart';

/// Dependencies required by [ConfigCommand].
abstract interface class ConfigCommandContext
    implements
        AndroidSdkLocatorProvider,
        AndroidStudioLocatorProvider,
        ExtensionManagerProvider,
        FlutterCommandContext,
        JavaLocatorProvider,
        ProcessManagerProvider,
        ProcessUtilsProvider,
        TerminalProvider {}

class ConfigCommand extends FlutterCommand<ConfigCommandContext>
    with ExtensionArgParserMixin<ConfigCommandContext> {
  ConfigCommand({required super.context, this._verboseHelp = false});

  final bool _verboseHelp;

  FeatureFlags get featureFlags => context.featureFlags;

  List<ExtensionSettingsGroup>? _extensionSettingsGroups;
  final _acceptedExtensionFlags = <({String extensionName, FeatureFlag flag})>[];
  final _acceptedExtensionOptions =
      <({String extensionName, ConfigOption option, List<String> aliases})>[];
  final _acceptedExtensionActions = <({ConfigAction action, ExtensionSettingsGroup group})>[];

  @override
  ArgParser createBaseArgParser() {
    final ArgParser parser = super.createBaseArgParser();
    parser.addFlag('list', help: 'List all settings and their current values.', negatable: false);
    parser.addFlag(
      'analytics',
      hide: !_verboseHelp,
      help:
          'Enable or disable reporting anonymously tool usage statistics and crash reports.\n'
          '(An alias for "--${FlutterGlobalOptions.kEnableAnalyticsFlag}" '
          'and "--${FlutterGlobalOptions.kDisableAnalyticsFlag}" top level flags.)',
    );
    parser.addFlag(
      'clear-ios-signing-settings',
      negatable: false,
      aliases: <String>['clear-ios-signing-cert'],
      help: 'Clear the saved development certificate or provisioning profile choice used to sign apps for iOS device deployment.',
    );
    parser.addFlag(
      'select-ios-signing-settings',
      negatable: false,
      help: 'Complete prompt to select and save code signing settings used to sign apps for iOS device deployment.',
    );
    parser.addOption('android-sdk', help: 'The Android SDK directory.');
    parser.addOption(
      'android-studio-dir',
      help: 'The Android Studio installation directory. If unset, flutter will search for valid installations at well-known locations.',
    );
    parser.addOption(
      'jdk-dir',
      help:
          'The Java Development Kit (JDK) installation directory. '
          'If unset, flutter will search for one in the following order:\n'
          '    1) the JDK bundled with the latest installation of Android Studio,\n'
          '    2) the JDK found at the directory found in the JAVA_HOME environment variable, and\n'
          "    3) the directory containing the java binary found in the user's path.",
    );
    parser.addOption(
      'build-dir',
      help: 'The relative path to override a projects build directory.',
      valueHelp: 'out/',
    );
    parser.addFlag(
      FlutterGlobalOptions.kMachineFlag,
      negatable: false,
      help: 'Outputs in a machine readable structured JSON format.',
      hide: !_verboseHelp,
    );
    for (final Feature feature in featureFlags.allFeatures) {
      final String? configSetting = feature.configSetting;
      if (configSetting == null) {
        continue;
      }
      final String channel = context.flutterVersion.channel;
      parser.addFlag(
        configSetting,
        help: feature.generateHelpMessage(),
        defaultsTo: feature.getSettingForChannel(channel).enabledByDefault,
      );
    }
    parser.addFlag(
      'clear-features',
      help: 'Remove all configured features and restore them to the default values.',
      negatable: false,
    );
    return parser;
  }

  Future<List<ExtensionSettingsGroup>> _getExtensionSettingsGroups() async {
    if (_extensionSettingsGroups case final cached?) {
      return cached;
    }
    if (featureFlags.isToolExtensionsEnabled) {
      final ExtensionManager extensionManager = context.extensionManager;
      await extensionManager.ensureInitialized(
        includeWorkspaceMembers: true,
        requiredServices: const <String>{ConfigurationExtension.serviceNamespace},
      );
      final List<ConfigurationExtension> extensions = extensionManager.configurationExtensions;
      if (extensions.isNotEmpty) {
        final config = ExtensionConfiguration(extensions: extensions, logger: context.logger);
        return _extensionSettingsGroups = await config.fetchExtensionSettings();
      }
    }
    return _extensionSettingsGroups = const <ExtensionSettingsGroup>[];
  }

  @override
  Future<void> initializeDynamicOptions() async {
    if ((await _getExtensionSettingsGroups()).isNotEmpty) {
      rebuildDynamicArgParser();
    }
  }

  @override
  ArgParser buildDynamicArgParser(ArgParser dynamicParser) {
    final Logger logger = context.logger;
    _acceptedExtensionFlags.clear();
    _acceptedExtensionOptions.clear();
    _acceptedExtensionActions.clear();
    // Maps registered option/alias names to their owning extension identifier,
    // or `null` for built-in ConfigCommand / global FlutterCommandRunner options
    // and reserved settings keys.
    final optionOwners = <String, String?>{
      ExtensionConfiguration.extensionsSettingsKey: null,
      for (final Option option in <Option>[
        ...dynamicParser.options.values,
        ...?runner?.argParser.options.values,
      ])
        for (final String name in <String>[option.name, ...option.aliases]) name: null,
    };
    for (final ExtensionSettingsGroup group
        in _extensionSettingsGroups ?? const <ExtensionSettingsGroup>[]) {
      final String extensionName = group.extensionName;
      var addedSeparator = false;
      void ensureSeparator() {
        if (!addedSeparator) {
          dynamicParser.addSeparator(group.displayTitle);
          addedSeparator = true;
        }
      }

      bool claimName(String kind, String name, {String? aliasFor}) {
        if (!optionOwners.containsKey(name)) {
          optionOwners[name] = extensionName;
          return true;
        }
        final String reason = switch (optionOwners[name]) {
          null => 'conflicts with an existing option',
          final String owner when owner == extensionName =>
            'conflicts with an existing option in "$extensionName"',
          final String owner =>
            'conflicts with an existing option registered by extension "$owner"',
        };
        final target = aliasFor != null
            ? '$kind alias "--$name" for "--$aliasFor"'
            : '$kind "--$name"';
        logger.printWarning('Extension "$extensionName" $target $reason and was skipped.');
        return false;
      }

      List<String> claimAliases(String kind, String parentName, List<String> aliases) => <String>[
        for (final String alias in aliases)
          if (claimName(kind, alias, aliasFor: parentName)) alias,
      ];

      for (final FeatureFlag flag in group.featureFlags) {
        if (claimName('feature flag', flag.name)) {
          ensureSeparator();
          dynamicParser.addFlag(flag.name, help: flag.help, defaultsTo: flag.enabledByDefault);
          _acceptedExtensionFlags.add((extensionName: extensionName, flag: flag));
        }
      }
      for (final ConfigOption option in group.configOptions) {
        if (claimName('config option', option.name)) {
          final List<String> availableAliases = claimAliases(
            'config option',
            option.name,
            option.aliases,
          );
          ensureSeparator();
          dynamicParser.addOption(
            option.name,
            help: option.help,
            defaultsTo: option.value,
            aliases: availableAliases,
          );
          _acceptedExtensionOptions.add((
            extensionName: extensionName,
            option: option,
            aliases: availableAliases,
          ));
        }
      }
      for (final ConfigAction action in group.configActions) {
        if (claimName('config action', action.name)) {
          final List<String> availableAliases = claimAliases(
            'config action',
            action.name,
            action.aliases,
          );
          ensureSeparator();
          dynamicParser.addFlag(
            action.name,
            help: action.help,
            aliases: availableAliases,
            negatable: false,
          );
          _acceptedExtensionActions.add((action: action, group: group));
        }
      }
    }
    return dynamicParser;
  }

  // Matches ArgParserException message prefix from package:args.
  static const _kUnknownOptionPrefix = 'Could not find an option ';

  @override
  Never usageException(String message) {
    if (featureFlags.isToolExtensionsEnabled && message.startsWith(_kUnknownOptionPrefix)) {
      super.usageException(
        '$message\n\n'
        'Extension configuration flags are provided by project extensions. '
        'Run "flutter config" inside a Flutter project or Pub workspace that '
        'declares the extension.',
      );
    }
    super.usageException(message);
  }

  @override
  final name = 'config';

  @override
  final description =
      'Configure Flutter settings.\n\n'
      'To remove a setting, configure it to an empty string.\n\n'
      'The Flutter tool anonymously reports feature usage statistics and basic crash reports to help improve '
      "Flutter tools over time. See Google's privacy policy: https://www.google.com/intl/en/policies/privacy/";

  @override
  final category = FlutterCommandCategory.sdk;

  @override
  final aliases = <String>['configure'];

  @override
  bool get shouldUpdateCache => false;

  @override
  String get usageFooter => '\n$analyticsUsage';

  /// Return null to disable analytics recording of the `config` command.
  @override
  Future<String?> get usagePath async => null;

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ConfigCommandContext(:Config config, :FileSystem fs, :Logger logger) = context;

    final List<String> rest = argResults!.rest;
    if (rest.isNotEmpty) {
      throwToolExit(
        exitCode: 2,
        'error: flutter config: Too many arguments.\n'
        '\n'
        'If a value has a space in it, enclose in quotes on the command line\n'
        'to make a single argument.  For example:\n'
        '    flutter config --android-studio-dir "/opt/Android Studio"',
      );
    }

    if (boolArg('list')) {
      logger.printStatus(await settingsText);
      return FlutterCommandResult.success();
    }

    if (outputMachineFormat) {
      await handleMachine();
      return FlutterCommandResult.success();
    }

    if (boolArg('clear-features')) {
      for (final Feature feature in featureFlags.allFeatures) {
        final String? configSetting = feature.configSetting;
        if (configSetting != null) {
          config.removeValue(configSetting);
        }
      }
      for (final ExtensionSettingsGroup(:extensionName, :featureFlags)
          in await _getExtensionSettingsGroups()) {
        for (final FeatureFlag(:settingName) in featureFlags) {
          ExtensionConfiguration.removeSettingValue(
            config,
            settingName,
            extensionName: extensionName,
          );
        }
      }
      logger.printStatus(requireReloadTipText);
      return FlutterCommandResult.success();
    }

    if (argResults!.wasParsed('analytics')) {
      final bool value = boolArg('analytics');
      if (isDashAnalyticsSuppressionRequested(context.platform.environment)) {
        // `analytics` is a no-op, so `setTelemetry` would silently do nothing.
        logger.printWarning(dashSuppressedTelemetryChangeMessage(enable: value));
      } else {
        logger.printStatus('Analytics reporting ${value ? 'enabled' : 'disabled'}.');

        await analytics.setTelemetry(value);
      }
    }

    if (argResults!.wasParsed('android-sdk')) {
      _updateConfig('android-sdk', stringArg('android-sdk'));
    }

    if (argResults!.wasParsed('android-studio-dir')) {
      _updateConfig('android-studio-dir', stringArg('android-studio-dir'));
    }

    if (argResults!.wasParsed('jdk-dir')) {
      _updateConfig('jdk-dir', stringArg('jdk-dir'));
    }

    if (argResults!.wasParsed('clear-ios-signing-settings')) {
      XcodeCodeSigningSettings.resetSettings(config, logger);
    }

    if (argResults!.wasParsed('select-ios-signing-settings')) {
      final settings = XcodeCodeSigningSettings(
        plistParser: PlistParser(
          fileSystem: fs,
          logger: logger,
          processManager: context.processManager,
        ),
        toolContext: context.toolContext,
      );

      await settings.selectSettings();
    }

    if (argResults!.wasParsed('build-dir')) {
      final String buildDir = stringArg('build-dir')!;
      if (fs.path.isAbsolute(buildDir)) {
        throwToolExit('build-dir should be a relative path');
      }
      _updateConfig('build-dir', buildDir);
    }

    for (final Feature feature in featureFlags.allFeatures) {
      final String? configSetting = feature.configSetting;
      if (configSetting == null) {
        continue;
      }
      if (argResults!.wasParsed(configSetting)) {
        final bool keyValue = boolArg(configSetting);
        config.setValue(configSetting, keyValue);
        logger.printStatus('Setting "$configSetting" value to "$keyValue".');
        if (!keyValue && feature.warningMessageOnDisable != null) {
          logger.printWarning(feature.warningMessageOnDisable!);
        }
      }
    }

    for (final (:String extensionName, :FeatureFlag flag) in _acceptedExtensionFlags) {
      if (argResults!.wasParsed(flag.name)) {
        final bool keyValue = boolArg(flag.name);
        ExtensionConfiguration.setSettingValue(
          config,
          flag.settingName,
          keyValue,
          extensionName: extensionName,
        );
        logger.printStatus('Setting "${flag.name}" value to "$keyValue".');
      }
    }
    for (final (:String extensionName, :ConfigOption option, :List<String> aliases)
        in _acceptedExtensionOptions) {
      if (argResults!.wasParsed(option.name)) {
        _updateExtensionSetting(
          option.name,
          stringArg(option.name),
          extensionName: extensionName,
          aliases: aliases,
        );
      }
    }
    for (final (:ConfigAction action, :ExtensionSettingsGroup group) in _acceptedExtensionActions) {
      if (argResults!.wasParsed(action.name)) {
        final aliasesByOptionName = <String, List<String>>{
          for (final (:String extensionName, :ConfigOption option, :List<String> aliases)
              in _acceptedExtensionOptions)
            if (extensionName == group.extensionName) option.name: aliases,
        };
        try {
          final Map<String, String?> updates = await ExtensionConfiguration.runConfigAction(
            action: action,
            aliasesByOptionName: aliasesByOptionName,
            config: config,
            group: group,
          );
          for (final MapEntry(:key, :value) in updates.entries) {
            _updateExtensionSetting(
              key,
              value,
              extensionName: group.extensionName,
              aliases: aliasesByOptionName[key] ?? const <String>[],
            );
          }
        } on ToolExtensionException catch (error) {
          throwToolExit(error.message);
        }
      }
    }

    if (argResults == null || argResults!.arguments.isEmpty) {
      logger.printStatus(usage);
    } else {
      logger.printStatus('\n$requireReloadTipText');
    }

    return FlutterCommandResult.success();
  }

  Future<void> handleMachine() async {
    final Config config = context.config;
    final Logger logger = context.logger;
    // Get all the current values.
    final results = <String, Object?>{
      for (final String key in config.keys) key: config.getValue(key),
    };

    // Ensure we send any calculated ones, if overrides don't exist.
    final AndroidStudio? androidStudio = context.androidStudioLocator.androidStudio;
    if (results['android-studio-dir'] == null && androidStudio != null) {
      results['android-studio-dir'] = androidStudio.directory;
    }
    final AndroidSdk? androidSdk = context.androidSdkLocator.androidSdk;
    if (results['android-sdk'] == null && androidSdk != null) {
      results['android-sdk'] = androidSdk.directory.path;
    }
    final Java? java = context.javaLocator.java;
    if (results['jdk-dir'] == null && java != null) {
      results['jdk-dir'] = java.javaHome;
    }

    logger.printStatus(const JsonEncoder.withIndent('  ').convert(results));
  }

  void _updateConfig(String keyName, String? keyValue) {
    final Config config = context.config;
    final Logger logger = context.logger;
    if (keyValue == null || keyValue.isEmpty) {
      config.removeValue(keyName);
      logger.printStatus('Removing "$keyName" value.');
    } else {
      config.setValue(keyName, keyValue);
      logger.printStatus('Setting "$keyName" value to "$keyValue".');
    }
  }

  void _updateExtensionSetting(
    String keyName,
    String? keyValue, {
    required String extensionName,
    List<String> aliases = const <String>[],
  }) {
    final ConfigCommandContext(:Config config, :Logger logger) = context;
    if (keyValue == null || keyValue.isEmpty) {
      ExtensionConfiguration.removeSettingValue(
        config,
        keyName,
        extensionName: extensionName,
        aliases: aliases,
      );
      logger.printStatus('Removing "$keyName" value.');
    } else {
      ExtensionConfiguration.setSettingValue(
        config,
        keyName,
        keyValue,
        extensionName: extensionName,
        aliases: aliases,
      );
      logger.printStatus('Setting "$keyName" value to "$keyValue".');
    }
  }

  /// List all config settings. for feature flags, include whether they are available.
  Future<String> get settingsText async {
    final Config config = context.config;
    final Map<String, String> environment = context.platform.environment;
    final featuresByName = <String, Feature>{
      for (final feature in featureFlags.allFeatures) ?feature.configSetting: feature,
    };
    final String channel = context.flutterVersion.channel;
    final keys = <String>{
      ...featureFlags.allFeatures.map((Feature e) => e.configSetting).whereType<String>(),
      for (final String key in config.keys)
        if (key != ExtensionConfiguration.extensionsSettingsKey) key,
    };
    final Iterable<String> settings = keys.map<String>((String key) {
      Object? value = config.getValue(key);
      value ??= '(Not set)';
      final buffer = StringBuffer('  $key: $value');
      if (featuresByName[key] case final feature?) {
        final FeatureChannelSetting setting = feature.getSettingForChannel(channel);
        if (!setting.available) {
          buffer.write(' (Unavailable)');
        }
      }
      return buffer.toString();
    });
    final buffer = StringBuffer();
    buffer.writeln('All Settings:');
    if (settings.isEmpty) {
      buffer.writeln('  No configs have been configured.');
    } else {
      buffer.writeln(settings.join('\n'));
    }

    final List<ExtensionSettingsGroup> groups = await _getExtensionSettingsGroups();
    if (groups.any((ExtensionSettingsGroup g) => g.hasDisplayableSettings)) {
      buffer.writeln('\nExtension Settings:');
      for (final ExtensionSettingsGroup(
            :displayTitle,
            :extensionName,
            :featureFlags,
            :configOptions,
            :actionOnlySettingsKeys,
            :hasDisplayableSettings,
          )
          in groups) {
        if (!hasDisplayableSettings) {
          continue;
        }
        buffer.writeln('  $displayTitle:');
        for (final flag in featureFlags) {
          final bool val = ExtensionConfiguration.resolveFeatureFlagValue(
            config,
            flag,
            environment: environment,
            extensionName: extensionName,
          );
          buffer.writeln('    ${flag.name}: $val');
        }
        for (final option in configOptions) {
          final String val =
              ExtensionConfiguration.resolveConfigOptionValue(
                config,
                option,
                environment: environment,
                extensionName: extensionName,
              ) ??
              '(Not set)';
          buffer.writeln('    ${option.name}: $val');
        }
        for (final key in actionOnlySettingsKeys) {
          final Object val =
              ExtensionConfiguration.lookupSettingValue(
                config,
                key,
                extensionName: extensionName,
              ) ??
              '(Not set)';
          buffer.writeln('    $key: $val');
        }
      }
    }

    final activeExtensionNames = <String>{for (final group in groups) group.extensionName};
    final Map<String, Map<String, Object?>> inactiveSettings =
        ExtensionConfiguration.inactiveSavedExtensionSettings(
          config,
          activeExtensionNames: activeExtensionNames,
        );
    if (inactiveSettings.isNotEmpty) {
      buffer.writeln('\nSaved Extension Settings (inactive outside project):');
      for (final MapEntry(key: packageName, value: pkgSettings) in inactiveSettings.entries) {
        buffer.writeln('  $packageName:');
        for (final MapEntry(:key, :value) in pkgSettings.entries) {
          buffer.writeln('    $key: $value');
        }
      }
    }

    return buffer.toString();
  }

  /// List the status of the analytics reporting.
  String get analyticsUsage {
    if (context.flutterVersion.channel == kUserBranch) {
      return 'Analytics reporting is currently disabled when running from a feature branch.';
    }
    return 'Analytics reporting is currently ${analytics.telemetryEnabled ? 'enabled' : 'disabled'}.';
  }

  /// Raising the reload tip for setting changes.
  final requireReloadTipText =
      'You may need to restart any open editors for them to read new settings.';
}
