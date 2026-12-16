// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_tools_core/flutter_tools_core.dart' show ExtensionShaderTarget;
import 'package:meta/meta.dart';
import 'package:pool/pool.dart';
import 'package:process/process.dart';

import '../../artifacts.dart';
import '../../base/common.dart';
import '../../base/error_handling_io.dart';
import '../../base/file_system.dart';
import '../../base/io.dart';
import '../../base/logger.dart';
import '../../base/platform.dart';
import '../../build_info.dart';
import '../../convert.dart';
import '../../devfs.dart';
import '../build_system.dart';
import '../depfile.dart';

/// Build environment define key for the target operating system name provided
/// by a tool extension's `BuildTarget.targetOs`.
const kExtensionTargetOs = 'ExtensionTargetOs';

/// Build environment define key for the comma-separated list of
/// [ExtensionShaderTarget] names provided by a tool extension's
/// `BuildTarget.shaderTargets`.
const kExtensionShaderTargets = 'ExtensionShaderTargets';

/// Parses a comma-separated [kExtensionShaderTargets] define string into a
/// set of [ExtensionShaderTarget] values, or returns `null` if [raw] is null or empty.
Set<ExtensionShaderTarget>? parseExtensionShaderTargets(String? raw) {
  if (raw == null || raw.isEmpty) {
    return null;
  }
  final targets = <ExtensionShaderTarget>{};
  for (final String token in raw.split(',')) {
    final String trimmed = token.trim();
    if (trimmed.isNotEmpty) {
      try {
        targets.add(ExtensionShaderTarget.values.byName(trimmed));
      } on ArgumentError {
        throwToolExit('Invalid $kExtensionShaderTargets value "$trimmed".');
      }
    }
  }
  return targets.isEmpty ? null : targets;
}

/// Returns the default [ExtensionShaderTarget] set for a tool extension
/// [targetOs].
///
/// When [targetOs] is `null` or an unrecognized custom identifier, defaults to
/// `{ExtensionShaderTarget.sksl}`.
Set<ExtensionShaderTarget> defaultExtensionShaderTargetsForOs(String? targetOs) =>
    switch (targetOs) {
      'android' ||
      'linux' ||
      'windows' => const <ExtensionShaderTarget>{.sksl, .gles, .gles3, .vulkan},
      'macos' => const <ExtensionShaderTarget>{.sksl, .metal},
      'ios' => const <ExtensionShaderTarget>{.metal},
      'fuchsia' => const <ExtensionShaderTarget>{.sksl, .vulkan},
      _ => const <ExtensionShaderTarget>{.sksl},
    };

/// A wrapper around [ShaderCompiler] to support hot reload of shader sources.
class DevelopmentShaderCompiler {
  DevelopmentShaderCompiler({
    required this._shaderCompiler,
    required FileSystem fileSystem,
    required Logger logger,
    @visibleForTesting math.Random? random,
    this._shaderTargets,
  }) : _fileSystem = fileSystem,
       _logger = logger,
       _depfileService = DepfileService(fileSystem: fileSystem, logger: logger),
       _random = random ?? math.Random();

  final ShaderCompiler _shaderCompiler;
  final Set<ExtensionShaderTarget>? _shaderTargets;
  final FileSystem _fileSystem;
  final Logger _logger;
  final DepfileService _depfileService;
  final Pool _compilationPool = Pool(4);
  final math.Random _random;

  final _dependencies = <String, List<File>>{};
  final _lastCompiledTime = <String, DateTime>{};

  late TargetPlatform _targetPlatform;
  var _debugConfigured = false;

  /// Configure the output format of the shader compiler for a particular
  /// flutter device.
  void configureCompiler(TargetPlatform? platform) {
    if (platform == null) {
      return;
    }
    _targetPlatform = platform;
    _debugConfigured = true;
  }

