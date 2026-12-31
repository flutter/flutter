// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

@visibleForTesting
const String kPlaceholderChar = '\uFFFC';

/// A single canvas2d context to use for text layout.
@visibleForTesting
final DomCanvasRenderingContext2D layoutContext =
    // We don't use this canvas to draw anything, so let's make it as small as
    // possible to save memory.
    createDomCanvasElement(width: 0, height: 0).context2D;

/// The web implementation of  [ui.ParagraphStyle]
@immutable
class WebParagraphStyle implements ui.ParagraphStyle {
  // TODO(mdebbar): Make all params required to avoid future bugs.
  WebParagraphStyle({
    ui.TextDirection? textDirection,
    ui.TextAlign? textAlign,
    String? fontFamily,
    double? fontSize,
    ui.FontStyle? fontStyle,
    ui.FontWeight? fontWeight,
    double? height,
    ui.Locale? locale,
    this.maxLines,
    this.ellipsis,
    ui.Color? color,
    ui.StrutStyle? strutStyle,
    this.textHeightBehavior,
    this.hyphens,
    this.hyphenCharacter,
  }) : _strutStyle = strutStyle as WebStrutStyle?,
       _textStyle = WebTextStyle(
         fontFamily: fontFamily,
         fontSize: fontSize,
         fontStyle: fontStyle,
         fontWeight: fontWeight,
         height: height,
         // Propagate the paragraph's default leadingDistribution to the root text style
         // so spans and lines inherit it unless overridden by a child TextStyle.
         leadingDistribution: textHeightBehavior?.leadingDistribution,
         locale: locale,
         color: color,
       ),
       textDirection = textDirection ?? ui.TextDirection.ltr,
       textAlign = textAlign ?? ui.TextAlign.start;

  WebTextStyle get textStyle => _textStyle;
  final WebTextStyle _textStyle;

  final ui.TextDirection textDirection;
  final ui.TextAlign textAlign;

  final int? maxLines;
  final String? ellipsis;

  final ui.TextHeightBehavior? textHeightBehavior;

  final ui.Hyphens? hyphens;

  final String? hyphenCharacter;

  /// The string drawn at the end of a line that breaks at a soft hyphen
  /// (U+00AD), or null if none is drawn.
  String? get softHyphenString => hyphens == ui.Hyphens.hidden ? null : (hyphenCharacter ?? '-');

  WebStrutStyle? get strutStyle => _strutStyle;
  final WebStrutStyle? _strutStyle;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is WebParagraphStyle &&
        textDirection == other.textDirection &&
        textAlign == other.textAlign &&
        maxLines == other.maxLines &&
        ellipsis == other.ellipsis &&
        textHeightBehavior == other.textHeightBehavior &&
        _strutStyle == other._strutStyle &&
        _textStyle == other._textStyle &&
        hyphens == other.hyphens &&
        hyphenCharacter == other.hyphenCharacter;
  }

  @override
  int get hashCode {
    return Object.hash(
      textDirection,
      textAlign,
      maxLines,
      ellipsis,
      textHeightBehavior,
      _strutStyle,
      _textStyle,
      hyphens,
      hyphenCharacter,
    );
  }

  @override
  String toString() {
    var result = super.toString();
    assert(() {
      result =
          'WebParagraphStyle('
          'textDirection: $textDirection, '
          'textAlign: $textAlign, '
          'maxLines: $maxLines, '
          'ellipsis: $ellipsis, '
          'textHeightBehavior: $textHeightBehavior, '
          'hyphens: $hyphens, '
          'hyphenCharacter: $hyphenCharacter, '
          'strutStyle: $_strutStyle, '
          'textAlign: $textAlign'
          'textStyle: $_textStyle'
          ')';
      return true;
    }());
    return result;
  }

  ui.TextAlign effectiveAlign() {
    if (textAlign == ui.TextAlign.start) {
      return (textDirection == ui.TextDirection.ltr) ? ui.TextAlign.left : ui.TextAlign.right;
    } else if (textAlign == ui.TextAlign.end) {
      return (textDirection == ui.TextDirection.ltr) ? ui.TextAlign.right : ui.TextAlign.left;
    } else {
      return textAlign;
    }
  }
}

// TODO(mdebbar): Rename to 'PaintElements'?
enum StyleElements {
  // Background for a text clusters block
  background,
  // Shadows for a single text cluster
  shadows,
  // Text decorations for a text clusters block
  decorations,
  // Text cluster
  text,
}

enum ShadowDirection { left, right, top, bottom }

class WebTextStyle extends SharedTextStyle implements ui.TextStyle {
  factory WebTextStyle({
    String? fontFamily,
    List<String>? fontFamilyFallback,
    double? fontSize,
    ui.FontStyle? fontStyle,
    ui.FontWeight? fontWeight,
    ui.Color? color,
    ui.Paint? foreground,
    ui.Paint? background,
    List<ui.Shadow>? shadows,
    ui.TextDecoration? decoration,
    ui.Color? decorationColor,
    ui.TextDecorationStyle? decorationStyle,
    double? decorationThickness,
    double? letterSpacing,
    double? wordSpacing,
    double? height,
    ui.TextBaseline? textBaseline,
    ui.TextLeadingDistribution? leadingDistribution,
    ui.Locale? locale,
    List<ui.FontFeature>? fontFeatures,
    List<ui.FontVariation>? fontVariations,
  }) {
    return WebTextStyle._(
      fontFamily: fontFamily, // ?? 'Arial',
      fontFamilyFallback: fontFamilyFallback,
      fontSize: fontSize, // ?? 14.0,
      fontStyle: fontStyle, // ?? ui.FontStyle.normal,
      fontWeight: fontWeight, // ?? ui.FontWeight.normal,
      color: color,
      foreground: foreground, // ?? (ui.Paint()..color = const ui.Color(0xFF000000)),
      background: background, // ?? (ui.Paint()..color = const ui.Color(0x00000000)),
      shadows: shadows,
      decoration: decoration,
      decorationColor: decorationColor,
      decorationStyle: decorationStyle,
      decorationThickness: decorationThickness,
      letterSpacing: letterSpacing,
      wordSpacing: wordSpacing,
      height: height,
      textBaseline: textBaseline,
      leadingDistribution: leadingDistribution,
      locale: locale,
      fontFeatures: fontFeatures,
      fontVariations: fontVariations,
    );
  }

  WebTextStyle._({
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.fontSize,
    required this.fontStyle,
    required this.fontWeight,
    required this.color,
    required this.foreground,
    required this.background,
    required this.shadows,
    required this.decoration,
    required this.decorationColor,
    required this.decorationStyle,
    required this.decorationThickness,
    required this.letterSpacing,
    required this.wordSpacing,
    required this.height,
    required this.textBaseline,
    required this.leadingDistribution,
    required this.locale,
    required this.fontFeatures,
    required this.fontVariations,
  });

  @override
  final String? fontFamily;
  @override
  final List<String>? fontFamilyFallback;
  @override
  final double? fontSize;
  @override
  final ui.FontStyle? fontStyle;
  @override
  final ui.FontWeight? fontWeight;
  final ui.Color? color;
  final ui.Paint? foreground;
  final ui.Paint? background;
  final List<ui.Shadow>? shadows;
  final ui.TextDecoration? decoration;
  final ui.Color? decorationColor; // Defaults to foreground color
  final ui.TextDecorationStyle? decorationStyle; // Defaults to none
  final double? decorationThickness; // Defaults to 1
  @override
  final double? letterSpacing;
  @override
  final double? wordSpacing;
  final double? height;
  final ui.TextBaseline? textBaseline;
  final ui.TextLeadingDistribution? leadingDistribution;
  @override
  final ui.Locale? locale;
  @override
  final List<ui.FontFeature>? fontFeatures;
  @override
  final List<ui.FontVariation>? fontVariations;

