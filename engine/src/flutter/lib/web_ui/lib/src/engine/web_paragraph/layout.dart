// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ui/ui.dart' as ui;

import '../canvaskit/canvaskit_api.dart';
import '../dom.dart';
import '../view_embedder/style_manager.dart';
import 'bidi.dart';
import 'code_unit_flags.dart';
import 'debug.dart';
import 'paragraph.dart';
import 'wrapper.dart';

/// Performs layout on a [WebParagraph].
///
/// It uses a [DomHTMLCanvasElement] to get text information
class TextLayout {
  TextLayout(this.paragraph);

  final WebParagraph paragraph;

  static const epsilon = 0.001;
  bool _isFirstLayout = true;

  late final AllCodeUnitFlags codeUnitFlags;
  final bidiRuns = <BidiRun>[];
  final lines = <TextLine>[];

  final allClusters = <WebCluster>[];
  late final _mapping = _TextClusterMapping(paragraph.text.length + 1, allClusters);

  // This list will be filled only if needed and AFTER line breaking
  // when we know the text style that will be used for ellipsis
  List<WebCluster> ellipsisClusters = <WebCluster>[];
  int? _ellipsisBidiLevel;

  // The hyphen for each soft hyphen break, keyed by the index of the cluster
  // after the soft hyphen. Shaped on first use and kept across layouts.
  final _softHyphens = <int, SoftHyphen?>{};

  void performLayout(double width) {
    // TODO(jlavrova): IMPLEMENT:
    // I suggest with go with the general code flow for an empty text
    /*
    if (paragraph.text.isEmpty) {
      // TODO(mdebbar): IMPLEMENT:
      // We need to populate at least `height` here.
      // I think we may need to ensure there's at least one span. The span's style should match the
      // last effective style when `build()` is called.
      //
      // Julia said calling measureText with an empty string also works!!
      // metrics = measureText('');
      return;
    }
    */
    // TODO(jlavrova): IMPLEMENT:
    // Skip layout if `width` is the same as the last layout.
    // TODO(jlavrova): IMPLEMENT:
    // Skip layout if `width` is greater than `maxIntrinsicWidth`.

    // Some things are only computed once, and reused in future layouts.
    if (_isFirstLayout) {
      _isFirstLayout = false;

      codeUnitFlags = AllCodeUnitFlags(paragraph.text);
      extractTextClusters();
      calculateStrutMetrics();
      extractBidiRuns();
    }

    // Wrapping text into lines is required on every layout.
    wrapText(width);
    formatLines(width);
    _paintBounds = null;

    // TODO(jlavrova): Optimize. If lines are the same as the previous layout, we don't need to
    // clear the paint cache.
    paragraph.clearPaintCache();
  }

  ui.Rect? _paintBounds;

  /// The actual paint bounds of the paragraph, measured on first use after each layout.
  ui.Rect get paintBounds {
    // An empty paragraph has no paint bounds: painting it is a bug in the painting pipeline, so
    // fail loudly here instead of returning a zero rect.
    if (paragraph.text.isEmpty) {
      throw StateError('An empty paragraph has no paint bounds');
    }
    // Before the first layout there are no lines, which would yield an inverted infinite rect.
    assert(!_isFirstLayout, 'paintBounds read before the first layout');
    // Calculate the actual paint bounds of the paragraph.
    return _paintBounds ??= _calculatePaintBounds();
  }

  void calculateStrutMetrics() {
    if (paragraph.paragraphStyle.strutStyle != null) {
      paragraph.paragraphStyle.strutStyle?.calculateMetrics();
    }
  }

  void extractTextClusters() {
    assert(allClusters.isEmpty);

    // Spans are in logical order and single-run spans emit clusters in ascending start order, so
    // track monotonic start offsets during insertion and only sort when a multi-run BiDi span
    // emits clusters out of logical order.
    var isSorted = true;
    var previousStart = -1;
    for (final ParagraphSpan span in paragraph.spans) {
      assert(span.isNotEmpty);
      for (final WebCluster cluster in span.extractClusters()) {
        final int start = cluster.start;
        // Multi-run BiDi spans emit clusters in visual run order rather than logical order.
        if (start < previousStart) {
          isSorted = false;
        }
        previousStart = start;
        allClusters.add(cluster);
      }
    }
    if (!isSorted) {
      allClusters.sort((a, b) => a.start.compareTo(b.start));
    }
    // The browser gives some invisible characters, such as a soft hyphen (U+00AD) or a zero
    // width space (U+200B), no cluster of their own. Map each of those code units to the
    // cluster before it (or the first cluster, at the start of the text), so that text ranges
    // that include them still map to cluster ranges in order.
    var unmappedStart = 0;
    for (var i = 0; i < allClusters.length; ++i) {
      final WebCluster cluster = allClusters[i];
      for (var j = unmappedStart; j < cluster.start; ++j) {
        _mapping.add(textIndex: j, clusterIndex: math.max(i - 1, 0));
      }
      for (int j = cluster.start; j < cluster.end; ++j) {
        _mapping.add(textIndex: j, clusterIndex: i);
      }
      unmappedStart = math.max(unmappedStart, cluster.end);
    }
    for (var j = unmappedStart; j < paragraph.text.length; ++j) {
      _mapping.add(textIndex: j, clusterIndex: math.max(allClusters.length - 1, 0));
    }

    // One more dummy element in the end to avoid extra checks
    // For empty space we need to keep this empty span -
    // it has some metrics (like ascent/descent) that we need to keep
    final emptySpan = TextSpan(
      start: paragraph.text.length,
      end: paragraph.text.length,
      style: paragraph.spans.isEmpty
          ? paragraph.paragraphStyle.textStyle
          : paragraph.spans.last.style,
      text: '',
      textDirection: paragraph.paragraphStyle.textDirection,
    );
    allClusters.add(EmptyCluster(emptySpan));
    _mapping.add(textIndex: paragraph.text.length, clusterIndex: allClusters.length - 1);

    if (WebParagraphDebug.logging) {
      _debugPrintMappings('Mappings');
    }
  }

  int getEllipsisBidiLevel() {
    if (paragraph.paragraphStyle.ellipsis == null) {
      _ellipsisBidiLevel = 0;
    } else if (_ellipsisBidiLevel == null) {
      final List<BidiRegion> regions = canvasKit.Bidi.getBidiRegions(
        paragraph.paragraphStyle.ellipsis!,
        ui.TextDirection.ltr,
      );
      assert(
        regions.isNotEmpty && regions.length == 1,
        'The entire ellipsis must have the same text direction',
      );
      _ellipsisBidiLevel = regions.first.level;
    }
    return _ellipsisBidiLevel!;
  }

  /// Returns the hyphen drawn if a line breaks before the cluster at
  /// [clusterIndex], or null if that break is not at a soft hyphen (U+00AD)
  /// or no hyphen is drawn there.
  ///
  /// Like SkParagraph, no hyphen is drawn for a soft hyphen at the end of the
  /// text, or when [WebParagraphStyle.softHyphenString] is null or empty.
  SoftHyphen? softHyphenBefore(int clusterIndex) {
    // The last cluster is the artificial end of text.
    if (clusterIndex <= 0 || clusterIndex >= allClusters.length - 1) {
      return null;
    }
    // The browser gives the soft hyphen no cluster of its own, so check the
    // code unit just before the break.
    final int softHyphenOffset = allClusters[clusterIndex].start - 1;
    if (paragraph.text.codeUnitAt(softHyphenOffset) != 0x00AD) {
      return null;
    }
    return _softHyphens.putIfAbsent(
      clusterIndex,
      () => _shapeSoftHyphen(clusterIndex, softHyphenOffset),
    );
  }

  SoftHyphen? _shapeSoftHyphen(int clusterIndex, int softHyphenOffset) {
    final String? hyphen = paragraph.paragraphStyle.softHyphenString;
    if (hyphen == null || hyphen.isEmpty) {
      return null;
    }
    // The hyphen takes the style of the soft hyphen, and the direction of the
    // text it ends.
    final ParagraphSpan span = paragraph.spans.firstWhere(
      (ParagraphSpan span) => span.start <= softHyphenOffset && softHyphenOffset < span.end,
    );
    final int bidiLevel = bidiRuns
        .firstWhere((BidiRun run) => run.clusterRange.overlapsWith(clusterIndex - 1, clusterIndex))
        .bidiLevel;
    final hyphenSpan = TextSpan(
      start: 0,
      end: hyphen.length,
      style: span.style,
      text: hyphen,
      textDirection: bidiLevel.isEven ? ui.TextDirection.ltr : ui.TextDirection.rtl,
    );
    return SoftHyphen(
      hyphenSpan,
      bidiLevel,
      ui.TextRange(start: softHyphenOffset, end: softHyphenOffset + 1),
    );
  }

  void extractBidiRuns() {
    assert(bidiRuns.isEmpty);

    // Reuse the paragraph-level BiDi regions already computed for cluster extraction.
    for (final BidiRegion region in paragraph.bidiRegions) {
      // Regions operate in text indexes, not cluster indexes (one cluster can contain several text points)
      // We need to convert one into another
      final ClusterRange clusterRange = _mapping.toClusterRange(region.start, region.end);
      if (clusterRange.isEmpty) {
        // A bidi region containing only clusterless characters (such as a standalone directional
        // mark or soft hyphen) owns no clusters and produces no visual run.
        continue;
      }
      final run = BidiRun(clusterRange, region.level);
      bidiRuns.add(run);
    }
  }

