// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' as io show IOSink, ProcessSignal, Stdout, StdoutException;

import 'package:dds/dds_launcher.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/net.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/signals.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/context/apple_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/context/tool_dependencies.dart';
import 'package:flutter_tools/src/context/web_context.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/custom_devices/custom_devices_config.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/doctor_validator.dart';
import 'package:flutter_tools/src/emulator.dart';
import 'package:flutter_tools/src/experimental/extension_artifact_manager.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/experimental/extension_clean_manager.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/git.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/simulators.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/cocoapods_validator.dart';
import 'package:flutter_tools/src/macos/macos_workflow.dart';
import 'package:flutter_tools/src/macos/xcdevice.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/mdns_discovery.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/persistent_tool_state.dart';
import 'package:flutter_tools/src/pre_run_validator.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/reporting/crash_reporting.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/local_engine.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/web/chrome.dart';
import 'package:flutter_tools/src/web/workflow.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:flutter_tools/src/windows/windows_workflow.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'common.dart';
import 'fake_process_manager.dart';
import 'throwing_pub.dart';

class FakeDyldEnvironmentArtifact extends ArtifactSet {
  FakeDyldEnvironmentArtifact() : super(DevelopmentArtifact.iOS);
  @override
  Map<String, String> get environment => <String, String>{
    'DYLD_LIBRARY_PATH': '/path/to/libraries',
  };

  @override
  Future<bool> isUpToDate(FileSystem fileSystem) => Future<bool>.value(true);

  @override
  String get name => 'fake';

  @override
  Future<void> update(
    ArtifactUpdater artifactUpdater,
    Logger logger,
    FileSystem fileSystem,
    OperatingSystemUtils operatingSystemUtils, {
    bool offline = false,
  }) async {}
}

/// A fake process implementation which can be provided all necessary values.
class FakeProcess implements Process {
  FakeProcess({
    this.pid = 1,
    Future<int>? exitCode,
    IOSink? stdin,
    this.stdout = const Stream<List<int>>.empty(),
    this.stderr = const Stream<List<int>>.empty(),
  }) : exitCode = exitCode ?? Future<int>.value(0),
       stdin = stdin ?? MemoryIOSink();

  @override
  final int pid;

  @override
  final Future<int> exitCode;

  @override
  final io.IOSink stdin;

  @override
  final Stream<List<int>> stdout;

  @override
  final Stream<List<int>> stderr;

  @override
  bool kill([io.ProcessSignal signal = io.ProcessSignal.sigterm]) {
    return true;
  }
}

/// A [ShutdownHooks] implementation that does not actually execute any hooks.
class FakeShutdownHooks extends Fake implements ShutdownHooks {
  @override
  bool get isShuttingDown => _isShuttingDown;
  var _isShuttingDown = false;

  @override
  final registeredHooks = <ShutdownHook>[];

  @override
  void addShutdownHook(ShutdownHook shutdownHook) {
    registeredHooks.add(shutdownHook);
  }

  @override
  Future<void> runShutdownHooks(Logger logger) async {
    _isShuttingDown = true;
  }
}

/// An IOSink that completes a future with the first line written to it.
class CompleterIOSink extends MemoryIOSink {
  CompleterIOSink({this.throwOnAdd = false});

  final bool throwOnAdd;

  final _completer = Completer<List<int>>();

  Future<List<int>> get future => _completer.future;

  @override
  void add(List<int> data) {
    if (!_completer.isCompleted) {
      // When throwOnAdd is true, complete with empty so any expected output
      // doesn't appear.
      _completer.complete(throwOnAdd ? <int>[] : data);
    }
    if (throwOnAdd) {
      throw Exception('CompleterIOSink Error');
    }
    super.add(data);
  }
}

/// An IOSink that collects whatever is written to it.
class MemoryIOSink implements IOSink {
  @override
  Encoding encoding = utf8;

  final writes = <List<int>>[];

  @override
  void add(List<int> data) {
    writes.add(data);
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) {
    final completer = Completer<void>();
    late StreamSubscription<List<int>> sub;
    sub = stream.listen(
      (List<int> data) {
        try {
          add(data);
          // Catches all exceptions to propagate them to the completer.
        } catch (err, stack) {
          sub.cancel();
          completer.completeError(err, stack);
        }
      },
      onError: completer.completeError,
      onDone: completer.complete,
      cancelOnError: true,
    );
    return completer.future;
  }

  @override
  void writeCharCode(int charCode) {
    add(<int>[charCode]);
  }

  @override
  void write(Object? obj) {
    add(encoding.encode('$obj'));
  }

  @override
  void writeln([Object? obj = '']) {
    add(encoding.encode('$obj\n'));
  }

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) {
    var addSeparator = false;
    for (final dynamic object in objects) {
      if (addSeparator) {
        write(separator);
      }
      write(object);
      addSeparator = true;
    }
  }

  @override
  void addError(dynamic error, [StackTrace? stackTrace]) {
    throw UnimplementedError();
  }

  @override
  Future<void> get done => close();

  @override
  Future<void> close() async {}

  @override
  Future<void> flush() async {}

  void clear() {
    writes.clear();
  }

  String getAndClear() {
    final String result = utf8.decode(writes.expand((List<int> l) => l).toList());
    clear();
    return result;
  }
}

class MemoryStdout extends MemoryIOSink implements io.Stdout {
  @override
  bool get hasTerminal => _hasTerminal;
  set hasTerminal(bool value) {
    _hasTerminal = value;
  }

  var _hasTerminal = true;

  @override
  String get lineTerminator => '\n';
  @override
  set lineTerminator(String value) {
    throw UnimplementedError('Setting the line terminator is not supported');
  }

  @override
  io.IOSink get nonBlocking => this;

  @override
  bool get supportsAnsiEscapes => _supportsAnsiEscapes;
  set supportsAnsiEscapes(bool value) {
    _supportsAnsiEscapes = value;
  }

  var _supportsAnsiEscapes = true;

  @override
  int get terminalColumns {
    if (_terminalColumns != null) {
      return _terminalColumns!;
    }
    throw const io.StdoutException('unspecified mock value');
  }

  set terminalColumns(int value) => _terminalColumns = value;
  int? _terminalColumns;

  @override
  int get terminalLines {
    if (_terminalLines != null) {
      return _terminalLines!;
    }
    throw const io.StdoutException('unspecified mock value');
  }

  set terminalLines(int value) => _terminalLines = value;
  int? _terminalLines;
}

/// A Stdio that collects stdout and supports simulated stdin.
class FakeStdio extends Stdio {
  FakeStdio({this.stdinHasTerminal = false});

  final _stdout = MemoryStdout()..terminalColumns = 80;
  final _stderr = MemoryIOSink();
  final _stdin = FakeStdin();

  @override
  MemoryStdout get stdout => _stdout;

  @override
  MemoryIOSink get stderr => _stderr;

  @override
  FakeStdin get stdin => _stdin;

  void simulateStdin(String line) {
    _stdin.controller.add(utf8.encode('$line\n'));
  }

  @override
  bool hasTerminal = false;

  @override
  bool stdinHasTerminal;

  List<String> get writtenToStdout => _stdout.writes.map<String>(_stdout.encoding.decode).toList();
  List<String> get writtenToStderr => _stderr.writes.map<String>(_stderr.encoding.decode).toList();
}

class FakeStdin extends Fake implements Stdin {
  final controller = StreamController<List<int>>();

  void Function(bool mode)? echoModeCallback;

  var _echoMode = true;

  @override
  bool get echoMode => _echoMode;