  /// Merges this text style with [other] and returns the new text style.
  ///
  /// The values in this text style are used unless [other] specifically
  /// overrides it.
  WebTextStyle mergeWith(WebTextStyle other) {
    return WebTextStyle._(
      fontFamily: other.fontFamily ?? fontFamily,
      fontFamilyFallback: other.fontFamilyFallback ?? fontFamilyFallback,
      fontSize: other.fontSize ?? fontSize,
      fontStyle: other.fontStyle ?? fontStyle,
      fontWeight: other.fontWeight ?? fontWeight,
      color: other.color ?? color,
      foreground: other.foreground ?? foreground,
      background: other.background ?? background,
      shadows: other.shadows ?? shadows,
      decoration: other.decoration ?? decoration,
      decorationColor: other.decorationColor ?? decorationColor,
      decorationStyle: other.decorationStyle ?? decorationStyle,
      decorationThickness: other.decorationThickness ?? decorationThickness,
      letterSpacing: other.letterSpacing ?? letterSpacing,
      wordSpacing: other.wordSpacing ?? wordSpacing,
      height: other.height ?? height,
      textBaseline: other.textBaseline ?? textBaseline,
      leadingDistribution: other.leadingDistribution ?? leadingDistribution,
      locale: other.locale ?? locale,
      fontFeatures: other.fontFeatures ?? fontFeatures,
      fontVariations: other.fontVariations ?? fontVariations,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! WebTextStyle) {
      return false;
    }
    return other.fontFamily == fontFamily &&
        listEquals<String>(other.fontFamilyFallback, fontFamilyFallback) &&
        other.fontSize == fontSize &&
        other.fontStyle == fontStyle &&
        other.fontWeight == fontWeight &&
        other.color == color &&
        paintEquals(other.foreground, foreground) &&
        paintEquals(other.background, background) &&
        listEquals<ui.Shadow>(other.shadows, shadows) &&
        other.decoration == decoration &&
        other.decorationColor == decorationColor &&
        other.decorationStyle == decorationStyle &&
        other.decorationThickness == decorationThickness &&
        other.letterSpacing == letterSpacing &&
        other.wordSpacing == wordSpacing &&
        other.height == height &&
        other.textBaseline == textBaseline &&
        other.leadingDistribution == leadingDistribution &&
        other.locale == locale &&
        listEquals<ui.FontFeature>(other.fontFeatures, fontFeatures) &&
        listEquals<ui.FontVariation>(other.fontVariations, fontVariations);
  }

  @override
  int get hashCode {
    final List<String>? fontFamilyFallback = this.fontFamilyFallback;
    final List<ui.Shadow>? shadows = this.shadows;
    final List<ui.FontFeature>? fontFeatures = this.fontFeatures;
    final List<ui.FontVariation>? fontVariations = this.fontVariations;
    return Object.hash(
      fontFamily,
      fontFamilyFallback == null ? null : Object.hashAll(fontFamilyFallback),
      fontSize,
      fontStyle,
      fontWeight,
      color,
      foreground,
      background,
      shadows == null ? null : Object.hashAll(shadows),
      decoration,
      decorationColor,
      decorationStyle,
      decorationThickness,
      letterSpacing,
      wordSpacing,
      height,
      textBaseline,
      leadingDistribution,
      locale,
      // Object.hash goes up to 20 arguments, but we have 21
      Object.hash(
        fontFeatures == null ? null : Object.hashAll(fontFeatures),
        fontVariations == null ? null : Object.hashAll(fontVariations),
      ),
    );
  }

  ui.Color getForegroundColor() {
    return foreground != null
        ? foreground!.color
        : (color != null ? color! : const ui.Color(0xFFFFFFFF));
  }

  String _debugPaintToString(ui.Paint? paint) {
    if (paint == null) {
      return '';
    }
    return paint.color.toCssString();
  }

  @override
  String toString() {
    var result = super.toString();
    assert(() {
      final double? fontSize = this.fontSize;
      result =
          'fontFamily: ${fontFamily ?? ""} '
          'fontSize: ${fontSize != null ? fontSize.toStringAsFixed(2) : ""}px '
          'fontStyle: ${fontStyle != null ? fontStyle.toString().replaceFirst("FontStyle.", "") : ""} '
          'fontWeight: ${fontWeight != null ? fontWeight.toString().replaceFirst("FontWeight.", "") : ""} '
          'color: ${color != null ? color!.toCssString() : ""} '
          'foreground: ${_debugPaintToString(foreground)} '
          'background: ${_debugPaintToString(background)} ';
      if (shadows != null && shadows!.isNotEmpty) {
        result += 'shadows(${shadows!.length}) ';
        for (final ui.Shadow shadow in shadows!) {
          result += '[${shadow.color} ${shadow.blurRadius} ${shadow.blurSigma}]';
        }
      }
      if (decoration != null && decoration! != ui.TextDecoration.none) {
        result +=
            'decoration: $decoration'
            'decorationColor: ${decorationColor != null ? decorationColor.toString() : ""} '
            'decorationStyle: ${decorationStyle != null ? decorationStyle.toString() : ""} '
            'decorationThickness: ${decorationThickness != null ? decorationThickness.toString() : ""} ';
      }
      if (letterSpacing != null) {
        result += 'letterSpacing: $letterSpacing ';
      }
      if (wordSpacing != null) {
        result += 'wordSpacing: $wordSpacing ';
      }
      if (height != null) {
        result += 'height: $height ';
      }
      if (fontFeatures != null && fontFeatures!.isNotEmpty) {
        result += 'fontFeatures(${fontFeatures!.length}) ';
        for (final ui.FontFeature feature in fontFeatures!) {
          result += '[${feature.feature} ${feature.value}]';
        }
      }
      if (fontVariations != null && fontVariations!.isNotEmpty) {
        result += 'fontVariations(${fontVariations!.length}) ';
        for (final ui.FontVariation variation in fontVariations!) {
          result += '[${variation.axis} ${variation.value}]';
        }
      }
      result += ')';
      return true;
    }());
    return result;
  }

  bool hasElement(StyleElements element) {
    switch (element) {
      case StyleElements.background:
        // Transparent background is equivalent to no background
        // We do not check for transparency in other paints (like foreground) because
        // it seems unnatural to have a transparent paint on them
        return background != null && background!.color.a != 0;
      case StyleElements.shadows:
        return shadows != null && shadows!.isNotEmpty;
      case StyleElements.decorations:
        return decoration != null &&
            decoration! != ui.TextDecoration.none &&
            decorationStyle != null &&
            decorationColor != null;
      case StyleElements.text:
        return true;
    }
  }
}

class WebStrutStyle extends SharedTextStyle implements ui.StrutStyle {
  WebStrutStyle({
    this.fontFamily,
    this.fontFamilyFallback,
    this.fontSize,
    double? height,
    this.leadingDistribution,
    this.leading,
    this.fontWeight,
    this.fontStyle,
    this.forceStrutHeight,
    // Unlike TextStyle, StrutStyle has no parent strut to override, so
    // kTextHeightNone is equivalent to an unspecified (null) height.
  }) : height = height == ui.kTextHeightNone ? null : height;