  void _debugPrintMappings(String header) {
    WebParagraphDebug.log(
      'Mappings ($header): ${_mapping._clusters.length} ${_mapping._textToCluster.length}',
    );
    for (var i = 0; i < _mapping._textToCluster.length; i++) {
      final int clusterIndex = _mapping._textToCluster[i];
      final WebCluster cluster = _mapping._clusters[clusterIndex];
      WebParagraphDebug.log('mappings[$i] => $clusterIndex [${cluster.start}:${cluster.end})');
    }
  }

  void wrapText(double width) {
    lines.clear();
    // Truncation state belongs to the previous width; a wider layout may fit within maxLines.
    ellipsisClusters = <WebCluster>[];
    paragraph.didExceedMaxLines = false;

    // A paragraph that is empty or contains only characters without clusters has only the
    // trailing EmptyCluster and produces no lines.
    if (allClusters.length == 1) {
      // Empty text still has to have some metrics
      paragraph.width = width;
      paragraph.maxIntrinsicWidth = 0;
      paragraph.minIntrinsicWidth = 0;
      paragraph.longestLine = double.negativeInfinity;
      paragraph.maxLineWidthWithTrailingSpaces = double.negativeInfinity;
      paragraph.height = _mapping._clusters.last.advance.height;
      // This is not 100% correct but we have no text to measure the baselines from
      paragraph.alphabeticBaseline = _mapping._clusters.first.advance.height;
      paragraph.ideographicBaseline = _mapping._clusters.first.advance.height;
      return;
    }

    final wrapper = TextWrapper(this);
    wrapper.breakLines(width);
    paragraph.width = width;
    paragraph.maxIntrinsicWidth = wrapper.maxIntrinsicWidth;
    paragraph.minIntrinsicWidth = wrapper.minIntrinsicWidth;
    paragraph.longestLine = wrapper.longestLine;
    paragraph.maxLineWidthWithTrailingSpaces = wrapper.maxLineWidthWithTrailingSpaces;
    paragraph.height = wrapper.height;
    // It's exactly how it's implemented in SkParagraph
    // but it only makes sense if we have one line
    paragraph.alphabeticBaseline = lines.first.fontBoundingBoxAscent;
    paragraph.ideographicBaseline = lines.first.height;
  }