  @override
  set echoMode(bool mode) {
    _echoMode = mode;
    if (echoModeCallback != null) {
      echoModeCallback!(mode);
    }
  }

  @override
  bool lineMode = true;

  @override
  bool hasTerminal = false;

  @override
  Stream<S> transform<S>(StreamTransformer<List<int>, S> transformer) {
    return controller.stream.transform(transformer);
  }

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return controller.stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

class FakePlistParser implements PlistParser {
  FakePlistParser([Map<String, Object>? underlyingValues])
    : _underlyingValues = underlyingValues ?? <String, Object>{};

  final Map<String, Object> _underlyingValues;

  void setProperty(String key, Object value) {
    _underlyingValues[key] = value;
  }

  @override
  String? plistXmlContent(String plistFilePath) => throw UnimplementedError();

  @override
  String? plistJsonContent(String filePath, {bool sorted = false}) {
    throw UnimplementedError();
  }

  @override
  Map<String, Object> parseFile(String plistFilePath) {
    return _underlyingValues;
  }

  @override
  T? getValueFromFile<T>(String plistFilePath, String key) {
    return _underlyingValues[key] as T?;
  }

  @override
  bool replaceKey(String plistFilePath, {required String key, String? value}) {
    if (value == null) {
      _underlyingValues.remove(key);
      return true;
    }
    setProperty(key, value);
    return true;
  }

  @override
  bool insertKeyWithJson(String plistFilePath, {required String key, required String json}) {
    return false;
  }
}

class FakeBotDetector implements BotDetector {
  const FakeBotDetector(bool isRunningOnBot) : _isRunningOnBot = isRunningOnBot;

  @override
  bool get isRunningOnBot => _isRunningOnBot;

  final bool _isRunningOnBot;
}

class FakeFlutterVersion implements FlutterVersion {
  FakeFlutterVersion({
    this.branch = 'master',
    this.dartSdkVersion = '12',
    this.devToolsVersion = '2.8.0',
    this.engineRevision = 'abcdefghijklmnopqrstuvwxyz',
    this.engineRevisionShort = 'abcde',
    this.engineAge = '0 hours ago',
    this.engineCommitDate = '12/01/01',
    this.repositoryUrl = 'https://github.com/flutter/flutter.git',
    this.frameworkVersion = '0.0.0',
    this.frameworkRevision = '11111111111111111111',
    this.frameworkRevisionShort = '11111',
    this.frameworkAge = '0 hours ago',
    this.frameworkCommitDate = '12/01/01',
    this.gitTagVersion = const GitTagVersion.unknown(),
    this.flutterRoot = '/path/to/flutter',
    this.nextFlutterVersion,
    this.engineBuildDate = '12/01/02',
    this.engineContentHash = 'cccccccccccccccccccccccccccccccccccccccc',
  });

  final String branch;

  bool get didFetchTagsAndUpdate => _didFetchTagsAndUpdate;
  var _didFetchTagsAndUpdate = false;

  bool get didEnsureVersionFile => _didEnsureVersionFile;
  var _didEnsureVersionFile = false;

  bool get didDeleteVersionFile => _didDeleteVersionFile;
  var _didDeleteVersionFile = false;

  /// Will be returned by [fetchTagsAndGetVersion] if not null.
  final FlutterVersion? nextFlutterVersion;

  @override
  FlutterVersion fetchTagsAndGetVersion({SystemClock clock = const SystemClock()}) {
    _didFetchTagsAndUpdate = true;
    return nextFlutterVersion ?? this;
  }

  bool get didCheckFlutterVersionFreshness => _didCheckFlutterVersionFreshness;
  var _didCheckFlutterVersionFreshness = false;

  @override
  String get channel {
    if (kOfficialChannels.contains(branch) || kObsoleteBranches.containsKey(branch)) {
      return branch;
    }
    return kUserBranch;
  }

  @override
  final String flutterRoot;

  @override
  final String devToolsVersion;

  @override
  final String dartSdkVersion;

  @override
  final String engineRevision;

  @override
  final String engineRevisionShort;

  @override
  final String? engineCommitDate;

  @override
  final String engineAge;

  @override
  final String? repositoryUrl;

  @override
  final String frameworkVersion;

  @override
  final String frameworkRevision;

  @override
  final String frameworkRevisionShort;

  @override
  final String frameworkAge;

  @override
  final String frameworkCommitDate;

  @override
  final GitTagVersion gitTagVersion;

  @override
  FileSystem get fs => throw UnimplementedError('FakeFlutterVersion.fs is not implemented');

  @override
  Future<void> checkFlutterVersionFreshness() async {
    _didCheckFlutterVersionFreshness = true;
  }

  @override
  Future<void> ensureVersionFile() async {
    _didEnsureVersionFile = true;
  }

  @override
  void deleteVersionFile() {
    _didDeleteVersionFile = true;
  }

  @override
  String getBranchName({bool redactUnknownBranches = false}) {
    if (!redactUnknownBranches ||
        kOfficialChannels.contains(branch) ||
        kObsoleteBranches.containsKey(branch)) {
      return branch;
    }
    return kUserBranch;
  }

  @override
  String getVersionString({bool redactUnknownBranches = false}) {
    return '${getBranchName(redactUnknownBranches: redactUnknownBranches)}/$frameworkRevision';
  }

  @override
  Map<String, Object> toJson() {
    return <String, Object>{};
  }

  @override
  final String? engineBuildDate;

  @override
  final String? engineContentHash;
}

// A test implementation of [FeatureFlags] that allows enabling without reading
// config. If not otherwise specified, all values default to false.
class TestFeatureFlags implements FeatureFlags {
  TestFeatureFlags({
    this.isLinuxEnabled = false,
    this.isMacOSEnabled = false,
    this.isWebEnabled = false,
    this.isWindowsEnabled = false,
    this.isAndroidEnabled = true,
    this.isIOSEnabled = true,
    this.isFuchsiaEnabled = false,
    this.areCustomDevicesEnabled = false,
    this.isCliAnimationEnabled = true,
    this.isNativeAssetsEnabled = false,
    this.isDartDataAssetsEnabled = false,
    this.isRecordUseEnabled = false,
    this.isSwiftPackageManagerEnabled = false,
    this.isOmitLegacyVersionFileEnabled = false,
    this.isWindowingEnabled = false,
    this.isLLDBDebuggingEnabled = false,
    this.isUISceneMigrationEnabled = false,
    this.isRiscv64SupportEnabled = false,
    this.isMacOSArm64OnlyEnabled = false,
    bool? isHcppEnabled,
    this.explicitHcppEnabled,
    this.isToolExtensionsEnabled = false,
  }) : isHcppEnabled = isHcppEnabled ?? explicitHcppEnabled ?? false;

  @override
  final bool isLinuxEnabled;

  @override
  final bool isMacOSEnabled;

  @override
  final bool isWebEnabled;

  @override
  final bool isWindowsEnabled;

  @override
  final bool isAndroidEnabled;

  @override
  final bool isIOSEnabled;

  @override
  final bool isFuchsiaEnabled;

  @override
  final bool areCustomDevicesEnabled;

  @override
  final bool isCliAnimationEnabled;

  @override
  final bool isNativeAssetsEnabled;

  @override
  final bool isDartDataAssetsEnabled;

  @override
  final bool isRecordUseEnabled;

  @override
  final bool isSwiftPackageManagerEnabled;

  @override
  final bool isOmitLegacyVersionFileEnabled;

  @override
  final bool isWindowingEnabled;

  @override
  final bool isLLDBDebuggingEnabled;

  @override
  final bool isUISceneMigrationEnabled;

