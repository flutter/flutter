// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:cupertino_ui/cupertino_ui.dart';
// Required to provide fallback Material/Cupertino localization delegates for
// previewed widgets that still import legacy Material or Cupertino libraries.
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart'
    as legacy_cupertino
    show DefaultCupertinoLocalizations;
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart'
    as legacy_material
    show DefaultMaterialLocalizations;
import 'package:flutter/widget_previews.dart';
import 'package:material_ui/material_ui.dart';

// Keep these serialization keys and shapes in sync with PreviewEntry and
// PreviewListResponse in
// packages/flutter_tools/lib/src/widget_preview/dtd_types.dart.
const _kBrightnessKey = 'brightness';
const _kColumnKey = 'column';
const _kDiagnosticsKey = 'diagnostics';
const _kErrorMessageKey = 'errorMessage';
const _kFunctionNameKey = 'functionName';
const _kGroupKey = 'group';
const _kHasErrorKey = 'hasError';
const _kHasErrorsKey = 'hasErrors';
const _kHeightKey = 'height';
const _kHorizontalAxis = 'horizontal';
const _kIdKey = 'id';
const _kImageBase64Key = 'imageBase64';
const _kKindKey = 'kind';
const _kLibraryUriKey = 'libraryUri';
const _kLineKey = 'line';
const _kMultiPreviewIndexKey = 'multiPreviewIndex';
const _kNameKey = 'name';
const _kOverflowAxisKey = 'overflowAxis';
const _kOverflowPixelsKey = 'overflowPixels';
const _kOverflowSideKey = 'overflowSide';
const _kPackageNameKey = 'packageName';
const _kPhaseKey = 'phase';
const _kPixelRatioKey = 'pixelRatio';
const _kPreviewIdKey = 'previewId';
const _kPreviewsKey = 'previews';
const _kRenderedHeightKey = 'renderedHeight';
const _kRenderedWidthKey = 'renderedWidth';
const _kScriptUriKey = 'scriptUri';
const _kSeverityKey = 'severity';
const _kSummaryKey = 'summary';
const _kTargetTypeKey = 'targetType';
const _kTextScaleFactorKey = 'textScaleFactor';
const _kTypeKey = 'type';
const _kVerticalAxis = 'vertical';
const _kWidthKey = 'width';

const _kDefaultPreviewLocalizations = PreviewLocalizationsData(
  locale: Locale('en', 'US'),
  localizationsDelegates: <LocalizationsDelegate<Object?>>[
    DefaultMaterialLocalizations.delegate,
    DefaultCupertinoLocalizations.delegate,
    DefaultWidgetsLocalizations.delegate,
    legacy_material.DefaultMaterialLocalizations.delegate,
    legacy_cupertino.DefaultCupertinoLocalizations.delegate,
  ],
);

/// A group of [WidgetPreview] instances sharing the same group name.
class WidgetPreviewGroup {
  const WidgetPreviewGroup({required this.name, required this.previews});

  /// Returns `false` if the group has no previews.
  ///
  /// This can happen if a filter is applied that results in no previews matching
  /// the filter being part of the group.
  bool get hasPreviews => previews.isNotEmpty;

  /// The name of the group, as specified by the 'group' parameter in [Preview].
  final String name;

  /// The set of preview instances which are part of a group with a given [name].
  final List<WidgetPreview> previews;
}

/// Wraps a [Widget], initializing various state and properties to allow for
/// previewing of the [Widget] in the widget previewer.
class WidgetPreview {
  /// Wraps [builder] in a [WidgetPreview] instance that applies some set of
  /// properties.
  const WidgetPreview({
    required this.builder,
    required this.column,
    required this.functionName,
    required this.libraryUri,
    required this.line,
    required this.packageName,
    required this.previewData,
    required this.scriptUri,
    this.errorMessage,
    this.hasError = false,
    this.multiPreviewIndex,
  });

  @visibleForTesting
  const WidgetPreview.test({
    required this.builder,
    required this.previewData,
    this.column = -1,
    this.errorMessage,
    this.functionName = '',
    this.hasError = false,
    this.libraryUri = '',
    this.line = -1,
    this.multiPreviewIndex,
    this.packageName = '',
    this.scriptUri = '',
  });

  /// Canonical identifier for this preview instance.
  ///
  /// Uses `'$libraryUri::$functionName'` for single `@Preview` declarations, or
  /// `'$libraryUri::$functionName#$multiPreviewIndex'` for `@MultiPreview`
  /// entries.
  String get id => multiPreviewIndex == null
      ? '$libraryUri::$functionName'
      : '$libraryUri::$functionName#$multiPreviewIndex';

  /// The absolute file:// URI pointing to the script containing this preview.
  ///
  /// This matches the URI format sent by IDEs for active location change events.
  final String scriptUri;

