// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_core/flutter_tools_core.dart' show ExtensionPlugin;
import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as path; // flutter_ignore: package_path_import
import 'package:pool/pool.dart';
import 'package:pub_semver/pub_semver.dart' as semver;
import 'package:unified_analytics/unified_analytics.dart';
import 'package:yaml/yaml.dart';

import 'android/gradle.dart';
import 'base/common.dart';
import 'base/error_handling_io.dart';
import 'base/file_system.dart';
import 'base/logger.dart';
import 'base/os.dart';
import 'base/platform.dart';
import 'base/template.dart';
import 'base/time.dart';
import 'base/utils.dart';
import 'base/version.dart';
import 'build_info.dart';
import 'context/tool_context.dart';
import 'convert.dart';
import 'dart/language_version.dart';
import 'dart/package_map.dart';
import 'darwin/darwin.dart';
import 'features.dart';
import 'macos/cocoapods.dart';
import 'macos/darwin_dependency_management.dart';
import 'macos/swift_package_manager.dart';
import 'package_graph.dart';
import 'platform_plugins.dart';
import 'plugins.dart';
import 'project.dart';
import 'version.dart';

/// Cache of parsed pubspec YAML content keyed by package root URI string.
///
/// Pre-built once per workspace via [buildPubspecCache] and passed to
/// [findPlugins] to avoid re-reading the same pubspec files for every
/// workspace project during `flutter pub get`.
///
/// A `null` value stored under a key means the package's `pubspec.yaml` was
/// missing or could not be parsed — i.e. "looked up, no valid pubspec". An
/// absent key means the package was not included in the cache at all (e.g.
/// [buildPubspecCache] was not called for it), and a file-system fallback
/// should be used instead.
typedef PubspecCache = Map<String, YamlMap?>;

/// Builds a [PubspecCache] for all packages in [packageConfig].
///
/// Reads pubspec.yaml files concurrently, capped at 16 parallel reads to
/// avoid exhausting file descriptors on large workspaces.
Future<PubspecCache> buildPubspecCache(
  PackageConfig packageConfig, {
  required FileSystem fileSystem,
  required Logger logger,
}) async {
  final cache = <String, YamlMap?>{};
  await Pool(64).forEach<Package, void>(packageConfig.packages, (Package package) async {
    final key = package.root.toString();
    final File pubspecFile = fileSystem.file(package.root.resolve('pubspec.yaml'));
    if (!pubspecFile.existsSync()) {
      cache[key] = null;
      return;
    }
    try {
      final Object? parsed = loadYaml(await pubspecFile.readAsString());
      cache[key] = parsed is YamlMap ? parsed : null;
    } on YamlException catch (err) {
      logger.printTrace('Failed to parse pubspec.yaml for ${package.name}: $err');
      cache[key] = null;
    } on FileSystemException catch (err) {
      logger.printTrace('Failed to read pubspec.yaml for ${package.name}: $err');
      cache[key] = null;
    }
  }).drain<void>();
  return cache;
}

Future<bool> _fileContentsUnchanged(File file, String renderedTemplate) async {
  if (!file.existsSync()) {
    return false;
  }
  final List<int> fileBytes = await file.readAsBytes();
  return listEquals(fileBytes, renderedTemplate.codeUnits);
}

Future<void> _renderTemplateToFile(
  String template,
  Object? context,
  File file,
  TemplateRenderer templateRenderer, {
  required Logger logger,
}) async {
  final String renderedTemplate = templateRenderer.renderString(template, context);
  if (await _fileContentsUnchanged(file, renderedTemplate)) {
    logger.printTrace('Skipping generating ${file.basename} because it is up-to-date.');
    return;
  }
  await file.create(recursive: true);
  await file.writeAsString(renderedTemplate);
}

Future<Plugin?> _pluginFromPackage(
  String name,
  Uri packageRoot,
  Set<String> appDependencies, {
  required FileSystem fileSystem,
  required bool isDevDependency,
  required Logger logger,
  Iterable<String> extraPlatformKeys = const <String>[],
  PubspecCache? pubspecCache,
}) async {
  YamlMap? pubspec;
  // Use containsKey rather than a null check so that a cached null (meaning
  // "pubspec.yaml is missing or unparseable") is distinguished from a cache
  // miss (key absent), which falls back to reading the file from disk
  if (pubspecCache != null && pubspecCache.containsKey(packageRoot.toString())) {
    pubspec = pubspecCache[packageRoot.toString()];
  } else {
    final File pubspecFile = fileSystem.file(packageRoot.resolve('pubspec.yaml'));
    if (!pubspecFile.existsSync()) {
      return null;
    }
    try {
      final Object? parsed = loadYaml(await pubspecFile.readAsString());
      pubspec = parsed is YamlMap ? parsed : null;
    } on YamlException catch (err) {
      logger.printTrace('Failed to parse plugin manifest for $name: $err');
      // Do nothing, potentially not a plugin.
    } on FileSystemException catch (err) {
      logger.printTrace('Failed to read plugin manifest for $name: $err');
      // Do nothing, potentially not a plugin.
    }
  }
  if (pubspec == null) {
    return null;
  }
  final Object? flutterConfig = pubspec['flutter'];
  if (flutterConfig == null || flutterConfig is! YamlMap || !flutterConfig.containsKey('plugin')) {
    return null;
  }
  final flutterConstraintText = (pubspec['environment'] as YamlMap?)?['flutter'] as String?;
  final semver.VersionConstraint? flutterConstraint = flutterConstraintText == null
      ? null
      : semver.VersionConstraint.parse(flutterConstraintText);
  final String packageRootPath = fileSystem.path.fromUri(packageRoot);
  final dependencies = pubspec['dependencies'] as YamlMap?;
  logger.printTrace('Found plugin $name at $packageRootPath');
  return Plugin.fromYaml(
    name,
    packageRootPath,
    flutterConfig['plugin'] as YamlMap?,
    flutterConstraint,
    dependencies == null ? <String>[] : <String>[...dependencies.keys.cast<String>()],
    appDependencies: appDependencies,
    extraPlatformKeys: extraPlatformKeys,
    isDevDependency: isDevDependency,
  );
}

/// Returns a list of all plugins to be registered with the provided [project].
///
/// If [throwOnError] is `true`, an empty package configuration is an error.
Future<List<Plugin>> findPlugins(
  FlutterProject project, {
  required Logger logger,
  Iterable<String> extraPlatformKeys = const <String>[],
  PackageConfig? packageConfig,
  PackageGraph? packageGraph,
  PubspecCache? pubspecCache,
  bool throwOnError = true,
}) async {
  final plugins = <Plugin>[];
  final FileSystem fs = project.directory.fileSystem;

  // Shared workspace resources (packageGraph, packageConfig) are only valid
  // when the project is actually a member of the workspace — i.e. its name
  // appears in the shared graph. Outside a workspace we load project-specific
  // resources instead.
  final bool useSharedResources =
      packageGraph != null && packageGraph.dependencies.containsKey(project.manifest.appName);

  final PackageConfig resolvedPackageConfig;
  if (useSharedResources && packageConfig != null) {
    resolvedPackageConfig = packageConfig;
  } else {
    final File packageConfigFile = findPackageConfigFileOrDefault(project.directory);
    resolvedPackageConfig = await loadPackageConfigWithLogging(
      packageConfigFile,
      logger: logger,
      throwOnError: throwOnError,
    );
  }
  final List<Dependency> transitiveDependencies = computeTransitiveDependencies(
    project,
    resolvedPackageConfig,
    packageGraph: useSharedResources ? packageGraph : null,
  );
  for (final dependency in transitiveDependencies) {
    final String packageName = dependency.name;
    final Package? package = resolvedPackageConfig[packageName];
    if (package == null) {
      if (throwOnError) {
        throwToolExit('Could not locate package:$packageName. Try running `flutter pub get`');
      } else {
        logger.printTrace('Could not locate package:$packageName');
        continue;
      }
    }
    final Plugin? plugin = await _pluginFromPackage(
      packageName,
      dependency.rootUri,
      project.manifest.dependencies,
      extraPlatformKeys: extraPlatformKeys,
      isDevDependency: dependency.isExclusiveDevDependency,
      logger: logger,
      fileSystem: fs,
      pubspecCache: pubspecCache,
    );
    if (plugin != null) {
      plugins.add(plugin);
    }
  }
  return sortByDependencies(plugins);
}

/// Sorts [plugins] according to their dependency graph so that dependencies
/// are listed before dependent plugins.
///
/// If multiple plugins have no dependency relationship with each other, they are
/// sorted alphabetically by name to keep ordering stable and deterministic.
/// If dependency cycles exist, cycles are broken predictably.
List<Plugin> sortByDependencies(Iterable<Plugin> plugins) {
  final pluginMap = <String, Plugin>{for (final Plugin p in plugins) p.name: p};
  if (pluginMap.length <= 1) {
    return plugins.toList();
  }

  final inDegree = <String, int>{};
  final dependents = <String, List<String>>{
    for (final String name in pluginMap.keys) name: <String>[],
  };

  for (final Plugin p in pluginMap.values) {
    final Set<String> directDeps = p.dependencies
        .where((String dep) => dep != p.name && pluginMap.containsKey(dep))
        .toSet();
    inDegree[p.name] = directDeps.length;
    for (final dep in directDeps) {
      dependents[dep]!.add(p.name);
    }
  }

  final List<String> available =
      inDegree.entries
          .where((MapEntry<String, int> entry) => entry.value == 0)
          .map((MapEntry<String, int> entry) => entry.key)
          .toList()
        ..sort();

  final sortedPlugins = <Plugin>[];
  final placed = <String>{};

  while (placed.length < pluginMap.length) {
    if (available.isEmpty) {
      // Cycle detected among remaining unplaced plugins.
      // Select the unplaced plugin with smallest in-degree, breaking ties alphabetically.
      final List<String> unplaced = pluginMap.keys
          .where((String k) => !placed.contains(k))
          .toList();
      unplaced.sort((String a, String b) {
        final int degComp = inDegree[a]!.compareTo(inDegree[b]!);
        return degComp != 0 ? degComp : a.compareTo(b);
      });
      available.add(unplaced.first);
    }
    final String current = available.removeAt(0);
    if (placed.add(current)) {
      sortedPlugins.add(pluginMap[current]!);
      final newlyAvailable = <String>[];
      for (final String dependent in dependents[current]!) {
        inDegree[dependent] = inDegree[dependent]! - 1;
        if (inDegree[dependent] == 0 && !placed.contains(dependent)) {
          newlyAvailable.add(dependent);
        }
      }
      if (newlyAvailable.isNotEmpty) {
        available.addAll(newlyAvailable);
        available.sort();
      }
    }
  }

  return sortedPlugins;
}

