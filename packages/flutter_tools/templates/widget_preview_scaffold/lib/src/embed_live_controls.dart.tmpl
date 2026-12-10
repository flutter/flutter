// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:widget_preview_scaffold/src/controls.dart';
import 'package:widget_preview_scaffold/src/utils/url/url.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart';

const _kBarBackgroundColor = Color(0xFF1E1E1E);
const _kBarBorderColor = Color(0xFF333333);
const _kBarPadding = EdgeInsets.symmetric(horizontal: 10, vertical: 6);
const _kBarWrapSpacing = 6.0;
const _kCompactFontSize = 12.0;
const _kCompactLabelFontSize = 11.0;
const _kDesktopPresetWidth = 1280.0;
const _kDimensionFieldBorderRadius = 6.0;
const _kDimensionFieldPadding = EdgeInsets.all(6);
const _kDimensionFieldWidth = 58.0;
const _kDropdownIconSize = 16.0;
const _kErrorBannerBackground = Color(0xFF451A1A);
const _kErrorBannerBorder = Color(0xFF991B1B);
const _kErrorTextColor = Color(0xFFFCA5A5);
const _kFrameBorderColor = Color(0x33888888);
const _kGripColor = Color(0x99888888);
const _kGripHoverColor = Color(0xFF3B82F6);
const _kInlineControlGap = 4.0;
const _kMenuMaxItemWidth = 320.0;
const _kMinResizeExtent = 120.0;
const _kMobilePresetWidth = 375.0;
const _kPreviewSelectorMaxWidth = 240.0;
const _kResizeCornerIconSize = 10.0;
const _kResizeGripLength = 28.0;
const _kResizeGripRadius = 2.0;
const _kResizeGripThickness = 4.0;
const _kResizeHandleThickness = 12.0;
const _kSelectedAccentColor = Color(0xFF2563EB);
const _kTabletPresetWidth = 768.0;

const _kWidthPresets = <({Key key, String label, double? width})>[
  (key: Key('embed-live-width-responsive'), label: 'Responsive', width: null),
  (
    key: Key('embed-live-width-375'),
    label: '375px',
    width: _kMobilePresetWidth,
  ),
  (
    key: Key('embed-live-width-768'),
    label: '768px',
    width: _kTabletPresetWidth,
  ),
  (
    key: Key('embed-live-width-1280'),
    label: '1280px',
    width: _kDesktopPresetWidth,
  ),
];

/// Top toolbar for `/live` embed mode, providing preview selection, brightness,
/// Light+Dark split, viewport presets, zoom, bounds overlay, canonical
/// `previewId` copy, and live reload.
class EmbedLiveTopBar extends StatelessWidget {
  const EmbedLiveTopBar({
    required this.isSplitBrightness,
    required this.isSyncing,
    required this.onBoundsToggled,
    required this.onDismissSyncError,
    required this.onParamsChanged,
    required this.onSplitBrightnessChanged,
    required this.onSyncPressed,
    required this.onZoomChanged,
    required this.params,
    required this.previews,
    required this.resolvedPreviewId,
    required this.showBounds,
    this.syncErrorMessage,
    super.key,
  });

  /// Whether side-by-side Light and Dark panes are active.
  final bool isSplitBrightness;

  /// Whether a live `POST __api/sync` request is currently in flight.
  final bool isSyncing;

  /// Toggles the render-box bounds overlay.
  final VoidCallback onBoundsToggled;

  /// Dismisses the active [syncErrorMessage] banner.
  final VoidCallback onDismissSyncError;

  /// Applies updated embed URL parameters from toolbar controls.
  final ValueChanged<EmbedPreviewParams> onParamsChanged;

  /// Toggles side-by-side Light and Dark mode.
  final ValueChanged<bool> onSplitBrightnessChanged;

  /// Triggers an on-demand sync and viewer catch-up reload.
  final VoidCallback onSyncPressed;