  /// The package: or dart: URI of the library containing this preview.
  final String libraryUri;

  /// The name of the preview function, constructor, or static member.
  final String functionName;

  /// Zero-based index within an expanded [MultiPreview], or `null` for a single
  /// [Preview].
  final int? multiPreviewIndex;

  /// The line at which the Preview annotation was applied.
  final int line;

  /// The column at which the Preview annotation was applied.
  final int column;

  /// The name of the package in which a preview was defined.
  ///
  /// For example, if a preview is defined in 'package:foo/src/bar.dart', this
  /// will have the value 'foo'.
  final String packageName;

  /// Whether this preview failed static analysis or compilation.
  final bool hasError;

  /// Static analysis or compilation error message when [hasError] is `true`.
  final String? errorMessage;

  /// A description to be displayed alongside the preview.
  ///
  /// If not provided, no name will be associated with the preview.
  String? get name => previewData.name;

  /// A callback to build the [Widget] to be rendered in the preview.
  final Widget Function() builder;

  Widget Function() get previewBuilder {
    if (previewData.wrapper == null) {
      return builder;
    }
    return switch (previewData) {
      Preview(:final Widget Function(Widget) wrapper) => () => wrapper(
        builder(),
      ),
      _ => builder,
    };
  }

  /// Artificial constraints to be applied to the previewed widget.
  ///
  /// If not provided, the previewed widget will attempt to set its own
  /// constraints.
  ///
  /// If a dimension has a value of `double.infinity`, the previewed widget
  /// will attempt to set its own constraints in the relevant dimension.
  Size? get size => previewData.size;

  /// Finite width constraint from [size], or `null` if unspecified or
  /// non-finite.
  double? get finiteWidth => _finiteOrNull(size?.width);

  /// Finite height constraint from [size], or `null` if unspecified or
  /// non-finite.
  double? get finiteHeight => _finiteOrNull(size?.height);

  /// Applies font scaling to text within the [Widget] returned by [builder].
  ///
  /// If not provided, the default text scaling factor provided by [MediaQuery]
  /// will be used.
  double? get textScaleFactor => previewData.textScaleFactor;

  /// Finite [textScaleFactor], or `null` if unspecified or non-finite.
  double? get finiteTextScaleFactor => _finiteOrNull(textScaleFactor);

  static double? _finiteOrNull(double? value) =>
      value != null && value.isFinite ? value : null;

  /// Material and Cupertino theming data to be applied to the previewed [Widget].
  ///
  /// If not provided, the default theme will be used.
  PreviewThemeData? get theme => previewData.theme?.call();

  /// Sets the initial theme brightness.
  ///
  /// If not provided, the current system default brightness will be used.
  Brightness? get brightness => previewData.brightness;

  /// A callback to return a localization configuration to be applied to the
  /// previewed [Widget].
  ///
  /// Falls back to an `en_US` default localization configuration rather than
  /// inheriting the host `WidgetsApp` locale when [previewData.localizations]
  /// is `null`.
  PreviewLocalizationsData get localizations =>
      previewData.localizations?.call() ?? _kDefaultPreviewLocalizations;

  final Preview previewData;

  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    properties
      ..add(DiagnosticsProperty<String>('id', id))
      ..add(DiagnosticsProperty<String>('name', name, ifNull: 'not set'))
      ..add(DiagnosticsProperty<String>('group', previewData.group))
      ..add(DiagnosticsProperty<Size>('size', size))
      ..add(DiagnosticsProperty<double>('textScaleFactor', textScaleFactor))
      ..add(DiagnosticsProperty<PreviewThemeData>('theme', theme))
      ..add(DiagnosticsProperty<Brightness>('brightness', brightness))
      ..add(
        DiagnosticsProperty<PreviewLocalizationsData>(
          'localizations',
          localizations,
        ),
      );
  }
}

/// Lifecycle phase in which a [PreviewDiagnostic] was captured.
enum PreviewDiagnosticPhase {
  /// Static analysis or incremental compilation error.
  compile,

  /// Exception thrown during widget build.
  build,

  /// Exception or layout audit warning during render-object layout.
  layout,

  /// Overflow or exception raised during painting.
  paint,
}

/// Classification of a [PreviewDiagnostic].
enum PreviewDiagnosticKind {
  /// Analyzer or compiler error preventing preview rendering.
  compileError('compile_error'),

  /// Unhandled Dart or Flutter framework exception.
  exception('exception'),

  /// Preview widget attempted to expand infinitely under unbounded constraints.
  unconstrained('unconstrained'),

  /// `RenderFlex` or render-box paint overflow.
  overflow('overflow'),

  /// Preview rendered with zero width or zero height.
  zeroSize('zero_size'),