  double addLine(
    ClusterRange contentClusterRange,
    ClusterRange whitespaceClusterRange,
    ClusterRange hardlineClusterRange,
    double top, {
    required bool isSyntheticEmptyLine,
    required bool isLastLine,
    SoftHyphen? softHyphen,
  }) {
    assert(contentClusterRange.end == whitespaceClusterRange.start);
    assert(whitespaceClusterRange.end == hardlineClusterRange.start);
    if (WebParagraphDebug.logging) {
      final String allLineText = paragraph.getText(
        contentClusterRange.start,
        whitespaceClusterRange.end,
      );
      WebParagraphDebug.log(
        'LINE "$allLineText" clusters:$contentClusterRange+$whitespaceClusterRange+$hardlineClusterRange',
      );
    }
    // Prepare ellipsis block in case we need to get metrics for it
    EllipsisBlock? ellipsisBlock;
    if (ellipsisClusters.isNotEmpty) {
      final ellipsisSpan = TextSpan(
        start: ellipsisClusters.first.start,
        end: ellipsisClusters.last.end,
        style: ellipsisClusters.first.style,
        text: paragraph.paragraphStyle.ellipsis!,
        textDirection: _ellipsisBidiLevel!.isEven ? ui.TextDirection.ltr : ui.TextDirection.rtl,
      );
      ellipsisBlock = EllipsisBlock(
        ellipsisSpan,
        _ellipsisBidiLevel!,
        ClusterRange(start: 0, end: ellipsisSpan.size),
        ui.TextRange(start: 0, end: ellipsisSpan.text.length),
        ui.TextRange(start: 0, end: ellipsisSpan.text.length),
        0.0,
        0.0,
      );
    }

    // Arrange line vertically, calculate metrics and bounds.
    // Leading clusterless characters (at offset 0 or right after a hard line break) map to the
    // first visible cluster after them, so start the line's text range where the previous line's
    // hard break ended (or at 0 for the first line) to keep line ranges contiguous.
    final int lineStart = lines.isEmpty ? 0 : lines.last.hardLineBreakRange.end;
    final ui.TextRange rawContentTextRange = _mapping.toTextRange(contentClusterRange);
    final contentTextRange = ui.TextRange(
      start: math.min(lineStart, rawContentTextRange.start),
      end: rawContentTextRange.end,
    );
    final ui.TextRange whitespaceTextRange = _mapping.toTextRange(whitespaceClusterRange);
    final ui.TextRange hardlineTextRange = _mapping.toTextRange(hardlineClusterRange);
    // A line includes the trailing newline if it has a hard line break that
    // reaches the artificial EOF cluster at the end of the paragraph.
    // Unlike `isSyntheticEmptyLine` (the artificial line added *after* `\n`),
    // `includesTrailingNewline` applies to the content line ending with `\n`,
    // telling `allTextRange` to encompass `\n` for `getLineBoundary`.
    final bool includesTrailingNewline =
        hardlineClusterRange.isNotEmpty && hardlineClusterRange.end == allClusters.length - 1;
    final allTextRange = ui.TextRange(
      start: contentTextRange.start,
      // Use hardlineTextRange.start rather than whitespaceTextRange.end so clusterless characters
      // following trailing spaces are included in this line's text range.
      end: includesTrailingNewline ? hardlineTextRange.end : hardlineTextRange.start,
    );
    // TODO(jlavrova): Should we use a TextLineBuilder pattern instead?
    final line = TextLine(
      contentClusterRange,
      whitespaceClusterRange,
      hardlineClusterRange,
      lines.length,
      contentTextRange,
      whitespaceTextRange,
      hardlineTextRange,
      allTextRange,
      isSyntheticEmptyLine: isSyntheticEmptyLine,
      includesTrailingNewline: includesTrailingNewline,
    );

    if (isSyntheticEmptyLine) {
      // A synthetic line after a trailing newline has no text blocks of its own
      // and inherits the preceding line's vertical metrics (like SkParagraph's fEndLine).
      if (lines.isNotEmpty) {
        line.inheritMetricsFrom(lines.last);
      }
      return _finishLine(
        line,
        top: top,
        width: 0.0,
        trailingSpacesWidth: 0.0,
        isLastLine: isLastLine,
      );
    }

    // Get logical bidi levels belonging to the line.
    var overlapStart = -1; // Inclusive
    var overlapEnd = -1; // Exclusive
    for (var i = 0; i < bidiRuns.length; i++) {
      final BidiRun bidiRun = bidiRuns[i];
      final bool isOverlapping = bidiRun.clusterRange.overlapsWith(
        contentClusterRange.start,
        hardlineClusterRange.end,
      );

      final bool isFirstOverlap = isOverlapping && overlapStart == -1;
      if (isFirstOverlap) {
        overlapStart = i;
      }

      final bool isDoneOverlapping = !isOverlapping && overlapStart > -1;
      if (isDoneOverlapping) {
        overlapEnd = i;
        break;
      }
    }

    if (overlapStart == -1) {
      // The overlap starts from the beginning of the text.
      overlapStart = 0;
    }
    if (overlapEnd == -1) {
      // The overlap continued until the end of text.
      overlapEnd = bidiRuns.length;
    }
    final Iterable<BidiRun> lineVisualRuns = bidiRuns.inVisualOrder(overlapStart, overlapEnd);

    // We need to take the VISUALLY first cluster on the line (in case of LTR/RTL it could be anywhere)
    // and shift all runs for this line so this first cluster starts from 0
    // Break the line into the blocks that belong to the same bidi run (monodirectional text) and to the same style block (the same text metrics)
    var trailingSpacesWidth = 0.0;
    // Like SkParagraph, a hyphen at a soft hyphen break goes at the end of the line in the
    // paragraph's direction, not next to the text it ends. A line with an ellipsis has none.
    final SoftHyphen? lineSoftHyphen = ellipsisBlock == null ? softHyphen : null;
    final isRtlParagraph = paragraph.paragraphStyle.textDirection == ui.TextDirection.rtl;
    // In an RTL paragraph the hyphen block goes at the left edge of the line, so it can be
    // built now.
    final SoftHyphenBlock? rtlSoftHyphenBlock = isRtlParagraph && lineSoftHyphen != null
        ? SoftHyphenBlock(lineSoftHyphen, 0.0)
        : null;
    // In case we attach the ellipsis or hyphen block at the left (RTL paragraph) we need to
    // reserve its width
    var blockShiftFromLineStart = 0.0;
    if (isRtlParagraph) {
      blockShiftFromLineStart = (ellipsisBlock ?? rtlSoftHyphenBlock)?.advance.width ?? 0.0;
    }
    for (final bidiRun in lineVisualRuns) {
      // We (almost always true) assume that trailing whitespaces do not affect the line height.
      // Let's keep it as is.
      final ClusterRange textIntersection = bidiRun.clusterRange.intersect(contentClusterRange);
      final ClusterRange whitespacesIntersection = bidiRun.clusterRange.intersect(
        whitespaceClusterRange,
      );
      final ClusterRange hardlineRangeIntersection = bidiRun.clusterRange.intersect(
        hardlineClusterRange,
      );

      assert(() {
        // One of the intersections must be non-empty
        return textIntersection.isNotEmpty ||
            whitespacesIntersection.isNotEmpty ||
            hardlineRangeIntersection.isNotEmpty;
      }());

      // We cannot ignore whitespaces or newlines because they are expected to be counted in some query apis (getBoxesForRange)
      final ClusterRange fullIntersection = textIntersection
          .merge(whitespacesIntersection)
          .merge(hardlineRangeIntersection);
      final ClusterRange physicalIntersection = textIntersection.merge(whitespacesIntersection);

      // This is the part of the line that intersects with the `bidiRun` being processed now.
      final ui.TextRange bidiLineTextRange = _mapping.toTextRange(fullIntersection);
      final ui.TextRange bidiLinePhysicalTextRange = _mapping.toTextRange(physicalIntersection);
      final ui.TextRange bidiWhitespacesTextRange =
          whitespacesIntersection.start < whitespacesIntersection.end
          ? _mapping.toTextRange(whitespacesIntersection)
          : ui.TextRange.empty;

      if (WebParagraphDebug.logging) {
        WebParagraphDebug.log(
          'Run: "${paragraph.getText(bidiLineTextRange.start, bidiLineTextRange.end)}" '
          '${bidiRun.clusterRange} & $contentClusterRange = $fullIntersection textRange:$bidiLineTextRange',
        );
      }

      // Within an RTL BiDi run, logical spans progress from right to left, so iterate
      // in reverse logical order to append visual blocks from left to right.
      for (final ParagraphSpan span in bidiRun.isLtr ? paragraph.spans : paragraph.spans.reversed) {
        final bool isOverlapping = bidiLineTextRange.overlapsWith(span.start, span.end);

        if (!isOverlapping) {
          continue;
        }

        // This is the intersection of the bidi region + line + span.
        final ui.TextRange bidiLineSpanTextRange = bidiLineTextRange.intersect(span);
        final ui.TextRange rawPhysicalTextRange = bidiLinePhysicalTextRange.intersect(span);
        // Disjoint intersections produce start > end; keep collapsed ranges within span bounds.
        final bidiLineSpanPhysicalTextRange = rawPhysicalTextRange.start <= rawPhysicalTextRange.end
            ? rawPhysicalTextRange
            : ui.TextRange.collapsed(bidiLineSpanTextRange.start);
        final ClusterRange bidiLineSpanRange = _mapping.toClusterRange(
          bidiLineSpanTextRange.start,
          bidiLineSpanTextRange.end,
        );
        if (bidiLineSpanRange.isEmpty) {
          // A span slice containing only clusterless characters (such as a standalone U+00AD or
          // U+200B span) has no clusters to measure or paint on this line.
          continue;
        }
        final LineBlock block;
        final double blockWidth;
        if (span is PlaceholderSpan) {
          assert(bidiLineSpanRange.size == 1);
          line.visualBlocks.add(
            block = PlaceholderBlock(
              span,
              bidiRun.bidiLevel,
              bidiLineSpanRange,
              bidiLineSpanTextRange,
              blockShiftFromLineStart,
            ),
          );
          blockWidth = span.width;
        } else {
          final textSpan = span as TextSpan;
          final ClusterRange physicalClusterRange = bidiLineSpanPhysicalTextRange.isNotEmpty
              ? _mapping.toClusterRange(
                  bidiLineSpanPhysicalTextRange.start,
                  bidiLineSpanPhysicalTextRange.end,
                )
              : bidiLineSpanRange;
          final WebCluster firstVisualClusterInBlock = bidiRun.isLtr
              ? allClusters[physicalClusterRange.start]
              : allClusters[physicalClusterRange.end - 1];
          final double blockShiftFromSpanStart = firstVisualClusterInBlock.advance.left;
          // A re-layout only rearranges clusters measured once per span, so the block advance
          // comes from their cached selection rects unless negative spacing inverted cluster order.
          final ui.Rect? blockAdvance;
          if (textSpan.hasNonMonotonicNegativeSpacing) {
            blockAdvance = null;
          } else {
            final ui.Rect blockSelection = bidiLineSpanPhysicalTextRange.isEmpty
                ? ui.Rect.zero
                : _clusterSelection(physicalClusterRange);
            blockAdvance = ui.Rect.fromLTWH(
              blockShiftFromLineStart,
              blockSelection.top,
              blockSelection.width,
              blockSelection.height,
            );
          }
          line.visualBlocks.add(
            block = TextBlock(
              textSpan,
              bidiRun.bidiLevel,
              bidiLineSpanRange,
              bidiLineSpanTextRange,
              bidiLineSpanPhysicalTextRange,
              blockShiftFromLineStart,
              blockShiftFromSpanStart,
              advance: blockAdvance,
            ),
          );

          final ui.TextRange blockLineWhitespaces = bidiLineSpanTextRange.intersect(
            bidiWhitespacesTextRange,
          );
          final ui.TextRange blockLineNoWhitespaces = bidiLineSpanTextRange.intersect(
            _mapping.toTextRange(textIntersection),
          );
          if (blockLineWhitespaces.start < blockLineWhitespaces.end) {
            if (textSpan.hasNonMonotonicNegativeSpacing) {
              // Mixed positive and negative cluster advances require net endpoint selection.
              trailingSpacesWidth = textSpan
                  .getTextRangeSelectionInBlock(block, blockLineWhitespaces)
                  .width;
            } else {
              // Trailing whitespace clusters are cached like the rest, see the block advance.
              final ui.TextRange physicalWhitespaces = bidiLineSpanPhysicalTextRange.intersect(
                blockLineWhitespaces,
              );
              trailingSpacesWidth = physicalWhitespaces.start >= physicalWhitespaces.end
                  ? 0.0
                  : _clusterSelection(
                      _mapping.toClusterRange(physicalWhitespaces.start, physicalWhitespaces.end),
                    ).width;
            }
            (line.visualBlocks.last as TextBlock).clusterRangeWithoutWhitespaces = _mapping
                .toClusterRange(blockLineNoWhitespaces.start, blockLineNoWhitespaces.end);
            (line.visualBlocks.last as TextBlock).whitespacesWidth = trailingSpacesWidth;
          }

          line.updateBoundingBox(block);
          blockWidth = block.advance.width;
        }

        if (WebParagraphDebug.logging) {
          final String styledText = paragraph.getText(
            bidiLineSpanTextRange.start,
            bidiLineSpanTextRange.end,
          );
          WebParagraphDebug.log(
            'Styled text: "$styledText" clusterRange: $bidiLineSpanRange '
            'width:$blockWidth shiftFromLineStart:$blockShiftFromLineStart trailingSpacesWidth:$trailingSpacesWidth',
          );
        }
        blockShiftFromLineStart += blockWidth;
      }
    }

    // Add the ellipsis blocks if any
    if (ellipsisBlock != null) {
      // There are no trailing spaces if we add the ellipsis block
      trailingSpacesWidth = 0.0;
      if (paragraph.paragraphStyle.textDirection == ui.TextDirection.ltr) {
        // We need to adjust the block shift from line start because we are adding the ellipsis block at the end
        ellipsisBlock.shiftFromLineStart = blockShiftFromLineStart;
        ellipsisBlock.spanShiftFromLineStart = blockShiftFromLineStart;
        line.visualBlocks.add(ellipsisBlock);
        blockShiftFromLineStart += ellipsisBlock.advance.width;
      } else {
        // We place the ellipsis block at the beginning of the line (for RTL paragraph)
        line.visualBlocks.insert(0, ellipsisBlock);
      }
      line.updateBoundingBox(ellipsisBlock);
    }

    // Add the hyphen block if any
    if (lineSoftHyphen != null) {
      final SoftHyphenBlock softHyphenBlock;
      if (rtlSoftHyphenBlock != null) {
        // The width is already reserved at the beginning of the line
        softHyphenBlock = rtlSoftHyphenBlock;
        line.visualBlocks.insert(0, softHyphenBlock);
      } else {
        softHyphenBlock = SoftHyphenBlock(lineSoftHyphen, blockShiftFromLineStart);
        line.visualBlocks.add(softHyphenBlock);
        blockShiftFromLineStart += softHyphenBlock.advance.width;
      }
      line.updateBoundingBox(softHyphenBlock);
      line.softHyphenWidth = softHyphenBlock.advance.width;
    }

    // Now when we calculated all line metrics we have to correct placeholders that depend on it
    for (final LineBlock block in line.visualBlocks) {
      if (block is! PlaceholderBlock) {
        continue;
      }
      block.calculatePlaceholderMetrics(line.fontBoundingBoxAscent, line.fontBoundingBoxDescent);
      line.updateBoundingBox(block);
    }

    return _finishLine(
      line,
      top: top,
      // Line advance.width should not include trailing spaces (that are counted as a part of a block)
      width: blockShiftFromLineStart - trailingSpacesWidth,
      trailingSpacesWidth: trailingSpacesWidth,
      isLastLine: isLastLine,
    );
  }

  /// Finalizes [line] vertical metrics and horizontal advance, appends it to
  /// [lines], and returns the resulting line height.
  double _finishLine(
    TextLine line, {
    required double top,
    required double width,
    required double trailingSpacesWidth,
    required bool isLastLine,
  }) {
    // Apply TextHeightBehavior before computing the advance rect so line.height
    // already reflects any first-ascent or last-descent override.
    line.applyTextHeightBehavior(
      paragraph.paragraphStyle.textHeightBehavior,
      // Check lines.isEmpty before appending line below.
      isFirstLine: lines.isEmpty,
      isLastLine: isLastLine,
    );
    // Position each placeholder only after all placeholders have folded their
    // ascent into the line and TextHeightBehavior has potentially reverted the
    // first line's ascent.
    for (final LineBlock block in line.visualBlocks) {
      if (block is PlaceholderBlock) {
        block.calculatePlaceholderTop(line.fontBoundingBoxAscent);
      }
    }
    line.advance = ui.Rect.fromLTWH(0, top, width, line.height);
    line.trailingSpacesWidth = trailingSpacesWidth;
    line.lastLine = isLastLine;
    lines.add(line);
    return line.advance.height;
  }

