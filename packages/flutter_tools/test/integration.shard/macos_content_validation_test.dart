// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/darwin/darwin.dart';

import '../src/common.dart';
import 'test_utils.dart';

void main() {
  group('macOS content validation', () {
    final String flutterBin = fileSystem.path.join(getFlutterRoot(), 'bin', 'flutter');

    setUpAll(() {
      processManager.runSync(<String>[flutterBin, 'config', '--enable-macos-desktop']);
    });

    for (final buildMode in <BuildMode>[BuildMode.debug, BuildMode.profile, BuildMode.release]) {
      test('verify ${buildMode.cliName} FlutterMacOS.xcframework artifact', () {
        final String flutterRoot = getFlutterRoot();

        final String artifactDir = FlutterDarwinPlatform.macos.artifactName(buildMode);
        final Directory xcframeworkArtifact = fileSystem.directory(
          fileSystem.path.join(
            flutterRoot,
            'bin',
            'cache',
            'artifacts',
            'engine',
            artifactDir,
            'FlutterMacOS.xcframework',
          ),
        );

        final Directory tempDir = createResolvedTempDirectorySync('macos_content_validation.');

        // Pre-cache macOS engine FlutterMacOS.xcframework artifacts.
        final ProcessResult result = processManager.runSync(<String>[
          flutterBin,
          ...getLocalEngineArguments(),
          'precache',
          '--macos',
        ], workingDirectory: tempDir.path);

        expect(result, const ProcessResultMatcher());
        expect(xcframeworkArtifact.existsSync(), isTrue);

        // Verify the Swift package checksum of the framework.zip was recorded.
        final File checksumFile = xcframeworkArtifact.parent.childFile(
          'framework.zip.checksum.json',
        );
        expect(checksumFile, exists);

        final Object? checksumJson = json.decode(checksumFile.readAsStringSync());
        if (checksumJson case {'url': final String url, 'checksum': final String checksum}) {
          expect(url, endsWith('/$artifactDir/${FlutterDarwinPlatform.macos.artifactZip}'));
          expect(checksum, isNotNull);
        } else {
          fail('${checksumFile.path} is missing "url" or "checksum" key: $checksumJson');
        }

        final Directory frameworkArtifact = fileSystem.directory(
          fileSystem.path.joinAll(<String>[
            xcframeworkArtifact.path,
            'macos-arm64_x86_64',
            'FlutterMacOS.framework',
          ]),
        );
        // Check read/write permissions are set correctly in the framework engine artifact.
        final String artifactStat = frameworkArtifact.statSync().mode.toRadixString(8);
        expect(artifactStat, '40755');

        // Verify Info.plist has correct engine version and build mode
        final File engineInfo = fileSystem.file(
          fileSystem.path.join(flutterRoot, 'bin', 'cache', 'engine_stamp.json'),
        );
        expect(engineInfo, exists);

        final String engineVersion;
        if (json.decode(engineInfo.readAsStringSync().trim()) as Map<String, Object?> case {
          'git_revision': final String parsedVersion,
        }) {
          engineVersion = parsedVersion;
        } else {
          fail('engine_stamp.json missing "git_revision" key');
        }

        final File infoPlist = fileSystem.file(
          fileSystem.path.joinAll(<String>[
            xcframeworkArtifact.path,
            'macos-arm64_x86_64',
            'FlutterMacOS.framework',
            'Versions',
            'A',
            'Resources',
            'Info.plist',
          ]),
        );
        expect(infoPlist, exists);

        final String infoPlistContents = infoPlist.readAsStringSync();
        expect(infoPlistContents, contains(engineVersion));
        expect(infoPlistContents, contains(buildMode.cliName));

        final Directory vmServiceFrameworkArtifact = fileSystem.directory(
          fileSystem.path.join(
            flutterRoot,
            'bin',
            'cache',
            'artifacts',
            'engine',
            artifactDir,
            'VMService.framework',
          ),
        );
        if (buildMode == .profile) {
          expect(vmServiceFrameworkArtifact, exists);
          expect(vmServiceFrameworkArtifact.statSync().mode.toRadixString(8), '40755');

          final File vmServiceInfoPlist = fileSystem.file(
            fileSystem.path.joinAll(<String>[
              vmServiceFrameworkArtifact.path,
              'Versions',
              'A',
              'Resources',
              'Info.plist',
            ]),
          );
          expect(vmServiceInfoPlist, exists);
          final String vmServiceInfoPlistContents = vmServiceInfoPlist.readAsStringSync();
          expect(vmServiceInfoPlistContents, contains(engineVersion));
          expect(vmServiceInfoPlistContents, contains(buildMode.cliName));

          final File vmServiceBinary = fileSystem.file(
            fileSystem.path.joinAll(<String>[
              vmServiceFrameworkArtifact.path,
              'Versions',
              'A',
              'VMService',
            ]),
          );
          _checkFatBinary(vmServiceBinary, buildMode.cliName, 'dynamically linked shared library');
        } else {
          expect(vmServiceFrameworkArtifact, isNot(exists));
        }

        if (buildMode == BuildMode.release) {
          final Directory dsymArtifact = fileSystem.directory(
            fileSystem.path.joinAll(<String>[
              xcframeworkArtifact.path,
              'macos-arm64_x86_64',
              'dSYMs',
              'FlutterMacOS.framework.dSYM',
            ]),
          );
          // Verify dSYM is present.
          expect(dsymArtifact.existsSync(), isTrue);

          // Check read/write permissions are set correctly in the framework engine artifact.
          final String artifactStat = dsymArtifact.statSync().mode.toRadixString(8);
          expect(artifactStat, '40755');
        }
      });
    }

    for (final buildMode in <String>['Debug', 'Profile', 'Release']) {
      final String buildModeLower = buildMode.toLowerCase();

      test('flutter build macos --$buildModeLower builds a valid app', () {
        final String workingDirectory = fileSystem.path.join(
          getFlutterRoot(),
          'dev',
          'integration_tests',
          'flutter_gallery',
        );

        processManager.runSync(<String>[
          flutterBin,
          ...getLocalEngineArguments(),
          'clean',
        ], workingDirectory: workingDirectory);

        final File podfile = fileSystem.file(
          fileSystem.path.join(workingDirectory, 'macos', 'Podfile'),
        );
        final File podfileLock = fileSystem.file(
          fileSystem.path.join(workingDirectory, 'macos', 'Podfile.lock'),
        );
        expect(podfile, exists);
        expect(podfileLock, exists);

        // Simulate a newer Podfile than Podfile.lock.
        podfile.setLastModifiedSync(DateTime.now());
        podfileLock.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 1)));
        expect(podfileLock.lastModifiedSync().isBefore(podfile.lastModifiedSync()), isTrue);

        final buildCommand = <String>[
          flutterBin,
          ...getLocalEngineArguments(),
          'build',
          'macos',
          '--$buildModeLower',
        ];
        final ProcessResult result = processManager.runSync(
          buildCommand,
          workingDirectory: workingDirectory,
        );

        printOnFailure('Output of flutter build macos:');
        printOnFailure(result.stdout.toString());
        printOnFailure(result.stderr.toString());
        expect(result.exitCode, 0);

        expect(result.stdout, contains('Running pod install'));
        expect(podfile.lastModifiedSync().isBefore(podfileLock.lastModifiedSync()), isTrue);

        final Directory buildPath = fileSystem.directory(
          fileSystem.path.join(workingDirectory, 'build', 'macos', 'Build', 'Products', buildMode),
        );

        final Directory outputApp = buildPath.childDirectory('Flutter Gallery.app');
        final Directory outputAppFramework = fileSystem.directory(
          fileSystem.path.join(outputApp.path, 'Contents', 'Frameworks', 'App.framework'),
        );

        final File frameworkDsymBinary = buildPath.childFile(
          'FlutterMacOS.framework.dSYM/Contents/Resources/DWARF/FlutterMacOS',
        );

        final File libBinary = outputAppFramework.childFile('App');
        final File libDsymBinary = buildPath.childFile(
          'App.framework.dSYM/Contents/Resources/DWARF/App',
        );

        _checkFatBinary(libBinary, buildModeLower, 'dynamically linked shared library');

        final List<String> libSymbols = AppleTestUtils.getExportedSymbols(libBinary.path);

        if (buildMode == 'Debug') {
          // Framework dSYM is not copied for debug builds.
          expect(frameworkDsymBinary.existsSync(), isFalse);

          // dSYM is not created for a debug build.
          expect(libDsymBinary.existsSync(), isFalse);
          expect(libSymbols, isEmpty);
        } else {
          if (buildMode == 'Release') {
            // Check framework dSYM file copied.
            _checkFatBinary(frameworkDsymBinary, buildModeLower, 'dSYM companion file');
          } else {
            // Framework dSYM is only copied for release builds.
            expect(frameworkDsymBinary.existsSync(), isFalse);
          }

          // Check extracted dSYM file.
          _checkFatBinary(libDsymBinary, buildModeLower, 'dSYM companion file');
          expect(libSymbols, equals(AppleTestUtils.requiredSymbols));
          final List<String> dSymSymbols = AppleTestUtils.getExportedSymbols(libDsymBinary.path);
          expect(dSymSymbols, containsAll(AppleTestUtils.requiredSymbols));
          // The actual number of symbols is going to vary but there should
          // be "many" in the dSYM. At the time of writing, it was 19195.
          expect(dSymSymbols.length, greaterThanOrEqualTo(15000));
        }

        expect(outputAppFramework.childLink('Resources'), exists);

        final File vmSnapshot = fileSystem.file(
          fileSystem.path.join(
            outputApp.path,
            'Contents',
            'Frameworks',
            'App.framework',
            'Resources',
            'flutter_assets',
            'vm_snapshot_data',
          ),
        );

        expect(vmSnapshot.existsSync(), buildMode == 'Debug');

        final File vmServiceSnapshot = fileSystem.file(
          fileSystem.path.join(
            outputApp.path,
            'Contents',
            'Frameworks',
            'App.framework',
            'Resources',
            'flutter_assets',
            'vmservice_snapshot.dill',
          ),
        );

        expect(vmServiceSnapshot.existsSync(), buildMode == 'Debug');

        final Directory outputFlutterFramework = fileSystem.directory(
          fileSystem.path.join(outputApp.path, 'Contents', 'Frameworks', 'FlutterMacOS.framework'),
        );

        // Check read/write permissions are being correctly set.
        final String outputFrameworkStat = outputFlutterFramework.statSync().mode.toRadixString(8);
        expect(outputFrameworkStat, '40755');

        // Check complicated macOS framework symlink structure.
        final Link current = outputFlutterFramework.childDirectory('Versions').childLink('Current');

        expect(current.targetSync(), 'A');

        expect(
          outputFlutterFramework.childLink('FlutterMacOS').targetSync(),
          fileSystem.path.join('Versions', 'Current', 'FlutterMacOS'),
        );

        expect(outputFlutterFramework.childLink('Resources'), exists);
        expect(
          outputFlutterFramework.childLink('Resources').targetSync(),
          fileSystem.path.join('Versions', 'Current', 'Resources'),
        );

        expect(outputFlutterFramework.childLink('Headers'), isNot(exists));
        expect(outputFlutterFramework.childDirectory('Headers'), isNot(exists));
        expect(outputFlutterFramework.childLink('Modules'), isNot(exists));
        expect(outputFlutterFramework.childDirectory('Modules'), isNot(exists));

        // PrivacyInfo.xcprivacy was first added to the top-level path, but
        // the correct location is Versions/A/Resources/PrivacyInfo.xcprivacy.
        // TODO(jmagman): Switch expectation to only check Resources/ once the new path rolls.
        // https://github.com/flutter/flutter/issues/157016#issuecomment-2420786225
        final File topLevelPrivacy = outputFlutterFramework.childFile('PrivacyInfo.xcprivacy');
        final File resourcesLevelPrivacy = fileSystem.file(
          fileSystem.path.join(outputFlutterFramework.path, 'Resources', 'PrivacyInfo.xcprivacy'),
        );

        expect(topLevelPrivacy.existsSync() || resourcesLevelPrivacy.existsSync(), isTrue);

        final Directory outputVmServiceFramework = fileSystem.directory(
          fileSystem.path.join(outputApp.path, 'Contents', 'Frameworks', 'VMService.framework'),
        );
        if (buildMode == 'Profile') {
          expect(outputVmServiceFramework, exists);
          expect(outputVmServiceFramework.statSync().mode.toRadixString(8), '40755');

          final Link vmServiceCurrent = outputVmServiceFramework
              .childDirectory('Versions')
              .childLink('Current');
          expect(vmServiceCurrent.targetSync(), 'A');
          expect(
            outputVmServiceFramework.childLink('VMService').targetSync(),
            fileSystem.path.join('Versions', 'Current', 'VMService'),
          );
          expect(outputVmServiceFramework.childLink('Resources'), exists);
          expect(
            outputVmServiceFramework.childLink('Resources').targetSync(),
            fileSystem.path.join('Versions', 'Current', 'Resources'),
          );
          expect(
            fileSystem.file(
              fileSystem.path.join(outputVmServiceFramework.path, 'Resources', 'Info.plist'),
            ),
            exists,
          );
          expect(outputVmServiceFramework.childLink('Headers'), isNot(exists));
          expect(outputVmServiceFramework.childDirectory('Headers'), isNot(exists));
          expect(outputVmServiceFramework.childLink('Modules'), isNot(exists));
          expect(outputVmServiceFramework.childDirectory('Modules'), isNot(exists));
          _checkFatBinary(
            outputVmServiceFramework.childFile('VMService'),
            buildModeLower,
            'dynamically linked shared library',
          );
        } else {
          expect(outputVmServiceFramework, isNot(exists));
        }

        // Build again without cleaning.
        final ProcessResult secondBuild = processManager.runSync(
          buildCommand,
          workingDirectory: workingDirectory,
        );

        printOnFailure('Output of second build:');
        printOnFailure(secondBuild.stdout.toString());
        printOnFailure(secondBuild.stderr.toString());
        expect(secondBuild.exitCode, 0);

        expect(secondBuild.stdout, isNot(contains('Running pod install')));

        processManager.runSync(<String>[
          flutterBin,
          ...getLocalEngineArguments(),
          'clean',
        ], workingDirectory: workingDirectory);
      });
    }
  }, skip: !platform.isMacOS); // [intended] macOS content validation only runs on macOS.
}

void _checkFatBinary(File file, String buildModeLower, String expectedType) {
  final archs = processManager.runSync(<String>['file', file.path]).stdout as String;

  final bool containsX64 = archs.contains('Mach-O 64-bit $expectedType x86_64');
  final bool containsArm = archs.contains('Mach-O 64-bit $expectedType arm64');
  if (buildModeLower == 'debug') {
    // Only build the architecture matching the machine running this test, not both.
    expect(containsX64 ^ containsArm, isTrue, reason: 'Unexpected architecture $archs');
  } else {
    expect(containsX64, isTrue, reason: 'Unexpected architecture $archs');
    expect(containsArm, isTrue, reason: 'Unexpected architecture $archs');
  }
}
