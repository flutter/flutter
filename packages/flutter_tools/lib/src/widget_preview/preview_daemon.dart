// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';

import '../artifacts.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/platform.dart';
import '../base/time.dart';
import '../convert.dart';
import '../runner/flutter_command_runner.dart';
import 'dtd_services.dart';
import 'dtd_types.dart';
import 'preview_machine_logger.dart';

const _kInitializingEventName =
    '${WidgetPreviewMachineAwareLogger.kEventPrefix}'
    '${WidgetPreviewMachineAwareLogger.kInitializingEvent}';
const _kLogMessageEventName =
    '${WidgetPreviewMachineAwareLogger.kEventPrefix}'
    '${WidgetPreviewMachineAwareLogger.kLogMessageEvent}';
const _kStartedEventName =
    '${WidgetPreviewMachineAwareLogger.kEventPrefix}'
    '${WidgetPreviewMachineAwareLogger.kStartedEvent}';
const _kTaskkillBinary = 'taskkill';
const _kToolingDaemonCommand = 'tooling-daemon';
const _kToolingDaemonListFlag = '--list';
const _kWsUriKey = 'wsUri';

/// Filename for the per-project startup coordination marker inside
/// `.widget_preview/`.
const kDaemonStartingFileName = 'daemon.starting';

/// Filename for startup error diagnostics written by a failing headless daemon
/// inside `.widget_preview/`.
///
/// Because detached warm daemons close stdio and `ProcessManager` provides no
/// cross-platform PID liveness probe, this file lets polling CLI callers fail
/// fast with the exact startup error instead of waiting for startup timeout.
const kDaemonErrorFileName = 'daemon_error.txt';

/// Atomically writes [info] to [sessionFile] using a sibling temp file rename.
void writeWidgetPreviewSessionFile(File sessionFile, WidgetPreviewSessionInfo info) {
  sessionFile.parent.createSync(recursive: true);
  final File tempFile = sessionFile.parent.childFile('${sessionFile.basename}.${info.pid}.tmp');
  tempFile.writeAsStringSync(jsonEncode(info.toJson()));
  tempFile.renameSync(sessionFile.path);
}

/// Reads and parses [sessionFile], returning `null` if missing, unreadable, or
/// invalid.
WidgetPreviewSessionInfo? tryReadWidgetPreviewSessionFile(File sessionFile) {
  if (!sessionFile.existsSync()) {
    return null;
  }
  try {
    return WidgetPreviewSessionInfo.tryParse(
      ErrorHandlingFileSystem.noExitOnFailure(sessionFile.readAsStringSync),
    );
  } on FileSystemException {
    return null;
  }
}

/// Deletes [sessionFile] only if it parses cleanly and its recorded PID matches
/// [ownerPid].
void deleteWidgetPreviewSessionFileIfOwned(File sessionFile, int ownerPid) {
  final WidgetPreviewSessionInfo? existing = tryReadWidgetPreviewSessionFile(sessionFile);
  if (existing != null && existing.pid == ownerPid) {
    ErrorHandlingFileSystem.deleteIfExists(sessionFile);
  }
}

/// Writes [message] to `<scaffoldDir>/daemon_error.txt` so a polling CLI
/// client fails fast with the startup error instead of timing out.
void writeWidgetPreviewDaemonErrorFile(Directory scaffoldDir, String message) {
  try {
    ErrorHandlingFileSystem.noExitOnFailure(() {
      scaffoldDir.createSync(recursive: true);
      scaffoldDir.childFile(kDaemonErrorFileName).writeAsStringSync(message);
    });
  } on FileSystemException {
    // Best-effort diagnostics only.
  }
}

/// Reads `<scaffoldDir>/daemon_error.txt`, returning `null` if missing,
/// unreadable, or empty.
String? tryReadWidgetPreviewDaemonErrorFile(File errorFile) {
  if (!errorFile.existsSync()) {
    return null;
  }
  try {
    final String text = ErrorHandlingFileSystem.noExitOnFailure(errorFile.readAsStringSync).trim();
    return text.isEmpty ? null : text;
  } on FileSystemException {
    return null;
  }
}