  /// The union of the span-relative selection rects of the clusters in [range], which all
  /// belong to one span without inverted negative-spacing advances.
  ui.Rect _clusterSelection(ClusterRange range) {
    // Callers guard empty text ranges before mapping, so an empty or inverted range is a bug.
    assert(range.start >= 0 && range.start < range.end && range.end <= allClusters.length);
    final ui.Rect first = allClusters[range.start].advance;
    double left = first.left;
    double top = first.top;
    double right = first.right;
    double bottom = first.bottom;
    for (int i = range.start + 1; i < range.end; i++) {
      final ui.Rect advance = allClusters[i].advance;
      // Plain comparisons: math.min/max pay for NaN and -0.0 handling in this hot loop.
      if (advance.left < left) {
        left = advance.left;
      }
      if (advance.top < top) {
        top = advance.top;
      }
      if (advance.right > right) {
        right = advance.right;
      }
      if (advance.bottom > bottom) {
        bottom = advance.bottom;
      }
    }
    return ui.Rect.fromLTRB(left, top, right, bottom);
  }

  void formatLines(double width) {
    // Special case similar to SkParagraph: clean all text in case of maxWidth == INF & align != left
    // We had to go through shaping though because we need all the measurement numbers
    final ui.TextAlign effectiveAlign = paragraph.paragraphStyle.effectiveAlign();
    if (width == double.infinity && effectiveAlign != ui.TextAlign.left) {
      // If we have to format the text we find the max line length and use it as a width
      // Notice, that we can have multiple lines even with width=infinity
      // (hard line breaks would do that)
      var maxLength = 0.0;
      for (final TextLine line in lines) {
        maxLength = math.max(maxLength, line.advance.width);
      }
      return;
    }

    for (final TextLine line in lines) {
      final double delta = paragraph.width - line.advance.width;
      if (delta > 0) {
        if (effectiveAlign == ui.TextAlign.justify) {
          // TODO(jlavrova): Implement justification
        } else if (effectiveAlign == ui.TextAlign.left) {
          // We do not shift text for left align
          if (paragraph.paragraphStyle.textDirection == ui.TextDirection.ltr) {
            line.formattingShift = 0;
          } else {
            // When we paint we exclude whitespaces but the advances still remain
            // so we need to take them into account
            line.formattingShift = -line.trailingSpacesWidth;
          }
        } else if (effectiveAlign == ui.TextAlign.right) {
          // We shift text to the right end for right align
          if (paragraph.paragraphStyle.textDirection == ui.TextDirection.ltr) {
            line.formattingShift = delta;
          } else {
            // When we paint we exclude whitespaces but the advances still remain
            // so we need to take them into account
            line.formattingShift = delta - line.trailingSpacesWidth;
          }
        } else if (effectiveAlign == ui.TextAlign.center) {
          line.formattingShift = delta / 2;
        }
      }
      WebParagraphDebug.log(
        'formatLines($width): ${line.advance} $effectiveAlign $delta ${line.formattingShift} ${paragraph.longestLine} ${paragraph.maxLineWidthWithTrailingSpaces}',
      );
    }
  }

  ui.Rect _calculatePaintBounds() {
    if (lines.isEmpty) {
      // A non-empty paragraph containing only clusterless characters has no lines to paint.
      return ui.Rect.zero;
    }
    double left = double.infinity;
    double top = double.infinity;
    double right = double.negativeInfinity;
    double bottom = double.negativeInfinity;

    for (final TextLine line in lines) {
      left = math.min(left, line.formattingShift + line.paintBoundsLeft);
      top = math.min(top, line.baseline - line.paintBoundsAscent);
      right = math.max(right, line.formattingShift + line.paintBoundsRight);
      bottom = math.max(bottom, line.baseline + line.paintBoundsDescent);
    }

    return ui.Rect.fromLTRB(left, top, right, bottom);
  }

  List<ui.TextBox> getBoxesForRange(
    int start,
    int end,
    ui.BoxHeightStyle boxHeightStyle,
    ui.BoxWidthStyle boxWidthStyle,
  ) {
    final textRange = ui.TextRange(start: start, end: end);
    final result = <ui.TextBox>[];
    for (var lineIndex = 0; lineIndex < lines.length; ++lineIndex) {
      final TextLine line = lines[lineIndex];
      if (line.isSyntheticEmptyLine) {
        continue;
      }
      if (WebParagraphDebug.logging) {
        WebParagraphDebug.log(
          'Line: ${line.textClusterRange} & $textRange '
          '[${line.advance.left}:${line.advance.right} x ${line.advance.top}:${line.advance.bottom}] ',
        );
      }
      // We take whitespaces and newlines into account
      final lineTextRange = ui.TextRange(
        start: line.allLineTextRange.start,
        end: line.hardLineBreakRange.end,
      );
      if (!lineTextRange.overlapsWith(start, end)) {
        continue;
      }

      for (final LineBlock block in line.visualBlocks) {
        final ui.TextRange intersect = block.textRange.intersect(textRange);
        if (WebParagraphDebug.logging) {
          WebParagraphDebug.log(
            'block: ${block.textRange} & $textRange = $intersect '
            '${block.span.start}',
          );
        }
        if (intersect.size <= 0) {
          continue;
        }
        ui.Rect firstRect = block.advance;
        // A hyphen block covers the whole drawn hyphen for its one soft hyphen.
        if (block is! PlaceholderBlock && block is! SoftHyphenBlock) {
          // We need to calculate the intersect rectangle
          firstRect = (block.span as TextSpan).getTextRangeSelectionInBlock(block, intersect);
        }
        // Now we need to recalculate the rects
        double left, right, top, bottom;
        switch (boxHeightStyle) {
          case ui.BoxHeightStyle.tight:
            if (block is PlaceholderBlock) {
              // For PlaceholderBlock, `firstRect` is `block.advance`, which already has
              // `top = line.fontBoundingBoxAscent - block.ascent` relative to the line
              top = firstRect.top + line.advance.top;
              bottom = top + block.span.height;
            } else {
              // For TextBlock, BoxHeightStyle.tight returns the unscaled glyph bounds
              // positioned relative to the line's baseline
              // (`line.advance.top + line.fontBoundingBoxAscent`), matching SkParagraph's
              // TextLine::getRectsForRange
              top = line.advance.top + line.fontBoundingBoxAscent - block.rawFontBoundingBoxAscent;
              bottom = top + block.rawFontBoundingBoxAscent + block.rawFontBoundingBoxDescent;
            }
          case ui.BoxHeightStyle.max:
            top = line.advance.top;
            bottom = line.advance.bottom;
            assert((line.advance.height - (bottom - top).abs() < epsilon));
          case ui.BoxHeightStyle.strut:
            final WebStrutStyle? strutStyle = paragraph.paragraphStyle.strutStyle;
            if (strutStyle == null) {
              top = line.advance.top;
              bottom = line.advance.bottom;
            } else {
              final double baseline = line.advance.top + line.fontBoundingBoxAscent;
              top = baseline - strutStyle.strutAscent;
              bottom = baseline + strutStyle.strutDescent;
            }
          case ui.BoxHeightStyle.includeLineSpacingMiddle:
            final double shift = (line.fontBoundingBoxAscent - block.rawFontBoundingBoxAscent) / 2;
            top = line.advance.top + shift;
            bottom = line.advance.bottom + shift;
            if (lineIndex == 0) {
              top += shift;
            }
            if (lineIndex == lines.length - 1) {
              bottom -= shift;
            }
          case ui.BoxHeightStyle.includeLineSpacingTop:
            final double shift = line.fontBoundingBoxAscent - block.rawFontBoundingBoxAscent;
            top = line.advance.top;
            bottom = line.advance.bottom;
            if (lineIndex == 0) {
              top += shift;
            }
          case ui.BoxHeightStyle.includeLineSpacingBottom:
            final double shift = line.fontBoundingBoxAscent - block.rawFontBoundingBoxAscent;
            top = line.advance.top + shift;
            bottom = line.advance.bottom + shift;
            if (lineIndex == lines.length - 1) {
              bottom -= shift;
            }
        }
        left = firstRect.left + (line.advance.left + line.formattingShift);
        right = left + firstRect.width;
        result.add(
          ui.TextBox.fromLTRBD(
            left,
            top,
            right,
            bottom,
            block.isLtr ? ui.TextDirection.ltr : ui.TextDirection.rtl,
          ),
        );
      }

      if (result.isEmpty) {
        // We didn't find any intersections between the range and the line's visual blocks
        continue;
      }

      if (boxWidthStyle == ui.BoxWidthStyle.max && lineIndex < lines.length - 1) {
        // Add whitespaces box left/right for all the lines except the last one
        if (result.first.left > epsilon) {
          result.insert(
            0,
            ui.TextBox.fromLTRBD(
              0,
              result.first.top,
              result.first.left,
              result.first.bottom,
              paragraph.paragraphStyle.textDirection,
            ),
          );
        }
        if (paragraph.maxLineWidthWithTrailingSpaces - result.last.right > epsilon) {
          result.add(
            ui.TextBox.fromLTRBD(
              result.last.right,
              result.last.top,
              paragraph.maxLineWidthWithTrailingSpaces,
              result.last.bottom,
              paragraph.paragraphStyle.textDirection,
            ),
          );
        }
      }
      if (WebParagraphDebug.logging) {
        WebParagraphDebug.log(
          'getBoxesForRange: [${line.advance.left}:${line.advance.right}x${line.advance.top}:${line.advance.bottom}]',
        );
        for (final rect in result) {
          WebParagraphDebug.log('[${rect.left}:${rect.right}x${rect.top}:${rect.bottom}]');
        }
      }
    }
    return result;
  }

