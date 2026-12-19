// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_core/json.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;
import 'package:pool/pool.dart';

import '../base/config.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/terminal.dart';
import '../context/tool_context.dart';
import 'extension_discovery.dart';

/// Represents a group of configuration settings provided by a specific extension.
class ExtensionSettingsGroup {
  const ExtensionSettingsGroup({
    required this.configActions,
    required this.configOptions,
    required this.extension,
    required this.extensionName,
    required this.featureFlags,
    required this.title,
  });

  /// The configuration extension that owns these settings.
  final ConfigurationExtension extension;

  /// The human-readable title of the extension.
  final String title;

  /// Section header attributing this group to its declaring extension package.
  String get displayTitle =>
      extension is ConfigurationExtensionClient ? '$title (package:$extensionName)' : title;

  /// Identifier of the extension (package name when backed by an isolate
  /// connection, or extension title otherwise), used to namespace settings
  /// under `"extensions": { "<extensionName>": { ... } }` in `flutter_settings`.
  final String extensionName;

  /// Feature flags registered by the extension.
  final List<FeatureFlag> featureFlags;

  /// Config options registered by the extension.
  final List<ConfigOption> configOptions;

  /// Interactive or custom configuration actions registered by the extension.
  final List<ConfigAction> configActions;

  /// Settings keys declared by [configActions] that do not already correspond to
  /// a [FeatureFlag] or [ConfigOption] in this group.
  List<String> get actionOnlySettingsKeys {
    final seen = <String>{
      for (final FeatureFlag(:settingName) in featureFlags) settingName,
      for (final ConfigOption(:name) in configOptions) name,
    };
    return List<String>.unmodifiable(<String>[
      for (final ConfigAction(:settingsKeys) in configActions)
        for (final String key in settingsKeys)
          if (seen.add(key)) key,
    ]);
  }

  /// Whether this group contains any settings that should be displayed in
  /// `flutter config --list` ([featureFlags], [configOptions], or
  /// [ConfigAction.settingsKeys]).
  bool get hasDisplayableSettings =>
      featureFlags.isNotEmpty || configOptions.isNotEmpty || actionOnlySettingsKeys.isNotEmpty;
}

/// A host-side configuration manager that delegates feature flag, option, and action queries to extensions.
class ExtensionConfiguration {
  ExtensionConfiguration({required List<ConfigurationExtension> extensions, required this._logger})
    : extensions = _sortedExtensions(extensions);

  /// Top-level JSON map key in Flutter's global settings file storing nested
  /// per-extension configuration maps (`"extensions": { "<package_name>": { ... } }`).
  static const String extensionsSettingsKey = 'extensions';

  /// The active extension services executing configuration queries, sorted in
  /// lexicographical `<package_name>` order.
  final List<ConfigurationExtension> extensions;
  final Logger _logger;

  static List<ConfigurationExtension> _sortedExtensions(List<ConfigurationExtension> extensions) {
    return List<ConfigurationExtension>.unmodifiable(
      <ConfigurationExtension>[...extensions]..sort(
        (ConfigurationExtension a, ConfigurationExtension b) =>
            _extensionIdentifier(a).compareTo(_extensionIdentifier(b)),
      ),
    );
  }

  static String _extensionIdentifier(ConfigurationExtension ext) =>
      ext is ConfigurationExtensionClient ? ext.connection.extensionName : ext.title;

  static void _removeLegacyAliases(Config config, List<String> aliases) {
    for (final alias in aliases) {
      if (alias.isEmpty || alias == extensionsSettingsKey) {
        continue;
      }
      if (config.containsKey(alias)) {
        config.removeValue(alias);
      }
    }
  }