/// Attempts to atomically acquire [startingFile] as the per-project startup
/// coordination marker, replacing markers older than [staleAfter].
///
/// Uses async `create(exclusive: true)` because `ErrorHandlingFile.createSync`
/// drops `exclusive`. `ErrorHandlingFileSystem` lets `PathExistsException` pass
/// through while failing fast with `ToolExit` on permission/read-only/disk-full
/// errors.
Future<bool> tryAcquireWidgetPreviewStartupMarker(
  File startingFile, {
  required Duration staleAfter,
  required SystemClock systemClock,
}) async {
  if (startingFile.existsSync()) {
    try {
      final DateTime modified = ErrorHandlingFileSystem.noExitOnFailure(
        startingFile.lastModifiedSync,
      );
      if (systemClock.now().difference(modified) > staleAfter) {
        ErrorHandlingFileSystem.deleteIfExists(startingFile);
      } else {
        return false;
      }
    } on FileSystemException {
      return false;
    }
  }
  try {
    await startingFile.create(exclusive: true);
    return true;
  } on PathExistsException {
    return false;
  }
}

/// Terminates a spawned widget preview child [process] (and optional
/// [initializingPid] VM child), escalating to `SIGKILL` on POSIX after
/// [exitTimeout].
Future<void> terminateWidgetPreviewProcess(
  Process process, {
  required Duration exitTimeout,
  required Platform platform,
  required ProcessManager processManager,
  int? initializingPid,
}) async {
  var killedWithTaskkill = false;
  if (platform.isWindows && processManager.canRun(_kTaskkillBinary)) {
    try {
      final ProcessResult result = await processManager.run(<String>[
        _kTaskkillBinary,
        '/F',
        '/T',
        '/PID',
        '${process.pid}',
      ]);
      killedWithTaskkill = result.exitCode == 0;
    } on ProcessException {
      killedWithTaskkill = false;
    }
  }
  if (!killedWithTaskkill) {
    if (!processManager.killPid(process.pid)) {
      process.kill();
    }
    _killVmPid(
      initializingPid: initializingPid,
      parentPid: process.pid,
      platform: platform,
      processManager: processManager,
    );
  }
  await process.exitCode.timeout(
    exitTimeout,
    onTimeout: () async {
      if (!platform.isWindows) {
        ProcessSignal.sigkill.kill(process);
      } else {
        process.kill();
      }
      _killVmPid(
        force: true,
        initializingPid: initializingPid,
        parentPid: process.pid,
        platform: platform,
        processManager: processManager,
      );
      return process.exitCode.timeout(exitTimeout, onTimeout: () => -1);
    },
  );
}

void _killVmPid({
  required int? initializingPid,
  required int parentPid,
  required Platform platform,
  required ProcessManager processManager,
  bool force = false,
}) {
  if (initializingPid case final int vmPid when vmPid != parentPid) {
    final ProcessSignal signal = force && !platform.isWindows
        ? ProcessSignal.sigkill
        : ProcessSignal.sigterm;
    signal.killPid(vmPid, processManager);
  }
}

/// Discovers active Dart Tooling Daemon WebSocket URIs via
/// `dart tooling-daemon --list --machine`.
Future<List<Uri>> discoverActiveDtdUris({
  required Artifacts artifacts,
  required ProcessManager processManager,
}) async {
  final String dartBinary = artifacts.getArtifactPath(Artifact.engineDartBinary);
  if (!processManager.canRun(dartBinary)) {
    return const <Uri>[];
  }
  final ProcessResult result;
  try {
    result = await processManager.run(<String>[
      dartBinary,
      _kToolingDaemonCommand,
      _kToolingDaemonListFlag,
      '--${FlutterGlobalOptions.kMachineFlag}',
    ]);
  } on ProcessException {
    return const <Uri>[];
  }
  if (result case ProcessResult(exitCode: 0, stdout: final String stdout)) {
    final Object? decoded;
    try {
      decoded = jsonDecode(stdout.trim());
    } on FormatException {
      return const <Uri>[];
    }
    if (decoded case final List<Object?> entries) {
      final discovered = <String, Uri>{};
      for (final entry in entries) {
        if (entry case {_kWsUriKey: final String rawUri}) {
          final Uri? uri = Uri.tryParse(rawUri);
          if (uri != null && (uri.isScheme('ws') || uri.isScheme('wss')) && uri.host.isNotEmpty) {
            discovered.putIfAbsent(uri.toString(), () => uri);
          }
        }
      }
      return discovered.values.toList();
    }
  }
  return const <Uri>[];
}