  List<ui.TextBox> getBoxesForPlaceholders() {
    final result = <ui.TextBox>[];
    for (final TextLine line in lines) {
      for (final LineBlock block in line.visualBlocks) {
        if (block is TextBlock) {
          continue;
        }
        final ui.Rect rect = block.advance.translate(
          line.advance.left + line.formattingShift,
          line.advance.top,
        );
        result.add(
          ui.TextBox.fromLTRBD(
            rect.left,
            rect.top,
            rect.right,
            rect.bottom,
            paragraph.paragraphStyle.textDirection,
          ),
        );
      }
    }
    if (WebParagraphDebug.logging) {
      WebParagraphDebug.log('getBoxesForPlaceholders:');
      for (final rect in result) {
        WebParagraphDebug.log('[${rect.left}:${rect.right}x${rect.top}:${rect.bottom}]');
      }
    }
    return result;
  }

  ui.TextPosition getPositionForOffset(ui.Offset offset) {
    WebParagraphDebug.log('getPositionForOffset($offset)');

    if (paragraph.text.isEmpty) {
      return const ui.TextPosition(offset: 0);
    }

    var lineNum = 0;
    for (final TextLine line in lines) {
      lineNum++;
      if (line.advance.top > offset.dy) {
        // We didn't find a line that contains the offset. All previous lines are placed above it and this one - below.
        // Actually, it's only possible for the first line (no lines before) because lines cover all vertical space.
        assert(lineNum == 1);
      } else if (line.advance.bottom < offset.dy && (lineNum != lines.length)) {
        // We are not there yet; we need a line closest to the offset.
        continue;
      }
      if (WebParagraphDebug.logging) {
        WebParagraphDebug.log('found line: ${line.textClusterRange} ${line.advance} vs $offset');
      }

      if ((line.fullWidth - line.trailingSpacesWidth) < epsilon &&
          line.trailingSpacesWidth < epsilon) {
        // Accordingly to SkParagraph this is a special Flutter case.
        // For the synthetic trailing empty line (after a trailing \n), the caret
        // belongs at the end of the break. For an empty line in the middle of text,
        // the caret belongs at the start of that line (before its \n).
        final int offset = line.lastLine
            ? line.hardLineBreakRange.end
            : line.hardLineBreakRange.start;
        return ui.TextPosition(offset: offset);
      }

      // We found the line that contains the offset; let's go through all the visual blocks to find the position
      final double lineShift = line.advance.left + line.formattingShift;
      var blockNum = 0;
      for (final LineBlock block in line.visualBlocks) {
        blockNum++;

        if (block is EllipsisBlock) {
          return ui.TextPosition(offset: block.textRange.end);
        }
        if (block is PlaceholderBlock) {
          return ui.TextPosition(offset: block.textRange.end);
        }

        // Calculate left and right edges of the block
        final double left = block.advance.left + lineShift;
        final double right = block.advance.right + lineShift;

        if (block is SoftHyphenBlock) {
          // Like SkParagraph, the hyphen maps to the position after the soft hyphen.
          // Because that offset is also the start of the next line, use upstream affinity so
          // line-boundary and closest-glyph queries keep the position on the hyphenated line.
          if (right < offset.dx) {
            continue;
          }
          return ui.TextPosition(offset: block.textRange.end, affinity: ui.TextAffinity.upstream);
        }

        if (right < offset.dx) {
          // We are not there yet; we need a block containing the offset (or the closest to it)
          continue;
        } else if (left > offset.dx) {
          // This must be the very left block visually or we would find the block before
          assert(blockNum == 1);
          final LineBlock firstVisualBlockInLine = line.visualBlocks.first;
          return firstVisualBlockInLine.isLtr
              ? ui.TextPosition(offset: firstVisualBlockInLine.textRange.start)
              : ui.TextPosition(
                  offset: firstVisualBlockInLine.textRange.end,
                  affinity: ui.TextAffinity.upstream,
                );
        }
        if (WebParagraphDebug.logging) {
          WebParagraphDebug.log('found block: $block $left:$right vs $offset');
        }
        // Found the block; let's go through all the clusters IN VISUAL ORDER to find the position
        final int start = block.isLtr ? block.clusterRange.start : block.clusterRange.end - 1;
        final int end = block.isLtr ? block.clusterRange.end : block.clusterRange.start - 1;
        final step = block.isLtr ? 1 : -1;
        for (var i = start; i != end; i += step) {
          final WebCluster cluster = allClusters[i];
          // Calculate left and right edges of the cluster
          final double left =
              cluster.advance.left + lineShift + block.spanShiftFromLineStart - epsilon;
          final double right =
              cluster.advance.right + lineShift + block.spanShiftFromLineStart + epsilon;

          if (WebParagraphDebug.logging) {
            WebParagraphDebug.log('test cluster: $left:$right vs $offset');
          }
          if (left <= offset.dx && right > offset.dx) {
            final double center = (left + right) / 2;
            ui.TextPosition position;
            if (offset.dx < center) {
              position = block.isLtr
                  ? ui.TextPosition(offset: cluster.start)
                  : ui.TextPosition(offset: cluster.end, affinity: ui.TextAffinity.upstream);
            } else {
              position = block.isLtr
                  ? ui.TextPosition(offset: cluster.end, affinity: ui.TextAffinity.upstream)
                  : ui.TextPosition(offset: cluster.start);
            }
            return position;
          }
        }
        // We found the block but not the cluster? How could that happen
        assert(false);
      }
      // We found the line but not the block because the offset is to the right of all blocks in this line.
      final LineBlock? lastVisualBlockInLine = line.visualBlocks.lastOrNull;
      if (lastVisualBlockInLine is SoftHyphenBlock) {
        // Offsets past a trailing soft hyphen map to the break boundary at the end of this line,
        // so use upstream affinity to keep the position on the hyphenated line.
        return ui.TextPosition(
          offset: lastVisualBlockInLine.textRange.end,
          affinity: ui.TextAffinity.upstream,
        );
      }
      return lastVisualBlockInLine == null
          ? ui.TextPosition(offset: line.allLineTextRange.start, affinity: ui.TextAffinity.upstream)
          : lastVisualBlockInLine.isLtr
          ? ui.TextPosition(offset: line.textRange.end, affinity: ui.TextAffinity.upstream)
          : ui.TextPosition(offset: lastVisualBlockInLine.textRange.start);
    }

    // This is the default result for any position outside of the paragraph width and height
    return const ui.TextPosition(offset: 0);
  }

  ui.GlyphInfo? getGlyphInfoAt(int codeUnitOffset) {
    if (paragraph.text.isEmpty || codeUnitOffset < 0 || codeUnitOffset >= paragraph.text.length) {
      return null;
    }

    final int? lineNumber = paragraph.getLineNumberAt(codeUnitOffset);
    if (lineNumber == null) {
      return null;
    }

    // The cluster is on this line
    final TextLine line = lines[lineNumber];
    // We cannot assume clusters go sequentially because of bidi reshuffling
    // but we don't care about the order because we only look for a cluster that contains the offset
    for (final LineBlock visualBlock in line.visualBlocks) {
      if (visualBlock is SoftHyphenBlock) {
        // A soft hyphen at a line break has no cluster; its glyph is the drawn hyphen.
        if (visualBlock.textRange.start == codeUnitOffset) {
          return ui.GlyphInfo(
            visualBlock.advance.translate(
              line.advance.left + line.formattingShift,
              line.advance.top + line.fontBoundingBoxAscent,
            ),
            visualBlock.textRange,
            visualBlock.isLtr ? ui.TextDirection.ltr : ui.TextDirection.rtl,
          );
        }
        continue;
      }
      for (
        int start = visualBlock.clusterRange.start;
        start < visualBlock.clusterRange.end;
        start++
      ) {
        final WebCluster cluster = allClusters[start];
        if (cluster.start <= codeUnitOffset && codeUnitOffset < cluster.end) {
          final bool isNewline = codeUnitFlags.hasFlag(cluster.end, CodeUnitFlag.hardLineBreak);
          final ui.Rect rect = isNewline
              ? ui.Rect.fromLTWH(
                  cluster.advance.left,
                  cluster.advance.top,
                  0.0,
                  cluster.advance.height,
                )
              : cluster.advance;

          return ui.GlyphInfo(
            rect.translate(
              line.advance.left + line.formattingShift + visualBlock.spanShiftFromLineStart,
              line.advance.top + line.fontBoundingBoxAscent,
            ),
            ui.TextRange(start: cluster.start, end: cluster.end),
            visualBlock.isLtr ? ui.TextDirection.ltr : ui.TextDirection.rtl,
          );
        }
      }
    }
    // The codepoint could be on a hard line break which is not in the visual blocks
    if (codeUnitOffset >= line.hardLineBreakRange.start &&
        codeUnitOffset < line.hardLineBreakRange.end) {
      final WebCluster cluster = allClusters[line.hardLineBreakClusterRange.start];
      // Pretend that the hard line break is placed at the end of the last visual block
      final LineBlock? lastVisualBlock = line.visualBlocks.lastOrNull;
      final bool isLtr = lastVisualBlock?.isLtr ?? true;
      final double x = lastVisualBlock != null
          ? (isLtr ? lastVisualBlock.advance.right : lastVisualBlock.advance.left)
          : 0.0;
      final double top = lastVisualBlock?.advance.top ?? -line.fontBoundingBoxAscent;
      final double bottom = lastVisualBlock?.advance.bottom ?? line.fontBoundingBoxDescent;
      return ui.GlyphInfo(
        ui.Rect.fromLTRB(x, top, x, bottom).translate(
          line.advance.left + line.formattingShift,
          line.advance.top + line.fontBoundingBoxAscent,
        ),
        ui.TextRange(start: cluster.start, end: cluster.end),
        isLtr ? ui.TextDirection.ltr : ui.TextDirection.rtl,
      );
    }
    // No cluster found that contains the offset
    return null;
  }