  @override
  final bool isRiscv64SupportEnabled;

  @override
  final bool isMacOSArm64OnlyEnabled;

  @override
  final bool isHcppEnabled;

  final bool? explicitHcppEnabled;

  @override
  final bool isToolExtensionsEnabled;

  @override
  bool? explicitSetting(Feature feature) {
    return switch (feature) {
      hcpp => explicitHcppEnabled,
      _ => null,
    };
  }

  @override
  bool isEnabled(Feature feature) {
    return switch (feature) {
      flutterWebFeature => isWebEnabled,
      flutterLinuxDesktopFeature => isLinuxEnabled,
      flutterMacOSDesktopFeature => isMacOSEnabled,
      flutterWindowsDesktopFeature => isWindowsEnabled,
      flutterAndroidFeature => isAndroidEnabled,
      flutterIOSFeature => isIOSEnabled,
      flutterFuchsiaFeature => isFuchsiaEnabled,
      flutterCustomDevicesFeature => areCustomDevicesEnabled,
      cliAnimation => isCliAnimationEnabled,
      nativeAssets => isNativeAssetsEnabled,
      swiftPackageManager => isSwiftPackageManagerEnabled,
      omitLegacyVersionFile => isOmitLegacyVersionFileEnabled,
      windowingFeature => isWindowingEnabled,
      lldbDebugging => isLLDBDebuggingEnabled,
      uiSceneMigration => isUISceneMigrationEnabled,
      riscv64 => isRiscv64SupportEnabled,
      macOSArm64Only => isMacOSArm64OnlyEnabled,
      recordUse => isRecordUseEnabled,
      hcpp => isHcppEnabled,
      toolExtensionsFeature => isToolExtensionsEnabled,
      _ => false,
    };
  }

  @override
  List<Feature> get allFeatures => const <Feature>[
    flutterWebFeature,
    flutterLinuxDesktopFeature,
    flutterMacOSDesktopFeature,
    flutterWindowsDesktopFeature,
    flutterAndroidFeature,
    flutterIOSFeature,
    flutterFuchsiaFeature,
    flutterCustomDevicesFeature,
    cliAnimation,
    dartDataAssets,
    nativeAssets,
    recordUse,
    swiftPackageManager,
    omitLegacyVersionFile,
    windowingFeature,
    lldbDebugging,
    uiSceneMigration,
    riscv64,
    macOSArm64Only,
    hcpp,
    toolExtensionsFeature,
  ];

  @override
  Iterable<Feature> get allConfigurableFeatures {
    return allFeatures.where((Feature feature) => feature.configSetting != null);
  }

  @override
  Iterable<Feature> get allEnabledFeatures {
    return allFeatures.where(isEnabled);
  }
}

class FakeOperatingSystemUtils extends Fake implements OperatingSystemUtils {
  FakeOperatingSystemUtils({this.hostPlatform = HostPlatform.linux_x64});

  final chmods = <List<String>>[];

  @override
  void makeExecutable(File file) {}

  @override
  HostPlatform? hostPlatformOverride;

  @override
  HostPlatform hostPlatform = HostPlatform.linux_x64;

  @override
  void chmod(FileSystemEntity entity, String mode) {
    chmods.add(<String>[entity.path, mode]);
  }

  @override
  File? which(String execName) => null;

  @override
  List<File> whichAll(String execName) => <File>[];

  @override
  int? getDirectorySize(Directory directory) => 10000000; // 10 MB / 9.5 MiB

  @override
  void unzip(File file, Directory targetDirectory) {}

  @override
  void unpack(File gzippedTarFile, Directory targetDirectory) {}

  @override
  Stream<List<int>> gzipLevel1Stream(Stream<List<int>> stream) => stream;

  @override
  String get name => 'fake OS name and version';

  @override
  String get pathVarSeparator => ';';

  @override
  Future<int> findFreePort({bool ipv6 = false}) async => 12345;
}

class FakeStopwatch implements Stopwatch {
  @override
  bool get isRunning => _isRunning;
  var _isRunning = false;

  @override
  void start() => _isRunning = true;

  @override
  void stop() => _isRunning = false;

  @override
  Duration elapsed = Duration.zero;

  @override
  int get elapsedMicroseconds => elapsed.inMicroseconds;

  @override
  int get elapsedMilliseconds => elapsed.inMilliseconds;

  @override
  int get elapsedTicks => elapsed.inMilliseconds;

  @override
  int get frequency => 1000;

  @override
  void reset() {
    _isRunning = false;
    elapsed = Duration.zero;
  }

  @override
  String toString() => '$runtimeType $elapsed $isRunning';
}

class FakeStopwatchFactory implements StopwatchFactory {
  FakeStopwatchFactory({Stopwatch? stopwatch, Map<String, Stopwatch>? stopwatches})
    : stopwatches = <String, Stopwatch>{...?stopwatches, '': ?stopwatch};

  Map<String, Stopwatch> stopwatches;

  @override
  Stopwatch createStopwatch([String name = '']) {
    return stopwatches[name] ?? FakeStopwatch();
  }
}

class FakeFlutterProjectFactory implements FlutterProjectFactory {
  @override
  FlutterProject fromDirectory(Directory directory) {
    return FlutterProject.fromDirectoryTest(directory);
  }

  @override
  Map<String, FlutterProject> get projects => throw UnimplementedError();

  @override
  void invalidate(Directory directory) {}
}

class FakeAndroidSdk extends Fake implements AndroidSdk {
  @override
  late bool platformToolsAvailable;

  @override
  late bool licensesAvailable;

  @override
  AndroidSdkVersion? latestVersion;
}

class FakeAndroidStudio extends Fake implements AndroidStudio {
  @override
  String get javaPath => 'java';
}

class FakeJava extends Fake implements Java {
  FakeJava({
    this.javaHome = '/android-studio/jbr',
    this.javaSource = JavaSource.androidStudio,
    String binary = '/android-studio/jbr/bin/java',
    Version? version,
    this._canRun = true,
  }) : binaryPath = binary,
       version = version ?? const Version.withText(19, 0, 2, 'openjdk 19.0.2 2023-01-17'),
       _environment = <String, String>{
         Java.javaHomeEnvironmentVariable: ?javaHome,
         'PATH': '/android-studio/jbr/bin',
       };

  @override
  String? javaHome;

  @override
  String binaryPath;

  @override
  JavaSource javaSource;

  final Map<String, String> _environment;
  final bool _canRun;

  @override
  Map<String, String> get environment => _environment;

  @override
  Map<String, String> get gradleEnvironment => _environment;

  @override
  Version? version;

  @override
  bool canRun() {
    return _canRun;
  }
}

class FakeDartDevelopmentServiceLauncher extends Fake implements DartDevelopmentServiceLauncher {
  FakeDartDevelopmentServiceLauncher({required this.uri, this.devToolsUri, this.dtdUri});

  @override
  final Uri uri;

  @override
  final Uri? devToolsUri;

  @override
  final Uri? dtdUri;

  @override
  Future<void> get done => _completer.future;

  @override
  Future<void> shutdown() async => _completer.complete();

  final _completer = Completer<void>();
}

class FakeDevtoolsLauncher extends Fake implements DevtoolsLauncher {
  FakeDevtoolsLauncher({this._serverAddress});

  @override
  Future<void> get processStart => _processStarted.future;

  final _processStarted = Completer<void>();

  @override
  Future<void> get ready => readyCompleter.future;

  Completer<void> readyCompleter = Completer<void>()..complete();

  @override
  DevToolsServerAddress? activeDevToolsServer;

  @override
  Uri? devToolsUrl;