  /// Looks up a persisted setting [key] (and optional [aliases]) under
  /// `"extensions"[extensionName]` in [config], falling back to legacy
  /// top-level [aliases].
  static Object? lookupSettingValue(
    Config config,
    String key, {
    required String extensionName,
    List<String> aliases = const <String>[],
  }) {
    if (config.getValue(extensionsSettingsKey) case final Map<String, Object?> extensionsMap) {
      if (extensionsMap[extensionName] case final Map<String, Object?> pkgMap) {
        if (pkgMap[key] case final Object value) {
          return value;
        }
      }
    }
    for (final alias in aliases) {
      if (alias.isEmpty || alias == extensionsSettingsKey) {
        continue;
      }
      if (config.getValue(alias) case final Object aliasValue) {
        return aliasValue;
      }
    }
    return null;
  }

  /// Removes a setting [key] (and any legacy [aliases]) under [extensionName]
  /// from [config].
  static void removeSettingValue(
    Config config,
    String key, {
    required String extensionName,
    List<String> aliases = const <String>[],
  }) {
    _removeLegacyAliases(config, aliases);
    if (config.getValue(extensionsSettingsKey) case final Map<String, Object?> existing) {
      if (existing[extensionName] case final Map<String, Object?> existingPkg
          when existingPkg.containsKey(key)) {
        final extensionsMap = <String, Object?>{...existing};
        final pkgMap = <String, Object?>{...existingPkg}..remove(key);
        if (pkgMap.isEmpty) {
          extensionsMap.remove(extensionName);
        } else {
          extensionsMap[extensionName] = pkgMap;
        }
        if (extensionsMap.isEmpty) {
          config.removeValue(extensionsSettingsKey);
        } else {
          config.setValue(extensionsSettingsKey, extensionsMap);
        }
      }
    }
  }

  /// Persists [value] for [key] under `"extensions"[extensionName]` in [config]
  /// and removes any pre-existing legacy [aliases] keys.
  static void setSettingValue(
    Config config,
    String key,
    Object value, {
    required String extensionName,
    List<String> aliases = const <String>[],
  }) {
    _removeLegacyAliases(config, aliases);
    final extensionsMap = <String, Object?>{
      if (config.getValue(extensionsSettingsKey) case final Map<String, Object?> existing)
        ...existing,
    };
    final pkgMap = <String, Object?>{
      if (extensionsMap[extensionName] case final Map<String, Object?> existingPkg) ...existingPkg,
    };
    pkgMap[key] = value;
    extensionsMap[extensionName] = pkgMap;
    config.setValue(extensionsSettingsKey, extensionsMap);
  }

  /// Resolves the value of [flag] (`environmentOverride` > persisted
  /// `"extensions"` setting > [FeatureFlag.enabledByDefault]).
  static bool resolveFeatureFlagValue(
    Config config,
    FeatureFlag flag, {
    required Map<String, String> environment,
    required String extensionName,
  }) {
    if (flag.environmentOverride case final String envVar when envVar.isNotEmpty) {
      switch (environment[envVar]?.trim().toLowerCase()) {
        case 'true' || '1':
          return true;
        case 'false' || '0':
          return false;
      }
    }
    final Object? rawValue = lookupSettingValue(
      config,
      flag.settingName,
      extensionName: extensionName,
    );
    return rawValue is bool ? rawValue : flag.enabledByDefault;
  }

  /// Resolves the value of [option] (`environmentOverride` > persisted
  /// `"extensions"` setting / legacy [ConfigOption.aliases] >
  /// [ConfigOption.value]).
  static String? resolveConfigOptionValue(
    Config config,
    ConfigOption option, {
    required Map<String, String> environment,
    required String extensionName,
  }) {
    if (option.environmentOverride case final String envVar when envVar.isNotEmpty) {
      final String? envValue = environment[envVar];
      if (envValue != null && envValue.isNotEmpty) {
        return envValue;
      }
    }
    final Object? rawValue = lookupSettingValue(
      config,
      option.name,
      extensionName: extensionName,
      aliases: option.aliases,
    );
    if (rawValue != null) {
      return rawValue.toString();
    }
    return option.value;
  }