  ui.TextRange getWordBoundary(int position) {
    assert(0 <= position);
    assert(position < paragraph.text.length);

    int start = position + 1;
    while (start > 0) {
      start -= 1;
      if (codeUnitFlags.hasFlag(start, CodeUnitFlag.wordBreak)) {
        break;
      }
    }
    int end = position + 1;
    while (end < codeUnitFlags.length) {
      if (codeUnitFlags.hasFlag(end, CodeUnitFlag.wordBreak)) {
        break;
      }
      end += 1;
    }
    return ui.TextRange(start: start, end: end);
  }

  ui.TextRange getLineBoundary(ui.TextPosition position) {
    final ui.TextRange line = _lineBoundaryAtOffset(position.offset);

    // A line's end equals the next line's start at a soft wrap, so the lookup
    // above cannot tell the two apart on its own and always answers with the
    // earlier line, as if the affinity were upstream. A downstream position
    // sitting exactly on that seam belongs to the next line instead. This
    // mirrors the native implementation in `lib/ui/text.dart`.
    final ui.TextRange nextLine = _lineBoundaryAtOffset(position.offset + 1);
    if (nextLine.isValid &&
        position.affinity == ui.TextAffinity.downstream &&
        line != nextLine &&
        position.offset == line.end &&
        line.end == nextLine.start) {
      return nextLine;
    }
    return line;
  }

  ui.TextRange _lineBoundaryAtOffset(int codepointPosition) {
    for (final TextLine line in lines) {
      // This is the condition that SkParagraph is using
      if (line.allLineTextRange.start <= codepointPosition &&
          line.allLineTextRange.end >= codepointPosition) {
        return ui.TextRange(start: line.allLineTextRange.start, end: line.allLineTextRange.end);
      }
    }
    return ui.TextRange.empty;
  }
}

extension EnhancedTextRange on ui.TextRange {
  int get size => end - start;

  bool get isEmpty => start == end;

  bool get isNotEmpty => !isEmpty;

  ui.TextRange intersect(ui.TextRange other) {
    return ui.TextRange(start: math.max(start, other.start), end: math.min(end, other.end));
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
    return start < end && isNotEmpty && !isBefore(start) && !isAfter(end - 1);
  }
}

class _TextClusterMapping {
  _TextClusterMapping(this._size, this._clusters) : _textToCluster = Uint32List(_size);

  final int _size;
  final List<WebCluster> _clusters;
  final Uint32List _textToCluster;

  void add({required int textIndex, required int clusterIndex}) {
    assert(textIndex >= 0);
    assert(textIndex <= _size);

    assert(clusterIndex >= 0);
    assert(clusterIndex <= _clusters.length);

    _textToCluster[textIndex] = clusterIndex;
  }

  int toClusterIndex(int textIndex) {
    assert(textIndex >= 0);
    assert(textIndex <= _size);

    return _textToCluster[textIndex];
  }

  ClusterRange toClusterRange(int start, int end) {
    if (start < 0 || end > _size || start > end) {
      throw ArgumentError('TextRange [$start:$end) is out of paragraph text range: [0:$_size');
    }

    assert(start >= 0);
    assert(start <= end);
    assert(end <= _size);

    if (start == _size) {
      // The entire range is at the end of text.
      return ClusterRange.collapsed(_clusters.length);
    }

    if (start == end) {
      // For an empty text range, we create a collapsed (empty) cluster range at the same position.
      final int clusterIndex = toClusterIndex(start);
      return ClusterRange.collapsed(clusterIndex);
    }
    int startClusterIndex = toClusterIndex(start);
    if (_clusters[startClusterIndex].end <= start) {
      // `start` has no cluster of its own and is mapped to the cluster before it, so the range
      // starts at the next cluster.
      startClusterIndex += 1;
    }
    int endClusterIndex = toClusterIndex(end - 1) + 1;
    if (_clusters[endClusterIndex - 1].start >= end) {
      // The code unit at (end - 1) has no cluster of its own at the start of the text and is
      // mapped to the first cluster after it, so the range ends before that cluster.
      endClusterIndex -= 1;
    }
    return ClusterRange(start: startClusterIndex, end: endClusterIndex);
  }

  ui.TextRange toTextRange(ClusterRange clusterRange) {
    assert(clusterRange.start >= 0);
    assert(clusterRange.start <= clusterRange.end);
    assert(clusterRange.end <= _clusters.length);

    if (clusterRange.start == _clusters.length) {
      // The entire cluster range is at the end of text.
      return ui.TextRange.collapsed(_size);
    }

    final WebCluster startCluster = _clusters[clusterRange.start];
    if (clusterRange.isEmpty) {
      return ui.TextRange.collapsed(startCluster.start);
    }
    final WebCluster endCluster = _clusters[clusterRange.end - 1];

    return ui.TextRange(
      start: math.min(startCluster.start, endCluster.end),
      end: math.max(startCluster.start, endCluster.end),
    );
  }
}

abstract class WebCluster {
  int get start => span.start + startInSpan;

  int get end => span.start + endInSpan;

  int get startInSpan;

  int get endInSpan;

  // TODO(mdebbar): DISCUSS:
  // Cluster's `advance` is relative to the span, which isn't very useful
  // most of the time. Should we hide it and only show `width`/`height` since those
  // are still useful?
  // Callsites that need `advance` are usually performing some kind of
  // coordinate conversion to make them relative to the line, for example. We should
  // encapsulate that logic here and make it convenient to use.
  ui.Rect get advance;

  ParagraphSpan get span;

  WebTextStyle get style;

  void addToContext(DomCanvasRenderingContext2D context, double x, double y);

  @override
  String toString() {
    return 'WebCluster [$start:$end)';
  }
}

class TextCluster extends WebCluster {
  // Optional precomputed advance lets span extraction populate cluster geometry without
  // browser queries.
  TextCluster(this.span, this._cluster, {ui.Rect? advance})
    : startInSpan = _cluster.start,
      endInSpan = _cluster.end,
      // Cache paragraph-wide UTF-16 bounds so sorting, mapping, and line wrapping avoid
      // span.start additions.
      start = span.start + _cluster.start,
      end = span.start + _cluster.end,
      _advance = advance;

  @override
  final TextSpan span;

  @override
  WebTextStyle get style => span.style;

  @override
  final int startInSpan;
  @override
  final int endInSpan;
  // Paragraph-wide UTF-16 start and end offsets cached at cluster creation time.
  @override
  final int start;
  @override
  final int end;

  /// The cluster advance computed from `DomTextCluster.x` and the span's font box, if any.
  final ui.Rect? _advance;

  @override
  // Fall back to a browser selection query when x coordinates are tied or non-monotonic with
  // negative spacing.
  late final ui.Rect advance = _advance ?? span.getClusterSelection(this);

  final DomTextCluster _cluster;

  @override
  void addToContext(DomCanvasRenderingContext2D context, double x, double y) {
    context.fillTextCluster(_cluster, /*left:*/ x, /*top:*/ y);
  }

  @override
  String toString() {
    return 'TextCluster [$start:$end) ${end - start}';
  }
}

class EmptyCluster extends WebCluster {
  EmptyCluster(this.span) : height = span.fontBoundingBoxAscent + span.fontBoundingBoxDescent;

  final double height;

  @override
  final TextSpan span;

  @override
  WebTextStyle get style => span.style;

  @override
  final int startInSpan = 0;
  @override
  final int endInSpan = 0;

  @override
  late final ui.Rect advance = ui.Rect.fromLTWH(0, 0, 0, height);

  @override
  String toString() {
    return 'EmptyCluster [$start:$end)';
  }

  @override
  void addToContext(DomCanvasRenderingContext2D context, double x, double y) {
    throw UnsupportedError('We should not call "addToContext" on an EmptyCluster');
  }
}

class PlaceholderCluster extends WebCluster {
  PlaceholderCluster(this.span) : endInSpan = span.size;

  @override
  final PlaceholderSpan span;

  @override
  final int startInSpan = 0;
  @override
  final int endInSpan;

  @override
  WebTextStyle get style => span.style;

  @override
  late final ui.Rect advance = ui.Rect.fromLTWH(0, 0, span.width, span.height);

  @override
  void addToContext(DomCanvasRenderingContext2D context, double x, double y) {
    throw UnsupportedError('We should not call "addToContext" on an PlaceholderCluster');
  }
}