String? _nonEmptyString(Object? value) => value is String && value.isNotEmpty ? value : null;

/// Parses a single stdout line emitted by `flutter widget-preview start
/// --headless --machine`, returning any initializing PID, fatal protocol
/// error, or parsed [PreviewServiceInfo] from `widget_preview.started`.
({String? fatalError, int? parsedInitializingPid, PreviewServiceInfo? started})
tryParseWidgetPreviewStartedEvent(
  String line, {
  required void Function(String message) onErrorMessage,
  required String targetProjectRoot,
}) {
  final String trimmed = line.trim();
  if (!trimmed.startsWith('[') && !trimmed.startsWith('{')) {
    return (fatalError: null, parsedInitializingPid: null, started: null);
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException {
    return (fatalError: null, parsedInitializingPid: null, started: null);
  }
  final Iterable<Object?> events = switch (decoded) {
    final List<Object?> list => list,
    final Map<String, Object?> map => <Object?>[map],
    _ => const <Object?>[],
  };
  int? parsedInitializingPid;
  PreviewServiceInfo? started;
  String? fatalError;
  for (final entry in events) {
    switch (entry) {
      case {
        WidgetPreviewMachineAwareLogger.kEventKey: _kInitializingEventName,
        WidgetPreviewMachineAwareLogger.kParamsKey: {
          WidgetPreviewMachineAwareLogger.kPidKey: final int pid,
        },
      }:
        parsedInitializingPid = pid;
      case {
        WidgetPreviewMachineAwareLogger.kEventKey: _kLogMessageEventName,
        WidgetPreviewMachineAwareLogger.kParamsKey: {
          WidgetPreviewMachineAwareLogger.kLevelKey: WidgetPreviewMachineAwareLogger.kLevelError,
          WidgetPreviewMachineAwareLogger.kMessageKey: final String message,
        },
      }:
        onErrorMessage(message);
      case {
            WidgetPreviewMachineAwareLogger.kEventKey: _kStartedEventName,
            WidgetPreviewMachineAwareLogger.kParamsKey: final Map<String, Object?> params,
          }
          when started == null && fatalError == null:
        final String? dtdUri = _nonEmptyString(params[PreviewServiceInfo.kDtdUri]);
        final String? previewService = _nonEmptyString(params[PreviewServiceInfo.kPreviewService]);
        final String? scaffoldService = _nonEmptyString(
          params[PreviewServiceInfo.kScaffoldService],
        );
        if (dtdUri == null || previewService == null || scaffoldService == null) {
          fatalError =
              'Headless widget preview started without required DTD metadata '
              '(dtdUri, previewService, scaffoldService) in "$_kStartedEventName". '
              'This usually indicates an incompatible older Flutter installation.';
        } else {
          started = PreviewServiceInfo(
            dtdUri: dtdUri,
            previewService: previewService,
            projectRoot:
                _nonEmptyString(params[PreviewServiceInfo.kProjectRoot]) ?? targetProjectRoot,
            scaffoldConnected: false,
            scaffoldService: scaffoldService,
            scaffoldStream: _deriveScaffoldStreamName(scaffoldService),
            webPreviewUri: _nonEmptyString(params[WidgetPreviewMachineAwareLogger.kUrlKey]),
          );
        }
    }
  }
  return (fatalError: fatalError, parsedInitializingPid: parsedInitializingPid, started: started);
}

String _deriveScaffoldStreamName(String scaffoldService) {
  const prefix = '${WidgetPreviewDtdServices.kWidgetPreviewScaffoldServiceRoot}-';
  if (scaffoldService.startsWith(prefix)) {
    return '${WidgetPreviewDtdServices.kWidgetPreviewScaffoldStreamRoot}-'
        '${scaffoldService.substring(prefix.length)}';
  }
  return WidgetPreviewDtdServices.kWidgetPreviewScaffoldStreamRoot;
}