  /// Returns persisted settings under `"extensions"` in [config] for packages
  /// not in [activeExtensionNames], sorted lexicographically by package name
  /// and setting key.
  static Map<String, Map<String, Object?>> inactiveSavedExtensionSettings(
    Config config, {
    required Set<String> activeExtensionNames,
  }) {
    if (config.getValue(extensionsSettingsKey) case final Map<String, Object?> rawExtensions) {
      final packageNames = <String>[
        for (final String pkg in rawExtensions.keys)
          if (!activeExtensionNames.contains(pkg)) pkg,
      ]..sort();
      final result = <String, Map<String, Object?>>{};
      for (final pkg in packageNames) {
        if (rawExtensions[pkg] case final Map<String, Object?> pkgMap) {
          final List<String> sortedKeys = pkgMap.keys.toList()..sort();
          final entries = <String, Object?>{
            for (final String key in sortedKeys)
              if (pkgMap[key] != null) key: pkgMap[key],
          };
          if (entries.isNotEmpty) {
            result[pkg] = entries;
          }
        }
      }
      return result;
    }
    return const <String, Map<String, Object?>>{};
  }

  /// Queries [extension] for its declared feature flags, configuration options,
  /// and configuration actions, and returns a map of its owned keys to their
  /// resolved values (`environmentOverride` > `"extensions"` settings > default
  /// value; `bool` for feature flags, `String` for options and action keys,
  /// omitting unset keys).
  static Future<Map<String, Object?>> resolveConfigurationValues({
    required Config config,
    required Map<String, String> environment,
    required ConfigurationExtension extension,
    required String extensionName,
  }) async {
    final List<FeatureFlag> flags = await extension.getFeatureFlags();
    final List<ConfigOption> options = await extension.getConfigurations();
    final List<ConfigAction> actions = await extension.getConfigActions();
    final values = <String, Object?>{};
    for (final ConfigAction(:settingsKeys) in actions) {
      for (final key in settingsKeys) {
        final value = lookupSettingValue(config, key, extensionName: extensionName)?.toString();
        if (value != null) {
          values[key] = value;
        }
      }
    }
    for (final flag in flags) {
      values[flag.settingName] = resolveFeatureFlagValue(
        config,
        flag,
        environment: environment,
        extensionName: extensionName,
      );
    }
    for (final option in options) {
      final String? resolved = resolveConfigOptionValue(
        config,
        option,
        environment: environment,
        extensionName: extensionName,
      );
      if (resolved != null) {
        values[option.name] = resolved;
      }
    }
    return values;
  }

  /// Executes [action] on [group]'s extension with its scoped persisted
  /// settings from [config] (consulting only accepted [aliasesByOptionName] for
  /// [ConfigOption]s) and validates that every returned setting key belongs to
  /// the extension's declared [ConfigOption] names or
  /// [ConfigAction.settingsKeys].
  static Future<Map<String, String?>> runConfigAction({
    required ConfigAction action,
    required Map<String, List<String>> aliasesByOptionName,
    required Config config,
    required ExtensionSettingsGroup group,
  }) async {
    final featureFlagKeys = <String>{
      for (final FeatureFlag(:settingName) in group.featureFlags) settingName,
    };
    final currentSettings = <String, String?>{};
    final allowedKeys = <String>{};
    for (final ConfigOption(:name) in group.configOptions) {
      if (featureFlagKeys.contains(name)) {
        continue;
      }
      allowedKeys.add(name);
      final Object? rawValue = lookupSettingValue(
        config,
        name,
        extensionName: group.extensionName,
        aliases: aliasesByOptionName[name] ?? const <String>[],
      );
      if (rawValue != null) {
        currentSettings[name] = rawValue.toString();
      }
    }
    for (final String key in action.settingsKeys) {
      if (featureFlagKeys.contains(key) || !allowedKeys.add(key)) {
        continue;
      }
      final Object? rawValue = lookupSettingValue(config, key, extensionName: group.extensionName);
      if (rawValue != null) {
        currentSettings[key] = rawValue.toString();
      }
    }
    final Map<String, String?> updates = await group.extension.runConfigAction(
      action.name,
      currentSettings: currentSettings,
    );
    for (final String key in updates.keys) {
      if (!allowedKeys.contains(key)) {
        throw ToolExtensionException(
          'Extension "${group.extensionName}" config action "${action.name}" '
          'returned undeclared setting key "$key" (allowed: ${allowedKeys.toList()}).',
        );
      }
    }
    return updates;
  }