  /// Updates the active canvas zoom level.
  final ValueChanged<double> onZoomChanged;

  /// Current embed view parameters reflected in toolbar state.
  final EmbedPreviewParams params;

  /// All available previews populated in the preview selector menu.
  final List<WidgetPreview> previews;

  /// Canonical ID of the currently focused single preview, or `null` in gallery.
  final String? resolvedPreviewId;

  /// Whether the render-box bounds overlay is currently enabled.
  final bool showBounds;

  /// Compilation or sync error message shown in the error banner, if any.
  final String? syncErrorMessage;

  void _selectBrightness(Brightness target) {
    final bool clearToAuto = !isSplitBrightness && params.brightness == target;
    if (isSplitBrightness) {
      onSplitBrightnessChanged(false);
    }
    onParamsChanged(
      params.copyWith(brightness: target, clearBrightness: clearToAuto),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double zoom = params.zoom ?? EmbedPreviewParams.kDefaultZoom;
    final String selectedPreviewValue =
        resolvedPreviewId ?? EmbedPreviewParams.kAllPreviewsValue;

    return Theme(
      data: ThemeData.dark(),
      child: Material(
        color: _kBarBackgroundColor,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Container(
              padding: _kBarPadding,
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: _kBarBorderColor)),
              ),
              child: Wrap(
                spacing: _kBarWrapSpacing,
                runSpacing: _kBarWrapSpacing,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  _buildPreviewSelector(selectedPreviewValue),
                  for (final (Brightness target, Key key, String label)
                      in const <(Brightness, Key, String)>[
                        (
                          Brightness.light,
                          Key('embed-live-brightness-light'),
                          'Light',
                        ),
                        (
                          Brightness.dark,
                          Key('embed-live-brightness-dark'),
                          'Dark',
                        ),
                      ])
                    _buildToggleButton(
                      key: key,
                      label: label,
                      selected:
                          !isSplitBrightness && params.brightness == target,
                      onPressed: () => _selectBrightness(target),
                    ),
                  if (!params.isAllPreviews)
                    _buildToggleButton(
                      key: const Key('embed-live-split-brightness'),
                      label: 'Light + Dark',
                      selected: isSplitBrightness,
                      onPressed: () =>
                          onSplitBrightnessChanged(!isSplitBrightness),
                    ),
                  for (final (:Key key, :String label, :double? width)
                      in _kWidthPresets)
                    _buildToggleButton(
                      key: key,
                      label: label,
                      selected: params.width == width && params.height == null,
                      onPressed: () => onParamsChanged(
                        params.copyWith(
                          width: width,
                          clearWidth: width == null,
                          clearHeight: true,
                        ),
                      ),
                    ),
                  _ViewportSizeInputs(
                    onParamsChanged: onParamsChanged,
                    params: params,
                  ),
                  _buildZoomControls(zoom),
                  _buildToggleButton(
                    key: const Key('embed-live-bounds-toggle'),
                    label: 'Bounds',
                    selected: showBounds,
                    onPressed: onBoundsToggled,
                  ),
                  if (resolvedPreviewId case final String previewId)
                    CopyFeedbackButton(
                      key: const Key('embed-live-copy-preview-id'),
                      copiedLabel: 'Copied ID!',
                      icon: Icons.copy,
                      label: previewId.split('/').last,
                      style: _compactButtonStyle(),
                      textToCopy: previewId,
                    ),
                  OutlinedButton(
                    key: const Key('embed-live-sync-button'),
                    onPressed: isSyncing ? null : onSyncPressed,
                    style: _compactButtonStyle(),
                    child: Text(isSyncing ? 'Syncing...' : 'Reload'),
                  ),
                ],
              ),
            ),
            if (syncErrorMessage case final String error when error.isNotEmpty)
              Container(
                key: const Key('embed-live-error-banner'),
                padding: _kBarPadding,
                decoration: const BoxDecoration(
                  color: _kErrorBannerBackground,
                  border: Border(
                    bottom: BorderSide(color: _kErrorBannerBorder),
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        error,
                        style: const TextStyle(
                          fontSize: _kCompactFontSize,
                          color: _kErrorTextColor,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const Key('embed-live-error-dismiss'),
                      icon: const Icon(Icons.close, size: _kDropdownIconSize),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: onDismissSyncError,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _formatPreviewLabel(WidgetPreview preview) {
    final String group = preview.previewData.group;
    return '${preview.name ?? preview.functionName}'
        '${group.isNotEmpty ? ' [$group]' : ''}';
  }

  String _selectedPreviewLabel(String selectedValue) {
    if (selectedValue == EmbedPreviewParams.kAllPreviewsValue) {
      return 'All Previews (${previews.length})';
    }
    for (final WidgetPreview preview in previews) {
      if (preview.id == selectedValue) {
        return _formatPreviewLabel(preview);
      }
    }
    return selectedValue;
  }

  Widget _buildPreviewSelector(String selectedValue) {
    const itemTextStyle = TextStyle(
      fontSize: _kCompactFontSize,
      color: Colors.white,
    );
    return MenuAnchor(
      style: const MenuStyle(
        backgroundColor: WidgetStatePropertyAll<Color>(_kBarBackgroundColor),
        side: WidgetStatePropertyAll<BorderSide>(
          BorderSide(color: _kBarBorderColor),
        ),
      ),
      menuChildren: <Widget>[
        MenuItemButton(
          onPressed: () =>
              onParamsChanged(params.copyWith(clearPreviewId: true)),
          child: Text(
            'All Previews (${previews.length})',
            style: itemTextStyle,
          ),
        ),
        for (final WidgetPreview preview in previews)
          MenuItemButton(
            onPressed: () =>
                onParamsChanged(params.copyWith(previewId: preview.id)),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _kMenuMaxItemWidth),
              child: Text(
                _formatPreviewLabel(preview),
                style: itemTextStyle,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
      ],
      builder: (BuildContext _, MenuController menuController, Widget? _) =>
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: _kPreviewSelectorMaxWidth,
            ),
            child: OutlinedButton(
              key: const Key('embed-live-preview-selector'),
              onPressed: () => menuController.isOpen
                  ? menuController.close()
                  : menuController.open(),
              style: _compactButtonStyle(),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Flexible(
                    child: Text(
                      _selectedPreviewLabel(selectedValue),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: _kInlineControlGap),
                  const Icon(Icons.arrow_drop_down, size: _kDropdownIconSize),
                ],
              ),
            ),
          ),
    );
  }

  Widget _buildZoomControls(double zoom) {
    final bool canZoomOut =
        zoom > EmbedPreviewParams.kMinZoom + EmbedPreviewParams.kZoomEpsilon;
    final bool canZoomIn =
        zoom < EmbedPreviewParams.kMaxZoom - EmbedPreviewParams.kZoomEpsilon;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        OutlinedButton(
          key: const Key('embed-live-zoom-out'),
          onPressed: canZoomOut
              ? () => onZoomChanged(zoom - EmbedPreviewParams.kZoomStep)
              : null,
          style: _compactButtonStyle(),
          child: const Text('-'),
        ),
        const SizedBox(width: _kInlineControlGap),
        OutlinedButton(
          key: const Key('embed-live-zoom-reset'),
          onPressed: () => onZoomChanged(EmbedPreviewParams.kDefaultZoom),
          style: _compactButtonStyle(),
          child: Text('${(zoom * 100).round()}%'),
        ),
        const SizedBox(width: _kInlineControlGap),
        OutlinedButton(
          key: const Key('embed-live-zoom-in'),
          onPressed: canZoomIn
              ? () => onZoomChanged(zoom + EmbedPreviewParams.kZoomStep)
              : null,
          style: _compactButtonStyle(),
          child: const Text('+'),
        ),
      ],
    );
  }