  @override
  final String? fontFamily;
  @override
  final List<String>? fontFamilyFallback;
  @override
  final double? fontSize;
  final double? height;
  final double? leading;
  @override
  final ui.FontWeight? fontWeight;
  @override
  final ui.FontStyle? fontStyle;
  final bool? forceStrutHeight;
  final ui.TextLeadingDistribution? leadingDistribution;
  double strutAscent = 0;
  double strutDescent = 0;
  double strutLeading = 0;

  /// The leading distribution actually used by this strut: [leadingDistribution] if set,
  /// otherwise the paragraph's `TextHeightBehavior.leadingDistribution` passed to
  /// [calculateMetrics]. This is how `dart:ui` resolves it for SkParagraph as well.
  ui.TextLeadingDistribution? effectiveLeadingDistribution;

  /// The minimum line ascent imposed by this strut.
  ///
  /// `StrutStyle.leading` is always distributed evenly over and under the strut, regardless of
  /// [leadingDistribution], so half of [strutLeading] is added on each side.
  double get lineAscent => strutAscent + strutLeading / 2;

  /// The minimum line descent imposed by this strut. See [lineAscent].
  double get lineDescent => strutDescent + strutLeading / 2;

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is WebStrutStyle &&
        other.fontFamily == fontFamily &&
        other.fontSize == fontSize &&
        other.height == height &&
        other.leading == leading &&
        other.leadingDistribution == leadingDistribution &&
        other.fontWeight == fontWeight &&
        other.fontStyle == fontStyle &&
        other.forceStrutHeight == forceStrutHeight &&
        listEquals<String>(other.fontFamilyFallback, fontFamilyFallback);
  }

  @override
  int get hashCode {
    return Object.hash(
      fontFamily,
      fontFamilyFallback != null ? Object.hashAll(fontFamilyFallback!) : null,
      fontSize,
      height,
      leading,
      leadingDistribution,
      fontWeight,
      fontStyle,
      forceStrutHeight,
    );
  }

  void calculateMetrics([ui.TextLeadingDistribution? paragraphLeadingDistribution]) {
    // Use StrutStyle.leadingDistribution if provided; otherwise fall back to the
    // paragraph's TextHeightBehavior.leadingDistribution (same as `dart:ui` does for SkParagraph).
    effectiveLeadingDistribution = leadingDistribution ?? paragraphLeadingDistribution;

    // Fall back to the default font size (14.0) when StrutStyle.fontSize is not specified,
    // matching SkParagraph's behavior.
    final double effectiveFontSize = fontSize ?? StyleManager.defaultFontSize;
    if (effectiveFontSize <= 0) {
      return;
    }

    applyToContext(layoutContext);

    final DomTextMetrics strutTextMetrics = layoutContext.measureText('');

    // StrutStyle.leading is specified as a multiple of fontSize; negative values are ignored.
    strutLeading = (leading == null || leading! < 0) ? 0 : leading! * effectiveFontSize;

    // `height` is already normalized by the constructor: kTextHeightNone becomes null.
    if (height != null) {
      // The half leading flag doesn't take effect unless there's height override.
      if (effectiveLeadingDistribution == ui.TextLeadingDistribution.even) {
        final double occupiedHeight =
            strutTextMetrics.fontBoundingBoxAscent + strutTextMetrics.fontBoundingBoxDescent;
        // Distribute the flexible height evenly over and under.
        final double flexibleHeight = (height! * effectiveFontSize - occupiedHeight) / 2;
        strutAscent = strutTextMetrics.fontBoundingBoxAscent + flexibleHeight;
        strutDescent = strutTextMetrics.fontBoundingBoxDescent + flexibleHeight;
      } else {
        final double strutMetricsHeight =
            strutTextMetrics.fontBoundingBoxAscent + strutTextMetrics.fontBoundingBoxDescent;
        final double strutHeightMultiplier = strutMetricsHeight == 0
            ? height!
            : height! * effectiveFontSize / strutMetricsHeight;
        strutAscent = strutTextMetrics.fontBoundingBoxAscent * strutHeightMultiplier;
        strutDescent = strutTextMetrics.fontBoundingBoxDescent * strutHeightMultiplier;
      }
    } else {
      strutAscent = strutTextMetrics.fontBoundingBoxAscent;
      strutDescent = strutTextMetrics.fontBoundingBoxDescent;
    }
  }
}

abstract class SharedTextStyle {
  String? get fontFamily;
  List<String>? get fontFamilyFallback;
  double? get fontSize;
  ui.FontWeight? get fontWeight;
  ui.FontStyle? get fontStyle;
  ui.Locale? get locale => null;
  List<ui.FontFeature>? get fontFeatures => null;
  List<ui.FontVariation>? get fontVariations => null;
  double? get letterSpacing => null;
  double? get wordSpacing => null;

  String _buildCssFontString() {
    final String cssFontStyle = fontStyle?.toCssString() ?? StyleManager.defaultFontStyle;
    final String cssFontWeight = fontWeight?.toCssString() ?? StyleManager.defaultFontWeight;
    final double cssFontSize = fontSize ?? StyleManager.defaultFontSize;
    final String cssFontFamily = fontFamily ?? StyleManager.defaultFontFamily;
    final String fullFontName = canonicalizeFontFamily(cssFontFamily, fontFamilyFallback)!;
    return '$cssFontStyle $cssFontWeight ${cssFontSize.toStringAsFixed(2)}px $fullFontName';
  }

  String _buildLetterSpacingString() {
    return (letterSpacing != null) ? '${letterSpacing}px' : '0px';
  }

  String _buildWordSpacingString() {
    return (wordSpacing != null) ? '${wordSpacing}px' : '0px';
  }

  String _buildLangString() {
    return locale != null ? locale!.toLanguageTag() : 'inherit';
  }

  void _applyFontFeatures(DomCanvasRenderingContext2D context) {
    if (fontFeatures == null) {
      return;
    }

    final fontFeatureSettings = <ui.FontFeature>[];
    for (final ui.FontFeature feature in fontFeatures!) {
      switch (feature.feature) {
        case 'smcp':
          context.fontVariantCaps = feature.value != 0 ? 'small-caps' : 'normal';
        case 'c2sc':
          context.fontVariantCaps = feature.value != 0 ? 'all-small-caps' : 'normal';
        case 'pcap':
          context.fontVariantCaps = feature.value != 0 ? 'petite-caps' : 'normal';
        case 'c2pc':
          context.fontVariantCaps = feature.value != 0 ? 'all-petite-caps' : 'normal';
        case 'unic':
          context.fontVariantCaps = feature.value != 0 ? 'unicase' : 'normal';
        case 'titl':
          context.fontVariantCaps = feature.value != 0 ? 'titling-caps' : 'normal';
        default:
          fontFeatureSettings.add(feature);
      }
    }

    if (fontFeatureSettings.isNotEmpty) {
      context.canvas!.style.fontFeatureSettings = fontFeatureListToCss(fontFeatureSettings);
    }
  }