  /// Recompile the input shader and return a devfs content that should be synced
  /// to the attached device in its place.
  Future<DevFSContent?> recompileShader(DevFSContent inputShader) async {
    assert(_debugConfigured);
    final File output = _fileSystem.systemTempDirectory.childFile('${_random.nextDouble()}.temp');
    final File depfile = _fileSystem.systemTempDirectory.childFile('${_random.nextDouble()}.d');
    final startTime = DateTime.now();
    late File inputFile;
    var cleanupInput = false;
    Uint8List result;
    PoolResource? resource;
    try {
      resource = await _compilationPool.request();
      if (inputShader is DevFSFileContent) {
        inputFile = inputShader.file as File;
      } else {
        inputFile = _fileSystem.systemTempDirectory.childFile('${_random.nextDouble()}.temp');
        inputFile.writeAsBytesSync(await inputShader.contentsAsBytes());
        cleanupInput = true;
      }
      final bool success = await _shaderCompiler.compileShader(
        input: inputFile,
        outputPath: output.path,
        targetPlatform: _targetPlatform,
        shaderTargets: _shaderTargets,
        fatal: false,
        depfilePath: depfile.path,
      );
      if (!success) {
        return null;
      }
      result = output.readAsBytesSync();

      if (inputShader is DevFSFileContent) {
        try {
          if (depfile.existsSync()) {
            final Depfile parsedDepfile = _depfileService.parse(depfile);
            _dependencies[inputShader.file.path] = parsedDepfile.inputs;
            _lastCompiledTime[inputShader.file.path] = startTime;
          }
        } on Exception catch (e) {
          _logger.printTrace('Error parsing depfile: $e');
        }
      }
    } finally {
      resource?.release();
      ErrorHandlingFileSystem.deleteIfExists(output);
      ErrorHandlingFileSystem.deleteIfExists(depfile);
      if (cleanupInput) {
        ErrorHandlingFileSystem.deleteIfExists(inputFile);
      }
    }
    return DevFSByteContent(result);
  }

  /// Returns true if any of the tracker dependencies of the [shaderContent]
  /// have been modified since it was last compiled.
  bool areDependenciesModified(DevFSContent shaderContent) {
    if (shaderContent is! DevFSFileContent) {
      return false;
    }
    final String path = shaderContent.file.path;
    final List<File>? deps = _dependencies[path];
    final DateTime? lastCompiled = _lastCompiledTime[path];
    if (deps == null || lastCompiled == null) {
      return false;
    }
    for (final File dep in deps) {
      try {
        if (!dep.existsSync()) {
          return true;
        }
        if (dep.statSync().modified.isAfter(lastCompiled)) {
          return true;
        }
      } on FileSystemException catch (e) {
        _logger.printTrace(
          'Error checking shader dependency modification time for ${dep.path}: $e',
        );
        return true;
      }
    }
    return false;
  }
}

/// A class the wraps the functionality of the Impeller shader compiler
/// impellerc.
class ShaderCompiler {
  ShaderCompiler({
    required this._artifacts,
    required FileSystem fileSystem,
    required this._logger,
    required this._platform,
    required this._processManager,
  }) : _fs = fileSystem;

  final ProcessManager _processManager;
  final Logger _logger;
  final FileSystem _fs;
  final Artifacts _artifacts;
  final Platform _platform;
  bool _hasLoggedSecurityBlockError = false;
  final Set<String> _loggedWarningShaders = <String>{};

  List<String> _shaderTargetsFromTargetPlatform(TargetPlatform targetPlatform) {
    switch (targetPlatform.os) {
      case .android || .linux || .windows:
        return <String>[
          '--sksl',
          '--runtime-stage-gles',
          '--runtime-stage-gles3',
          '--runtime-stage-vulkan',
        ];

      case .ios:
        return <String>['--runtime-stage-metal'];
      case .macos:
        return <String>['--sksl', '--runtime-stage-metal'];

      case .fuchsia || .tester:
        return <String>['--sksl', '--runtime-stage-vulkan'];

      case .web || .unsupported:
        return <String>['--sksl'];
    }
  }

  List<String> _shaderTargetsFromExtensionShaderTargets(Set<ExtensionShaderTarget> shaderTargets) {
    return <String>[
      for (final ExtensionShaderTarget target in shaderTargets)
        switch (target) {
          .sksl => '--sksl',
          .gles => '--runtime-stage-gles',
          .gles3 => '--runtime-stage-gles3',
          .vulkan => '--runtime-stage-vulkan',
          .metal => '--runtime-stage-metal',
        },
    ];
  }