  /// Retrieves configuration settings grouped by extension name.
  Future<List<ExtensionSettingsGroup>> fetchExtensionSettings() async {
    _logger.printTrace(
      'ExtensionConfiguration fetching settings groups across ${extensions.length} extension(s)...',
    );
    final List<ExtensionSettingsGroup> groups = (await Future.wait(
      extensions.map((ConfigurationExtension ext) async {
        try {
          final String title = await ext.fetchTitle();
          final String extensionName = _extensionIdentifier(ext);
          final List<FeatureFlag> flags = await ext.getFeatureFlags();
          final List<ConfigOption> options = await ext.getConfigurations();
          final List<ConfigAction> actions = await ext.getConfigActions();
          return ExtensionSettingsGroup(
            configActions: actions,
            configOptions: options,
            extension: ext,
            extensionName: extensionName,
            featureFlags: flags,
            title: title,
          );
        } on ToolExtensionException catch (err) {
          _logger.printWarning('Extension "${_extensionIdentifier(ext)}": ${err.message}');
          return null;
        } on Object catch (err, stack) {
          _logger.printTrace(
            'Failed to fetch settings from extension "${ext.title}": $err\n$stack',
          );
          return null;
        }
      }),
    )).whereType<ExtensionSettingsGroup>().toList();
    _logger.printTrace('ExtensionConfiguration retrieved ${groups.length} settings group(s).');
    return groups;
  }
}

/// Handles host-side interactive terminal prompt RPCs (`terminal.promptForOption`
/// and `terminal.promptForInput`) for tool extensions.
class ExtensionTerminalPrompter {
  ExtensionTerminalPrompter({required this._toolContext});

  final ToolContext _toolContext;
  bool _isMachineMode = false;
  final _promptLock = Pool(1);

  Logger get _logger => _toolContext.logger;
  Stdio get _stdio => _toolContext.stdio;
  Terminal get _terminal => _toolContext.terminal;

  /// Marks the current CLI invocation as running in `--machine` mode so
  /// interactive terminal prompt RPCs fail fast with
  /// [ToolExtensionException.domainErrorCode].
  void enableMachineMode() {
    _isMachineMode = true;
  }

  void _ensureInteractiveTerminal() {
    if (_isMachineMode) {
      throw const ToolExtensionException(
        'Cannot prompt for user input when "--machine" is enabled.',
      );
    }
    if (!_terminal.stdinHasTerminal) {
      throw const ToolExtensionException(
        'Cannot prompt for user input in a non-interactive terminal.',
      );
    }
  }

  /// Handles a `terminal.promptForOption` RPC request from an extension isolate.
  Future<Map<String, Object?>> handlePromptForOption(Map<String, Object?> params) async {
    final String message;
    final List<String> options;
    final int? defaultChoiceIndex;
    try {
      message = params.requiredField<String>(ToolExtensionService.promptMessageParam);
      options = params.stringIterable(ToolExtensionService.promptOptionsParam).toList();
      defaultChoiceIndex = params.nullableField<int>(
        ToolExtensionService.promptDefaultChoiceIndexParam,
      );
    } on FormatException catch (e) {
      throw json_rpc.RpcException.invalidParams(e.message);
    }
    if (options.isEmpty) {
      throw json_rpc.RpcException.invalidParams(
        'Field "${ToolExtensionService.promptOptionsParam}" must not be empty.',
      );
    }
    if (defaultChoiceIndex != null &&
        (defaultChoiceIndex < 0 || defaultChoiceIndex >= options.length)) {
      throw json_rpc.RpcException.invalidParams(
        'Default choice index $defaultChoiceIndex is out of range for ${options.length} option(s).',
      );
    }
    return _promptLock.withResource(() async {
      _ensureInteractiveTerminal();
      for (final (int i, String option) in options.indexed) {
        final defaultSuffix = i == defaultChoiceIndex ? ' (default)' : '';
        _logger.printStatus('[${i + 1}] $option$defaultSuffix');
      }
      final String choice;
      try {
        choice = await _terminal.readNumberedChoiceLine(
          defaultChoiceIndex: defaultChoiceIndex,
          logger: _logger,
          onInvalidInput: () => _logger.printStatus(
            'Please enter a number between 1 and ${options.length}, or "q" to quit.',
          ),
          optionCount: options.length,
          prompt: '$message (or "q" to quit)',
        );
      } on StateError {
        return <String, Object?>{ToolExtensionService.promptSelectedIndexKey: null};
      }
      final int? selectedIndex = choice.toLowerCase() == 'q' ? null : int.parse(choice) - 1;
      return <String, Object?>{ToolExtensionService.promptSelectedIndexKey: selectedIndex};
    });
  }