/// Plugin resolution type to determine the injection mechanism.
enum _PluginResolutionType { dart, nativeOrDart }

// Key strings for the .flutter-plugins-dependencies file.
const _kFlutterPluginsPluginListKey = 'plugins';
const _kFlutterPluginsNameKey = 'name';
const _kFlutterPluginsPathKey = 'path';
const _kFlutterPluginsDependenciesKey = 'dependencies';
const _kFlutterPluginsHasNativeBuildKey = 'native_build';
const _kFlutterPluginsSharedDarwinSource = 'shared_darwin_source';
const _kFlutterPluginsDevDependencyKey = 'dev_dependency';

/// Writes the .flutter-plugins-dependencies file based on the list of plugins.
/// If there aren't any plugins, then the files aren't written to disk. The resulting
/// file looks something like this (order of keys is not guaranteed):
/// {
///   "info": "This is a generated file; do not edit or check into version control.",
///   "plugins": {
///     "ios": [
///       {
///         "name": "test",
///         "path": "test_path",
///         "dependencies": [
///           "plugin-a",
///           "plugin-b"
///         ],
///         "native_build": true
///       }
///     ],
///     "android": [],
///     "macos": [],
///     "linux": [],
///     "windows": [],
///     "web": []
///   },
///   "dependencyGraph": [
///     {
///       "name": "plugin-a",
///       "dependencies": [
///         "plugin-b",
///         "plugin-c"
///       ]
///     },
///     {
///       "name": "plugin-b",
///       "dependencies": [
///         "plugin-c"
///       ]
///     },
///     {
///       "name": "plugin-c",
///       "dependencies": []
///     }
///   ],
///   "date_created": "1970-01-01 00:00:00.000",
///   "version": "0.0.0-unknown"
/// }
///
///
/// Finally, returns `true` if the plugins list has changed, otherwise returns `false`.
bool _writeFlutterPluginsList(
  FlutterProject project,
  List<Plugin> plugins, {
  required bool swiftPackageManagerEnabledIos,
  required bool swiftPackageManagerEnabledMacos,
  required ToolContext toolContext,
}) {
  final ToolContext(
    :FileSystemUtils fileSystemUtils,
    :FlutterVersion flutterVersion,
    :Logger logger,
    :SystemClock systemClock,
  ) = toolContext;
  final File pluginsFile = project.flutterPluginsDependenciesFile;
  if (plugins.isEmpty) {
    return ErrorHandlingFileSystem.deleteIfExists(pluginsFile);
  }

  final Iterable<String> platformKeys = <String>[
    project.ios.pluginConfigKey,
    project.android.pluginConfigKey,
    project.macos.pluginConfigKey,
    project.linux.pluginConfigKey,
    project.windows.pluginConfigKey,
    project.web.pluginConfigKey,
  ];

  final Map<String, List<Plugin>> resolvedPlatformPlugins = _resolvePluginImplementations(
    plugins,
    logger: logger,
    pluginResolutionType: _PluginResolutionType.nativeOrDart,
  );

  final pluginsMap = <String, Object>{};
  for (final platformKey in platformKeys) {
    pluginsMap[platformKey] = _createPluginMapOfPlatform(
      resolvedPlatformPlugins[platformKey] ?? <Plugin>[],
      platformKey,
      fileSystemUtils: fileSystemUtils,
    );
  }

  final result = <String, Object>{};

  result['info'] = 'This is a generated file; do not edit or check into version control.';
  result[_kFlutterPluginsPluginListKey] = pluginsMap;

  /// The dependencyGraph object is kept for backwards compatibility, but
  /// should be removed once migration is complete.
  /// https://github.com/flutter/flutter/issues/48918
  result['dependencyGraph'] = _createPluginLegacyDependencyGraph(plugins);
  result['date_created'] = systemClock.now().toString();
  result['version'] = flutterVersion.frameworkVersion;

  result['swift_package_manager_enabled'] = <String, bool>{
    FlutterDarwinPlatform.ios.name: swiftPackageManagerEnabledIos,
    FlutterDarwinPlatform.macos.name: swiftPackageManagerEnabledMacos,
  };

  // Only write the plugins file if its content have changed. This ensures
  // that flutter assemble targets that depend on this file aren't invalidated
  // unnecessarily.
  final (:bool pluginsChanged, :bool contentsChanged) = _detectFlutterPluginsListChanges(
    pluginsFile,
    result,
  );
  if (pluginsChanged || contentsChanged) {
    final String pluginFileContent = json.encode(result);
    pluginsFile.writeAsStringSync(pluginFileContent, flush: true);
  }

  return pluginsChanged;
}

/// Find what has changed in the `.flutter-plugins-dependencies` JSON file.
///
/// `pluginsChanged` is `true` if anything changed in the `plugins` property.
/// This indicates that platform-specific tooling like `pod install` should be
/// re-run.
///
/// `contentsChanged` is `true` if [newJson] has changes that should be
/// saved to disk.
({bool pluginsChanged, bool contentsChanged}) _detectFlutterPluginsListChanges(
  File pluginsFile,
  Map<String, Object> newJson,
) {
  final String? oldPluginsFileStringContent = _readFileContent(pluginsFile);
  if (oldPluginsFileStringContent == null) {
    return (pluginsChanged: true, contentsChanged: true);
  }

  try {
    final Object? oldJson = jsonDecode(oldPluginsFileStringContent);
    if (oldJson is! Map<String, Object?>) {
      return (pluginsChanged: true, contentsChanged: true);
    }

    // Check if plugins changed.
    final String jsonOfNewPluginsMap = jsonEncode(newJson[_kFlutterPluginsPluginListKey]);
    final String jsonOfOldPluginsMap = jsonEncode(oldJson[_kFlutterPluginsPluginListKey]);
    if (jsonOfNewPluginsMap != jsonOfOldPluginsMap) {
      return (pluginsChanged: true, contentsChanged: true);
    }

    // Create a copy of the new JSON so that the input isn't mutated when we
    // drop properties that should be ignored.
    final newJsonCopy = <String, Object?>{...newJson};

    // The 'info' property is a comment that doesn't affect functionality.
    // The 'dependencyGraph' property is deprecated and shouldn't be used.
    // The 'date_created' property is always updated.
    // The 'plugins' property has already been checked by the logic above.
    const ignoredKeys = <String>[
      'info',
      'dependencyGraph',
      'date_created',
      _kFlutterPluginsPluginListKey,
    ];
    for (final key in ignoredKeys) {
      oldJson.remove(key);
      newJsonCopy.remove(key);
    }

    final String old = jsonEncode(oldJson);
    final String updated = jsonEncode(newJsonCopy);

    return (pluginsChanged: false, contentsChanged: old != updated);
  } on FormatException catch (_) {
    return (pluginsChanged: true, contentsChanged: true);
  }
}

/// Creates a map representation of the [plugins] for those supported by [platformKey].
/// All given [plugins] must provide an implementation for the [platformKey].
List<Map<String, Object>> _createPluginMapOfPlatform(
  List<Plugin> plugins,
  String platformKey, {
  required FileSystemUtils fileSystemUtils,
}) {
  final Set<String> pluginNames = plugins.map((Plugin plugin) => plugin.name).toSet();
  final pluginInfo = <Map<String, Object>>[];
  for (final plugin in plugins) {
    assert(
      plugin.platforms[platformKey] != null,
      'Plugin ${plugin.name} does not provide an implementation for $platformKey.',
    );
    final PluginPlatform platformPlugin = plugin.platforms[platformKey]!;
    pluginInfo.add(<String, Object>{
      _kFlutterPluginsNameKey: plugin.name,
      _kFlutterPluginsPathKey: fileSystemUtils.escapePath(plugin.path),
      if (platformPlugin is DarwinPlugin && (platformPlugin as DarwinPlugin).sharedDarwinSource)
        _kFlutterPluginsSharedDarwinSource: (platformPlugin as DarwinPlugin).sharedDarwinSource,
      if (platformPlugin is NativePlugin)
        _kFlutterPluginsHasNativeBuildKey:
            (platformPlugin as NativePlugin).hasMethodChannel() ||
            (platformPlugin as NativePlugin).hasFfi(),
      _kFlutterPluginsDependenciesKey: <String>[...plugin.dependencies.where(pluginNames.contains)],
      _kFlutterPluginsDevDependencyKey: plugin.isDevDependency,
    });
  }
  return pluginInfo;
}

List<Object?> _createPluginLegacyDependencyGraph(List<Plugin> plugins) {
  final directAppDependencies = <Object>[];

  final Set<String> pluginNames = plugins.map((Plugin plugin) => plugin.name).toSet();
  for (final plugin in plugins) {
    directAppDependencies.add(<String, Object>{
      'name': plugin.name,
      // Extract the plugin dependencies which happen to be plugins.
      'dependencies': <String>[...plugin.dependencies.where(pluginNames.contains)],
    });
  }
  return directAppDependencies;
}

/// Returns the contents of [File] or `null` if that file does not exist.
String? _readFileContent(File file) {
  return file.existsSync() ? file.readAsStringSync() : null;
}

const _androidPluginRegistryTemplateNewEmbedding = '''
package io.flutter.plugins;

import androidx.annotation.Keep;
import androidx.annotation.NonNull;
import io.flutter.Log;

import io.flutter.embedding.engine.FlutterEngine;

/**
 * Generated file. Do not edit.
 * This file is generated by the Flutter tool based on the
 * plugins that support the Android platform.
 */
@Keep
public final class GeneratedPluginRegistrant {
  private static final String TAG = "GeneratedPluginRegistrant";
  public static void registerWith(@NonNull FlutterEngine flutterEngine) {
{{#methodChannelPlugins}}
  {{#supportsEmbeddingV2}}
    try {
      flutterEngine.getPlugins().add(new {{package}}.{{class}}());
    } catch (Exception e) {
      Log.e(TAG, "Error registering plugin {{name}}, {{package}}.{{class}}", e);
    }
  {{/supportsEmbeddingV2}}
{{/methodChannelPlugins}}
  }
}
''';