  void applyToContext(DomCanvasRenderingContext2D context) {
    // Setup all the font-affecting attributes
    // Set 'lang' attribute as a combination of locale+language
    context.font = _buildCssFontString();
    context.letterSpacing = _buildLetterSpacingString();
    context.wordSpacing = _buildWordSpacingString();
    context.lang = _buildLangString();
    _applyFontFeatures(context);
  }
}

class ClusterRange {
  ClusterRange({required this.start, required this.end})
    : assert(start >= -1, 'Start index cannot be negative: $start'),
      assert(end >= -1, 'End index cannot be negative: $end');

  ClusterRange.collapsed(int offset) : this(start: offset, end: offset);

  final int start;
  final int end;

  int get size => end - start;

  bool get isEmpty => start == end;
  bool get isNotEmpty => !isEmpty;

  ClusterRange intersect(ClusterRange other) {
    return ClusterRange(start: math.max(start, other.start), end: math.min(end, other.end));
  }

  ClusterRange merge(ClusterRange other) {
    if (other.size < 0) {
      return this;
    } else if (size < 0) {
      return other;
    }
    assert(end == other.start || other.end == start);
    return ClusterRange(start: math.min(start, other.start), end: math.max(end, other.end));
  }

  bool isBefore(int index) {
    // `end` is exclusive.
    return end <= index;
  }

  bool isAfter(int index) {
    return start > index;
  }

  /// Whether this range overlaps with the given range from [start] to [end].
  bool overlapsWith(int start, int end) {
    // `end` is exclusive.
    return !isBefore(start) && !isAfter(end - 1);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is ClusterRange && other.start == start && other.end == end;
  }

  @override
  int get hashCode {
    return Object.hash(start, end);
  }

  @override
  String toString() {
    return 'ClusterRange [$start:$end)';
  }
}

abstract class ParagraphSpan extends ui.TextRange {
  ParagraphSpan({required super.start, required super.end, required this.style});
  ParagraphSpan.collapsed(super.offset, this.style) : super.collapsed();

  final WebTextStyle style;

  int get size => end - start;

  bool get isEmpty => start == end;
  bool get isNotEmpty => !isEmpty;

  double get fontBoundingBoxAscent;
  double get fontBoundingBoxDescent;

  List<WebCluster> extractClusters();
}

class PlaceholderSpan extends ParagraphSpan {
  PlaceholderSpan({
    required super.start,
    required super.end,
    required super.style,
    required this.width,
    required this.height,
    required this.alignment,
    required this.baseline,
    required this.baselineOffset,
  });

  final double width;
  final double height;
  final ui.PlaceholderAlignment alignment;
  final ui.TextBaseline baseline;
  final double baselineOffset;

  @override
  double get fontBoundingBoxAscent => height;

  @override
  double get fontBoundingBoxDescent => 0.0;

  @override
  List<PlaceholderCluster> extractClusters() {
    return <PlaceholderCluster>[PlaceholderCluster(this)];
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is PlaceholderSpan &&
        other.start == start &&
        other.end == end &&
        other.style == style &&
        other.width == width &&
        other.height == height &&
        other.alignment == alignment &&
        other.baseline == baseline &&
        other.baselineOffset == baselineOffset;
  }

  @override
  int get hashCode => Object.hash(start, end, style, width, height, alignment, baseline);
}

/// Wraps Canvas2D `ShapedText` / `GlyphRun` with a fallback to legacy `TextMetrics` / `TextCluster`
/// so layout and painting operate against a single API.
abstract class ShapedText {
  factory ShapedText.shape(DomCanvasRenderingContext2D context, String text) {
    if (browserSupportsShapedText) {
      return _NativeShapedText(context, text);
    }
    return _TextClusterShapedText(context.measureText(text));
  }

  double get width;
  double get fontBoundingBoxAscent;
  double get fontBoundingBoxDescent;
  List<DomGlyphRun> glyphClusters();
  ui.Rect getBounds(int start, int end);
  ui.Rect getSelection(int start, int end);
  void fillGlyphRuns(
    DomCanvasRenderingContext2D context,
    List<DomGlyphRun> runs,
    double x,
    double y,
  );
}

class _NativeShapedText implements ShapedText {
  factory _NativeShapedText(DomCanvasRenderingContext2D context, String text) {
    final DomShapedText shapedText = context.shapeText(text);
    final double? ascent = shapedText.fontBoundingBoxAscent;
    final double? descent = shapedText.fontBoundingBoxDescent;
    if (ascent != null && descent != null) {
      return _NativeShapedText._(shapedText, ascent, descent);
    }
    // TODO(jlavrova): Remove this fallback once Chromium CL 8845845 ships.
    // Blink computes fontBoundingBoxAscent/Descent from the primary font and baseline only, so
    // measuring an empty string avoids shaping the span text a second time.
    final DomTextMetrics fontMetrics = context.measureText('');
    return _NativeShapedText._(
      shapedText,
      fontMetrics.fontBoundingBoxAscent,
      fontMetrics.fontBoundingBoxDescent,
    );
  }

  _NativeShapedText._(this._shapedText, this.fontBoundingBoxAscent, this.fontBoundingBoxDescent);

  final DomShapedText _shapedText;

  @override
  final double fontBoundingBoxAscent;

  @override
  final double fontBoundingBoxDescent;

  @override
  double get width => _shapedText.width;

  @override
  List<DomGlyphRun> glyphClusters() => _shapedText.glyphClusters();

  @override
  ui.Rect getBounds(int start, int end) {
    final DomRectReadOnly box = _shapedText.actualBoundingBox(start, end);
    return ui.Rect.fromLTWH(box.left, box.top, box.width, box.height);
  }

  @override
  ui.Rect getSelection(int start, int end) =>
      _unionDomRects(_shapedText.selectionRects(start, end));

  @override
  void fillGlyphRuns(
    DomCanvasRenderingContext2D context,
    List<DomGlyphRun> runs,
    double x,
    double y,
  ) {
    context.fillGlyphRuns(runs, x, y);
  }
}

class _TextClusterShapedText implements ShapedText {
  _TextClusterShapedText(this._metrics);

  final DomTextMetrics _metrics;

  @override
  double get width => _metrics.width!;

  @override
  double get fontBoundingBoxAscent => _metrics.fontBoundingBoxAscent;

  @override
  double get fontBoundingBoxDescent => _metrics.fontBoundingBoxDescent;

  @override
  List<DomGlyphRun> glyphClusters() => _metrics.getTextClusters();

  @override
  ui.Rect getBounds(int start, int end) {
    final DomRectReadOnly box = _metrics.getActualBoundingBox(start, end);
    return ui.Rect.fromLTWH(box.left, box.top, box.width, box.height);
  }

  @override
  ui.Rect getSelection(int start, int end) =>
      _unionDomRects(_metrics.getSelectionRects(start, end));

  @override
  void fillGlyphRuns(
    DomCanvasRenderingContext2D context,
    List<DomGlyphRun> runs,
    double x,
    double y,
  ) {
    for (final run in runs) {
      context.fillTextCluster(run as DomTextCluster, x, y);
    }
  }
}

ui.Rect _unionDomRects(List<DomRectReadOnly> rects) {
  double minLeft = rects.first.left;
  double minTop = rects.first.top;
  double maxRight = rects.first.right;
  double maxBottom = rects.first.bottom;

  for (var i = 1; i < rects.length; i++) {
    final DomRectReadOnly rect = rects[i];

    minLeft = math.min(minLeft, rect.left);
    minTop = math.min(minTop, rect.top);
    maxRight = math.max(maxRight, rect.right);
    maxBottom = math.max(maxBottom, rect.bottom);
  }

  return ui.Rect.fromLTRB(minLeft, minTop, maxRight, maxBottom);
}