  /// Handles a `terminal.promptForInput` RPC request from an extension isolate.
  Future<Map<String, Object?>> handlePromptForInput(Map<String, Object?> params) async {
    final String message;
    final String? defaultValue;
    final bool echo;
    try {
      message = params.requiredField<String>(ToolExtensionService.promptMessageParam);
      defaultValue = params.nullableField<String>(ToolExtensionService.promptDefaultValueParam);
      echo = params.optionalField<bool>(ToolExtensionService.promptEchoParam, defaultValue: true);
    } on FormatException catch (e) {
      throw json_rpc.RpcException.invalidParams(e.message);
    }
    return _promptLock.withResource(() async {
      _ensureInteractiveTerminal();

      Stdin? rawStdin;
      bool? previousEchoMode;
      if (!echo) {
        if (_stdio.stdin case final Stdin stdin) {
          try {
            previousEchoMode = stdin.echoMode;
            stdin.echoMode = false;
            rawStdin = stdin;
          } on StdinException {
            // Fail closed below.
          }
        }
        if (rawStdin == null) {
          throw const ToolExtensionException('Cannot disable terminal echo for hidden input.');
        }
      }
      final formattedPrompt = defaultValue != null && defaultValue.isNotEmpty
          ? '$message [$defaultValue]: '
          : '$message: ';
      String? line;
      try {
        _logger.printStatus(formattedPrompt, emphasis: true, newline: false);
        line = await _terminal.readLine();
      } on StateError {
        line = null;
      } finally {
        if (rawStdin != null && previousEchoMode != null) {
          try {
            rawStdin.echoMode = previousEchoMode;
          } on StdinException {
            // Ignore if stdin closed before echoMode was restored.
          }
          _logger.printStatus('');
        }
      }

      if (line == null) {
        return <String, Object?>{ToolExtensionService.promptValueKey: null};
      }
      final String resolvedValue = line.isEmpty && defaultValue != null ? defaultValue : line;
      return <String, Object?>{ToolExtensionService.promptValueKey: resolvedValue};
    });
  }
}

/// A host-side [ConfigurationExtension] client adapter that delegates RPC queries to an [ExtensionConnection].
final class ConfigurationExtensionClient extends ConfigurationExtension {
  ConfigurationExtensionClient(
    this.connection, {
    required this._logger,
    this._defaultTitle = 'Tool Extension Configuration',
  });

  /// The active extension isolate connection.
  final ExtensionConnection connection;
  final String _defaultTitle;
  final Logger _logger;
  String? _titleCache;

  @override
  String get title => _titleCache ?? _defaultTitle;