List<Map<String, Object?>> _extractPlatformMaps(
  Iterable<Plugin> plugins,
  String type, {
  required FileSystem fileSystem,
}) {
  return <Map<String, Object?>>[
    for (final Plugin plugin in plugins)
      if (plugin.platforms[type] case final PluginPlatform platformPlugin)
        platformPlugin.toMap(fileSystem: fileSystem),
  ];
}

Future<void> _writeAndroidPluginRegistrant(
  FlutterProject project,
  List<Plugin> plugins, {
  required Logger logger,
  required TemplateRenderer templateRenderer,
}) async {
  final FileSystem fs = project.directory.fileSystem;
  final List<Plugin> methodChannelPlugins = _filterMethodChannelPlugins(
    plugins,
    AndroidPlugin.kConfigKey,
  );
  final List<Map<String, Object?>> androidPlugins = _extractPlatformMaps(
    methodChannelPlugins,
    AndroidPlugin.kConfigKey,
    fileSystem: fs,
  );

  final templateContext = <String, Object>{
    'methodChannelPlugins': androidPlugins,
    'androidX': isAppUsingAndroidX(project.android.hostAppGradleRoot),
  };
  final String javaSourcePath = fs.path.join(
    project.android.pluginRegistrantHost.path,
    'src',
    'main',
    'java',
  );
  final String registryPath = fs.path.join(
    javaSourcePath,
    'io',
    'flutter',
    'plugins',
    'GeneratedPluginRegistrant.java',
  );
  const String templateContent = _androidPluginRegistryTemplateNewEmbedding;
  logger.printTrace('Generating $registryPath');
  await _renderTemplateToFile(
    templateContent,
    templateContext,
    fs.file(registryPath),
    templateRenderer,
    logger: logger,
  );
}

const _iosSwiftPluginRegistryTemplate = '''
//
//  Generated file. Do not edit.
//
import {{framework}}
import UIKit

{{#methodChannelPlugins}}
import {{name}}
{{/methodChannelPlugins}}

@objc public class GeneratedPluginRegistrant: NSObject {
    @objc public static func register(with registry: FlutterPluginRegistry) {
        {{#methodChannelPlugins}}
        if let {{classVar}} = registry.registrar(forPlugin: "{{prefix}}{{class}}") {
            {{prefix}}{{class}}.register(with: {{classVar}})
        }
        {{/methodChannelPlugins}}
    }
}
''';

const _objcPluginRegistryHeaderTemplate = '''
//
//  Generated file. Do not edit.
//

// clang-format off

#ifndef GeneratedPluginRegistrant_h
#define GeneratedPluginRegistrant_h

#import <{{framework}}/{{framework}}.h>

NS_ASSUME_NONNULL_BEGIN

@interface GeneratedPluginRegistrant : NSObject
+ (void)registerWithRegistry:(NSObject<FlutterPluginRegistry>*)registry;
@end

NS_ASSUME_NONNULL_END
#endif /* GeneratedPluginRegistrant_h */
''';

const _objcPluginRegistryImplementationTemplate = '''
//
//  Generated file. Do not edit.
//

// clang-format off

#import "GeneratedPluginRegistrant.h"

{{#methodChannelPlugins}}
#if __has_include(<{{name}}/{{class}}.h>)
#import <{{name}}/{{class}}.h>
#else
@import {{name}};
#endif

{{/methodChannelPlugins}}
@implementation GeneratedPluginRegistrant

+ (void)registerWithRegistry:(NSObject<FlutterPluginRegistry>*)registry {
{{#methodChannelPlugins}}
  [{{prefix}}{{class}} registerWithRegistrar:[registry registrarForPlugin:@"{{prefix}}{{class}}"]];
{{/methodChannelPlugins}}
}

@end
''';

const _macosSwiftPluginRegistryTemplate = '''
//
//  Generated file. Do not edit.
//

import {{framework}}
import Foundation

{{#methodChannelPlugins}}
import {{name}}
{{/methodChannelPlugins}}

{{#public}}
public func RegisterGeneratedPlugins(registry: FlutterPluginRegistry) {
{{/public}}
{{^public}}
func RegisterGeneratedPlugins(registry: FlutterPluginRegistry) {
{{/public}}
  {{#methodChannelPlugins}}
  {{class}}.register(with: registry.registrar(forPlugin: "{{class}}"))
{{/methodChannelPlugins}}
}
''';

const _pluginRegistrantPodspecTemplate = '''
#
# Generated file, do not edit.
#

Pod::Spec.new do |s|
  s.name             = 'FlutterPluginRegistrant'
  s.version          = '0.0.1'
  s.summary          = 'Registers plugins with your Flutter app'
  s.description      = <<-DESC
Depends on all your plugins, and provides a function to register them.
                       DESC
  s.homepage         = 'https://flutter.dev'
  s.license          = { :type => 'BSD' }
  s.author           = { 'Flutter Dev Team' => 'flutter-dev@googlegroups.com' }
  s.{{os}}.deployment_target = '{{deploymentTarget}}'
  s.source_files =  "Classes", "Classes/**/*.{h,m}"
  s.source           = { :path => '.' }
  s.public_header_files = './Classes/**/*.h'
  s.static_framework    = true
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.dependency '{{framework}}'
  {{#methodChannelPlugins}}
  s.dependency '{{name}}'
  {{/methodChannelPlugins}}
end
''';

const _noopDartPluginRegistryTemplate = '''
// Flutter web plugin registrant file.
//
// Generated file. Do not edit.
//

// ignore_for_file: type=lint

void registerPlugins() {}
''';

const _dartPluginRegistryTemplate = '''
// Flutter web plugin registrant file.
//
// Generated file. Do not edit.
//

// @dart = 2.13
// ignore_for_file: type=lint

{{#methodChannelPlugins}}
import 'package:{{name}}/{{file}}';
{{/methodChannelPlugins}}
import 'package:flutter_web_plugins/flutter_web_plugins.dart';

void registerPlugins([final Registrar? pluginRegistrar]) {
  final Registrar registrar = pluginRegistrar ?? webPluginRegistrar;
{{#methodChannelPlugins}}
  {{class}}.registerWith(registrar);
{{/methodChannelPlugins}}
  registrar.registerMessageHandler();
}
''';

const _cppPluginRegistryHeaderTemplate = '''
//
//  Generated file. Do not edit.
//

// clang-format off

#ifndef GENERATED_PLUGIN_REGISTRANT_
#define GENERATED_PLUGIN_REGISTRANT_

#include <flutter/plugin_registry.h>

// Registers Flutter plugins.
void RegisterPlugins(flutter::PluginRegistry* registry);

#endif  // GENERATED_PLUGIN_REGISTRANT_
''';

const _cppPluginRegistryImplementationTemplate = '''
//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

{{#methodChannelPlugins}}
#include <{{name}}/{{filename}}.h>
{{/methodChannelPlugins}}

void RegisterPlugins(flutter::PluginRegistry* registry) {
{{#methodChannelPlugins}}
  {{class}}RegisterWithRegistrar(
      registry->GetRegistrarForPlugin("{{class}}"));
{{/methodChannelPlugins}}
}
''';

const _linuxPluginRegistryHeaderTemplate = '''
//
//  Generated file. Do not edit.
//

// clang-format off

#ifndef GENERATED_PLUGIN_REGISTRANT_
#define GENERATED_PLUGIN_REGISTRANT_

#include <flutter_linux/flutter_linux.h>

// Registers Flutter plugins.
void fl_register_plugins(FlPluginRegistry* registry);

#endif  // GENERATED_PLUGIN_REGISTRANT_
''';

const _linuxPluginRegistryImplementationTemplate = '''
//
//  Generated file. Do not edit.
//

// clang-format off

#include "generated_plugin_registrant.h"

{{#methodChannelPlugins}}
#include <{{name}}/{{filename}}.h>
{{/methodChannelPlugins}}

void fl_register_plugins(FlPluginRegistry* registry) {
{{#methodChannelPlugins}}
  g_autoptr(FlPluginRegistrar) {{name}}_registrar =
      fl_plugin_registry_get_registrar_for_plugin(registry, "{{class}}");
  {{filename}}_register_with_registrar({{name}}_registrar);
{{/methodChannelPlugins}}
}
''';

const _pluginCmakefileTemplate = r'''
#
# Generated file, do not edit.
#

list(APPEND FLUTTER_PLUGIN_LIST
{{#methodChannelPlugins}}
  {{name}}
{{/methodChannelPlugins}}
)

list(APPEND FLUTTER_FFI_PLUGIN_LIST
{{#ffiPlugins}}
  {{name}}
{{/ffiPlugins}}
)

set(PLUGIN_BUNDLED_LIBRARIES)

foreach(plugin ${FLUTTER_PLUGIN_LIST})
  add_subdirectory({{pluginsDir}}/${plugin}/{{os}} plugins/${plugin})
  target_link_libraries(${BINARY_NAME} PRIVATE ${plugin}_plugin)
  list(APPEND PLUGIN_BUNDLED_LIBRARIES $<TARGET_FILE:${plugin}_plugin>)
  list(APPEND PLUGIN_BUNDLED_LIBRARIES ${${plugin}_bundled_libraries})
endforeach(plugin)

foreach(ffi_plugin ${FLUTTER_FFI_PLUGIN_LIST})
  add_subdirectory({{pluginsDir}}/${ffi_plugin}/{{os}} plugins/${ffi_plugin})
  list(APPEND PLUGIN_BUNDLED_LIBRARIES ${${ffi_plugin}_bundled_libraries})
endforeach(ffi_plugin)
''';

const _dartPluginRegisterWith = r'''
      try {
        {{importAlias}}.{{dartClass}}.registerWith();
      } catch (err) {
        print(
          '`{{pluginName}}` threw an error: $err. '
          'The app may not function as expected until you remove this plugin from pubspec.yaml'
        );
      }
''';