class TextSpan extends ParagraphSpan {
  TextSpan({
    required super.start,
    required super.end,
    required super.style,
    required this.text,
    required this.textDirection,
  });

  final String text;
  // We use TextSpan to get metrics from Chrome in many places,
  // including empty spans (for example when measuring strut) and
  // ellipsis span (which inherits textDirection from the span it attaches to).
  final ui.TextDirection? textDirection;

  late final ShapedText _shapedText = _shape();

  @override
  late final double fontBoundingBoxAscent = _shapedText.fontBoundingBoxAscent;

  @override
  late final double fontBoundingBoxDescent = _shapedText.fontBoundingBoxDescent;

  ShapedText _shape() {
    style.applyToContext(layoutContext);

    // We need to set it up because otherwise in RTL text without textDirection
    // Canvas2D will return all clusters placed right to left starting from 0.
    // Also, we have a separate (possibly, different) textDirection for the ellipsis.
    layoutContext.direction = textDirection == ui.TextDirection.ltr ? 'ltr' : 'rtl';
    return ShapedText.shape(layoutContext, text);
  }

  double advanceWidth() {
    return _shapedText.width;
  }

  @override
  List<TextCluster> extractClusters() {
    final clusters = <TextCluster>[];
    for (final DomGlyphRun run in _shapedText.glyphClusters()) {
      clusters.add(TextCluster(this, run));
    }
    return clusters;
  }

  void fillGlyphRuns(
    DomCanvasRenderingContext2D context,
    List<DomGlyphRun> runs,
    double x,
    double y,
  ) {
    _shapedText.fillGlyphRuns(context, runs, x, y);
  }

  ui.Rect getClusterBounds(TextCluster cluster) {
    return _shapedText.getBounds(cluster.startInSpan, cluster.endInSpan);
  }

  ui.Rect getClusterSelection(TextCluster cluster) {
    return _shapedText.getSelection(cluster.startInSpan, cluster.endInSpan);
  }

  ui.Rect getTextRangeSelectionInBlock(LineBlock block, ui.TextRange textRange) {
    final ui.TextRange physicalRange = block is TextBlock
        ? block.physicalTextRange
        : block.textRange;
    // Let's normalize the ranges against physical content range (excluding \n)
    final ui.TextRange intersect = physicalRange.intersect(textRange);
    if (intersect.isEmpty) {
      return ui.Rect.zero;
    }
    final ui.Rect intersectSelection = _shapedText.getSelection(
      intersect.start - start,
      intersect.end - start,
    );
    return intersectSelection.shift(ui.Offset(block.spanShiftFromLineStart, 0));
  }

  ui.Rect getBlockBounds(TextBlock block) {
    if (block.physicalTextRange.isEmpty) {
      return ui.Rect.fromLTWH(block.shiftFromLineStart, 0.0, 0.0, 0.0);
    }
    final ui.Rect bounds = _shapedText.getBounds(
      block.physicalTextRange.start - start,
      block.physicalTextRange.end - start,
    );
    return ui.Rect.fromLTWH(
      bounds.left + block.spanShiftFromLineStart,
      bounds.top,
      bounds.width,
      bounds.height,
    );
  }

  ui.Rect getBlockSelection(LineBlock block) {
    final ui.TextRange physicalRange = block is TextBlock
        ? block.physicalTextRange
        : block.textRange;
    if (physicalRange.isEmpty) {
      return ui.Rect.fromLTWH(block.shiftFromLineStart, 0.0, 0.0, 0.0);
    }
    // This `selection` is relative to the span, but blocks should be positioned relative to the line.
    final ui.Rect selection = _shapedText.getSelection(
      physicalRange.start - start,
      physicalRange.end - start,
    );

    // TODO(mdebbar): Consider moving this block-aware code to `TextBlock`.

    // `metrics.getSelection` calculates the rect relative to the span. It has no idea about the
    // span's position within the line or the paragraph. In order to make the rect's position relative
    // to the line, we need to add `block.shiftFromLineStart`.
    //
    // See [LineBlock.shiftFromLineStart] for a clarifying diagram.
    return ui.Rect.fromLTWH(
      block.shiftFromLineStart,
      selection.top,
      selection.width,
      selection.height,
    );
  }

  @override
  String toString() {
    return 'TextSpan($start, $end, "$text", $style)';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is TextSpan &&
        other.start == start &&
        other.end == end &&
        other.style == style &&
        other.text == text;
  }

  @override
  int get hashCode => Object.hash(start, end, style, text);
}

/// An implementation of [ui.Paragraph] based on the new Enhanced TextMetrics API.
///
/// See: https://chromestatus.com/feature/5075532483657728
class WebParagraph implements ui.Paragraph {
  WebParagraph(this.paragraphStyle, List<ParagraphSpan> styleSpans, this.text)
    : _styleSpans = styleSpans;

  final WebParagraphStyle paragraphStyle;
  final String text;

  // Spans as pushed through the builder. Only read by _resolveSpans.
  final List<ParagraphSpan> _styleSpans;

  // Paragraph-level UAX #9 regions shared between span splitting and BiDi run extraction.
  late final List<BidiRegion> bidiRegions = canvasKit.Bidi.getBidiRegions(
    text,
    paragraphStyle.textDirection,
  );

  /// Spans split at BiDi region boundaries, each with a single resolved direction.
  late final List<ParagraphSpan> spans = _resolveSpans();

  // Splits text spans at paragraph-level UAX #9 region boundaries so each sub-span has a
  // single resolved textDirection.
  List<ParagraphSpan> _resolveSpans() {
    // Empty or placeholder-only paragraphs have no UAX #9 text regions to split across.
    if (_styleSpans.isEmpty || bidiRegions.isEmpty) {
      return _styleSpans;
    }
    final resolvedSpans = <ParagraphSpan>[];
    var regionIndex = 0;
    for (final ParagraphSpan span in _styleSpans) {
      assert(span.isNotEmpty);
      // Placeholders occupy a single U+FFFC code unit and do not measure text via Canvas2D.
      if (span is PlaceholderSpan) {
        resolvedSpans.add(span);
        continue;
      }
      final textSpan = span as TextSpan;
      // Skip BiDi regions that end before this span (such as regions on preceding placeholders).
      while (regionIndex < bidiRegions.length && bidiRegions[regionIndex].end <= textSpan.start) {
        regionIndex++;
      }
      for (
        var i = regionIndex;
        i < bidiRegions.length && bidiRegions[i].start < textSpan.end;
        i++
      ) {
        final BidiRegion region = bidiRegions[i];
        final int start = math.max(textSpan.start, region.start);
        final int end = math.min(textSpan.end, region.end);
        // UAX #9 even embedding levels resolve to LTR and odd levels to RTL. Assigning the
        // paragraph-resolved direction per sub-span prevents Canvas2D from re-running BiDi in
        // isolation and flipping neutral characters between same-direction spans.
        final ui.TextDirection regionDirection = region.level.isEven
            ? ui.TextDirection.ltr
            : ui.TextDirection.rtl;
        // Reuse the existing TextSpan when it already lies within a single matching BiDi region.
        if (start == textSpan.start &&
            end == textSpan.end &&
            textSpan.textDirection == regionDirection) {
          resolvedSpans.add(textSpan);
        } else {
          resolvedSpans.add(
            TextSpan(
              start: start,
              end: end,
              style: textSpan.style,
              text: text.substring(start, end),
              textDirection: regionDirection,
            ),
          );
        }
      }
    }
    return resolvedSpans;
  }