// This is the minimal range of cluster that belongs to the same bidi run and to the same style block
abstract class LineBlock {
  LineBlock(
    this.span,
    this._bidiLevel,
    this.clusterRange,
    this.textRange,
    this.shiftFromLineStart,
  ) {
    // When height is null or kTextHeightNone, disable the height multiplier
    // and use the font's raw ascent and descent directly.
    if (span.style.height == null || span.style.height == ui.kTextHeightNone) {
      _multipliedFontBoundingBoxAscent = span.fontBoundingBoxAscent;
      _multipliedFontBoundingBoxDescent = span.fontBoundingBoxDescent;
      return;
    }
    final double fontSize = span.style.fontSize ?? StyleManager.defaultFontSize;
    final double runHeight = span.style.height! * fontSize;
    final double fontHeight = span.fontBoundingBoxAscent + span.fontBoundingBoxDescent;
    switch (span.style.leadingDistribution) {
      case ui.TextLeadingDistribution.even:
        // Split extra leading equally above ascent and below descent (half-leading).
        final double extraLeading = (runHeight - fontHeight) / 2;
        _multipliedFontBoundingBoxAscent = span.fontBoundingBoxAscent + extraLeading;
        _multipliedFontBoundingBoxDescent = span.fontBoundingBoxDescent + extraLeading;
      case null:
      case ui.TextLeadingDistribution.proportional:
        // Default to proportional scaling of ascent and descent, matching SkParagraph.
        final double multiplier = fontHeight == 0 ? 1.0 : runHeight / fontHeight;
        _multipliedFontBoundingBoxAscent = span.fontBoundingBoxAscent * multiplier;
        _multipliedFontBoundingBoxDescent = span.fontBoundingBoxDescent * multiplier;
    }
  }

  // TODO(jlavrova): Make this private and don't use it anywhere outside this class.
  double get rawFontBoundingBoxAscent => span.fontBoundingBoxAscent;

  // TODO(jlavrova): Make this private and don't use it anywhere outside this class.
  double get rawFontBoundingBoxDescent => span.fontBoundingBoxDescent;

  double get multipliedHeight =>
      _multipliedFontBoundingBoxAscent + _multipliedFontBoundingBoxDescent;

  late final double _multipliedFontBoundingBoxAscent;

  double get multipliedFontBoundingBoxAscent => _multipliedFontBoundingBoxAscent;

  late final double _multipliedFontBoundingBoxDescent;

  double get multipliedFontBoundingBoxDescent => _multipliedFontBoundingBoxDescent;

  final ParagraphSpan span;

  WebTextStyle get style => span.style;

  final int _bidiLevel;

  bool get isLtr => _bidiLevel.isEven;

  bool get isRtl => !isLtr;

  final ClusterRange clusterRange;
  final ui.TextRange textRange; // within the entire text
  ui.Rect get advance;

  //
  // |             LINE            |
  //          {      SPAN     }
  //               [ BLOCK ]
  // |--------{----[-------]--}----|
  //
  //          ^----^ shiftFromSpanStart
  // ^-------------^ shiftFromLineStart
  // ^--------^      spanShiftFromLineStart
  double shiftFromLineStart;

  // TODO(mdebbar): Remove when possible!
  double get spanShiftFromLineStart;
}

class TextBlock extends LineBlock {
  TextBlock(
    super.span,
    super._bidiLevel,
    super.clusterRange,
    super.textRange,
    this.physicalTextRange,
    super.shiftFromLineStart,
    double shiftFromSpanStart, {
    ui.Rect? advance,
  }) : spanShiftFromLineStart = shiftFromLineStart - shiftFromSpanStart,
       clusterRangeWithoutWhitespaces = clusterRange,
       whitespacesWidth = 0.0,
       _advance = advance;

  final ui.TextRange physicalTextRange;

  @override
  TextSpan get span => super.span as TextSpan;

  /// The block advance computed by the layout from cached cluster advances, if any.
  final ui.Rect? _advance;

  @override
  late final ui.Rect advance = _advance ?? span.getBlockSelection(this);

  late final ui.Rect paintBounds = span.getBlockBounds(this);

  double get paintBoundsAscent => -paintBounds.top;

  double get paintBoundsDescent => paintBounds.bottom;

  @override
  double spanShiftFromLineStart;

  int get visualClusterStart => isLtr ? clusterRange.start : clusterRange.end - 1;

  int get visualClusterEnd => isLtr ? clusterRange.end : clusterRange.start - 1;

  /// Returns a list of pairs of clusters and their directions in the visual order.
  Iterable<(WebCluster, bool)> getTextClustersInVisualOrder(TextLayout layout) sync* {
    final int start = visualClusterStart;
    final int end = visualClusterEnd;
    final step = isLtr ? 1 : -1;
    for (var i = start; i != end; i += step) {
      final WebCluster clusterText = this is EllipsisBlock
          ? layout.ellipsisClusters[i]
          : layout.allClusters[i];
      yield (
        clusterText,
        // We shape ellipsis with default direction coming from the attaching block
        // and all the other blocks with the default paragraph direction.
        // The reason for shaping ellipsis this way is that we literally attach it to the block
        // that overflows and we want to keep all the styling attributes (including text direction) consistent.
        this is EllipsisBlock
            ? isLtr
            : layout.paragraph.paragraphStyle.textDirection == ui.TextDirection.ltr,
      );
    }
  }

  ClusterRange clusterRangeWithoutWhitespaces;
  double whitespacesWidth;
}

class PlaceholderBlock extends LineBlock {
  PlaceholderBlock(
    super.span,
    super._bidiLevel,
    super.clusterRange,
    super.textRange,
    super.shiftFromLineStart,
  ) : // Placeholders have a single block in the span, so the block's `shiftFromLineStart` and
      // `spanShiftFromLineStart` are identical.
      spanShiftFromLineStart = shiftFromLineStart;

  @override
  PlaceholderSpan get span => super.span as PlaceholderSpan;

  @override
  late final ui.Rect advance;

  @override
  final double spanShiftFromLineStart;

  void calculatePlaceholderMetrics(double lineAscent, double lineDescent) {
    double baselineAdjustment = 0;
    if (span.baseline == ui.TextBaseline.ideographic) {
      baselineAdjustment = lineDescent / 2;
    }

    final double height = span.height;
    final double offset = span.baselineOffset;
    switch (span.alignment) {
      case ui.PlaceholderAlignment.baseline:
        // Matches the baseline of the placeholder with the text baseline. You'll need to specify the TextBaseline to use
        // The code in this case does not make sense but this is what we have in SkParagraph
        ascent = 0 - baselineAdjustment + offset;
        descent = baselineAdjustment + height - offset;

      case ui.PlaceholderAlignment.aboveBaseline:
        // Aligns the bottom edge of the placeholder with the baseline
        ascent = height - baselineAdjustment;
        descent = baselineAdjustment;

      case ui.PlaceholderAlignment.belowBaseline:
        // Aligns the top edge of the placeholder with the baseline
        ascent = 0 - baselineAdjustment;
        descent = baselineAdjustment + height;

      case ui.PlaceholderAlignment.top:
        // Aligns the top edge of the placeholder with the top edge of the text
        ascent = lineAscent;
        descent = height - lineAscent;

      case ui.PlaceholderAlignment.bottom:
        // Aligns the bottom edge of the placeholder with the bottom edge of the text
        ascent = height - lineDescent;
        descent = lineDescent;

      case ui.PlaceholderAlignment.middle:
        // Aligns the middle of the placeholder with the middle of the text
        final double diff = (lineAscent + lineDescent - height) / 2;
        ascent = lineAscent - diff;
        descent = lineDescent - diff;
    }
  }

  /// Positions the placeholder vertically within the line once the final
  /// [lineAscent] is known.
  void calculatePlaceholderTop(double lineAscent) {
    final double top = lineAscent - ascent;
    // The advance needs to be calculated relative to the line. In order to do that, we need to start
    // from the span's own advance within the line.
    advance = ui.Rect.fromLTWH(spanShiftFromLineStart, top, span.width, span.height);
  }

  // TODO(jlavrova): Why are we using separate properties instead of `rawFontBoundingBoxAscent` and `rawFontBoundingBoxDescent`?
  late final double ascent;
  late final double descent;
}

class EllipsisBlock extends TextBlock {
  EllipsisBlock(
    super.span,
    super._bidiLevel,
    super.clusterRange,
    super.textRange,
    super.physicalTextRange,
    super.shiftFromLineStart,
    super.shiftFromSpanStart,
  );
}

/// The hyphen drawn at a line break at a soft hyphen (U+00AD).
class SoftHyphen {
  SoftHyphen(this.span, this.bidiLevel, this.textRange);

  /// The hyphen string, shaped in the soft hyphen's style.
  final TextSpan span;

  /// The bidi level of the text the hyphen ends.
  final int bidiLevel;

  /// The soft hyphen's range in the paragraph text.
  final ui.TextRange textRange;

  late final double width = span.advanceWidth()!;
}

/// A block for the hyphen drawn at the end of a line that breaks at a soft
/// hyphen (U+00AD).
///
/// The hyphen is shaped separately from the paragraph text, so the block owns
/// its clusters and covers no paragraph clusters. Its [textRange] is the soft
/// hyphen's, so that queries over the soft hyphen find the drawn hyphen, as in
/// SkParagraph.
class SoftHyphenBlock extends TextBlock {
  factory SoftHyphenBlock(SoftHyphen softHyphen, double shiftFromLineStart) {
    final List<TextCluster> clusters = softHyphen.span.extractClusters();
    final TextCluster firstVisualCluster = softHyphen.bidiLevel.isEven
        ? clusters.first
        : clusters.last;
    return SoftHyphenBlock._(
      softHyphen,
      clusters,
      shiftFromLineStart,
      firstVisualCluster.advance.left,
    );
  }

  SoftHyphenBlock._(
    SoftHyphen softHyphen,
    this.clusters,
    double shiftFromLineStart,
    double shiftFromSpanStart,
  ) : super(
        softHyphen.span,
        softHyphen.bidiLevel,
        ClusterRange.collapsed(0),
        softHyphen.textRange,
        // Relative to the hyphen's own span: the whole hyphen string.
        ui.TextRange(start: 0, end: softHyphen.span.text.length),
        shiftFromLineStart,
        shiftFromSpanStart,
      );