// TODO(egarciad): Evaluate merging the web and non-web plugin registry templates.
// https://github.com/flutter/flutter/issues/80406
const _dartPluginRegistryForNonWebTemplate =
    '''
//
// Generated file. Do not edit.
// This file is generated from template in file `flutter_tools/lib/src/flutter_plugins.dart`.
//

// @dart = {{dartLanguageVersion}}

import 'dart:io'; // flutter_ignore: dart_io_import.
{{#imports}}
import 'package:{{pluginName}}/{{dartFileName}}' as {{importAlias}};
{{/imports}}

@pragma('vm:entry-point')
class _PluginRegistrant {

  @pragma('vm:entry-point')
  static void register() {
    {{#customPlatforms}}
    if (const String.fromEnvironment('$kFlutterCustomPlatformDartDefine') == '{{platform}}') {
      {{#plugins}}
$_dartPluginRegisterWith
      {{/plugins}}
      return;
    }
    {{/customPlatforms}}
    if (Platform.isAndroid) {
      {{#android}}
$_dartPluginRegisterWith
      {{/android}}
    } else if (Platform.isIOS) {
      {{#ios}}
$_dartPluginRegisterWith
      {{/ios}}
    } else if (Platform.isLinux) {
      {{#linux}}
$_dartPluginRegisterWith
      {{/linux}}
    } else if (Platform.isMacOS) {
      {{#macos}}
$_dartPluginRegisterWith
      {{/macos}}
    } else if (Platform.isWindows) {
      {{#windows}}
$_dartPluginRegisterWith
      {{/windows}}
    }
  }
}
''';

Future<void> writeIOSPluginRegistrant(
  FlutterProject project,
  List<Plugin> plugins, {
  required Logger logger,
  required TemplateRenderer templateRenderer,
  File? swiftPluginRegistrant,
}) async {
  final List<Plugin> methodChannelPlugins = _filterMethodChannelPlugins(
    plugins,
    IOSPlugin.kConfigKey,
  );
  final List<Map<String, Object?>> iosPlugins = _extractPlatformMaps(
    methodChannelPlugins,
    IOSPlugin.kConfigKey,
    fileSystem: project.directory.fileSystem,
  );
  final context = <String, Object>{
    'os': FlutterDarwinPlatform.ios.name,
    'deploymentTarget': FlutterDarwinPlatform.ios.deploymentTarget().toString(),
    'framework': FlutterDarwinPlatform.ios.binaryName,
    'methodChannelPlugins': iosPlugins,
  };
  if (project.isModule) {
    final Directory registryDirectory = project.ios.pluginRegistrantHost;
    await _renderTemplateToFile(
      _pluginRegistrantPodspecTemplate,
      context,
      registryDirectory.childFile('FlutterPluginRegistrant.podspec'),
      templateRenderer,
      logger: logger,
    );
  }
  if (swiftPluginRegistrant != null) {
    return _renderTemplateToFile(
      _iosSwiftPluginRegistryTemplate,
      context,
      swiftPluginRegistrant,
      templateRenderer,
      logger: logger,
    );
  }
  await _renderTemplateToFile(
    _objcPluginRegistryHeaderTemplate,
    context,
    project.ios.pluginRegistrantHeader,
    templateRenderer,
    logger: logger,
  );
  await _renderTemplateToFile(
    _objcPluginRegistryImplementationTemplate,
    context,
    project.ios.pluginRegistrantImplementation,
    templateRenderer,
    logger: logger,
  );
}

/// The relative path from a project's main CMake file to the plugin symlink
/// directory to use in the generated plugin CMake file.
///
/// Because the generated file is checked in, it can't use absolute paths. It is
/// designed to be included by the main CMakeLists.txt, so it relative to
/// that file, rather than the generated file.
String _cmakeRelativePluginSymlinkDirectoryPath(CmakeBasedProject project) {
  final FileSystem fileSystem = project.pluginSymlinkDirectory.fileSystem;
  final String makefileDirPath = project.cmakeFile.parent.absolute.path;
  // CMake always uses posix-style path separators, regardless of the platform.
  final cmakePathContext = path.Context(style: path.Style.posix);
  final List<String> relativePathComponents = fileSystem.path.split(
    fileSystem.path.relative(project.pluginSymlinkDirectory.absolute.path, from: makefileDirPath),
  );
  return cmakePathContext.joinAll(relativePathComponents);
}

Future<void> _writeLinuxPluginFiles(
  FlutterProject project,
  List<Plugin> plugins, {
  required Logger logger,
  required TemplateRenderer templateRenderer,
}) async {
  final List<Plugin> methodChannelPlugins = _filterMethodChannelPlugins(
    plugins,
    LinuxPlugin.kConfigKey,
  );
  final List<Map<String, Object?>> linuxMethodChannelPlugins = _extractPlatformMaps(
    methodChannelPlugins,
    LinuxPlugin.kConfigKey,
    fileSystem: project.directory.fileSystem,
  );
  final List<Plugin> ffiPlugins = _filterFfiPlugins(plugins, LinuxPlugin.kConfigKey)
    ..removeWhere(methodChannelPlugins.contains);
  final List<Map<String, Object?>> linuxFfiPlugins = _extractPlatformMaps(
    ffiPlugins,
    LinuxPlugin.kConfigKey,
    fileSystem: project.directory.fileSystem,
  );
  final context = <String, Object>{
    'os': 'linux',
    'methodChannelPlugins': linuxMethodChannelPlugins,
    'ffiPlugins': linuxFfiPlugins,
    'pluginsDir': _cmakeRelativePluginSymlinkDirectoryPath(project.linux),
  };
  await _writeLinuxPluginRegistrant(
    project.linux.managedDirectory,
    context,
    logger: logger,
    templateRenderer: templateRenderer,
  );
  await _writePluginCmakefile(
    project.linux.generatedPluginCmakeFile,
    context,
    templateRenderer,
    logger: logger,
  );
}

Future<void> _writeLinuxPluginRegistrant(
  Directory destination,
  Map<String, Object> templateContext, {
  required Logger logger,
  required TemplateRenderer templateRenderer,
}) async {
  await _renderTemplateToFile(
    _linuxPluginRegistryHeaderTemplate,
    templateContext,
    destination.childFile('generated_plugin_registrant.h'),
    templateRenderer,
    logger: logger,
  );
  await _renderTemplateToFile(
    _linuxPluginRegistryImplementationTemplate,
    templateContext,
    destination.childFile('generated_plugin_registrant.cc'),
    templateRenderer,
    logger: logger,
  );
}

Future<void> _writePluginCmakefile(
  File destinationFile,
  Map<String, Object> templateContext,
  TemplateRenderer templateRenderer, {
  required Logger logger,
}) async {
  await _renderTemplateToFile(
    _pluginCmakefileTemplate,
    templateContext,
    destinationFile,
    templateRenderer,
    logger: logger,
  );
}

/// Writes the macOS plugin registrant file for the given [project].
///
/// This method generates a Swift file that registers all provided [plugins] that
/// have method channels.
///
/// The [pluginRegistrantImplementation] file can be used to override the default
/// location where the registrant is written.
///
/// If [public] is true, the generated registration function will be public.
Future<void> writeMacOSPluginRegistrant(
  FlutterProject project,
  List<Plugin> plugins, {
  required Logger logger,
  required TemplateRenderer templateRenderer,
  File? pluginRegistrantImplementation,
  bool public = false,
}) async {
  final List<Plugin> methodChannelPlugins = _filterMethodChannelPlugins(
    plugins,
    MacOSPlugin.kConfigKey,
  );
  final List<Map<String, Object?>> macosMethodChannelPlugins = _extractPlatformMaps(
    methodChannelPlugins,
    MacOSPlugin.kConfigKey,
    fileSystem: project.directory.fileSystem,
  );
  final context = <String, Object>{
    'os': FlutterDarwinPlatform.macos.name,
    'framework': FlutterDarwinPlatform.macos.binaryName,
    'methodChannelPlugins': macosMethodChannelPlugins,
    'public': public,
  };
  await _renderTemplateToFile(
    _macosSwiftPluginRegistryTemplate,
    context,
    pluginRegistrantImplementation ?? project.macos.pluginRegistrantImplementation,
    templateRenderer,
    logger: logger,
  );
}

/// Filters out any plugins that don't use method channels, and thus shouldn't be added to the native generated registrants.
List<Plugin> _filterMethodChannelPlugins(List<Plugin> plugins, String platformKey) {
  return plugins.where((Plugin element) {
    final PluginPlatform? plugin = element.platforms[platformKey];
    if (plugin == null) {
      return false;
    }
    if (plugin is NativePlugin) {
      return (plugin as NativePlugin).hasMethodChannel();
    }
    // Not all platforms have the ability to create Dart-only plugins. Therefore, any plugin that doesn't
    // implement NativePlugin is always native.
    return true;
  }).toList();
}

/// Filters out Dart-only and method channel plugins.
///
/// FFI plugins do not need native code registration, but their binaries need to be bundled.
List<Plugin> _filterFfiPlugins(List<Plugin> plugins, String platformKey) {
  return plugins.where((Plugin element) {
    final PluginPlatform? plugin = element.platforms[platformKey];
    if (plugin == null) {
      return false;
    }
    if (plugin is NativePlugin) {
      final plugin_ = plugin as NativePlugin;
      return plugin_.hasFfi();
    }
    return false;
  }).toList();
}

/// Returns only the plugins with the given platform variant.
List<Plugin> _filterPluginsByVariant(
  List<Plugin> plugins,
  String platformKey,
  PluginPlatformVariant variant,
) {
  return plugins.where((Plugin element) {
    final PluginPlatform? platformPlugin = element.platforms[platformKey];
    if (platformPlugin == null) {
      return false;
    }
    assert(platformPlugin is VariantPlatformPlugin);
    return (platformPlugin as VariantPlatformPlugin).supportedVariants.contains(variant);
  }).toList();
}