  @override
  double alphabeticBaseline = 0;

  @override
  bool didExceedMaxLines = false;

  @override
  double height = 0;

  @override
  double ideographicBaseline = 0;

  @override
  double longestLine = 0;

  @override
  double maxIntrinsicWidth = 0;

  @override
  double minIntrinsicWidth = 0;

  @override
  double width = 0;

  double maxLineWidthWithTrailingSpaces = 0; // without trailing spaces it would be longestLine

  List<TextLine> get lines => _layout.lines;

  /// The actual paint bounds of the paragraph.
  late ui.Rect paintBounds;

  @override
  List<ui.TextBox> getBoxesForPlaceholders() => _layout.getBoxesForPlaceholders();

  @override
  List<ui.TextBox> getBoxesForRange(
    int start,
    int end, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) {
    final List<ui.TextBox> result = _layout.getBoxesForRange(
      start,
      end,
      boxHeightStyle,
      boxWidthStyle,
    );
    if (WebParagraphDebug.apiLogging || WebParagraphDebug.logging) {
      WebParagraphDebug.apiTrace(
        'getBoxesForRange($start, $end, $boxHeightStyle, $boxWidthStyle): ${result.map((r) => r.toString()).toList()}',
      );
    }
    return result;
  }

  @override
  ui.TextPosition getPositionForOffset(ui.Offset offset) {
    final ui.TextPosition result = text.isEmpty
        ? const ui.TextPosition(offset: 0)
        : _layout.getPositionForOffset(offset);
    WebParagraphDebug.apiTrace('getPositionForOffset($offset): $result');
    return result;
  }

  @override
  ui.GlyphInfo? getClosestGlyphInfoForOffset(ui.Offset offset) {
    final ui.TextPosition position = getPositionForOffset(offset);
    assert(position.offset != 0 || position.affinity != ui.TextAffinity.upstream);
    final ui.GlyphInfo? result = getGlyphInfoAt(
      position.offset + (position.affinity == ui.TextAffinity.downstream ? 0 : -1),
    );

    if (result == null) {
      WebParagraphDebug.apiTrace(
        'getClosestGlyphInfoForOffset(${offset.dx}, ${offset.dy}): '
        'TextPosition(${position.offset}, ${position.affinity.toString().replaceFirst('TextAffinity.', '')}) Glyph: null',
      );
      return null;
    }
    WebParagraphDebug.apiTrace(
      'getClosestGlyphInfoForOffset(${offset.dx}, ${offset.dy}): '
      'TextPosition(${position.offset}, ${position.affinity.toString().replaceFirst('TextAffinity.', '')} '
      '${result.graphemeClusterLayoutBounds} '
      'TextRange: [${result.graphemeClusterCodeUnitRange.start}:${result.graphemeClusterCodeUnitRange.end}) '
      'TextDirection: ${result.writingDirection.toString().replaceFirst('TextDirection.', '')} ',
    );

    return result;
  }

  @override
  ui.GlyphInfo? getGlyphInfoAt(int codeUnitOffset) {
    if (codeUnitOffset < 0 || codeUnitOffset > text.length) {
      WebParagraphDebug.apiTrace('getGlyphInfoAt($codeUnitOffset): null');
      return null;
    }
    final ui.GlyphInfo? result = _layout.getGlyphInfoAt(codeUnitOffset);
    WebParagraphDebug.apiTrace('getGlyphInfoAt($codeUnitOffset): $result');
    return result;
  }

  @override
  ui.TextRange getWordBoundary(ui.TextPosition position) {
    final int codepointPosition = switch (position.affinity) {
      ui.TextAffinity.upstream => position.offset - 1,
      ui.TextAffinity.downstream => position.offset,
    };
    if (codepointPosition < 0) {
      return ui.TextRange(start: text.length, end: text.length);
    }
    if (codepointPosition >= text.length) {
      return ui.TextRange(start: text.length, end: text.length);
    }
    final ui.TextRange result = _layout.getWordBoundary(codepointPosition);
    WebParagraphDebug.apiTrace('getWordBoundary($position): $result');
    return result;
  }

  @override
  void layout(ui.ParagraphConstraints constraints) {
    _layout.performLayout(constraints.width);
    WebParagraphDebug.apiTrace(
      'layout("$text", ${constraints.width.toStringAsFixed(4)}}): '
      'width=${width.toStringAsFixed(4)} height=${height.toStringAsFixed(4)} '
      'minIntrinsicWidth=${minIntrinsicWidth.toStringAsFixed(4)} maxIntrinsicWidth=${maxIntrinsicWidth.toStringAsFixed(4)} '
      'longestLine=${longestLine.toStringAsFixed(4)} '
      'maxLineWidthWithTrailingSpaces=${maxLineWidthWithTrailingSpaces.toStringAsFixed(4)} lines=${_layout.lines.length}',
    );
  }

  void paint(ui.Canvas canvas, ui.Offset offset) {
    WebParagraphDebug.apiTrace('paint("$text", $offset)');
    _painter.paint(canvas, offset);
  }

  @override
  ui.TextRange getLineBoundary(ui.TextPosition position) {
    final ui.TextRange result = _layout.getLineBoundary(position);
    WebParagraphDebug.apiTrace('getLineBoundary($position): $result');
    return result;
  }

  @override
  List<ui.LineMetrics> computeLineMetrics() {
    final metrics = <ui.LineMetrics>[];
    for (final TextLine line in _layout.lines) {
      metrics.add(line.getMetrics());
    }
    WebParagraphDebug.apiTrace('computeLineMetrics($metrics');
    return metrics;
  }

  @override
  ui.LineMetrics? getLineMetricsAt(int lineNumber) {
    if (lineNumber < 0 || lineNumber >= _layout.lines.length) {
      WebParagraphDebug.apiTrace('getLineMetricsAt(lineNumber): null (out of range)');
      return null;
    }
    WebParagraphDebug.apiTrace(
      'getLineMetricsAt($lineNumber): ${_layout.lines[lineNumber].getMetrics()}',
    );
    return _layout.lines[lineNumber].getMetrics();
  }

  @override
  int get numberOfLines {
    return _layout.lines.length;
  }

  @override
  int? getLineNumberAt(int codeUnitOffset) {
    if (codeUnitOffset < 0 || codeUnitOffset >= text.length) {
      // When the offset is outside of the paragraph's range, we know it doesn't belong to any of
      // the lines.
      WebParagraphDebug.apiTrace('getLineNumberAt($codeUnitOffset): null (out of text range)');
      return null;
    }

    if (_layout.lines.isEmpty || (_layout.lines.last.hardLineBreakRange.end <= codeUnitOffset)) {
      return null;
    }

    // This is the algorithm that works in SkParagraph
    var startLine = 0;
    int endLine = _layout.lines.length - 1;
    while (endLine > startLine) {
      // startLine + 1 <= endLine, so we have startLine <= midLine <= endLine - 1.
      final int midLine = ((endLine + startLine) / 2).floor();
      final TextLine line = _layout.lines[midLine];
      // We need to take into account hard line break, too
      final midLineRange = ui.TextRange(
        start: line.allLineTextRange.start,
        end: line.hardLineBreakRange.end,
      );
      if (codeUnitOffset < midLineRange.start) {
        endLine = midLine - 1;
      } else if (midLineRange.end <= codeUnitOffset) {
        startLine = midLine + 1;
      } else {
        return midLine;
      }
    }
    assert(startLine == endLine);
    return startLine;
  }

