// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'theme/theme.dart';
import 'utils/url/url.dart';
import 'widget_preview_scaffold_controller.dart';

enum _PreviewSearchFilter {
  groupName('Group name'),
  previewName('Preview name'),
  containingScript('Containing script'),
  containingPackage('Containing package');

  const _PreviewSearchFilter(this.label);

  final String label;
}

abstract class _SearchFilterConfig {
  const _SearchFilterConfig(this.filter, this._controller);

  final _PreviewSearchFilter filter;
  final WidgetPreviewScaffoldController _controller;

  String get label => filter.label;

  ValueListenable<bool> listenable();

  bool onToggle();
}

class _GroupSearchFilter extends _SearchFilterConfig {
  const _GroupSearchFilter(WidgetPreviewScaffoldController controller)
    : super(_PreviewSearchFilter.groupName, controller);

  @override
  ValueListenable<bool> listenable() => _controller.searchByGroupNameListenable;

  @override
  bool onToggle() => _controller.toggleSearchByGroupName();
}

class _PreviewNameSearchFilter extends _SearchFilterConfig {
  const _PreviewNameSearchFilter(WidgetPreviewScaffoldController controller)
    : super(_PreviewSearchFilter.previewName, controller);

  @override
  ValueListenable<bool> listenable() =>
      _controller.searchByPreviewNameListenable;

  @override
  bool onToggle() => _controller.toggleSearchByPreviewName();
}

class _ContainingScriptSearchFilter extends _SearchFilterConfig {
  const _ContainingScriptSearchFilter(
    WidgetPreviewScaffoldController controller,
  ) : super(_PreviewSearchFilter.containingScript, controller);

  @override
  ValueListenable<bool> listenable() =>
      _controller.searchByContainingScriptListenable;

  @override
  bool onToggle() => _controller.toggleSearchByContainingScript();
}

class _ContainingPackageSearchFilter extends _SearchFilterConfig {
  const _ContainingPackageSearchFilter(
    WidgetPreviewScaffoldController controller,
  ) : super(_PreviewSearchFilter.containingPackage, controller);

  @override
  ValueListenable<bool> listenable() =>
      _controller.searchByContainingPackageListenable;

  @override
  bool onToggle() => _controller.toggleSearchByContainingPackage();
}

/// Intercepts `Ctrl`/`Cmd` + scroll-wheel pointer signals via
/// [PointerSignalResolver], accumulating fractional trackpad deltas before
/// stepping [zoom] by [EmbedPreviewParams.kZoomStep].
class PreviewPointerScrollZoom extends StatefulWidget {
  const PreviewPointerScrollZoom({
    required this.child,
    required this.onZoomChanged,
    required this.zoom,
    super.key,
  });

  /// Scroll delta threshold (in logical pixels) per discrete
  /// [EmbedPreviewParams.kZoomStep].
  static const kScrollDeltaPerZoomStep = 20.0;

  /// Preview subtree wrapped by this scroll-zoom interceptor.
  final Widget child;

  /// Invoked with the clamped zoom multiplier whenever zoom changes.
  final ValueChanged<double> onZoomChanged;

  /// Current zoom multiplier.
  final double zoom;

  @override
  State<PreviewPointerScrollZoom> createState() =>
      _PreviewPointerScrollZoomState();
}

class _PreviewPointerScrollZoomState extends State<PreviewPointerScrollZoom> {
  double _accumulatedScrollDy = 0.0;
  late double _currentZoom = widget.zoom;

  @override
  void didUpdateWidget(PreviewPointerScrollZoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    _currentZoom = widget.zoom;
  }

  void _handlePointerScroll(PointerScrollEvent event) {
    final double dy = event.scrollDelta.dy;
    if (dy == 0) {
      return;
    }
    if (!HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isMetaPressed) {
      _accumulatedScrollDy = 0.0;
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      _handleResolvedScroll,
    );
  }