  Widget _buildToggleButton({
    required Key key,
    required String label,
    required VoidCallback onPressed,
    required bool selected,
  }) => OutlinedButton(
    key: key,
    onPressed: onPressed,
    style: _compactButtonStyle(selected: selected),
    child: Text(label),
  );
}

ButtonStyle _compactButtonStyle({bool selected = false}) =>
    OutlinedButton.styleFrom(
      padding: _kBarPadding,
      minimumSize: Size.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const TextStyle(fontSize: _kCompactFontSize),
      backgroundColor: selected ? _kSelectedAccentColor : null,
      foregroundColor: Colors.white,
      side: BorderSide(
        color: selected ? _kSelectedAccentColor : _kBarBorderColor,
      ),
    );

class _ViewportSizeInputs extends StatefulWidget {
  const _ViewportSizeInputs({
    required this.onParamsChanged,
    required this.params,
  });

  final ValueChanged<EmbedPreviewParams> onParamsChanged;
  final EmbedPreviewParams params;

  @override
  State<_ViewportSizeInputs> createState() => _ViewportSizeInputsState();
}

class _ViewportSizeInputsState extends State<_ViewportSizeInputs> {
  late final _widthController = TextEditingController(
    text: _formatDimension(widget.params.width),
  );
  late final _heightController = TextEditingController(
    text: _formatDimension(widget.params.height),
  );
  final _widthFocusNode = FocusNode();
  final _heightFocusNode = FocusNode();

