// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:built_collection/built_collection.dart';
import 'package:code_builder/code_builder.dart' as cb;
import 'package:dart_style/dart_style.dart';
import 'package:pub_semver/pub_semver.dart';

import '../base/file_system.dart';
import '../project.dart';
import 'dtd_types.dart';

/// Generates the Dart source responsible for importing widget previews from the developer's project
/// into the widget preview scaffold.
class PreviewCodeGenerator {
  PreviewCodeGenerator({required this.widgetPreviewScaffoldProject, required this.fs});

  final FileSystem fs;

  /// The project for the widget preview scaffold found under `.widget_preview/` in the developer's
  /// project.
  final FlutterProject widgetPreviewScaffoldProject;

  static const _kBuildMultiWidgetPreview = 'buildMultiWidgetPreview';
  static const _kBuildWidgetPreview = 'buildWidgetPreview';
  static const _kBuildWidgetPreviewError = 'buildWidgetPreviewError';
  static const _kColumn = 'column';
  static const _kDependencyHasErrors = 'dependencyHasErrors';
  static const _kLibraryUri = 'libraryUri';
  static const _kLine = 'line';
  static const _kListType = 'List';
  static const _kPackageName = 'packageName';
  static const _kPreview = 'preview';
  static const _kPreviewFunction = 'previewFunction';
  static const _kPreviewFunctionName = 'functionName';
  static const _kPreviewsFunctionName = 'previews';
  static const _kScriptUri = 'scriptUri';
  static const _kTransform = 'transform';
  static const _kTransformedPreview = 'transformedPreview';
  static const _kUtilsUri = 'utils.dart';
  static const _kWidgetPreviewClass = 'WidgetPreview';
  static const _kWidgetPreviewLibraryUri = 'widget_preview.dart';

  static String getGeneratedPreviewFilePath(FileSystem fs) =>
      fs.path.join('lib', 'src', 'generated_preview.dart');

  static String getGeneratedDtdConnectionInfoFilePath(FileSystem fs) =>
      fs.path.join('lib', 'src', 'dtd', 'dtd_connection_info.dart');

  void populateDtdConnectionInfo({
    required Uri dtdUri,
    required String widgetPreviewServiceName,
    required String widgetPreviewScaffoldServiceName,
    required String widgetPreviewScaffoldStreamName,
    required String projectRootPath,
  }) {
    final emitter = cb.DartEmitter.scoped(useNullSafetySyntax: true);
    final lib = cb.Library(
      (cb.LibraryBuilder b) => b
        ..ignoreForFile.add('implementation_imports')
        ..body.addAll(<cb.Spec>[
          cb.Field((b) {
            b
              ..name = 'kWidgetPreviewDtdUri'
              ..modifier = cb.FieldModifier.constant
              ..type = cb.refer('String')
              ..assignment = cb.literalString(dtdUri.toString()).code;
          }),
          cb.Field((b) {
            b
              ..name = 'kWidgetPreviewService'
              ..modifier = cb.FieldModifier.constant
              ..type = cb.refer('String')
              ..assignment = cb.literalString(widgetPreviewServiceName).code;
          }),
          cb.Field((b) {
            b
              ..name = 'kWidgetPreviewScaffoldService'
              ..modifier = cb.FieldModifier.constant
              ..type = cb.refer('String')
              ..assignment = cb.literalString(widgetPreviewScaffoldServiceName).code;
          }),
          cb.Field((b) {
            b
              ..name = 'kWidgetPreviewScaffoldStream'
              ..modifier = cb.FieldModifier.constant
              ..type = cb.refer('String')
              ..assignment = cb.literalString(widgetPreviewScaffoldStreamName).code;
          }),
          cb.Field((b) {
            b
              ..name = 'kProjectRootPath'
              ..modifier = cb.FieldModifier.constant
              ..type = cb.refer('String')
              ..assignment = cb.literalString(projectRootPath, raw: true).code;
          }),
        ]),
    );
    final File generatedDtdConnectionInfoFile = fs.file(
      widgetPreviewScaffoldProject.directory.uri.resolve(getGeneratedDtdConnectionInfoFilePath(fs)),
    );
    generatedDtdConnectionInfoFile.writeAsStringSync(
      // Format the generated file for readability, particularly during feature development.
      // Note: we don't really care _how_ this is formatted, just that it's formatted, so we don't
      // specify a language version.
      DartFormatter(languageVersion: Version.none).format(lib.accept(emitter).toString()),
    );
  }