  /// The [Source] inputs that targets using this should depend on.
  ///
  /// See [Target.inputs].
  static const inputs = <Source>[
    Source.pattern(
      '{FLUTTER_ROOT}/packages/flutter_tools/lib/src/build_system/tools/shader_compiler.dart',
    ),
    Source.hostArtifact(HostArtifact.impellerc),
  ];

  /// Calls impellerc, which transforms the [input] glsl shader into a
  /// platform specific shader at [outputPath].
  ///
  /// All parameters are required.
  ///
  /// If the shader compiler subprocess fails, it will print the stdout and
  /// stderr to the log and throw a [ShaderCompilerException]. Otherwise, it
  /// will return true.
  Future<bool> compileShader({
    required File input,
    required String outputPath,
    required TargetPlatform targetPlatform,
    Set<ExtensionShaderTarget>? shaderTargets,
    bool fatal = true,
    String? depfilePath,
  }) async {
    final File impellerc = _fs.file(_artifacts.getHostArtifact(HostArtifact.impellerc));
    if (!impellerc.existsSync()) {
      throw ShaderCompilerException._(
        'The impellerc utility is missing at "${impellerc.path}". '
        'Run "flutter doctor".',
      );
    }

    final String shaderLibPath = _fs.path.join(impellerc.parent.absolute.path, 'shader_lib');
    List<String> makeImpellercCommand(List<String> targets) => <String>[
      impellerc.path,
      ...targets,
      '--iplr',
      if (targetPlatform == TargetPlatform.web_javascript) '--json',
      '--sl=$outputPath',
      '--spirv=$outputPath.spirv',
      '--input=${input.path}',
      '--input-type=frag',
      '--include=${input.parent.path}',
      '--include=$shaderLibPath',
      if (depfilePath != null) '--depfile=$depfilePath',
    ];

    try {
      var failure = false;
      var retryWithoutSksl = false;

      final List<String> resolvedShaderTargets = shaderTargets != null && shaderTargets.isNotEmpty
          ? _shaderTargetsFromExtensionShaderTargets(shaderTargets)
          : _shaderTargetsFromTargetPlatform(targetPlatform);
      final List<String> cmd = makeImpellercCommand(resolvedShaderTargets);
      _logger.printTrace('impellerc command: $cmd');
      ProcessResult result = await _runCommand(cmd);
      if (result.exitCode != 0) {
        // Maybe retry impellerc command without --sksl.
        if (!(resolvedShaderTargets.length > 1 && resolvedShaderTargets.contains('--sksl'))) {
          // The original command did not target sksl or targeted only sksl, so
          // we can't retry without --sksl.
          _logger.printError('impellerc failure: ${result.stderr}');
          failure = true;
        } else {
          retryWithoutSksl = true;
        }
      }

      if (retryWithoutSksl) {
        resolvedShaderTargets.remove('--sksl');
        final List<String> retryCmd = makeImpellercCommand(resolvedShaderTargets);
        _logger.printTrace('Retrying impellerc command without sksl: $retryCmd');
        final ProcessResult retryResult = await _runCommand(retryCmd);
        if (retryResult.exitCode != 0) {
          // Retry failed.
          _logger.printError('impellerc failure: ${retryResult.stderr}');
          result = retryResult;
          failure = true;
        } else {
          // Retry succeeded. Don't fail, but log a warning message and the sksl
          // compiler error.
          // The "warning: " prefix must be used to make these non-fatal log
          // messages appear in the console when building with the Xcode backend.
          _logger.printError(
            'warning: Shader `${input.path}` is incompatible with SkSL. This '
            'shader will not load when running with the Skia backend.',
          );
          _logger.printError('impellerc failure: ${result.stderr}');
        }
      }

      if (failure) {
        if (fatal) {
          final String? hint = _getHelpfulHint(result, input, outputPath, impellerc.path);
          final message =
              'Shader compilation of "${input.path}" to "$outputPath" '
              'failed with exit code ${result.exitCode}.'
              '${hint != null ? '\n$hint' : ''}';
          throw ShaderCompilerException._(
            message,
            stdout: result.stdout as String?,
            stderr: result.stderr as String?,
          );
        }
        return false;
      }
      final String? stderr = (result.stderr as String?)?.trim();
      if (stderr != null && stderr.isNotEmpty) {
        if (_loggedWarningShaders.add(input.path)) {
          _logger.printBox(stderr, title: 'Shader Warning');
        }
      }
    } on _SecurityPolicyBlockException catch (_) {
      _logSecurityBlockError(impellerc.path);
      if (fatal) {
        throwToolExit('Impeller shader compiler was blocked by security policy.', exitCode: 1);
      }
      return false;
    }
    ErrorHandlingFileSystem.deleteIfExists(_fs.file('$outputPath.spirv'));
    return true;
  }