  static String _formatDimension(double? value) =>
      value == null ? '' : formatEmbedNumericParam(value);

  @override
  void initState() {
    super.initState();
    _widthFocusNode.addListener(() {
      if (!_widthFocusNode.hasFocus) {
        _commitDimension(isWidth: true);
      }
    });
    _heightFocusNode.addListener(() {
      if (!_heightFocusNode.hasFocus) {
        _commitDimension(isWidth: false);
      }
    });
  }

  @override
  void didUpdateWidget(_ViewportSizeInputs oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncController(
      _widthController,
      oldWidget.params.width,
      widget.params.width,
    );
    _syncController(
      _heightController,
      oldWidget.params.height,
      widget.params.height,
    );
  }

  static void _syncController(
    TextEditingController controller,
    double? previous,
    double? current,
  ) {
    if (previous != current) {
      final String formatted = _formatDimension(current);
      if (controller.text != formatted) {
        controller.text = formatted;
      }
    }
  }

  @override
  void dispose() {
    _widthFocusNode.dispose();
    _heightFocusNode.dispose();
    _widthController.dispose();
    _heightController.dispose();
    super.dispose();
  }

  void _commitDimension({required bool isWidth}) {
    final TextEditingController controller = isWidth
        ? _widthController
        : _heightController;
    final double? current = isWidth
        ? widget.params.width
        : widget.params.height;
    final String raw = controller.text.trim();
    if (raw.isEmpty) {
      controller.text = '';
      if (current != null) {
        widget.onParamsChanged(
          widget.params.copyWith(clearWidth: isWidth, clearHeight: !isWidth),
        );
      }
      return;
    }
    final double? parsed = double.tryParse(raw);
    if (parsed == null || !parsed.isFinite || parsed <= 0) {
      controller.text = _formatDimension(current);
      return;
    }
    final String normalized = formatEmbedNumericParam(parsed);
    if (controller.text != normalized) {
      controller.text = normalized;
    }
    if (current != parsed) {
      widget.onParamsChanged(
        isWidth
            ? widget.params.copyWith(width: parsed)
            : widget.params.copyWith(height: parsed),
      );
    }
  }