  @override
  Uri? dtdUri;

  @override
  bool printDtdUri = false;

  final DevToolsServerAddress? _serverAddress;

  @override
  Future<DevToolsServerAddress?> serve() async => _serverAddress;

  @override
  Future<void> launch(Uri vmServiceUri, {List<String>? additionalArguments}) {
    _processStarted.complete();
    return Completer<void>().future;
  }

  bool closed = false;

  @override
  Future<void> close() async {
    closed = true;
  }
}

/// A fake [Logger] that throws the [Invocation] for any method call.
class FakeLogger implements Logger {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw invocation; // ignore: only_throw_errors
}

class ClosedStdinController extends Fake implements StreamSink<List<int>> {
  @override
  Future<Object?> addStream(Stream<List<int>> stream) async =>
      throw const SocketException('Bad pipe');

  @override
  Future<Object?> close() async {
    return null;
  }
}

class FakeConfig extends Fake implements Config {
  FakeConfig([Map<String, Object?>? values, this.configPath = '/.flutter_settings'])
    : _values = values ?? <String, Object?>{};
  final Map<String, Object?> _values;

  @override
  final String configPath;

  @override
  Object? getValue(String key) => _values[key];

  @override
  void setValue(String key, Object value) {
    _values[key] = value;
  }

  @override
  void removeValue(String key) {
    _values.remove(key);
  }

  @override
  bool containsKey(String key) => _values.containsKey(key);

  @override
  Iterable<String> get keys => _values.keys;
}

class FakeFileSystemUtils extends Fake implements FileSystemUtils {}

class FakeTerminal extends Fake implements AnsiTerminal {
  FakeTerminal({this.stdinHasTerminal = false});

  @override
  bool stdinHasTerminal;

  @override
  bool usesTerminalUi = false;

  @override
  String get successMark => '✓';
  @override
  String get warningMark => '!';

  @override
  String bolden(String message) => message;

  @override
  String clearScreen() => '';

  @override
  String color(String message, TerminalColor color) => message;
}

class FakeProcessUtils extends Fake implements ProcessUtils {}

class FakeTemplateRenderer extends Fake implements TemplateRenderer {}

class FakeXcode extends Fake implements Xcode {
  FakeXcode({
    this.currentVersion,
    this.isDevicectlInstalled = true,
    this.isInstalled = true,
    this.isRecommendedVersionSatisfactory = true,
    this.isRequiredVersionSatisfactory = true,
  });

  @override
  Version? currentVersion;

  @override
  bool isDevicectlInstalled;

  @override
  bool isInstalled;

  @override
  bool isRecommendedVersionSatisfactory;

  @override
  bool isRequiredVersionSatisfactory;

  @override
  Future<List<String>> fetchDependenciesAndGenerateXcodebuildArgs(
    XcodeBasedProject xcodeProject,
    Directory buildDirectory, {
    bool skipPackageValidation = true,
  }) async => <String>[...xcrunCommand(), 'xcodebuild'];

  @override
  Future<String> sdkLocation(XcodeSdk sdk) async =>
      sdk == XcodeSdk.MacOSX ? '/fake/macos/sdk/path' : '/fake/sdk/path';

  @override
  List<String> xcrunCommand() => <String>['xcrun'];
}

class FakeArtifacts extends Fake implements Artifacts {
  FakeArtifacts({FileSystem? fileSystem, this.sdkPath})
    : _delegate = Artifacts.test(fileSystem: fileSystem);

  final Artifacts _delegate;
  final String? sdkPath;

  @override
  LocalEngineInfo? get localEngineInfo => _delegate.localEngineInfo;

  @override
  bool get usesLocalArtifacts => _delegate.usesLocalArtifacts;

  @override
  FileSystemEntity getHostArtifact(HostArtifact artifact) => _delegate.getHostArtifact(artifact);

  @override
  String getArtifactPath(
    Artifact artifact, {
    TargetPlatform? platform,
    BuildMode? mode,
    EnvironmentType? environmentType,
  }) {
    if (artifact == Artifact.engineDartSdkPath && sdkPath != null) {
      return sdkPath!;
    }
    return _delegate.getArtifactPath(
      artifact,
      platform: platform,
      mode: mode,
      environmentType: environmentType,
    );
  }

  @override
  String getEngineType(TargetPlatform platform, [BuildMode? mode]) =>
      _delegate.getEngineType(platform, mode);
}

class FakeCache extends Fake implements Cache {
  FakeCache({
    this.engineRevision = 'fake_engine_revision',
    FileSystem? fileSystem,
    this._flutterRoot,
    this.olderThanToolsStamp,
  }) : _fileSystem = fileSystem ?? MemoryFileSystem.test();

  final FileSystem _fileSystem;
  String? _flutterRoot;
  final bool? olderThanToolsStamp;

  @override
  String get flutterRoot => _flutterRoot ?? getFlutterRoot();

  @override
  set flutterRoot(String? value) => _flutterRoot = value;

  @override
  bool isOlderThanToolsStamp(FileSystemEntity entity) =>
      olderThanToolsStamp ?? !entity.existsSync();

  @override
  final String engineRevision;

  @override
  Future<void> lock() async {}

  @override
  void releaseLock() {}

  @override
  Future<void> updateAll(
    Set<DevelopmentArtifact> requiredArtifacts, {
    bool offline = false,
    bool force = false,
  }) async {}

  @override
  Directory getRoot() => _fileSystem.directory('/bin/cache');

  @override
  File getStampFileFor(String artifactName) => getRoot().childFile('$artifactName.stamp');

  @override
  Directory getCacheDir(String name, {bool shouldCreate = true}) =>
      _fileSystem.directory('/bin/cache/$name');

  @override
  Directory getCacheArtifacts() => getCacheDir('artifacts');

  @override
  Directory getArtifactDirectory(String name) =>
      _fileSystem.directory('/bin/cache/artifacts/$name');

  @override
  Directory getWebSdkDirectory() => _fileSystem.directory('/bin/cache/flutter_web_sdk');

  @override
  String get dartSdkBuild => '12345';

  @override
  MapEntry<String, String> get dyLdLibEntry =>
      const MapEntry<String, String>('DYLD_LIBRARY_PATH', 'fake_path');
}

class FakeGit extends Fake implements Git {}

class FakeGradleUtils extends Fake implements GradleUtils {}

class FakeCocoaPods extends Fake implements CocoaPods {
  @override
  void invalidatePodInstallOutput(XcodeBasedProject xcodeProject) {}

  @override
  Future<void> setupPodfile(XcodeBasedProject xcodeProject) async {}
}

class FakeCocoaPodsValidator extends Fake implements CocoaPodsValidator {}

class FakeIOSSimulatorUtils extends Fake implements IOSSimulatorUtils {}

class FakeIOSWorkflow extends Fake implements IOSWorkflow {
  @override
  bool get appliesToHostPlatform => false;
}

class FakeChromiumLauncher extends Fake implements ChromiumLauncher {
  @override
  bool canFindExecutable() => false;
}

class FakeWebWorkflow extends Fake implements WebWorkflow {
  @override
  bool get appliesToHostPlatform => false;
}

class FakeXCDevice extends Fake implements XCDevice {}

class FakeBuildSystem extends Fake implements BuildSystem {}

class FakeBuildTargets extends Fake implements BuildTargets {}

class FakeCrashReporter extends Fake implements CrashReporter {}

class FakeDoctor extends Fake implements Doctor {
  FakeDoctor({
    this.canLaunchAnything = true,
    this.canListAnything = true,
    this.canListEmulators = true,
  });

  final bool canListEmulators;