  /// `RenderParagraph` exceeded `maxLines` and truncated text.
  textTruncated('text_truncated'),

  /// Additional layout/paint frame remained scheduled when capture settled.
  pendingFrame('pending_frame');

  const PreviewDiagnosticKind(this.wireValue);

  /// Snake-case wire representation serialized in JSON responses.
  final String wireValue;
}

/// Severity level of a [PreviewDiagnostic].
enum PreviewDiagnosticSeverity {
  /// Fatal or blocking diagnostic that marks a snapshot as failed.
  error,

  /// Non-blocking layout or accessibility advisory warning.
  warning,
}

/// Structured diagnostic captured while compiling, building, laying out, or
/// painting a widget preview.
@immutable
class PreviewDiagnostic {
  const PreviewDiagnostic({
    required this.kind,
    required this.phase,
    required this.summary,
    this.overflowAxis,
    this.overflowPixels,
    this.overflowSide,
    this.severity = .error,
    this.targetType,
  });

  static final _kOverflowHeaderPattern = RegExp(
    r'([A-Za-z0-9_]+) overflowed by ',
    caseSensitive: false,
  );
  static final _kOverflowSidePattern = RegExp(
    r'([0-9.]+(?:e[+-]?[0-9]+)?) pixels on the (right|left|bottom|top|start|end)',
    caseSensitive: false,
  );

  /// Classification of the diagnostic.
  final PreviewDiagnosticKind kind;

  /// Overflow axis (`horizontal` or `vertical`) when [kind] is `.overflow`.
  final String? overflowAxis;

  /// Number of overflowing logical pixels when [kind] is `.overflow`.
  final double? overflowPixels;

  /// Overflowing edge (e.g. `right` or `bottom`) when [kind] is `.overflow`.
  final String? overflowSide;

  /// Lifecycle phase in which the diagnostic occurred.
  final PreviewDiagnosticPhase phase;

  /// Severity of the diagnostic (defaults to `.error`).
  final PreviewDiagnosticSeverity severity;

  /// Concise human-readable description of the diagnostic.
  final String summary;

  /// Runtime type name of the offending render object, if known.
  final String? targetType;

  /// Extracts structured [PreviewDiagnostic]s from a `RenderFlex` (or other
  /// `DebugOverflowIndicatorMixin`) overflow error message, or returns an empty
  /// list if [message] is not an overflow report.
  static List<PreviewDiagnostic> parseOverflows(
    String message, {
    String? summary,
  }) {
    final Match? headerMatch = _kOverflowHeaderPattern.firstMatch(message);
    if (headerMatch == null) {
      return const <PreviewDiagnostic>[];
    }
    final String targetType = headerMatch.group(1)!;
    final String resolvedSummary = summary ?? message;
    final overflows = <PreviewDiagnostic>[];
    for (final RegExpMatch match in _kOverflowSidePattern.allMatches(message)) {
      final String side = match.group(2)!.toLowerCase();
      overflows.add(
        PreviewDiagnostic(
          kind: .overflow,
          overflowAxis: switch (side) {
            'top' || 'bottom' => _kVerticalAxis,
            _ => _kHorizontalAxis,
          },
          overflowPixels: double.tryParse(match.group(1)!),
          overflowSide: side,
          phase: .paint,
          summary: resolvedSummary,
          targetType: targetType,
        ),
      );
    }
    return overflows;
  }

  Object get _equalityKey => (
    kind,
    overflowAxis,
    overflowPixels,
    overflowSide,
    phase,
    severity,
    summary,
    targetType,
  );

  @override
  int get hashCode => _equalityKey.hashCode;

  @override
  bool operator ==(Object other) =>
      other is PreviewDiagnostic && _equalityKey == other._equalityKey;

  Map<String, Object?> toJson() => <String, Object?>{
    _kPhaseKey: phase.name,
    _kKindKey: kind.wireValue,
    _kSeverityKey: severity.name,
    _kSummaryKey: summary,
    _kOverflowPixelsKey: ?overflowPixels,
    _kOverflowSideKey: ?overflowSide,
    _kOverflowAxisKey: ?overflowAxis,
    _kTargetTypeKey: ?targetType,
  };
}

/// Metadata and error summary for a single discovered widget preview instance.
extension type const PreviewEntry.fromJson(Map<String, Object?> _json) {
  factory PreviewEntry({
    required int column,
    required String functionName,
    required String group,
    required bool hasError,
    required String id,
    required String libraryUri,
    required int line,
    required String packageName,
    required String scriptUri,
    String? brightness,
    String? errorMessage,
    double? height,
    int? multiPreviewIndex,
    String? name,
    double? textScaleFactor,
    double? width,
  }) => PreviewEntry.fromJson(<String, Object?>{
    _kIdKey: id,
    _kLibraryUriKey: libraryUri,
    _kScriptUriKey: scriptUri,
    _kPackageNameKey: packageName,
    _kFunctionNameKey: functionName,
    _kMultiPreviewIndexKey: multiPreviewIndex,
    _kLineKey: line,
    _kColumnKey: column,
    _kGroupKey: group,
    _kNameKey: name,
    _kWidthKey: width,
    _kHeightKey: height,
    _kTextScaleFactorKey: textScaleFactor,
    _kBrightnessKey: brightness,
    _kHasErrorKey: hasError,
    _kErrorMessageKey: errorMessage,
  });