  void _handleResolvedScroll(PointerSignalEvent resolvedEvent) {
    if (!mounted || resolvedEvent is! PointerScrollEvent) {
      return;
    }
    final double dy = resolvedEvent.scrollDelta.dy;
    if (dy * _accumulatedScrollDy < 0) {
      _accumulatedScrollDy = 0.0;
    }
    const double threshold = PreviewPointerScrollZoom.kScrollDeltaPerZoomStep;
    if (dy.abs() >= threshold) {
      _accumulatedScrollDy = 0.0;
    } else {
      _accumulatedScrollDy += dy;
      if (_accumulatedScrollDy.abs() < threshold) {
        return;
      }
      _accumulatedScrollDy = _accumulatedScrollDy.remainder(threshold);
    }
    final double stepDelta = dy < 0
        ? EmbedPreviewParams.kZoomStep
        : -EmbedPreviewParams.kZoomStep;
    final double nextZoom = EmbedPreviewParams.clampZoom(
      _currentZoom + stepDelta,
    );
    if ((nextZoom - _currentZoom).abs() > EmbedPreviewParams.kZoomEpsilon) {
      _currentZoom = nextZoom;
      widget.onZoomChanged(nextZoom);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _PointerScrollZoomCatcher(
      onPointerScroll: _handlePointerScroll,
      child: widget.child,
    );
  }
}

class _PointerScrollZoomCatcher extends SingleChildRenderObjectWidget {
  const _PointerScrollZoomCatcher({required this.onPointerScroll, super.child});

  final ValueChanged<PointerScrollEvent> onPointerScroll;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderPointerScrollZoomCatcher(onPointerScroll: onPointerScroll);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPointerScrollZoomCatcher renderObject,
  ) {
    renderObject.onPointerScroll = onPointerScroll;
  }
}

class _RenderPointerScrollZoomCatcher extends RenderProxyBox {
  _RenderPointerScrollZoomCatcher({required this.onPointerScroll});

  ValueChanged<PointerScrollEvent> onPointerScroll;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) {
      return false;
    }
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      // Prepend before hitTestChildren so this box registers first with
      // PointerSignalResolver ahead of both outer and preview-internal Scrollables.
      result.add(BoxHitTestEntry(this, position));
      hitTestChildren(result, position: position);
      return true;
    }
    if (hitTestChildren(result, position: position) || hitTestSelf(position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }

  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {
    if (event is PointerScrollEvent) {
      onPointerScroll(event);
    }
  }
}

/// Provides controls to change the zoom level of a [WidgetPreview].
class ZoomControls extends StatelessWidget {
  /// Provides controls to change the zoom level of a [WidgetPreview].
  const ZoomControls({super.key, required this._transformationController});