  @override
  final bool canLaunchAnything;

  @override
  final bool canListAnything;

  @override
  List<Workflow> get workflows => <Workflow>[FakeWorkflow(canListEmulators: canListEmulators)];

  @override
  List<DoctorValidator> get validators => const <DoctorValidator>[];
}

class FakeWorkflow extends Fake implements Workflow {
  FakeWorkflow({this.canListEmulators = true});

  @override
  final bool canListEmulators;
}

class FakeEmulatorManager extends Fake implements EmulatorManager {
  FakeEmulatorManager({
    this.availableCreatePlatforms = const <String>[],
    this.createResult,
    this.emulators = const <Emulator>[],
    this.extensionEmulatorSources = false,
  });

  final List<String> availableCreatePlatforms;
  final List<Emulator> emulators;
  final CreateEmulatorResult? createResult;
  bool extensionEmulatorSources;
  String? lastCreatedName;
  String? lastCreatedPlatform;

  @override
  Future<bool> hasExtensionEmulatorSources() async => extensionEmulatorSources;

  @override
  Future<List<String>> getAvailableCreatePlatforms() async => availableCreatePlatforms;

  @override
  Future<List<Emulator>> getAllAvailableEmulators() async => emulators;

  @override
  Future<List<Emulator>> getEmulatorsMatching(String id) async {
    return emulators
        .where(
          (Emulator e) =>
              e.id.toLowerCase().contains(id.toLowerCase()) ||
              e.name.toLowerCase().contains(id.toLowerCase()),
        )
        .toList();
  }

  @override
  Future<CreateEmulatorResult> createEmulator({
    String? name,
    String platform = EmulatorManager.androidPlatform,
  }) async {
    lastCreatedName = name;
    lastCreatedPlatform = platform;
    return createResult ?? CreateEmulatorResult('fake_emulator', success: true);
  }
}

class FakeExtensionManager extends Fake implements ExtensionManager {
  @override
  void disable() {}

  @override
  void enableMachineMode() {}

  @override
  Future<void> ensureInitialized({
    bool includeWorkspaceMembers = false,
    Set<String>? requiredServices,
    Directory? startDir,
  }) async {}

  @override
  List<ConfigurationExtension> get configurationExtensions => const <ConfigurationExtension>[];
}

class FakeExtensionArtifactManager extends Fake implements ExtensionArtifactManager {
  FakeExtensionArtifactManager({
    this.downloadedArtifacts = const <String, ResolvedExtensionArtifact>{},
    this.errorToThrow,
  });

  final Map<String, ResolvedExtensionArtifact> downloadedArtifacts;
  final Object? errorToThrow;
  bool ensureArtifactsDownloadedCalled = false;
  bool requestedFailOnError = false;
  bool requestedForce = false;
  Set<String>? requestedArtifactNames;
  Set<BuildMode>? requestedBuildModes;
  String? requestedExtensionName;
  Set<String>? requestedTargetPlatforms;

  @override
  Future<Map<String, ResolvedExtensionArtifact>> ensureArtifactsDownloaded({
    Set<String>? artifactNames,
    Set<BuildMode>? buildModes,
    String? extensionName,
    bool failOnError = false,
    bool force = false,
    Set<String>? targetPlatforms,
  }) async {
    ensureArtifactsDownloadedCalled = true;
    requestedArtifactNames = artifactNames;
    requestedBuildModes = buildModes;
    requestedExtensionName = extensionName;
    requestedFailOnError = failOnError;
    requestedForce = force;
    requestedTargetPlatforms = targetPlatforms;
    if (errorToThrow case final Object error) {
      Error.throwWithStackTrace(error, StackTrace.current);
    }
    return downloadedArtifacts;
  }
}

class _FakeAndroidBuilder extends Fake implements AndroidBuilder {}

class _FakeApplicationPackageFactory extends Fake implements ApplicationPackageFactory {}

class _FakeTemplateRenderer extends Fake implements TemplateRenderer {}

class FakeToolDependencies extends Fake implements ToolDependencies {
  FakeToolDependencies({
    this._analytics,
    this._androidBuilder,
    this._androidContext,
    this._androidSdkLocator,
    this._androidStudioLocator,
    this._androidWorkflow,
    this._appleContext,
    this._applicationPackageFactory,
    this._assetBundleFactory,
    this._buildSystem,
    this._buildTargets,
    this._crashReporter,
    this._deviceManager,
    this._devtoolsLauncher,
    this._doctor,
    this._emulatorManager,
    this.extensionArtifactManager,
    this._extensionBuildManager,
    this._extensionCleanManager,
    this._extensionManager,
    this._featureFlags,
    this.flutterHookRunner,
    this._javaLocator,
    this._macOSWorkflow,
    this._mdnsVmServiceDiscovery,
    this._pub,
    this._templateLocator,
    this._templateRenderer,
    this._toolContext,
    this._webContext,
    this._windowsWorkflow,
  });

  final Analytics? _analytics;
  final AndroidBuilder? _androidBuilder;
  final AndroidContext? _androidContext;
  final AndroidSdkLocator? _androidSdkLocator;
  final AndroidStudioLocator? _androidStudioLocator;
  final AndroidWorkflow? _androidWorkflow;
  final AppleContext? _appleContext;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final AssetBundleFactory? _assetBundleFactory;
  final BuildSystem? _buildSystem;
  final BuildTargets? _buildTargets;
  final CrashReporter? _crashReporter;
  final DeviceManager? _deviceManager;
  final DevtoolsLauncher? _devtoolsLauncher;
  final Doctor? _doctor;
  final EmulatorManager? _emulatorManager;
  final ExtensionBuildManager? _extensionBuildManager;
  final ExtensionCleanManager? _extensionCleanManager;
  final ExtensionManager? _extensionManager;
  final FeatureFlags? _featureFlags;
  final JavaLocator? _javaLocator;
  final MacOSWorkflow? _macOSWorkflow;
  final MDnsVmServiceDiscovery? _mdnsVmServiceDiscovery;
  final Pub? _pub;
  final TemplateLocator? _templateLocator;
  final TemplateRenderer? _templateRenderer;
  final ToolContext? _toolContext;
  final WebContext? _webContext;
  final WindowsWorkflow? _windowsWorkflow;

  @override
  Analytics get analytics => _analytics ?? const NoOpAnalytics();

  @override
  AndroidBuilder get androidBuilder => _androidBuilder ?? _FakeAndroidBuilder();

  @override
  AndroidContext get androidContext => _androidContext ?? FakeAndroidContext();

  @override
  late final AndroidSdkLocator androidSdkLocator =
      _androidSdkLocator ?? AndroidSdkLocator(() => androidContext.androidSdk);

  @override
  late final AndroidStudioLocator androidStudioLocator =
      _androidStudioLocator ?? AndroidStudioLocator(() => androidContext.androidStudio);

  @override
  late final AndroidWorkflow androidWorkflow =
      _androidWorkflow ??
      AndroidWorkflow(
        androidSdkBuilder: () => androidSdkLocator.androidSdk,
        featureFlags: featureFlags,
      );

  @override
  AppleContext get appleContext => _appleContext ?? FakeAppleContext();

  @override
  ApplicationPackageFactory get applicationPackageFactory =>
      _applicationPackageFactory ?? _FakeApplicationPackageFactory();

  @override
  late final AssetBundleFactory assetBundleFactory =
      _assetBundleFactory ?? _createDefaultAssetBundleFactory();

