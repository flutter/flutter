// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_core/json.dart';
import 'package:json_rpc_2/json_rpc_2.dart';

import 'protocol_base/service.dart';

/// The service responsible for providing custom artifact dependencies to
/// `flutter precache` and build/run commands.
abstract base class ArtifactService extends ToolExtensionService {
  /// Service namespace identifier for artifacts.
  static const String serviceNamespace = 'artifact';

  static const String _listRequiredArtifactsRpcMethod = 'listRequiredArtifacts';

  /// RPC method identifier to query contributed artifact dependencies.
  static const String listRequiredArtifactsMethod =
      '$serviceNamespace.$_listRequiredArtifactsRpcMethod';

  /// RPC parameter key for the active Flutter SDK's content-aware engine hash
  /// (`Cache.engineRevision`, matching `engineContentHash` in
  /// `flutter --version --machine`).
  static const String engineVersionParam = 'engineVersion';

  /// RPC parameter key for the optional engine Git commit SHA
  /// (`FlutterVersion.engineRevision`, matching `engineRevision` in
  /// `flutter --version --machine`).
  static const String engineGitRevisionParam = 'engineGitRevision';

  /// RPC parameter key for the host platform.
  static const String hostPlatformParam = 'hostPlatform';

  /// RPC parameter key for the optional target platforms filter.
  static const String targetPlatformsParam = 'targetPlatforms';

  /// RPC parameter key for the optional build modes filter.
  static const String buildModesParam = 'buildModes';

  @override
  String get namespace => serviceNamespace;

  /// Returns the list of [ArtifactDependency] objects required by this
  /// extension for the given [engineVersion], optional [engineGitRevision],
  /// [hostPlatform], optional [targetPlatforms], and optional [buildModes].
  ///
  /// The Flutter tool is responsible for downloading, verifying (`sha256`), and
  /// caching each returned [ArtifactDependency] on the host; extensions only
  /// declare the required artifact descriptors.
  ///
  /// [engineVersion] is the active SDK's content-aware engine hash
  /// (`Cache.engineRevision`, corresponding to `engineContentHash` in
  /// `flutter --version --machine`), or `'unknown'` when unavailable.
  ///
  /// [engineGitRevision] is the engine Git commit SHA
  /// (`FlutterVersion.engineRevision`, corresponding to `engineRevision` in
  /// `flutter --version --machine`), or `null` when unavailable (for example,
  /// on older hosts or environments without engine stamp metadata). Embedders
  /// that tag release archives by Git commit SHA can fall back via
  /// `engineGitRevision ?? engineVersion`.
  ///
  /// [targetPlatforms] contains [String] identifiers rather than `TargetPlatform`
  /// values so extensions can match custom out-of-tree embedder identifiers
  /// (e.g. `'tizen-arm64'`) as well as built-in platform names or OS prefixes
  /// (e.g. `'linux'`). When `null`, artifacts for all target platforms supported
  /// on [hostPlatform] should be returned.
  ///
  /// [buildModes] filters returned artifacts to the specified [BuildMode]s
  /// (for example, `{BuildMode.release}` during `flutter build --release`).
  /// When `null`, artifacts for all build modes should be returned.
  Future<List<ArtifactDependency>> listRequiredArtifacts({
    required String engineVersion,
    required HostPlatform hostPlatform,
    Set<String>? targetPlatforms,
    Set<BuildMode>? buildModes,
    String? engineGitRevision,
  });

  /// Initializes the service by registering RPC methods with the extension provider.
  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    return <String, ExtensionRpcHandler>{
      _listRequiredArtifactsRpcMethod: _listRequiredArtifactsRpc,
    };
  }

  /// Shuts down the service and cleans up any resources.
  @override
  Future<void> shutdown() async {}

  Future<List<Map<String, Object?>>> _listRequiredArtifactsRpc(Map<String, Object?> params) async {
    final String engineVersion;
    final String? engineGitRevision;
    final HostPlatform hostPlatform;
    final Set<String>? targetPlatforms;
    final Set<BuildMode>? buildModes;
    try {
      engineVersion = params.requiredField<String>(engineVersionParam);
      if (engineVersion.trim().isEmpty) {
        throw const FormatException('Missing or empty engineVersion');
      }
      final String? rawGitRevision = params.nullableField<String>(engineGitRevisionParam);
      if (rawGitRevision != null && rawGitRevision.trim().isEmpty) {
        throw const FormatException('Empty engineGitRevision');
      }
      engineGitRevision = rawGitRevision;
      final String hp = params.requiredField<String>(hostPlatformParam);
      hostPlatform = HostPlatform.fromName(hp);
      targetPlatforms = params[targetPlatformsParam] != null
          ? params.stringIterable(targetPlatformsParam).toSet()
          : null;
      buildModes = params[buildModesParam] != null
          ? <BuildMode>{
              for (final String mode in params.stringIterable(buildModesParam))
                _parseBuildMode(mode),
            }
          : null;
    } on FormatException catch (e) {
      throw RpcException.invalidParams(e.message);
    }
    final List<ArtifactDependency> deps = await listRequiredArtifacts(
      engineVersion: engineVersion,
      hostPlatform: hostPlatform,
      targetPlatforms: targetPlatforms,
      buildModes: buildModes,
      engineGitRevision: engineGitRevision,
    );
    return deps.map((ArtifactDependency d) => d.toMap()).toList();
  }

  static BuildMode _parseBuildMode(String value) {
    try {
      return BuildMode.fromCliName(value);
    } on ArgumentError {
      throw FormatException('Invalid "$buildModesParam" element: "$value"');
    }
  }
}