  /// Returns the underlying JSON-serializable map representation.
  Map<String, Object?> toJson() => _json;
}

/// DTD response containing the list of widget previews in the scaffold.
extension type const PreviewListResponse.fromJson(Map<String, Object?> _json) {
  factory PreviewListResponse({required List<PreviewEntry> previews}) =>
      PreviewListResponse.fromJson(<String, Object?>{
        _kTypeKey: kTypeName,
        _kPreviewsKey: <Map<String, Object?>>[
          for (final PreviewEntry preview in previews) preview.toJson(),
        ],
      });

  /// Empty [PreviewListResponse] with no preview entries.
  static const empty = PreviewListResponse.fromJson(<String, Object?>{
    _kTypeKey: kTypeName,
    _kPreviewsKey: <Map<String, Object?>>[],
  });

  /// DTD response type discriminator for [PreviewListResponse].
  static const kTypeName = 'PreviewListResponse';

  /// Returns the underlying JSON-serializable map representation.
  Map<String, Object?> toJson() => _json;
}

/// Parameters for capturing an off-screen snapshot and diagnostics of a single
/// widget preview.
@immutable
class PreviewCaptureRequest {
  const PreviewCaptureRequest({
    required this.previewId,
    this.brightness,
    this.height,
    this.includeImage = true,
    this.pixelRatio = kDefaultPixelRatio,
    this.pumpMs,
    this.textScaleFactor,
    this.width,
  });

  /// Default device pixel ratio used when none is specified by the caller.
  static const kDefaultPixelRatio = 1.0;

  /// Optional theme brightness override applied during capture.
  final Brightness? brightness;

  /// Optional viewport height override in logical pixels.
  final double? height;

  /// Whether to rasterize and return a base64-encoded PNG image.
  final bool includeImage;

  /// Device pixel ratio used during rasterization.
  final double pixelRatio;

  /// Canonical preview ID or unique shorthand preview name to capture.
  final String previewId;

  /// Optional settle delay in milliseconds before capturing the final frame.
  final int? pumpMs;

  /// Optional text scale factor override applied during capture.
  final double? textScaleFactor;

  /// Optional viewport width override in logical pixels.
  final double? width;
}

/// DTD response returned by `PreviewScaffold.capturePreview` containing the
/// rendered dimensions, optional base64-encoded PNG snapshot, and structured
/// diagnostics for a single widget preview.
@immutable
class CapturePreviewResponse {
  const CapturePreviewResponse({
    required this.diagnostics,
    required this.hasErrors,
    required this.pixelRatio,
    required this.previewId,
    required this.renderedHeight,
    required this.renderedWidth,
    this.imageBase64,
    this.name,
  });

  /// DTD response type discriminator for [CapturePreviewResponse].
  static const kTypeName = 'CapturePreviewResponse';

  /// Structured compile, build, layout, and paint diagnostics recorded while
  /// capturing this preview.
  final List<PreviewDiagnostic> diagnostics;

  /// Whether any error-severity diagnostic was recorded during capture.
  final bool hasErrors;

  /// Base64-encoded PNG image bytes, or `null` when image capture was omitted.
  final String? imageBase64;

  /// Display name of the captured preview, if configured.
  final String? name;

  /// Device pixel ratio used to rasterize the captured snapshot.
  final double pixelRatio;

  /// Canonical identifier of the captured preview.
  final String previewId;

  /// Rendered logical height of the captured preview surface.
  final double renderedHeight;

  /// Rendered logical width of the captured preview surface.
  final double renderedWidth;

  /// Returns the underlying JSON-serializable map representation.
  Map<String, Object?> toJson() => <String, Object?>{
    _kTypeKey: kTypeName,
    _kPreviewIdKey: previewId,
    _kNameKey: name,
    _kRenderedWidthKey: renderedWidth,
    _kRenderedHeightKey: renderedHeight,
    _kPixelRatioKey: pixelRatio,
    _kImageBase64Key: imageBase64,
    _kHasErrorsKey: hasErrors,
    _kDiagnosticsKey: <Map<String, Object?>>[
      for (final PreviewDiagnostic diagnostic in diagnostics)
        diagnostic.toJson(),
    ],
  };
}