  final TransformationController _transformationController;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Color onSurface = theme.colorScheme.onSurface;
    final Color disabledColor = onSurface.withValues(alpha: 0.38);
    return _ControlDecorator(
      child: ValueListenableBuilder<Matrix4>(
        valueListenable: _transformationController,
        builder: (context, matrix, _) {
          final double scale = matrix.entry(0, 0);
          final String scalePercentage = '${(scale * 100).toStringAsFixed(0)}%';
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Zoom out',
                style: theme.iconButtonTheme.style,
                onPressed:
                    scale >
                        EmbedPreviewParams.kMinZoom +
                            EmbedPreviewParams.kZoomEpsilon
                    ? _zoomOut
                    : null,
                icon: const Icon(Icons.zoom_out),
                color: onSurface,
                disabledColor: disabledColor,
              ),
              Flexible(
                child: SizedBox(
                  width: 100,
                  height: defaultButtonHeight,
                  child: Slider(
                    min: EmbedPreviewParams.kMinZoom,
                    max: EmbedPreviewParams.kMaxZoom,
                    value: EmbedPreviewParams.clampZoom(scale),
                    onChanged: _setScale,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Zoom in',
                style: theme.iconButtonTheme.style,
                onPressed:
                    scale <
                        EmbedPreviewParams.kMaxZoom -
                            EmbedPreviewParams.kZoomEpsilon
                    ? _zoomIn
                    : null,
                icon: const Icon(Icons.zoom_in_sharp),
                color: onSurface,
                disabledColor: disabledColor,
              ),
              IconButton(
                tooltip: 'Reset zoom',
                style: theme.iconButtonTheme.style,
                onPressed:
                    (scale - EmbedPreviewParams.kDefaultZoom).abs() >
                        EmbedPreviewParams.kZoomEpsilon
                    ? _reset
                    : null,
                icon: const Icon(Icons.zoom_out_map),
                color: onSurface,
                disabledColor: disabledColor,
              ),
              SizedBox(
                width: 36,
                child: Text(
                  scalePercentage,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    color: onSurface,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _zoomIn() {
    final double currentScale = _transformationController.value.entry(0, 0);
    _setScale(currentScale + EmbedPreviewParams.kZoomStep);
  }

  void _zoomOut() {
    final double currentScale = _transformationController.value.entry(0, 0);
    _setScale(currentScale - EmbedPreviewParams.kZoomStep);
  }

  void _setScale(double scale) {
    final double clampedScale = EmbedPreviewParams.clampZoom(scale);
    _transformationController.value = Matrix4.diagonal3Values(
      clampedScale,
      clampedScale,
      1.0,
    );
  }

  void _reset() {
    _transformationController.value = Matrix4.identity();
  }
}

class _ControlDecorator extends StatelessWidget {
  const _ControlDecorator({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(densePadding),
      decoration: BoxDecoration(
        color: Colors.grey[300],
        borderRadius: defaultBorderRadius,
      ),
      child: child,
    );
  }
}

/// Allows for controlling the grid vs layout view in the preview environment.
class LayoutTypeSelector extends StatelessWidget {
  const LayoutTypeSelector({super.key, required this.controller});

  final WidgetPreviewScaffoldController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _ControlDecorator(
      child: ValueListenableBuilder<LayoutType>(
        valueListenable: controller.layoutTypeListenable,
        builder: (context, selectedLayout, _) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                style: theme.iconButtonTheme.style,
                visualDensity: VisualDensity.compact,
                onPressed: () => controller.layoutType = LayoutType.gridView,
                icon: Icon(Icons.grid_on),
                color: selectedLayout == LayoutType.gridView
                    ? Colors.blue
                    : Colors.black,
              ),
              IconButton(
                onPressed: () => controller.layoutType = LayoutType.listView,
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.view_list),
                color: selectedLayout == LayoutType.listView
                    ? Colors.blue
                    : Colors.black,
              ),
            ],
          );
        },
      ),
    );
  }
}

class WidgetInspectorToggle extends StatelessWidget {
  const WidgetInspectorToggle({super.key, required this.controller});

  final WidgetPreviewScaffoldController controller;

  @override
  Widget build(BuildContext context) {
    return _ControlDecorator(
      child: ValueListenableBuilder(
        valueListenable: controller.widgetInspectorVisible,
        builder: (context, widgetInspectorVisible, _) {
          final theme = Theme.of(context);
          return IconButton(
            style: theme.iconButtonTheme.style,
            visualDensity: VisualDensity.compact,
            onPressed: controller.toggleWidgetInspectorVisible,
            // TODO(bkonyi): replace with widget inspector icon.
            icon: Icon(Icons.image_search),
            color: widgetInspectorVisible ? Colors.blue : Colors.black,
          );
        },
      ),
    );
  }
}

/// A toggle button that enables / disables filtering previews by the currently
/// selected source file.
///
/// This control is hidden if the DTD Editor service isn't available.
class FilterBySelectedFileToggle extends StatelessWidget {
  const FilterBySelectedFileToggle({super.key, required this.controller});