  String? _getHelpfulHint(
    ProcessResult result,
    File input,
    String outputPath,
    String impellercPath,
  ) {
    final int exitCode = result.exitCode;
    if (_platform.isMacOS && exitCode == -9) {
      return 'The shader compiler (impellerc) may have been blocked by macOS Gatekeeper or run out of memory (OOM).\n'
          'To resolve Gatekeeper issues, try running:\n'
          '  xattr -d com.apple.quarantine "$impellercPath"';
    }

    final bool isWindowsAbort = _platform.isWindows && exitCode == 3;
    final bool isPosixAbort = (_platform.isMacOS || _platform.isLinux) && exitCode == -6;

    if (isWindowsAbort || isPosixAbort) {
      var hint = 'The shader compiler (impellerc) aborted during compilation.';
      if (_platform.isWindows) {
        final bool hasNonAscii =
            RegExp(r'[^\x00-\x7F]').hasMatch(input.path) ||
            RegExp(r'[^\x00-\x7F]').hasMatch(outputPath);
        if (hasNonAscii) {
          hint +=
              '\nWarning: The path contains non-ASCII characters, which is known to cause crashes on Windows.\n'
              'Try moving your project to a path containing only ASCII characters.';
        }
      }
      return hint;
    }

    final stderr = result.stderr as String?;
    if (stderr != null && stderr.contains('Could not write file to')) {
      return 'The shader compiler (impellerc) failed to write the output file.\n'
          'Ensure the build/ directory is writable and concurrent flutter test runs are not racing on it.';
    }

    return null;
  }

  Future<ProcessResult> _runCommand(List<String> command) async {
    try {
      return await _processManager.run(
        command,
        stdoutEncoding: utf8AllowMalformed,
        stderrEncoding: utf8AllowMalformed,
      );
    } on ProcessException catch (e) {
      if (_isBlockedBySecurityPolicy(e)) {
        throw _SecurityPolicyBlockException(e);
      }
      rethrow;
    }
  }

  bool _isBlockedBySecurityPolicy(ProcessException exception) {
    if (!_platform.isWindows) {
      return false;
    }
    const winErrorAccessDisabledByPolicy = 1260;
    const winErrorSystemIntegrityPolicyViolation = 4551;
    return exception.errorCode == winErrorAccessDisabledByPolicy ||
        exception.errorCode == winErrorSystemIntegrityPolicyViolation;
  }

  void _logSecurityBlockError(String impellercPath) {
    if (_hasLoggedSecurityBlockError) {
      return;
    }
    _hasLoggedSecurityBlockError = true;
    _logger.printError(
      '------------------------------------------------------------------------\n'
      'Error: The Impeller shader compiler (impellerc) was blocked by system\n'
      'security policies (e.g., Windows Application Control or AppLocker).\n'
      '\n'
      'To resolve this, please contact your system administrator to allowlist\n'
      'the binary at:\n'
      '  $impellercPath\n'
      '------------------------------------------------------------------------',
    );
  }
}

class _SecurityPolicyBlockException implements Exception {
  _SecurityPolicyBlockException(this.cause);
  final ProcessException cause;
}

class ShaderCompilerException implements Exception {
  ShaderCompilerException._(this.message, {this.stdout, this.stderr});

  final String message;
  final String? stdout;
  final String? stderr;

  @override
  String toString() {
    final buffer = StringBuffer();
    buffer.write('ShaderCompilerException: $message\n');
    final String? stdout = this.stdout;
    if (stdout != null && stdout.trim().isNotEmpty) {
      buffer.writeln('Stdout:');
      buffer.writeln(stdout.trim());
    }
    final String? stderr = this.stderr;
    if (stderr != null && stderr.trim().isNotEmpty) {
      buffer.writeln('Stderr:');
      buffer.writeln(stderr.trim());
    }
    return buffer.toString();
  }
}