  AssetBundleFactory _createDefaultAssetBundleFactory() {
    final ToolContext(:Cache cache, :FileSystem fs, :Logger logger, :Platform platform) =
        toolContext;
    return AssetBundleFactory.defaultInstance(
      logger: logger,
      fileSystem: fs,
      flutterRoot: cache.flutterRoot,
      platform: platform,
    );
  }

  @override
  BuildSystem get buildSystem => _buildSystem ?? FakeBuildSystem();

  @override
  BuildTargets get buildTargets => _buildTargets ?? FakeBuildTargets();

  @override
  CrashReporter get crashReporter => _crashReporter ?? FakeCrashReporter();

  @override
  late final DeviceManager deviceManager = _deviceManager ?? FakeDeviceManager();

  @override
  late final DevtoolsLauncher devtoolsLauncher = _devtoolsLauncher ?? FakeDevtoolsLauncher();

  @override
  Doctor get doctor => _doctor ?? FakeDoctor();

  @override
  EmulatorManager get emulatorManager => _emulatorManager ?? FakeEmulatorManager();

  @override
  final ExtensionArtifactManager? extensionArtifactManager;

  @override
  late final ExtensionBuildManager extensionBuildManager =
      _extensionBuildManager ??
      ExtensionBuildManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        logger: _logger,
      );

  @override
  late final ExtensionCleanManager extensionCleanManager =
      _extensionCleanManager ??
      ExtensionCleanManager(
        extensionManager: extensionManager,
        featureFlags: featureFlags,
        logger: _logger,
      );

  @override
  late final ExtensionManager extensionManager = _extensionManager ?? FakeExtensionManager();

  @override
  FeatureFlags get featureFlags => _featureFlags ?? TestFeatureFlags();

  @override
  final FlutterHookRunner? flutterHookRunner;

  @override
  late final JavaLocator javaLocator = _javaLocator ?? JavaLocator(() => androidContext.java);

  @override
  late final MacOSWorkflow macOSWorkflow =
      _macOSWorkflow ?? MacOSWorkflow(featureFlags: featureFlags, platform: _platform);

  @override
  late final MDnsVmServiceDiscovery mdnsVmServiceDiscovery =
      _mdnsVmServiceDiscovery ??
      MDnsVmServiceDiscovery(analytics: analytics, logger: _logger, platform: _platform);

  @override
  late final Pub pub = _pub ?? const ThrowingPub();

  @override
  late final TemplateLocator templateLocator =
      _templateLocator ?? TemplateLocator(flutterRoot: _cache.flutterRoot);

  @override
  TemplateRenderer get templateRenderer => _templateRenderer ?? _FakeTemplateRenderer();

  @override
  late final ToolContext toolContext = _toolContext ?? FakeToolContext();

  @override
  late final WebContext webContext = _webContext ?? FakeWebContext();

  @override
  late final WindowsWorkflow windowsWorkflow =
      _windowsWorkflow ?? WindowsWorkflow(featureFlags: featureFlags, platform: _platform);

  @override
  Artifacts get artifacts => toolContext.artifacts;

  @override
  BotDetector get botDetector => toolContext.botDetector;

  @override
  Cache get cache => toolContext.cache;

  @override
  CocoaPods get cocoaPods => appleContext.cocoaPods;

  @override
  CocoaPodsValidator get cocoapodsValidator => appleContext.cocoapodsValidator;

  @override
  Config get config => toolContext.config;

  @override
  CustomDevicesConfig get customDevicesConfig => toolContext.customDevicesConfig;

  @override
  FileSystemUtils get fileSystemUtils => toolContext.fileSystemUtils;

  @override
  FlutterVersion get flutterVersion => toolContext.flutterVersion;

  @override
  FileSystem get fs => toolContext.fs;

  @override
  Git get git => toolContext.git;

  @override
  GradleUtils get gradleUtils => androidContext.gradleUtils;

  @override
  IOSSimulatorUtils get iosSimulatorUtils => appleContext.iosSimulatorUtils;

  @override
  IOSWorkflow get iosWorkflow => appleContext.iosWorkflow;

  @override
  LocalEngineLocator get localEngineLocator => toolContext.localEngineLocator;

  @override
  Logger get logger => toolContext.logger;

  @override
  TestCompilerNativeAssetsBuilder? get nativeAssetsBuilder => toolContext.nativeAssetsBuilder;

  @override
  OperatingSystemUtils get os => toolContext.os;

  @override
  OutputPreferences get outputPreferences => toolContext.outputPreferences;

  @override
  PersistentToolState get persistentToolState => toolContext.persistentToolState;

  @override
  Platform get platform => toolContext.platform;

  @override
  PlistParser get plistParser => appleContext.plistParser;

  @override
  PreRunValidator get preRunValidator => toolContext.preRunValidator;

  @override
  ProcessInfo get processInfo => toolContext.processInfo;

  @override
  ProcessManager get processManager => toolContext.processManager;

  @override
  ProcessUtils get processUtils => toolContext.processUtils;

  @override
  FlutterProjectFactory get projectFactory => toolContext.projectFactory;

  @override
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;

  @override
  Signals get signals => toolContext.signals;

  @override
  Stdio get stdio => toolContext.stdio;

  @override
  SystemClock get systemClock => toolContext.systemClock;

  @override
  AnsiTerminal get terminal => toolContext.terminal;

  @override
  UserMessages get userMessages => toolContext.userMessages;

  @override
  late final VisualStudio visualStudio = VisualStudio(toolContext: toolContext);

  @override
  XCDevice get xcdevice => appleContext.xcdevice;

  @override
  Xcode get xcode => appleContext.xcode;

  @override
  XcodeProjectInterpreter get xcodeProjectInterpreter => appleContext.xcodeProjectInterpreter;

  Cache get _cache => toolContext.cache;
  Logger get _logger => toolContext.logger;
  Platform get _platform => toolContext.platform;
}

class FakeToolContext extends Fake implements ToolContext {
  FakeToolContext({
    this._artifacts,
    this._botDetector,
    this._cache,
    this._config,
    this._customDevicesConfig,
    this._fileSystemUtils,
    this._flutterVersion,
    this._fs,
    this._git,
    this._localEngineLocator,
    this._logger,
    this._nativeAssetsBuilder,
    this._os,
    this._outputPreferences,
    this._persistentToolState,
    this._platform,
    this._preRunValidator,
    this._processInfo,
    this._processManager,
    this._processUtils,
    this._projectFactory,
    this._shutdownHooks,
    this._signals,
    this._stdio,
    this._systemClock,
    this._terminal,
    this._userMessages,
  });

  factory FakeToolContext.macosHost({
    required ProcessManager processManager,
    Cache? cache,
    Config? config,
    String? flutterRoot,
    FileSystem? fs,
    Logger? logger,
    Platform? platform,
  }) {
    final FileSystem fileSystem = fs ?? MemoryFileSystem.test();
    final Logger log = logger ?? BufferLogger.test();
    final Platform hostPlatform =
        platform ?? FakePlatform(operatingSystem: 'macos', environment: <String, String>{});
    return FakeToolContext(
      cache: cache ?? FakeCache(fileSystem: fileSystem, flutterRoot: flutterRoot),
      config: config ?? Config.test(),
      fs: fileSystem,
      logger: log,
      os: OperatingSystemUtils(
        fileSystem: fileSystem,
        logger: log,
        platform: hostPlatform,
        processManager: processManager,
      ),
      platform: hostPlatform,
      processManager: processManager,
    );
  }