  @visibleForTesting
  static const kTooltip = 'Filter previews by selected file';

  final WidgetPreviewScaffoldController controller;

  @override
  Widget build(BuildContext context) {
    return _ControlDecorator(
      child: ValueListenableBuilder(
        valueListenable: controller.filterBySelectedFileListenable,
        builder: (context, value, child) {
          return IconButton(
            onPressed: controller.toggleFilterBySelectedFile,
            icon: Icon(Icons.file_open),
            color: value ? Colors.blue : Colors.black,
            tooltip: kTooltip,
          );
        },
      ),
    );
  }
}

/// A button that triggers a "soft" restart of a previewed widget.
///
/// A soft restart removes the previewed widget from the widget tree for a frame before
/// re-inserting it on the next frame. This has the effect of re-running local initializers in
/// State objects, which normally requires a hot restart to accomplish in a normal application.
class SoftRestartButton extends StatelessWidget {
  const SoftRestartButton({super.key, required this.softRestartListenable});

  final ValueNotifier<bool> softRestartListenable;

  @override
  Widget build(BuildContext context) {
    return _ControlDecorator(
      child: IconButton(
        tooltip: 'Hot restart',
        onPressed: _onRestart,
        icon: Icon(Icons.refresh),
        color: Colors.black,
      ),
    );
  }

  void _onRestart() {
    softRestartListenable.value = true;
  }
}

/// A button that triggers a restart of the widget previewer through a hot restart request made
/// through DTD.
class WidgetPreviewerRestartButton extends StatelessWidget {
  const WidgetPreviewerRestartButton({super.key, required this.controller});

  final WidgetPreviewScaffoldController controller;

  @override
  Widget build(BuildContext context) {
    return _ControlDecorator(
      child: IconButton(
        tooltip: 'Restart the Widget Previewer',
        onPressed: controller.dtdServices.hotRestartPreviewer,
        icon: Icon(Icons.restart_alt),
        color: Colors.black,
      ),
    );
  }
}

/// Controls for searching and filtering widget previews.
///
/// This widget combines a text query field with a popup menu for selecting
/// which preview fields are included in search.
class PreviewSearchControls extends StatefulWidget {
  const PreviewSearchControls({super.key, required this.controller});

  final WidgetPreviewScaffoldController controller;

  @override
  State<PreviewSearchControls> createState() => _PreviewSearchControlsState();
}

class _PreviewSearchControlsState extends State<PreviewSearchControls> {
  late final TextEditingController _searchController;
  late final List<_SearchFilterConfig> _searchFilters;

  @override
  void initState() {
    super.initState();
    _searchFilters = <_SearchFilterConfig>[
      _GroupSearchFilter(widget.controller),
      _PreviewNameSearchFilter(widget.controller),
      _ContainingScriptSearchFilter(widget.controller),
      _ContainingPackageSearchFilter(widget.controller),
    ];
    _searchController = TextEditingController(
      text: widget.controller.searchQueryListenable.value,
    );
    widget.controller.searchQueryListenable.addListener(
      _syncControllerQueryToTextField,
    );
  }