  void clearPaintCache() {
    _painter.clearCache();
  }

  bool _disposed = false;

  @override
  void dispose() {
    assert(!_disposed, 'Paragraph has been disposed.');
    clearPaintCache();
    _disposed = true;
  }

  @override
  bool get debugDisposed {
    bool? result;
    assert(() {
      result = _disposed;
      return true;
    }());

    if (result != null) {
      return result!;
    }

    throw StateError('Paragraph.debugDisposed is only available when asserts are enabled.');
  }

  TextLayout getLayout() {
    return _layout;
  }

  String getText(int start, int end) {
    if (text.isEmpty) {
      return text;
    }
    assert(start >= 0);
    assert(end <= text.length);
    return text.substring(start, end);
  }

  late final TextLayout _layout = TextLayout(this);
  late final WebParagraphPainter _painter = renderer.createWebParagraphPainter(this);

  /// The painter used to render this paragraph, exposed for testing.
  @visibleForTesting
  WebParagraphPainter get debugPainter => _painter;

  /// The number of times this paragraph has been rasterized, exposed for testing.
  @visibleForTesting
  int get debugRasterizeCount => _painter.debugRasterizeCount;
}

class WebLineMetrics implements ui.LineMetrics {
  @override
  double get ascent => 0.0;

  @override
  double get descent => 0.0;

  @override
  double get unscaledAscent => 0.0;

  @override
  bool get hardBreak => false;

  @override
  double get baseline => 0.0;

  @override
  double get height => 0.0;

  @override
  double get left => 0.0;

  @override
  double get width => 0.0;

  @override
  int get lineNumber => 0;

  @override
  int get hashCode => Object.hash(
    hardBreak,
    ascent,
    descent,
    unscaledAscent,
    height,
    width,
    left,
    baseline,
    lineNumber,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is WebLineMetrics &&
        other.hardBreak == hardBreak &&
        other.ascent == ascent &&
        other.descent == descent &&
        other.unscaledAscent == unscaledAscent &&
        other.height == height &&
        other.width == width &&
        other.left == left &&
        other.baseline == baseline &&
        other.lineNumber == lineNumber;
  }

  @override
  String toString() {
    var result = super.toString();
    assert(() {
      result =
          'LineMetrics(hardBreak: $hardBreak, '
          'ascent: $ascent, '
          'descent: $descent, '
          'unscaledAscent: $unscaledAscent, '
          'height: $height, '
          'width: $width, '
          'left: $left, '
          'baseline: $baseline, '
          'lineNumber: $lineNumber)';
      return true;
    }());
    return result;
  }
}

class WebParagraphBuilder implements ui.ParagraphBuilder {
  WebParagraphBuilder(ui.ParagraphStyle paragraphStyle)
    : _paragraphStyle = paragraphStyle as WebParagraphStyle,
      _styleStack = <StyleNode>[RootStyleNode(paragraphStyle)];

  final WebParagraphStyle _paragraphStyle;

  final _spans = <ParagraphSpan>[];
  final List<StyleNode> _styleStack;

  final StringBuffer _fullTextBuffer = StringBuffer();

  WebTextStyle? _spanStyle;
  StringBuffer _spanTextBuffer = StringBuffer();

  WebTextStyle get _currentStyle => _styleStack.last.mergedStyle();

  @override
  void addPlaceholder(
    double width,
    double height,
    ui.PlaceholderAlignment alignment, {
    double scale = 1.0,
    double? baselineOffset,
    ui.TextBaseline? baseline,
  }) {
    WebParagraphDebug.apiTrace(
      'WebParagraphBuilder.addPlaceholder('
      'width: $width, height: $height, alignment: $alignment, '
      'scale: $scale, baselineOffset: $baselineOffset, baseline: $baseline',
    );

    assert(
      !(alignment == ui.PlaceholderAlignment.aboveBaseline ||
              alignment == ui.PlaceholderAlignment.belowBaseline ||
              alignment == ui.PlaceholderAlignment.baseline) ||
          baseline != null,
    );

    _closeTextSpan();

    final int start = _fullTextBuffer.length;
    addText(kPlaceholderChar);
    final int end = _fullTextBuffer.length;

    _spans.add(
      PlaceholderSpan(
        start: start,
        end: end,
        style: _currentStyle,
        width: width * scale,
        height: height * scale,
        alignment: alignment,
        baseline: baseline ?? ui.TextBaseline.alphabetic,
        baselineOffset: (baselineOffset ?? height) * scale,
      ),
    );

    _resetTextSpan();

    _placeholderCount++;
    _placeholderScales.add(scale);
  }

  @override
  void addText(String text) {
    if (text.isEmpty) {
      return;
    }

    if (_shouldCloseTextSpan()) {
      _closeTextSpan();
    }

    // Remember the style that the span started at.
    _spanStyle = _currentStyle;
    _spanTextBuffer.write(text);

    _fullTextBuffer.write(text);
  }

  bool _shouldCloseTextSpan() {
    if (_spanStyle == null) {
      // No span has started yet, there's nothing to close.
      return false;
    }

    // When the current style is different from the style of the span being built, then we
    // should close that span and start a new one.
    return _spanStyle != _currentStyle;
  }

  void _closeTextSpan() {
    if (_spanStyle == null) {
      // No span has started yet, there's nothing to close.
      return;
    }

    assert(_spanTextBuffer.isNotEmpty);
    _spans.add(
      TextSpan(
        start: _fullTextBuffer.length - _spanTextBuffer.length,
        end: _fullTextBuffer.length,
        style: _spanStyle!,
        text: _spanTextBuffer.toString(),
        textDirection: _paragraphStyle.textDirection,
      ),
    );

    _resetTextSpan();
  }

  void _resetTextSpan() {
    _spanStyle = null;
    _spanTextBuffer = StringBuffer();
  }

  @override
  WebParagraph build() {
    _closeTextSpan();
    final text = _fullTextBuffer.toString();

    final paragraph = WebParagraph(_paragraphStyle, _spans, text);
    if (WebParagraphDebug.apiLogging) {
      WebParagraphDebug.apiTrace('WebParagraphBuilder.build(): "$text" ${_spans.length}');
      for (var i = 0; i < _spans.length; ++i) {
        WebParagraphDebug.log('$i: ${_spans[i]}');
      }
    }
    return paragraph;
  }

  @override
  int get placeholderCount => _placeholderCount;
  int _placeholderCount = 0;

  @override
  List<double> get placeholderScales => _placeholderScales;
  final List<double> _placeholderScales = <double>[];

  @override
  void pop() {
    // Don't pop the the first style node that represents `paragraphStyle`.
    if (_styleStack.length > 1) {
      _styleStack.removeLast();
    }
  }

  @override
  void pushStyle(ui.TextStyle textStyle) {
    final ChildStyleNode newNode = _styleStack.last.createChild(textStyle as WebTextStyle);
    _styleStack.add(newNode);
  }
}