  final Artifacts? _artifacts;
  final BotDetector? _botDetector;
  final Cache? _cache;
  final Config? _config;
  final CustomDevicesConfig? _customDevicesConfig;
  final FileSystemUtils? _fileSystemUtils;
  final FlutterVersion? _flutterVersion;
  final FileSystem? _fs;
  final Git? _git;
  final LocalEngineLocator? _localEngineLocator;
  final Logger? _logger;
  final TestCompilerNativeAssetsBuilder? _nativeAssetsBuilder;
  final OperatingSystemUtils? _os;
  final OutputPreferences? _outputPreferences;
  final PersistentToolState? _persistentToolState;
  final Platform? _platform;
  final PreRunValidator? _preRunValidator;
  final ProcessInfo? _processInfo;
  final ProcessManager? _processManager;
  final ProcessUtils? _processUtils;
  final FlutterProjectFactory? _projectFactory;
  final ShutdownHooks? _shutdownHooks;
  final Signals? _signals;
  final Stdio? _stdio;
  final SystemClock? _systemClock;
  final AnsiTerminal? _terminal;
  final UserMessages? _userMessages;

  @override
  late final Artifacts artifacts = switch (_artifacts) {
    final DeferredArtifacts deferredArtifacts => deferredArtifacts,
    final Artifacts providedArtifacts => DeferredArtifacts(providedArtifacts),
    null => DeferredArtifacts(FakeArtifacts(fileSystem: fs)),
  };

  @override
  late final BotDetector botDetector = _botDetector ?? const FakeBotDetector(false);

  @override
  late final Cache cache = _cache ?? FakeCache(fileSystem: fs);

  @override
  late final Config config = _config ?? FakeConfig();

  @override
  late final CustomDevicesConfig customDevicesConfig =
      _customDevicesConfig ??
      CustomDevicesConfig.test(cache: cache, fileSystem: fs, logger: logger, platform: platform);

  @override
  late final FlutterVersion flutterVersion = _flutterVersion ?? FakeFlutterVersion();

  @override
  late final FileSystem fs = _fs ?? MemoryFileSystem.test();

  @override
  late final Git git = _git ?? Git(currentPlatform: platform, runProcessWith: processUtils);

  @override
  late final LocalEngineLocator localEngineLocator =
      _localEngineLocator ??
      LocalEngineLocator(
        fileSystem: fs,
        flutterRoot: cache.flutterRoot,
        logger: logger,
        platform: platform,
        userMessages: userMessages,
      );

  @override
  late final Logger logger = _logger ?? BufferLogger.test();

  @override
  TestCompilerNativeAssetsBuilder? get nativeAssetsBuilder => _nativeAssetsBuilder;

  @override
  late final OperatingSystemUtils os = _os ?? FakeOperatingSystemUtils();

  @override
  late final OutputPreferences outputPreferences = _outputPreferences ?? OutputPreferences.test();

  @override
  late final PersistentToolState persistentToolState =
      _persistentToolState ??
      PersistentToolState.test(
        directory: fs.systemTempDirectory.createTempSync('persistent_tool_state'),
        logger: logger,
      );

  @override
  late final Platform platform = _platform ?? FakePlatform();

  @override
  late final PreRunValidator preRunValidator = _preRunValidator ?? const NoOpPreRunValidator();

  @override
  late final ProcessInfo processInfo = _processInfo ?? ProcessInfo.test(fs);

  @override
  late final ProcessManager processManager = _processManager ?? FakeProcessManager.any();

  @override
  late final ProcessUtils processUtils =
      _processUtils ?? ProcessUtils(processManager: processManager, logger: logger);

  @override
  late final FlutterProjectFactory projectFactory =
      _projectFactory ??
      FlutterProjectFactory(
        config: config,
        featureFlags: TestFeatureFlags(),
        fileSystem: fs,
        logger: logger,
        plistParser: FakePlistParser(),
        xcode: FakeXcode(),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      );

  @override
  late final ShutdownHooks shutdownHooks = _shutdownHooks ?? ShutdownHooks();

  @override
  late final Signals signals = _signals ?? Signals.test();

  @override
  late final Stdio stdio = _stdio ?? FakeStdio();

  @override
  late final SystemClock systemClock = _systemClock ?? const SystemClock();

  @override
  late final AnsiTerminal terminal = _terminal ?? AnsiTerminal(stdio: stdio, platform: platform);

  @override
  late final UserMessages userMessages = _userMessages ?? UserMessages();

  @override
  late final FileSystemUtils fileSystemUtils =
      _fileSystemUtils ?? FileSystemUtils(fileSystem: fs, platform: platform);
}

class FakeDeviceManager implements DeviceManager {
  List<Device> attachedDevices = <Device>[];
  List<Device> wirelessDevices = <Device>[];

  String? _specifiedDeviceId;

  @override
  String? get specifiedDeviceId {
    if (_specifiedDeviceId == null || _specifiedDeviceId == 'all') {
      return null;
    }
    return _specifiedDeviceId;
  }

  @override
  void stopExtendedWirelessDeviceDiscoverers() {}

  @override
  set specifiedDeviceId(String? id) {
    _specifiedDeviceId = id;
  }

  @override
  bool get hasSpecifiedDeviceId => specifiedDeviceId != null;

  @override
  bool get hasSpecifiedAllDevices {
    return _specifiedDeviceId != null && _specifiedDeviceId == 'all';
  }

  @override
  Future<List<Device>> getAllDevices({DeviceDiscoveryFilter? filter}) async =>
      filteredDevices(filter);

  @override
  Future<List<Device>> refreshAllDevices({
    Duration? timeout,
    DeviceDiscoveryFilter? filter,
  }) async => filteredDevices(filter);

  @override
  Future<List<Device>> refreshExtendedWirelessDeviceDiscoverers({
    Duration? timeout,
    DeviceDiscoveryFilter? filter,
  }) async => filteredDevices(filter);

  @override
  Future<List<Device>> getDevicesById(
    String deviceId, {
    DeviceDiscoveryFilter? filter,
    bool waitForDeviceToConnect = false,
  }) async {
    return filteredDevices(filter).where((Device device) {
      return device.id == deviceId || device.id.startsWith(deviceId);
    }).toList();
  }

  @override
  Future<List<Device>> getDevices({
    DeviceDiscoveryFilter? filter,
    bool waitForDeviceToConnect = false,
  }) {
    return hasSpecifiedDeviceId
        ? getDevicesById(specifiedDeviceId!, filter: filter)
        : getAllDevices(filter: filter);
  }

  void addAttachedDevice(Device device) => attachedDevices.add(device);
  void addWirelessDevice(Device device) => wirelessDevices.add(device);

  @override
  bool get canListAnything => true;

  @override
  Future<List<String>> getDeviceDiagnostics() async => <String>[];

  @override
  List<DeviceDiscovery> get deviceDiscoverers => <DeviceDiscovery>[];

  @override
  DeviceDiscoverySupportFilter deviceSupportFilter({
    bool includeDevicesUnsupportedByProject = false,
    FlutterProject? flutterProject,
  }) {
    return TestDeviceDiscoverySupportFilter();
  }

  @override
  Device? getSingleEphemeralDevice(List<Device> devices) => null;

  List<Device> filteredDevices(DeviceDiscoveryFilter? filter) {
    return switch (filter?.deviceConnectionInterface) {
      DeviceConnectionInterface.attached => attachedDevices,
      DeviceConnectionInterface.wireless => wirelessDevices,
      null => attachedDevices + wirelessDevices,
    };
  }
}

class TestDeviceDiscoverySupportFilter extends Fake implements DeviceDiscoverySupportFilter {
  TestDeviceDiscoverySupportFilter();
}

class FakeAndroidLicenseValidator extends Fake implements AndroidLicenseValidator {
  @override
  Future<LicensesAccepted> get licensesAccepted async => LicensesAccepted.all;
}