  Widget _buildDimensionField({
    required TextEditingController controller,
    required FocusNode focusNode,
    required bool isWidth,
    required Key key,
  }) {
    final borderRadius = BorderRadius.circular(_kDimensionFieldBorderRadius);
    return SizedBox(
      width: _kDimensionFieldWidth,
      child: TextField(
        key: key,
        controller: controller,
        focusNode: focusNode,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: _kCompactFontSize,
          color: Colors.white,
        ),
        decoration: InputDecoration(
          hintText: 'auto',
          hintStyle: const TextStyle(
            fontSize: _kCompactLabelFontSize,
            color: Colors.white38,
          ),
          isDense: true,
          contentPadding: _kDimensionFieldPadding,
          enabledBorder: OutlineInputBorder(
            borderRadius: borderRadius,
            borderSide: const BorderSide(color: _kBarBorderColor),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: borderRadius,
            borderSide: const BorderSide(color: _kSelectedAccentColor),
          ),
        ),
        onSubmitted: (_) => _commitDimension(isWidth: isWidth),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const labelStyle = TextStyle(
      fontSize: _kCompactLabelFontSize,
      color: Colors.white70,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const Text('W', style: labelStyle),
        const SizedBox(width: _kInlineControlGap),
        _buildDimensionField(
          controller: _widthController,
          focusNode: _widthFocusNode,
          isWidth: true,
          key: const Key('embed-live-width-input'),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: _kInlineControlGap),
          child: Text(
            '\u00D7',
            style: TextStyle(
              fontSize: _kCompactFontSize,
              color: Colors.white70,
            ),
          ),
        ),
        const Text('H', style: labelStyle),
        const SizedBox(width: _kInlineControlGap),
        _buildDimensionField(
          controller: _heightController,
          focusNode: _heightFocusNode,
          isWidth: false,
          key: const Key('embed-live-height-input'),
        ),
      ],
    );
  }
}

enum _ResizeHandleKind { width, height, corner }

/// Interactive single-preview frame with right, bottom, and corner drag-resize
/// handles for `/live` mode.
class EmbedLiveResizableFrame extends StatefulWidget {
  const EmbedLiveResizableFrame({
    required this.child,
    required this.logicalFrameKey,
    required this.minHeight,
    required this.minWidth,
    required this.onParamsChanged,
    required this.params,
    required this.zoom,
    this.resolvedHeight,
    this.resolvedWidth,
    super.key,
  });

  final Widget child;
  final GlobalKey logicalFrameKey;
  final double minHeight;
  final double minWidth;
  final EmbedParamsChangedCallback onParamsChanged;
  final EmbedPreviewParams params;
  final double? resolvedHeight;
  final double? resolvedWidth;
  final double zoom;

  /// Deflates bounded stage [constraints] by the drag-handle thickness so
  /// handles stay within the visible preview stage bounds.
  static BoxConstraints deflateStageConstraints(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: math.max(
          _kMinResizeExtent,
          constraints.maxWidth - _kResizeHandleThickness,
        ),
        maxHeight: math.max(
          _kMinResizeExtent,
          constraints.maxHeight - _kResizeHandleThickness,
        ),
      );

  @override
  State<EmbedLiveResizableFrame> createState() =>
      _EmbedLiveResizableFrameState();
}

class _EmbedLiveResizableFrameState extends State<EmbedLiveResizableFrame> {
  _ResizeHandleKind? _activeKind;
  double? _dragHeight;
  double? _dragWidth;
  _ResizeHandleKind? _hoveredKind;
  EmbedPreviewParams? _pendingDragParams;

  Size? _currentLogicalFrameSize() {
    final RenderObject? renderObject = widget.logicalFrameKey.currentContext
        ?.findRenderObject();
    return renderObject is RenderBox &&
            renderObject.attached &&
            renderObject.hasSize
        ? renderObject.size
        : null;
  }

  void _startDrag(_ResizeHandleKind kind) {
    final Size? frameSize = _currentLogicalFrameSize();
    setState(() {
      _activeKind = kind;
      if (kind != .height) {
        _dragWidth =
            widget.resolvedWidth ?? frameSize?.width ?? widget.minWidth;
      }
      if (kind != .width) {
        _dragHeight =
            widget.resolvedHeight ?? frameSize?.height ?? widget.minHeight;
      }
    });
  }