  /// Generates code used by the widget preview scaffold based on the preview instances listed in
  /// [update].
  ///
  /// The generated file will contain a single top level function named `previews()` which returns
  /// a `List<WidgetPreview>` that contains each widget preview defined in [update].
  ///
  /// An example of a formatted generated file containing previews from two files could be:
  ///
  /// ```dart
  /// // ignore_for_file: implementation_imports
  /// // ignore_for_file: no_leading_underscores_for_library_prefixes
  ///
  /// import 'widget_preview.dart' as _i1;
  /// import 'utils.dart' as _i2;
  /// import 'package:splash/foo.dart' as _i3;
  /// import 'package:flutter/src/widget_previews/widget_previews.dart' as _i4;
  /// import 'package:splash/custom_previews.dart' as _i5;
  ///
  /// List<_i1.WidgetPreview> previews() => [
  ///   _i2.buildWidgetPreview(
  ///     packageName: 'splash',
  ///     scriptUri: 'file:///path/to/splash/lib/foo.dart',
  ///     libraryUri: 'package:splash/foo.dart',
  ///     functionName: 'preview',
  ///     line: 4,
  ///     column: 1,
  ///     previewFunction: () => _i3.preview(),
  ///     transformedPreview: const _i4.Preview().transform(),
  ///   ),
  ///   ..._i2.buildMultiWidgetPreview(
  ///     packageName: 'splash',
  ///     scriptUri: 'file:///path/to/splash/lib/custom_previews.dart',
  ///     libraryUri: 'package:splash/custom_previews.dart',
  ///     functionName: 'multiPreview',
  ///     line: 10,
  ///     column: 1,
  ///     previewFunction: () => _i5.multiPreview(),
  ///     preview: const _i5.BrightnessPreview(name: 'Foo'),
  ///   ),
  /// ];
  /// ```
  void populatePreviewsInGeneratedPreviewScaffold(FlutterWidgetPreviews update) {
    final allocator = PreviewPrefixedAllocator()..populateKnownImportPrefixes(update.namespaces);
    final emitter = cb.DartEmitter(useNullSafetySyntax: true, allocator: allocator);
    final lib = cb.Library(
      (cb.LibraryBuilder b) => b
        ..ignoreForFile.add('implementation_imports')
        ..body.addAll(<cb.Spec>[
          cb.Method(
            (cb.MethodBuilder b) => _buildGeneratedPreviewMethod(previews: update, builder: b),
          ),
        ]),
    );
    _writeGeneratedPreviewFile(lib: lib, emitter: emitter);
  }

  void _writeGeneratedPreviewFile({required cb.Library lib, required cb.DartEmitter emitter}) {
    final File generatedPreviewFile = fs.file(
      widgetPreviewScaffoldProject.directory.uri.resolve(getGeneratedPreviewFilePath(fs)),
    );
    final code = lib.accept(emitter).toString();
    generatedPreviewFile.writeAsStringSync(
      // Format the generated file for readability, particularly during feature development.
      DartFormatter(languageVersion: Version(3, 7, 0)).format(code),
    );
  }

  void _buildGeneratedPreviewMethod({
    required FlutterWidgetPreviews previews,
    required cb.MethodBuilder builder,
  }) {
    // Sort the entries by URI so that the code generator assigns import prefixes in a
    // deterministic manner, mainly for testing purposes. This also results in previews being
    // displayed in the same order across platforms with differing path styles.
    final List<FlutterWidgetPreviewDetails> sortedPreviews = previews.previews.toList()
      ..sort((FlutterWidgetPreviewDetails a, FlutterWidgetPreviewDetails b) {
        return a.scriptUri.toString().compareTo(b.scriptUri.toString());
      });

    builder
      ..body = cb.literalList([
        for (final preview in sortedPreviews)
          // Previews can only be defined under the lib/ directory.
          if (preview.packageName != null)
            _buildPreviews(preview: preview, uri: preview.libraryUri),
      ]).code
      ..name = _kPreviewsFunctionName
      ..returns =
          (cb.TypeReferenceBuilder()
                ..symbol = _kListType
                ..types = ListBuilder<cb.Reference>(<cb.Reference>[
                  cb.refer(_kWidgetPreviewClass, _kWidgetPreviewLibraryUri),
                ]))
              .build();
  }