@visibleForTesting
Future<void> writeWindowsPluginFiles(
  FlutterProject project,
  List<Plugin> plugins,
  TemplateRenderer templateRenderer, {
  required Logger logger,
}) async {
  final List<Plugin> methodChannelPlugins = _filterMethodChannelPlugins(
    plugins,
    WindowsPlugin.kConfigKey,
  );
  final List<Plugin> win32Plugins = _filterPluginsByVariant(
    methodChannelPlugins,
    WindowsPlugin.kConfigKey,
    PluginPlatformVariant.win32,
  );
  final List<Map<String, Object?>> windowsMethodChannelPlugins = _extractPlatformMaps(
    win32Plugins,
    WindowsPlugin.kConfigKey,
    fileSystem: project.directory.fileSystem,
  );
  final List<Plugin> ffiPlugins = _filterFfiPlugins(plugins, WindowsPlugin.kConfigKey)
    ..removeWhere(methodChannelPlugins.contains);
  final List<Map<String, Object?>> windowsFfiPlugins = _extractPlatformMaps(
    ffiPlugins,
    WindowsPlugin.kConfigKey,
    fileSystem: project.directory.fileSystem,
  );
  final context = <String, Object>{
    'os': 'windows',
    'methodChannelPlugins': windowsMethodChannelPlugins,
    'ffiPlugins': windowsFfiPlugins,
    'pluginsDir': _cmakeRelativePluginSymlinkDirectoryPath(project.windows),
  };
  await _writeCppPluginRegistrant(
    project.windows.managedDirectory,
    context,
    templateRenderer,
    logger: logger,
  );
  await _writePluginCmakefile(
    project.windows.generatedPluginCmakeFile,
    context,
    templateRenderer,
    logger: logger,
  );
}

Future<void> _writeCppPluginRegistrant(
  Directory destination,
  Map<String, Object> templateContext,
  TemplateRenderer templateRenderer, {
  required Logger logger,
}) async {
  await _renderTemplateToFile(
    _cppPluginRegistryHeaderTemplate,
    templateContext,
    destination.childFile('generated_plugin_registrant.h'),
    templateRenderer,
    logger: logger,
  );
  await _renderTemplateToFile(
    _cppPluginRegistryImplementationTemplate,
    templateContext,
    destination.childFile('generated_plugin_registrant.cc'),
    templateRenderer,
    logger: logger,
  );
}

Future<void> _writeWebPluginRegistrant(
  FlutterProject project,
  List<Plugin> plugins,
  Directory destination, {
  required Logger logger,
  required TemplateRenderer templateRenderer,
}) async {
  final List<Map<String, Object?>> webPlugins = _extractPlatformMaps(
    plugins,
    WebPlugin.kConfigKey,
    fileSystem: project.directory.fileSystem,
  );
  final context = <String, Object>{'methodChannelPlugins': webPlugins};

  final File pluginFile = destination.childFile('web_plugin_registrant.dart');

  final String template = webPlugins.isEmpty
      ? _noopDartPluginRegistryTemplate
      : _dartPluginRegistryTemplate;

  await _renderTemplateToFile(template, context, pluginFile, templateRenderer, logger: logger);
}

/// For each platform that uses them, creates symlinks within the platform
/// directory to each plugin used on that platform.
///
/// If [force] is true, the symlinks will be recreated, otherwise they will
/// be created only if missing.
///
/// This uses [FlutterProject.flutterPluginsDependenciesFile], so it should only be
/// run after [refreshPluginsList] has been run since the last plugin change.
void createPluginSymlinks(
  FlutterProject project, {
  required FeatureFlags featureFlags,
  required OperatingSystemUtils os,
  required Platform platform,
  bool force = false,
}) {
  Map<String, Object?>? platformPlugins;
  final String? pluginFileContent = _readFileContent(project.flutterPluginsDependenciesFile);
  if (pluginFileContent != null) {
    final pluginInfo = json.decode(pluginFileContent) as Map<String, Object?>?;
    platformPlugins = pluginInfo?[_kFlutterPluginsPluginListKey] as Map<String, Object?>?;
  }
  platformPlugins ??= <String, Object?>{};

  if (featureFlags.isWindowsEnabled && project.windows.existsSync()) {
    _createPlatformPluginSymlinks(
      project.windows.pluginSymlinkDirectory,
      platformPlugins[project.windows.pluginConfigKey] as List<Object?>?,
      force: force,
      os: os,
      platform: platform,
    );
  }
  if (featureFlags.isLinuxEnabled && project.linux.existsSync()) {
    _createPlatformPluginSymlinks(
      project.linux.pluginSymlinkDirectory,
      platformPlugins[project.linux.pluginConfigKey] as List<Object?>?,
      force: force,
      os: os,
      platform: platform,
    );
  }
}

/// Handler for symlink failures which provides specific instructions for known
/// failure cases.
@visibleForTesting
void handleSymlinkException(
  FileSystemException e, {
  required Platform platform,
  required OperatingSystemUtils os,
  required String destination,
  required String source,
}) {
  if (platform.isWindows) {
    // ERROR_ACCESS_DENIED
    if (e.osError?.errorCode == 5) {
      throwToolExit(
        'ERROR_ACCESS_DENIED file system exception thrown while trying to '
        'create a symlink from $source to $destination',
      );
    }
    // ERROR_PRIVILEGE_NOT_HELD, user cannot symlink
    if (e.osError?.errorCode == 1314) {
      final String? versionString = RegExp(r'[\d.]+').firstMatch(os.name)?.group(0);
      final Version? version = Version.parse(versionString);
      // Windows 10 14972 is the oldest version that allows creating symlinks
      // just by enabling developer mode; before that it requires running the
      // terminal as Administrator.
      // https://blogs.windows.com/windowsdeveloper/2016/12/02/symlinks-windows-10/
      final instructions = (version != null && version >= Version(10, 0, 14972))
          ? 'Please enable Developer Mode in your system settings. Run\n'
                '  start ms-settings:developers\n'
                'to open settings.'
          : 'You must build from a terminal run as administrator.';
      throwToolExit('Building with plugins requires symlink support.\n\n$instructions');
    }
    // ERROR_INVALID_FUNCTION, trying to link across drives, which is not supported
    if (e.osError?.errorCode == 1) {
      throwToolExit(
        'Creating symlink from $source to $destination failed with '
        'ERROR_INVALID_FUNCTION. Try moving your Flutter project to the same '
        'drive as your Flutter SDK.',
      );
    }
  }
}

/// Creates [symlinkDirectory] containing symlinks to each plugin listed in [platformPlugins].
///
/// If [force] is true, the directory will be created only if missing.
void _createPlatformPluginSymlinks(
  Directory symlinkDirectory,
  List<Object?>? platformPlugins, {
  required OperatingSystemUtils os,
  required Platform platform,
  bool force = false,
}) {
  if (force) {
    // Start fresh to avoid stale links.
    ErrorHandlingFileSystem.deleteIfExists(symlinkDirectory, recursive: true);
  }
  symlinkDirectory.createSync(recursive: true);
  if (platformPlugins == null) {
    return;
  }
  for (final Map<String, Object?> pluginInfo in platformPlugins.cast<Map<String, Object?>>()) {
    final name = pluginInfo[_kFlutterPluginsNameKey]! as String;
    final path = pluginInfo[_kFlutterPluginsPathKey]! as String;
    final Link link = symlinkDirectory.childLink(name);
    // Inspect the entity on disk without following links. Link.existsSync()
    // only returns true if the entity is specifically a link; if a conflicting
    // non-link file or directory occupies link.path, or if an existing link
    // points to an outdated target, it must be cleaned up before creating the
    // new link to avoid FileSystemException collisions (such as
    // ERROR_ALREADY_EXISTS on Windows or EEXIST on POSIX).
    final FileSystemEntityType entityType = link.fileSystem.typeSync(link.path, followLinks: false);
    if (entityType == FileSystemEntityType.link) {
      try {
        final String target = link.targetSync();
        if (link.fileSystem.path.canonicalize(target) == link.fileSystem.path.canonicalize(path) &&
            link.existsSync()) {
          continue;
        }
      } on FileSystemException {
        // Fall through to delete and recreate if resolving target throws.
      }
      ErrorHandlingFileSystem.deleteIfExists(link);
    } else if (entityType != FileSystemEntityType.notFound) {
      ErrorHandlingFileSystem.deleteIfExists(link, recursive: true);
    }
    try {
      link.createSync(path);
    } on FileSystemException catch (e) {
      handleSymlinkException(e, platform: platform, os: os, destination: link.path, source: path);
      rethrow;
    }
  }
}

/// Rewrites the `.flutter-plugins` file of [project] based on the plugin
/// dependencies declared in `pubspec.yaml`.
///
/// Assumes `pub get` has been executed since last change to `pubspec.yaml`.
///
/// Plugins that are development-only dependencies might be labeled or,
/// depending on the platform, omitted from metadata or platform-specific artifacts.
Future<void> refreshPluginsList(
  FlutterProject project, {
  required CocoaPods? cocoaPods,
  required FeatureFlags featureFlags,
  required ToolContext toolContext,
  bool iosPlatform = false,
  bool macOSPlatform = false,
  bool forceCocoaPodsOnly = false,
  bool forceSwiftPM = false,
  PubspecCache? pubspecCache,
  PackageGraph? packageGraph,
  PackageConfig? packageConfig,
}) async {
  final ToolContext(:Logger logger, :OperatingSystemUtils os, :Platform platform) = toolContext;
  final List<Plugin> plugins = await findPlugins(
    project,
    logger: logger,
    pubspecCache: pubspecCache,
    packageGraph: packageGraph,
    packageConfig: packageConfig,
  );

  var swiftPackageManagerEnabledIos = false;
  var swiftPackageManagerEnabledMacos = false;
  if (forceSwiftPM) {
    swiftPackageManagerEnabledIos = true;
    swiftPackageManagerEnabledMacos = true;
  } else if (!forceCocoaPodsOnly) {
    if (iosPlatform) {
      swiftPackageManagerEnabledIos = project.ios.usesSwiftPackageManager;
    }
    if (macOSPlatform) {
      swiftPackageManagerEnabledMacos = project.macos.usesSwiftPackageManager;
    }
  }

  final bool changed = _writeFlutterPluginsList(
    project,
    plugins,
    swiftPackageManagerEnabledIos: swiftPackageManagerEnabledIos,
    swiftPackageManagerEnabledMacos: swiftPackageManagerEnabledMacos,
    toolContext: toolContext,
  );
  if (changed || forceCocoaPodsOnly) {
    createPluginSymlinks(
      project,
      featureFlags: featureFlags,
      force: true,
      os: os,
      platform: platform,
    );
    if (iosPlatform) {
      cocoaPods?.invalidatePodInstallOutput(project.ios);
    }
    if (macOSPlatform) {
      cocoaPods?.invalidatePodInstallOutput(project.macos);
    }
  }
}

