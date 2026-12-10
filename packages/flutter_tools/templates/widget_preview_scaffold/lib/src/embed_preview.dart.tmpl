// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:widget_preview_scaffold/src/controls.dart';
import 'package:widget_preview_scaffold/src/embed_live_controls.dart';
import 'package:widget_preview_scaffold/src/theme/ide_theme.dart';
import 'package:widget_preview_scaffold/src/utils/url/url.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart';
import 'package:widget_preview_scaffold/src/widget_preview_rendering.dart';
import 'package:widget_preview_scaffold/src/widget_preview_scaffold_controller.dart';

const _kDarkPreviewSurfaceColor = Color(0xFF18181B);
const _kLightPreviewSurfaceColor = Color(0xFFFAFAFA);

Color _surfaceColorFor(Brightness brightness) => brightness == .dark
    ? _kDarkPreviewSurfaceColor
    : _kLightPreviewSurfaceColor;

/// Chromeless single-preview or all-previews gallery canvas for `#embed=1`
/// mode, or interactive `/live` viewer when [EmbedPreviewParams.showControls]
/// is set.
class EmbedPreviewScaffold extends StatefulWidget {
  const EmbedPreviewScaffold({
    required this.controller,
    required this.currentZoom,
    required this.onParamsChanged,
    required this.onZoomChanged,
    required this.params,
    this.ideTheme = const IdeTheme(),
    super.key,
  });

  /// Controller providing discovered previews and DTD services.
  final WidgetPreviewScaffoldController controller;

  /// Returns the current interactive canvas zoom multiplier.
  final ValueGetter<double> currentZoom;

  /// Host IDE theme settings used when no explicit brightness override is set.
  final IdeTheme ideTheme;

  /// Invoked when interactive embed controls update [params].
  final EmbedParamsChangedCallback onParamsChanged;

  /// Invoked when keyboard or trackpad zoom controls change zoom.
  final ValueChanged<double> onZoomChanged;

  /// Parsed embed URL fragment parameters governing rendered previews and UI.
  final EmbedPreviewParams params;

  @override
  State<EmbedPreviewScaffold> createState() => _EmbedPreviewScaffoldState();
}

class _EmbedPreviewScaffoldState extends State<EmbedPreviewScaffold> {
  static const _kCardContentPadding = 12.0;
  static const _kCardHeaderChevronSize = 18.0;
  static const _kCardHeaderHoverAlpha = 0.06;
  static const _kCardHeaderVerticalPadding = 8.0;
  static const _kCardSpacing = 12.0;
  static const _kDefaultWindowSize = Size(800.0, 600.0);
  static const _kGalleryPadding = 16.0;
  static const _kGroupHeaderSpacing = 8.0;
  static const _kGroupSpacing = 24.0;
  static const _kMaxStatusCardWidth = 480.0;
  static const _kMinSplitPaneExtent = 160.0;
  static const _kNoPreviewsMessage =
      'No widget previews were detected in this project.';
  static const _kNoPreviewsTitle = 'No widget previews detected';
  static const _kRootPageKey = ValueKey<String>('embed-preview-root');
  static const _kStatusCardPadding = 16.0;
  static const _kStatusSectionSpacing = 8.0;

  var _isSplitBrightness = false;
  var _isSyncing = false;
  var _showBounds = false;
  String? _syncErrorMessage;

  double get _zoom => widget.params.zoom ?? EmbedPreviewParams.kDefaultZoom;