/// Represents a node in the tree of text styles pushed to [ui.ParagraphBuilder].
///
/// The [ui.ParagraphBuilder.pushStyle] and [ui.ParagraphBuilder.pop] operations
/// represent the entire tree of styles in the paragraph. In our implementation,
/// we don't need to keep the entire tree structure in memory. At any point in
/// time, we only need a stack of nodes that represent the current branch in the
/// tree. The items in the stack are [StyleNode] objects.
abstract class StyleNode {
  /// Create a child for this style node.
  ///
  /// We are not creating a tree structure, hence there's no need to keep track
  /// of the children.
  ChildStyleNode createChild(WebTextStyle style) {
    return ChildStyleNode(parent: this, style: style);
  }

  WebTextStyle? _cachedMergedStyle;

  /// Generates the final text style to be applied to the text span.
  ///
  /// The resolved text style is equivalent to the entire ascendent chain of
  /// parent style nodes.
  WebTextStyle mergedStyle() {
    return _cachedMergedStyle ??= WebTextStyle(
      color: _color,
      decoration: _decoration,
      decorationColor: _decorationColor,
      decorationStyle: _decorationStyle,
      decorationThickness: _decorationThickness,
      fontWeight: _fontWeight,
      fontStyle: _fontStyle,
      textBaseline: _textBaseline,
      fontFamily: _fontFamily,
      fontFamilyFallback: _fontFamilyFallback,
      fontFeatures: _fontFeatures,
      fontVariations: _fontVariations,
      fontSize: _fontSize,
      letterSpacing: _letterSpacing,
      wordSpacing: _wordSpacing,
      height: _height,
      leadingDistribution: _leadingDistribution,
      locale: _locale,
      background: _background,
      foreground: _foreground,
      shadows: _shadows,
    );
  }

  ui.Color? get _color;
  ui.TextDecoration? get _decoration;
  ui.Color? get _decorationColor;
  ui.TextDecorationStyle? get _decorationStyle;
  double? get _decorationThickness;
  ui.FontWeight? get _fontWeight;
  ui.FontStyle? get _fontStyle;
  ui.TextBaseline? get _textBaseline;
  String get _fontFamily;
  List<String>? get _fontFamilyFallback;
  List<ui.FontFeature>? get _fontFeatures;
  List<ui.FontVariation>? get _fontVariations;
  double get _fontSize;
  double? get _letterSpacing;
  double? get _wordSpacing;
  double? get _height;
  ui.TextLeadingDistribution? get _leadingDistribution;
  ui.Locale? get _locale;
  ui.Paint? get _background;
  ui.Paint? get _foreground;
  List<ui.Shadow>? get _shadows;
}

/// Represents a non-root [StyleNode].
class ChildStyleNode extends StyleNode {
  /// Creates a [ChildStyleNode] with the given [parent] and [style].
  ChildStyleNode({required this.parent, required this.style});

  /// The parent node to be used when resolving text styles.
  final StyleNode parent;

  /// The text style associated with the current node.
  final WebTextStyle style;

  // Read these properties from the TextStyle associated with this node. If the
  // property isn't defined, go to the parent node.

  @override
  ui.Color? get _color => style.color ?? parent._color;

  @override
  ui.TextDecoration? get _decoration => style.decoration ?? parent._decoration;

  @override
  ui.Color? get _decorationColor => style.decorationColor ?? parent._decorationColor;

  @override
  ui.TextDecorationStyle? get _decorationStyle => style.decorationStyle ?? parent._decorationStyle;

  @override
  double? get _decorationThickness => style.decorationThickness ?? parent._decorationThickness;

  @override
  ui.FontWeight? get _fontWeight => style.fontWeight ?? parent._fontWeight;

  @override
  ui.FontStyle? get _fontStyle => style.fontStyle ?? parent._fontStyle;

  @override
  ui.TextBaseline? get _textBaseline => style.textBaseline ?? parent._textBaseline;

  @override
  List<String>? get _fontFamilyFallback => style.fontFamilyFallback ?? parent._fontFamilyFallback;

  @override
  List<ui.FontFeature>? get _fontFeatures => style.fontFeatures ?? parent._fontFeatures;

  @override
  List<ui.FontVariation>? get _fontVariations => style.fontVariations ?? parent._fontVariations;

  @override
  double get _fontSize => style.fontSize ?? parent._fontSize;

  @override
  double? get _letterSpacing => style.letterSpacing ?? parent._letterSpacing;

  @override
  double? get _wordSpacing => style.wordSpacing ?? parent._wordSpacing;

  // Preserve `style.height` as-is (including `ui.kTextHeightNone`) so a child
  // span can explicitly override a non-null parent height and disable the
  // height multiplier during layout.
  @override
  double? get _height => style.height ?? parent._height;

  @override
  ui.TextLeadingDistribution? get _leadingDistribution =>
      style.leadingDistribution ?? parent._leadingDistribution;

  @override
  ui.Locale? get _locale => style.locale ?? parent._locale;

  @override
  ui.Paint? get _background => style.background ?? parent._background;

  @override
  ui.Paint? get _foreground => style.foreground ?? parent._foreground;

  @override
  List<ui.Shadow>? get _shadows => style.shadows ?? parent._shadows;

  // Font family is slightly different from the other properties above. It's
  // never null on the TextStyle object, so we use `isFontFamilyProvided` to
  // check if font family is defined or not.
  @override
  String get _fontFamily => style.fontFamily ?? parent._fontFamily;
}

/// The root style node for the paragraph.
///
/// The style of the root is derived from a [ui.ParagraphStyle] and is the root
/// style for all spans in the paragraph.
class RootStyleNode extends StyleNode {
  /// Creates a [RootStyleNode] from [paragraphStyle].
  RootStyleNode(WebParagraphStyle paragraphStyle) : style = paragraphStyle.textStyle;

  /// The style for the current node.
  final WebTextStyle style;

  @override
  ui.Color? get _color => null;

  @override
  ui.TextDecoration? get _decoration => null;

  @override
  ui.Color? get _decorationColor => null;

  @override
  ui.TextDecorationStyle? get _decorationStyle => null;

  @override
  double? get _decorationThickness => null;

  @override
  ui.FontWeight? get _fontWeight => style.fontWeight;
  @override
  ui.FontStyle? get _fontStyle => style.fontStyle;

  @override
  ui.TextBaseline? get _textBaseline => null;

  @override
  String get _fontFamily => style.fontFamily ?? StyleManager.defaultFontFamily;

  @override
  List<String>? get _fontFamilyFallback => null;

  @override
  List<ui.FontFeature>? get _fontFeatures => null;

  @override
  List<ui.FontVariation>? get _fontVariations => null;

  @override
  double get _fontSize => style.fontSize ?? StyleManager.defaultFontSize;

  @override
  double? get _letterSpacing => null;

  @override
  double? get _wordSpacing => null;

  @override
  double? get _height => style.height;

  // Inherit the default leadingDistribution from ParagraphStyle.textHeightBehavior.
  @override
  ui.TextLeadingDistribution? get _leadingDistribution => style.leadingDistribution;

  @override
  ui.Locale? get _locale => style.locale;

  @override
  ui.Paint? get _background => style.background ?? ui.Paint()
    ..color = const ui.Color(0x00000000);

  @override
  ui.Paint? get _foreground => null;

  @override
  List<ui.Shadow>? get _shadows => null;
}