/// Injects plugins found in `pubspec.yaml` into the platform-specific projects
/// only at build-time.
///
/// This method is similar to [injectPlugins], but used only for platforms where
/// the plugin files are not required when the app is created (currently: Web).
///
/// This method will create files in the temporary flutter build directory
/// specified by `destination`.
///
/// In the Web platform, `destination` can point to a real filesystem (`flutter build`)
/// or an in-memory filesystem (`flutter run`).
///
/// This method is also used by [WebProject.ensureReadyForPlatformSpecificTooling]
/// to inject a copy of the plugin registrant for web into .dart_tool/dartpad so
/// dartpad can get the plugin registrant without needing to build the complete
/// project. See: https://github.com/dart-lang/dart-services/pull/874
Future<void> injectBuildTimePluginFilesForWebPlatform(
  FlutterProject project, {
  required Directory destination,
  required Logger logger,
  required TemplateRenderer templateRenderer,
}) async {
  final List<Plugin> plugins = await findPlugins(project, logger: logger);
  final Map<String, List<Plugin>> pluginsByPlatform = _resolvePluginImplementations(
    plugins,
    logger: logger,
    pluginResolutionType: _PluginResolutionType.nativeOrDart,
  );
  await _writeWebPluginRegistrant(
    project,
    pluginsByPlatform[WebPlugin.kConfigKey]!,
    destination,
    logger: logger,
    templateRenderer: templateRenderer,
  );
}

/// Injects plugins found in `pubspec.yaml` into the platform-specific projects.
///
/// The injected files are required by the Flutter app as soon as possible, so
/// it can be built.
///
/// Files written by this method end up in platform-specific locations that are
/// configured by each [FlutterProject] subclass (except for the Web).
///
/// Web tooling uses [injectBuildTimePluginFilesForWebPlatform] instead, which places files in the
/// current build (temp) directory, and doesn't modify the users' working copy.
///
/// Assumes [refreshPluginsList] has been called since last change to `pubspec.yaml`.
///
/// If [releaseMode] is `true`, platform-specific tooling and metadata generated
/// may apply optimizations or changes that are only specific to release builds,
/// such as not including dev-only dependencies.
Future<void> injectPlugins(
  FlutterProject project, {
  required Analytics analytics,
  required CocoaPods? cocoaPods,
  required FeatureFlags featureFlags,
  required bool releaseMode,
  required TemplateRenderer templateRenderer,
  required ToolContext toolContext,
  bool androidPlatform = false,
  bool iosPlatform = false,
  bool linuxPlatform = false,
  bool macOSPlatform = false,
  bool windowsPlatform = false,
  DarwinDependencyManagement? darwinDependencyManagement,
  PubspecCache? pubspecCache,
  PackageGraph? packageGraph,
  PackageConfig? packageConfig,
}) async {
  final ToolContext(:FileSystem fs, :Logger logger) = toolContext;
  final List<Plugin> plugins = await findPlugins(
    project,
    logger: logger,
    pubspecCache: pubspecCache,
    packageGraph: packageGraph,
    packageConfig: packageConfig,
  );

  // Filter out dev dependencies for release builds.
  final List<Plugin> filteredPlugins;
  if (releaseMode) {
    filteredPlugins = plugins.where((Plugin p) => !p.isDevDependency).toList();
  } else {
    filteredPlugins = plugins;
  }

  final Map<String, List<Plugin>> filteredPluginsByPlatform = _resolvePluginImplementations(
    filteredPlugins,
    logger: logger,
    pluginResolutionType: _PluginResolutionType.nativeOrDart,
  );

  if (androidPlatform) {
    await _writeAndroidPluginRegistrant(
      project,
      filteredPluginsByPlatform[AndroidPlugin.kConfigKey]!,
      logger: logger,
      templateRenderer: templateRenderer,
    );
  }
  if (linuxPlatform) {
    await _writeLinuxPluginFiles(
      project,
      filteredPluginsByPlatform[LinuxPlugin.kConfigKey]!,
      logger: logger,
      templateRenderer: templateRenderer,
    );
  }
  if (windowsPlatform) {
    await writeWindowsPluginFiles(
      project,
      filteredPluginsByPlatform[WindowsPlugin.kConfigKey]!,
      templateRenderer,
      logger: logger,
    );
  }

  if (iosPlatform || macOSPlatform) {
    // iOS and macOS doesn't yet support filtering out dev dependencies.
    // See https://github.com/flutter/flutter/issues/163874.
    final Map<String, List<Plugin>> pluginsByPlatform = _resolvePluginImplementations(
      plugins,
      logger: logger,
      pluginResolutionType: _PluginResolutionType.nativeOrDart,
    );
    if (iosPlatform) {
      await writeIOSPluginRegistrant(
        project,
        pluginsByPlatform[IOSPlugin.kConfigKey]!,
        logger: logger,
        templateRenderer: templateRenderer,
      );
    }
    if (macOSPlatform) {
      await writeMacOSPluginRegistrant(
        project,
        pluginsByPlatform[MacOSPlugin.kConfigKey]!,
        logger: logger,
        templateRenderer: templateRenderer,
      );
    }
    final DarwinDependencyManagement darwinDependencyManagerSetup =
        darwinDependencyManagement ??
        DarwinDependencyManagement(
          project: project,
          cocoapods: cocoaPods,
          swiftPackageManager: SwiftPackageManager(
            templateRenderer: templateRenderer,
            toolContext: toolContext,
          ),
          fileSystem: fs,
          featureFlags: featureFlags,
          analytics: analytics,
        );
    if (iosPlatform) {
      await darwinDependencyManagerSetup.setUp(
        platform: FlutterDarwinPlatform.ios,
        plugins: pluginsByPlatform[IOSPlugin.kConfigKey]!,
      );
    }
    if (macOSPlatform) {
      await darwinDependencyManagerSetup.setUp(
        platform: FlutterDarwinPlatform.macos,
        plugins: pluginsByPlatform[MacOSPlugin.kConfigKey]!,
      );
    }
  }
}

/// Returns whether the specified Flutter [project] has any plugin dependencies.
///
/// Assumes [refreshPluginsList] has been called since last change to `pubspec.yaml`.
bool hasPlugins(FlutterProject project) {
  return _readFileContent(project.flutterPluginsDependenciesFile) != null;
}

/// Resolves the plugin implementations for the platform specified by [platformKey].
///
/// Uses [_resolvePluginImplementations] with [_PluginResolutionType.nativeOrDart]
/// to find which plugins are resolved for the given platform.
///
/// If [quiet] is true, validation and resolution errors or warnings will not
/// be printed.
List<Plugin> resolvePluginImplementationsForPlatform(
  List<Plugin> plugins,
  String platformKey, {
  required Logger logger,
  bool quiet = false,
}) {
  final Map<String, List<Plugin>> pluginsByPlatform = _resolvePluginImplementations(
    plugins,
    logger: logger,
    pluginResolutionType: _PluginResolutionType.nativeOrDart,
    extraPlatformKeys: <String>[platformKey],
    quiet: quiet,
  );
  return pluginsByPlatform[platformKey] ?? const <Plugin>[];
}

/// Resolves and serializes [ExtensionPlugin]s for [platformKey] from [plugins].
///
/// When [includeDevDependencies] is `false` (for example in release builds),
/// dev-only plugins ([Plugin.isDevDependency]) are excluded before resolution,
/// matching [injectPlugins].
///
/// If [quiet] is true, validation and resolution errors or warnings will not
/// be printed.
List<ExtensionPlugin> resolveExtensionPluginsForPlatform(
  List<Plugin> plugins,
  String platformKey, {
  required FileSystem fileSystem,
  required Logger logger,
  bool includeDevDependencies = true,
  bool quiet = false,
}) {
  final List<Plugin> candidatePlugins = includeDevDependencies
      ? plugins
      : plugins.where((Plugin plugin) => !plugin.isDevDependency).toList();
  final List<Plugin> resolved = resolvePluginImplementationsForPlatform(
    candidatePlugins,
    platformKey,
    logger: logger,
    quiet: quiet,
  );
  return <ExtensionPlugin>[
    for (final Plugin plugin in resolved)
      ExtensionPlugin(
        name: plugin.name,
        path: fileSystem.directory(plugin.path).absolute.uri,
        configuration:
            plugin.rawPlatformConfigurations[platformKey] ??
            plugin.platforms[platformKey]?.toMap(fileSystem: fileSystem) ??
            const <String, Object?>{},
      ),
  ];
}

/// Resolves the plugin implementations for all platforms.
///
///   * If there is only one dependency on a package that implements the
///     frontend plugin for the current platform, use that.
///   * If there is a single direct dependency on a package that implements the
///     frontend plugin for the current platform, use that.
///   * If there is no direct dependency on a package that implements the
///     frontend plugin, but there is a default for the current platform,
///     use that.
///   * Else fail.
///
///  For more details, https://flutter.dev/go/federated-plugins.
///
/// If [selectDartPluginsOnly] is enabled, only Dart plugin implementations are
/// considered. Else, native and Dart plugin implementations are considered.
List<PluginInterfaceResolution> resolvePlatformImplementation(
  List<Plugin> plugins, {
  required Logger logger,
  required bool selectDartPluginsOnly,
  Iterable<String> extraPlatformKeys = const <String>[],
}) {
  final Map<String, List<Plugin>> resolution = _resolvePluginImplementations(
    plugins,
    logger: logger,
    pluginResolutionType: selectDartPluginsOnly
        ? _PluginResolutionType.dart
        : _PluginResolutionType.nativeOrDart,
    extraPlatformKeys: extraPlatformKeys,
  );
  return resolution.entries.expand((MapEntry<String, List<Plugin>> entry) {
    return entry.value.map((Plugin plugin) {
      return PluginInterfaceResolution(plugin: plugin, platform: entry.key);
    });
  }).toList();
}