  @override
  Future<String> fetchTitle() async {
    if (_titleCache != null) {
      return _titleCache!;
    }
    _logger.printTrace(
      'ConfigurationExtensionClient fetching title via RPC ("${ConfigurationExtension.getTitleMethod}")...',
    );
    try {
      final Object? response = await connection.sendRequest(ConfigurationExtension.getTitleMethod);
      if (response case final String title) {
        _titleCache = title;
      } else {
        _logger.printTrace(
          'ConfigurationExtensionClient received invalid title response: $response',
        );
      }
    } on ToolExtensionException catch (err) {
      _logger.printWarning('Extension "${connection.extensionName}": ${err.message}');
    } on Object catch (err, stack) {
      _logger.printTrace('ConfigurationExtensionClient failed to fetch title: $err\n$stack');
    }
    return _titleCache ?? _defaultTitle;
  }

  Future<List<T>> _fetchList<T>(
    String method,
    String entityName,
    List<T> Function(List<Object?>) listFromJson,
  ) async {
    _logger.printTrace('ConfigurationExtensionClient fetching $entityName via RPC ("$method")...');
    try {
      final Object? rawResult = await connection.sendRequest(method);
      if (rawResult case final List<Object?> list) {
        final results = List<T>.unmodifiable(listFromJson(list));
        _logger.printTrace(
          'ConfigurationExtensionClient received ${results.length} $entityName via RPC.',
        );
        return results;
      }
      throw ToolExtensionException(
        'Extension "${connection.extensionName}" returned an invalid $entityName response for '
        '"$method": expected List, got ${rawResult.runtimeType}.',
      );
    } on ToolExtensionException {
      rethrow;
    } on FormatException catch (err) {
      throw ToolExtensionException(
        'Extension "${connection.extensionName}" returned malformed $entityName for "$method": '
        '${err.message}',
      );
    } on Object catch (err) {
      throw ToolExtensionException(
        'Failed to fetch $entityName from extension "${connection.extensionName}": $err',
      );
    }
  }

  @override
  Future<List<FeatureFlag>> getFeatureFlags() => _fetchList(
    ConfigurationExtension.getFeatureFlagsMethod,
    'feature flag(s)',
    FeatureFlag.listFromJson,
  );

  @override
  Future<List<ConfigOption>> getConfigurations() => _fetchList(
    ConfigurationExtension.getConfigurationsMethod,
    'config option(s)',
    ConfigOption.listFromJson,
  );

  @override
  Future<List<ConfigAction>> getConfigActions() => _fetchList(
    ConfigurationExtension.getConfigActionsMethod,
    'config action(s)',
    ConfigAction.listFromJson,
  );

  @override
  Future<Map<String, String?>> runConfigAction(
    String name, {
    required Map<String, String?> currentSettings,
  }) async {
    _logger.printTrace(
      'ConfigurationExtensionClient running config action "$name" via RPC ("${ConfigurationExtension.runConfigActionMethod}")...',
    );
    final Object? rawResult;
    try {
      rawResult = await connection.sendRequest(
        ConfigurationExtension.runConfigActionMethod,
        params: <String, Object?>{
          ConfigurationExtension.actionNameParam: name,
          ConfigurationExtension.currentSettingsParam: currentSettings,
        },
        timeout: null,
      );
    } on ExtensionCrashException catch (error) {
      throw ToolExtensionException(
        'Extension "${connection.extensionName}" config action "$name" failed: ${error.message}',
      );
    } on json_rpc.RpcException catch (error) {
      throw ToolExtensionException(
        'Extension "${connection.extensionName}" config action "$name" failed: ${error.message}',
      );
    } on StateError catch (error) {
      throw ToolExtensionException(
        'Extension "${connection.extensionName}" config action "$name" failed: ${error.message}',
      );
    }
    if (rawResult is! Map<String, Object?>) {
      throw ToolExtensionException(
        'Extension "${connection.extensionName}" returned an invalid response for "${ConfigurationExtension.runConfigActionMethod}".',
      );
    }
    return <String, String?>{
      for (final MapEntry(:String key, :Object? value) in rawResult.entries)
        key: switch (value) {
          final String? stringValue => stringValue,
          _ => throw ToolExtensionException(
            'Extension "${connection.extensionName}" returned a non-string value for setting "$key" '
            'from "${ConfigurationExtension.runConfigActionMethod}".',
          ),
        },
    };
  }
}
