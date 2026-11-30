// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:test/test.dart';

void main() {
  group('BuildMode', () {
    test('fromCliName parses valid build modes and throws on invalid mode', () {
      expect(BuildMode.fromCliName('debug'), BuildMode.debug);
      expect(BuildMode.fromCliName('profile'), BuildMode.profile);
      expect(BuildMode.fromCliName('release'), BuildMode.release);
      expect(BuildMode.fromCliName('jit_release'), BuildMode.jitRelease);
      expect(() => BuildMode.fromCliName('invalid'), throwsArgumentError);
    });

    test('properties and formatting getters return expected values', () {
      expect(BuildMode.debug.isRelease, isFalse);
      expect(BuildMode.debug.isJit, isTrue);
      expect(BuildMode.debug.isPrecompiled, isFalse);
      expect(BuildMode.debug.cliName, 'debug');
      expect(BuildMode.debug.uppercaseName, 'Debug');
      expect(BuildMode.debug.friendlyName, 'debug');
      expect(BuildMode.debug.uppercaseFriendlyName, 'Debug');
      expect(BuildMode.debug.toString(), 'debug');

      expect(BuildMode.profile.isRelease, isFalse);
      expect(BuildMode.profile.isJit, isFalse);
      expect(BuildMode.profile.isPrecompiled, isTrue);
      expect(BuildMode.profile.cliName, 'profile');
      expect(BuildMode.profile.uppercaseName, 'Profile');

      expect(BuildMode.release.isRelease, isTrue);
      expect(BuildMode.release.isJit, isFalse);
      expect(BuildMode.release.isPrecompiled, isTrue);
      expect(BuildMode.release.cliName, 'release');
      expect(BuildMode.release.uppercaseName, 'Release');

      expect(BuildMode.jitRelease.isRelease, isTrue);
      expect(BuildMode.jitRelease.isJit, isTrue);
      expect(BuildMode.jitRelease.isPrecompiled, isFalse);
      expect(BuildMode.jitRelease.cliName, 'jit_release');
      expect(BuildMode.jitRelease.uppercaseName, 'Jit_release');
      expect(BuildMode.jitRelease.friendlyName, 'jit release');
      expect(BuildMode.jitRelease.uppercaseFriendlyName, 'Jit release');
      expect(BuildMode.jitRelease.toString(), 'jit_release');
    });
  });

  group('ExtensionSource', () {
    test('pattern, artifact, and hostArtifact serialize and deserialize', () {
      final patternSource = ExtensionSource.pattern('{PROJECT_DIR}/pubspec.yaml', optional: true);
      expect(ExtensionSource.fromJson(patternSource.toMap()), equals(patternSource));
      expect(patternSource.toString(), contains('{PROJECT_DIR}/pubspec.yaml'));

      const artifactSource = ExtensionSource.artifact(
        BuiltInArtifacts.genSnapshot,
        mode: .release,
        platform: 'linux-x64',
      );
      expect(ExtensionSource.fromJson(artifactSource.toMap()), equals(artifactSource));
      expect(artifactSource.toString(), contains('genSnapshot'));

      const hostArtifactSource = ExtensionSource.hostArtifact(BuiltInHostArtifacts.impellerc);
      expect(ExtensionSource.fromJson(hostArtifactSource.toMap()), equals(hostArtifactSource));
      expect(hostArtifactSource.toString(), contains('impellerc'));
    });

    test('ExtensionSource.pattern asserts when pattern does not start with valid directory placeholder', () {
      expect(() => ExtensionSource.pattern('relative/path.txt'), throwsA(isA<AssertionError>()));
      expect(
        () => ExtensionSource.pattern('{PROJECT_DIR}foo/bar.dart'),
        throwsA(isA<AssertionError>()),
      );
    });

    test('fromJson throws FormatException on invalid type or missing fields', () {
      expect(() => ExtensionSource.fromJson(const <String, Object?>{}), throwsFormatException);
      expect(
        () => ExtensionSource.fromJson(const <String, Object?>{'type': 'unknown'}),
        throwsFormatException,
      );
      expect(
        () => ExtensionSource.fromJson(const <String, Object?>{'type': 'pattern'}),
        throwsFormatException,
      );
      expect(
        () => ExtensionSource.fromJson(const <String, Object?>{'type': 'artifact'}),
        throwsFormatException,
      );
      expect(
        () => ExtensionSource.fromJson(const <String, Object?>{
          'type': 'artifact',
          'artifact': 'genSnapshot',
          'mode': 'invalid_mode',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionSource.fromJson(const <String, Object?>{'type': 'host_artifact'}),
        throwsFormatException,
      );
    });

    test(
      'ExtensionPatternSource.parse parses valid patterns and throws FormatException on invalid',
      () {
        expect(ExtensionPatternSource.parse('{PROJECT_DIR}'), '{PROJECT_DIR}');
        expect(
          ExtensionPatternSource.parse('{PROJECT_DIR}/lib/main.dart'),
          '{PROJECT_DIR}/lib/main.dart',
        );
        expect(
          () => ExtensionPatternSource.parse('{PROJECT_DIR}foo/bar.dart'),
          throwsFormatException,
        );
        expect(() => ExtensionPatternSource.parse('relative/path/to/file'), throwsFormatException);
      },
    );

    test('fromJson throws FormatException when pattern does not start with valid directory placeholder followed by slash', () {
      expect(
        () => ExtensionSource.fromJson(const <String, Object?>{
          'type': 'pattern',
          'value': 'relative/path/to/file',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionSource.fromJson(const <String, Object?>{
          'type': 'pattern',
          'value': '{PROJECT_DIR}foo/bar.dart',
        }),
        throwsFormatException,
      );
    });
  });

  group('ExtensionBuildTarget', () {
    test('serializes and deserializes correctly with all fields', () {
      final target = ExtensionBuildTarget(
        description: 'A custom Linux build target.',
        name: 'custom-linux-build',
        targetPlatform: 'linux-x64',
        artifacts: const <ExtensionArtifact>{
          BuiltInArtifacts.icuData,
          BuiltInArtifacts.genSnapshot,
        },
        hostArtifacts: const <ExtensionHostArtifact>{BuiltInHostArtifacts.impellerc},
        outputDir: '{OUTPUT_DIR}/linux',
        pluginPlatformKey: 'linux',
      );

      final Map<String, Object?> map = target.toMap();
      expect(map[ExtensionBuildTarget.nameKey], 'custom-linux-build');
      expect(map[ExtensionBuildTarget.targetPlatformKey], 'linux-x64');
      expect(map[ExtensionBuildTarget.descriptionKey], 'A custom Linux build target.');
      expect(map[ExtensionBuildTarget.artifactsKey], equals(<String>['icuData', 'genSnapshot']));
      expect(map[ExtensionBuildTarget.hostArtifactsKey], equals(<String>['impellerc']));
      expect(map[ExtensionBuildTarget.outputDirKey], '{OUTPUT_DIR}/linux');
      expect(map[ExtensionBuildTarget.pluginPlatformKeyKey], 'linux');

      final parsed = ExtensionBuildTarget.fromJson(map);
      expect(parsed, equals(target));
      expect(parsed.hashCode, equals(target.hashCode));
      expect(parsed.toString(), contains('custom-linux-build'));
      expect(parsed.toString(), contains('outputDir: {OUTPUT_DIR}/linux'));
      expect(parsed.toString(), contains('pluginPlatformKey: linux'));
    });

    test('deserializes with defaults when optional fields are missing', () {
      final parsed = ExtensionBuildTarget.fromJson(const <String, Object?>{
        'description': 'A custom Linux build target.',
        'name': 'custom-linux-build',
        'outputDir': '{OUTPUT_DIR}/linux',
        'targetPlatform': 'linux-x64',
      });
      expect(parsed.name, 'custom-linux-build');
      expect(parsed.targetPlatform, 'linux-x64');
      expect(parsed.description, 'A custom Linux build target.');
      expect(parsed.artifacts, isEmpty);
      expect(parsed.hostArtifacts, isEmpty);
      expect(parsed.outputDir, '{OUTPUT_DIR}/linux');
      expect(parsed.pluginPlatformKey, isNull);
    });

    test('supports platform-agnostic target with null targetPlatform', () {
      final target = ExtensionBuildTarget(
        description: 'A platform-agnostic build target.',
        name: 'custom-agnostic-build',
        outputDir: '{OUTPUT_DIR}/agnostic',
      );
      expect(target.targetPlatform, isNull);

      final Map<String, Object?> map = target.toMap();
      expect(map.containsKey(ExtensionBuildTarget.targetPlatformKey), isFalse);

      final parsed = ExtensionBuildTarget.fromJson(map);
      expect(parsed, equals(target));
      expect(parsed.targetPlatform, isNull);
      expect(parsed.hashCode, equals(target.hashCode));
    });

    test('fromJson throws FormatException when targetPlatform is empty string', () {
      expect(
        () => ExtensionBuildTarget.fromJson(const <String, Object?>{
          'description': 'A custom build target.',
          'name': 'custom-build',
          'outputDir': '{OUTPUT_DIR}/custom',
          'targetPlatform': '',
        }),
        throwsFormatException,
      );
    });

    test('fromJson throws FormatException on missing required fields or malformed fields', () {
      final validRequired = <String, Object?>{
        'description': 'A custom Linux build target.',
        'name': 'custom-linux-build',
        'outputDir': '{OUTPUT_DIR}/linux',
        'targetPlatform': 'linux-x64',
      };
      expect(() => ExtensionBuildTarget.fromJson(const <String, Object?>{}), throwsFormatException);
      expect(
        () =>
            ExtensionBuildTarget.fromJson(<String, Object?>{...validRequired, 'description': null}),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{...validRequired, 'name': null}),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{
          ...validRequired,
          'targetPlatform': 123,
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{...validRequired, 'outputDir': null}),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{...validRequired, 'outputDir': 123}),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{
          ...validRequired,
          'artifacts': const <Object?>[123],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{
          ...validRequired,
          'artifacts': 'invalid',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{
          ...validRequired,
          'hostArtifacts': const <Object?>[123],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{
          ...validRequired,
          'hostArtifacts': 'invalid',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{
          ...validRequired,
          'pluginPlatformKey': 123,
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{
          ...validRequired,
          'pluginPlatformKey': 'invalid-hyphen-key',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{
          ...validRequired,
          'pluginPlatformKey': 'InvalidUpper',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{
          ...validRequired,
          'pluginPlatformKey': '',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget(
          description: 'desc',
          name: 'custom-target',
          outputDir: '{OUTPUT_DIR}/custom',
          targetPlatform: 'custom-arm64',
          pluginPlatformKey: 'invalid-hyphen-key',
        ),
        throwsA(isA<AssertionError>()),
      );
      expect(ExtensionBuildTarget.isValidPluginPlatformKey('custom_os_2'), isTrue);
      expect(ExtensionBuildTarget.isValidPluginPlatformKey('custom-os'), isFalse);
    });

    test('fromJson throws FormatException when fields have invalid types', () {
      expect(
        () => ExtensionBuildTarget.fromJson(const <String, Object?>{
          ExtensionBuildTarget.nameKey: 123,
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(const <String, Object?>{
          ExtensionBuildTarget.descriptionKey: false,
        }),
        throwsFormatException,
      );
    });

    test('listFromJson handles valid and invalid lists', () {
      final validJson = <String, Object?>{
        'name': 'custom-linux-build',
        'outputDir': '{OUTPUT_DIR}/linux',
        'targetPlatform': 'linux-x64',
        'description': 'A custom Linux build target.',
      };

      final List<ExtensionBuildTarget> targets = ExtensionBuildTarget.listFromJson(<Object?>[
        validJson,
      ]);
      expect(targets, hasLength(1));
      expect(targets.first.name, 'custom-linux-build');
      expect(targets.first.outputDir, '{OUTPUT_DIR}/linux');
      expect(targets.first.targetPlatform, 'linux-x64');
      expect(targets.first.description, 'A custom Linux build target.');

      expect(ExtensionBuildTarget.listFromJson(null), isEmpty);
      expect(ExtensionBuildTarget.listFromJson('invalid'), isEmpty);
    });

    test('isValidName validates target names', () {
      expect(ExtensionBuildTarget.isValidName('linux'), isTrue);
      expect(ExtensionBuildTarget.isValidName('custom-apk'), isTrue);
      expect(ExtensionBuildTarget.isValidName('target_name-123'), isTrue);
      expect(ExtensionBuildTarget.isValidName(''), isFalse);
      expect(ExtensionBuildTarget.isValidName('123target'), isFalse);
      expect(ExtensionBuildTarget.isValidName('target name'), isFalse);
      expect(ExtensionBuildTarget.isValidName('Target'), isFalse);
      expect(ExtensionBuildTarget.isValidName('-target'), isFalse);
      expect(ExtensionBuildTarget.isValidName('_target'), isFalse);
    });

    test('constructor asserts on invalid name', () {
      expect(
        () => ExtensionBuildTarget(
          description: 'A test target',
          name: 'Invalid-Name',
          outputDir: '{OUTPUT_DIR}',
          targetPlatform: 'linux-x64',
        ),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionBuildTarget(
          description: 'A test target',
          name: '',
          outputDir: '{OUTPUT_DIR}',
          targetPlatform: 'linux-x64',
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('fromJson throws FormatException on invalid target name', () {
      final validJson = <String, Object?>{
        'name': 'custom-linux-build',
        'outputDir': '{OUTPUT_DIR}/linux',
        'targetPlatform': 'linux-x64',
        'description': 'A custom Linux build target.',
      };
      expect(
        () =>
            ExtensionBuildTarget.fromJson(<String, Object?>{...validJson, 'name': 'Invalid Name'}),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildTarget.fromJson(<String, Object?>{...validJson, 'name': ''}),
        throwsFormatException,
      );
    });

    test('equality and hashCode distinguish different targets and ignore artifact set order', () {
      final target1 = ExtensionBuildTarget(
        description: 'Target 1',
        name: 'target-1',
        outputDir: '{OUTPUT_DIR}/target-1',
        targetPlatform: 'linux-x64',
        artifacts: const <ExtensionArtifact>{
          BuiltInArtifacts.icuData,
          BuiltInArtifacts.genSnapshot,
        },
      );
      final target1Reordered = ExtensionBuildTarget(
        description: 'Target 1',
        name: 'target-1',
        outputDir: '{OUTPUT_DIR}/target-1',
        targetPlatform: 'linux-x64',
        artifacts: const <ExtensionArtifact>{
          BuiltInArtifacts.genSnapshot,
          BuiltInArtifacts.icuData,
        },
      );
      final target2 = ExtensionBuildTarget(
        description: 'Target 2',
        name: 'target-2',
        outputDir: '{OUTPUT_DIR}/target-2',
        targetPlatform: 'linux-x64',
      );

      expect(target1, equals(target1Reordered));
      expect(target1.hashCode, equals(target1Reordered.hashCode));
      expect(target1, isNot(equals(target2)));
      expect(target1.hashCode, isNot(equals(target2.hashCode)));
    });
  });

  group('ExtensionAssembleTarget', () {
    test('serializes and deserializes correctly with all fields', () {
      final target = ExtensionAssembleTarget(
        description: 'A custom Linux assemble target.',
        name: 'custom-linux-assemble-only-debug',
        targetPlatform: 'linux-x64',
        dependencies: const <String>[BuiltInTargets.copyAssets],
        depfiles: const <String>['custom_linux.d'],
        inputs: <ExtensionSource>[
          ExtensionSource.pattern('{PROJECT_DIR}/pubspec.yaml'),
          const ExtensionSource.artifact(BuiltInArtifacts.icuData),
        ],
        outputs: <ExtensionSource>[ExtensionSource.pattern('{OUTPUT_DIR}/bundle/*')],
      );

      final Map<String, Object?> map = target.toMap();
      expect(map[ExtensionAssembleTarget.nameKey], 'custom-linux-assemble-only-debug');
      expect(map[ExtensionAssembleTarget.targetPlatformKey], 'linux-x64');
      expect(map[ExtensionAssembleTarget.descriptionKey], 'A custom Linux assemble target.');
      expect(
        map[ExtensionAssembleTarget.dependenciesKey],
        equals(<String>[BuiltInTargets.copyAssets]),
      );
      expect(map[ExtensionAssembleTarget.depfilesKey], equals(<String>['custom_linux.d']));

      final parsed = ExtensionAssembleTarget.fromJson(map);
      expect(parsed, equals(target));
      expect(parsed.hashCode, equals(target.hashCode));
      expect(parsed.toString(), contains('custom-linux-assemble-only-debug'));
      expect(parsed.toString(), contains('depfiles: [custom_linux.d]'));
    });

    test('deserializes with defaults when optional fields are missing', () {
      final parsed = ExtensionAssembleTarget.fromJson(const <String, Object?>{
        'description': 'A custom Linux assemble target.',
        'name': 'custom-linux-assemble-only-debug',
        'targetPlatform': 'linux-x64',
      });
      expect(parsed.name, 'custom-linux-assemble-only-debug');
      expect(parsed.targetPlatform, 'linux-x64');
      expect(parsed.description, 'A custom Linux assemble target.');
      expect(parsed.dependencies, isEmpty);
      expect(parsed.depfiles, isEmpty);
      expect(parsed.inputs, isEmpty);
      expect(parsed.outputs, isEmpty);
      expect(parsed.toMap().containsKey(ExtensionAssembleTarget.depfilesKey), isFalse);
    });

    test('fromJson throws FormatException on missing required fields or malformed fields', () {
      final validRequired = <String, Object?>{
        'description': 'A custom Linux assemble target.',
        'name': 'custom-linux-assemble-only-debug',
        'targetPlatform': 'linux-x64',
      };
      expect(
        () => ExtensionAssembleTarget.fromJson(const <String, Object?>{}),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'description': null,
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{...validRequired, 'name': null}),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'targetPlatform': null,
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'dependencies': const <Object?>[123],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'dependencies': 'invalid',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'depfiles': const <Object?>[123],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'depfiles': 'invalid',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'depfiles': const <Object?>[''],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'depfiles': const <Object?>['../escape.d'],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'depfiles': const <Object?>['/abs/file.d'],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'depfiles': const <Object?>[r'sub\file.d'],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'inputs': const <Object?>['not-a-map'],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'inputs': 'invalid',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'outputs': const <Object?>['not-a-map'],
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionAssembleTarget.fromJson(<String, Object?>{
          ...validRequired,
          'outputs': 'invalid',
        }),
        throwsFormatException,
      );
    });

    test('listFromJson handles valid and invalid lists', () {
      final validJson = <String, Object?>{
        'name': 'custom-linux-assemble-only-debug',
        'targetPlatform': 'linux-x64',
        'description': 'A custom Linux assemble target.',
      };

      final List<ExtensionAssembleTarget> targets = ExtensionAssembleTarget.listFromJson(<Object?>[
        validJson,
      ]);
      expect(targets, hasLength(1));
      expect(targets.first.name, 'custom-linux-assemble-only-debug');
      expect(targets.first.targetPlatform, 'linux-x64');
      expect(targets.first.description, 'A custom Linux assemble target.');

      expect(ExtensionAssembleTarget.listFromJson(null), isEmpty);
      expect(ExtensionAssembleTarget.listFromJson('invalid'), isEmpty);
    });

    test('isValidDepfileName and constructor assert validate depfile names', () {
      expect(ExtensionAssembleTarget.isValidDepfileName('custom_linux.d'), isTrue);
      expect(ExtensionAssembleTarget.isValidDepfileName(''), isFalse);
      expect(ExtensionAssembleTarget.isValidDepfileName('.'), isFalse);
      expect(ExtensionAssembleTarget.isValidDepfileName('..'), isFalse);
      expect(ExtensionAssembleTarget.isValidDepfileName('sub/file.d'), isFalse);
      expect(ExtensionAssembleTarget.isValidDepfileName(r'sub\file.d'), isFalse);
      expect(
        () => ExtensionAssembleTarget(
          description: 'Target 1',
          name: 'target-1',
          targetPlatform: 'linux-x64',
          depfiles: const <String>['../escape.d'],
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('equality and hashCode distinguish different targets', () {
      final target1 = ExtensionAssembleTarget(
        description: 'Target 1',
        name: 'target-1',
        targetPlatform: 'linux-x64',
      );
      final target2 = ExtensionAssembleTarget(
        description: 'Target 2',
        name: 'target-2',
        targetPlatform: 'linux-x64',
      );

      expect(target1, isNot(equals(target2)));
      expect(target1.hashCode, isNot(equals(target2.hashCode)));
    });
  });

  group('ExtensionBuildResult', () {
    test('serializes and deserializes successful result without errorMessage', () {
      final result = ExtensionBuildResult(
        success: true,
        executableUri: Uri.file('/path/to/bundle/app'),
      );

      final Map<String, Object?> map = result.toMap();
      expect(map[ExtensionBuildResult.successKey], isTrue);
      expect(map.containsKey(ExtensionBuildResult.errorMessageKey), isFalse);
      expect(map[ExtensionBuildResult.executableUriKey], 'file:///path/to/bundle/app');

      final parsed = ExtensionBuildResult.fromJson(map);
      expect(parsed, equals(result));
      expect(parsed.hashCode, equals(result.hashCode));
      expect(parsed.toString(), contains('success: true'));
      expect(parsed.toString(), contains('file:///path/to/bundle/app'));
    });

    test('serializes and deserializes failed result with errorMessage', () {
      const result = ExtensionBuildResult(success: false, errorMessage: 'Compilation failed.');

      final Map<String, Object?> map = result.toMap();
      expect(map[ExtensionBuildResult.successKey], isFalse);
      expect(map[ExtensionBuildResult.errorMessageKey], 'Compilation failed.');
      expect(map.containsKey(ExtensionBuildResult.executableUriKey), isFalse);

      final parsed = ExtensionBuildResult.fromJson(map);
      expect(parsed, equals(result));
      expect(parsed.hashCode, equals(result.hashCode));
      expect(parsed.toString(), contains('Compilation failed.'));
    });

    test('fromJson validates executableUri is an absolute file URI', () {
      expect(
        () => ExtensionBuildResult.fromJson(const <String, Object?>{
          'success': true,
          'executableUri': 'relative/path/app',
        }),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => ExtensionBuildResult.fromJson(const <String, Object?>{
          'success': true,
          'executableUri': 'https://example.com/app',
        }),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => ExtensionBuildResult.fromJson(const <String, Object?>{
          'success': true,
          'executableUri': 123,
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('equality and hashCode distinguish different results', () {
      const result1 = ExtensionBuildResult(success: true);
      const result2 = ExtensionBuildResult(success: false, errorMessage: 'Failed');

      expect(result1, isNot(equals(result2)));
      expect(result1.hashCode, isNot(equals(result2.hashCode)));
    });

    test('fromJson throws FormatException when fields have invalid types', () {
      expect(
        () => ExtensionBuildResult.fromJson(const <String, Object?>{
          ExtensionBuildResult.successKey: 'yes',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionBuildResult.fromJson(const <String, Object?>{
          ExtensionBuildResult.errorMessageKey: 404,
        }),
        throwsFormatException,
      );
    });
  });

  group('ExtensionPlugin', () {
    test('serializes, deserializes, and compares nested configuration across JSON round-trip', () {
      final plugin = ExtensionPlugin(
        name: 'url_launcher_linux',
        path: Uri.parse('file:///pub-cache/url_launcher_linux/'),
        configuration: const <String, Object?>{
          'pluginClass': 'UrlLauncherPlugin',
          'ffiPlugin': false,
          'variants': <Object?>['gtk', 'wayland'],
          'nested': <String, Object?>{
            'flags': <Object?>['a', 'b'],
          },
        },
      );

      final Map<String, Object?> jsonMap = plugin.toMap();
      expect(jsonMap[ExtensionPlugin.nameKey], 'url_launcher_linux');
      expect(jsonMap[ExtensionPlugin.pathKey], 'file:///pub-cache/url_launcher_linux/');

      final roundTripped = jsonDecode(jsonEncode(jsonMap)) as Map<String, Object?>;
      final parsed = ExtensionPlugin.fromJson(roundTripped);
      expect(parsed, equals(plugin));
      expect(parsed.hashCode, equals(plugin.hashCode));
      expect(parsed.toString(), contains('url_launcher_linux'));

      final List<ExtensionPlugin> list = ExtensionPlugin.listFromJson(<Object?>[roundTripped]);
      expect(list, equals(<ExtensionPlugin>[plugin]));
      expect(() => ExtensionPlugin.listFromJson(null), throwsFormatException);
      expect(() => ExtensionPlugin.listFromJson('invalid'), throwsFormatException);
      expect(
        () => ExtensionPlugin.listFromJson(<Object?>['secret-payload']),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            allOf(contains('got String'), isNot(contains('secret-payload'))),
          ),
        ),
      );
    });

    test('fromJson and constructor validate required fields and directory URI', () {
      expect(() => ExtensionPlugin.fromJson(const <String, Object?>{}), throwsFormatException);
      expect(
        () => ExtensionPlugin.fromJson(const <String, Object?>{
          'name': '   ',
          'path': 'file:///pub-cache/my_plugin/',
          'configuration': <String, Object?>{},
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPlugin.fromJson(const <String, Object?>{
          'name': 'my_plugin',
          'path': 'file:///pub-cache/my_plugin',
          'configuration': <String, Object?>{},
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPlugin.fromJson(const <String, Object?>{
          'name': 'my_plugin',
          'path': 'file:///pub-cache/my_plugin/',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPlugin.fromJson(const <String, Object?>{
          'name': 'my_plugin',
          'path': 'relative/my_plugin/',
          'configuration': <String, Object?>{},
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPlugin.fromJson(const <String, Object?>{
          'name': 'my_plugin',
          'path': 'file:///pub-cache/my_plugin/',
          'configuration': 'not-a-map',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPlugin(name: ' ', path: Uri.parse('file:///pub-cache/my_plugin/')),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionPlugin(name: 'my_plugin', path: Uri.parse('file:///pub-cache/my_plugin')),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('ExtensionPluginPlatform', () {
    test('isValidRunnerDirectory validates project-relative runner paths', () {
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('tizen'), isTrue);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('elinux'), isTrue);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('platforms/elinux'), isTrue);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory(''), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('/elinux'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('elinux/'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('a//b'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('.'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('..'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('./elinux'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('../escape'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('a/../b'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory(r'a\b'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('C:elinux'), isFalse);
      expect(ExtensionPluginPlatform.isValidRunnerDirectory('C:/elinux'), isFalse);
    });

    test('serializes, deserializes, and compares with and without runnerDirectory', () {
      final withRunner = ExtensionPluginPlatform(key: 'linux', runnerDirectory: 'elinux');
      final Map<String, Object?> withRunnerMap = withRunner.toMap();
      expect(withRunnerMap[ExtensionPluginPlatform.keyKey], 'linux');
      expect(withRunnerMap[ExtensionPluginPlatform.runnerDirectoryKey], 'elinux');
      final parsedWithRunner = ExtensionPluginPlatform.fromJson(
        jsonDecode(jsonEncode(withRunnerMap)) as Map<String, Object?>,
      );
      expect(parsedWithRunner, equals(withRunner));
      expect(parsedWithRunner.hashCode, equals(withRunner.hashCode));
      expect(parsedWithRunner.toString(), contains('elinux'));

      final withoutRunner = ExtensionPluginPlatform(key: 'custom_os');
      final Map<String, Object?> withoutRunnerMap = withoutRunner.toMap();
      expect(withoutRunnerMap[ExtensionPluginPlatform.keyKey], 'custom_os');
      expect(withoutRunnerMap.containsKey(ExtensionPluginPlatform.runnerDirectoryKey), isFalse);
      final parsedWithoutRunner = ExtensionPluginPlatform.fromJson(withoutRunnerMap);
      expect(parsedWithoutRunner, equals(withoutRunner));
      expect(parsedWithoutRunner.hashCode, equals(withoutRunner.hashCode));
      expect(parsedWithoutRunner, isNot(equals(withRunner)));

      expect(
        ExtensionPluginPlatform.listFromJson(<Object?>[withRunnerMap, withoutRunnerMap]),
        equals(<ExtensionPluginPlatform>[withRunner, withoutRunner]),
      );
      expect(() => ExtensionPluginPlatform.listFromJson(null), throwsFormatException);
      expect(() => ExtensionPluginPlatform.listFromJson('invalid'), throwsFormatException);
      expect(
        () => ExtensionPluginPlatform.listFromJson(<Object?>['not-a-map']),
        throwsFormatException,
      );
    });

    test('constructor asserts and fromJson throws on invalid key or runnerDirectory', () {
      expect(
        () => ExtensionPluginPlatform(key: 'bad-key', runnerDirectory: 'elinux'),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionPluginPlatform(key: 'elinux', runnerDirectory: '../escape'),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionPluginPlatform.fromJson(const <String, Object?>{}),
        throwsFormatException,
      );
      expect(
        () => ExtensionPluginPlatform.fromJson(const <String, Object?>{'key': 'BadKey'}),
        throwsFormatException,
      );
      expect(
        () => ExtensionPluginPlatform.fromJson(const <String, Object?>{
          'key': 'elinux',
          'runnerDirectory': '../escape',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPluginPlatform.fromJson(const <String, Object?>{
          'key': 'elinux',
          'runnerDirectory': 123,
        }),
        throwsFormatException,
      );
    });
  });

  group('ExtensionPluginInjectionContext', () {
    ExtensionFlutterProject createProject() => ExtensionFlutterProject(
      appName: 'my_app',
      buildDirectory: Uri.parse('file:///workspace/my_app/build/'),
      directory: Uri.parse('file:///workspace/my_app/'),
      dependencies: const <String>{'my_plugin'},
    );

    test('serializes, deserializes, and compares across JSON round-trip', () {
      final context = ExtensionPluginInjectionContext(
        pluginPlatformKey: 'custom_os',
        plugins: <ExtensionPlugin>[
          ExtensionPlugin(
            name: 'my_plugin',
            path: Uri.parse('file:///workspace/my_plugin/'),
            configuration: const <String, Object?>{'pluginClass': 'MyPlugin'},
          ),
        ],
        project: createProject(),
        releaseMode: true,
        runnerDirectory: Uri.parse('file:///workspace/my_app/custom_os/'),
      );

      final Map<String, Object?> jsonMap = context.toMap();
      expect(jsonMap[ExtensionPluginInjectionContext.pluginPlatformKeyKey], 'custom_os');
      expect(jsonMap[ExtensionPluginInjectionContext.releaseModeKey], isTrue);
      expect(
        jsonMap[ExtensionPluginInjectionContext.runnerDirectoryKey],
        'file:///workspace/my_app/custom_os/',
      );

      final roundTripped = jsonDecode(jsonEncode(jsonMap)) as Map<String, Object?>;
      final parsed = ExtensionPluginInjectionContext.fromJson(roundTripped);
      expect(parsed, equals(context));
      expect(parsed.hashCode, equals(context.hashCode));
      expect(parsed.toString(), contains('custom_os'));

      final different = ExtensionPluginInjectionContext(
        pluginPlatformKey: 'custom_os',
        plugins: context.plugins,
        project: context.project,
        releaseMode: false,
        runnerDirectory: context.runnerDirectory,
      );
      expect(parsed, isNot(equals(different)));
    });

    test('constructor asserts and fromJson validates required fields', () {
      final ExtensionFlutterProject project = createProject();
      expect(
        () => ExtensionPluginInjectionContext(
          pluginPlatformKey: 'invalid-key',
          plugins: const <ExtensionPlugin>[],
          project: project,
          releaseMode: false,
          runnerDirectory: Uri.parse('file:///workspace/my_app/custom_os/'),
        ),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionPluginInjectionContext(
          pluginPlatformKey: 'custom_os',
          plugins: const <ExtensionPlugin>[],
          project: project,
          releaseMode: false,
          runnerDirectory: Uri.parse('file:///workspace/my_app/custom_os'),
        ),
        throwsA(isA<AssertionError>()),
      );

      final valid = <String, Object?>{
        'pluginPlatformKey': 'custom_os',
        'plugins': const <Object?>[],
        'project': project.toMap(),
        'releaseMode': false,
        'runnerDirectory': 'file:///workspace/my_app/custom_os/',
      };
      expect(
        () => ExtensionPluginInjectionContext.fromJson(const <String, Object?>{}),
        throwsFormatException,
      );
      expect(
        () => ExtensionPluginInjectionContext.fromJson(<String, Object?>{
          ...valid,
          'pluginPlatformKey': 'bad-key',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPluginInjectionContext.fromJson(<String, Object?>{
          ...valid,
          'plugins': 'not-a-list',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPluginInjectionContext.fromJson(<String, Object?>{
          ...valid,
          'project': 'not-a-map',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPluginInjectionContext.fromJson(<String, Object?>{
          ...valid,
          'releaseMode': 'yes',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionPluginInjectionContext.fromJson(<String, Object?>{
          ...valid,
          'runnerDirectory': 'relative/custom_os/',
        }),
        throwsFormatException,
      );
    });
  });
}