class NoopIOSSimulatorUtils implements IOSSimulatorUtils {
  const NoopIOSSimulatorUtils();

  @override
  Future<List<IOSSimulator>> getAttachedDevices() async => <IOSSimulator>[];

  @override
  Future<List<IOSSimulatorRuntime>> getAvailableIOSRuntimes() async => <IOSSimulatorRuntime>[];
}

class FakeXcodeProjectInterpreter implements XcodeProjectInterpreter {
  FakeXcodeProjectInterpreter({
    this._isInstalled = true,
    this._versionText = 'Xcode 15',
    this._version = const Version.withText(15, 0, 0, '15.0.0'),
    this._build = '15A240D',
  });

  final bool _isInstalled;
  final String? _versionText;
  final Version? _version;
  final String? _build;

  @override
  bool get isInstalled => _isInstalled;

  @override
  String? get versionText => _versionText;

  @override
  Version? get version => _version;

  @override
  String? get build => _build;

  @override
  Future<Map<String, String>> getBuildSettings(
    XcodeBasedProject xcodeProject, {
    required XcodeProjectBuildContext buildContext,
    Duration timeout = const Duration(minutes: 1),
  }) async {
    return <String, String>{};
  }

  @override
  Future<String> pluginsBuildSettingsOutput(
    Directory podXcodeProject, {
    Duration timeout = const Duration(minutes: 1),
  }) async {
    return '';
  }

  @override
  Future<void> cleanWorkspace(
    XcodeBasedProject xcodeProject,
    String workspacePath,
    String scheme, {
    required Directory buildDirectory,
    bool verbose = false,
  }) async {}

  @override
  Future<XcodeProjectInfo?> getInfo(
    XcodeBasedProject xcodeProject, {
    String? projectFilename,
    required Directory buildDirectory,
  }) async {
    return XcodeProjectInfo(<String>['Runner'], <String>['Debug', 'Release'], <String>[
      'Runner',
    ], BufferLogger.test());
  }

  @override
  List<String> xcrunCommand() => <String>['xcrun'];

  @override
  Future<void> prefetchSwiftPackagesForProject(
    XcodeBasedProject xcodeProject, {
    required Directory buildDirectory,
  }) async {}

  @override
  Future<List<String>> fetchDependenciesAndGenerateXcodebuildArgs(
    XcodeBasedProject xcodeProject,
    Directory buildDirectory, {
    bool skipPackageValidation = true,
  }) async {
    return <String>['xcrun', 'xcodebuild'];
  }

  @override
  String swiftPackageCachePath(Directory buildDirectory) {
    return '';
  }
}

/// Prevent test crashes from being reported to the crash backend.
class NoopCrashReporter implements CrashReporter {
  const NoopCrashReporter();

  @override
  Future<void> informUser(CrashDetails details, File crashFile) async {}
}

class LocalFileSystemBlockingSetCurrentDirectory extends LocalFileSystem {
  // Use [FakeSignals] so developers running the test suite can kill the test
  // runner.
  LocalFileSystemBlockingSetCurrentDirectory() : super.test(signals: FakeSignals());

  @override
  set currentDirectory(Object? value) {
    throw Exception(
      'FileSystem.currentDirectory should not be set on the local file system during '
      'tests as this can cause race conditions with concurrent tests. '
      'Consider using a MemoryFileSystem for testing if possible or refactor '
      'code to not require setting FileSystem.currentDirectory.',
    );
  }
}

class FakeSignals implements Signals {
  @override
  Object addHandler(ProcessSignal signal, SignalHandler handler) {
    return const Object();
  }

  @override
  Future<bool> removeHandler(ProcessSignal signal, Object token) async {
    return true;
  }

  @override
  Stream<Object> get errors => const Stream<Object>.empty();
}

class FakeAndroidContext extends Fake implements AndroidContext {
  FakeAndroidContext({
    this._androidSdk,
    this._androidStudio,
    this._gradleUtils,
    this._java,
    this._javaBuilder,
  });

  final AndroidSdk? _androidSdk;
  final AndroidStudio? _androidStudio;
  final GradleUtils? _gradleUtils;
  final Java? _java;
  final Java? Function()? _javaBuilder;

  @override
  AndroidSdk? get androidSdk => _androidSdk;

  @override
  AndroidStudio? get androidStudio => _androidStudio;

  @override
  late final GradleUtils gradleUtils = _gradleUtils ?? FakeGradleUtils();

  @override
  Java? get java => _javaBuilder != null ? _javaBuilder() : _java;
}

class FakeAppleContext extends Fake implements AppleContext {
  FakeAppleContext({
    this._cocoaPods,
    this._cocoapodsValidator,
    this._iosSimulatorUtils,
    this._iosWorkflow,
    this._plistParser,
    this._xcdevice,
    this._xcode,
    this._xcodeProjectInterpreter,
  });

  final CocoaPods? _cocoaPods;
  final CocoaPodsValidator? _cocoapodsValidator;
  final IOSSimulatorUtils? _iosSimulatorUtils;
  final IOSWorkflow? _iosWorkflow;
  final PlistParser? _plistParser;
  final XCDevice? _xcdevice;
  final Xcode? _xcode;
  final XcodeProjectInterpreter? _xcodeProjectInterpreter;

  @override
  late final CocoaPods cocoaPods = _cocoaPods ?? FakeCocoaPods();

  @override
  late final CocoaPodsValidator cocoapodsValidator =
      _cocoapodsValidator ?? FakeCocoaPodsValidator();

  @override
  late final IOSSimulatorUtils iosSimulatorUtils = _iosSimulatorUtils ?? FakeIOSSimulatorUtils();

  @override
  late final IOSWorkflow iosWorkflow = _iosWorkflow ?? FakeIOSWorkflow();

  @override
  late final PlistParser plistParser = _plistParser ?? FakePlistParser();

  @override
  late final XCDevice xcdevice = _xcdevice ?? FakeXCDevice();

  @override
  late final Xcode xcode = _xcode ?? FakeXcode();

  @override
  late final XcodeProjectInterpreter xcodeProjectInterpreter =
      _xcodeProjectInterpreter ?? FakeXcodeProjectInterpreter();
}

class FakeWebContext extends Fake implements WebContext {
  FakeWebContext({this._chromiumLauncher, this.webFlutterDeviceBuilder, this._webWorkflow});

  final ChromiumLauncher? _chromiumLauncher;
  final WebWorkflow? _webWorkflow;

  @override
  late final ChromiumLauncher chromiumLauncher = _chromiumLauncher ?? FakeChromiumLauncher();

  @override
  final WebFlutterDeviceBuilder? webFlutterDeviceBuilder;

  @override
  late final WebWorkflow webWorkflow = _webWorkflow ?? FakeWebWorkflow();
}

mixin DefaultCreateFlutterDevice on Fake {
  Future<FlutterDevice> createFlutterDevice({
    required BuildInfo buildInfo,
    required FlutterDeviceFactoryContext context,
    required FlutterProject flutterProject,
    DebuggingOptions? debuggingOptions,
    Map<String, Object?> platformArgs = const <String, Object?>{},
    ResidentCompilerFactory residentCompilerFactory = const ResidentCompilerFactory(),
    TargetModel? targetModelOverride,
    UrlTunneller? urlTunneller,
    String? userIdentifier,
  }) => FlutterDevice.createDefault(
    this as Device,
    buildInfo: buildInfo,
    context: context,
    residentCompilerFactory: residentCompilerFactory,
    targetModelOverride: targetModelOverride,
    userIdentifier: userIdentifier,
  );
}
