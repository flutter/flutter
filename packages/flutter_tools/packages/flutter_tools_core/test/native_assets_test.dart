// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:test/test.dart';

void main() {
  test('BuiltInTargets.installCodeAssets matches install_code_assets', () {
    expect(BuiltInTargets.installCodeAssets, 'install_code_assets');
  });

  group('ExtensionLinkModePreference', () {
    test('wireName and fromWireName round-trip all values', () {
      const expectedWireNames = <ExtensionLinkModePreference, String>{
        ExtensionLinkModePreference.dynamic: 'dynamic',
        ExtensionLinkModePreference.static: 'static',
        ExtensionLinkModePreference.preferDynamic: 'prefer-dynamic',
        ExtensionLinkModePreference.preferStatic: 'prefer-static',
      };
      for (final MapEntry(:ExtensionLinkModePreference key, :String value)
          in expectedWireNames.entries) {
        expect(key.wireName, value);
        expect(ExtensionLinkModePreference.fromWireName(value), key);
      }
      expect(() => ExtensionLinkModePreference.fromWireName('prefer_dynamic'), throwsArgumentError);
      expect(() => ExtensionLinkModePreference.fromWireName('invalid'), throwsArgumentError);
    });
  });

  group('ExtensionDeveloperCommandPrompt', () {
    test('serializes, deserializes, and compares by value', () {
      final prompt = ExtensionDeveloperCommandPrompt(
        script: Uri.parse('file:///C:/VS/vcvarsall.bat'),
        arguments: const <String>['amd64'],
      );
      final Map<String, Object?> map = prompt.toMap();
      expect(map, <String, Object?>{
        ExtensionDeveloperCommandPrompt.scriptKey: 'file:///C:/VS/vcvarsall.bat',
        ExtensionDeveloperCommandPrompt.argumentsKey: <String>['amd64'],
      });
      final parsed = ExtensionDeveloperCommandPrompt.fromJson(map);
      expect(parsed, prompt);
      expect(parsed.hashCode, prompt.hashCode);
      expect(parsed.toString(), contains('vcvarsall.bat'));

      final minimal = ExtensionDeveloperCommandPrompt(
        script: Uri.parse('file:///C:/VS/vcvars64.bat'),
      );
      expect(minimal.toMap().containsKey(ExtensionDeveloperCommandPrompt.argumentsKey), isFalse);
      expect(ExtensionDeveloperCommandPrompt.fromJson(minimal.toMap()), minimal);
    });

    test('validates script URI on construction and fromJson', () {
      expect(
        () => ExtensionDeveloperCommandPrompt(script: Uri.parse('relative/vcvars.bat')),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionDeveloperCommandPrompt(script: Uri.parse('https://example.com/vcvars.bat')),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionDeveloperCommandPrompt(script: Uri.parse('file:///C:/VS/')),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionDeveloperCommandPrompt.fromJson(const <String, Object?>{}),
        throwsFormatException,
      );
      expect(
        () => ExtensionDeveloperCommandPrompt.fromJson(const <String, Object?>{
          ExtensionDeveloperCommandPrompt.scriptKey: 'relative/vcvars.bat',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionDeveloperCommandPrompt.fromJson(const <String, Object?>{
          ExtensionDeveloperCommandPrompt.scriptKey: 'file:///C:/VS/vcvars.bat',
          ExtensionDeveloperCommandPrompt.argumentsKey: <Object?>[123],
        }),
        throwsFormatException,
      );
    });
  });

  group('ExtensionWindowsCCompilerConfig', () {
    test('serializes, deserializes, and compares by value', () {
      const empty = ExtensionWindowsCCompilerConfig();
      expect(empty.toMap(), isEmpty);
      expect(ExtensionWindowsCCompilerConfig.fromJson(empty.toMap()), empty);
      expect(ExtensionWindowsCCompilerConfig.fromJson(empty.toMap()).hashCode, empty.hashCode);

      final withPrompt = ExtensionWindowsCCompilerConfig(
        developerCommandPrompt: ExtensionDeveloperCommandPrompt(
          script: Uri.parse('file:///C:/VS/vcvarsall.bat'),
          arguments: const <String>['arm64'],
        ),
      );
      final parsed = ExtensionWindowsCCompilerConfig.fromJson(withPrompt.toMap());
      expect(parsed, withPrompt);
      expect(parsed.hashCode, withPrompt.hashCode);
      expect(parsed.toString(), contains('vcvarsall.bat'));
      expect(parsed, isNot(empty));

      expect(
        () => ExtensionWindowsCCompilerConfig.fromJson(const <String, Object?>{
          ExtensionWindowsCCompilerConfig.developerCommandPromptKey: 'not-a-map',
        }),
        throwsFormatException,
      );
    });
  });

  group('ExtensionCCompilerConfig', () {
    test('serializes, deserializes, and compares by value', () {
      final config = ExtensionCCompilerConfig(
        ar: Uri.parse('file:///sdk/bin/llvm-ar'),
        cc: Uri.parse('file:///sdk/bin/clang'),
        ld: Uri.parse('file:///sdk/bin/ld.lld'),
        windows: ExtensionWindowsCCompilerConfig(
          developerCommandPrompt: ExtensionDeveloperCommandPrompt(
            script: Uri.parse('file:///C:/VS/vcvarsall.bat'),
            arguments: const <String>['x64'],
          ),
        ),
      );
      final Map<String, Object?> map = config.toMap();
      final parsed = ExtensionCCompilerConfig.fromJson(map);
      expect(parsed, config);
      expect(parsed.hashCode, config.hashCode);
      expect(parsed.toString(), contains('clang'));

      final linuxConfig = ExtensionCCompilerConfig(
        ar: Uri.parse('file:///usr/bin/ar'),
        cc: Uri.parse('file:///usr/bin/clang'),
        ld: Uri.parse('file:///usr/bin/ld'),
      );
      expect(linuxConfig.toMap().containsKey(ExtensionCCompilerConfig.windowsKey), isFalse);
      expect(ExtensionCCompilerConfig.fromJson(linuxConfig.toMap()), linuxConfig);
    });

    test('validates executable URIs on construction and fromJson', () {
      expect(
        () => ExtensionCCompilerConfig(
          ar: Uri.parse('relative/ar'),
          cc: Uri.parse('file:///usr/bin/clang'),
          ld: Uri.parse('file:///usr/bin/ld'),
        ),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionCCompilerConfig.fromJson(const <String, Object?>{
          ExtensionCCompilerConfig.arKey: 'file:///usr/bin/ar',
          ExtensionCCompilerConfig.ccKey: 'file:///usr/bin/clang',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionCCompilerConfig.fromJson(const <String, Object?>{
          ExtensionCCompilerConfig.arKey: 'file:///usr/bin/ar',
          ExtensionCCompilerConfig.ccKey: 'https://example.com/clang',
          ExtensionCCompilerConfig.ldKey: 'file:///usr/bin/ld',
        }),
        throwsFormatException,
      );
    });
  });

  group('ExtensionNativeAssetsConfig', () {
    test('serializes, deserializes, and validates OS, architecture, and linkModePreference', () {
      final config = ExtensionNativeAssetsConfig(
        targetArchitecture: 'arm64',
        targetOs: 'linux',
        cCompilerConfig: ExtensionCCompilerConfig(
          ar: Uri.parse('file:///sdk/bin/aarch64-ar'),
          cc: Uri.parse('file:///sdk/bin/aarch64-clang'),
          ld: Uri.parse('file:///sdk/bin/aarch64-ld'),
        ),
        linkModePreference: ExtensionLinkModePreference.preferStatic,
      );
      final parsed = ExtensionNativeAssetsConfig.fromJson(config.toMap());
      expect(parsed, config);
      expect(parsed.hashCode, config.hashCode);
      expect(parsed.toString(), contains('linux'));
      expect(parsed.toString(), contains('arm64'));

      final defaults = ExtensionNativeAssetsConfig.fromJson(const <String, Object?>{
        ExtensionNativeAssetsConfig.targetOsKey: 'fuchsia',
        ExtensionNativeAssetsConfig.targetArchitectureKey: 'x64',
      });
      expect(defaults.linkModePreference, ExtensionLinkModePreference.dynamic);
      expect(defaults.cCompilerConfig, isNull);
    });

    test('listFromJson parses multi-ABI lists and rejects malformed payloads', () {
      final configs = <ExtensionNativeAssetsConfig>[
        ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'linux'),
        ExtensionNativeAssetsConfig(
          targetArchitecture: 'x64',
          targetOs: 'linux',
          linkModePreference: ExtensionLinkModePreference.preferDynamic,
        ),
      ];
      final List<ExtensionNativeAssetsConfig> parsed = ExtensionNativeAssetsConfig.listFromJson(
        configs.map((ExtensionNativeAssetsConfig c) => c.toMap()).toList(),
      );
      expect(parsed, configs);
      expect(ExtensionNativeAssetsConfig.listFromJson(const <Object?>[]), isEmpty);

      expect(() => ExtensionNativeAssetsConfig.listFromJson('not-a-list'), throwsFormatException);
      expect(
        () => ExtensionNativeAssetsConfig.listFromJson(const <Object?>['not-a-map']),
        throwsFormatException,
      );
    });

    test('rejects invalid targetOs, targetArchitecture, and linkModePreference', () {
      expect(ExtensionNativeAssetsConfig.isValidTargetOs('linux'), isTrue);
      expect(ExtensionNativeAssetsConfig.isValidTargetOs('unknown'), isFalse);
      expect(ExtensionNativeAssetsConfig.isValidTargetArchitecture('riscv64'), isTrue);
      expect(ExtensionNativeAssetsConfig.isValidTargetArchitecture('mips'), isFalse);

      expect(
        () => ExtensionNativeAssetsConfig(targetArchitecture: 'arm64', targetOs: 'invalid'),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionNativeAssetsConfig(targetArchitecture: 'mips', targetOs: 'linux'),
        throwsA(isA<AssertionError>()),
      );
      expect(
        () => ExtensionNativeAssetsConfig.fromJson(const <String, Object?>{
          ExtensionNativeAssetsConfig.targetOsKey: 'invalid',
          ExtensionNativeAssetsConfig.targetArchitectureKey: 'arm64',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionNativeAssetsConfig.fromJson(const <String, Object?>{
          ExtensionNativeAssetsConfig.targetOsKey: 'linux',
          ExtensionNativeAssetsConfig.targetArchitectureKey: 'mips',
        }),
        throwsFormatException,
      );
      expect(
        () => ExtensionNativeAssetsConfig.fromJson(const <String, Object?>{
          ExtensionNativeAssetsConfig.targetOsKey: 'linux',
          ExtensionNativeAssetsConfig.targetArchitectureKey: 'arm64',
          ExtensionNativeAssetsConfig.linkModePreferenceKey: 'bogus',
        }),
        throwsFormatException,
      );
    });
  });
}