  cb.Expression _buildPreviews({required FlutterWidgetPreviewDetails preview, required Uri uri}) {
    final args = <String, cb.Expression>{
      _kPackageName: cb.literalString(preview.packageName!),
      _kScriptUri: cb.literalString(preview.scriptUri.toString()),
      _kLibraryUri: cb.literalString(uri.toString()),
      _kPreviewFunctionName: cb.literalString(preview.functionName),
      _kLine: cb.literalNum(preview.position.line),
      _kColumn: cb.literalNum(preview.position.character),
    };
    // TODO(bkonyi): improve the error related code.
    if (preview.hasError || preview.dependencyHasErrors) {
      return cb.refer(_kBuildWidgetPreviewError, _kUtilsUri).call([], {
        ...args,
        _kDependencyHasErrors: cb.literalBool(preview.dependencyHasErrors),
      });
    }

    final cb.Expression previewWidget = cb
        .refer(preview.functionName, uri.toString())
        .call(<cb.Expression>[]);

    args.addAll({
      _kPreviewFunction: cb.Method((builder) => builder.body = previewWidget.code).closure,
    });

    if (preview.isMultiPreview) {
      return cb.refer(_kBuildMultiWidgetPreview, _kUtilsUri).call([], {
        ...args,
        _kPreview: cb.CodeExpression(cb.Code(preview.previewAnnotation)),
      }).spread;
    }

    return cb.refer(_kBuildWidgetPreview, _kUtilsUri).call([], {
      ...args,
      _kTransformedPreview: cb.CodeExpression(cb.Code(preview.previewAnnotation))
          .property(_kTransform)
          .call([]),
    });
  }
}

class PreviewPrefixedAllocator implements cb.Allocator {
  static const _doNotPrefix = ['dart:core'];
  static const _kImportPrefix = '_i';
  static const _kPackageSchemePrefix = 'package:';
  static const _kDartSchemePrefix = 'dart:';

  static const _internalHelperUris = <String>{
    PreviewCodeGenerator._kWidgetPreviewLibraryUri,
    PreviewCodeGenerator._kUtilsUri,
  };

  final _imports = <String, int>{};
  static const _kInitialKey = 1;
  int _keys = _kInitialKey;

  @override
  String allocate(cb.Reference reference) {
    final String? symbol = reference.symbol;
    String? url = reference.url;
    if (url == null || _doNotPrefix.contains(url)) {
      return symbol!;
    }
    url = _fixUrl(url);
    return '$_kImportPrefix${_imports.putIfAbsent(url, _nextKey)}.$symbol';
  }

  void populateKnownImportPrefixes(Map<String, String> imports) {
    if (_keys != _kInitialKey) {
      throw StateError(
        'Attempted to populated known import prefixes when prefixes have been allocated',
      );
    }
    for (final MapEntry(:key, :value) in imports.entries) {
      final int prefixKey = int.parse(value.substring(_kImportPrefix.length));
      if (prefixKey >= _keys) {
        _keys = prefixKey + 1;
      }
      final String url = _fixUrl(key);
      if (_isValidImport(url)) {
        _imports[url] = prefixKey;
      }
    }
  }

  /// Only packages, Dart SDK libraries, and the internal helper files are
  /// valid imports for the generated preview scaffold. Previews and libraries
  /// outside of `lib/` cannot be imported into the preview scaffold.
  static bool _isValidImport(String uri) =>
      uri.startsWith(_kPackageSchemePrefix) ||
      uri.startsWith(_kDartSchemePrefix) ||
      _internalHelperUris.contains(uri);

  int _nextKey() => _keys++;

  @override
  Iterable<cb.Directive> get imports =>
      _imports.keys.map((u) => cb.Directive.import(u, as: '$_kImportPrefix${_imports[u]}'));
}

/// Applies hardcoded fixes to [url].
///
/// See [cb.Allocator.imports] for explanations.
String _fixUrl(String url) {
  if (url.startsWith('package:fixnum/src/')) {
    return 'package:fixnum/fixnum.dart';
  }
  return url;
}