  final List<TextCluster> clusters;

  @override
  Iterable<(WebCluster, bool)> getTextClustersInVisualOrder(TextLayout layout) sync* {
    for (final TextCluster cluster in isLtr ? clusters : clusters.reversed) {
      yield (cluster, isLtr);
    }
  }
}

class TextLine {
  TextLine(
    this.textClusterRange,
    this.whitespacesClusterRange,
    this.hardLineBreakClusterRange,
    this.lineNumber,
    this.textRange,
    this.whitespacesRange,
    this.hardLineBreakRange,
    this.allLineTextRange, {
    required this.isSyntheticEmptyLine,
    required this.includesTrailingNewline,
  });

  /// True if this line ends with an explicit line break, or is the end of the
  /// paragraph (matching dart:ui.LineMetrics and SkParagraph::endsWithHardLineBreak).
  bool get hasHardLineBreak => hardLineBreakRange.isNotEmpty || lastLine;

  ui.LineMetrics getMetrics() {
    return ui.LineMetrics(
      hardBreak: hasHardLineBreak,
      ascent: fontBoundingBoxAscent,
      descent: fontBoundingBoxDescent,
      // It was not implemented in SkParagraph either; kept it as is
      unscaledAscent: fontBoundingBoxAscent,
      height: advance.height,
      // Like SkParagraph, the width leaves out a hyphen at a soft hyphen break.
      width: advance.width - softHyphenWidth,
      // TODO(jlavrova): This should be set to `formattingShift`, right?
      //                 `advance.left` is always zero.
      left: advance.left,
      baseline: baseline,
      lineNumber: lineNumber,
    );
  }

  double get baseline => advance.top + fontBoundingBoxAscent;

  double get height => fontBoundingBoxAscent + fontBoundingBoxDescent;

  final ClusterRange textClusterRange;
  final ClusterRange whitespacesClusterRange;
  final ClusterRange hardLineBreakClusterRange;
  final ui.TextRange textRange;
  final ui.TextRange whitespacesRange;
  final ui.TextRange hardLineBreakRange;
  final ui.TextRange allLineTextRange;
  final int lineNumber;

  /// True if this line is an artificial empty line added after a trailing
  /// newline at the end of the text (e.g. Line 1 in `'Hello\n'`).
  ///
  /// This synthetic line contains no text characters or visual glyphs of its
  /// own; it exists solely to provide line metrics and caret positioning for the
  /// empty line after `\n`. It must be skipped during selection box queries
  /// (such as `getBoxesForRange`) to prevent generating phantom 0-width boxes.
  final bool isSyntheticEmptyLine;

  /// True if this line ends with the paragraph's terminal newline character
  /// (e.g. Line 0 in `'Hello\n'`).
  ///
  /// Unlike [isSyntheticEmptyLine] (which describes the empty line *after* the
  /// newline), this describes the real content line ending with `\n`.
  /// It indicates that [allLineTextRange] should extend to include the trailing
  /// `\n` character so that `getLineBoundary` covers the newline at EOF.
  /// (For interior newlines like `'Hello\nWorld'`, [allLineTextRange] excludes
  /// `\n` to prevent colliding with the next line's start position).
  final bool includesTrailingNewline;

  bool lastLine = false;

  ui.Rect advance = ui.Rect.zero;
  double fontBoundingBoxAscent = 0.0;
  double fontBoundingBoxDescent = 0.0;

  /// Unscaled font ascent (without height multipliers) so [ui.TextHeightBehavior]
  /// can revert the first line's ascent.
  double rawFontBoundingBoxAscent = 0.0;

  /// Unscaled font descent (without height multipliers) so [ui.TextHeightBehavior]
  /// can revert the last line's descent.
  double rawFontBoundingBoxDescent = 0.0;

  /// True when [ui.TextHeightBehavior.applyHeightToFirstAscent] is false on the
  /// first line, causing the line and its backgrounds to use unscaled ascent.
  bool usesRawAscent = false;

  /// True when [ui.TextHeightBehavior.applyHeightToLastDescent] is false on the
  /// last line, causing the line and its backgrounds to use unscaled descent.
  bool usesRawDescent = false;
  bool _hasLineMetrics = false;

  /// The line whose ink extent above and below the baseline this synthetic empty line repeats.
  TextLine? paintBoundsSource;

  // Ink bounds need a browser query per block, so they are measured on the first paint rather
  // than on every layout(width).
  late final ({double ascent, double descent, double left, double right}) _paintBounds =
      _measurePaintBounds();

  double get paintBoundsAscent => _paintBounds.ascent;
  double get paintBoundsDescent => _paintBounds.descent;
  double get paintBoundsLeft => _paintBounds.left;
  double get paintBoundsRight => _paintBounds.right;

  ({double ascent, double descent, double left, double right}) _measurePaintBounds() {
    final TextLine? source = paintBoundsSource;
    if (source != null) {
      return (
        ascent: source.paintBoundsAscent,
        descent: source.paintBoundsDescent,
        left: double.infinity,
        right: double.negativeInfinity,
      );
    }
    var ascent = 0.0;
    var descent = 0.0;
    double left = double.infinity;
    double right = double.negativeInfinity;
    // There's no need to update paint bounds because placeholders aren't painted by the
    // paragraph.
    for (final LineBlock block in visualBlocks) {
      if (block is TextBlock) {
        ascent = math.max(ascent, block.paintBoundsAscent);
        descent = math.max(descent, block.paintBoundsDescent);
        left = math.min(left, block.paintBounds.left);
        right = math.max(right, block.paintBounds.right);
      }
    }
    return (ascent: ascent, descent: descent, left: left, right: right);
  }

  double formattingShift = 0.0; // For centered or right aligned text
  late final double trailingSpacesWidth;

  /// The width of the hyphen drawn at the end of the line, if it breaks at a
  /// soft hyphen. It is included in [advance].
  double softHyphenWidth = 0.0;

  double get fullWidth => advance.width + formattingShift + trailingSpacesWidth;

  List<LineBlock> visualBlocks = <LineBlock>[];

  /// Copies vertical font and paint metrics from [other].
  ///
  /// Used for the synthetic empty line after a trailing newline, which inherits
  /// the preceding line's metrics just like SkParagraph's fEndLine.
  void inheritMetricsFrom(TextLine other) {
    fontBoundingBoxAscent = other.fontBoundingBoxAscent;
    fontBoundingBoxDescent = other.fontBoundingBoxDescent;
    rawFontBoundingBoxAscent = other.rawFontBoundingBoxAscent;
    rawFontBoundingBoxDescent = other.rawFontBoundingBoxDescent;
    paintBoundsSource = other;
    _hasLineMetrics = other._hasLineMetrics;
  }

  /// Applies [textHeightBehavior] overrides to the first line's ascent and the
  /// last line's descent.
  void applyTextHeightBehavior(
    ui.TextHeightBehavior? textHeightBehavior, {
    required bool isFirstLine,
    required bool isLastLine,
  }) {
    if (textHeightBehavior == null) {
      return;
    }
    usesRawAscent = isFirstLine && !textHeightBehavior.applyHeightToFirstAscent;
    usesRawDescent = isLastLine && !textHeightBehavior.applyHeightToLastDescent;
    // Strip the height multiplier from the first line's ascent when disabled.
    if (usesRawAscent) {
      fontBoundingBoxAscent = rawFontBoundingBoxAscent;
    }
    // Strip the height multiplier from the last line's descent when disabled.
    // A single-line paragraph is both first and last, so both branches apply.
    if (usesRawDescent) {
      fontBoundingBoxDescent = rawFontBoundingBoxDescent;
    }
  }

  void updateBoundingBox(LineBlock block) {
    final (double ascent, double descent, double rawAscent, double rawDescent) = switch (block) {
      // Text blocks carry both height-scaled and unscaled font metrics.
      TextBlock() => (
        block.multipliedFontBoundingBoxAscent,
        block.multipliedFontBoundingBoxDescent,
        block.rawFontBoundingBoxAscent,
        block.rawFontBoundingBoxDescent,
      ),
      // Placeholders have no height multiplier, so their raw and scaled metrics match.
      PlaceholderBlock() => (block.ascent, block.descent, block.ascent, block.descent),
      _ => throw UnsupportedError('Unknown block type: $block'),
    };

    if (!_hasLineMetrics) {
      fontBoundingBoxAscent = ascent;
      fontBoundingBoxDescent = descent;
      rawFontBoundingBoxAscent = rawAscent;
      rawFontBoundingBoxDescent = rawDescent;
      _hasLineMetrics = true;
    } else {
      fontBoundingBoxAscent = math.max(fontBoundingBoxAscent, ascent);
      fontBoundingBoxDescent = math.max(fontBoundingBoxDescent, descent);
      rawFontBoundingBoxAscent = math.max(rawFontBoundingBoxAscent, rawAscent);
      rawFontBoundingBoxDescent = math.max(rawFontBoundingBoxDescent, rawDescent);
    }
  }
}

/// Counts text metrics queries sent to the browser, so tests can pin which operations make them.
int debugTextMetricsQueryCount = 0;

extension DomTextMetricsExtension on DomTextMetrics {
  ui.Rect getSelection(int start, int end) {
    debugTextMetricsQueryCount++;
    final List<DomRectReadOnly> rects = getSelectionRects(start, end);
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

  ui.Rect getBounds(int start, int end) {
    debugTextMetricsQueryCount++;
    final DomRectReadOnly box = getActualBoundingBox(start, end);
    return ui.Rect.fromLTWH(box.left, box.top, box.width, box.height);
  }
}