  @override
  void didUpdateWidget(EmbedPreviewScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.params.isAllPreviews && _isSplitBrightness) {
      _isSplitBrightness = false;
    }
  }

  Future<void> _handleSyncPressed() async {
    setState(() {
      _isSyncing = true;
      _syncErrorMessage = null;
    });
    String? nextError;
    try {
      final (:bool compileSuccess, :String? errorMessage) =
          await triggerLiveSync();
      if (!mounted) {
        return;
      }
      if (compileSuccess) {
        await widget.controller.dtdServices.syncViewerReload();
      } else {
        nextError = errorMessage ?? 'Preview compilation failed.';
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSyncing = false;
          _syncErrorMessage = nextError;
        });
      }
    }
  }

  bool _isEditableTextFocused() {
    final BuildContext? focusContext =
        FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) {
      return false;
    }
    if (focusContext.widget case EditableText(readOnly: false)) {
      return true;
    }
    final EditableTextState? editableState = focusContext
        .findAncestorStateOfType<EditableTextState>();
    return editableState != null && !editableState.widget.readOnly;
  }

  void _emitZoom(double targetZoom) {
    final double clamped = EmbedPreviewParams.clampZoom(targetZoom);
    if ((clamped - widget.currentZoom()).abs() >
        EmbedPreviewParams.kZoomEpsilon) {
      widget.onZoomChanged(clamped);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final bool isAltPressed = HardwareKeyboard.instance.isAltPressed;
    final bool isCtrlOrMeta =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final LogicalKeyboardKey key = event.logicalKey;
    if (isAltPressed || _isEditableTextFocused()) {
      return KeyEventResult.ignored;
    }
    final FocusNode? primaryFocus = FocusManager.instance.primaryFocus;
    final bool isScopeIdle =
        primaryFocus == null || primaryFocus is FocusScopeNode;
    // When an interactive preview descendant holds primary focus, require
    // Ctrl/Cmd so unmodified keys are never stolen from focused controls.
    if (!isCtrlOrMeta && !isScopeIdle) {
      return KeyEventResult.ignored;
    }
    final bool isShiftPressed = HardwareKeyboard.instance.isShiftPressed;
    if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd) {
      _emitZoom(widget.currentZoom() + EmbedPreviewParams.kZoomStep);
      return KeyEventResult.handled;
    }
    if (!isShiftPressed &&
        (key == LogicalKeyboardKey.minus ||
            key == LogicalKeyboardKey.numpadSubtract)) {
      _emitZoom(widget.currentZoom() - EmbedPreviewParams.kZoomStep);
      return KeyEventResult.handled;
    }
    if (!isShiftPressed &&
        (key == LogicalKeyboardKey.digit0 ||
            key == LogicalKeyboardKey.numpad0)) {
      _emitZoom(EmbedPreviewParams.kDefaultZoom);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final EmbedPreviewScaffold(
      :WidgetPreviewScaffoldController controller,
      :IdeTheme ideTheme,
      :EmbedParamsChangedCallback onParamsChanged,
      :EmbedPreviewParams params,
    ) = widget;
    return Focus(
      canRequestFocus: false,
      onKeyEvent: _handleKeyEvent,
      child: ValueListenableBuilder<int>(
        valueListenable: controller.previewsRevisionListenable,
        builder: (BuildContext context, int _, Widget? _) {
          final PreviewLookupResult? lookup = params.isAllPreviews
              ? null
              : controller.resolvePreviewMatch(params.previewId);
          final Brightness? explicitBrightness = switch (lookup) {
            PreviewLookupMatch(:final WidgetPreview preview) =>
              params.brightness ?? preview.brightness,
            PreviewLookupMissing() ||
            PreviewLookupAmbiguous() ||
            null => params.brightness,
          };
          final ThemeMode themeMode = switch (explicitBrightness) {
            .light => .light,
            .dark => .dark,
            null =>
              ideTheme.ideSpecifiedTheme
                  ? (ideTheme.isDarkMode ? .dark : .light)
                  : .system,
          };
          // Use builder + Navigator instead of MaterialApp(home: ...) so
          // WidgetsApp._usesNavigator stays false (never enabling
          // SingleEntryBrowserHistory or Navigator.pushNamed on hash changes)
          // while keeping a Navigator/Overlay ancestor for previewed widgets.
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData.light(),
            darkTheme: ThemeData.dark(),
            themeMode: themeMode,
            title: null,
            builder: (BuildContext context, Widget? _) {
              final Widget previewStage = PreviewPointerScrollZoom(
                zoom: _zoom,
                onZoomChanged: _emitZoom,
                child: LayoutBuilder(
                  builder: (BuildContext context, BoxConstraints constraints) {
                    if (lookup == null) {
                      final List<WidgetPreviewGroup> groups =
                          controller.allPreviewGroups;
                      if (groups.isEmpty) {
                        return _buildStatusView(
                          context: context,
                          constraints: constraints,
                          message: _kNoPreviewsMessage,
                          showStarterSnippet: true,
                          title: _kNoPreviewsTitle,
                        );
                      }
                      return _buildAllPreviewsGallery(
                        context: context,
                        constraints: constraints,
                        groups: groups,
                      );
                    }
                    if (lookup case PreviewLookupMatch(
                      :final WidgetPreview preview,
                    ) when !preview.hasError) {
                      if (params.showControls && _isSplitBrightness) {
                        return _buildSplitBrightnessView(
                          context: context,
                          outerConstraints: constraints,
                          preview: preview,
                        );
                      }
                      final BoxConstraints stageConstraints =
                          params.showControls
                          ? EmbedLiveResizableFrame.deflateStageConstraints(
                              constraints,
                            )
                          : constraints;
                      return _buildPreviewSubtree(
                        context: context,
                        enableResize: params.showControls,
                        outerConstraints: stageConstraints,
                        preview: preview,
                        viewportConstraints: stageConstraints,
                      );
                    }
                    final (String title, String message) = _lookupStatusDetails(
                      lookup,
                    );
                    return _buildStatusView(
                      context: context,
                      constraints: constraints,
                      message: message,
                      title: title,
                    );
                  },
                ),
              );
              return Navigator(
                pages: <Page<void>>[
                  MaterialPage<void>(
                    key: _kRootPageKey,
                    child: Scaffold(
                      body: params.showControls
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                EmbedLiveTopBar(
                                  isSplitBrightness: _isSplitBrightness,
                                  isSyncing: _isSyncing,
                                  onBoundsToggled: () => setState(
                                    () => _showBounds = !_showBounds,
                                  ),
                                  onDismissSyncError: () =>
                                      setState(() => _syncErrorMessage = null),
                                  onParamsChanged: onParamsChanged,
                                  onSplitBrightnessChanged: (bool enabled) =>
                                      setState(
                                        () => _isSplitBrightness = enabled,
                                      ),
                                  onSyncPressed: _handleSyncPressed,
                                  onZoomChanged: _emitZoom,
                                  params: params,
                                  previews: controller.previews.toList(
                                    growable: false,
                                  ),
                                  resolvedPreviewId:
                                      lookup is PreviewLookupMatch
                                      ? lookup.preview.id
                                      : null,
                                  showBounds: _showBounds,
                                  syncErrorMessage: _syncErrorMessage,
                                ),
                                Expanded(child: previewStage),
                              ],
                            )
                          : previewStage,
                    ),
                  ),
                ],
                onDidRemovePage: (Page<Object?> _) {},
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildSplitBrightnessView({
    required BuildContext context,
    required BoxConstraints outerConstraints,
    required WidgetPreview preview,
  }) {
    final ThemeData theme = Theme.of(context);
    final String badgeLabel = preview.name ?? preview.functionName;
    Widget buildPane(Brightness brightness, String label, Key key) {
      return Card.outlined(
        key: key,
        clipBehavior: Clip.antiAlias,
        margin: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: _kCardContentPadding,
                vertical: _kCardHeaderVerticalPadding,
              ),
              child: Row(
                children: <Widget>[
                  Text(label, style: theme.textTheme.titleSmall),
                  const Spacer(),
                  _PreviewInfoBadge(label: badgeLabel),
                ],
              ),
            ),
            const Divider(height: 1.0),
            Expanded(
              child: ColoredBox(
                color: _surfaceColorFor(brightness),
                child: LayoutBuilder(
                  builder:
                      (BuildContext context, BoxConstraints paneConstraints) =>
                          _buildPreviewSubtree(
                            brightnessOverride: brightness,
                            context: context,
                            outerConstraints: paneConstraints,
                            preview: preview,
                            viewportConstraints: paneConstraints,
                          ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final double availableWidth =
        outerConstraints.maxWidth - _kGalleryPadding * 2;
    final bool sideBySide =
        availableWidth >= _kMinSplitPaneExtent * 2 + _kCardSpacing;
    final Widget lightPane = buildPane(
      .light,
      'Light',
      const Key('embed-split-light'),
    );
    final Widget darkPane = buildPane(
      .dark,
      'Dark',
      const Key('embed-split-dark'),
    );
    if (sideBySide) {
      return Padding(
        padding: const EdgeInsets.all(_kGalleryPadding),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: lightPane),
            const SizedBox(width: _kCardSpacing),
            Expanded(child: darkPane),
          ],
        ),
      );
    }
    final double paneHeight = math.max(
      _kMinSplitPaneExtent,
      outerConstraints.maxHeight - _kGalleryPadding * 2,
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.all(_kGalleryPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(height: paneHeight, child: lightPane),
          const SizedBox(height: _kCardSpacing),
          SizedBox(height: paneHeight, child: darkPane),
        ],
      ),
    );
  }

  Widget _buildPreviewSubtree({
    required BuildContext context,
    required BoxConstraints outerConstraints,
    required WidgetPreview preview,
    required BoxConstraints viewportConstraints,
    Brightness? brightnessOverride,
    bool enableResize = false,
    double? fallbackWindowHeight,
  }) {
    final EmbedPreviewParams params = widget.params;
    final Brightness resolvedBrightness =
        brightnessOverride ??
        params.brightness ??
        preview.brightness ??
        Theme.of(context).brightness;
    final double? resolvedHeight = params.height ?? preview.finiteHeight;
    final double? resolvedWidth = params.width ?? preview.finiteWidth;
    final double? candidateScale =
        params.textScale ?? preview.finiteTextScaleFactor;
    final double? resolvedTextScale =
        candidateScale != null && candidateScale > 0 ? candidateScale : null;
    final windowConstraints = BoxConstraints.loose(
      Size(
        resolvedWidth ??
            (outerConstraints.hasBoundedWidth
                ? outerConstraints.maxWidth
                : _kDefaultWindowSize.width),
        resolvedHeight ??
            fallbackWindowHeight ??
            (outerConstraints.hasBoundedHeight
                ? outerConstraints.maxHeight
                : _kDefaultWindowSize.height),
      ),
    );
    final MediaQueryData mediaQueryData = applyPreviewMediaQueryOverrides(
      base: MediaQuery.of(context),
      brightness: resolvedBrightness,
      height: resolvedHeight,
      textScaleFactor: resolvedTextScale,
      width: resolvedWidth,
    );
    final ThemeData baseTheme = resolvedBrightness == Brightness.dark
        ? ThemeData.dark()
        : ThemeData.light();

    return WidgetPreviewerWindowConstraints(
      constraints: windowConstraints,
      child: DefaultAssetBundle(
        bundle: PreviewAssetBundle(packageName: preview.packageName),
        child: MediaQuery(
          data: mediaQueryData,
          child: Theme(
            data: baseTheme,
            child: _EmbedPreviewContent(
              key: ValueKey<String>(preview.id),
              brightness: resolvedBrightness,
              controller: widget.controller,
              onParamsChanged: enableResize ? widget.onParamsChanged : null,
              params: params,
              preview: preview,
              previewerConstraints: windowConstraints,
              resolvedHeight: resolvedHeight,
              resolvedWidth: resolvedWidth,
              showBounds: params.showControls && _showBounds,
              textScale:
                  resolvedTextScale ??
                  MediaQuery.textScalerOf(context).scale(1.0),
              viewportConstraints: viewportConstraints,
              zoom: _zoom,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAllPreviewsGallery({
    required BuildContext context,
    required BoxConstraints constraints,
    required List<WidgetPreviewGroup> groups,
  }) {
    final ThemeData theme = Theme.of(context);
    final double fallbackWindowHeight =
        (constraints.hasBoundedHeight
            ? constraints.maxHeight
            : _kDefaultWindowSize.height) /
        2;
    final items = <_GalleryItem>[
      for (final (int groupIndex, WidgetPreviewGroup group)
          in groups.indexed) ...<_GalleryItem>[
        _GalleryGroupHeader(
          group: group,
          topSpacing: groupIndex > 0 ? _kGroupSpacing : 0.0,
        ),
        for (final WidgetPreview preview in group.previews)
          _GalleryPreviewItem(preview: preview),
      ],
    ];
    return ListView.builder(
      padding: const EdgeInsets.all(_kGalleryPadding),
      itemCount: items.length,
      itemBuilder: (BuildContext context, int index) {
        return switch (items[index]) {
          _GalleryGroupHeader(
            :final WidgetPreviewGroup group,
            :final double topSpacing,
          ) =>
            Padding(
              padding: EdgeInsets.only(top: topSpacing, bottom: _kCardSpacing),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      group.name,
                      style: theme.textTheme.titleMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: _kGroupHeaderSpacing),
                  _PreviewInfoBadge(label: '${group.previews.length}'),
                ],
              ),
            ),
          _GalleryPreviewItem(:final WidgetPreview preview) => Padding(
            padding: const EdgeInsets.only(bottom: _kCardSpacing),
            child: _buildGalleryPreviewCard(
              context: context,
              fallbackWindowHeight: fallbackWindowHeight,
              outerConstraints: constraints,
              preview: preview,
            ),
          ),
        };
      },
    );
  }

  Widget _buildGalleryPreviewCard({
    required BuildContext context,
    required double fallbackWindowHeight,
    required BoxConstraints outerConstraints,
    required WidgetPreview preview,
  }) {
    final EmbedPreviewParams params = widget.params;
    final ThemeData theme = Theme.of(context);
    final double? resolvedWidth = params.width ?? preview.finiteWidth;
    final double? resolvedHeight = params.height ?? preview.finiteHeight;
    final String? sizeLabel = switch ((resolvedWidth, resolvedHeight)) {
      (final double w, final double h) => '${w.toInt()}\u00D7${h.toInt()}',
      (final double w, null) => '${w.toInt()}\u00D7auto',
      (null, final double h) => 'auto\u00D7${h.toInt()}',
      (null, null) => null,
    };

    return Card.outlined(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          InkWell(
            key: Key('embed-gallery-header-${preview.id}'),
            mouseCursor: SystemMouseCursors.click,
            hoverColor: theme.colorScheme.onSurface.withValues(
              alpha: _kCardHeaderHoverAlpha,
            ),
            onTap: () =>
                widget.onParamsChanged(params.copyWith(previewId: preview.id)),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: _kCardContentPadding,
                vertical: _kCardHeaderVerticalPadding,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      preview.name ?? preview.functionName,
                      style: theme.textTheme.titleSmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (sizeLabel != null) ...<Widget>[
                    const SizedBox(width: _kGroupHeaderSpacing),
                    _PreviewInfoBadge(label: sizeLabel),
                  ],
                  const SizedBox(width: _kGroupHeaderSpacing),
                  Icon(
                    Icons.chevron_right,
                    size: _kCardHeaderChevronSize,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1.0),
          Padding(
            padding: const EdgeInsets.all(_kCardContentPadding),
            child: preview.hasError
                ? SelectableText(
                    preview.errorMessage ?? '${preview.libraryUri} has errors!',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  )
                : LayoutBuilder(
                    builder:
                        (BuildContext context, BoxConstraints cardConstraints) {
                          return _buildPreviewSubtree(
                            context: context,
                            fallbackWindowHeight: fallbackWindowHeight,
                            outerConstraints: outerConstraints,
                            preview: preview,
                            viewportConstraints: cardConstraints,
                          );
                        },
                  ),
          ),
        ],
      ),
    );
  }

  (String title, String message) _lookupStatusDetails(
    PreviewLookupResult lookup,
  ) => switch (lookup) {
    PreviewLookupMatch(:final WidgetPreview preview) => (
      'Preview has errors',
      preview.errorMessage ?? '${preview.libraryUri} has errors!',
    ),
    PreviewLookupAmbiguous(
      :final List<String> candidateIds,
      :final String previewId,
    ) =>
      (
        'Ambiguous preview name',
        'Preview name "$previewId" is ambiguous; specify one of:\n'
            '${candidateIds.join('\n')}',
      ),
    PreviewLookupMissing(
      :final List<String> availableIds,
      :final String? previewId,
    ) =>
      (
        'Preview not found',
        availableIds.isEmpty
            ? 'Preview "${previewId ?? ''}" was not found.'
            : 'Preview "${previewId ?? ''}" was not found. Available previews:\n'
                  '${availableIds.join('\n')}',
      ),
  };

  Widget _buildStatusView({
    required BuildContext context,
    required BoxConstraints constraints,
    required String message,
    required String title,
    bool showStarterSnippet = false,
  }) {
    final ThemeData theme = Theme.of(context);
    return WidgetPreviewerWindowConstraints(
      constraints: constraints,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(_kStatusCardPadding),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _kMaxStatusCardWidth),
            child: Card.outlined(
              child: Padding(
                padding: const EdgeInsets.all(_kStatusCardPadding),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(title, style: theme.textTheme.titleMedium),
                    const SizedBox(height: _kStatusSectionSpacing),
                    SelectableText(message, style: theme.textTheme.bodyMedium),
                    if (showStarterSnippet) const StarterPreviewSnippetCard(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmbedPreviewContent extends StatefulWidget {
  const _EmbedPreviewContent({
    required this.brightness,
    required this.controller,
    required this.params,
    required this.preview,
    required this.previewerConstraints,
    required this.textScale,
    required this.viewportConstraints,
    required this.zoom,
    this.onParamsChanged,
    this.resolvedHeight,
    this.resolvedWidth,
    this.showBounds = false,
    super.key,
  });

  final Brightness brightness;
  final WidgetPreviewScaffoldController controller;
  final EmbedParamsChangedCallback? onParamsChanged;
  final EmbedPreviewParams params;
  final WidgetPreview preview;
  final BoxConstraints previewerConstraints;
  final double? resolvedHeight;
  final double? resolvedWidth;
  final bool showBounds;
  final double textScale;
  final BoxConstraints viewportConstraints;
  final double zoom;

  @override
  State<_EmbedPreviewContent> createState() => _EmbedPreviewContentState();
}

class _EmbedPreviewContentState extends State<_EmbedPreviewContent> {
  final _frameBoxKey = GlobalKey();
  ({Object error, StackTrace stackTrace})? _layoutError;

  @override
  void didUpdateWidget(_EmbedPreviewContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.preview != widget.preview ||
        oldWidget.brightness != widget.brightness ||
        oldWidget.textScale != widget.textScale ||
        oldWidget.resolvedWidth != widget.resolvedWidth ||
        oldWidget.resolvedHeight != widget.resolvedHeight ||
        oldWidget.previewerConstraints != widget.previewerConstraints) {
      _layoutError = null;
    }
  }

  @override
  void reassemble() {
    super.reassemble();
    _layoutError = null;
  }

  void _handleLayoutError(Object error, StackTrace stackTrace) {
    if (_layoutError != null) {
      return;
    }
    _layoutError = (error: error, stackTrace: stackTrace);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  Widget _buildSizedPreviewFrame(Widget child) {
    final _EmbedPreviewContent(
      :EmbedParamsChangedCallback? onParamsChanged,
      :EmbedPreviewParams params,
      :BoxConstraints previewerConstraints,
      :double? resolvedHeight,
      :double? resolvedWidth,
      :BoxConstraints viewportConstraints,
      :double zoom,
    ) = widget;
    final constrained = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth:
            resolvedWidth ??
            (viewportConstraints.hasBoundedWidth
                ? viewportConstraints.maxWidth
                : double.infinity),
        maxHeight:
            resolvedHeight ??
            (viewportConstraints.hasBoundedHeight
                ? viewportConstraints.maxHeight
                : double.infinity),
      ),
      child: SizedBox(
        width: resolvedWidth,
        height: resolvedHeight,
        child: WidgetPreviewWrapper(
          previewerConstraints: previewerConstraints,
          onLayoutError: _handleLayoutError,
          child: child,
        ),
      ),
    );
    final Widget framed = KeyedSubtree(
      key: _frameBoxKey,
      child: _PreviewBoundsOverlay(
        key: const Key('embed-bounds-overlay'),
        enabled: widget.showBounds,
        child: constrained,
      ),
    );
    final double minWidth = viewportConstraints.hasBoundedWidth
        ? viewportConstraints.maxWidth
        : 0.0;
    final double minHeight = viewportConstraints.hasBoundedHeight
        ? viewportConstraints.maxHeight
        : 0.0;
    if (onParamsChanged == null) {
      return ScaledScrollablePreview(
        scale: zoom,
        includeVerticalScroll: viewportConstraints.hasBoundedHeight,
        minWidth: minWidth,
        minHeight: minHeight,
        child: framed,
      );
    }
    return EmbedLiveResizableFrame(
      logicalFrameKey: _frameBoxKey,
      minHeight: minHeight,
      minWidth: minWidth,
      onParamsChanged: onParamsChanged,
      params: params,
      resolvedHeight: resolvedHeight,
      resolvedWidth: resolvedWidth,
      zoom: zoom,
      child: ScaledPreviewLayout(scale: zoom, child: framed),
    );
  }

  @override
  Widget build(BuildContext context) {
    final _EmbedPreviewContent(
      :WidgetPreviewScaffoldController controller,
      :WidgetPreview preview,
      :BoxConstraints previewerConstraints,
    ) = widget;
    if (_layoutError case (:final Object error, :final StackTrace stackTrace)) {
      return Center(
        child: WidgetPreviewErrorWidget(
          controller: controller,
          error: error,
          size: errorPreviewSizeFor(previewerConstraints),
          stackTrace: stackTrace,
          title: 'Failed to layout widget preview: ',
        ),
      );
    }
    try {
      final previewWidget = EnableWidgetInspectorScope(
        child: PreviewWidget(preview: preview, child: preview.previewBuilder()),
      );
      return WidgetPreviewTheming(
        theme: preview.theme,
        child: ScrollNotificationObserver(
          child: WidgetPreviewLocalizations(
            localizationsData: preview.localizations,
            child: _buildSizedPreviewFrame(previewWidget),
          ),
        ),
      );
    } on Object catch (error, stackTrace) {
      return Center(
        child: WidgetPreviewErrorWidget(
          controller: controller,
          error: error,
          size: errorPreviewSizeFor(previewerConstraints),
          stackTrace: stackTrace,
        ),
      );
    }
  }
}

sealed class _GalleryItem {
  const _GalleryItem();
}

final class _GalleryGroupHeader extends _GalleryItem {
  const _GalleryGroupHeader({required this.group, required this.topSpacing});

  final WidgetPreviewGroup group;
  final double topSpacing;
}

final class _GalleryPreviewItem extends _GalleryItem {
  const _GalleryPreviewItem({required this.preview});

  final WidgetPreview preview;
}

class _PreviewInfoBadge extends StatelessWidget {
  const _PreviewInfoBadge({required this.label});

  static const _kBorderRadius = 4.0;
  static const _kHorizontalPadding = 6.0;
  static const _kVerticalPadding = 2.0;

  final String label;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(_kBorderRadius),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: _kHorizontalPadding,
          vertical: _kVerticalPadding,
        ),
        child: Text(label, style: theme.textTheme.labelSmall),
      ),
    );
  }
}

class _PreviewBoundsOverlay extends SingleChildRenderObjectWidget {
  const _PreviewBoundsOverlay({
    required this.enabled,
    required super.child,
    super.key,
  });

  final bool enabled;

  @override
  _RenderPreviewBoundsOverlay createRenderObject(BuildContext context) =>
      _RenderPreviewBoundsOverlay(enabled: enabled);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPreviewBoundsOverlay renderObject,
  ) {
    renderObject.enabled = enabled;
  }
}

class _RenderPreviewBoundsOverlay extends RenderProxyBox {
  _RenderPreviewBoundsOverlay({required this._enabled});

  static const _boundsStrokeColor = Color(0x993B82F6);
  static const _overflowStrokeColor = Color(0xFFEF4444);

  bool _enabled;

  bool get enabled => _enabled;

  set enabled(bool value) {
    if (_enabled != value) {
      _enabled = value;
      markNeedsPaint();
    }
  }

  // Draws render-box bounds during this box's paint pass; subtrees isolated by
  // a descendant RepaintBoundary update their outlines on the next overlay
  // repaint.
  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (!_enabled) {
      return;
    }
    final Canvas canvas = context.canvas;
    final boundsPaint = Paint()
      ..color = _boundsStrokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    final overflowPaint = Paint()
      ..color = _overflowStrokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;

    void visit(RenderObject node) {
      if (node is RenderBox && node.hasSize && !node.size.isEmpty) {
        final Rect rect = MatrixUtils.transformRect(
          node.getTransformTo(this),
          Offset.zero & node.size,
        ).shift(offset);
        final bool isOverflowing =
            node is DebugOverflowIndicatorMixin &&
            node.toStringShort().endsWith(kOverflowingRenderFlexSuffix);
        canvas.drawRect(rect, isOverflowing ? overflowPaint : boundsPaint);
      }
      node.visitChildren(visit);
    }

    visitChildren(visit);
  }
}