/// Resolves the plugin implementations for all platforms,
/// see [resolvePlatformImplementation].
///
/// Only plugins which provide the according platform implementation are returned.
///
/// If [quiet] is true, validation and resolution errors or warnings will not
/// be printed.
Map<String, List<Plugin>> _resolvePluginImplementations(
  List<Plugin> plugins, {
  required Logger logger,
  required _PluginResolutionType pluginResolutionType,
  Iterable<String> extraPlatformKeys = const <String>[],
  bool quiet = false,
}) {
  final pluginsByPlatform = <String, List<Plugin>>{
    AndroidPlugin.kConfigKey: <Plugin>[],
    IOSPlugin.kConfigKey: <Plugin>[],
    LinuxPlugin.kConfigKey: <Plugin>[],
    MacOSPlugin.kConfigKey: <Plugin>[],
    WindowsPlugin.kConfigKey: <Plugin>[],
    WebPlugin.kConfigKey: <Plugin>[],
    for (final String key in extraPlatformKeys) key: <Plugin>[],
  };

  var hasPluginPubspecError = false;
  var hasResolutionError = false;

  for (final String platformKey in pluginsByPlatform.keys) {
    final (
      List<Plugin> platformPluginResolutions,
      bool hasPlatformPluginPubspecError,
      bool hasPlatformResolutionError,
    ) = _resolvePluginImplementationsByPlatform(
      plugins,
      platformKey,
      logger: logger,
      pluginResolutionType: pluginResolutionType,
      quiet: quiet,
    );

    if (hasPlatformPluginPubspecError) {
      hasPluginPubspecError = true;
    } else if (hasPlatformResolutionError) {
      hasResolutionError = true;
    } else {
      pluginsByPlatform[platformKey] = platformPluginResolutions;
    }
  }
  if (hasPluginPubspecError) {
    throwToolExit('Please resolve the plugin pubspec errors');
  }
  if (hasResolutionError) {
    throwToolExit('Please resolve the plugin implementation selection errors');
  }
  return pluginsByPlatform;
}

/// Resolves the plugins for the given [platformKey] (Dart-only or native
/// implementations).
///
/// If [quiet] is true, validation and resolution errors or warnings will not
/// be printed.
(List<Plugin> pluginImplementations, bool hasPluginPubspecError, bool hasResolutionError)
_resolvePluginImplementationsByPlatform(
  Iterable<Plugin> plugins,
  String platformKey, {
  required Logger logger,
  _PluginResolutionType pluginResolutionType = _PluginResolutionType.nativeOrDart,
  bool quiet = false,
}) {
  var hasPluginPubspecError = false;
  var hasResolutionError = false;

  // Key: the plugin name, value: the list of plugin candidates for the implementation of [platformKey].
  final pluginImplCandidates = <String, List<Plugin>>{};

  // Key: the plugin name, value: the plugin of the default implementation of [platformKey].
  final defaultImplementations = <String, Plugin>{};

  for (final plugin in plugins) {
    final String? error = _validatePlugin(
      plugin,
      platformKey,
      pluginResolutionType: pluginResolutionType,
    );
    if (error != null) {
      if (!quiet) {
        logger.printError(error);
      }
      hasPluginPubspecError = true;
      continue;
    }
    final String? implementsPluginName = _getImplementedPlugin(
      plugin,
      platformKey,
      pluginResolutionType: pluginResolutionType,
    );
    final String? defaultImplPluginName = _getDefaultImplPlugin(
      plugin,
      platformKey,
      pluginResolutionType: pluginResolutionType,
    );

    if (defaultImplPluginName != null) {
      final Plugin? defaultPackage = plugins
          .where((Plugin plugin) => plugin.name == defaultImplPluginName)
          .firstOrNull;
      if (defaultPackage != null) {
        if (_hasPluginInlineImpl(
          defaultPackage,
          platformKey,
          pluginResolutionType: _PluginResolutionType.nativeOrDart,
        )) {
          if (pluginResolutionType == _PluginResolutionType.nativeOrDart ||
              _hasPluginInlineImpl(
                defaultPackage,
                platformKey,
                pluginResolutionType: pluginResolutionType,
              )) {
            // Each plugin can only have one default implementation for this [platformKey].
            defaultImplementations[plugin.name] = defaultPackage;
            // No need to add the default plugin to `pluginImplCandidates`,
            // as if the plugin is present and provides an implementation
            // it is added via `_getImplementedPlugin`.
          }
        } else {
          // Only warn, if neither an implementation for native nor for Dart is given.
          if (!quiet) {
            logger.printWarning(
              'Package ${plugin.name}:$platformKey references $defaultImplPluginName:$platformKey as the default plugin, but it does not provide an inline implementation.\n'
              'Ask the maintainers of ${plugin.name} to either avoid referencing a default implementation via `platforms: $platformKey: default_package: $defaultImplPluginName` '
              'or add an inline implementation to $defaultImplPluginName via `platforms: $platformKey:` `pluginClass` or `dartPluginClass`.\n',
            );
          }
        }
      } else {
        if (!quiet) {
          logger.printWarning(
            'Package ${plugin.name}:$platformKey references $defaultImplPluginName:$platformKey as the default plugin, but the package does not exist, or is not a plugin package.\n'
            'Ask the maintainers of ${plugin.name} to either avoid referencing a default implementation via `platforms: $platformKey: default_package: $defaultImplPluginName` '
            'or create a plugin named $defaultImplPluginName.\n',
          );
        }
      }
    }
    if (implementsPluginName != null) {
      pluginImplCandidates.putIfAbsent(implementsPluginName, () => <Plugin>[]);
      pluginImplCandidates[implementsPluginName]!.add(plugin);
    }
  }

  // Key: the plugin name, value: the plugin which provides an implementation for [platformKey].
  final pluginResolution = <String, Plugin>{};
  // Now resolve all the possible resolutions to a single option for each
  // plugin, or throw if that's not possible.
  for (final MapEntry<String, List<Plugin>> implCandidatesEntry in pluginImplCandidates.entries) {
    final (Plugin? resolution, String? error) = _resolveImplementationOfPlugin(
      platformKey: platformKey,
      pluginResolutionType: pluginResolutionType,
      pluginName: implCandidatesEntry.key,
      candidates: implCandidatesEntry.value,
      defaultPackage: defaultImplementations[implCandidatesEntry.key],
    );
    if (error != null) {
      if (!quiet) {
        logger.printError(error);
      }
      hasResolutionError = true;
    } else if (resolution != null) {
      pluginResolution[implCandidatesEntry.key] = resolution;
    }
  }

  // Sort the plugins by dependency order to ensure dependencies are initialized first.
  final List<Plugin> pluginImplementations = sortByDependencies(pluginResolution.values);
  return (pluginImplementations, hasPluginPubspecError, hasResolutionError);
}

/// Validates conflicting plugin parameters in pubspec, such as
/// `dartPluginClass`, `default_package` and `implements`.
///
/// Returns an error, if failing.
String? _validatePlugin(
  Plugin plugin,
  String platformKey, {
  required _PluginResolutionType pluginResolutionType,
}) {
  final String? implementsPackage = plugin.implementsPackage;
  final String? defaultImplPluginName = plugin.defaultPackagePlatforms[platformKey];

  if (plugin.name == implementsPackage && plugin.name == defaultImplPluginName) {
    // Allow self implementing and self as platform default.
    return null;
  }

  if (defaultImplPluginName != null) {
    if (implementsPackage != null && implementsPackage.isNotEmpty) {
      return 'Plugin ${plugin.name}:$platformKey provides an implementation for $implementsPackage '
          'and also references a default implementation for $defaultImplPluginName, which is currently not supported. '
          'Ask the maintainers of ${plugin.name} to either remove the implementation via `implements: $implementsPackage` '
          'or avoid referencing a default implementation via `platforms: $platformKey: default_package: $defaultImplPluginName`.\n';
    }

    if (_hasPluginInlineImpl(plugin, platformKey, pluginResolutionType: pluginResolutionType)) {
      return 'Plugin ${plugin.name}:$platformKey which provides an inline implementation '
          'cannot also reference a default implementation for $defaultImplPluginName. '
          'Ask the maintainers of ${plugin.name} to either remove the implementation via `platforms: $platformKey:${pluginResolutionType == _PluginResolutionType.dart ? ' dartPluginClass' : '` `pluginClass` or `dartPluginClass'}` '
          'or avoid referencing a default implementation via `platforms: $platformKey: default_package: $defaultImplPluginName`.\n';
    }
  }
  return null;
}

/// Determine if this [plugin] serves as implementation for an app-facing
/// package for the given platform [platformKey].
///
/// If so, return the package name, which the [plugin] implements.
///
/// Options:
///   * The [plugin] (e.g. 'url_launcher_linux') serves as implementation for
///     an app-facing package (e.g. 'url_launcher').
///   * The [plugin] (e.g. 'url_launcher') implements itself and then also
///     serves as its own default implementation.
///   * The [plugin] does not provide an implementation.
String? _getImplementedPlugin(
  Plugin plugin,
  String platformKey, {
  _PluginResolutionType pluginResolutionType = _PluginResolutionType.nativeOrDart,
}) {
  if (_hasPluginInlineImpl(plugin, platformKey, pluginResolutionType: pluginResolutionType)) {
    // Only can serve, if the plugin has an inline implementation.

    final String? implementsPackage = plugin.implementsPackage;
    if (implementsPackage != null && implementsPackage.isNotEmpty) {
      // The inline plugin implements another package.
      return implementsPackage;
    }

    if (pluginResolutionType == _PluginResolutionType.nativeOrDart ||
        _isEligibleDartSelfImpl(plugin, platformKey)) {
      // The inline plugin implements itself.
      return plugin.name;
    }
  }

  return null;
}

/// Determine if this [plugin] (or package) references a default plugin with an
/// implementation for the given platform [platformKey].
///
/// If so, return the plugin name, which provides the default implementation.
///
/// Options:
///   * The [plugin] (e.g. 'url_launcher') references a default implementation
///     (e.g. 'url_launcher_linux').
///   * The [plugin] (e.g. 'url_launcher') implements itself and then also
///     serves as its own default implementation.
///   * The [plugin] does not reference a default implementation.
String? _getDefaultImplPlugin(
  Plugin plugin,
  String platformKey, {
  _PluginResolutionType pluginResolutionType = _PluginResolutionType.nativeOrDart,
}) {
  final String? defaultImplPluginName = plugin.defaultPackagePlatforms[platformKey];
  if (defaultImplPluginName != null) {
    return defaultImplPluginName;
  }

  if (_hasPluginInlineImpl(plugin, platformKey, pluginResolutionType: pluginResolutionType) &&
      (pluginResolutionType == _PluginResolutionType.nativeOrDart ||
          _isEligibleDartSelfImpl(plugin, platformKey))) {
    // The inline plugin serves as its own default implementation.
    return plugin.name;
  }

  return null;
}