  @override
  void didUpdateWidget(covariant PreviewSearchControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.controller, widget.controller)) {
      return;
    }
    oldWidget.controller.searchQueryListenable.removeListener(
      _syncControllerQueryToTextField,
    );
    widget.controller.searchQueryListenable.addListener(
      _syncControllerQueryToTextField,
    );
    _searchFilters
      ..clear()
      ..addAll(<_SearchFilterConfig>[
        _GroupSearchFilter(widget.controller),
        _PreviewNameSearchFilter(widget.controller),
        _ContainingScriptSearchFilter(widget.controller),
        _ContainingPackageSearchFilter(widget.controller),
      ]);
    _syncControllerQueryToTextField();
  }

  @override
  void dispose() {
    widget.controller.searchQueryListenable.removeListener(
      _syncControllerQueryToTextField,
    );
    _searchController.dispose();
    super.dispose();
  }

  void _syncControllerQueryToTextField() {
    final query = widget.controller.searchQueryListenable.value;
    if (_searchController.text == query) {
      return;
    }

    _searchController.value = _searchController.value.copyWith(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
      composing: TextRange.empty,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return _ControlDecorator(
      child: Row(
        children: [
          Expanded(
            child: SizedBox(
              height: defaultButtonHeight,
              child: TextField(
                controller: _searchController,
                style: theme.regularTextStyleWithColor(Colors.black),
                cursorColor: Colors.black,
                textAlignVertical: TextAlignVertical.center,
                onChanged: widget.controller.updateSearchQuery,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Search previews',
                  hintStyle: theme.regularTextStyleWithColor(Colors.black54),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(
                    vertical: densePadding,
                    horizontal: denseSpacing,
                  ),
                  prefixIcon: Icon(
                    Icons.search,
                    size: defaultIconSize,
                    color: Colors.black54,
                  ),
                  prefixIconConstraints: const BoxConstraints(
                    minWidth: defaultButtonHeight,
                    minHeight: defaultButtonHeight,
                  ),
                  suffixIcon: _SearchClearButton(controller: widget.controller),
                  suffixIconConstraints: const BoxConstraints(
                    minWidth: defaultButtonHeight,
                    minHeight: defaultButtonHeight,
                  ),
                ),
              ),
            ),
          ),
          Container(height: 16, width: 1, color: Colors.black26),
          _SearchFiltersMenuButton(searchFilters: _searchFilters),
        ],
      ),
    );
  }
}

class _SearchClearButton extends StatelessWidget {
  const _SearchClearButton({required this.controller});

  final WidgetPreviewScaffoldController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ValueListenableBuilder<String>(
      valueListenable: controller.searchQueryListenable,
      builder: (context, query, _) {
        if (query.isEmpty) {
          return const SizedBox.shrink();
        }
        return IconButton(
          tooltip: 'Clear search',
          style: theme.iconButtonTheme.style,
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.clear, size: defaultIconSize),
          color: Colors.black,
          onPressed: () => controller.updateSearchQuery(''),
        );
      },
    );
  }
}

class _SearchFiltersMenuButton extends StatelessWidget {
  const _SearchFiltersMenuButton({required this.searchFilters});

  final List<_SearchFilterConfig> searchFilters;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge(
        searchFilters
            .map<Listenable>((filter) => filter.listenable())
            .toList(growable: false),
      ),
      builder: (context, _) {
        final allFiltersEnabled = searchFilters.every(
          (filter) => filter.listenable().value,
        );
        return PopupMenuButton<_PreviewSearchFilter>(
          tooltip: 'Search fields',
          style: theme.iconButtonTheme.style,
          iconColor: allFiltersEnabled ? Colors.black : Colors.blue,
          iconSize: defaultIconSize,
          icon: const Icon(Icons.filter_list),
          onSelected: (_PreviewSearchFilter selected) {
            final didToggle = searchFilters
                .firstWhere((filter) => filter.filter == selected)
                .onToggle();
            if (!didToggle) {
              _showNoRemainingSearchFilterSnackBar(context);
            }
          },
          itemBuilder: (context) {
            return searchFilters
                .map(
                  (filter) => CheckedPopupMenuItem<_PreviewSearchFilter>(
                    value: filter.filter,
                    checked: filter.listenable().value,
                    child: Text(filter.label),
                  ),
                )
                .toList(growable: false);
          },
        );
      },
    );
  }

  void _showNoRemainingSearchFilterSnackBar(BuildContext context) {
    final scaffoldMessenger = ScaffoldMessenger.of(context);
    scaffoldMessenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('At least one search field must remain enabled.'),
        ),
      );
  }
}

extension on Brightness {
  Brightness get invert => isLight ? Brightness.dark : Brightness.light;
  bool get isLight => this == Brightness.light;
}

