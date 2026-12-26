// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/darwin/darwin.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/darwin_dependency_management.dart';
import 'package:flutter_tools/src/macos/swift_package_manager.dart';
import 'package:flutter_tools/src/platform_plugins.dart';
import 'package:flutter_tools/src/plugins.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fakes.dart';

void main() {
  const supportedPlatforms = <FlutterDarwinPlatform>[
    FlutterDarwinPlatform.ios,
    FlutterDarwinPlatform.macos,
  ];

  group('DarwinDependencyManagement', () {
    for (final platform in supportedPlatforms) {
      group('for ${platform.name}', () {
        group('generatePluginsSwiftPackage', () {
          group('when using Swift Package Manager', () {
            test('with only CocoaPod plugins', () async {
              final testFileSystem = MemoryFileSystem.test();
              final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
                fs: testFileSystem,
                fakeFlutterVersion: FakeFlutterVersion(),
              );
              final File cocoapodPluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1.podspec',
              )..createSync(recursive: true);
              final plugins = <Plugin>[
                FakePlugin(
                  name: 'cocoapod_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginPodspecPath: cocoapodPluginPodspec.path,
                ),
              ];
              final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
              final cocoaPods = FakeCocoaPods();

              final dependencyManagement = DarwinDependencyManagement(
                project: FakeFlutterProject(
                  usesSwiftPackageManager: true,
                  fileSystem: testFileSystem,
                ),
                cocoapods: cocoaPods,
                swiftPackageManager: swiftPackageManager,
                fileSystem: testFileSystem,
                featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
                analytics: fakeAnalytics,
              );
              await dependencyManagement.setUp(platform: platform, plugins: plugins);
              expect(swiftPackageManager.generated, isTrue);
              expect(cocoaPods.podfileSetup, isTrue);
              expect(
                fakeAnalytics.sentEvents,
                contains(
                  Event.flutterInjectDarwinPlugins(
                    platform: platform.name,
                    isModule: false,
                    swiftPackageManagerUsable: true,
                    swiftPackageManagerFeatureEnabled: true,
                    projectDisabledSwiftPackageManager: false,
                    projectHasSwiftPackageManagerIntegration: false,
                    pluginCount: 1,
                    swiftPackageCount: 0,
                    podCount: 1,
                  ),
                ),
              );
            });

            test('with only Swift Package Manager plugins and no pod integration', () async {
              final testFileSystem = MemoryFileSystem.test();
              final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                fs: testFileSystem,
                fakeFlutterVersion: FakeFlutterVersion(),
              );
              final File swiftPackagePluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1/Package.swift',
              )..createSync(recursive: true);
              final plugins = <Plugin>[
                FakePlugin(
                  name: 'swift_package_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginSwiftPackageManifestPath: swiftPackagePluginPodspec.path,
                ),
              ];
              final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
              final cocoaPods = FakeCocoaPods();
              final FlutterProject project = FakeFlutterProject(
                usesSwiftPackageManager: true,
                fileSystem: testFileSystem,
              );
              final XcodeBasedProject xcodeProject = platform == FlutterDarwinPlatform.ios
                  ? project.ios
                  : project.macos;
              xcodeProject.xcodeProjectInfoFile.createSync(recursive: true);
              xcodeProject.xcodeProjectInfoFile.writeAsStringSync(
                'FlutterGeneratedPluginSwiftPackage',
              );

              final dependencyManagement = DarwinDependencyManagement(
                project: project,
                cocoapods: cocoaPods,
                swiftPackageManager: swiftPackageManager,
                fileSystem: testFileSystem,
                featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),

                analytics: testAnalytics,
              );
              await dependencyManagement.setUp(platform: platform, plugins: plugins);
              expect(swiftPackageManager.generated, isTrue);
              expect(cocoaPods.podfileSetup, isFalse);
              expect(
                testAnalytics.sentEvents,
                contains(
                  Event.flutterInjectDarwinPlugins(
                    platform: platform.name,
                    isModule: false,
                    swiftPackageManagerUsable: true,
                    swiftPackageManagerFeatureEnabled: true,
                    projectDisabledSwiftPackageManager: false,
                    projectHasSwiftPackageManagerIntegration: true,
                    pluginCount: 1,
                    swiftPackageCount: 1,
                    podCount: 0,
                  ),
                ),
              );
            });

            test('with only Swift Package Manager plugins but project not migrated', () async {
              final testFileSystem = MemoryFileSystem.test();
              final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                fs: testFileSystem,
                fakeFlutterVersion: FakeFlutterVersion(),
              );
              final File swiftPackagePluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1/Package.swift',
              )..createSync(recursive: true);
              final plugins = <Plugin>[
                FakePlugin(
                  name: 'swift_package_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginSwiftPackageManifestPath: swiftPackagePluginPodspec.path,
                ),
              ];
              final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
              final File projectPodfile = testFileSystem.file('/path/to/Podfile')
                ..createSync(recursive: true);
              projectPodfile.writeAsStringSync('Standard Podfile template');
              final cocoaPods = FakeCocoaPods(podFile: projectPodfile);
              final project = FakeFlutterProject(
                usesSwiftPackageManager: true,
                fileSystem: testFileSystem,
              );
              final XcodeBasedProject xcodeProject = platform == FlutterDarwinPlatform.ios
                  ? project.ios
                  : project.macos;
              xcodeProject.podfile.createSync(recursive: true);
              xcodeProject.podfile.writeAsStringSync('Standard Podfile template');

              final dependencyManagement = DarwinDependencyManagement(
                project: project,
                cocoapods: cocoaPods,
                swiftPackageManager: swiftPackageManager,
                fileSystem: testFileSystem,
                featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),

                analytics: testAnalytics,
              );
              await dependencyManagement.setUp(platform: platform, plugins: plugins);
              expect(swiftPackageManager.generated, isTrue);
              expect(cocoaPods.podfileSetup, isFalse);
              expect(
                testAnalytics.sentEvents,
                contains(
                  Event.flutterInjectDarwinPlugins(
                    platform: platform.name,
                    isModule: false,
                    swiftPackageManagerUsable: true,
                    swiftPackageManagerFeatureEnabled: true,
                    projectDisabledSwiftPackageManager: false,
                    projectHasSwiftPackageManagerIntegration: false,
                    pluginCount: 1,
                    swiftPackageCount: 1,
                    podCount: 0,
                  ),
                ),
              );
            });

            test(
              'with only Swift Package Manager plugins with preexisting standard CocoaPods Podfile',
              () async {
                final testFileSystem = MemoryFileSystem.test();
                final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                  fs: testFileSystem,
                  fakeFlutterVersion: FakeFlutterVersion(),
                );
                final File swiftPackagePluginPodspec = testFileSystem.file(
                  '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1/Package.swift',
                )..createSync(recursive: true);
                final plugins = <Plugin>[
                  FakePlugin(
                    name: 'swift_package_plugin_1',
                    platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                    pluginSwiftPackageManifestPath: swiftPackagePluginPodspec.path,
                  ),
                ];
                final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
                final File projectPodfile = testFileSystem.file('/path/to/Podfile')
                  ..createSync(recursive: true);
                projectPodfile.writeAsStringSync('Standard Podfile template');
                final cocoaPods = FakeCocoaPods(podFile: projectPodfile);
                final project = FakeFlutterProject(
                  usesSwiftPackageManager: true,
                  fileSystem: testFileSystem,
                );
                final XcodeBasedProject xcodeProject = platform == FlutterDarwinPlatform.ios
                    ? project.ios
                    : project.macos;
                xcodeProject.podfile.createSync(recursive: true);
                xcodeProject.podfile.writeAsStringSync('Standard Podfile template');
                xcodeProject.xcodeProjectInfoFile.createSync(recursive: true);
                xcodeProject.xcodeProjectInfoFile.writeAsStringSync(
                  'FlutterGeneratedPluginSwiftPackage',
                );
                final dependencyManagement = DarwinDependencyManagement(
                  project: project,
                  cocoapods: cocoaPods,
                  swiftPackageManager: swiftPackageManager,
                  fileSystem: testFileSystem,
                  featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),

                  analytics: testAnalytics,
                );
                await dependencyManagement.setUp(platform: platform, plugins: plugins);
                expect(swiftPackageManager.generated, isTrue);
                expect(cocoaPods.podfileSetup, isFalse);
                expect(
                  testAnalytics.sentEvents,
                  contains(
                    Event.flutterInjectDarwinPlugins(
                      platform: platform.name,
                      isModule: false,
                      swiftPackageManagerUsable: true,
                      swiftPackageManagerFeatureEnabled: true,
                      projectDisabledSwiftPackageManager: false,
                      projectHasSwiftPackageManagerIntegration: true,
                      pluginCount: 1,
                      swiftPackageCount: 1,
                      podCount: 0,
                    ),
                  ),
                );
              },
            );

            test(
              'with only Swift Package Manager plugins with preexisting custom CocoaPods Podfile',
              () async {
                final testFileSystem = MemoryFileSystem.test();
                final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                  fs: testFileSystem,
                  fakeFlutterVersion: FakeFlutterVersion(),
                );
                final File swiftPackagePluginPodspec = testFileSystem.file(
                  '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1/Package.swift',
                )..createSync(recursive: true);
                final plugins = <Plugin>[
                  FakePlugin(
                    name: 'swift_package_plugin_1',
                    platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                    pluginSwiftPackageManifestPath: swiftPackagePluginPodspec.path,
                  ),
                ];
                final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
                final File projectPodfile = testFileSystem.file('/path/to/Podfile')
                  ..createSync(recursive: true);
                projectPodfile.writeAsStringSync('Standard Podfile template');
                final cocoaPods = FakeCocoaPods(podFile: projectPodfile);
                final project = FakeFlutterProject(
                  usesSwiftPackageManager: true,
                  fileSystem: testFileSystem,
                );
                final XcodeBasedProject xcodeProject = platform == FlutterDarwinPlatform.ios
                    ? project.ios
                    : project.macos;
                xcodeProject.podfile.createSync(recursive: true);
                xcodeProject.podfile.writeAsStringSync('Non-Standard Podfile template');
                xcodeProject.xcodeProjectInfoFile.createSync(recursive: true);
                xcodeProject.xcodeProjectInfoFile.writeAsStringSync(
                  'FlutterGeneratedPluginSwiftPackage',
                );

                final dependencyManagement = DarwinDependencyManagement(
                  project: project,
                  cocoapods: cocoaPods,
                  swiftPackageManager: swiftPackageManager,
                  fileSystem: testFileSystem,
                  featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),

                  analytics: testAnalytics,
                );
                await dependencyManagement.setUp(platform: platform, plugins: plugins);
                expect(swiftPackageManager.generated, isTrue);
                expect(cocoaPods.podfileSetup, isFalse);
                expect(
                  testAnalytics.sentEvents,
                  contains(
                    Event.flutterInjectDarwinPlugins(
                      platform: platform.name,
                      isModule: false,
                      swiftPackageManagerUsable: true,
                      swiftPackageManagerFeatureEnabled: true,
                      projectDisabledSwiftPackageManager: false,
                      projectHasSwiftPackageManagerIntegration: true,
                      pluginCount: 1,
                      swiftPackageCount: 1,
                      podCount: 0,
                    ),
                  ),
                );
              },
            );

            test('with mixed plugins', () async {
              final testFileSystem = MemoryFileSystem.test();
              final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                fs: testFileSystem,
                fakeFlutterVersion: FakeFlutterVersion(),
              );
              final File cocoapodPluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1.podspec',
              )..createSync(recursive: true);
              final File swiftPackagePluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1/Package.swift',
              )..createSync(recursive: true);
              final plugins = <Plugin>[
                FakePlugin(
                  name: 'cocoapod_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginPodspecPath: cocoapodPluginPodspec.path,
                ),
                FakePlugin(
                  name: 'swift_package_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginSwiftPackageManifestPath: swiftPackagePluginPodspec.path,
                ),
                FakePlugin(
                  name: 'neither_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                ),
              ];
              final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
              final cocoaPods = FakeCocoaPods();
              final project = FakeFlutterProject(
                usesSwiftPackageManager: true,
                fileSystem: testFileSystem,
              );
              final XcodeBasedProject xcodeProject = platform == FlutterDarwinPlatform.ios
                  ? project.ios
                  : project.macos;
              xcodeProject.xcodeProjectInfoFile.createSync(recursive: true);
              xcodeProject.xcodeProjectInfoFile.writeAsStringSync(
                'FlutterGeneratedPluginSwiftPackage',
              );

              final dependencyManagement = DarwinDependencyManagement(
                project: project,
                cocoapods: cocoaPods,
                swiftPackageManager: swiftPackageManager,
                fileSystem: testFileSystem,
                featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),

                analytics: testAnalytics,
              );
              await dependencyManagement.setUp(platform: platform, plugins: plugins);
              expect(swiftPackageManager.generated, isTrue);
              expect(cocoaPods.podfileSetup, isTrue);
              expect(
                testAnalytics.sentEvents,
                contains(
                  Event.flutterInjectDarwinPlugins(
                    platform: platform.name,
                    isModule: false,
                    swiftPackageManagerUsable: true,
                    swiftPackageManagerFeatureEnabled: true,
                    projectDisabledSwiftPackageManager: false,
                    projectHasSwiftPackageManagerIntegration: true,
                    pluginCount: 2,
                    swiftPackageCount: 1,
                    podCount: 1,
                  ),
                ),
              );
            });
          });

          group('when not using Swift Package Manager', () {
            test('but project already migrated', () async {
              final testFileSystem = MemoryFileSystem.test();
              final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                fs: testFileSystem,
                fakeFlutterVersion: FakeFlutterVersion(),
              );
              final File cocoapodPluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1.podspec',
              )..createSync(recursive: true);
              final plugins = <Plugin>[
                FakePlugin(
                  name: 'cocoapod_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginPodspecPath: cocoapodPluginPodspec.path,
                ),
              ];
              final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
              final cocoaPods = FakeCocoaPods();
              final project = FakeFlutterProject(
                usesSwiftPackageManager: true,
                fileSystem: testFileSystem,
              );
              final XcodeBasedProject xcodeProject = platform == FlutterDarwinPlatform.ios
                  ? project.ios
                  : project.macos;
              xcodeProject.xcodeProjectInfoFile.createSync(recursive: true);
              xcodeProject.xcodeProjectInfoFile.writeAsStringSync(
                'FlutterGeneratedPluginSwiftPackage',
              );

              final dependencyManagement = DarwinDependencyManagement(
                project: project,
                cocoapods: cocoaPods,
                swiftPackageManager: swiftPackageManager,
                fileSystem: testFileSystem,
                featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
                analytics: testAnalytics,
              );
              await dependencyManagement.setUp(platform: platform, plugins: plugins);
              expect(swiftPackageManager.generated, isTrue);
              expect(cocoaPods.podfileSetup, isTrue);
              expect(
                testAnalytics.sentEvents,
                contains(
                  Event.flutterInjectDarwinPlugins(
                    platform: platform.name,
                    isModule: false,
                    swiftPackageManagerUsable: true,
                    swiftPackageManagerFeatureEnabled: true,
                    projectDisabledSwiftPackageManager: false,
                    projectHasSwiftPackageManagerIntegration: true,
                    pluginCount: 1,
                    swiftPackageCount: 0,
                    podCount: 1,
                  ),
                ),
              );
            });

            test('with only CocoaPod plugins', () async {
              final testFileSystem = MemoryFileSystem.test();
              final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                fs: testFileSystem,
                fakeFlutterVersion: FakeFlutterVersion(),
              );
              final File cocoapodPluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1.podspec',
              )..createSync(recursive: true);
              final plugins = <Plugin>[
                FakePlugin(
                  name: 'cocoapod_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginPodspecPath: cocoapodPluginPodspec.path,
                ),
              ];
              final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
              final cocoaPods = FakeCocoaPods();

              final dependencyManagement = DarwinDependencyManagement(
                project: FakeFlutterProject(fileSystem: testFileSystem),
                cocoapods: cocoaPods,
                swiftPackageManager: swiftPackageManager,
                fileSystem: testFileSystem,
                featureFlags: TestFeatureFlags(),
                analytics: testAnalytics,
              );
              await dependencyManagement.setUp(platform: platform, plugins: plugins);
              expect(swiftPackageManager.generated, isFalse);
              expect(cocoaPods.podfileSetup, isTrue);
              expect(
                testAnalytics.sentEvents,
                contains(
                  Event.flutterInjectDarwinPlugins(
                    platform: platform.name,
                    isModule: false,
                    swiftPackageManagerUsable: false,
                    swiftPackageManagerFeatureEnabled: false,
                    projectDisabledSwiftPackageManager: true,
                    projectHasSwiftPackageManagerIntegration: false,
                    pluginCount: 1,
                    swiftPackageCount: 0,
                    podCount: 1,
                  ),
                ),
              );
            });

            test('with only Swift Package Manager plugins', () async {
              final testFileSystem = MemoryFileSystem.test();
              final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                fs: testFileSystem,
                fakeFlutterVersion: FakeFlutterVersion(),
              );
              final File swiftPackagePluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1/Package.swift',
              )..createSync(recursive: true);
              final plugins = <Plugin>[
                FakePlugin(
                  name: 'swift_package_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginSwiftPackageManifestPath: swiftPackagePluginPodspec.path,
                ),
              ];
              final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
              final cocoaPods = FakeCocoaPods();

              final dependencyManagement = DarwinDependencyManagement(
                project: FakeFlutterProject(
                  fileSystem: testFileSystem,
                  compatibleWithSwiftPackageManager: true,
                ),
                cocoapods: cocoaPods,
                swiftPackageManager: swiftPackageManager,
                fileSystem: testFileSystem,
                featureFlags: TestFeatureFlags(),
                analytics: testAnalytics,
              );
              await dependencyManagement.setUp(platform: platform, plugins: plugins);
              expect(swiftPackageManager.generated, isFalse);
              expect(cocoaPods.podfileSetup, isTrue);
              expect(
                testAnalytics.sentEvents,
                contains(
                  Event.flutterInjectDarwinPlugins(
                    platform: platform.name,
                    isModule: false,
                    swiftPackageManagerUsable: false,
                    swiftPackageManagerFeatureEnabled: false,
                    projectDisabledSwiftPackageManager: true,
                    projectHasSwiftPackageManagerIntegration: false,
                    pluginCount: 1,
                    swiftPackageCount: 1,
                    podCount: 0,
                  ),
                ),
              );
            });

            test('when project is an ephemeral module', () async {
              final testFileSystem = MemoryFileSystem.test();
              final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                fs: testFileSystem,
                fakeFlutterVersion: FakeFlutterVersion(),
              );
              final File cocoapodPluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1.podspec',
              )..createSync(recursive: true);
              final plugins = <Plugin>[
                FakePlugin(
                  name: 'cocoapod_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginPodspecPath: cocoapodPluginPodspec.path,
                ),
              ];
              final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
              final cocoaPods = FakeCocoaPods();

              final dependencyManagement = DarwinDependencyManagement(
                project: FakeFlutterProject(
                  fileSystem: testFileSystem,
                  isModule: true,
                  isEphemeralModule: true,
                ),
                cocoapods: cocoaPods,
                swiftPackageManager: swiftPackageManager,
                fileSystem: testFileSystem,
                featureFlags: TestFeatureFlags(),
                analytics: testAnalytics,
              );
              await dependencyManagement.setUp(platform: platform, plugins: plugins);
              expect(swiftPackageManager.generated, isFalse);
              if (platform == FlutterDarwinPlatform.ios) {
                expect(cocoaPods.podfileSetup, isFalse);
                expect(testAnalytics.sentEvents, isEmpty);
              } else {
                expect(cocoaPods.podfileSetup, isTrue);
                expect(
                  testAnalytics.sentEvents,
                  contains(
                    Event.flutterInjectDarwinPlugins(
                      platform: platform.name,
                      isModule: true,
                      swiftPackageManagerUsable: false,
                      swiftPackageManagerFeatureEnabled: false,
                      projectDisabledSwiftPackageManager: true,
                      projectHasSwiftPackageManagerIntegration: false,
                      pluginCount: 1,
                      swiftPackageCount: 0,
                      podCount: 1,
                    ),
                  ),
                );
              }
            });

            test('when project is a non-ephemeral module', () async {
              final testFileSystem = MemoryFileSystem.test();
              final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
                fs: testFileSystem,
                fakeFlutterVersion: FakeFlutterVersion(),
              );
              final File cocoapodPluginPodspec = testFileSystem.file(
                '/path/to/cocoapod_plugin_1/darwin/cocoapod_plugin_1.podspec',
              )..createSync(recursive: true);
              final plugins = <Plugin>[
                FakePlugin(
                  name: 'cocoapod_plugin_1',
                  platforms: <String, PluginPlatform>{platform.name: FakePluginPlatform()},
                  pluginPodspecPath: cocoapodPluginPodspec.path,
                ),
              ];
              final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: plugins);
              final cocoaPods = FakeCocoaPods();

              final dependencyManagement = DarwinDependencyManagement(
                project: FakeFlutterProject(fileSystem: testFileSystem, isModule: true),
                cocoapods: cocoaPods,
                swiftPackageManager: swiftPackageManager,
                fileSystem: testFileSystem,
                featureFlags: TestFeatureFlags(),
                analytics: testAnalytics,
              );
              await dependencyManagement.setUp(platform: platform, plugins: plugins);
              expect(swiftPackageManager.generated, isFalse);
              expect(cocoaPods.podfileSetup, isTrue);
              expect(
                testAnalytics.sentEvents,
                contains(
                  Event.flutterInjectDarwinPlugins(
                    platform: platform.name,
                    isModule: true,
                    swiftPackageManagerUsable: false,
                    swiftPackageManagerFeatureEnabled: false,
                    projectDisabledSwiftPackageManager: true,
                    projectHasSwiftPackageManagerIntegration: false,
                    pluginCount: 1,
                    swiftPackageCount: 0,
                    podCount: 1,
                  ),
                ),
              );
            });
          });
        });
      });
    }

    test('does not reset output files not containing FlutterMacOS when using SwiftPM with macOS project', () async {
      final testFileSystem = MemoryFileSystem.test();
      final FakeAnalytics testAnalytics = getInitializedFakeAnalyticsInstance(
        fs: testFileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final swiftPackageManager = FakeSwiftPackageManager(expectedPlugins: []);
      final cocoaPods = FakeCocoaPods();
      final FlutterProject project = FakeFlutterProject(
        usesSwiftPackageManager: true,
        fileSystem: testFileSystem,
      );
      final MacOSProject xcodeProject = project.macos;
      xcodeProject.xcodeProjectInfoFile.createSync(recursive: true);
      xcodeProject.xcodeProjectInfoFile.writeAsStringSync('FlutterGeneratedPluginSwiftPackage');
      xcodeProject.outputFileList
        ..createSync(recursive: true)
        ..writeAsStringSync('Something else');

      final dependencyManagement = DarwinDependencyManagement(
        project: project,
        cocoapods: cocoaPods,
        swiftPackageManager: swiftPackageManager,
        fileSystem: testFileSystem,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
        analytics: testAnalytics,
      );
      await dependencyManagement.setUp(platform: FlutterDarwinPlatform.macos, plugins: []);
      expect(xcodeProject.outputFileList.readAsStringSync(), 'Something else');
    });
  });

  group('validatePluginSupportsSwiftPackageManager', () {
    late FileSystem fs;

    setUp(() {
      fs = MemoryFileSystem.test();
    });

    test('returns warning when podspec exists but no Package.swift', () {
      final plugin = Plugin(
        name: 'test_plugin',
        path: '/path/to/test_plugin/',
        defaultPackagePlatforms: const <String, String>{},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{
          IOSPlugin.kConfigKey: IOSPlugin(name: 'test_plugin', classPrefix: ''),
        },
        dependencies: <String>[],
        isDirectDependency: true,
        isDevDependency: false,
      );

      fs.directory('/path/to/test_plugin/ios').createSync(recursive: true);
      fs.file('/path/to/test_plugin/ios/test_plugin.podspec').createSync();

      final String? warning = DarwinDependencyManagement.validatePluginSupportsSwiftPackageManager(
        plugin,
        fileSystem: fs,
        platform: IOSPlugin.kConfigKey,
      );

      expect(warning, isNotNull);
      expect(warning, contains('does not have Swift Package Manager support'));
      expect(warning, contains(kSwiftPackageManagerDocsUrl));
    });

    test('returns null when Package.swift exists with FlutterFramework dependency', () {
      final plugin = Plugin(
        name: 'test_plugin',
        path: '/path/to/test_plugin/',
        defaultPackagePlatforms: const <String, String>{},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{
          IOSPlugin.kConfigKey: IOSPlugin(name: 'test_plugin', classPrefix: ''),
        },
        dependencies: <String>[],
        isDirectDependency: true,
        isDevDependency: false,
      );

      fs.directory('/path/to/test_plugin/ios/test_plugin').createSync(recursive: true);
      fs.file('/path/to/test_plugin/ios/test_plugin/Package.swift').writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "test_plugin",
    platforms: [
        .iOS("13.0"),
    ],
    products: [
        .library(name: "test-plugin", targets: ["test_plugin"]),
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .target(
            name: "test_plugin",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework")
            ]
        ),
    ]
)
''');

      final String? warning = DarwinDependencyManagement.validatePluginSupportsSwiftPackageManager(
        plugin,
        fileSystem: fs,
        platform: IOSPlugin.kConfigKey,
      );

      expect(warning, isNull);
    });

    test('returns warning when Package.swift exists without FlutterFramework dependency', () {
      final plugin = Plugin(
        name: 'test_plugin',
        path: '/path/to/test_plugin/',
        defaultPackagePlatforms: const <String, String>{},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{
          IOSPlugin.kConfigKey: IOSPlugin(name: 'test_plugin', classPrefix: ''),
        },
        dependencies: <String>[],
        isDirectDependency: true,
        isDevDependency: false,
      );

      fs.directory('/path/to/test_plugin/ios/test_plugin').createSync(recursive: true);
      fs.file('/path/to/test_plugin/ios/test_plugin/Package.swift').writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "test_plugin",
    platforms: [
        .iOS("13.0"),
    ],
    products: [
        .library(name: "test-plugin", targets: ["test_plugin"]),
    ],
    dependencies: [],
    targets: [
        .target(name: "test_plugin")
    ]
)
''');

      final String? warning = DarwinDependencyManagement.validatePluginSupportsSwiftPackageManager(
        plugin,
        fileSystem: fs,
        platform: IOSPlugin.kConfigKey,
      );

      expect(warning, isNotNull);
      expect(warning, contains('is missing a dependency on FlutterFramework'));
      expect(warning, contains(kSwiftPackageManagerDocsUrl));
    });

    test('works with macOS platform', () {
      final plugin = Plugin(
        name: 'test_plugin',
        path: '/path/to/test_plugin/',
        defaultPackagePlatforms: const <String, String>{},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{
          MacOSPlugin.kConfigKey: MacOSPlugin(name: 'test_plugin'),
        },
        dependencies: <String>[],
        isDirectDependency: true,
        isDevDependency: false,
      );

      fs.directory('/path/to/test_plugin/macos').createSync(recursive: true);
      fs.file('/path/to/test_plugin/macos/test_plugin.podspec').createSync();

      final String? warning = DarwinDependencyManagement.validatePluginSupportsSwiftPackageManager(
        plugin,
        fileSystem: fs,
        platform: MacOSPlugin.kConfigKey,
      );

      expect(warning, isNotNull);
      expect(warning, contains('macos'));
    });

    test('returns null when plugin does not support the platform', () {
      final plugin = Plugin(
        name: 'test_plugin',
        path: '/path/to/test_plugin/',
        defaultPackagePlatforms: const <String, String>{},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{
          AndroidPlugin.kConfigKey: AndroidPlugin(
            name: 'test_plugin',
            package: 'com.example.test',
            pluginClass: 'TestPlugin',
            pluginPath: '/path/to/test_plugin/',
          ),
        },
        dependencies: <String>[],
        isDirectDependency: true,
        isDevDependency: false,
      );

      final String? warning = DarwinDependencyManagement.validatePluginSupportsSwiftPackageManager(
        plugin,
        fileSystem: fs,
        platform: IOSPlugin.kConfigKey,
      );

      expect(warning, isNull);
    });

    test('works with sharedDarwinSource plugins', () {
      final plugin = Plugin(
        name: 'test_plugin',
        path: '/path/to/test_plugin/',
        defaultPackagePlatforms: const <String, String>{},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{
          IOSPlugin.kConfigKey: IOSPlugin(
            name: 'test_plugin',
            classPrefix: '',
            sharedDarwinSource: true,
          ),
          MacOSPlugin.kConfigKey: MacOSPlugin(name: 'test_plugin', sharedDarwinSource: true),
        },
        dependencies: <String>[],
        isDirectDependency: true,
        isDevDependency: false,
      );

      fs.directory('/path/to/test_plugin/darwin').createSync(recursive: true);
      fs.file('/path/to/test_plugin/darwin/test_plugin.podspec').createSync();

      final String? iosWarning =
          DarwinDependencyManagement.validatePluginSupportsSwiftPackageManager(
            plugin,
            fileSystem: fs,
            platform: IOSPlugin.kConfigKey,
          );

      expect(iosWarning, isNotNull);
      expect(iosWarning, contains('does not have Swift Package Manager support'));

      final String? macosWarning =
          DarwinDependencyManagement.validatePluginSupportsSwiftPackageManager(
            plugin,
            fileSystem: fs,
            platform: MacOSPlugin.kConfigKey,
          );

      expect(macosWarning, isNotNull);
      expect(macosWarning, contains('does not have Swift Package Manager support'));
    });

    group('when building from a plugin example app', () {
      const pluginPubspec = '''
name: my_plugin
description: A test plugin.
version: 0.0.1
flutter:
  plugin:
    platforms:
      ios:
        pluginClass: MyPlugin
''';

      const nonPluginPubspec = '''
name: my_app
description: A test app.
version: 0.0.1
''';

      test('does not warn when project is not an example app', () async {
        final testFileSystem = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
          fs: testFileSystem,
          fakeFlutterVersion: FakeFlutterVersion(),
        );

        // Plugin has only podspec (no Package.swift), which would normally warn.
        testFileSystem.file('/my_plugin/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(pluginPubspec);
        testFileSystem.file('/my_plugin/ios/my_plugin.podspec').createSync(recursive: true);

        final plugin = FakePlugin(
          name: 'my_plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginPodspecPath: '/my_plugin/ios/my_plugin.podspec',
        );

        // Directory is NOT an example app (default 'app_name'), so validation should be skipped.
        final dependencyManagement = DarwinDependencyManagement(
          project: FakeFlutterProject(fileSystem: testFileSystem),
          cocoapods: FakeCocoaPods(),
          swiftPackageManager: FakeSwiftPackageManager(),
          fileSystem: testFileSystem,
          featureFlags: TestFeatureFlags(),

          analytics: fakeAnalytics,
        );

        await dependencyManagement.setUp(platform: FlutterDarwinPlatform.ios, plugins: [plugin]);
        // The example-app-specific warning (always contains the docs URL) should not fire.
        expect(testLogger.warningText, isNot(contains(kSwiftPackageManagerDocsUrl)));
      });

      test('does not warn when parent pubspec is malformed', () async {
        final testFileSystem = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
          fs: testFileSystem,
          fakeFlutterVersion: FakeFlutterVersion(),
        );

        // Write an invalid YAML pubspec.
        testFileSystem.file('/my_plugin/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('invalid: yaml: content: [[[');
        testFileSystem.file('/my_plugin/ios/my_plugin.podspec').createSync(recursive: true);

        final plugin = FakePlugin(
          name: 'my_plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginPodspecPath: '/my_plugin/ios/my_plugin.podspec',
        );

        final dependencyManagement = DarwinDependencyManagement(
          project: FakeFlutterProject(
            fileSystem: testFileSystem,
            directoryOverride: '/my_plugin/example',
          ),
          cocoapods: FakeCocoaPods(),
          swiftPackageManager: FakeSwiftPackageManager(),
          fileSystem: testFileSystem,
          featureFlags: TestFeatureFlags(),

          analytics: fakeAnalytics,
        );

        await dependencyManagement.setUp(platform: FlutterDarwinPlatform.ios, plugins: [plugin]);
        // Should not fire the example-app-specific warning (always contains the docs URL).
        expect(testLogger.warningText, isNot(contains(kSwiftPackageManagerDocsUrl)));
      });

      test('does not warn when parent directory has no pubspec.yaml', () async {
        final testFileSystem = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
          fs: testFileSystem,
          fakeFlutterVersion: FakeFlutterVersion(),
        );

        testFileSystem.file('/my_plugin/ios/my_plugin.podspec').createSync(recursive: true);
        // No parent pubspec created.

        final plugin = FakePlugin(
          name: 'my_plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginPodspecPath: '/my_plugin/ios/my_plugin.podspec',
        );

        final dependencyManagement = DarwinDependencyManagement(
          project: FakeFlutterProject(
            fileSystem: testFileSystem,
            directoryOverride: '/my_plugin/example',
          ),
          cocoapods: FakeCocoaPods(),
          swiftPackageManager: FakeSwiftPackageManager(expectedPlugins: [plugin]),
          fileSystem: testFileSystem,
          featureFlags: TestFeatureFlags(),

          analytics: fakeAnalytics,
        );

        await dependencyManagement.setUp(platform: FlutterDarwinPlatform.ios, plugins: [plugin]);
        expect(testLogger.warningText, isNot(contains(kSwiftPackageManagerDocsUrl)));
      });

      test('does not warn when parent is not a Flutter plugin', () async {
        final testFileSystem = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
          fs: testFileSystem,
          fakeFlutterVersion: FakeFlutterVersion(),
        );

        testFileSystem.file('/my_plugin/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync(nonPluginPubspec);
        testFileSystem.file('/my_plugin/ios/my_plugin.podspec').createSync(recursive: true);

        final plugin = FakePlugin(
          name: 'my_plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginPodspecPath: '/my_plugin/ios/my_plugin.podspec',
        );

        final dependencyManagement = DarwinDependencyManagement(
          project: FakeFlutterProject(
            fileSystem: testFileSystem,
            directoryOverride: '/my_plugin/example',
          ),
          cocoapods: FakeCocoaPods(),
          swiftPackageManager: FakeSwiftPackageManager(expectedPlugins: [plugin]),
          fileSystem: testFileSystem,
          featureFlags: TestFeatureFlags(),

          analytics: fakeAnalytics,
        );

        await dependencyManagement.setUp(platform: FlutterDarwinPlatform.ios, plugins: [plugin]);
        expect(testLogger.warningText, isNot(contains(kSwiftPackageManagerDocsUrl)));
      });

      test('does not warn when plugin name not found in plugins list', () async {
        final testFileSystem = MemoryFileSystem.test();
        final testLogger = BufferLogger.test();
        final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
          fs: testFileSystem,
          fakeFlutterVersion: FakeFlutterVersion(),
        );

        // Parent pubspec declares name 'other_plugin', but plugin list has 'my_plugin'.
        testFileSystem.file('/my_plugin/pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: other_plugin
description: A test plugin.
version: 0.0.1
flutter:
  plugin:
    platforms:
      ios:
        pluginClass: OtherPlugin
''');
        testFileSystem.file('/my_plugin/ios/my_plugin.podspec').createSync(recursive: true);

        final plugin = FakePlugin(
          name: 'my_plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginPodspecPath: '/my_plugin/ios/my_plugin.podspec',
        );

        final dependencyManagement = DarwinDependencyManagement(
          project: FakeFlutterProject(
            fileSystem: testFileSystem,
            directoryOverride: '/my_plugin/example',
          ),
          cocoapods: FakeCocoaPods(),
          swiftPackageManager: FakeSwiftPackageManager(expectedPlugins: [plugin]),
          fileSystem: testFileSystem,
          featureFlags: TestFeatureFlags(),

          analytics: fakeAnalytics,
        );

        await dependencyManagement.setUp(platform: FlutterDarwinPlatform.ios, plugins: [plugin]);
        expect(testLogger.warningText, isNot(contains(kSwiftPackageManagerDocsUrl)));
      });
    });
  });

  group('validatePluginSupport', () {
    for (final platform in supportedPlatforms) {
      test('warns when Swift Package Manager is disabled for ${platform.name}', () async {
        final fileSystem = MemoryFileSystem.test();
        final logger = BufferLogger.test();
        final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
          fs: fileSystem,
          fakeFlutterVersion: FakeFlutterVersion(),
        );
        final XcodeBasedProject project = switch (platform) {
          FlutterDarwinPlatform.ios => FakeIosProject(
            fileSystem: fileSystem,
            usesSwiftPackageManager: false,
            compatibleWithSwiftPackageManager: true,
          ),
          FlutterDarwinPlatform.macos => FakeMacOSProject(
            fileSystem: fileSystem,
            usesSwiftPackageManager: false,
            compatibleWithSwiftPackageManager: true,
          ),
        };

        await DarwinDependencyManagement.validatePluginSupport(
          platform: platform,
          xcodeProject: project,
          plugins: <Plugin>[],
          fileSystem: fileSystem,
          logger: logger,
          cocoapods: FakeCocoaPods(),
          analytics: fakeAnalytics,
          featureFlags: TestFeatureFlags(),
        );

        expect(
          logger.warningText,
          'Swift Package Manager is currently disabled. $kSwiftPackageManagerDisabledWarning '
          'To re-enable it, run "flutter config --enable-swift-package-manager"\n',
        );
      });
    }

    test('does not warn when Swift Package Manager is unavailable', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(
        fileSystem: fileSystem,
        usesSwiftPackageManager: false,
        compatibleWithSwiftPackageManager: false,
      );

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: <Plugin>[],
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: FakeCocoaPods(),
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(logger.warningText, isEmpty);
    });

    test('warns when iOS project is an ephemeral module', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(
        fileSystem: fileSystem,
        usesSwiftPackageManager: false,
        isEphemeralModule: true,
      );

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: <Plugin>[],
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: FakeCocoaPods(),
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(
        logger.warningText,
        'Swift Package Manager does not support ephemeral modules. Please convert to use a standard '
        'iOS project. Migrating to a standard project will make it incompatible with legacy '
        'CocoaPods integration\n'
        '$kConvertIOSEphemeralModule\n'
        "  3. If you've already integrated your Flutter module into your iOS app, you must also "
        'migrate to SwiftPM integration:\n'
        '     https://docs.flutter.dev/add-to-app/ios/project-setup#migrate-legacy-integration\n',
      );
    });

    test('does not warn when iOS project is a non-ephemeral module', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(
        fileSystem: fileSystem,
        usesSwiftPackageManager: true,
        parent: FakeFlutterProject(fileSystem: fileSystem, isModule: true),
      );

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: <Plugin>[],
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: FakeCocoaPods(),
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(logger.warningText, isEmpty);
    });

    test('does not warn for macOS when project is an ephemeral iOS module', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeMacOSProject(
        fileSystem: fileSystem,
        usesSwiftPackageManager: true,
        parent: FakeFlutterProject(fileSystem: fileSystem, isModule: true, isEphemeralModule: true),
      );

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.macos,
        xcodeProject: project,
        plugins: <Plugin>[],
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: FakeCocoaPods(),
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(logger.warningText, isEmpty);
    });

    test('when plugin does not support platform', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final cocoapods = FakeCocoaPods();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(fileSystem: fileSystem, usesSwiftPackageManager: true);
      final plugins = <Plugin>[FakePlugin(name: 'plugin', platforms: <String, PluginPlatform>{})];

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: plugins,
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: cocoapods,
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(logger.warningText, isEmpty);
      expect(fakeAnalytics.sentEvents, isEmpty);
    });

    test('filters plugins for the correct implementation', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final cocoapods = FakeCocoaPods();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(fileSystem: fileSystem, usesSwiftPackageManager: true);

      final appFacingPlugin = Plugin(
        name: 'foo',
        path: '',
        defaultPackagePlatforms: const <String, String>{IOSPlugin.kConfigKey: 'foo_ios'},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{},
        dependencies: const <String>[],
        isDirectDependency: true,
        isDevDependency: false,
      );
      final iosPlatformPlugin = Plugin(
        name: 'foo_ios',
        path: '/foo_ios',
        implementsPackage: 'foo',
        defaultPackagePlatforms: const <String, String>{},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{
          IOSPlugin.kConfigKey: IOSPlugin(name: 'foo_ios', classPrefix: ''),
        },
        dependencies: const <String>[],
        isDirectDependency: false,
        isDevDependency: false,
      );
      final overrideIosPlatformPlugin = Plugin(
        name: 'foo_ios_override',
        path: '/foo_ios_override',
        implementsPackage: 'foo',
        defaultPackagePlatforms: const <String, String>{},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{
          IOSPlugin.kConfigKey: IOSPlugin(name: 'foo_ios_override', classPrefix: ''),
        },
        dependencies: const <String>[],
        isDirectDependency: true,
        isDevDependency: false,
      );
      final androidPlatformPlugin = Plugin(
        name: 'foo_android',
        path: '/foo_android',
        implementsPackage: 'foo',
        defaultPackagePlatforms: const <String, String>{},
        pluginDartClassPlatforms: const <String, DartPluginClassAndFilePair>{},
        platforms: const <String, PluginPlatform>{
          AndroidPlugin.kConfigKey: AndroidPlugin(
            name: 'foo_android',
            package: 'com.example',
            pluginPath: '',
          ),
        },
        dependencies: const <String>[],
        isDirectDependency: false,
        isDevDependency: false,
      );
      fileSystem.file('/foo_ios/ios/foo_ios.podspec').createSync(recursive: true);
      fileSystem
          .file('/foo_ios_override/ios/foo_ios_override/Package.swift')
          .createSync(recursive: true);
      fileSystem.file('/foo_ios_override/ios/foo_ios_override.podspec').createSync(recursive: true);

      final plugins = <Plugin>[
        appFacingPlugin,
        iosPlatformPlugin,
        androidPlatformPlugin,
        overrideIosPlatformPlugin,
      ];

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: plugins,
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: cocoapods,
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );
      expect(logger.warningText, isEmpty);
      expect(logger.errorText, isEmpty);
      expect(fakeAnalytics.sentEvents, isEmpty);
    });

    test('when plugin supports platform but has no podspec or manifest', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final cocoapods = FakeCocoaPods();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(fileSystem: fileSystem, usesSwiftPackageManager: true);
      final plugins = <Plugin>[
        FakePlugin(
          name: 'plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
        ),
      ];

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: plugins,
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: cocoapods,
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(logger.warningText, isEmpty);
      expect(fakeAnalytics.sentEvents, isEmpty);
    });

    test('throws when using SwiftPM-only plugin but SwiftPM is disabled', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final cocoapods = FakeCocoaPods();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(
        fileSystem: fileSystem,
        usesSwiftPackageManager: false,
        compatibleWithSwiftPackageManager: true,
      );
      final plugins = <Plugin>[
        FakePlugin(
          name: 'plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginSwiftPackageManifestPath: '/plugin/ios/plugin/Package.swift',
        ),
      ];

      expect(
        () => DarwinDependencyManagement.validatePluginSupport(
          platform: FlutterDarwinPlatform.ios,
          xcodeProject: project,
          plugins: plugins,
          fileSystem: fileSystem,
          logger: logger,
          cocoapods: cocoapods,
          analytics: fakeAnalytics,
          featureFlags: TestFeatureFlags(),
        ),
        throwsToolExit(
          message:
              'The following plugin(s) are only compatible with Swift Package Manager:\n'
              '  - plugin\n\n'
              'Try enabling Swift Package Manager by running '
              '"flutter config --enable-swift-package-manager" or remove the '
              'plugin as a dependency.',
        ),
      );
    });

    test('throws when using SwiftPM-only plugin but project does not support SwiftPM', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final cocoapods = FakeCocoaPods();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(
        fileSystem: fileSystem,
        usesSwiftPackageManager: false,
        compatibleWithSwiftPackageManager: false,
      );
      final plugins = <Plugin>[
        FakePlugin(
          name: 'plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginSwiftPackageManifestPath: '/plugin/ios/plugin/Package.swift',
        ),
      ];

      expect(
        () => DarwinDependencyManagement.validatePluginSupport(
          platform: FlutterDarwinPlatform.ios,
          xcodeProject: project,
          plugins: plugins,
          fileSystem: fileSystem,
          logger: logger,
          cocoapods: cocoapods,
          analytics: fakeAnalytics,
          featureFlags: TestFeatureFlags(),
        ),
        throwsToolExit(
          message:
              'The following plugin(s) are only compatible with Swift Package Manager:\n'
              '  - plugin\n\n'
              'Your project does not currently support Swift Package Manager. To support Swift Package Manager:\n'
              '  - Ensure Xcode 15+ is being used '
              '  - Enable Swift Package Manager feature by running '
              '"flutter config --enable-swift-package-manager"',
        ),
      );
    });

    test('warns when CocoaPod-only plugins', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final cocoapods = FakeCocoaPods();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(fileSystem: fileSystem, usesSwiftPackageManager: true);
      final plugins = <Plugin>[
        FakePlugin(
          name: 'plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginPodspecPath: '/plugin/ios/plugin.podspec',
        ),
      ];

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: plugins,
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: cocoapods,
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(
        logger.warningText,
        'The following plugins do not support Swift Package Manager for ios:\n'
        '  - plugin\n'
        'This will become an error in a future version of Flutter.\n'
        "It's possible support was added in a newer version. "
        'You can upgrade the plugin versions by running:\n'
        '  flutter pub upgrade plugin\n'
        'You can try upgrading to new major versions, which may include breaking changes, '
        'by running:\n'
        '  flutter pub upgrade --major-versions plugin\n'
        'If the warning persists after upgrading, contact the plugin maintainers to request '
        'Swift Package Manager adoption.\n',
      );
      expect(
        fakeAnalytics.sentEvents,
        contains(
          Event.appleUsageEvent(workflow: 'cocoapod-only-plugin-warning', parameter: 'plugin'),
        ),
      );
    });

    test('warns and sends analytics for multiple CocoaPod-only plugins', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final cocoapods = FakeCocoaPods();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(fileSystem: fileSystem, usesSwiftPackageManager: true);
      final plugins = <Plugin>[
        FakePlugin(
          name: 'plugin_a',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginPodspecPath: '/plugin_a/ios/plugin_a.podspec',
        ),
        FakePlugin(
          name: 'plugin_b',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginPodspecPath: '/plugin_b/ios/plugin_b.podspec',
        ),
      ];

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: plugins,
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: cocoapods,
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(
        logger.warningText,
        'The following plugins do not support Swift Package Manager for ios:\n'
        '  - plugin_a\n'
        '  - plugin_b\n'
        'This will become an error in a future version of Flutter.\n'
        "It's possible support was added in a newer version. "
        'You can upgrade the plugin versions by running:\n'
        '  flutter pub upgrade plugin_a plugin_b\n'
        'You can try upgrading to new major versions, which may include breaking changes, '
        'by running:\n'
        '  flutter pub upgrade --major-versions plugin_a plugin_b\n'
        'If the warning persists after upgrading, contact the plugin maintainers to request '
        'Swift Package Manager adoption.\n',
      );
      expect(fakeAnalytics.sentEvents, <Event>[
        Event.appleUsageEvent(workflow: 'cocoapod-only-plugin-warning', parameter: 'plugin_a'),
        Event.appleUsageEvent(workflow: 'cocoapod-only-plugin-warning', parameter: 'plugin_b'),
      ]);
    });

    test('warns when CocoaPod is removeable and podfile matches original', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(fileSystem: fileSystem, usesSwiftPackageManager: true);
      project.xcodeProjectInfoFile.createSync(recursive: true);
      project.xcodeProjectInfoFile.writeAsStringSync('FlutterGeneratedPluginSwiftPackage');
      project.podfile.createSync(recursive: true);
      project.podfile.writeAsStringSync('template');

      final cocoapods = FakeCocoaPods(
        podFile: fileSystem.file('template')
          ..createSync()
          ..writeAsStringSync('template'),
        configIncludesPods: false,
      );

      final plugins = <Plugin>[
        FakePlugin(
          name: 'plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginSwiftPackageManifestPath: '/plugin/ios/plugin/Package.swift',
        ),
      ];

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: plugins,
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: cocoapods,
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(
        logger.warningText,
        'All plugins found for ios are Swift Packages, but your project still has CocoaPods integration. '
        'To remove CocoaPods integration, complete the following steps:\n'
        '  * In the ios/ directory run "pod deintegrate"\n'
        '  * Also in the ios/ directory, delete the Podfile\n\n'
        "Removing CocoaPods integration will improve the project's build time.\n",
      );
      expect(fakeAnalytics.sentEvents, isEmpty);
    });

    test('warns when CocoaPod is removeable and podfile does not match original', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(fileSystem: fileSystem, usesSwiftPackageManager: true);
      project.xcodeProjectInfoFile.createSync(recursive: true);
      project.xcodeProjectInfoFile.writeAsStringSync('FlutterGeneratedPluginSwiftPackage');
      project.podfile.createSync(recursive: true);
      project.podfile.writeAsStringSync('modified');

      final cocoapods = FakeCocoaPods(
        podFile: fileSystem.file('template')
          ..createSync()
          ..writeAsStringSync('template'),
        configIncludesPods: false,
      );

      final plugins = <Plugin>[
        FakePlugin(
          name: 'plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginSwiftPackageManifestPath: '/plugin/ios/plugin/Package.swift',
        ),
      ];

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: plugins,
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: cocoapods,
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(
        logger.warningText,
        'All plugins found for ios are Swift Packages, but your project still has CocoaPods integration. '
        'Your project uses a non-standard Podfile and will need to be migrated to Swift Package Manager manually. '
        'Some steps you may need to complete include:\n'
        '  * In the ios/ directory run "pod deintegrate"\n'
        '  * Transition any Pod dependencies to Swift Package equivalents. See https://developer.apple.com/documentation/xcode/adding-package-dependencies-to-your-app\n'
        '  * Transition any custom logic\n\n'
        "Removing CocoaPods integration will improve the project's build time.\n",
      );
      expect(fakeAnalytics.sentEvents, isEmpty);
    });

    test('warning when CocoaPod is removeable includes step to edit xcconfig', () async {
      final fileSystem = MemoryFileSystem.test();
      final logger = BufferLogger.test();
      final FakeAnalytics fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: fileSystem,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      final project = FakeIosProject(fileSystem: fileSystem, usesSwiftPackageManager: true);
      project.xcodeProjectInfoFile.createSync(recursive: true);
      project.xcodeProjectInfoFile.writeAsStringSync('FlutterGeneratedPluginSwiftPackage');
      project.podfile.createSync(recursive: true);
      project.podfile.writeAsStringSync('template');

      final cocoapods = FakeCocoaPods(
        podFile: fileSystem.file('template')
          ..createSync()
          ..writeAsStringSync('template'),
      );

      final plugins = <Plugin>[
        FakePlugin(
          name: 'plugin',
          platforms: <String, PluginPlatform>{IOSPlugin.kConfigKey: FakePluginPlatform()},
          pluginSwiftPackageManifestPath: '/plugin/ios/plugin/Package.swift',
        ),
      ];

      await DarwinDependencyManagement.validatePluginSupport(
        platform: FlutterDarwinPlatform.ios,
        xcodeProject: project,
        plugins: plugins,
        fileSystem: fileSystem,
        logger: logger,
        cocoapods: cocoapods,
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
      );

      expect(
        logger.warningText,
        'All plugins found for ios are Swift Packages, but your project still has CocoaPods integration. '
        'To remove CocoaPods integration, complete the following steps:\n'
        '  * In the ios/ directory run "pod deintegrate"\n'
        '  * Also in the ios/ directory, delete the Podfile\n'
        '  * Remove the include to "Pods/Target Support Files/Pods-Runner/Pods-Runner.debug.xcconfig" in your ios/Flutter/Debug.xcconfig\n'
        '  * Remove the include to "Pods/Target Support Files/Pods-Runner/Pods-Runner.release.xcconfig" in your ios/Flutter/Release.xcconfig\n\n'
        "Removing CocoaPods integration will improve the project's build time.\n",
      );
      expect(fakeAnalytics.sentEvents, isEmpty);
    });
  });
}

class FakeIosProject extends Fake implements IosProject {
  FakeIosProject({
    required MemoryFileSystem fileSystem,
    required this.usesSwiftPackageManager,
    this._compatibleWithSwiftPackageManager,
    this.isEphemeralModule = false,
    FlutterProject? parent,
  }) : parent = parent ?? FakeFlutterProject(fileSystem: fileSystem),
       hostAppRoot = fileSystem.directory('app_name').childDirectory('ios');

  @override
  final bool isEphemeralModule;

  @override
  Directory hostAppRoot;

  @override
  final FlutterProject parent;

  @override
  File get podfile => hostAppRoot.childFile('Podfile');

  @override
  File get podfileLock => hostAppRoot.childFile('Podfile.lock');

  @override
  Directory get xcodeProject => hostAppRoot.childDirectory('Runner.xcodeproj');

  @override
  File get xcodeProjectInfoFile => xcodeProject.childFile('project.pbxproj');

  @override
  bool get flutterPluginSwiftPackageInProjectSettings {
    return xcodeProjectInfoFile.existsSync() &&
        xcodeProjectInfoFile.readAsStringSync().contains('FlutterGeneratedPluginSwiftPackage');
  }

  @override
  bool usesSwiftPackageManager;

  final bool? _compatibleWithSwiftPackageManager;

  @override
  bool get compatibleWithSwiftPackageManager =>
      _compatibleWithSwiftPackageManager ?? usesSwiftPackageManager;

  @override
  Directory get managedDirectory => hostAppRoot.childDirectory('Flutter');

  @override
  File xcodeConfigFor(String mode) => managedDirectory.childFile('$mode.xcconfig');
}

class FakeMacOSProject extends Fake implements MacOSProject {
  FakeMacOSProject({
    required MemoryFileSystem fileSystem,
    required this.usesSwiftPackageManager,
    this._compatibleWithSwiftPackageManager,
    FlutterProject? parent,
  }) : parent = parent ?? FakeFlutterProject(fileSystem: fileSystem),
       hostAppRoot = fileSystem.directory('app_name').childDirectory('macos');

  @override
  Directory hostAppRoot;

  @override
  final FlutterProject parent;

  @override
  File get podfile => hostAppRoot.childFile('Podfile');

  @override
  File get podfileLock => hostAppRoot.childFile('Podfile.lock');

  @override
  Directory get xcodeProject => hostAppRoot.childDirectory('Runner.xcodeproj');

  @override
  File get xcodeProjectInfoFile => xcodeProject.childFile('project.pbxproj');

  @override
  bool get flutterPluginSwiftPackageInProjectSettings {
    return xcodeProjectInfoFile.existsSync() &&
        xcodeProjectInfoFile.readAsStringSync().contains('FlutterGeneratedPluginSwiftPackage');
  }

  @override
  bool usesSwiftPackageManager;

  final bool? _compatibleWithSwiftPackageManager;

  @override
  bool get compatibleWithSwiftPackageManager =>
      _compatibleWithSwiftPackageManager ?? usesSwiftPackageManager;

  @override
  Directory get managedDirectory => hostAppRoot.childDirectory('Flutter');

  @override
  File xcodeConfigFor(String mode) => managedDirectory.childFile('Flutter-$mode.xcconfig');

  @override
  Directory get ephemeralDirectory => managedDirectory.childDirectory('ephemeral');

  @override
  File get outputFileList => ephemeralDirectory.childFile('FlutterOutputs.xcfilelist');
}

class FakeFlutterProject extends Fake implements FlutterProject {
  FakeFlutterProject({
    required this.fileSystem,
    this.usesSwiftPackageManager = false,
    this.isModule = false,
    this.isEphemeralModule = false,
    this.directoryOverride,
    this.compatibleWithSwiftPackageManager,
  });

  final MemoryFileSystem fileSystem;
  final bool usesSwiftPackageManager;
  final bool isEphemeralModule;
  final String? directoryOverride;

  @override
  Directory get directory => fileSystem.directory(directoryOverride ?? 'app_name');
  final bool? compatibleWithSwiftPackageManager;

  @override
  late final ios = FakeIosProject(
    fileSystem: fileSystem,
    usesSwiftPackageManager: usesSwiftPackageManager,
    compatibleWithSwiftPackageManager: compatibleWithSwiftPackageManager,
    isEphemeralModule: isEphemeralModule,
  );

  @override
  late final macos = FakeMacOSProject(
    fileSystem: fileSystem,
    usesSwiftPackageManager: usesSwiftPackageManager,
    compatibleWithSwiftPackageManager: compatibleWithSwiftPackageManager,
  );

  @override
  final bool isModule;
}

class FakeSwiftPackageManager extends Fake implements SwiftPackageManager {
  FakeSwiftPackageManager({this.expectedPlugins});

  bool generated = false;
  final List<Plugin>? expectedPlugins;

  @override
  Future<void> generatePluginsSwiftPackage(
    List<Plugin> plugins,
    FlutterDarwinPlatform platform,
    XcodeBasedProject project, {
    bool flutterAsADependency = true,
  }) async {
    generated = true;
    expect(plugins, expectedPlugins);
  }
}

class FakeCocoaPods extends Fake implements CocoaPods {
  FakeCocoaPods({this.podFile, this.configIncludesPods = true});

  File? podFile;

  bool podfileSetup = false;
  bool addedPodDependencyToFlutterXcconfig = false;
  bool configIncludesPods;

  @override
  Future<void> setupPodfile(XcodeBasedProject xcodeProject) async {
    podfileSetup = true;
  }

  @override
  void addPodsDependencyToFlutterXcconfig(XcodeBasedProject xcodeProject) {
    addedPodDependencyToFlutterXcconfig = true;
  }

  @override
  Future<File> getPodfileTemplate(XcodeBasedProject xcodeProject, Directory runnerProject) async {
    return podFile!;
  }

  @override
  bool xcconfigIncludesPods(File xcodeConfig) {
    return configIncludesPods;
  }

  @override
  String includePodsXcconfig(String mode) {
    return 'Pods/Target Support Files/Pods-Runner/Pods-Runner.${mode.toLowerCase()}.xcconfig';
  }
}

class FakePlugin extends Fake implements Plugin {
  FakePlugin({
    required this.name,
    required this.platforms,
    this._pluginSwiftPackageManifestPath,
    this._pluginPodspecPath,
  });

  final String? _pluginSwiftPackageManifestPath;

  final String? _pluginPodspecPath;

  @override
  final String name;

  @override
  final Map<String, PluginPlatform> platforms;

  @override
  final List<String> dependencies = const <String>[];

  @override
  String? get implementsPackage => null;

  @override
  Map<String, String> get defaultPackagePlatforms => const <String, String>{};

  @override
  Map<String, DartPluginClassAndFilePair> get pluginDartClassPlatforms =>
      const <String, DartPluginClassAndFilePair>{};

  @override
  bool get isDirectDependency => true;

  @override
  bool get isDevDependency => false;

  @override
  VersionConstraint? get flutterConstraint => null;

  @override
  String? pluginSwiftPackageManifestPath(FileSystem fileSystem, String platform) {
    return _pluginSwiftPackageManifestPath;
  }

  @override
  String? pluginPodspecPath(FileSystem fileSystem, String platform) {
    return _pluginPodspecPath;
  }

  @override
  bool supportSwiftPackageManagerForPlatform(FileSystem fileSystem, String platform) {
    return _pluginSwiftPackageManifestPath != null;
  }

  @override
  bool supportCocoapodsForPlatform(FileSystem fileSystem, String platform) {
    return _pluginPodspecPath != null;
  }
}

class FakePluginPlatform extends Fake implements PluginPlatform {}
