// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert' as convert;

import 'package:engine_build_configs/src/build_config.dart';
import 'package:platform/platform.dart';
import 'package:test/test.dart';

import 'fixtures.dart' as fixtures;

int main() {
  test('BuildConfig parser works', () {
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(fixtures.buildConfigJson) as Map<String, Object?>,
    );
    expect(buildConfig.valid, isTrue);
    expect(buildConfig.errors, isNull);
    expect(buildConfig.builds.length, equals(1));

    final Build globalBuild = buildConfig.builds[0];
    expect(globalBuild.name, equals('build_name'));
    expect(globalBuild.description, equals('build_description'));
    expect(globalBuild.gn.length, equals(3));
    expect(globalBuild.gn[0], equals('--gn-arg'));
    expect(globalBuild.droneDimensions.length, equals(1));
    expect(globalBuild.droneDimensions[0], equals('os=Linux'));
    expect(globalBuild.canRunOn(FakePlatform(operatingSystem: Platform.linux)), isTrue);
    expect(globalBuild.canRunOn(FakePlatform(operatingSystem: Platform.macOS)), isFalse);

    final BuildNinja ninja = globalBuild.ninja;
    expect(ninja.config, equals('build_name'));
    expect(ninja.targets.length, equals(1));
    expect(ninja.targets[0], equals('ninja_target'));

    final PostsubmitOverrides postsubmit = globalBuild.postsubmitOverrides;
    expect(postsubmit.valid, isTrue);
    expect(postsubmit.gn, equals(<String>['--gn-arg', '--no-rbe']));
    expect(postsubmit.droneDimensions, equals(<String>['os=Linux', 'cpu=x86-64@60', 'cpu=x86']));

    expect(globalBuild.archives.length, equals(1));
    final BuildArchive buildArchive = globalBuild.archives[0];
    expect(buildArchive.name, equals('build_name'));
    expect(buildArchive.basePath, equals('base/path'));
    expect(buildArchive.type, equals('gcs'));
    expect(buildArchive.includePaths.length, equals(1));
    expect(buildArchive.includePaths[0], equals('include/path'));

    expect(globalBuild.tests.length, equals(1));
    final BuildTest tst = globalBuild.tests[0];
    expect(tst.name, equals('build_name tests'));
    expect(tst.language, equals('python3'));
    expect(tst.script, equals('test/script.py'));
    expect(tst.parameters.length, equals(1));
    expect(tst.parameters[0], equals('--test-params'));
    expect(tst.contexts.length, equals(1));
    expect(tst.contexts[0], equals('context'));

    expect(globalBuild.generators.length, equals(1));
    final BuildTask buildTask = globalBuild.generators[0];
    expect(buildTask.name, equals('generator_task'));
    expect(buildTask.scripts.length, equals(1));
    expect(buildTask.scripts[0], equals('gen/script.py'));
    expect(buildTask.parameters.length, equals(1));
    expect(buildTask.parameters[0], equals('--gen-param'));

    expect(buildConfig.generators.length, equals(1));
    final TestTask testTask = buildConfig.generators[0];
    expect(testTask.name, equals('global generator task'));
    expect(testTask.language, equals('dart'));
    expect(testTask.script, equals('global/gen_script.dart'));
    expect(testTask.parameters.length, equals(1));
    expect(testTask.parameters[0], equals('--global-gen-param'));

    expect(buildConfig.tests.length, equals(1));
    final GlobalTest globalTest = buildConfig.tests[0];
    expect(globalTest.name, equals('global test'));
    expect(globalTest.recipe, equals('engine_v2/tester_engine'));
    expect(globalTest.droneDimensions.length, equals(1));
    expect(globalTest.droneDimensions[0], equals('os=Linux'));
    expect(globalTest.canRunOn(FakePlatform(operatingSystem: Platform.linux)), isTrue);
    expect(globalTest.canRunOn(FakePlatform(operatingSystem: Platform.macOS)), isFalse);
    expect(globalTest.dependencies.length, equals(1));
    expect(globalTest.dependencies[0], equals('dependency'));

    expect(globalTest.tasks.length, equals(1));
    final TestTask globalTestTask = globalTest.tasks[0];
    expect(globalTestTask.name, equals('global test task'));
    expect(globalTestTask.script, equals('global/test/script.py'));
    expect(globalTestTask.language, equals('<undef>'));
  });

  test('BuildConfig flags invalid input', () {
    const invalidInput = '''
{
  "builds": 5,
  "generators": {},
  "tests": []
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidInput) as Map<String, Object?>,
    );
    expect(buildConfig.valid, isFalse);
    expect(
      buildConfig.errors![0],
      equals('For field "builds", expected type: list, actual type: int.'),
    );
  });

  test('GlobalBuild flags invalid input', () {
    const invalidInput = '''
{
  "builds": [
    {
      "name": 5
    }
  ],
  "generators": {},
  "tests": []
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidInput) as Map<String, Object?>,
    );
    expect(buildConfig.valid, isTrue);
    expect(buildConfig.builds.length, equals(1));
    expect(buildConfig.builds[0].valid, isFalse);
    expect(
      buildConfig.builds[0].errors![0],
      equals('For field "name", expected type: string, actual type: int.'),
    );
  });

  test('BuildNinja flags invalid input', () {
    const invalidInput = '''
{
  "builds": [
    {
      "ninja": {
        "config": 5
      }
    }
  ],
  "generators": {},
  "tests": []
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidInput) as Map<String, Object?>,
    );
    expect(buildConfig.valid, isTrue);
    expect(buildConfig.builds.length, equals(1));
    expect(buildConfig.builds[0].valid, isTrue);
    expect(buildConfig.builds[0].ninja.valid, isFalse);
    expect(
      buildConfig.builds[0].ninja.errors![0],
      equals('For field "config", expected type: string, actual type: int.'),
    );
  });

  test('BuildTest flags invalid input', () {
    const invalidInput = '''
{
  "builds": [
    {
      "tests": [
        {
          "language": 5
        }
      ]
    }
  ],
  "generators": {},
  "tests": []
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidInput) as Map<String, Object?>,
    );
    expect(buildConfig.valid, isTrue);
    expect(buildConfig.builds.length, equals(1));
    expect(buildConfig.builds[0].valid, isTrue);
    expect(buildConfig.builds[0].tests[0].valid, isFalse);
    expect(
      buildConfig.builds[0].tests[0].errors![0],
      equals('For field "language", expected type: string, actual type: int.'),
    );
  });

  test('BuildTask flags invalid input', () {
    const invalidInput = '''
{
  "builds": [
    {
      "generators": {
        "tasks": [
          {
            "name": 5
          }
        ]
      }
    }
  ],
  "generators": {},
  "tests": []
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidInput) as Map<String, Object?>,
    );
    expect(buildConfig.valid, isTrue);
    expect(buildConfig.builds.length, equals(1));
    expect(buildConfig.builds[0].valid, isTrue);
    expect(buildConfig.builds[0].generators[0].valid, isFalse);
    expect(
      buildConfig.builds[0].generators[0].errors![0],
      equals('For field "name", expected type: string, actual type: int.'),
    );
  });

  test('BuildArchive flags invalid input', () {
    const invalidInput = '''
{
  "builds": [
    {
      "archives": [
        {
          "name": 5
        }
      ]
    }
  ],
  "generators": {},
  "tests": []
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidInput) as Map<String, Object?>,
    );
    expect(buildConfig.valid, isTrue);
    expect(buildConfig.builds.length, equals(1));
    expect(buildConfig.builds[0].valid, isTrue);
    expect(buildConfig.builds[0].archives[0].valid, isFalse);
    expect(
      buildConfig.builds[0].archives[0].errors![0],
      equals('For field "name", expected type: string, actual type: int.'),
    );
  });

  test('GlobalTest flags invalid input', () {
    const invalidInput = '''
{
  "tests": [
    {
      "name": 5
    }
  ]
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidInput) as Map<String, Object?>,
    );
    expect(buildConfig.valid, isTrue);
    expect(buildConfig.tests.length, equals(1));
    expect(buildConfig.tests[0].valid, isFalse);
    expect(
      buildConfig.tests[0].errors![0],
      equals('For field "name", expected type: string, actual type: int.'),
    );
  });

  test('TestTask flags invalid input', () {
    const invalidInput = '''
{
  "tests": [
    {
      "tasks": [
        {
          "name": 5
        }
      ]
    }
  ]
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidInput) as Map<String, Object?>,
    );
    expect(buildConfig.valid, isTrue);
    expect(buildConfig.tests.length, equals(1));
    expect(buildConfig.tests[0].tasks[0].valid, isFalse);
    expect(
      buildConfig.tests[0].tasks[0].errors![0],
      contains('For field "name", expected type: string, actual type: int.'),
    );
  });

  test('PostsubmitOverrides flags invalid input types', () {
    const invalidMapInput = '''
{
  "builds": [
    {
      "postsubmit_overrides": 5
    }
  ],
  "generators": {},
  "tests": []
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidMapInput) as Map<String, Object?>,
    );
    expect(buildConfig.builds[0].valid, isFalse);
    expect(
      buildConfig.builds[0].errors![0],
      equals('For field "postsubmit_overrides", expected type: map, actual type: int.'),
    );

    const invalidFieldInput = '''
{
  "builds": [
    {
      "postsubmit_overrides": {
        "drone_dimensions": 5
      }
    }
  ],
  "generators": {},
  "tests": []
}
''';
    final fieldConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(invalidFieldInput) as Map<String, Object?>,
    );
    expect(fieldConfig.builds[0].valid, isTrue);
    expect(fieldConfig.builds[0].postsubmitOverrides.valid, isFalse);
    expect(
      fieldConfig.builds[0].postsubmitOverrides.errors![0],
      equals('For field "drone_dimensions", expected type: list, actual type: int.'),
    );
  });

  test('PostsubmitOverrides flags unsupported fields', () {
    const unsupportedFieldInput = '''
{
  "builds": [
    {
      "postsubmit_overrides": {
        "drone_dimension": ["cpu=arm64"]
      }
    }
  ],
  "generators": {},
  "tests": []
}
''';
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: convert.jsonDecode(unsupportedFieldInput) as Map<String, Object?>,
    );
    expect(buildConfig.builds[0].valid, isTrue);
    expect(buildConfig.builds[0].postsubmitOverrides.valid, isFalse);
    expect(
      buildConfig.builds[0].postsubmitOverrides.errors,
      contains('Unsupported field "drone_dimension" in postsubmit_overrides.'),
    );
    expect(buildConfig.check('linux_test_config'), isNotEmpty);
  });

  test('canRunOn strips expiration suffixes from os drone_dimensions', () {
    final buildConfig = BuilderConfig.fromJson(
      path: 'linux_test_config',
      map: <String, Object?>{
        'builds': <Object?>[
          <String, Object?>{
            'name': 'ci/linux_expiring',
            'drone_dimensions': <String>['os=Linux@60'],
          },
        ],
        'tests': <Object?>[
          <String, Object?>{
            'name': 'global linux expiring test',
            'drone_dimensions': <String>['os=Linux@60'],
          },
        ],
      },
    );
    expect(buildConfig.builds[0].valid, isTrue);
    expect(buildConfig.builds[0].canRunOn(FakePlatform(operatingSystem: Platform.linux)), isTrue);
    expect(buildConfig.builds[0].canRunOn(FakePlatform(operatingSystem: Platform.macOS)), isFalse);
    expect(buildConfig.tests[0].valid, isTrue);
    expect(buildConfig.tests[0].canRunOn(FakePlatform(operatingSystem: Platform.linux)), isTrue);
    expect(buildConfig.tests[0].canRunOn(FakePlatform(operatingSystem: Platform.macOS)), isFalse);
  });

  test('Malformed drone_dimensions are flagged in Build, PostsubmitOverrides, and GlobalTest', () {
    const malformedDimensions = <String>[
      'no_equals',
      '=empty_key',
      'cpu=',
      'cpu=@60',
      'cpu=arm64@abc',
      'cpu=arm64@0',
      'cpu=arm64@-60',
      'cpu=arm64@30',
      'os=Mac-15.7|',
      'os=|Mac-15.7',
      'os=Mac-15.7||Mac-26.6',
      'os==Mac-15.7',
      'cpu=arm64 ',
      ' cpu=arm64',
      'os=Mac\n',
      'os|cpu=Linux',
    ];
    const expectedMessage =
        'valid strings are key=value[@expiration_secs] '
        '(where expiration seconds is a positive multiple of 60).';

    for (final badDim in malformedDimensions) {
      final buildConfig = BuilderConfig.fromJson(
        path: 'test_config',
        map: <String, Object?>{
          'builds': <Object?>[
            <String, Object?>{
              'name': 'ci/test',
              'drone_dimensions': <String>[badDim],
            },
          ],
        },
      );
      expect(buildConfig.builds[0].valid, isFalse, reason: 'Build should reject $badDim');
      expect(buildConfig.builds[0].errors!.first, contains(expectedMessage));

      final overrideConfig = BuilderConfig.fromJson(
        path: 'test_config',
        map: <String, Object?>{
          'builds': <Object?>[
            <String, Object?>{
              'name': 'ci/test',
              'postsubmit_overrides': <String, Object?>{
                'drone_dimensions': <String>[badDim],
              },
            },
          ],
        },
      );
      expect(
        overrideConfig.builds[0].postsubmitOverrides.valid,
        isFalse,
        reason: 'PostsubmitOverrides should reject $badDim',
      );
      expect(overrideConfig.builds[0].postsubmitOverrides.errors!.first, contains(expectedMessage));
      expect(overrideConfig.check('test_config'), isNotEmpty);

      final globalTestConfig = BuilderConfig.fromJson(
        path: 'test_config',
        map: <String, Object?>{
          'tests': <Object?>[
            <String, Object?>{
              'name': 'global test',
              'drone_dimensions': <String>[badDim],
            },
          ],
        },
      );
      expect(globalTestConfig.tests[0].valid, isFalse, reason: 'GlobalTest should reject $badDim');
      expect(globalTestConfig.tests[0].errors!.first, contains(expectedMessage));
    }
  });

  test(
    'Swarming OR combinations > 8 are flagged in Build, PostsubmitOverrides, and GlobalTest',
    () {
      // 3 * 3 = 9 > Swarming MaxCombinatorialAlternatives (8).
      const tooManyCombinations = <String>[
        'device_os=iOS|ignore_phone|none',
        'os=Mac-15.7|Mac-26.6|Mac-26.7',
        'cpu=arm64-64-Apple_M4_Pro@60',
        'cpu=arm64',
      ];

      final buildConfig = BuilderConfig.fromJson(
        path: 'test_config',
        map: <String, Object?>{
          'builds': <Object?>[
            <String, Object?>{'name': 'ci/test', 'drone_dimensions': tooManyCombinations},
          ],
        },
      );
      expect(buildConfig.builds[0].valid, isFalse);
      expect(
        buildConfig.builds[0].errors,
        contains(contains('Too many Swarming dimension OR combinations (9, max is 8)')),
      );

      final overrideConfig = BuilderConfig.fromJson(
        path: 'test_config',
        map: <String, Object?>{
          'builds': <Object?>[
            <String, Object?>{
              'name': 'ci/test',
              'postsubmit_overrides': <String, Object?>{'drone_dimensions': tooManyCombinations},
            },
          ],
        },
      );
      expect(overrideConfig.builds[0].postsubmitOverrides.valid, isFalse);
      expect(
        overrideConfig.builds[0].postsubmitOverrides.errors,
        contains(contains('Too many Swarming dimension OR combinations (9, max is 8)')),
      );

      final globalTestConfig = BuilderConfig.fromJson(
        path: 'test_config',
        map: <String, Object?>{
          'tests': <Object?>[
            <String, Object?>{'name': 'global test', 'drone_dimensions': tooManyCombinations},
          ],
        },
      );
      expect(globalTestConfig.tests[0].valid, isFalse);
      expect(
        globalTestConfig.tests[0].errors,
        contains(contains('Too many Swarming dimension OR combinations (9, max is 8)')),
      );

      // Boundary check: 2 * 2 * 2 = 8 passes.
      final atLimitConfig = BuilderConfig.fromJson(
        path: 'test_config',
        map: <String, Object?>{
          'builds': <Object?>[
            <String, Object?>{
              'name': 'ci/test',
              'drone_dimensions': <String>[
                'os=Mac-26.6|Mac-26.7',
                'device_os=iOS|none',
                'cores=8|12',
              ],
            },
          ],
        },
      );
      expect(atLimitConfig.builds[0].valid, isTrue);
    },
  );

  test('Repeated OR values and duplicate constraints in drone_dimensions are flagged', () {
    final repeatedValueConfig = BuilderConfig.fromJson(
      path: 'test_config',
      map: <String, Object?>{
        'builds': <Object?>[
          <String, Object?>{
            'name': 'ci/test',
            'drone_dimensions': <String>['os=Mac-26.6|Mac-26.6'],
          },
        ],
      },
    );
    expect(repeatedValueConfig.builds[0].valid, isFalse);
    expect(
      repeatedValueConfig.builds[0].errors,
      contains(contains('key "os" has repeated values')),
    );

    final duplicateConstraintConfig = BuilderConfig.fromJson(
      path: 'test_config',
      map: <String, Object?>{
        'builds': <Object?>[
          <String, Object?>{
            'name': 'ci/test',
            'drone_dimensions': <String>['cpu=arm64@60', 'cpu=arm64'],
          },
        ],
      },
    );
    expect(duplicateConstraintConfig.builds[0].valid, isFalse);
    expect(
      duplicateConstraintConfig.builds[0].errors,
      contains(contains('Duplicate drone_dimension constraint')),
    );

    final reorderedDuplicateConfig = BuilderConfig.fromJson(
      path: 'test_config',
      map: <String, Object?>{
        'builds': <Object?>[
          <String, Object?>{
            'name': 'ci/test',
            'drone_dimensions': <String>['os=Mac-26.6|Mac-26.7', 'os=Mac-26.7|Mac-26.6'],
          },
        ],
      },
    );
    expect(reorderedDuplicateConfig.builds[0].valid, isFalse);
    expect(
      reorderedDuplicateConfig.builds[0].errors,
      contains(contains('Duplicate drone_dimension constraint')),
    );
  });
  return 0;
}