/// Determine if the [plugin]'s inline dart implementation for the
/// [platformKey] is eligible to serve as its own default.
///
/// An app-facing package (i.e., one with no 'implements') with an
/// inline implementation should be its own default implementation.
/// Desktop platforms originally did not work that way, and enabling
/// it unconditionally would break existing published plugins, so
/// only treat it as such if either:
/// - the platform is not desktop, or
/// - the plugin requires at least Flutter 2.11 (when this opt-in logic
///   was added), so that existing plugins continue to work.
/// See https://github.com/flutter/flutter/issues/87862 for details.
bool _isEligibleDartSelfImpl(Plugin plugin, String platformKey) {
  final bool isDesktop =
      platformKey == 'linux' || platformKey == 'macos' || platformKey == 'windows';
  final semver.VersionConstraint? flutterConstraint = plugin.flutterConstraint;
  final semver.Version? minFlutterVersion =
      flutterConstraint != null && flutterConstraint is semver.VersionRange
      ? flutterConstraint.min
      : null;
  final bool hasMinVersionForImplementsRequirement =
      minFlutterVersion != null && minFlutterVersion.compareTo(semver.Version(2, 11, 0)) >= 0;
  return !isDesktop || hasMinVersionForImplementsRequirement;
}

/// Determine if the plugin provides an inline implementation.
bool _hasPluginInlineImpl(
  Plugin plugin,
  String platformKey, {
  required _PluginResolutionType pluginResolutionType,
}) {
  return pluginResolutionType == _PluginResolutionType.nativeOrDart &&
          plugin.platforms[platformKey] != null ||
      pluginResolutionType == _PluginResolutionType.dart &&
          _hasPluginInlineDartImpl(plugin, platformKey);
}

/// Determine if the plugin provides an inline Dart implementation.
bool _hasPluginInlineDartImpl(Plugin plugin, String platformKey) {
  final DartPluginClassAndFilePair? platformInfo = plugin.pluginDartClassPlatforms[platformKey];
  if (platformInfo == null) {
    return false;
  }
  return true;
}

/// Get the resolved [Plugin] `resolution` from the [candidates] serving as
/// implementation for [pluginName].
///
/// Returns an `error` string, if failing.
(Plugin? resolution, String? error) _resolveImplementationOfPlugin({
  required String platformKey,
  required _PluginResolutionType pluginResolutionType,
  required String pluginName,
  required List<Plugin> candidates,
  Plugin? defaultPackage,
}) {
  // If there's only one candidate, use it.
  if (candidates.length == 1) {
    return (candidates.first, null);
  }
  // Next, try direct dependencies of the resolving application.
  final Iterable<Plugin> directDependencies = candidates.where((Plugin plugin) {
    return plugin.isDirectDependency;
  });
  if (directDependencies.isNotEmpty) {
    if (directDependencies.length > 1) {
      // Allow overriding an app-facing package with an inline implementation (which is a direct dependency)
      // with another direct dependency which implements the app-facing package.
      final Iterable<Plugin> implementingPackage = directDependencies.where(
        (Plugin plugin) => plugin.implementsPackage != null && plugin.implementsPackage!.isNotEmpty,
      );
      final Set<Plugin> appFacingPackage = directDependencies.toSet()
        ..removeAll(implementingPackage);
      if (implementingPackage.length == 1 && appFacingPackage.length == 1) {
        return (implementingPackage.first, null);
      }

      return (
        null,
        'Plugin $pluginName:$platformKey has conflicting direct dependency implementations:\n'
            '${directDependencies.map((Plugin plugin) => '  ${plugin.name}\n').join()}'
            'To fix this issue, remove all but one of these dependencies from pubspec.yaml.\n',
      );
    } else {
      return (directDependencies.first, null);
    }
  }
  // Next, defer to the default implementation if there is one.
  if (defaultPackage != null && candidates.contains(defaultPackage)) {
    // By definition every candidate has an inline implementation
    assert(
      _hasPluginInlineImpl(defaultPackage, platformKey, pluginResolutionType: pluginResolutionType),
    );
    return (defaultPackage, null);
  }
  // Otherwise, require an explicit choice.
  if (candidates.length > 1) {
    return (
      null,
      'Plugin $pluginName:$platformKey has multiple possible implementations:\n'
          '${candidates.map((Plugin plugin) => '  ${plugin.name}\n').join()}'
          'To fix this issue, add one of these dependencies to pubspec.yaml.\n',
    );
  }
  // No implementation provided
  return (null, null);
}

/// Generates the Dart plugin registrant, which allows to bind a platform
/// implementation of a Dart only plugin to its interface.
/// The new entrypoint adds the `_PluginRegistrant` class and writes the file to
/// `newMainDart` at [FlutterProject.dartPluginRegistrant].
///
/// [mainFile] is the main entrypoint file, for example: `/<app>/lib/main.dart`.
///
/// A successful run will create a new generate_main.dart file or update the existing file.
/// Throws [ToolExit] if unable to generate the file.
///
/// For more details, see https://flutter.dev/go/federated-plugins.
Future<void> generateMainDartWithPluginRegistrant(
  FlutterProject rootProject,
  PackageConfig packageConfig,
  File mainFile, {
  required String flutterRoot,
  required Logger logger,
  required TemplateRenderer templateRenderer,
  Iterable<String> extraPlatformKeys = const <String>[],
}) async {
  final List<Plugin> plugins = await findPlugins(
    rootProject,
    extraPlatformKeys: extraPlatformKeys,
    logger: logger,
  );
  final List<PluginInterfaceResolution> resolutions = resolvePlatformImplementation(
    plugins,
    logger: logger,
    selectDartPluginsOnly: true,
    extraPlatformKeys: extraPlatformKeys,
  );
  final LanguageVersion entrypointVersion = determineLanguageVersion(
    mainFile,
    packageConfig.packageOf(mainFile.absolute.uri),
    flutterRoot,
  );
  final File newMainDart = rootProject.dartPluginRegistrant;
  if (resolutions.isEmpty) {
    try {
      if (newMainDart.existsSync()) {
        await newMainDart.delete();
      }
    } on FileSystemException catch (error) {
      logger.printWarning(
        'Unable to remove ${newMainDart.path}, received error: $error.\n'
        'You might need to run flutter clean.',
      );
      rethrow;
    }
    return;
  }
  const builtInNonWebPlatforms = <String>[
    AndroidPlugin.kConfigKey,
    IOSPlugin.kConfigKey,
    LinuxPlugin.kConfigKey,
    MacOSPlugin.kConfigKey,
    WindowsPlugin.kConfigKey,
  ];
  final resolutionsByPlatform = <String, List<PluginInterfaceResolution>>{
    for (final String platform in builtInNonWebPlatforms) platform: <PluginInterfaceResolution>[],
    for (final String key in extraPlatformKeys)
      if (!Plugin.builtInPlatformKeys.contains(key)) key: <PluginInterfaceResolution>[],
  };
  for (final resolution in resolutions) {
    if (resolutionsByPlatform.containsKey(resolution.platform)) {
      resolutionsByPlatform[resolution.platform]!.add(resolution);
    } else if (!Plugin.builtInPlatformKeys.contains(resolution.platform)) {
      resolutionsByPlatform
          .putIfAbsent(resolution.platform, () => <PluginInterfaceResolution>[])
          .add(resolution);
    }
  }
  final List<String> customPlatformKeys =
      resolutionsByPlatform.keys
          .where((String key) => !Plugin.builtInPlatformKeys.contains(key))
          .toList()
        ..sort();
  final allPluginNames = <String>{
    for (final PluginInterfaceResolution resolution in resolutions) resolution.plugin.name,
  };
  final imports = <Map<String, String>>[];
  final aliasByImport = <(String pluginName, String dartFileName), String>{};
  final usedAliases = <String>{};

  Map<String, String> buildPluginEntry(PluginInterfaceResolution resolution) {
    final Map<String, String> entry = resolution.toMap();
    final String pluginName = entry['pluginName']!;
    final String dartFileName = entry['dartFileName']!;
    final importKey = (pluginName, dartFileName);
    String? importAlias = aliasByImport[importKey];
    if (importAlias == null) {
      if (!usedAliases.contains(pluginName)) {
        importAlias = pluginName;
      } else {
        final baseAlias = '${pluginName}_${resolution.platform}';
        var candidate = baseAlias;
        var suffix = 1;
        while (usedAliases.contains(candidate) || allPluginNames.contains(candidate)) {
          candidate = '${baseAlias}_$suffix';
          suffix += 1;
        }
        importAlias = candidate;
      }
      usedAliases.add(importAlias);
      aliasByImport[importKey] = importAlias;
      imports.add(<String, String>{
        'pluginName': pluginName,
        'dartFileName': dartFileName,
        'importAlias': importAlias,
      });
    }
    entry['importAlias'] = importAlias;
    return entry;
  }

  final templateContext = <String, Object>{
    'dartLanguageVersion': entrypointVersion.toString(),
    for (final String platform in builtInNonWebPlatforms)
      platform: <Map<String, String>>[
        for (final PluginInterfaceResolution resolution in resolutionsByPlatform[platform]!)
          buildPluginEntry(resolution),
      ],
    'customPlatforms': <Map<String, Object>>[
      for (final String platform in customPlatformKeys)
        <String, Object>{
          'platform': platform,
          'plugins': <Map<String, String>>[
            for (final PluginInterfaceResolution resolution in resolutionsByPlatform[platform]!)
              buildPluginEntry(resolution),
          ],
        },
    ],
    'imports': imports,
  };
  try {
    await _renderTemplateToFile(
      _dartPluginRegistryForNonWebTemplate,
      templateContext,
      newMainDart,
      templateRenderer,
      logger: logger,
    );
  } on FileSystemException catch (error) {
    logger.printError('Unable to write ${newMainDart.path}, received error: $error');
    rethrow;
  }
}