/// A button that toggles the current theme brightness.
class BrightnessToggleButton extends StatelessWidget {
  const BrightnessToggleButton({super.key, required this.brightnessListenable});

  final ValueNotifier<Brightness> brightnessListenable;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Brightness>(
      valueListenable: brightnessListenable,
      builder: (context, brightness, _) {
        final brightness = brightnessListenable.value;
        return _ControlDecorator(
          child: IconButton(
            tooltip: 'Switch to ${brightness.isLight ? 'dark' : 'light'} mode',
            onPressed: _toggleBrightness,
            icon: Icon(brightness.isLight ? Icons.dark_mode : Icons.light_mode),
            color: Colors.black,
          ),
        );
      },
    );
  }

  void _toggleBrightness() {
    brightnessListenable.value = brightnessListenable.value.invert;
  }
}

/// An [OutlinedButton] that copies [textToCopy] to the clipboard and briefly
/// displays [copiedLabel] as confirmation.
class CopyFeedbackButton extends StatefulWidget {
  const CopyFeedbackButton({
    required this.copiedLabel,
    required this.icon,
    required this.label,
    required this.textToCopy,
    this.style,
    super.key,
  });

  /// Temporary label displayed after copying [textToCopy].
  final String copiedLabel;

  /// Leading icon displayed before [label].
  final IconData icon;

  /// Default button label shown before copying.
  final String label;

  /// Optional [ButtonStyle] override for the underlying [OutlinedButton].
  final ButtonStyle? style;

  /// Text written to the system clipboard on tap.
  final String textToCopy;

  @override
  State<CopyFeedbackButton> createState() => _CopyFeedbackButtonState();
}

class _CopyFeedbackButtonState extends State<CopyFeedbackButton> {
  static const _kIconSize = 14.0;
  static const _kIconSpacing = 6.0;
  static const _kResetDelay = Duration(seconds: 2);

  var _copied = false;
  Timer? _resetTimer;

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.textToCopy));
    if (!mounted) {
      return;
    }
    _resetTimer?.cancel();
    setState(() => _copied = true);
    _resetTimer = Timer(_kResetDelay, () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: _copy,
      style: widget.style,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(_copied ? Icons.check : widget.icon, size: _kIconSize),
          const SizedBox(width: _kIconSpacing),
          Flexible(
            child: Text(
              _copied ? widget.copiedLabel : widget.label,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// Starter `@Preview` snippet shown in empty-state views.
const kStarterPreviewSnippet = '''
@Preview(name: 'My Widget')
Widget myWidgetPreview() => const Text('Hello Preview');''';

/// Compact copyable starter `@Preview` card for empty-state views.
class StarterPreviewSnippetCard extends StatelessWidget {
  const StarterPreviewSnippetCard({super.key});

  static const _kBorderRadius = 8.0;
  static const _kButtonSpacing = 8.0;
  static const _kCardMarginTop = 12.0;
  static const _kCardPadding = 12.0;
  static const _kHeaderSpacing = 6.0;
  static const _kMaxWidth = 440.0;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _kMaxWidth),
      child: Container(
        margin: const EdgeInsets.only(top: _kCardMarginTop),
        padding: const EdgeInsets.all(_kCardPadding),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(_kBorderRadius),
          border: Border.all(color: theme.dividerColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              'Add a top-level public @Preview function:',
              style: theme.textTheme.labelMedium,
            ),
            const SizedBox(height: _kHeaderSpacing),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SelectableText(
                kStarterPreviewSnippet,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
            ),
            const SizedBox(height: _kButtonSpacing),
            const CopyFeedbackButton(
              key: Key('copy-starter-preview-snippet'),
              copiedLabel: 'Copied!',
              icon: Icons.copy,
              label: 'Copy @Preview Snippet',
              textToCopy: kStarterPreviewSnippet,
            ),
          ],
        ),
      ),
    );
  }
}
