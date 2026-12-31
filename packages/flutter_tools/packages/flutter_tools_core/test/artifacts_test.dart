// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:test/test.dart';

void main() {
  const validSha256 = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

  group('CpuArch', () {
    test('round-trips canonical built-in architectures', () {
      for (final CpuArch arch in CpuArch.values) {
        expect(CpuArch.fromName(arch.name), same(arch));
        expect(CpuArch.tryFromName(arch.name), same(arch));
      }
      expect(CpuArch.fromName('x86_64'), same(CpuArch.x64));
      expect(CpuArch.tryFromName('x86_64'), same(CpuArch.x64));
      expect(CpuArch.x64.toString(), 'CpuArch.x64');
    });

    test('parses and compares custom architectures', () {
      final customArch = CpuArch('ppc64le');
      expect(customArch.name, 'ppc64le');
      expect(CpuArch.fromName('ppc64le'), equals(customArch));
      expect(CpuArch.fromName('ppc64le').hashCode, equals(customArch.hashCode));
    });

    test('rejects malformed CPU architecture strings', () {
      for (final invalid in <String>['', '   ', 'invalid-arch', 'UpperCase', 'arch_1']) {
        expect(CpuArch.tryFromName(invalid), isNull, reason: 'Expected "$invalid" to be null');
        expect(() => CpuArch.fromName(invalid), throwsFormatException);
        expect(() => CpuArch(invalid), throwsA(isA<AssertionError>()));
      }
    });
  });

  group('HostPlatform', () {
    test('round-trips canonical built-in platforms and normalizes macos alias to darwin', () {
      for (final HostPlatform platform in HostPlatform.values) {
        expect(HostPlatform.fromName(platform.cliName), same(platform));
        expect(HostPlatform.fromName(platform.name), same(platform));
        expect(HostPlatform.tryFromName(platform.cliName), same(platform));
        expect(HostPlatform(platform.osName, platform.cpuArch), same(platform));
      }
      expect(HostPlatform.linux_x64.osName, 'linux');
      expect(HostPlatform.linux_x64.cpuArch, CpuArch.x64);
      expect(HostPlatform.linux_x64.cpuArchName, 'x64');
      expect(HostPlatform.linux_x64.cliName, 'linux-x64');
      expect(HostPlatform.linux_x64.name, 'linux_x64');
      expect(HostPlatform.darwin_arm64.cpuArchName, 'arm64');
      expect(HostPlatform.linux_riscv64.cpuArchName, 'riscv64');
      expect(HostPlatform.linux_x64.toString(), 'HostPlatform.linux_x64');
      expect(HostPlatform('macos', .arm64), same(HostPlatform.darwin_arm64));
      expect(HostPlatform('macos', .x64), same(HostPlatform.darwin_x64));
      expect(HostPlatform.fromName('macos-arm64'), same(HostPlatform.darwin_arm64));
      expect(HostPlatform.fromName('macos_x64'), same(HostPlatform.darwin_x64));
      expect(HostPlatform('macos', .riscv64), equals(HostPlatform('darwin', .riscv64)));
      expect(HostPlatform.fromOsAndArch('macos', 'arm64'), same(HostPlatform.darwin_arm64));
      expect(HostPlatform.fromOsAndArch('darwin', 'arm64'), same(HostPlatform.darwin_arm64));
      expect(HostPlatform.fromOsAndArch('linux', 'riscv64'), same(HostPlatform.linux_riscv64));
      expect(HostPlatform.fromOsAndArch('freebsd', 'x64'), isNull);
    });

    test('parses and compares custom <os>-<arch> platforms', () {
      final customHost = HostPlatform('freebsd', .x64);
      expect(customHost.osName, 'freebsd');
      expect(customHost.cpuArch, same(CpuArch.x64));
      expect(customHost.cpuArchName, 'x64');
      expect(customHost.cliName, 'freebsd-x64');
      expect(customHost.name, 'freebsd_x64');
      expect(HostPlatform.fromName('freebsd-x64'), equals(customHost));
      expect(HostPlatform.fromName('freebsd_x64'), equals(customHost));
      expect(HostPlatform.fromName('freebsd-x64').hashCode, equals(customHost.hashCode));

      final customArchHost = HostPlatform('freebsd', CpuArch('ppc64le'));
      expect(HostPlatform.fromName('freebsd-ppc64le'), equals(customArchHost));
    });

    test('rejects malformed host platform strings', () {
      for (final invalid in <String>[
        '',
        '   ',
        'invalid',
        'linux-x86_64',
        'FreeBSD-x64',
        ' linux-x64 ',
        'invalid/platform',
        'invalid platform',
      ]) {
        expect(HostPlatform.tryFromName(invalid), isNull, reason: 'Expected "$invalid" to be null');
        expect(() => HostPlatform.fromName(invalid), throwsFormatException);
      }
      for (final invalidOs in <String>['', 'free-bsd', 'free_bsd', 'FreeBSD']) {
        expect(() => HostPlatform(invalidOs, .x64), throwsA(isA<AssertionError>()));
      }
    });
  });

  group('ArtifactDependency', () {
    test('serializes and deserializes remote artifact with all fields', () {
      final dep = ArtifactDependency.remote(
        name: 'custom-engine-bin',
        sha256: validSha256,
        url: Uri.parse('https://example.com/artifacts/engine.zip'),
        buildMode: BuildMode.release,
        executables: const <String>{'gen_snapshot', 'bin/ld.lld'},
        hostPlatform: HostPlatform.linux_x64,
        targetPlatform: 'linux-x64',
      );
      expect(dep, isA<RemoteArtifactDependency>());
      final remoteDep = dep as RemoteArtifactDependency;
      expect(remoteDep.archiveFormat, ArchiveFormat.zip);
      expect(remoteDep.isZipArchive, isTrue);
      expect(remoteDep.buildMode, BuildMode.release);
      expect(remoteDep.executables, equals(const <String>{'gen_snapshot', 'bin/ld.lld'}));
      expect(() => remoteDep.executables.add('extra'), throwsUnsupportedError);
      expect(remoteDep.isExecutable, isFalse);

      final Map<String, Object?> json = dep.toMap();
      expect(json, <String, Object?>{
        'type': 'remote',
        'name': 'custom-engine-bin',
        'url': 'https://example.com/artifacts/engine.zip',
        'sha256': validSha256,
        'archiveFormat': 'zip',
        'executables': <String>['gen_snapshot', 'bin/ld.lld'],
        'buildMode': 'release',
        'hostPlatform': 'linux-x64',
        'targetPlatform': 'linux-x64',
      });

      final deserialized = ArtifactDependency.fromJson(json);
      expect(deserialized, equals(dep));
      expect(deserialized.hashCode, equals(dep.hashCode));
      expect(
        deserialized.toString(),
        'RemoteArtifactDependency(name: custom-engine-bin, '
        'url: https://example.com/artifacts/engine.zip, '
        'sha256: $validSha256, '
        'archiveFormat: zip, '
        'executables: {gen_snapshot, bin/ld.lld}, '
        'isExecutable: false, '
        'buildMode: release, '
        'hostPlatform: HostPlatform.linux_x64, targetPlatform: linux-x64)',
      );

      final singleBinaryDep = ArtifactDependency.remote(
        name: 'gen_snapshot_bin',
        sha256: validSha256,
        url: Uri.parse('https://example.com/artifacts/gen_snapshot'),
        isExecutable: true,
      );
      expect(singleBinaryDep.toMap(), <String, Object?>{
        'type': 'remote',
        'name': 'gen_snapshot_bin',
        'url': 'https://example.com/artifacts/gen_snapshot',
        'sha256': validSha256,
        'archiveFormat': 'none',
        'isExecutable': true,
      });
      expect(ArtifactDependency.fromJson(singleBinaryDep.toMap()), equals(singleBinaryDep));
      expect(
        ArtifactDependency.fromJson(singleBinaryDep.toMap()).hashCode,
        equals(singleBinaryDep.hashCode),
      );

      final customHostDep = ArtifactDependency.remote(
        name: 'custom-bsd-bin',
        sha256: validSha256,
        url: Uri.parse('https://example.com/artifacts/bsd.zip'),
        hostPlatform: HostPlatform('freebsd', .x64),
        targetPlatform: 'freebsd-x64',
      );
      expect(ArtifactDependency.fromJson(customHostDep.toMap()), equals(customHostDep));
    });

    test('serializes and deserializes local artifact with optional stampUri and UNC paths', () {
      final localDirDep = ArtifactDependency.local(
        localUri: Uri.directory('/path/to/local/engine', windows: false),
        name: 'local-engine-dir',
        buildMode: BuildMode.debug,
        stampUri: Uri.file('/path/to/local/engine/.stamp', windows: false),
        hostPlatform: HostPlatform.linux_x64,
        targetPlatform: 'custom-embedder-arm64',
      );
      expect(localDirDep, isA<LocalArtifactDependency>());

      final Map<String, Object?> json = localDirDep.toMap();
      expect(json, <String, Object?>{
        'type': 'local',
        'name': 'local-engine-dir',
        'localUri': 'file:///path/to/local/engine/',
        'stampUri': 'file:///path/to/local/engine/.stamp',
        'buildMode': 'debug',
        'hostPlatform': 'linux-x64',
        'targetPlatform': 'custom-embedder-arm64',
      });

      final deserialized = ArtifactDependency.fromJson(json);
      expect(deserialized, equals(localDirDep));
      expect(deserialized.hashCode, equals(localDirDep.hashCode));
      expect(
        deserialized.toString(),
        'LocalArtifactDependency(name: local-engine-dir, '
        'localUri: file:///path/to/local/engine/, '
        'archiveFormat: none, executables: {}, isExecutable: false, '
        'stampUri: file:///path/to/local/engine/.stamp, '
        'buildMode: debug, '
        'hostPlatform: HostPlatform.linux_x64, targetPlatform: custom-embedder-arm64)',
      );

      final localFileDep = ArtifactDependency.local(
        localUri: Uri.file('/path/to/local/gen_snapshot', windows: false),
        name: 'local-engine-bin',
      );
      expect(localFileDep.toMap(), <String, Object?>{
        'type': 'local',
        'name': 'local-engine-bin',
        'localUri': 'file:///path/to/local/gen_snapshot',
      });
      expect(ArtifactDependency.fromJson(localFileDep.toMap()), equals(localFileDep));

      final localZipDep = ArtifactDependency.local(
        localUri: Uri.file('/path/to/local/engine.zip', windows: false),
        name: 'local-engine-zip',
        archiveFormat: ArchiveFormat.zip,
        executables: const <String>{'gen_snapshot', 'bin/ld.lld'},
        buildMode: BuildMode.release,
        hostPlatform: HostPlatform.linux_x64,
        targetPlatform: 'custom-embedder-arm64',
      );
      expect((localZipDep as LocalArtifactDependency).isZipArchive, isTrue);
      expect(localZipDep.toMap(), <String, Object?>{
        'type': 'local',
        'name': 'local-engine-zip',
        'localUri': 'file:///path/to/local/engine.zip',
        'archiveFormat': 'zip',
        'executables': <String>['gen_snapshot', 'bin/ld.lld'],
        'buildMode': 'release',
        'hostPlatform': 'linux-x64',
        'targetPlatform': 'custom-embedder-arm64',
      });
      expect(ArtifactDependency.fromJson(localZipDep.toMap()), equals(localZipDep));
      expect(
        ArtifactDependency.fromJson(localZipDep.toMap()).hashCode,
        equals(localZipDep.hashCode),
      );

      final localExecFileDep = ArtifactDependency.local(
        localUri: Uri.file('/path/to/local/tool', windows: false),
        name: 'local-tool',
        isExecutable: true,
      );
      expect(localExecFileDep.toMap(), <String, Object?>{
        'type': 'local',
        'name': 'local-tool',
        'localUri': 'file:///path/to/local/tool',
        'isExecutable': true,
      });
      expect(ArtifactDependency.fromJson(localExecFileDep.toMap()), equals(localExecFileDep));

      final uncDep = ArtifactDependency.local(
        localUri: Uri.directory(r'\\server\share\out\host_debug_unopt', windows: true),
        name: 'unc-engine-dir',
        stampUri: Uri.file(r'\\server\share\out\host_debug_unopt\.stamp', windows: true),
      );
      expect(ArtifactDependency.fromJson(uncDep.toMap()), equals(uncDep));
    });

    test('validates name, url/localUri/stampUri scheme, sha256, and executable constraints in constructor', () {
      expect(
        () => ArtifactDependency.remote(
          name: 'custom_engine-1.0.bin',
          sha256: validSha256.toUpperCase(),
          url: Uri.parse('https://example.com/artifacts/engine.zip'),
          executables: const <String>{'gen_snapshot', 'toolchains/llvm/bin/clang++'},
        ),
        returnsNormally,
      );
      for (final invalidName in <String>[
        '../evil',
        'foo.',
        '.foo',
        '.foo.sha256',
        '.tmp_foo_abc',
        'foo ',
        '.',
        '..',
      ]) {
        expect(
          () => ArtifactDependency.remote(
            name: invalidName,
            sha256: validSha256,
            url: Uri.parse('https://example.com/artifacts/engine.zip'),
          ),
          throwsFormatException,
          reason: 'Expected "$invalidName" to fail remote validation',
        );
        expect(
          () => ArtifactDependency.local(
            localUri: Uri.file('/path/to/local/file', windows: false),
            name: invalidName,
          ),
          throwsFormatException,
          reason: 'Expected "$invalidName" to fail local validation',
        );
      }
      for (final invalidExec in <String>[
        '',
        '.',
        '..',
        './gen_snapshot',
        'bin/../gen_snapshot',
        '../gen_snapshot',
        '/usr/bin/gen_snapshot',
        'bin/',
        'bin//gen_snapshot',
        r'bin\gen_snapshot',
        'C:/bin/gen_snapshot',
      ]) {
        expect(
          () => ArtifactDependency.remote(
            name: 'engine-bundle',
            sha256: validSha256,
            url: Uri.parse('https://example.com/artifacts/engine.zip'),
            executables: <String>{invalidExec},
          ),
          throwsFormatException,
          reason: 'Expected "$invalidExec" to fail executables validation',
        );
      }
      expect(
        () => ArtifactDependency.remote(
          name: 'single-file',
          sha256: validSha256,
          url: Uri.parse('https://example.com/artifacts/gen_snapshot'),
          executables: const <String>{'gen_snapshot'},
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.remote(
          name: 'zip-archive',
          sha256: validSha256,
          url: Uri.parse('https://example.com/artifacts/engine.zip'),
          isExecutable: true,
        ),
        throwsFormatException,
      );
      for (final invalidUrl in <String>[
        'file:///etc/passwd',
        'https://',
        'https:///a.zip',
        'http:foo.zip',
      ]) {
        expect(
          () => ArtifactDependency.remote(
            name: 'custom-engine-bin',
            sha256: validSha256,
            url: Uri.parse(invalidUrl),
          ),
          throwsFormatException,
          reason: 'Expected "$invalidUrl" to fail remote URL validation',
        );
      }
      expect(
        () => ArtifactDependency.remote(
          name: 'custom-engine-bin',
          sha256: 'deadbeef',
          url: Uri.parse('https://example.com/artifacts/engine.zip'),
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.remote(
          name: 'custom-engine-bin',
          sha256: 'zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz',
          url: Uri.parse('https://example.com/artifacts/engine.zip'),
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.local(
          localUri: Uri.parse('https://example.com/file'),
          name: 'local-bin',
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.local(
          localUri: Uri.file('/path/to/local/file', windows: false),
          name: 'local-bin',
          stampUri: Uri.parse('https://example.com/stamp'),
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.local(
          localUri: Uri.directory('/path/to/local/dir', windows: false),
          name: 'local-bin',
          stampUri: Uri.directory('/path/to/local/stamp_dir', windows: false),
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.local(
          localUri: Uri.directory('/path/to/local/dir', windows: false),
          name: 'local-zip-dir',
          archiveFormat: ArchiveFormat.zip,
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.local(
          localUri: Uri.file('/path/to/local/engine.zip', windows: false),
          name: 'local-zip-with-stamp',
          archiveFormat: ArchiveFormat.zip,
          stampUri: Uri.file('/path/to/local/.stamp', windows: false),
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.local(
          localUri: Uri.file('/path/to/local/engine.zip', windows: false),
          name: 'local-zip-is-exec',
          archiveFormat: ArchiveFormat.zip,
          isExecutable: true,
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.local(
          localUri: Uri.file('/path/to/local/gen_snapshot', windows: false),
          name: 'local-none-execs',
          executables: const <String>{'gen_snapshot'},
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.local(
          localUri: Uri.directory('/path/to/local/dir', windows: false),
          name: 'local-exec-dir',
          isExecutable: true,
        ),
        throwsFormatException,
      );
      expect(
        () => ArtifactDependency.local(
          localUri: Uri.file('/path/to/local/engine.zip', windows: false),
          name: 'local-zip-bad-exec',
          archiveFormat: ArchiveFormat.zip,
          executables: const <String>{'../escape'},
        ),
        throwsFormatException,
      );
    });

    test('serializes and deserializes without optional platforms', () {
      final dep = ArtifactDependency.remote(
        name: 'common-data',
        sha256: validSha256,
        url: Uri.parse('https://example.com/data.bin'),
      );
      expect((dep as RemoteArtifactDependency).archiveFormat, ArchiveFormat.none);
      expect(dep.isZipArchive, isFalse);
      expect(dep.executables, isEmpty);
      expect(dep.isExecutable, isFalse);

      final Map<String, Object?> json = dep.toMap();
      expect(json.containsKey('buildMode'), isFalse);
      expect(json.containsKey('hostPlatform'), isFalse);
      expect(json.containsKey('targetPlatform'), isFalse);
      expect(json.containsKey('executables'), isFalse);
      expect(json.containsKey('isExecutable'), isFalse);
      expect(json['type'], 'remote');
      expect(json['archiveFormat'], 'none');

      final deserialized = ArtifactDependency.fromJson(json);
      expect(deserialized, equals(dep));
      expect(deserialized.buildMode, isNull);
      expect(deserialized.hostPlatform, isNull);
      expect(deserialized.targetPlatform, isNull);
    });

    test('listFromJson parses valid entries and throws FormatException on invalid payloads', () {
      final List<ArtifactDependency> list = ArtifactDependency.listFromJson(<Object?>[
        <String, Object?>{
          'type': 'remote',
          'name': 'a',
          'url': 'https://example.com/a.zip',
          'sha256': validSha256,
          'archiveFormat': 'zip',
        },
        <String, Object?>{'type': 'local', 'name': 'b', 'localUri': 'file:///path/to/local/b'},
      ]);
      expect(list, hasLength(2));
      expect(list.first, isA<RemoteArtifactDependency>());
      expect(list.first.name, 'a');
      expect(list.last, isA<LocalArtifactDependency>());
      expect(list.last.name, 'b');
      expect(() => ArtifactDependency.listFromJson(null), throwsFormatException);
      expect(() => ArtifactDependency.listFromJson('not-a-list'), throwsFormatException);
      expect(() => ArtifactDependency.listFromJson(<Object?>['not-a-map']), throwsFormatException);
    });

    test(
      'matchesPlatforms matches exact targetPlatform, OS prefix, and macos/darwin host alias',
      () {
        final dep = ArtifactDependency.remote(
          name: 'linux-bin',
          sha256: validSha256,
          url: Uri.parse('https://example.com/linux.zip'),
          hostPlatform: HostPlatform.linux_x64,
          targetPlatform: 'linux-x64',
        );

        expect(
          dep.matchesPlatforms(
            currentHostPlatform: HostPlatform.linux_x64,
            targetPlatforms: const <String>{'linux-x64'},
          ),
          isTrue,
        );
        expect(
          dep.matchesPlatforms(
            currentHostPlatform: HostPlatform.linux_x64,
            targetPlatforms: const <String>{'linux'},
          ),
          isTrue,
        );
        expect(
          dep.matchesPlatforms(
            currentHostPlatform: HostPlatform.darwin_arm64,
            targetPlatforms: const <String>{'linux-x64'},
          ),
          isFalse,
        );
        expect(
          dep.matchesPlatforms(
            currentHostPlatform: HostPlatform.linux_x64,
            targetPlatforms: const <String>{'android'},
          ),
          isFalse,
        );

        final osPrefixDep = ArtifactDependency.remote(
          name: 'linux-common',
          sha256: validSha256,
          url: Uri.parse('https://example.com/linux-common.zip'),
          targetPlatform: 'linux',
        );
        expect(
          osPrefixDep.matchesPlatforms(
            currentHostPlatform: HostPlatform.linux_x64,
            targetPlatforms: const <String>{'linux-x64'},
          ),
          isTrue,
        );

        final darwinDep = ArtifactDependency.remote(
          name: 'darwin-common',
          sha256: validSha256,
          url: Uri.parse('https://example.com/darwin.zip'),
          hostPlatform: HostPlatform.fromName('macos-arm64'),
          targetPlatform: 'darwin-arm64',
        );
        expect(
          darwinDep.matchesPlatforms(
            currentHostPlatform: HostPlatform.darwin_arm64,
            targetPlatforms: const <String>{'macos'},
          ),
          isTrue,
        );
        expect(
          darwinDep.matchesPlatforms(
            currentHostPlatform: HostPlatform.darwin_arm64,
            targetPlatforms: const <String>{'darwin'},
          ),
          isTrue,
        );
        expect(
          darwinDep.matchesPlatforms(
            currentHostPlatform: HostPlatform.darwin_arm64,
            targetPlatforms: const <String>{'macos-arm64'},
          ),
          isTrue,
        );

        final macosArm64Dep = ArtifactDependency.remote(
          name: 'macos-arm64-bin',
          sha256: validSha256,
          url: Uri.parse('https://example.com/macos-arm64.zip'),
          hostPlatform: HostPlatform('macos', .arm64),
          targetPlatform: 'macos-arm64',
        );
        expect(
          macosArm64Dep.matchesPlatforms(
            currentHostPlatform: HostPlatform.darwin_arm64,
            targetPlatforms: const <String>{'darwin-arm64'},
          ),
          isTrue,
        );
        expect(
          macosArm64Dep.matchesPlatforms(
            currentHostPlatform: HostPlatform.darwin_arm64,
            targetPlatforms: const <String>{'darwin'},
          ),
          isTrue,
        );

        final releaseDep = ArtifactDependency.remote(
          name: 'engine',
          sha256: validSha256,
          url: Uri.parse('https://example.com/engine-release.zip'),
          buildMode: BuildMode.release,
          hostPlatform: HostPlatform.linux_x64,
          targetPlatform: 'embedder-arm64',
        );
        expect(
          releaseDep.matchesPlatforms(
            currentHostPlatform: HostPlatform.linux_x64,
            targetPlatforms: const <String>{'embedder-arm64'},
          ),
          isTrue,
        );
        expect(
          releaseDep.matchesPlatforms(
            currentHostPlatform: HostPlatform.linux_x64,
            targetPlatforms: const <String>{'embedder-arm64'},
            buildModes: const <BuildMode>{BuildMode.release},
          ),
          isTrue,
        );
        expect(
          releaseDep.matchesPlatforms(
            currentHostPlatform: HostPlatform.linux_x64,
            targetPlatforms: const <String>{'embedder-arm64'},
            buildModes: const <BuildMode>{BuildMode.debug, BuildMode.profile},
          ),
          isFalse,
        );
        expect(
          releaseDep.matchesPlatforms(
            currentHostPlatform: HostPlatform.linux_x64,
            targetPlatforms: const <String>{'embedder-arm64'},
            buildModes: const <BuildMode>{},
          ),
          isFalse,
        );
        expect(
          dep.matchesPlatforms(
            currentHostPlatform: HostPlatform.linux_x64,
            targetPlatforms: const <String>{'linux-x64'},
            buildModes: const <BuildMode>{BuildMode.debug},
          ),
          isTrue,
        );
      },
    );

    test('throws FormatException on invalid JSON', () {
      const validRemote = <String, Object?>{
        'type': 'remote',
        'name': 'test',
        'url': 'https://example.com/a.zip',
        'sha256': validSha256,
        'archiveFormat': 'zip',
      };
      const validLocal = <String, Object?>{
        'type': 'local',
        'name': 'test',
        'localUri': 'file:///path/to/local',
      };
      final invalidPayloads = <Map<String, Object?>>[
        const <String, Object?>{},
        <String, Object?>{...validRemote}..remove('type'),
        <String, Object?>{...validRemote}..remove('archiveFormat'),
        <String, Object?>{...validRemote}..remove('sha256'),
        const <String, Object?>{'type': 'unknown', 'name': 'test'},
        <String, Object?>{...validRemote, 'url': ':::not_a_valid_uri:::'},
        <String, Object?>{...validRemote, 'url': 'relative/path/without/scheme.zip'},
        <String, Object?>{...validRemote, 'url': 'file:///etc/passwd', 'archiveFormat': 'none'},
        <String, Object?>{...validRemote, 'url': 'https://'},
        <String, Object?>{...validRemote, 'url': 'https:///a.zip'},
        <String, Object?>{...validRemote, 'url': 'http:foo.zip'},
        <String, Object?>{...validRemote, 'hostPlatform': 'invalid/host'},
        <String, Object?>{...validRemote, 'buildMode': 'invalid_mode'},
        <String, Object?>{...validRemote, 'buildMode': 42},
        <String, Object?>{...validRemote, 'targetPlatform': 42},
        <String, Object?>{...validRemote, 'name': ''},
        <String, Object?>{...validRemote, 'name': '../evil'},
        <String, Object?>{...validRemote, 'name': 'sub/bin'},
        <String, Object?>{...validRemote, 'name': '.foo.sha256'},
        <String, Object?>{...validRemote, 'sha256': '../badsha'},
        <String, Object?>{...validRemote, 'sha256': 'deadbeef'},
        <String, Object?>{...validRemote, 'archiveFormat': 'tar.gz'},
        <String, Object?>{
          ...validRemote,
          'executables': const <String>['../escape'],
        },
        <String, Object?>{
          ...validRemote,
          'executables': const <Object?>[42],
        },
        <String, Object?>{
          ...validRemote,
          'url': 'https://example.com/a.bin',
          'archiveFormat': 'none',
          'executables': const <String>['gen_snapshot'],
        },
        <String, Object?>{...validRemote, 'isExecutable': true},
        <String, Object?>{
          ...validRemote,
          'url': 'https://example.com/a.bin',
          'archiveFormat': 'none',
          'isExecutable': 'yes',
        },
        <String, Object?>{...validLocal, 'localUri': 'https://example.com/a.zip'},
        <String, Object?>{...validLocal, 'localUri': 'relative/path'},
        <String, Object?>{...validLocal, 'stampUri': 'https://example.com/stamp'},
        <String, Object?>{
          ...validLocal,
          'localUri': 'file:///path/to/local/',
          'stampUri': 'file:///path/to/stamp_dir/',
        },
        <String, Object?>{...validLocal, 'archiveFormat': 'tar.gz'},
        <String, Object?>{
          ...validLocal,
          'localUri': 'file:///path/to/local/',
          'archiveFormat': 'zip',
        },
        <String, Object?>{
          ...validLocal,
          'archiveFormat': 'zip',
          'stampUri': 'file:///path/to/.stamp',
        },
        <String, Object?>{...validLocal, 'archiveFormat': 'zip', 'isExecutable': true},
        <String, Object?>{
          ...validLocal,
          'executables': const <String>['gen_snapshot'],
        },
        <String, Object?>{
          ...validLocal,
          'archiveFormat': 'zip',
          'executables': const <String>['../escape'],
        },
      ];
      for (final payload in invalidPayloads) {
        expect(
          () => ArtifactDependency.fromJson(payload),
          throwsFormatException,
          reason: 'Expected invalid JSON payload to throw FormatException: $payload',
        );
      }
    });
  });
}