  void _updateDrag(_ResizeHandleKind kind, Offset delta) {
    double? clampedWidth;
    double? clampedHeight;
    if (kind != .height) {
      _dragWidth = _dragWidth! + delta.dx / widget.zoom;
      clampedWidth = math.max(_kMinResizeExtent, _dragWidth!).roundToDouble();
    }
    if (kind != .width) {
      _dragHeight = _dragHeight! + delta.dy / widget.zoom;
      clampedHeight = math.max(_kMinResizeExtent, _dragHeight!).roundToDouble();
    }
    final EmbedPreviewParams nextParams = widget.params.copyWith(
      height: clampedHeight,
      width: clampedWidth,
    );
    _pendingDragParams = nextParams;
    widget.onParamsChanged(nextParams, updateUrl: false);
  }

  void _endDrag() {
    final EmbedPreviewParams? committedParams = _pendingDragParams;
    _pendingDragParams = null;
    setState(() {
      _activeKind = null;
      _dragWidth = null;
      _dragHeight = null;
    });
    if (committedParams != null) {
      widget.onParamsChanged(committedParams);
    }
  }

  Widget _buildHandle(_ResizeHandleKind kind) {
    final (Key key, MouseCursor cursor) = switch (kind) {
      .width => (
        const Key('embed-live-resize-width'),
        SystemMouseCursors.resizeLeftRight,
      ),
      .height => (
        const Key('embed-live-resize-height'),
        SystemMouseCursors.resizeUpDown,
      ),
      .corner => (
        const Key('embed-live-resize-corner'),
        SystemMouseCursors.resizeDownRight,
      ),
    };
    final Color color = _hoveredKind == kind || _activeKind == kind
        ? _kGripHoverColor
        : _kGripColor;
    final Widget grip = switch (kind) {
      .corner => Icon(
        Icons.south_east,
        size: _kResizeCornerIconSize,
        color: color,
      ),
      .width || .height => DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(_kResizeGripRadius),
        ),
        child: SizedBox(
          width: kind == .width ? _kResizeGripThickness : _kResizeGripLength,
          height: kind == .width ? _kResizeGripLength : _kResizeGripThickness,
        ),
      ),
    };
    return MouseRegion(
      key: key,
      cursor: cursor,
      onEnter: (_) => setState(() => _hoveredKind = kind),
      onExit: (_) {
        if (_hoveredKind == kind) {
          setState(() => _hoveredKind = null);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        onPanStart: (_) => _startDrag(kind),
        onPanUpdate: (DragUpdateDetails details) =>
            _updateDrag(kind, details.delta),
        onPanEnd: (_) => _endDrag(),
        onPanCancel: _endDrag,
        onDoubleTap: () => widget.onParamsChanged(
          widget.params.copyWith(
            clearHeight: kind != .width,
            clearWidth: kind != .height,
          ),
        ),
        child: Center(child: grip),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget frame = Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(
            right: _kResizeHandleThickness,
            bottom: _kResizeHandleThickness,
          ),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: const BoxDecoration(
              border: Border.fromBorderSide(
                BorderSide(color: _kFrameBorderColor),
              ),
            ),
            child: widget.child,
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          bottom: _kResizeHandleThickness,
          width: _kResizeHandleThickness,
          child: _buildHandle(.width),
        ),
        Positioned(
          left: 0,
          right: _kResizeHandleThickness,
          bottom: 0,
          height: _kResizeHandleThickness,
          child: _buildHandle(.height),
        ),
        Positioned(
          right: 0,
          bottom: 0,
          width: _kResizeHandleThickness,
          height: _kResizeHandleThickness,
          child: _buildHandle(.corner),
        ),
      ],
    );
    return SingleChildScrollView(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: widget.minWidth + _kResizeHandleThickness,
            minHeight: widget.minHeight + _kResizeHandleThickness,
          ),
          child: Center(child: frame),
        ),
      ),
    );
  }
}
