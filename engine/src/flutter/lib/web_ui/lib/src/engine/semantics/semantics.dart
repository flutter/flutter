// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ui/ui.dart' as ui;
import 'package:ui/ui_web/src/ui_web.dart' as ui_web;

import '../../engine.dart' show registerHotRestartListener;
import '../alarm_clock.dart';
import '../browser_detection.dart';
import '../configuration.dart';
import '../dom.dart';
import '../platform_dispatcher.dart';
import '../util.dart';
import '../vector_math.dart';
import '../window.dart';
import 'accessibility.dart';
import 'alert.dart';
import 'checkable.dart';
import 'disable.dart';
import 'expandable.dart';
import 'focusable.dart';
import 'form.dart';
import 'header.dart';
import 'heading.dart';
import 'image.dart';
import 'incrementable.dart';
import 'label_and_value.dart';
import 'landmarks.dart';
import 'link.dart';
import 'list.dart';
import 'live_region.dart';
import 'menus.dart';
import 'platform_view.dart';
import 'progress_bar.dart';
import 'requirable.dart';
import 'route.dart';
import 'scrollable.dart';
import 'semantics_helper.dart';
import 'table.dart';
import 'tabs.dart';
import 'tappable.dart';
import 'text_field.dart';

const String kFlutterSemanticNodePrefix = 'flt-semantic-node-';

class EngineAccessibilityFeatures implements ui.AccessibilityFeatures {
  const EngineAccessibilityFeatures._(this._index);

  static const EngineAccessibilityFeatures defaultFeatures = EngineAccessibilityFeatures._(
    _kDefaultIndex,
  );

  static const int _kAccessibleNavigation = 1 << 0;
  static const int _kInvertColorsIndex = 1 << 1;
  static const int _kDisableAnimationsIndex = 1 << 2;
  static const int _kBoldTextIndex = 1 << 3;
  static const int _kReduceMotionIndex = 1 << 4;
  static const int _kHighContrastIndex = 1 << 5;
  static const int _kOnOffSwitchLabelsIndex = 1 << 6;
  static const int _kSupportsAnnounceIndex = 1 << 7;
  static const int _kAutoPlayAnimatedImagesIndex = 1 << 8;
  static const int _kAutoPlayVideosIndex = 1 << 9;
  static const int _kDeterministicCursorIndex = 1 << 10;

  static const int _kDefaultIndex =
      _kSupportsAnnounceIndex | _kAutoPlayAnimatedImagesIndex | _kAutoPlayVideosIndex;

  // A bitfield which represents each enabled feature.
  final int _index;

  @override
  bool get accessibleNavigation => _kAccessibleNavigation & _index != 0;
  @override
  bool get invertColors => _kInvertColorsIndex & _index != 0;
  @override
  bool get disableAnimations => _kDisableAnimationsIndex & _index != 0;
  @override
  bool get boldText => _kBoldTextIndex & _index != 0;
  @override
  bool get reduceMotion => _kReduceMotionIndex & _index != 0;
  @override
  bool get highContrast => _kHighContrastIndex & _index != 0;
  @override
  bool get onOffSwitchLabels => _kOnOffSwitchLabelsIndex & _index != 0;
  @override
  bool get supportsAnnounce => _kSupportsAnnounceIndex & _index != 0;
  @override
  bool get autoPlayAnimatedImages => _kAutoPlayAnimatedImagesIndex & _index != 0;
  @override
  bool get autoPlayVideos => _kAutoPlayVideosIndex & _index != 0;
  @override
  bool get deterministicCursor => _kDeterministicCursorIndex & _index != 0;

  @override
  String toString() {
    final features = <String>[];
    if (accessibleNavigation) {
      features.add('accessibleNavigation');
    }
    if (invertColors) {
      features.add('invertColors');
    }
    if (disableAnimations) {
      features.add('disableAnimations');
    }
    if (boldText) {
      features.add('boldText');
    }
    if (reduceMotion) {
      features.add('reduceMotion');
    }
    if (highContrast) {
      features.add('highContrast');
    }
    if (onOffSwitchLabels) {
      features.add('onOffSwitchLabels');
    }
    if (supportsAnnounce) {
      features.add('supportsAnnounce');
    }
    if (autoPlayAnimatedImages) {
      features.add('autoPlayAnimatedImages');
    }
    if (autoPlayVideos) {
      features.add('autoPlayVideos');
    }
    if (deterministicCursor) {
      features.add('deterministicCursor');
    }
    return 'AccessibilityFeatures$features';
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is EngineAccessibilityFeatures && other._index == _index;
  }

  @override
  int get hashCode => _index.hashCode;

  EngineAccessibilityFeatures copyWith({
    bool? accessibleNavigation,
    bool? invertColors,
    bool? disableAnimations,
    bool? boldText,
    bool? reduceMotion,
    bool? highContrast,
    bool? onOffSwitchLabels,
    bool? supportsAnnounce,
    bool? autoPlayAnimatedImages,
    bool? autoPlayVideos,
    bool? deterministicCursor,
  }) {
    final builder = EngineAccessibilityFeaturesBuilder(_index);

    if (accessibleNavigation != null) {
      builder.accessibleNavigation = accessibleNavigation;
    }
    if (invertColors != null) {
      builder.invertColors = invertColors;
    }
    if (disableAnimations != null) {
      builder.disableAnimations = disableAnimations;
    }
    if (boldText != null) {
      builder.boldText = boldText;
    }
    if (reduceMotion != null) {
      builder.reduceMotion = reduceMotion;
    }
    if (highContrast != null) {
      builder.highContrast = highContrast;
    }
    if (onOffSwitchLabels != null) {
      builder.onOffSwitchLabels = onOffSwitchLabels;
    }
    if (supportsAnnounce != null) {
      builder.supportsAnnounce = supportsAnnounce;
    }
    if (autoPlayAnimatedImages != null) {
      builder.autoPlayAnimatedImages = autoPlayAnimatedImages;
    }
    if (autoPlayVideos != null) {
      builder.autoPlayVideos = autoPlayVideos;
    }
    if (deterministicCursor != null) {
      builder.deterministicCursor = deterministicCursor;
    }

    return builder.build();
  }
}

class EngineAccessibilityFeaturesBuilder {
  EngineAccessibilityFeaturesBuilder([this._index = EngineAccessibilityFeatures._kDefaultIndex]);

  int _index;

  bool get accessibleNavigation => EngineAccessibilityFeatures._kAccessibleNavigation & _index != 0;
  bool get invertColors => EngineAccessibilityFeatures._kInvertColorsIndex & _index != 0;
  bool get disableAnimations => EngineAccessibilityFeatures._kDisableAnimationsIndex & _index != 0;
  bool get boldText => EngineAccessibilityFeatures._kBoldTextIndex & _index != 0;
  bool get reduceMotion => EngineAccessibilityFeatures._kReduceMotionIndex & _index != 0;
  bool get highContrast => EngineAccessibilityFeatures._kHighContrastIndex & _index != 0;
  bool get onOffSwitchLabels => EngineAccessibilityFeatures._kOnOffSwitchLabelsIndex & _index != 0;
  bool get supportsAnnounce => EngineAccessibilityFeatures._kSupportsAnnounceIndex & _index != 0;
  bool get autoPlayAnimatedImages =>
      EngineAccessibilityFeatures._kAutoPlayAnimatedImagesIndex & _index != 0;
  bool get autoPlayVideos => EngineAccessibilityFeatures._kAutoPlayVideosIndex & _index != 0;
  bool get deterministicCursor =>
      EngineAccessibilityFeatures._kDeterministicCursorIndex & _index != 0;

  set accessibleNavigation(bool value) {
    const int accessibleNavigation = EngineAccessibilityFeatures._kAccessibleNavigation;
    _index = value ? _index | accessibleNavigation : _index & ~accessibleNavigation;
  }

  set invertColors(bool value) {
    const int invertColors = EngineAccessibilityFeatures._kInvertColorsIndex;
    _index = value ? _index | invertColors : _index & ~invertColors;
  }

  set disableAnimations(bool value) {
    const int disableAnimations = EngineAccessibilityFeatures._kDisableAnimationsIndex;
    _index = value ? _index | disableAnimations : _index & ~disableAnimations;
  }

  set boldText(bool value) {
    const int boldText = EngineAccessibilityFeatures._kBoldTextIndex;
    _index = value ? _index | boldText : _index & ~boldText;
  }

  set reduceMotion(bool value) {
    const int reduceMotion = EngineAccessibilityFeatures._kReduceMotionIndex;
    _index = value ? _index | reduceMotion : _index & ~reduceMotion;
  }

  set highContrast(bool value) {
    const int highContrast = EngineAccessibilityFeatures._kHighContrastIndex;
    _index = value ? _index | highContrast : _index & ~highContrast;
  }

  set onOffSwitchLabels(bool value) {
    const int onOffSwitchLabels = EngineAccessibilityFeatures._kOnOffSwitchLabelsIndex;
    _index = value ? _index | onOffSwitchLabels : _index & ~onOffSwitchLabels;
  }

  set supportsAnnounce(bool value) {
    const int supportsAnnounce = EngineAccessibilityFeatures._kSupportsAnnounceIndex;
    _index = value ? _index | supportsAnnounce : _index & ~supportsAnnounce;
  }

  set autoPlayAnimatedImages(bool value) {
    const int autoPlayAnimatedImages = EngineAccessibilityFeatures._kAutoPlayAnimatedImagesIndex;
    _index = value ? _index | autoPlayAnimatedImages : _index & ~autoPlayAnimatedImages;
  }

  set autoPlayVideos(bool value) {
    const int autoPlayVideos = EngineAccessibilityFeatures._kAutoPlayVideosIndex;
    _index = value ? _index | autoPlayVideos : _index & ~autoPlayVideos;
  }

  set deterministicCursor(bool value) {
    const int deterministicCursor = EngineAccessibilityFeatures._kDeterministicCursorIndex;
    _index = value ? _index | deterministicCursor : _index & ~deterministicCursor;
  }

  /// Creates and returns an instance of EngineAccessibilityFeatures based on the value of _index
  EngineAccessibilityFeatures build() {
    return EngineAccessibilityFeatures._(_index);
  }
}

/// Contains updates for the semantics tree.
///
/// This class provides private engine-side API that's not available in the
/// `dart:ui` [ui.SemanticsUpdate].
class SemanticsUpdate implements ui.SemanticsUpdate {
  SemanticsUpdate({List<SemanticsNodeUpdate>? nodeUpdates}) : _nodeUpdates = nodeUpdates;

  /// Updates for individual nodes.
  final List<SemanticsNodeUpdate>? _nodeUpdates;

  @override
  void dispose() {
    // Intentionally left blank. This method exists for API compatibility with
    // Flutter, but it is not required as memory resource management is handled
    // by JavaScript's garbage collector.
  }
}

/// Updates the properties of a particular semantics node.
class SemanticsNodeUpdate {
  SemanticsNodeUpdate({
    required this.id,
    required this.flags,
    required this.actions,
    required this.maxValueLength,
    required this.currentValueLength,
    required this.textSelectionBase,
    required this.textSelectionExtent,
    required this.platformViewId,
    required this.scrollChildren,
    required this.scrollIndex,
    required this.traversalParent,
    required this.scrollPosition,
    required this.scrollExtentMax,
    required this.scrollExtentMin,
    required this.rect,
    required this.identifier,
    required this.label,
    required this.labelAttributes,
    required this.hint,
    required this.hintAttributes,
    required this.value,
    required this.valueAttributes,
    required this.increasedValue,
    required this.increasedValueAttributes,
    required this.decreasedValue,
    required this.decreasedValueAttributes,
    required this.tooltip,
    this.textDirection,
    required this.transform,
    required this.hitTestTransform,
    required this.childrenInTraversalOrder,
    required this.childrenInHitTestOrder,
    required this.additionalActions,
    required this.headingLevel,
    this.linkUrl,
    required this.role,
    required this.controlsNodes,
    required this.validationResult,
    this.hitTestBehavior = ui.SemanticsHitTestBehavior.defer,
    required this.inputType,
    required this.locale,
    required this.minValue,
    required this.maxValue,
  });

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int id;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final ui.SemanticsFlags flags;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int actions;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int maxValueLength;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int currentValueLength;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int textSelectionBase;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int textSelectionExtent;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int platformViewId;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int scrollChildren;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int scrollIndex;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int traversalParent;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final double scrollPosition;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final double scrollExtentMax;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final double scrollExtentMin;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final ui.Rect rect;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String identifier;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String label;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final List<ui.StringAttribute> labelAttributes;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String hint;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final List<ui.StringAttribute> hintAttributes;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String value;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final List<ui.StringAttribute> valueAttributes;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String increasedValue;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final List<ui.StringAttribute> increasedValueAttributes;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String decreasedValue;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final List<ui.StringAttribute> decreasedValueAttributes;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String tooltip;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final ui.TextDirection? textDirection;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final Float32List transform;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final Float32List hitTestTransform;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final Int32List childrenInTraversalOrder;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final Int32List childrenInHitTestOrder;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final Int32List additionalActions;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final int headingLevel;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String? linkUrl;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final ui.SemanticsRole role;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final List<String>? controlsNodes;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final ui.SemanticsValidationResult validationResult;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final ui.SemanticsHitTestBehavior hitTestBehavior;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final ui.SemanticsInputType inputType;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final ui.Locale? locale;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String minValue;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  final String maxValue;
}

/// Identifies [SemanticRole] implementations.
///
/// Each value corresponds to the most specific role a semantics node plays in
/// the semantics tree.
enum EngineSemanticsRole {
  /// Supports incrementing and/or decrementing its value.
  incrementable,

  /// Able to scroll its contents vertically or horizontally.
  scrollable,

  /// Accepts tap or click gestures.
  button,

  /// Contains editable text.
  textField,

  /// A group of radio buttons.
  radioGroup,

  /// A control that has a checked state, such as a check box or a radio button.
  checkable,

  /// Adds the "heading" ARIA role to the node. The attribute "aria-level" is
  /// also assigned.
  heading,

  /// Visual only element.
  image,

  /// Adds the "dialog" ARIA role to the node.
  ///
  /// This corresponds to a semantics node that has `scopesRoute` bit set. While
  /// in Flutter a named route is not necessarily a dialog, this is the closest
  /// analog on the web.
  ///
  /// There are 3 possible situations:
  ///
  /// * The node also has the `namesRoute` bit set. This means that the node's
  ///   `label` describes the route, which can be expressed by adding the
  ///   `aria-label` attribute.
  /// * A descendant node has the `namesRoute` bit set. This means that the
  ///   child's content describes the route. The child may simply be labelled,
  ///   or it may be a subtree of nodes that describe the route together. The
  ///   nearest HTML equivalent is `aria-describedby`. The child acquires the
  ///   [routeName] role, which manages the relevant ARIA attributes.
  /// * There is no `namesRoute` bit anywhere in the sub-tree rooted at the
  ///   current node. In this case it's likely not a route at all, and the node
  ///   should not get a label or the "dialog" role. It's just a group of
  ///   children. For example, a modal barrier has `scopesRoute` set but marking
  ///   it as a route would be wrong.
  route,

  /// The node's role is to host a platform view.
  platformView,

  /// Contains a link.
  link,

  /// Denotes a header.
  header,

  /// An individual tab button.
  tab,

  /// Contains tab buttons.
  tabList,

  /// A main content for a tab.
  tabPanel,

  /// A popup dialog.
  dialog,

  /// An alert dialog.
  alertDialog,

  /// A table structure containing data arranged in rows and columns.
  table,

  /// A cell in a [table] that does not contain column or row header information.
  cell,

  /// A row of [cell]s or or [columnHeader]s in a [table].
  row,

  /// A cell in a [table] contains header information for a column.
  columnHeader,

  /// A component provide advisory information that is not import to justify
  /// an [alert].
  status,

  /// A component provide important and usually time-sensitive information.
  alert,

  /// A container whose children are logically a list of items.
  list,

  /// An item in a [list].
  listItem,

  /// A graphic object that shows progress with a numeric number.
  progressBar,

  /// A graphic object that spins to indicate the application is busy.
  loadingSpinner,

  /// A role used when a more specific role cannot be assigned to
  /// a [SemanticsObject].
  ///
  /// Provides a label or a value.
  generic,

  /// A visible list of items or a widget that can be made to open and close.
  menu,

  /// A horizontally displayed [menu] that remains visible.
  menuBar,

  /// An option in a set of choices contained by a [menu] or [menuBar].
  menuItem,

  /// An option with a checkbox in a set of choices contained by a [menu] or [menuBar].
  menuItemCheckbox,

  /// An option with a radio button in a set of choices contained by a [menu] or [menuBar].
  menuItemRadio,

  /// A supporting section of a web page.
  complementary,

  /// A section containing identifying information such as copyright
  /// information, navigation links and privacy statements.
  contentInfo,

  /// The primary content of a document.
  main,

  /// A region of a web page that contains navigation links.
  navigation,

  /// A section of content sufficiently important but cannot be described by one
  /// of the other landmark roles, such as main, contentinfo, complementary, or
  /// navigation.
  region,

  /// An area that represents a form.
  form,

  /// A graphic object that can be incremented or decremented as a slider.
  slider,

  /// A widget that allows the user to select one or more items from a list of choices.
  listBox,

  /// A selectable item in a [listBox].
  option;

  /// Whether this role is a structural container (such as a list, table, route,
  /// scrollable, form, or landmark) whose empty DOM element should pass pointer
  /// events through under [ui.SemanticsHitTestBehavior.defer].
  bool get isStructural => switch (this) {
    EngineSemanticsRole.scrollable ||
    EngineSemanticsRole.radioGroup ||
    EngineSemanticsRole.route ||
    EngineSemanticsRole.dialog ||
    EngineSemanticsRole.alertDialog ||
    EngineSemanticsRole.list ||
    EngineSemanticsRole.listBox ||
    EngineSemanticsRole.tabList ||
    EngineSemanticsRole.tabPanel ||
    EngineSemanticsRole.table ||
    EngineSemanticsRole.row ||
    EngineSemanticsRole.menu ||
    EngineSemanticsRole.menuBar ||
    EngineSemanticsRole.complementary ||
    EngineSemanticsRole.contentInfo ||
    EngineSemanticsRole.main ||
    EngineSemanticsRole.navigation ||
    EngineSemanticsRole.region ||
    EngineSemanticsRole.form ||
    EngineSemanticsRole.header => true,
    EngineSemanticsRole.textField ||
    EngineSemanticsRole.incrementable ||
    EngineSemanticsRole.slider ||
    EngineSemanticsRole.button ||
    EngineSemanticsRole.checkable ||
    EngineSemanticsRole.image ||
    EngineSemanticsRole.platformView ||
    EngineSemanticsRole.link ||
    EngineSemanticsRole.listItem ||
    EngineSemanticsRole.option ||
    EngineSemanticsRole.heading ||
    EngineSemanticsRole.tab ||
    EngineSemanticsRole.cell ||
    EngineSemanticsRole.columnHeader ||
    EngineSemanticsRole.menuItem ||
    EngineSemanticsRole.menuItemCheckbox ||
    EngineSemanticsRole.menuItemRadio ||
    EngineSemanticsRole.alert ||
    EngineSemanticsRole.status ||
    EngineSemanticsRole.progressBar ||
    EngineSemanticsRole.loadingSpinner ||
    EngineSemanticsRole.generic => false,
  };
}

/// The CSS `pointer-events` value to apply to a semantic DOM element.
enum SemanticPointerEvents {
  /// Intercepts pointer events (`pointer-events: all`).
  all('all'),

  /// Delegates to browser z-index hit testing (`pointer-events: auto`).
  auto('auto'),

  /// Passes pointer events through (`pointer-events: none`).
  none('none');

  const SemanticPointerEvents(this.cssValue);

  /// The CSS value assigned to `element.style.pointerEvents`.
  final String cssValue;
}

/// Responsible for setting the `role` ARIA attribute, for attaching
/// [SemanticBehavior]s, and for supplying behaviors unique to the role.
abstract class SemanticRole {
  /// Initializes a role for a [semanticsObject] that includes basic
  /// functionality for focus, labels, live regions, and route names.
  ///
  /// If `labelRepresentation` is true, configures the [LabelAndValue] role with
  /// [LabelAndValue.labelRepresentation] set to true.
  SemanticRole.withBasics(
    this.kind,
    this.semanticsObject, {
    required LabelRepresentation preferredLabelRepresentation,
  }) {
    element = _initElement(createElement(), semanticsObject);
    addFocusManagement();
    addLiveRegion();
    addRouteName();
    addLabelAndValue(preferredRepresentation: preferredLabelRepresentation);
    addSelectableBehavior();
    addExpandableBehavior();
    addRequirableBehavior();
  }

  /// Initializes a blank role for a [semanticsObject].
  ///
  /// Use this constructor for highly specialized cases where
  /// [SemanticRole.withBasics] does not work, for example when the default focus
  /// management interferes with the widget's functionality.
  SemanticRole.blank(this.kind, this.semanticsObject) {
    element = _initElement(createElement(), semanticsObject);
  }

  late final DomElement element;

  /// The kind of the role that this .
  final EngineSemanticsRole kind;

  /// The semantics object managed by this role.
  final SemanticsObject semanticsObject;

  /// The ID of the Flutter View that this [SemanticRole] belongs to.
  int get viewId => semanticsObject.owner.viewId;

  /// The CSS `pointer-events` value to apply to the semantics [element].
  ///
  /// The behavior is determined by [ui.SemanticsHitTestBehavior] (except for
  /// [SemanticPlatformView], which always returns [SemanticPointerEvents.none]
  /// so semantic elements never obscure the underlying platform view):
  /// - `opaque`: [SemanticPointerEvents.all] (absorbs pointer events, blocking
  ///   elements behind).
  /// - `transparent`: [SemanticPointerEvents.none] (passes pointer events
  ///   through to elements behind).
  /// - `defer`: delegates to [inferPointerEvents].
  SemanticPointerEvents get pointerEvents {
    return switch (semanticsObject.hitTestBehavior) {
      ui.SemanticsHitTestBehavior.opaque => SemanticPointerEvents.all,
      ui.SemanticsHitTestBehavior.transparent => SemanticPointerEvents.none,
      ui.SemanticsHitTestBehavior.defer => inferPointerEvents(),
    };
  }

  /// Infers the CSS `pointer-events` value when [ui.SemanticsHitTestBehavior]
  /// is [ui.SemanticsHitTestBehavior.defer].
  ///
  /// Pointer events are assigned in three tiers:
  ///  * `all`:  interactive nodes (tappable behaviors, text fields, sliders).
  ///  * `none`: containers with children, and payload-free structural or
  ///            generic leaves.
  ///  * `auto`: non-interactive content leaves — delegate to the browser's
  ///            z-index hit testing so higher-z-index overlays (e.g.
  ///            `OverlayPortal` content) correctly intercept events.
  @protected
  SemanticPointerEvents inferPointerEvents() {
    assert(semanticsObject.hitTestBehavior == ui.SemanticsHitTestBehavior.defer);

    // Check if any interactive behavior requires pointer events.
    final List<SemanticBehavior>? behaviors = _behaviors;
    if (behaviors != null) {
      for (final SemanticBehavior behavior in behaviors) {
        if (behavior.shouldAcceptPointerEvents) {
          return SemanticPointerEvents.all;
        }
      }
    }

    if (semanticsObject.hasChildren) {
      return SemanticPointerEvents.none;
    }

    if (kind.isStructural || kind == EngineSemanticsRole.generic) {
      // Payload-free structural and generic leaves (such as empty
      // OverlayPortal traversal wrappers or bare container nodes) carry no
      // accessible content to hit-test and must not intercept pointer events
      // meant for elements underneath.
      final bool hasPayload = (labelAndValue?.hasContent ?? false) || semanticsObject.isFocusable;
      return hasPayload ? SemanticPointerEvents.auto : SemanticPointerEvents.none;
    }

    return SemanticPointerEvents.auto;
  }

  /// Semantic behaviors provided by this role, if any.
  List<SemanticBehavior>? get behaviors => _behaviors;
  List<SemanticBehavior>? _behaviors;

  @protected
  DomElement createElement() => domDocument.createElement('flt-semantics');

  static DomElement _initElement(DomElement element, SemanticsObject semanticsObject) {
    // DOM nodes created for semantics objects are positioned absolutely using
    // transforms.
    element.style
      ..position = 'absolute'
      ..overflow = 'visible';
    element.setAttribute('id', getIdAttribute(semanticsObject.id));

    // The root node has some properties that other nodes do not.
    if (semanticsObject.id == 0 && !configuration.debugShowSemanticsNodes) {
      // Make all semantics transparent. Use `filter` instead of `opacity`
      // attribute because `filter` is stronger. `opacity` does not apply to
      // some elements, particularly on iOS, such as the slider thumb and track.
      //
      // Use transparency instead of "visibility:hidden" or "display:none"
      // so that a screen reader does not ignore these elements.
      element.style.filter = 'opacity(0%)';

      // Make text explicitly transparent to signal to the browser that no
      // rasterization needs to be done.
      element.style.color = 'rgba(0,0,0,0)';
    }

    // Make semantic elements visible for debugging by outlining them using a
    // green border. Do not use `border` attribute because it affects layout
    // (`outline` does not).
    if (configuration.debugShowSemanticsNodes) {
      element.style.outline = '1px solid green';
    }
    return element;
  }

  /// A lifecycle method called after the DOM [element] for this role is
  /// initialized, and the association with the corresponding [SemanticsObject]
  /// established.
  ///
  /// Override this method to implement expensive one-time initialization of a
  /// role's state. It is more efficient to do such work in this method compared
  /// to [update], because [update] can be called many times during the
  /// lifecycle of the semantic node.
  ///
  /// It is safe to access [element], [semanticsObject], [behaviors]
  /// and all helper methods that access these fields, such as [append],
  /// [focusable], etc.
  void initState() {}

  /// Sets the `role` ARIA attribute.
  void setAriaRole(String ariaRoleName) {
    setAttribute('role', ariaRoleName);
  }

  /// Sets the `role` ARIA attribute.
  void setAttribute(String name, Object value) {
    element.setAttribute(name, value);
  }

  void append(DomElement child) {
    element.append(child);
  }

  void removeAttribute(String name) => element.removeAttribute(name);

  void addEventListener(String type, DomEventListener? listener, [bool? useCapture]) {
    if (useCapture != null) {
      element.addEventListener(type, listener, useCapture.toJS);
    } else {
      element.addEventListener(type, listener);
    }
  }

  void removeEventListener(String type, DomEventListener? listener, [bool? useCapture]) {
    if (useCapture != null) {
      element.removeEventListener(type, listener, useCapture.toJS);
    } else {
      element.removeEventListener(type, listener);
    }
  }

  /// Convenience getter for the [Focusable] behavior, if any.
  Focusable? get focusable => _focusable;
  Focusable? _focusable;

  /// Convenience method to get the node id with prefix.
  static String getIdAttribute(int semanticsId) {
    return '$kFlutterSemanticNodePrefix$semanticsId';
  }

  /// Adds generic focus management features.
  void addFocusManagement() {
    addSemanticBehavior(_focusable = Focusable(semanticsObject, this));
  }

  /// Adds generic live region features.
  void addLiveRegion() {
    addSemanticBehavior(LiveRegion(semanticsObject, this));
  }

  /// Adds generic route name features.
  void addRouteName() {
    addSemanticBehavior(RouteName(semanticsObject, this));
  }

  /// Convenience getter for the [LabelAndValue] behavior, if any.
  LabelAndValue? get labelAndValue => _labelAndValue;
  LabelAndValue? _labelAndValue;

  /// Adds generic label features.
  void addLabelAndValue({required LabelRepresentation preferredRepresentation}) {
    addSemanticBehavior(
      _labelAndValue = LabelAndValue(
        semanticsObject,
        this,
        preferredRepresentation: preferredRepresentation,
      ),
    );
  }

  void addCheckedBehavior() {
    addSemanticBehavior(Checkable(semanticsObject, this));
  }

  void addDisabledBehavior() {
    addSemanticBehavior(CanDisable(semanticsObject, this));
  }

  /// Adds generic functionality for handling taps and clicks.
  void addTappable() {
    addSemanticBehavior(Tappable(semanticsObject, this));
  }

  /// Adds the [Selectable] behavior, if the node is selectable but not checkable.
  void addSelectableBehavior() {
    addSemanticBehavior(Selectable(semanticsObject, this));
  }

  void addExpandableBehavior() {
    addSemanticBehavior(Expandable(semanticsObject, this));
  }

  void addRequirableBehavior() {
    addSemanticBehavior(Requirable(semanticsObject, this));
  }

  /// Adds a semantic behavior to this role.
  ///
  /// This method should be called by concrete implementations of
  /// [SemanticRole] during initialization.
  @protected
  void addSemanticBehavior(SemanticBehavior behavior) {
    assert(
      _behaviors?.any((existing) => existing.runtimeType == behavior.runtimeType) != true,
      'Cannot add semantic behavior ${behavior.runtimeType}. This object already has it.',
    );
    _behaviors ??= <SemanticBehavior>[];
    _behaviors!.add(behavior);
  }

  /// Called immediately after the fields of the [semanticsObject] are updated
  /// by a [SemanticsUpdate].
  ///
  /// A concrete implementation of this method would typically use some of the
  /// "is*Dirty" getters to find out exactly what's changed and apply the
  /// minimum DOM updates.
  ///
  /// The base implementation requests every semantics behavior to update
  /// the object.
  @mustCallSuper
  void update() {
    if (semanticsObject.isAccessibilityFocusBlocked && !semanticsObject.hasChildren) {
      setAttribute('aria-hidden', 'true');
    } else {
      removeAttribute('aria-hidden');
    }

    if (semanticsObject.isValidationResultDirty) {
      updateValidationResult();
    }

    final List<SemanticBehavior>? behaviors = _behaviors;
    if (behaviors != null) {
      for (final SemanticBehavior behavior in behaviors) {
        behavior.update();
      }
    }

    if (semanticsObject.isIdentifierDirty) {
      _updateIdentifier();
    }

    if (semanticsObject.isControlsNodesDirty) {
      _updateControls();
    }

    if (semanticsObject.isLocaleDirty) {
      semanticsObject.owner.addOneTimePostUpdateCallback(_updateLocale);
    }

    if (semanticsObject.isTraversalParentDirty) {
      semanticsObject.owner.addOneTimePostUpdateCallback(_updateTraversalParent);
    }
  }

  void _updateIdentifier() {
    if (semanticsObject.hasIdentifier) {
      setAttribute('flt-semantics-identifier', semanticsObject.identifier!);
    } else {
      removeAttribute('flt-semantics-identifier');
    }
  }

  void _updateControls() {
    if (semanticsObject.hasControlsNodes) {
      semanticsObject.owner.addOneTimePostUpdateCallback(() {
        final elementIds = <String>[];
        for (final String identifier in semanticsObject.controlsNodes!) {
          final int? semanticNodeId = semanticsObject.owner.identifiersToIds[identifier];
          if (semanticNodeId == null) {
            continue;
          }
          elementIds.add(getIdAttribute(semanticNodeId));
        }
        if (elementIds.isNotEmpty) {
          setAttribute('aria-controls', elementIds.join(' '));
          return;
        }
      });
    }
    removeAttribute('aria-controls');
  }

  void _updateLocale() {
    final String locale = semanticsObject.locale?.toString() ?? '';
    final isSameAsParent = semanticsObject.locale == semanticsObject.parent?.locale;
    if (locale.isEmpty || isSameAsParent) {
      removeAttribute('lang');
      return;
    }
    setAttribute('lang', locale);
  }

  void _updateTraversalParent() {
    // Set up aria-owns relationship for traversal order.
    if (semanticsObject.traversalParent != -1) {
      final SemanticsObject? parent =
          semanticsObject.owner._semanticsTree[semanticsObject.traversalParent];
      if (parent != null && parent.semanticRole != null) {
        final List<String> children = parent.element.getAttribute('aria-owns')?.split(' ') ?? [];
        children.add(getIdAttribute(semanticsObject.id));
        parent.element.setAttribute('aria-owns', children.join(' '));
      }
    }
    // Clean up aria-owns relationship.
    else if (semanticsObject._previousTraversalParent != -1) {
      final SemanticsObject? parent =
          semanticsObject.owner._semanticsTree[semanticsObject._previousTraversalParent];
      if (parent != null) {
        final List<String>? children = parent.element.getAttribute('aria-owns')?.split(' ');
        if (children != null) {
          children.removeWhere((String child) => child == getIdAttribute(semanticsObject.id));
          parent.element.setAttribute('aria-owns', children.join(' '));
        }
      }
    }
  }

  /// Applies the current [SemanticsObject.validationResult] to the DOM managed
  /// by this role.
  ///
  /// The default implementation applies the `aria-invalid` attribute to the
  /// root [SemanticsObject.element]. Specific role implementations may prefer
  /// to apply it to different elements, depending on their use-case. For
  /// example, a text field may want to apply it on the underlying `<input>`
  /// element.
  void updateValidationResult() {
    updateAriaInvalid(semanticsObject.element, semanticsObject.validationResult);
  }

  /// Converts [validationResult] to its ARIA value and sets it as the `aria-invalid`
  /// attribute of the given [element].
  ///
  /// If [validationResult] is null, removes the `aria-invalid` attribute from
  /// the element.
  static void updateAriaInvalid(DomElement element, ui.SemanticsValidationResult validationResult) {
    switch (validationResult) {
      case ui.SemanticsValidationResult.none:
        element.removeAttribute('aria-invalid');
      case ui.SemanticsValidationResult.valid:
        // 'false' may seem counter-intuitive for a "valid" result, but it's
        // because the ARIA attribute is `aria-invalid`, so its value is
        // reversed.
        element.setAttribute('aria-invalid', 'false');
      case ui.SemanticsValidationResult.invalid:
        // 'true' may seem counter-intuitive for an "invalid" result, but it's
        // because the ARIA attribute is `aria-invalid`, so its value is
        // reversed.
        element.setAttribute('aria-invalid', 'true');
    }
  }

  /// Whether this role was disposed of.
  bool get isDisposed => _isDisposed;
  bool _isDisposed = false;

  /// Whether any ancestor of [semanticsObject] has the [EngineSemanticsRole.menu],
  /// [EngineSemanticsRole.menuBar], or [EngineSemanticsRole.listBox] role.
  bool get hasMenuOrListBoxAncestor {
    SemanticsObject? current = semanticsObject.parent;
    while (current != null) {
      final EngineSemanticsRole? kind = current.semanticRole?.kind;
      if (kind == EngineSemanticsRole.menu ||
          kind == EngineSemanticsRole.menuBar ||
          kind == EngineSemanticsRole.listBox) {
        return true;
      }
      current = current.parent;
    }
    return false;
  }

  /// Called when [semanticsObject] is removed, or when it changes its role such
  /// that this role is no longer relevant.
  ///
  /// This method is expected to remove role-specific functionality from the
  /// DOM. In particular, this method is the appropriate place to call
  /// [EngineSemanticsOwner.removeGestureModeListener] if this role responds to
  /// gesture mode changes.
  @mustCallSuper
  void dispose() {
    removeAttribute('role');
    _isDisposed = true;
  }

  /// Transfers the accessibility focus to the [element] managed by this role
  /// as a result of this node taking focus by default.
  ///
  /// For example, when a dialog pops up it is expected that one of its child
  /// nodes takes accessibility focus.
  ///
  /// Transferring accessibility focus is different from transferring input
  /// focus. Not all elements that can take accessibility focus can also take
  /// input focus. For example, a plain text node cannot take input focus, but
  /// it can take accessibility focus.
  ///
  /// Returns `true` if the role took the focus. Returns `false` if this role
  /// did not take the focus. The return value can be used to decide whether to
  /// stop searching for a node that should take focus.
  bool focusAsRouteDefault();
}

/// A role used when a more specific role couldn't be assigned to the node.
final class GenericRole extends SemanticRole {
  GenericRole(SemanticsObject semanticsObject)
    : super.withBasics(
        EngineSemanticsRole.generic,
        semanticsObject,
        // Prefer sized span because if this is a leaf it is frequently a Text widget.
        // But if it turns out to be a container, then LabelAndValue will automatically
        // switch to `aria-label`.
        preferredLabelRepresentation: LabelRepresentation.sizedSpan,
      ) {
    // Typically a tappable widget would have a more specific role, such as
    // "link", "button", "checkbox", etc. However, there are situations when a
    // tappable is not a leaf node, but contains other nodes, which can also be
    // tappable. For example, the dismiss barrier of a pop-up menu is a tappable
    // ancestor of the menu itself, while the menu may contain tappable
    // children.
    addTappable();
  }

  @override
  void update() {
    if (semanticsObject.isAccessibilityFocusBlocked) {
      if (semanticsObject.hasChildren) {
        setAriaRole('none');
      } else {
        removeAttribute('role');
      }
      super.update();
      return;
    }

    if (!semanticsObject.hasLabel) {
      // The node didn't get a more specific role, and it has no label. It is
      // likely that this node is simply there for positioning its children and
      // has no other role for the screen reader to be aware of. Normally the
      // element does not need a `role` attribute at all, except when nested
      // inside a menu, menubar, or listbox (such as the outer ListView
      // semantics node in DropdownButton or an Autocomplete options list),
      // where omitting `role="none"` causes the browser to expose the element
      // as an extra generic child of the container.
      super.update();
      semanticsObject.owner.addOneTimePostUpdateCallback(() {
        if (!semanticsObject.hasLabel && !semanticsObject.isTappable && hasMenuOrListBoxAncestor) {
          setAriaRole('none');
        } else {
          removeAttribute('role');
        }
      });
      return;
    }

    // Assign one of two roles to the element: group or text.
    //
    // - "group" is used when the node has children, irrespective of whether the
    //   node is marked as a header or not. This is because marking a group
    //   as a "heading" will prevent the AT from reaching its children.
    // - If a node has a label and no children, assume is a paragraph of text.
    //   In HTML text has no ARIA role. It's just a DOM node with text inside
    //   it. Previously, role="text" was used, but it was only supported by
    //   Safari, and it was removed starting Safari 17.

    if (semanticsObject.hasChildren) {
      labelAndValue!.preferredRepresentation = LabelRepresentation.ariaLabel;
      setAriaRole('group');
    } else {
      labelAndValue!.preferredRepresentation = LabelRepresentation.sizedSpan;
      removeAttribute('role');
    }

    // Call super.update last so the role is established before applying
    // specific behaviors.
    super.update();
  }

  @override
  bool focusAsRouteDefault() {
    if (semanticsObject.isAccessibilityFocusBlocked) {
      return false;
    }
    // Case 1: current node has input focus. Let the input focus system decide
    // default focusability.
    if (semanticsObject.isFocusable) {
      final Focusable? focusable = this.focusable;
      if (focusable != null) {
        return focusable.focusAsRouteDefault();
      }
    }

    // Case 2: current node is not focusable, but just a container of other
    // nodes or lacks a label. Do not focus on it and let the search continue.
    if (semanticsObject.hasChildren || !semanticsObject.hasLabel) {
      return false;
    }

    // Case 3: current node is visual/informational. Move just the accessibility
    // focus.
    labelAndValue!.focusAsRouteDefault();
    return true;
  }
}

/// Provides a piece of functionality to a [SemanticsObject].
///
/// Semantic behaviors can be shared by multiple types of [SemanticRole]s. For
/// example, [SemanticButton] and [SemanticCheckable] both use the [Tappable] behavior. If a
/// semantic role needs bespoke functionality, it is simpler to implement it
/// directly in the [SemanticRole] implementation.
///
/// A behavior must not set the `role` ARIA attribute. That responsibility
/// falls on the [SemanticRole]. One [SemanticsObject] may have more than
/// one [SemanticBehavior] but an element may only have one ARIA role, so
/// setting the `role` attribute from a [SemanticBehavior] would cause
/// conflicts.
///
/// The [SemanticRole] decides the list of [SemanticBehavior]s a given
/// semantics node should use.
abstract class SemanticBehavior {
  /// Initializes a behavior for the [semanticsObject].
  ///
  /// A single [SemanticBehavior] object manages exactly one [SemanticsObject].
  SemanticBehavior(this.semanticsObject, this.owner);

  /// The semantics object managed by this role.
  final SemanticsObject semanticsObject;

  final SemanticRole owner;

  /// The ID of the Flutter View that this [SemanticBehavior] belongs to.
  int get viewId => semanticsObject.owner.viewId;

  /// Whether this behavior requires [SemanticsObject.element] to intercept
  /// pointer events (`pointer-events: all`) when
  /// [ui.SemanticsHitTestBehavior.defer] is used.
  bool get shouldAcceptPointerEvents => false;

  /// Called immediately after the [semanticsObject] updates some of its fields.
  ///
  /// A concrete implementation of this method would typically use some of the
  /// "is*Dirty" getters to find out exactly what's changed and apply the
  /// minimum DOM updates.
  void update();

  /// Whether this behavior was disposed of.
  bool get isDisposed => _isDisposed;
  bool _isDisposed = false;

  /// Called when [semanticsObject] is removed, or when it changes its role such
  /// that this role is no longer relevant.
  ///
  /// This method is expected to remove role-specific functionality from the
  /// DOM. In particular, this method is the appropriate place to call
  /// [EngineSemanticsOwner.removeGestureModeListener] if this role responds to
  /// gesture mode changes.
  @mustCallSuper
  void dispose() {
    _isDisposed = true;
  }
}

/// Instantiation of a framework-side semantics node in the DOM.
///
/// Instances of this class are retained from frame to frame. Each instance is
/// permanently attached to an [id] and a DOM [element] used to convey semantics
/// information to the browser.
class SemanticsObject {
  /// Creates a semantics tree node with the given [id] and [owner].
  SemanticsObject(this.id, this.owner);

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  ui.SemanticsFlags get flags => _flags;
  ui.SemanticsFlags _flags = ui.SemanticsFlags.none;

  /// Whether the [flags] field has been updated but has not been applied to the
  /// DOM yet.
  bool get isFlagsDirty => _isDirty(_flagsIndex);
  static const int _flagsIndex = 1 << 0;
  void _markFlagsDirty() {
    _dirtyFields |= _flagsIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  int? get actions => _actions;
  int? _actions;

  static const int _actionsIndex = 1 << 1;

  /// Whether the [actions] field has been updated but has not been applied to
  /// the DOM yet.
  bool get isActionsDirty => _isDirty(_actionsIndex);
  void _markActionsDirty() {
    _dirtyFields |= _actionsIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  int? get textSelectionBase => _textSelectionBase;
  int? _textSelectionBase;

  static const int _textSelectionBaseIndex = 1 << 2;

  /// Whether the [textSelectionBase] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isTextSelectionBaseDirty => _isDirty(_textSelectionBaseIndex);
  void _markTextSelectionBaseDirty() {
    _dirtyFields |= _textSelectionBaseIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  int? get textSelectionExtent => _textSelectionExtent;
  int? _textSelectionExtent;

  static const int _textSelectionExtentIndex = 1 << 3;

  /// Whether the [textSelectionExtent] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isTextSelectionExtentDirty => _isDirty(_textSelectionExtentIndex);
  void _markTextSelectionExtentDirty() {
    _dirtyFields |= _textSelectionExtentIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  int? get scrollChildren => _scrollChildren;
  int? _scrollChildren;

  static const int _scrollChildrenIndex = 1 << 4;

  /// Whether the [scrollChildren] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isScrollChildrenDirty => _isDirty(_scrollChildrenIndex);
  void _markScrollChildrenDirty() {
    _dirtyFields |= _scrollChildrenIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  int? get scrollIndex => _scrollIndex;
  int? _scrollIndex;

  static const int _scrollIndexIndex = 1 << 5;

  /// Whether the [scrollIndex] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isScrollIndexDirty => _isDirty(_scrollIndexIndex);
  void _markScrollIndexDirty() {
    _dirtyFields |= _scrollIndexIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  double? get scrollPosition => _scrollPosition;
  double? _scrollPosition;

  static const int _scrollPositionIndex = 1 << 6;

  /// Whether the [scrollPosition] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isScrollPositionDirty => _isDirty(_scrollPositionIndex);
  void _markScrollPositionDirty() {
    _dirtyFields |= _scrollPositionIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  double? get scrollExtentMax => _scrollExtentMax;
  double? _scrollExtentMax;

  static const int _scrollExtentMaxIndex = 1 << 7;

  /// Whether the [scrollExtentMax] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isScrollExtentMaxDirty => _isDirty(_scrollExtentMaxIndex);
  void _markScrollExtentMaxDirty() {
    _dirtyFields |= _scrollExtentMaxIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  double? get scrollExtentMin => _scrollExtentMin;
  double? _scrollExtentMin;

  static const int _scrollExtentMinIndex = 1 << 8;

  /// Whether the [scrollExtentMin] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isScrollExtentMinDirty => _isDirty(_scrollExtentMinIndex);
  void _markScrollExtentMinDirty() {
    _dirtyFields |= _scrollExtentMinIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  ui.Rect? get rect => _rect;
  ui.Rect? _rect;

  static const int _rectIndex = 1 << 9;

  /// Whether the [rect] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isRectDirty => _isDirty(_rectIndex);
  void _markRectDirty() {
    _dirtyFields |= _rectIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  String? get label => _label;
  String? _label;

  /// See [ui.SemanticsUpdateBuilder.updateNode]
  List<ui.StringAttribute>? get labelAttributes => _labelAttributes;
  List<ui.StringAttribute>? _labelAttributes;

  /// Whether this object contains a non-empty label.
  bool get hasLabel => _label != null && _label!.isNotEmpty;

  static const int _labelIndex = 1 << 10;

  /// Whether the [label] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isLabelDirty => _isDirty(_labelIndex);
  void _markLabelDirty() {
    _dirtyFields |= _labelIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  String? get hint => _hint;
  String? _hint;

  /// See [ui.SemanticsUpdateBuilder.updateNode]
  List<ui.StringAttribute>? get hintAttributes => _hintAttributes;
  List<ui.StringAttribute>? _hintAttributes;

  static const int _hintIndex = 1 << 11;

  /// Whether the [hint] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isHintDirty => _isDirty(_hintIndex);
  void _markHintDirty() {
    _dirtyFields |= _hintIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  String? get value => _value;
  String? _value;

  /// See [ui.SemanticsUpdateBuilder.updateNode]
  List<ui.StringAttribute>? get valueAttributes => _valueAttributes;
  List<ui.StringAttribute>? _valueAttributes;

  /// Whether this object contains a non-empty value.
  bool get hasValue => _value != null && _value!.isNotEmpty;

  static const int _valueIndex = 1 << 12;

  /// Whether the [value] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isValueDirty => _isDirty(_valueIndex);
  void _markValueDirty() {
    _dirtyFields |= _valueIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  String? get increasedValue => _increasedValue;
  String? _increasedValue;

  /// See [ui.SemanticsUpdateBuilder.updateNode]
  List<ui.StringAttribute>? get increasedValueAttributes => _increasedValueAttributes;
  List<ui.StringAttribute>? _increasedValueAttributes;

  static const int _increasedValueIndex = 1 << 13;

  /// Whether the [increasedValue] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isIncreasedValueDirty => _isDirty(_increasedValueIndex);
  void _markIncreasedValueDirty() {
    _dirtyFields |= _increasedValueIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  String? get decreasedValue => _decreasedValue;
  String? _decreasedValue;

  /// See [ui.SemanticsUpdateBuilder.updateNode]
  List<ui.StringAttribute>? get decreasedValueAttributes => _decreasedValueAttributes;
  List<ui.StringAttribute>? _decreasedValueAttributes;

  static const int _decreasedValueIndex = 1 << 14;

  /// Whether the [decreasedValue] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isDecreasedValueDirty => _isDirty(_decreasedValueIndex);
  void _markDecreasedValueDirty() {
    _dirtyFields |= _decreasedValueIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  ui.TextDirection? get textDirection => _textDirection;
  ui.TextDirection? _textDirection;

  static const int _textDirectionIndex = 1 << 15;

  /// Whether the [textDirection] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isTextDirectionDirty => _isDirty(_textDirectionIndex);
  void _markTextDirectionDirty() {
    _dirtyFields |= _textDirectionIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  Float32List? get transform => _transform;
  Float32List? _transform;

  static const int _transformIndex = 1 << 16;

  /// Whether the [transform] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isTransformDirty => _isDirty(_transformIndex);
  void _markTransformDirty() {
    _dirtyFields |= _transformIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  Int32List? get childrenInTraversalOrder => _childrenInTraversalOrder;
  Int32List? _childrenInTraversalOrder;

  static const int _childrenInTraversalOrderIndex = 1 << 19;

  /// Whether the [childrenInTraversalOrder] field has been updated but has not
  /// been applied to the DOM yet.
  bool get isChildrenInTraversalOrderDirty => _isDirty(_childrenInTraversalOrderIndex);
  void _markChildrenInTraversalOrderDirty() {
    _dirtyFields |= _childrenInTraversalOrderIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  Int32List? get childrenInHitTestOrder => _childrenInHitTestOrder;
  Int32List? _childrenInHitTestOrder;

  static const int _childrenInHitTestOrderIndex = 1 << 20;

  /// Whether the [childrenInHitTestOrder] field has been updated but has not
  /// been applied to the DOM yet.
  bool get isChildrenInHitTestOrderDirty => _isDirty(_childrenInHitTestOrderIndex);
  void _markChildrenInHitTestOrderDirty() {
    _dirtyFields |= _childrenInHitTestOrderIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  Int32List? get additionalActions => _additionalActions;
  Int32List? _additionalActions;

  static const int _additionalActionsIndex = 1 << 21;

  /// Whether the [additionalActions] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isAdditionalActionsDirty => _isDirty(_additionalActionsIndex);
  void _markAdditionalActionsDirty() {
    _dirtyFields |= _additionalActionsIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  String? get tooltip => _tooltip;
  String? _tooltip;

  /// Whether this object contains a non-empty tooltip.
  bool get hasTooltip => _tooltip != null && _tooltip!.isNotEmpty;

  static const int _tooltipIndex = 1 << 22;

  /// Whether the [tooltip] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isTooltipDirty => _isDirty(_tooltipIndex);
  void _markTooltipDirty() {
    _dirtyFields |= _tooltipIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  int get platformViewId => _platformViewId;
  int _platformViewId = -1;

  /// Whether this object represents a platform view.
  bool get isPlatformView => _platformViewId != -1;

  static const int _platformViewIdIndex = 1 << 23;

  /// Whether the [platformViewId] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isPlatformViewIdDirty => _isDirty(_platformViewIdIndex);
  void _markPlatformViewIdDirty() {
    _dirtyFields |= _platformViewIdIndex;
  }

  // This field is not exposed publicly because code that applies heading levels
  // should use [effectiveHeadingLevel] instead.
  int _headingLevel = 0;

  /// The effective heading level value to be used when rendering this node as
  /// a heading.
  ///
  /// If a heading is rendered from a header, uses heading level 2.
  int get effectiveHeadingLevel {
    if (_headingLevel != 0) {
      return _headingLevel;
    } else {
      // This branch may be taken when a heading is rendered from a header,
      // where the heading level is not provided.
      return 2;
    }
  }

  static const int _headingLevelIndex = 1 << 24;

  /// Whether the [headingLevel] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isHeadingLevelDirty => _isDirty(_headingLevelIndex);
  void _markHeadingLevelDirty() {
    _dirtyFields |= _headingLevelIndex;
  }

  /// Whether this object represents a heading.
  ///
  /// Typically, a heading is a prominent piece of text that provides a title
  /// for a section in the UI.
  ///
  /// Labeled empty headers are treated as headings too.
  ///
  /// See also:
  ///
  /// * [isHeader], which also describes the rest of the screen, and is
  ///   sometimes presented to the user as a heading.
  bool get isHeading => _headingLevel != 0 || isHeader && hasLabel && !hasChildren;

  /// Whether this object represents a header.
  ///
  /// A header is used for one of two purposes:
  ///
  /// * Introduce the content of the main screen or a page. In this case, the
  ///   header is a, possibly labeled, container of widgets that together
  ///   provide the description of the screen.
  /// * Provide a heading (like [isHeading]). Native mobile apps do not have a
  ///   notion of "heading". It is common to mark headings as headers instead
  ///   and the screen readers will announce "heading". Labeled empty headers
  ///   are treated as heading by the web engine.
  ///
  /// See also:
  ///
  ///  * [isHeading], which determines whether this node represents a heading.
  bool get isHeader => flags.isHeader;

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  String? get identifier => _identifier;
  String? _identifier;

  bool get hasIdentifier => _identifier != null && _identifier!.isNotEmpty;

  static const int _identifierIndex = 1 << 25;

  /// Whether the [identifier] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isIdentifierDirty => _isDirty(_identifierIndex);
  void _markIdentifierDirty() {
    _dirtyFields |= _identifierIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  String? get linkUrl => _linkUrl;
  String? _linkUrl;

  /// Whether this object contains a non-empty link URL.
  bool get hasLinkUrl => _linkUrl != null && _linkUrl!.isNotEmpty;

  static const int _linkUrlIndex = 1 << 26;

  /// Whether the [linkUrl] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isLinkUrlDirty => _isDirty(_linkUrlIndex);
  void _markLinkUrlDirty() {
    _dirtyFields |= _linkUrlIndex;
  }

  /// The result of validating a form field, if the form field is being
  /// validated, and null otherwise.
  ui.SemanticsValidationResult get validationResult => _validationResult;
  ui.SemanticsValidationResult _validationResult = ui.SemanticsValidationResult.none;

  static const int _validationResultIndex = 1 << 27;

  bool get isValidationResultDirty => _isDirty(_validationResultIndex);
  void _markValidationResultDirty() {
    _dirtyFields |= _validationResultIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  ui.SemanticsHitTestBehavior get hitTestBehavior => _hitTestBehavior;
  ui.SemanticsHitTestBehavior _hitTestBehavior = ui.SemanticsHitTestBehavior.defer;

  static const int _hitTestBehaviorIndex = 1 << 28;

  bool get isHitTestBehaviorDirty => _isDirty(_hitTestBehaviorIndex);
  void _markHitTestBehaviorDirty() {
    _dirtyFields |= _hitTestBehaviorIndex;
  }

  String? get minValue => _minValue;
  String? _minValue;

  static const int _minValueIndex = 1 << 29;

  /// Whether the [minValue] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isMinValueDirty => _isDirty(_minValueIndex);
  void _markMinValueDirty() {
    _dirtyFields |= _minValueIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  String? get maxValue => _maxValue;
  String? _maxValue;

  static const int _maxValueIndex = 1 << 30;

  /// Whether the [maxValue] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isMaxValueDirty => _isDirty(_maxValueIndex);
  void _markMaxValueDirty() {
    _dirtyFields |= _maxValueIndex;
  }

  /// A unique permanent identifier of the semantics node in the tree.
  final int id;

  /// Controls the semantics tree that this node participates in.
  final EngineSemanticsOwner owner;

  /// The role of this node.
  late ui.SemanticsRole role;

  late ui.SemanticsInputType inputType;

  /// List of nodes whose contents are controlled by this node.
  ///
  /// The list contains [identifier]s of those nodes.
  List<String>? controlsNodes;

  /// Whether this object controls at least one node.
  bool get hasControlsNodes => controlsNodes != null && controlsNodes!.isNotEmpty;

  static const int _controlsNodesIndex = 1 << 27;

  /// Whether the [controlsNodes] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isControlsNodesDirty => _isDirty(_controlsNodesIndex);
  void _markControlsNodesDirty() {
    _dirtyFields |= _controlsNodesIndex;
  }

  /// The language of this node.
  ui.Locale? locale;

  static const int _localeIndex = 1 << 28;

  /// Whether the [locale] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isLocaleDirty => _isDirty(_localeIndex);
  void _markLocaleDirty() {
    _dirtyFields |= _localeIndex;
  }

  /// See [ui.SemanticsUpdateBuilder.updateNode].
  int get traversalParent => _traversalParent;
  int _traversalParent = -1;
  int _previousTraversalParent = -1;

  static const int _traversalParentIndex = 1 << 29;

  /// Whether the [traversalParent] field has been updated but has not been
  /// applied to the DOM yet.
  bool get isTraversalParentDirty => _isDirty(_traversalParentIndex);
  void _markTraversalParentDirty() {
    _dirtyFields |= _traversalParentIndex;
  }

  /// Bitfield showing which fields have been updated but have not yet been
  /// applied to the DOM.
  ///
  /// Instead of use this field directly, prefer using one of the "is*Dirty"
  /// getters, e.g. [isFlagsDirty].
  ///
  /// The bitfield supports up to 31 bits.
  int _dirtyFields = -1; // initial value is when all relevant bits are set

  /// Whether the field corresponding to the [fieldIndex] has been updated.
  bool _isDirty(int fieldIndex) => (_dirtyFields & fieldIndex) != 0;

  /// The dom element of this semantics object.
  DomElement get element => semanticRole!.element;

  /// The parent of this semantics object.
  ///
  /// This value is not final until the tree is finalized. It is not safe to
  /// rely on this value in the middle of a semantics tree update. It is safe to
  /// use this value in post-update callback (see [SemanticsUpdatePhase] and
  /// [EngineSemanticsOwner.addOneTimePostUpdateCallback]).
  SemanticsObject? get parent {
    assert(owner.phase == SemanticsUpdatePhase.postUpdate);
    return _parent;
  }

  SemanticsObject? _parent;

  /// Whether [actions] contains the given action.
  bool hasAction(ui.SemanticsAction action) => (_actions! & action.index) != 0;

  /// Whether accessibility focus on this node is blocked.
  bool get isAccessibilityFocusBlocked => flags.isAccessibilityFocusBlocked;

  /// Whether this object represents a widget that can receive input focus.
  bool get isFocusable => flags.isFocused != ui.Tristate.none && !isAccessibilityFocusBlocked;

  /// Whether this object currently has input focus.
  ///
  /// This value only makes sense if [isFocusable] is true.
  bool get hasFocus => flags.isFocused == ui.Tristate.isTrue;

  /// Whether this object can be in one of "enabled" or "disabled" state.
  ///
  /// If this is true, [isEnabled] communicates the state.
  bool get hasEnabledState => flags.isEnabled != ui.Tristate.none;

  /// Whether this object is enabled.
  ///
  /// This field is only meaningful if [hasEnabledState] is true.
  bool get isEnabled => flags.isEnabled == ui.Tristate.isTrue;

  /// Whether this object can be in one of "expanded" or "collapsed" state.
  bool get hasExpandedState => flags.isExpanded != ui.Tristate.none;

  /// Whether this object represents a vertically scrollable area.
  bool get isVerticalScrollContainer =>
      hasAction(ui.SemanticsAction.scrollDown) || hasAction(ui.SemanticsAction.scrollUp);

  /// Whether this object represents a horizontally scrollable area.
  bool get isHorizontalScrollContainer =>
      hasAction(ui.SemanticsAction.scrollLeft) || hasAction(ui.SemanticsAction.scrollRight);

  /// Whether this object represents a scrollable area in any direction.
  ///
  /// When the scrollable container has no scroll extent, it won't have any scroll actions, but
  /// it's still a scrollable container. In this case, we need to use the implicit scrolling flag
  /// to check for scrollability.
  bool get isScrollContainer => flags.hasImplicitScrolling;

  /// Whether this object has a non-empty list of children.
  bool get hasChildren =>
      _childrenInTraversalOrder != null && _childrenInTraversalOrder!.isNotEmpty;

  /// Whether this object represents an editable text field.
  bool get isTextField => flags.isTextField;

  /// Whether this object represents an interactive link.
  bool get isLink => flags.isLink;

  /// Whether this object needs screen readers attention right away.
  bool get isLiveRegion => flags.isLiveRegion && !flags.isHidden;

  /// Whether this object represents an image with no tappable functionality.
  bool get isVisualOnly => flags.isImage && !isTappable && !isButton;

  /// Whether this node defines a scope for a route.
  bool get scopesRoute => flags.scopesRoute;

  /// Whether this node describes a route.
  bool get namesRoute => flags.namesRoute;

  /// Whether this object carry enabled/disabled state (and if so whether it is
  /// enabled).
  ///
  /// See [EnabledState] for more details.
  EnabledState enabledState() {
    switch (flags.isEnabled) {
      case ui.Tristate.none:
        return EnabledState.noOpinion;
      case ui.Tristate.isTrue:
        return EnabledState.enabled;
      case ui.Tristate.isFalse:
        return EnabledState.disabled;
    }
  }

  /// Updates this object from data received from a semantics [update].
  ///
  /// Does not update children. Children are updated in a separate pass because
  /// at this point children's self information is not ready yet.
  void updateSelf(SemanticsNodeUpdate update) {
    // Update all field values and their corresponding dirty flags before
    // applying the updates to the DOM.
    if (_flags != update.flags) {
      _flags = update.flags;
      _markFlagsDirty();
    }

    if (_identifier != update.identifier) {
      if (_identifier?.isNotEmpty ?? false) {
        owner.identifiersToIds.remove(_identifier);
      }
      _identifier = update.identifier;
      if (_identifier?.isNotEmpty ?? false) {
        owner.identifiersToIds[_identifier!] = id;
      }
      _markIdentifierDirty();
    }

    if (_value != update.value) {
      _value = update.value;
      _markValueDirty();
    }

    if (_valueAttributes != update.valueAttributes) {
      _valueAttributes = update.valueAttributes;
      _markValueDirty();
    }

    if (_label != update.label) {
      _label = update.label;
      _markLabelDirty();
    }

    if (_labelAttributes != update.labelAttributes) {
      _labelAttributes = update.labelAttributes;
      _markLabelDirty();
    }

    if (_rect != update.rect) {
      _rect = update.rect;
      _markRectDirty();
    }

    if (_transform != update.transform) {
      _transform = update.transform;
      _markTransformDirty();
    }

    if (_scrollPosition != update.scrollPosition) {
      _scrollPosition = update.scrollPosition;
      _markScrollPositionDirty();
    }

    if (_actions != update.actions) {
      _actions = update.actions;
      _markActionsDirty();
    }

    if (_textSelectionBase != update.textSelectionBase) {
      _textSelectionBase = update.textSelectionBase;
      _markTextSelectionBaseDirty();
    }

    if (_textSelectionExtent != update.textSelectionExtent) {
      _textSelectionExtent = update.textSelectionExtent;
      _markTextSelectionExtentDirty();
    }

    if (_scrollChildren != update.scrollChildren) {
      _scrollChildren = update.scrollChildren;
      _markScrollChildrenDirty();
    }

    if (_scrollIndex != update.scrollIndex) {
      _scrollIndex = update.scrollIndex;
      _markScrollIndexDirty();
    }

    if (_traversalParent != update.traversalParent) {
      _previousTraversalParent = _traversalParent;
      _traversalParent = update.traversalParent;
      _markTraversalParentDirty();
    }

    if (_scrollExtentMax != update.scrollExtentMax) {
      _scrollExtentMax = update.scrollExtentMax;
      _markScrollExtentMaxDirty();
    }

    if (_scrollExtentMin != update.scrollExtentMin) {
      _scrollExtentMin = update.scrollExtentMin;
      _markScrollExtentMinDirty();
    }

    if (_hint != update.hint) {
      _hint = update.hint;
      _markHintDirty();
    }

    if (_hintAttributes != update.hintAttributes) {
      _hintAttributes = update.hintAttributes;
      _markHintDirty();
    }

    if (_increasedValue != update.increasedValue) {
      _increasedValue = update.increasedValue;
      _markIncreasedValueDirty();
    }

    if (_increasedValueAttributes != update.increasedValueAttributes) {
      _increasedValueAttributes = update.increasedValueAttributes;
      _markIncreasedValueDirty();
    }

    if (_decreasedValue != update.decreasedValue) {
      _decreasedValue = update.decreasedValue;
      _markDecreasedValueDirty();
    }

    if (_decreasedValueAttributes != update.decreasedValueAttributes) {
      _decreasedValueAttributes = update.decreasedValueAttributes;
      _markDecreasedValueDirty();
    }

    if (_tooltip != update.tooltip) {
      _tooltip = update.tooltip;
      _markTooltipDirty();
    }

    if (_headingLevel != update.headingLevel) {
      _headingLevel = update.headingLevel;
      _markHeadingLevelDirty();
    }

    if (_textDirection != update.textDirection) {
      _textDirection = update.textDirection;
      _markTextDirectionDirty();
    }

    if (_childrenInHitTestOrder != update.childrenInHitTestOrder) {
      _childrenInHitTestOrder = update.childrenInHitTestOrder;
      _markChildrenInHitTestOrderDirty();
    }

    if (_childrenInTraversalOrder != update.childrenInTraversalOrder) {
      _childrenInTraversalOrder = update.childrenInTraversalOrder;
      _markChildrenInTraversalOrderDirty();
    }

    if (_additionalActions != update.additionalActions) {
      _additionalActions = update.additionalActions;
      _markAdditionalActionsDirty();
    }

    if (_platformViewId != update.platformViewId) {
      _platformViewId = update.platformViewId;
      _markPlatformViewIdDirty();
    }

    if (_linkUrl != update.linkUrl) {
      _linkUrl = update.linkUrl;
      _markLinkUrlDirty();
    }

    if (_validationResult != update.validationResult) {
      _validationResult = update.validationResult;
      _markValidationResultDirty();
    }

    if (_hitTestBehavior != update.hitTestBehavior) {
      _hitTestBehavior = update.hitTestBehavior;
      _markHitTestBehaviorDirty();
    }

    if (_minValue != update.minValue) {
      _minValue = update.minValue;
      _markMinValueDirty();
    }

    if (_maxValue != update.maxValue) {
      _maxValue = update.maxValue;
      _markMaxValueDirty();
    }

    role = update.role;

    inputType = update.inputType;

    if (!unorderedListEqual<String>(controlsNodes, update.controlsNodes)) {
      controlsNodes = update.controlsNodes;
      _markControlsNodesDirty();
    }

    if (locale != update.locale) {
      locale = update.locale;
      _markLocaleDirty();
    }

    // Apply updates to the DOM.
    _updateRole();

    element.style.pointerEvents = semanticRole!.pointerEvents.cssValue;
  }

  /// The order children are currently rendered in.
  List<SemanticsObject>? _currentChildrenInRenderOrder;

  /// Updates direct children of this node, if any.
  ///
  /// Specifies two orders of direct children:
  ///
  /// * Traversal order: the logical order of child nodes that establishes the
  ///   next and previous relationship between UI widgets. When the user
  ///   traverses the UI using next/previous gestures the accessibility focus
  ///   follows the traversal order.
  /// * Hit-test order: determines the top/bottom relationship between widgets.
  ///   When the user is inspecting the UI using the drag gesture, the widgets
  ///   that appear "on top" hit-test order wise take the focus. This order is
  ///   communicated in the DOM using the inverse paint order, specified by the
  ///   z-index CSS style attribute.
  void updateChildren() {
    // Trivial case: remove all children.
    if (_childrenInHitTestOrder == null || _childrenInHitTestOrder!.isEmpty) {
      if (_currentChildrenInRenderOrder == null || _currentChildrenInRenderOrder!.isEmpty) {
        _currentChildrenInRenderOrder = null;
        return;
      }

      // Remove all children from this semantics object.
      final int len = _currentChildrenInRenderOrder!.length;
      for (var i = 0; i < len; i++) {
        owner._detachObject(_currentChildrenInRenderOrder![i].id);
      }
      _currentChildrenInRenderOrder = null;
      return;
    }

    // At this point it is guaranteed to have at least one child.
    final Int32List childrenInTraversalOrder = _childrenInTraversalOrder!;
    final Int32List childrenInHitTestOrder = _childrenInHitTestOrder!;
    final int childCount = childrenInHitTestOrder.length;

    assert(childrenInTraversalOrder.length == childrenInHitTestOrder.length);

    // Always render in traversal order, because the accessibility traversal
    // is determined by the DOM order of elements.
    final childrenInRenderOrder = <SemanticsObject>[];
    for (var i = 0; i < childCount; i++) {
      childrenInRenderOrder.add(owner._semanticsTree[childrenInTraversalOrder[i]]!);
    }

    // The z-index determines hit testing. Technically, it also affects paint
    // order. However, this does not matter because our ARIA tree is invisible.
    // On top of that, it is a bad UI practice when hit test order does not match
    // paint order, because human eye must be able to predict hit test order
    // simply by looking at the UI (if a dialog is painted on top of a dismiss
    // barrier, then tapping on anything inside the dialog should not land on
    // the barrier).
    final bool zIndexMatters = childCount > 1;
    if (zIndexMatters) {
      for (var i = 0; i < childCount; i++) {
        final SemanticsObject child = owner._semanticsTree[childrenInHitTestOrder[i]]!;

        // Invert the z-index because hit-test order is inverted with respect to
        // paint order.
        child.element.style.zIndex = '${childCount - i}';
      }
    }

    // Trivial case: previous list was empty => just populate the container.
    if (_currentChildrenInRenderOrder == null || _currentChildrenInRenderOrder!.isEmpty) {
      for (final child in childrenInRenderOrder) {
        // The child may already be attached to another parent, e.g. when a new
        // node is inserted above it. See https://github.com/flutter/flutter/issues/195289.
        element.insertOrMoveBefore(child.element, null);
        owner._attachObject(parent: this, child: child);
      }
      _currentChildrenInRenderOrder = childrenInRenderOrder;
      return;
    }

    // At this point it is guaranteed to have had a non-empty previous child list.
    final List<SemanticsObject> previousChildrenInRenderOrder = _currentChildrenInRenderOrder!;
    final int previousCount = previousChildrenInRenderOrder.length;

    // Both non-empty case.

    // Problem: child nodes have been added, removed, and/or reordered. On the
    //          web, many assistive technologies cannot track DOM elements
    //          moving around, losing focus. The best approach is to try to keep
    //          child elements as stable as possible.
    // Solution: find all common elements in both lists and record their indices
    //           in the old list (in the `intersectionIndicesOld` variable). The
    //           longest increases subsequence provides the longest chain of
    //           semantics nodes that didn't move relative to each other. Those
    //           nodes (represented by the `stationaryIds` variable) are kept
    //           stationary, while all others are moved/inserted/deleted around
    //           them. This gives the maximum node stability, and covers most
    //           use-cases, including scrolling in any direction, insertions,
    //           deletions, drag'n'drop, etc.

    // Indices into the old child list pointing at children that also exist in
    // the new child list.
    final intersectionIndicesOld = <int>[];

    var newIndex = 0;

    // The smallest of the two child list lengths.
    final int minLength = math.min(previousCount, childCount);

    // Scan forward until first discrepancy.
    while (newIndex < minLength &&
        previousChildrenInRenderOrder[newIndex] == childrenInRenderOrder[newIndex]) {
      intersectionIndicesOld.add(newIndex);
      newIndex += 1;
    }

    // Trivial case: child lists are identical both in length and order => do nothing.
    if (previousCount == childrenInRenderOrder.length && newIndex == childCount) {
      return;
    }

    // If child lists are not identical, continue computing the intersection
    // between the two lists.
    while (newIndex < childCount) {
      for (var oldIndex = 0; oldIndex < previousCount; oldIndex += 1) {
        if (previousChildrenInRenderOrder[oldIndex] == childrenInRenderOrder[newIndex]) {
          intersectionIndicesOld.add(oldIndex);
          break;
        }
      }
      newIndex += 1;
    }

    // The longest sub-sequence in the old list maximizes the number of children
    // that do not need to be moved.
    final List<int?> longestSequence = longestIncreasingSubsequence(intersectionIndicesOld);
    final stationaryIds = <int>[];
    for (var i = 0; i < longestSequence.length; i += 1) {
      stationaryIds.add(
        previousChildrenInRenderOrder[intersectionIndicesOld[longestSequence[i]!]].id,
      );
    }

    // Remove children that are no longer in the list.
    for (var i = 0; i < previousCount; i++) {
      if (!intersectionIndicesOld.contains(i)) {
        // Child not in the intersection. Must be removed.
        final int childId = previousChildrenInRenderOrder[i].id;
        owner._detachObject(childId);
      }
    }

    DomElement? refNode;
    for (int i = childCount - 1; i >= 0; i -= 1) {
      final SemanticsObject child = childrenInRenderOrder[i];
      if (!stationaryIds.contains(child.id)) {
        element.insertOrMoveBefore(child.element, refNode);
        owner._attachObject(parent: this, child: child);
      } else {
        assert(child._parent == this);
      }
      refNode = child.element;
    }

    _currentChildrenInRenderOrder = childrenInRenderOrder;
  }

  /// The role of this node.
  ///
  /// The role is assigned by [updateSelf] based on the combination of
  /// semantics flags and actions.
  SemanticRole? semanticRole;

  EngineSemanticsRole _getEngineSemanticsRole() {
    // The most specific role should take precedence.
    if (isPlatformView) {
      return EngineSemanticsRole.platformView;
    }
    switch (role) {
      case ui.SemanticsRole.tab:
        return EngineSemanticsRole.tab;
      case ui.SemanticsRole.tabPanel:
        return EngineSemanticsRole.tabPanel;
      case ui.SemanticsRole.tabBar:
        return EngineSemanticsRole.tabList;
      case ui.SemanticsRole.dialog:
        return EngineSemanticsRole.dialog;
      case ui.SemanticsRole.alertDialog:
        return EngineSemanticsRole.alertDialog;
      case ui.SemanticsRole.table:
        return EngineSemanticsRole.table;
      case ui.SemanticsRole.cell:
        return EngineSemanticsRole.cell;
      case ui.SemanticsRole.row:
        return EngineSemanticsRole.row;
      case ui.SemanticsRole.columnHeader:
        return EngineSemanticsRole.columnHeader;
      case ui.SemanticsRole.radioGroup:
        return EngineSemanticsRole.radioGroup;
      case ui.SemanticsRole.menu:
        return EngineSemanticsRole.menu;
      case ui.SemanticsRole.menuBar:
        return EngineSemanticsRole.menuBar;
      case ui.SemanticsRole.menuItem:
        return EngineSemanticsRole.menuItem;
      case ui.SemanticsRole.menuItemCheckbox:
        return EngineSemanticsRole.menuItemCheckbox;
      case ui.SemanticsRole.menuItemRadio:
        return EngineSemanticsRole.menuItemRadio;
      case ui.SemanticsRole.alert:
        return EngineSemanticsRole.alert;
      case ui.SemanticsRole.status:
        return EngineSemanticsRole.status;
      case ui.SemanticsRole.list:
        return EngineSemanticsRole.list;
      case ui.SemanticsRole.listItem:
        return EngineSemanticsRole.listItem;
      case ui.SemanticsRole.listBox:
        return EngineSemanticsRole.listBox;
      case ui.SemanticsRole.option:
        return EngineSemanticsRole.option;
      case ui.SemanticsRole.complementary:
        return EngineSemanticsRole.complementary;
      case ui.SemanticsRole.contentInfo:
        return EngineSemanticsRole.contentInfo;
      case ui.SemanticsRole.main:
        return EngineSemanticsRole.main;
      case ui.SemanticsRole.navigation:
        return EngineSemanticsRole.navigation;
      case ui.SemanticsRole.region:
        return EngineSemanticsRole.region;
      case ui.SemanticsRole.form:
        return EngineSemanticsRole.form;
      case ui.SemanticsRole.loadingSpinner:
        return EngineSemanticsRole.loadingSpinner;
      case ui.SemanticsRole.progressBar:
        return EngineSemanticsRole.progressBar;
      case ui.SemanticsRole.slider:
        return EngineSemanticsRole.slider;
      // TODO(chunhtai): implement these roles.
      // https://github.com/flutter/flutter/issues/159741.
      case ui.SemanticsRole.dragHandle:
      case ui.SemanticsRole.spinButton:
      case ui.SemanticsRole.comboBox:
      case ui.SemanticsRole.tooltip:
      case ui.SemanticsRole.hotKey:
      case ui.SemanticsRole.none:
      // fallback to checking semantics properties.
    }

    if (isHeading) {
      // IMPORTANT: because headings also cover certain kinds of headers, the
      //            `heading` role has precedence over the `header` role.
      return EngineSemanticsRole.heading;
    } else if (isTextField) {
      return EngineSemanticsRole.textField;
    } else if (isIncrementable) {
      return EngineSemanticsRole.incrementable;
    } else if (isVisualOnly) {
      return EngineSemanticsRole.image;
    } else if (isCheckable) {
      return EngineSemanticsRole.checkable;
    } else if (isLink) {
      return EngineSemanticsRole.link;
    } else if (isButton) {
      return EngineSemanticsRole.button;
    } else if (isScrollContainer) {
      return EngineSemanticsRole.scrollable;
    } else if (scopesRoute) {
      return EngineSemanticsRole.route;
    } else if (isHeader) {
      return EngineSemanticsRole.header;
    } else if (isButtonLike) {
      return EngineSemanticsRole.button;
    } else {
      return EngineSemanticsRole.generic;
    }
  }

  SemanticRole _createSemanticRole(EngineSemanticsRole role) {
    return switch (role) {
      EngineSemanticsRole.textField => SemanticTextField(this),
      EngineSemanticsRole.scrollable => SemanticScrollable(this),
      EngineSemanticsRole.slider => SemanticIncrementable(this, EngineSemanticsRole.slider),
      EngineSemanticsRole.incrementable => SemanticIncrementable(this),
      EngineSemanticsRole.button => SemanticButton(this),
      EngineSemanticsRole.radioGroup => SemanticRadioGroup(this),
      EngineSemanticsRole.checkable => SemanticCheckable(this),
      EngineSemanticsRole.route => SemanticRoute(this),
      EngineSemanticsRole.image => SemanticImage(this),
      EngineSemanticsRole.platformView => SemanticPlatformView(this),
      EngineSemanticsRole.link => SemanticLink(this),
      EngineSemanticsRole.list => SemanticList(this),
      EngineSemanticsRole.listItem => SemanticListItem(this),
      EngineSemanticsRole.listBox => SemanticListBox(this),
      EngineSemanticsRole.option => SemanticOption(this),
      EngineSemanticsRole.heading => SemanticHeading(this),
      EngineSemanticsRole.header => SemanticHeader(this),
      EngineSemanticsRole.tab => SemanticTab(this),
      EngineSemanticsRole.tabList => SemanticTabList(this),
      EngineSemanticsRole.tabPanel => SemanticTabPanel(this),
      EngineSemanticsRole.dialog => SemanticDialog(this),
      EngineSemanticsRole.alertDialog => SemanticAlertDialog(this),
      EngineSemanticsRole.table => SemanticTable(this),
      EngineSemanticsRole.cell => SemanticCell(this),
      EngineSemanticsRole.row => SemanticRow(this),
      EngineSemanticsRole.columnHeader => SemanticColumnHeader(this),
      EngineSemanticsRole.menu => SemanticMenu(this),
      EngineSemanticsRole.menuBar => SemanticMenuBar(this),
      EngineSemanticsRole.menuItem => SemanticMenuItem(this),
      EngineSemanticsRole.menuItemCheckbox => SemanticMenuItemCheckbox(this),
      EngineSemanticsRole.menuItemRadio => SemanticMenuItemRadio(this),
      EngineSemanticsRole.alert => SemanticAlert(this),
      EngineSemanticsRole.status => SemanticStatus(this),
      EngineSemanticsRole.progressBar => SemanticsProgressBar(this),
      EngineSemanticsRole.loadingSpinner => SemanticsLoadingSpinner(this),
      EngineSemanticsRole.generic => GenericRole(this),
      EngineSemanticsRole.complementary => SemanticComplementary(this),
      EngineSemanticsRole.contentInfo => SemanticContentInfo(this),
      EngineSemanticsRole.main => SemanticMain(this),
      EngineSemanticsRole.navigation => SemanticNavigation(this),
      EngineSemanticsRole.region => SemanticRegion(this),
      EngineSemanticsRole.form => SemanticForm(this),
    };
  }

  /// Detects the role that this semantics object corresponds to and asks it to
  /// update the DOM.
  void _updateRole() {
    SemanticRole? currentSemanticRole = semanticRole;
    final EngineSemanticsRole kind = _getEngineSemanticsRole();
    final DomElement? previousElement = semanticRole?.element;
    final DomElement? previouslyFocusedElement = domDocument.activeElement;
    final bool hadSubtreeFocus =
        previouslyFocusedElement != null &&
        previousElement != null &&
        previousElement.contains(previouslyFocusedElement);

    if (currentSemanticRole != null) {
      if (currentSemanticRole.kind == kind) {
        // Already has a role assigned and the role is the same as before,
        // so simply perform an update.
        currentSemanticRole.update();
        return;
      } else {
        // Role changed. This should be avoided as much as possible, but the
        // web engine will attempt a best with the switch by cleaning old ARIA
        // role data and start anew.
        currentSemanticRole.dispose();
        currentSemanticRole = null;
        semanticRole = null;
      }
    }

    // This handles two cases:
    //  * The node was just created and needs a role.
    //  * (Uncommon) the node changed its role, its previous role was disposed
    //    of, and now it needs a new one.
    if (currentSemanticRole == null) {
      currentSemanticRole = _createSemanticRole(kind);
      semanticRole = currentSemanticRole;
      currentSemanticRole.initState();
      currentSemanticRole.update();
    }

    // Reparent element.
    if (previousElement != element) {
      final DomElement? parent = previousElement?.parent;
      if (parent != null) {
        parent.insertBefore(element, previousElement);
      }
      if (_currentChildrenInRenderOrder != null) {
        for (final SemanticsObject child in _currentChildrenInRenderOrder!) {
          element.append(child.element);
        }
      }
      if (parent != null) {
        previousElement!.remove();
      }
      if (hadSubtreeFocus && domDocument.activeElement != previouslyFocusedElement) {
        if (element.contains(previouslyFocusedElement)) {
          previouslyFocusedElement.focusWithoutScroll();
        } else {
          element.focusWithoutScroll();
        }
      }
    }
  }

  /// Whether the object represents an UI element with "increase" or "decrease"
  /// controls, e.g. a slider.
  ///
  /// Such objects are expressed in HTML using `<input type="range">`.
  bool get isIncrementable =>
      hasAction(ui.SemanticsAction.increase) || hasAction(ui.SemanticsAction.decrease);

  /// Whether the object represents a button.
  ///
  /// See also [isButtonLike].
  bool get isButton => flags.isButton;

  /// Whether the object behaves like a button even if it does not formally have
  /// the [ui.SemanticsFlag.isButton] flag.
  bool get isButtonLike => isTappable && !hasChildren;

  /// Represents a tappable or clickable widget, such as button, icon button,
  /// "hamburger" menu, etc.
  bool get isTappable => hasAction(ui.SemanticsAction.tap);

  /// If true, this node represents something that can be in a "checked" or
  /// "toggled" state, such as checkboxes, radios, and switches.
  ///
  /// Because such widgets require the use of specific ARIA roles and HTML
  /// elements, they are managed by the [SemanticCheckable] role, and they do
  /// not use the [Selectable] behavior.
  bool get isCheckable =>
      flags.isChecked != ui.CheckedState.none || flags.isToggled != ui.Tristate.none;

  /// If true, this node represents something that can be in a "checked" or
  /// state, such as checkboxes, radios, and switches.
  bool get isChecked => flags.isChecked == ui.CheckedState.isTrue;

  /// If true, this node represents something that can be in a "mixed" or
  /// state, such as checkboxes.
  bool get isMixed => flags.isChecked == ui.CheckedState.mixed;

  /// If true, this node represents something that can be annotated as
  /// "selected", such as a tab, or an item in a list.
  ///
  /// Selectability is managed by `aria-selected` and is compatible with
  /// multiple ARIA roles (tabs, gridcells, options, rows, etc). It is therefore
  /// mapped onto the [Selectable] behavior.
  ///
  /// [Selectable] and [SemanticCheckable] are not used together on the same
  /// node. [SemanticCheckable] has precedence over [Selectable].
  ///
  /// See also:
  ///
  ///   * [isSelected], which indicates whether the node is currently selected.
  bool get isSelectable => flags.isSelected != ui.Tristate.none;

  /// If [isSelectable] is true, indicates whether the node is currently
  /// selected.
  bool get isSelected => flags.isSelected == ui.Tristate.isTrue;

  /// If true, this node represents something that currently requires user input
  /// before a form can be submitted.
  ///
  /// Requirability is managed by `aria-required` and is compatible with
  /// multiple ARIA roles (checkbox, combobox, gridcell, listbox, radiogroup,
  /// spinbutton, textbox, tree, etc). It is therefore mapped onto the
  /// [Requirable] behavior.
  ///
  /// See also:
  ///
  ///   * [isRequired], which indicates whether the is currently required.
  bool get isRequirable => flags.isRequired != ui.Tristate.none;

  /// If [isRequirable] is true, indicates whether the node is required.
  bool get isRequired => flags.isRequired == ui.Tristate.isTrue;

  /// If true, this node represents something that can be annotated as
  /// "expanded", such as a expansion tile or drop down menu
  ///
  /// Expandability is managed by `aria-expanded`.
  ///
  /// See also:
  ///
  ///   * [isExpanded], which indicates whether the node is currently selected.
  bool get isExpandable => flags.isExpanded != ui.Tristate.none;

  /// Indicates whether the node is currently expanded.
  bool get isExpanded => flags.isExpanded == ui.Tristate.isTrue;

  /// Role-specific adjustment of the vertical position of the children.
  ///
  /// This is used, for example, by the [SemanticScrollable] to compensate for the
  /// `scrollTop` offset in the DOM.
  ///
  /// This field must not be null.
  double verticalScrollAdjustment = 0.0;

  /// Role-specific adjustment of the horizontal position of children.
  ///
  /// This is used, for example, by the [SemanticScrollable] to compensate for the
  /// `scrollLeft` offset in the DOM.
  ///
  /// This field must not be null.
  double horizontalScrollAdjustment = 0.0;

  double verticalAdjustmentFromParent = 0.0;
  double horizontalAdjustmentFromParent = 0.0;

  /// The CSS transform last applied to [element] by
  /// [recomputePositionAndSize], in matrix storage order, or null if no
  /// transform is currently applied.
  ///
  /// This is tracked so that the global offset of a node (see
  /// [_globalTranslationOffset]) can be computed before and after a semantics
  /// update, in order to detect whether the node moved on screen.
  Float32List? _appliedTransform;

  /// The position of this node's origin in the semantics host, taking into
  /// account the applied transforms of this node and all of its ancestors.
  ///
  /// Because semantics elements are nested in the DOM and positioned with CSS
  /// transforms relative to their parent, this offset changes when an
  /// ancestor moves, even if this node's own applied transform stays the
  /// same (which is the case when a centered container resizes: the
  /// container's rect changes, and the adjustments cancelling the parent's
  /// rect change keep descendant transforms invariant).
  ui.Offset _globalTranslationOffset() {
    // Collect the ancestor chain from this node up to the root.
    final chain = <SemanticsObject>[];
    SemanticsObject? node = this;
    while (node != null) {
      chain.add(node);
      node = node._parent;
    }
    // Fold the transforms onto the local origin, starting from this node
    // and moving up to the root: a point in this node's coordinates is
    // first transformed by this node's own transform, then by its parent's,
    // and so on, giving M_root * ... * M_parent * M_this * origin. Matrix
    // storage is column-major, so each step multiplies the current
    // homogeneous point by the node's matrix.
    var x = 0.0;
    var y = 0.0;
    var z = 0.0;
    var w = 1.0;
    for (final ancestor in chain) {
      final Float32List? m = ancestor._appliedTransform;
      if (m == null) {
        continue;
      }
      final double newX = m[0] * x + m[4] * y + m[8] * z + m[12] * w;
      final double newY = m[1] * x + m[5] * y + m[9] * z + m[13] * w;
      final double newZ = m[2] * x + m[6] * y + m[10] * z + m[14] * w;
      final double newW = m[3] * x + m[7] * y + m[11] * z + m[15] * w;
      x = newX;
      y = newY;
      z = newZ;
      w = newW;
    }
    if (w != 0.0 && w != 1.0) {
      x /= w;
      y /= w;
    }
    return ui.Offset(x, y);
  }

  /// If this element [hasChildren], computes the parent adjustment for each child.
  void recomputeChildrenAdjustment(Set<SemanticsObject> dirtyNodes) {
    if (!hasChildren) {
      return;
    }
    // If this node has children, we need to compensate for the parent's rect and
    // pass down the scroll adjustments.
    final double translateX = -_rect!.left + horizontalScrollAdjustment;
    final double translateY = -_rect!.top + verticalScrollAdjustment;

    for (final int childIndex in _childrenInTraversalOrder!) {
      final SemanticsObject child = owner._semanticsTree[childIndex]!;

      if (child.horizontalAdjustmentFromParent != translateX ||
          child.verticalAdjustmentFromParent != translateY) {
        child.horizontalAdjustmentFromParent = translateX;
        child.verticalAdjustmentFromParent = translateY;
        dirtyNodes.add(child);
      }
    }
  }

  /// Computes the size and position of [element]
  void recomputePositionAndSize() {
    element.style
      ..width = '${_rect!.width}px'
      ..height = '${_rect!.height}px';

    final bool hasZeroRectOffset = _rect!.top == 0.0 && _rect!.left == 0.0;
    final Float32List? transform = _transform;
    final bool hasIdentityTransform =
        transform == null || isIdentityFloat32ListTransform(transform);

    if (hasZeroRectOffset &&
        hasIdentityTransform &&
        verticalAdjustmentFromParent == 0.0 &&
        horizontalAdjustmentFromParent == 0.0) {
      _appliedTransform = null;
      _clearSemanticElementTransform(element);
      return;
    }

    late Matrix4 effectiveTransform;
    var effectiveTransformIsIdentity = true;

    final double left = _rect!.left + horizontalAdjustmentFromParent;
    final double top = _rect!.top + verticalAdjustmentFromParent;

    if (left != 0.0 || top != 0.0) {
      if (transform == null) {
        effectiveTransform = Matrix4.translationValues(left, top, 0.0);
        effectiveTransformIsIdentity = false;
      } else {
        // Clone to avoid mutating _transform.
        effectiveTransform = Matrix4.fromFloat32List(transform).clone()..translate(left, top);
        effectiveTransformIsIdentity = effectiveTransform.isIdentity();
      }
    } else if (!hasIdentityTransform) {
      effectiveTransform = Matrix4.fromFloat32List(transform);
      effectiveTransformIsIdentity = false;
    }

    if (!effectiveTransformIsIdentity) {
      _appliedTransform = effectiveTransform.storage;
      element.style
        ..transformOrigin = '0 0 0'
        ..transform = matrix4ToCssTransform(effectiveTransform);
    } else {
      _appliedTransform = null;
      _clearSemanticElementTransform(element);
    }
  }

  /// Computes the size and position of children.
  void updateChildrenPositionAndSize() {
    final dirtyNodes = <SemanticsObject>{};
    recomputeChildrenAdjustment(dirtyNodes);

    for (final node in dirtyNodes) {
      node.recomputePositionAndSize();
    }
  }

  /// Clears the transform on a semantic element as if an identity transform is
  /// applied.
  ///
  /// On macOS and iOS, VoiceOver requires `left=0; top=0` value to correctly
  /// handle traversal order.
  ///
  /// See https://github.com/flutter/flutter/issues/73347.
  static void _clearSemanticElementTransform(DomElement element) {
    element.style
      ..removeProperty('transform-origin')
      ..removeProperty('transform');
    if (isMacOrIOS) {
      element.style
        ..top = '0px'
        ..left = '0px';
    } else {
      element.style
        ..removeProperty('top')
        ..removeProperty('left');
    }
  }

  /// Recursively visits the tree rooted at `this` node in depth-first fashion
  /// in the order nodes were rendered into the DOM.
  ///
  /// Useful for debugging only.
  ///
  /// Calls the [callback] for `this` node, then for all of its descendants.
  ///
  /// Unlike [visitDepthFirstInTraversalOrder] this method can traverse
  /// partially updated, incomplete, or inconsistent tree.
  void _debugVisitRenderedSemanticNodesDepthFirst(void Function(SemanticsObject) callback) {
    callback(this);
    _currentChildrenInRenderOrder?.forEach((SemanticsObject child) {
      child._debugVisitRenderedSemanticNodesDepthFirst(callback);
    });
  }

  /// Recursively visits the tree rooted at `this` node in depth-first fashion
  /// in traversal order.
  ///
  /// Calls the [callback] for `this` node, then for all of its descendants. If
  /// the callback returns true, continues visiting descendants. Otherwise,
  /// stops immediately after visiting the node that caused the callback to
  /// return false.
  void visitDepthFirstInTraversalOrder(bool Function(SemanticsObject) callback) {
    _visitDepthFirstInTraversalOrder(callback);
  }

  bool _visitDepthFirstInTraversalOrder(bool Function(SemanticsObject) callback) {
    final bool shouldContinueVisiting = callback(this);

    if (!shouldContinueVisiting) {
      return false;
    }

    final Int32List? childrenInTraversalOrder = _childrenInTraversalOrder;

    if (childrenInTraversalOrder == null) {
      return true;
    }

    for (final int childId in childrenInTraversalOrder) {
      final SemanticsObject? child = owner._semanticsTree[childId];

      assert(
        child != null,
        'visitDepthFirstInTraversalOrder must only be called after the node '
        'tree has been established. However, child #$childId does not have its '
        'SemanticsNode created at the time this method was called.',
      );

      if (!child!._visitDepthFirstInTraversalOrder(callback)) {
        return false;
      }
    }

    return true;
  }

  /// Recursively visits the tree rooted at `this` node in depth-first fashion
  /// in traversal order but can skip a subtree.
  ///
  /// Calls [searchSubtree] for `this` node, then for all of its descendants.
  /// If [searchSubtree] returns false for a node, that node's descendants are
  /// skipped, but the traversal continues with the node's siblings. This is
  /// different from [_visitDepthFirstInTraversalOrder], which stops the entire
  /// traversal as soon as the callback returns false.
  void _visitDepthFirstInTraversalOrderCanSkipSubtree(
    bool Function(SemanticsObject) searchSubtree,
  ) {
    final bool shouldSearchSubtree = searchSubtree(this);

    if (!shouldSearchSubtree) {
      return;
    }

    final Int32List? childrenInTraversalOrder = _childrenInTraversalOrder;

    if (childrenInTraversalOrder == null) {
      return;
    }

    for (final int childId in childrenInTraversalOrder) {
      final SemanticsObject? child = owner._semanticsTree[childId];

      assert(
        child != null,
        'visitDepthFirstInTraversalOrder must only be called after the node '
        'tree has been established. However, child #$childId does not have its '
        'SemanticsNode created at the time this method was called.',
      );

      // Recurse with the subtree-skipping variant. Recursing with
      // _visitDepthFirstInTraversalOrder would turn a "skip this subtree" into
      // "stop visiting this node's remaining siblings" for every node that is
      // two or more levels below `this`.
      child!._visitDepthFirstInTraversalOrderCanSkipSubtree(searchSubtree);
    }

    return;
  }

  @override
  String toString() {
    var result = super.toString();
    assert(() {
      final children = _childrenInTraversalOrder != null && _childrenInTraversalOrder!.isNotEmpty
          ? '[${_childrenInTraversalOrder!.join(', ')}]'
          : '<empty>';
      result = '$runtimeType(#$id, children: $children)';
      return true;
    }());
    return result;
  }

  bool _isDisposed = false;

  void dispose() {
    assert(!_isDisposed);
    _isDisposed = true;

    EnginePlatformDispatcher.instance.viewManager.safeRemoveSync(element);

    _parent = null;
    semanticRole?.dispose();
    semanticRole = null;
  }
}

/// Controls how pointer events and browser-detected gestures are treated by
/// the Web Engine.
enum AccessibilityMode {
  /// Flutter is not told whether the assistive technology is enabled or not.
  ///
  /// This is the default mode.
  ///
  /// In this mode a gesture recognition system is used that deduplicates
  /// gestures detected by Flutter with gestures detected by the browser.
  unknown,

  /// Flutter is told whether the assistive technology is enabled.
  known,
}

/// Called when the current [GestureMode] changes.
typedef GestureModeCallback = void Function(GestureMode mode);

/// The method used to detect user gestures.
enum GestureMode {
  /// Send pointer events to Flutter to detect gestures using framework-level
  /// gesture recognizers and gesture arenas.
  pointerEvents,

  /// Listen to browser-detected gestures and report them to the framework as
  /// [ui.SemanticsAction].
  browserGestures,
}

/// The current phase of the semantic update.
enum SemanticsUpdatePhase {
  /// No update is in progress.
  ///
  /// When the semantics owner receives an update, it enters the [updating]
  /// phase from the idle phase.
  idle,

  /// Updating individual [SemanticsObject] nodes by calling
  /// [SemanticBehavior.update] and fixing parent-child relationships.
  ///
  /// After this phase is done, the owner enters the [postUpdate] phase.
  updating,

  /// Post-update callbacks are being called.
  ///
  /// At this point all nodes have been updated, the parent child hierarchy has
  /// been established, the DOM tree is in sync with the semantics tree, and
  /// [SemanticBehavior.dispose] has been called on removed nodes.
  ///
  /// After this phase is done, the owner switches back to [idle].
  postUpdate,
}

/// The semantics system of the Web Engine.
///
/// Maintains global properties and behaviors of semantics in the engine, such
/// as whether semantics is currently enabled or disabled.
class EngineSemantics {
  EngineSemantics._();

  /// The singleton instance that manages semantics.
  static EngineSemantics get instance {
    return _instance ??= EngineSemantics._();
  }

  static EngineSemantics? _instance;

  /// The tag name for the accessibility announcements host.
  static const String announcementsHostTagName = 'flt-announcement-host';

  /// Implements verbal accessibility announcements.
  final AccessibilityAnnouncements accessibilityAnnouncements = AccessibilityAnnouncements(
    hostElement: _initializeAccessibilityAnnouncementHost(),
  );

  static DomElement _initializeAccessibilityAnnouncementHost() {
    final DomElement host = createDomElement(announcementsHostTagName);
    domDocument.body!.append(host);
    return host;
  }

  /// Disables semantics and uninitializes the singleton [instance].
  ///
  /// Instances of [EngineSemanticsOwner] are no longer valid after calling this
  /// method. Using them will lead to undefined behavior. This method is only
  /// meant to be used for testing.
  static void debugResetSemantics() {
    if (_instance == null) {
      return;
    }
    _instance!.semanticsEnabled = false;
    _instance = null;
  }

  /// Whether the user has requested that [updateSemantics] be called when the
  /// semantic contents of window changes.
  ///
  /// The [ui.PlatformDispatcher.onSemanticsEnabledChanged] callback is called
  /// whenever this value changes.
  ///
  /// This is separate from accessibility [mode], which controls how gestures
  /// are interpreted when this value is true.
  bool get semanticsEnabled => _semanticsEnabled;
  bool _semanticsEnabled = false;
  set semanticsEnabled(bool value) {
    if (value == _semanticsEnabled) {
      return;
    }
    final original =
        EnginePlatformDispatcher.instance.configuration.accessibilityFeatures
            as EngineAccessibilityFeatures;
    final PlatformConfiguration newConfiguration = EnginePlatformDispatcher.instance.configuration
        .copyWith(accessibilityFeatures: original.copyWith(accessibleNavigation: value));
    EnginePlatformDispatcher.instance.configuration = newConfiguration;
    EnginePlatformDispatcher.instance.invokeOnAccessibilityFeaturesChanged();

    _semanticsEnabled = value;

    if (!_semanticsEnabled) {
      // Do not process browser events at all when semantics is explicitly
      // disabled. All gestures are handled by the framework-level gesture
      // recognizers from pointer events.
      if (_gestureMode != GestureMode.pointerEvents) {
        _gestureMode = GestureMode.pointerEvents;
        _notifyGestureModeListeners();
      }
      for (final EngineFlutterView view in EnginePlatformDispatcher.instance.views) {
        view.semantics.reset();
      }
      _gestureModeClock?.datetime = null;
    }
    EnginePlatformDispatcher.instance.updateSemanticsEnabled(_semanticsEnabled);
  }

  /// Prepares the semantics system for a semantic tree update.
  ///
  /// This method must be called prior to updating the semantics inside any
  /// individual view.
  ///
  /// Automatically enables semantics in a production setting. In Flutter test
  /// environment keeps engine semantics turned off due to tests frequently
  /// sending inconsistent semantics updates.
  ///
  /// The caller is expected to check if [semanticsEnabled] is true prior to
  /// actually updating the semantic DOM.
  void didReceiveSemanticsUpdate() {
    if (!_semanticsEnabled) {
      if (ui_web.TestEnvironment.instance.keepSemanticsDisabledOnUpdate) {
        // Running Flutter widget tests in a fake environment. Don't enable
        // engine semantics. Test semantics trees violate invariants in ways
        // production implementation isn't built to handle. For example, tests
        // routinely reset semantics node IDs, which is messing up the update
        // process.
        return;
      } else {
        // Running a real app. Auto-enable engine semantics.
        semanticsHelper.retirePlaceholders(); // placeholder no longer needed
        semanticsEnabled = true;
      }
    }
  }

  TimestampFunction _now = () => DateTime.now();

  void debugOverrideTimestampFunction(TimestampFunction value) {
    _now = value;
  }

  void debugResetTimestampFunction() {
    _now = () => DateTime.now();
  }

  final SemanticsHelper semanticsHelper = SemanticsHelper();

  /// Controls how pointer events and browser-detected gestures are treated by
  /// the Web Engine.
  ///
  /// The default mode is [AccessibilityMode.unknown].
  AccessibilityMode mode = AccessibilityMode.unknown;

  /// Currently used [GestureMode].
  ///
  /// This value changes automatically depending on the incoming input events.
  /// Functionality that implements different strategies depending on this mode
  /// would use [addGestureModeListener] and [removeGestureModeListener] to get
  /// notifications about when the value of this field changes.
  GestureMode get gestureMode => _gestureMode;
  GestureMode _gestureMode = GestureMode.browserGestures;

  /// Resets [gestureMode] back to its original value [GestureMode.browserGestures].
  ///
  /// This is intended to be used in tests only.
  @visibleForTesting
  void debugResetGestureMode() {
    _gestureModeClock?.datetime = null;
    _gestureMode = GestureMode.browserGestures;
  }

  AlarmClock? _gestureModeClock;

  AlarmClock? _getGestureModeClock() {
    if (_gestureModeClock == null) {
      _gestureModeClock = AlarmClock(_now);
      _gestureModeClock!.callback = () {
        if (_gestureMode == GestureMode.browserGestures) {
          return;
        }

        _gestureMode = GestureMode.browserGestures;
        _notifyGestureModeListeners();
      };
    }
    return _gestureModeClock;
  }

  /// Disables browser gestures temporarily because pointer events were detected.
  ///
  /// This is used to deduplicate gestures detected by Flutter and gestures
  /// detected by the browser. Flutter-detected gestures have higher precedence.
  void _temporarilyDisableBrowserGestureMode() {
    const kDebounceThreshold = Duration(milliseconds: 500);
    _getGestureModeClock()!.datetime = _now().add(kDebounceThreshold);
    if (_gestureMode != GestureMode.pointerEvents) {
      _gestureMode = GestureMode.pointerEvents;
      _notifyGestureModeListeners();
    }
  }

  /// Receives DOM events from the pointer event system to correlate with the
  /// semantics events.
  ///
  /// Returns true if the event should be forwarded to the framework.
  ///
  /// The browser sends us both raw pointer events and gestures from
  /// [SemanticsObject.element]s. There could be three possibilities:
  ///
  /// 1. Assistive technology is enabled and Flutter knows that it is.
  /// 2. Assistive technology is disabled and Flutter knows that it isn't.
  /// 3. Flutter does not know whether an assistive technology is enabled.
  ///
  /// If [autoEnableOnTap] was called, this will automatically enable semantics
  /// if the user requests it.
  ///
  /// In the first case ignore raw pointer events and only interpret
  /// high-level gestures, e.g. "click".
  ///
  /// In the second case ignore high-level gestures and interpret the raw
  /// pointer events directly.
  ///
  /// Finally, in a mode when Flutter does not know if an assistive technology
  /// is enabled or not do a best-effort estimate which to respond to, raw
  /// pointer or high-level gestures. Avoid doing both because that will
  /// result in double-firing of event listeners, such as `onTap` on a button.
  /// The approach is to measure the distance between the last pointer
  /// event and a gesture event. If a gesture is receive "soon" after the last
  /// received pointer event (determined by a heuristic), it is debounced as it
  /// is likely that the gesture detected from the pointer even will do the
  /// right thing. However, if a standalone gesture is received, map it onto a
  /// [ui.SemanticsAction] to be processed by the framework.
  bool receiveGlobalEvent(DomEvent event) {
    // For pointer event reference see:
    //
    // https://developer.mozilla.org/en-US/docs/Web/API/Pointer_events
    const pointerEventTypes = <String>[
      'pointerdown',
      'pointermove',
      'pointerleave',
      'pointerup',
      'pointercancel',
      'touchstart',
      'touchend',
      'touchmove',
      'touchcancel',
      'mousedown',
      'mousemove',
      'mouseleave',
      'mouseup',

      // The wheel event disables browser gestures to allow the framework handle
      // the scrolling. Doing otherwise would cause [SemanticScrollable] to send
      // [SemanticsAction.scrollUp/Down] to the framework leading to scroll
      // position jerks. See https://github.com/flutter/flutter/issues/159358.
      'wheel',
    ];

    if (pointerEventTypes.contains(event.type)) {
      _temporarilyDisableBrowserGestureMode();
    }

    return semanticsHelper.shouldEnableSemantics(event);
  }

  /// Callbacks called when the [GestureMode] changes.
  ///
  /// Callbacks are called synchronously. HTML DOM updates made in a callback
  /// take effect in the current animation frame and/or the current message loop
  /// event.
  final List<GestureModeCallback> _gestureModeListeners = <GestureModeCallback>[];

  /// Calls the [callback] every time the current [GestureMode] changes.
  ///
  /// The callback is called synchronously. HTML DOM updates made in the
  /// callback take effect in the current animation frame and/or the current
  /// message loop event.
  void addGestureModeListener(GestureModeCallback callback) {
    _gestureModeListeners.add(callback);
  }

  /// Stops calling the [callback] when the [GestureMode] changes.
  ///
  /// The passed [callback] must be the exact same object as the one passed to
  /// [addGestureModeListener].
  void removeGestureModeListener(GestureModeCallback callback) {
    assert(_gestureModeListeners.contains(callback));
    _gestureModeListeners.remove(callback);
  }

  void _notifyGestureModeListeners() {
    for (var i = 0; i < _gestureModeListeners.length; i++) {
      _gestureModeListeners[i](_gestureMode);
    }
  }

  /// Whether a gesture event of type [eventType] should be accepted as a
  /// semantic action.
  ///
  /// If [mode] is [AccessibilityMode.known] the gesture is always accepted if
  /// [semanticsEnabled] is `true`, and it is always rejected if
  /// [semanticsEnabled] is `false`.
  ///
  /// If [mode] is [AccessibilityMode.unknown] the gesture is accepted if it is
  /// not accompanied by pointer events. In the presence of pointer events,
  /// delegate to Flutter's gesture detection system to produce gestures.
  bool shouldAcceptBrowserGesture(String eventType) {
    if (mode == AccessibilityMode.known) {
      // Do not ignore accessibility gestures in known mode, unless semantics
      // is explicitly disabled.
      return semanticsEnabled;
    }

    const pointerDebouncedGestures = <String>['click', 'scroll'];

    if (pointerDebouncedGestures.contains(eventType)) {
      return _gestureMode == GestureMode.browserGestures;
    }

    return false;
  }
}

/// The top-level service that manages everything semantics-related.
class EngineSemanticsOwner {
  EngineSemanticsOwner(this.viewId, this.semanticsHost) {
    registerHotRestartListener(() {
      _rootSemanticsElement?.remove();
    });
  }

  /// The ID of the Flutter View that this semantics owner belongs to.
  final int viewId;

  /// The permanent element in the view's DOM structure that hosts the semantics
  /// tree.
  ///
  /// The only child of this element is the [rootSemanticsElement]. Unlike the
  /// root element, this element is never replaced. It is always part of the
  /// DOM structure of the respective [FlutterView].
  // TODO(yjbanov): rename to hostElement
  final DomElement semanticsHost;

  /// The DOM element corresponding to the root semantics node in the semantics
  /// tree.
  ///
  /// This element is the direct child of the [semanticsHost] and it is
  /// replaceable.
  // TODO(yjbanov): rename to rootElement
  DomElement? get rootSemanticsElement => _rootSemanticsElement;
  DomElement? _rootSemanticsElement;

  /// The current update phase of this semantics owner.
  SemanticsUpdatePhase get phase => _phase;
  SemanticsUpdatePhase _phase = SemanticsUpdatePhase.idle;

  /// The current semantics tree.
  Map<int, SemanticsObject> get semanticsTree => _semanticsTree;
  final Map<int, SemanticsObject> _semanticsTree = <int, SemanticsObject>{};
  final Map<String, int> identifiersToIds = <String, int>{};

  /// Map [SemanticsObject.id] to parent [SemanticsObject] it was attached to
  /// this frame.
  Map<int, SemanticsObject> _attachments = <int, SemanticsObject>{};

  /// Declares that the [child] must be attached to the [parent].
  ///
  /// Attachments take precedence over detachments (see [_detachObject]). This
  /// allows the same node to be detached from one parent in the tree and
  /// reattached to another parent.
  void _attachObject({required SemanticsObject parent, required SemanticsObject child}) {
    child._parent = parent;
    _attachments[child.id] = parent;
  }

  /// List of objects that were detached this frame.
  ///
  /// The objects in this list will be detached permanently unless they are
  /// reattached via the [_attachObject] method.
  List<SemanticsObject> _detachments = <SemanticsObject>[];

  /// Declares that the [SemanticsObject] with the given [id] was detached from
  /// its current parent object.
  ///
  /// The object will be detached permanently unless it is reattached via the
  /// [_attachObject] method.
  void _detachObject(int id) {
    final SemanticsObject? object = _semanticsTree[id];
    assert(object != null);
    if (object != null) {
      _detachments.add(object);
    }
  }

  /// Callbacks called after all objects in the tree have their properties
  /// populated and their sizes and locations computed.
  ///
  /// This list is reset to empty after all callbacks are called.
  List<ui.VoidCallback> _oneTimePostUpdateCallbacks = <ui.VoidCallback>[];

  /// Schedules a one-time callback to be called after all objects in the tree
  /// have their properties populated and their sizes and locations computed.
  void addOneTimePostUpdateCallback(ui.VoidCallback callback) {
    _oneTimePostUpdateCallbacks.add(callback);
  }

  /// Reconciles [_attachments] and [_detachments], and after that calls all
  /// the one-time callbacks scheduled via the [addOneTimePostUpdateCallback]
  /// method.
  void _finalizeTree() {
    // Collect all nodes that need to be permanently removed, i.e. nodes that
    // were detached from their parent, but not reattached to another parent.
    final removals = <SemanticsObject>{};
    for (final SemanticsObject detachmentRoot in _detachments) {
      // A detached node may or may not have some of its descendants reattached
      // elsewhere. Walk the descendant tree and find all descendants that were
      // *NOT* reattached to a parent. Those descendants need to be removed.
      detachmentRoot._visitDepthFirstInTraversalOrderCanSkipSubtree((SemanticsObject node) {
        final SemanticsObject? parent = _attachments[node.id];
        if (parent == null) {
          // Was not reparented and is removed permanently from the tree.
          removals.add(node);
          // Keep searching the subtree.
          return true;
        } else {
          assert(node._parent == parent);
          assert(node.element.parentNode == parent.element);
          // Skip this subtree here because if this node is reparented, the subtree
          // is reparented with it. They won't be added to removal.
          return false;
        }
      });
    }

    for (final removal in removals) {
      _semanticsTree.remove(removal.id);
      removal.dispose();
    }

    _detachments = <SemanticsObject>[];
    _attachments = <int, SemanticsObject>{};

    _phase = SemanticsUpdatePhase.postUpdate;
    try {
      if (_oneTimePostUpdateCallbacks.isNotEmpty) {
        for (final ui.VoidCallback callback in _oneTimePostUpdateCallbacks) {
          callback();
        }
        _oneTimePostUpdateCallbacks = <ui.VoidCallback>[];
      }
    } finally {
      _phase = SemanticsUpdatePhase.idle;
    }
    _hasNodeRequestingFocus = false;
  }

  /// Returns the entire semantics tree for testing.
  ///
  /// Works only in debug mode.
  Map<int, SemanticsObject>? get debugSemanticsTree {
    Map<int, SemanticsObject>? result;
    assert(() {
      result = _semanticsTree;
      return true;
    }());
    return result;
  }

  /// The number of times [_forceElementRelayout] has run.
  ///
  /// This is intended to be used in tests only.
  @visibleForTesting
  int debugFocusedElementRelayoutCount = 0;

  /// Returns the [SemanticsObject] whose DOM element is [element] or contains
  /// it, or null if there is none.
  ///
  /// Some semantics roles focus an inner element (for example, a `<span>` or
  /// an `<input>`) rather than the node's own element, so this walks up the
  /// DOM ancestors looking for an element with a semantics node id.
  SemanticsObject? _semanticsObjectForElement(DomElement element) {
    DomElement? current = element;
    while (current != null) {
      final String id = current.id;
      if (id.startsWith(kFlutterSemanticNodePrefix)) {
        final int? semanticsId = int.tryParse(id.substring(kFlutterSemanticNodePrefix.length));
        if (semanticsId != null) {
          return _semanticsTree[semanticsId];
        }
      }
      current = current.parentElement;
    }
    return null;
  }

  /// Forces [element] to relayout so that the browser updates its
  /// accessibility bounds and notifies assistive technologies.
  ///
  /// This is done by briefly changing the element's width by one pixel,
  /// forcing a synchronous layout, and then restoring the original width,
  /// all within the same task. The intermediate width is never painted, but
  /// the layout passes mark the element's accessibility object dirty and
  /// produce a layout-complete accessibility event, which is what makes
  /// VoiceOver on macOS re-read the focused element's position. See
  /// [_globalTranslationOffset] and
  /// https://github.com/flutter/flutter/issues/198139.
  void _forceElementRelayout(DomElement element) {
    switch (element.tagName) {
      case 'IFRAME':
      case 'OBJECT':
      case 'EMBED':
        // Don't perturb embedded content (e.g. platform views).
        return;
    }
    final double width = element.offsetWidth;
    if (width <= 0) {
      return;
    }
    final String previousWidth = element.style.width;
    element.style.width = '${width + 1}px';
    // Force a synchronous layout at the perturbed width. Reading
    // [DomElement.offsetWidth] flushes pending styles and layout.
    final double forcedLayoutWidth = element.offsetWidth;
    // The width may have been clamped (for example, by a max-width), in
    // which case it does not grow by the full pixel, but the synchronous
    // layout above still took place.
    assert(forcedLayoutWidth >= width);
    element.style.width = previousWidth;
    debugFocusedElementRelayoutCount += 1;
  }

  /// Looks up a [SemanticsObject] in the semantics tree by ID, or creates a new
  /// instance if it does not exist.
  SemanticsObject getOrCreateObject(int id) {
    SemanticsObject? object = _semanticsTree[id];
    if (object == null) {
      object = SemanticsObject(id, this);
      _semanticsTree[id] = object;
    }
    return object;
  }

  // Checks the consistency of the semantics node tree against the {ID: node}
  // map. The two must be in total agreement. Every node in the map must be
  // somewhere in the tree.
  (bool, String) _computeNodeMapConsistencyMessage() {
    final liveIds = <int, List<int>>{};

    final SemanticsObject? root = _semanticsTree[0];
    if (root != null) {
      root._debugVisitRenderedSemanticNodesDepthFirst((SemanticsObject child) {
        liveIds[child.id] = child._childrenInTraversalOrder?.toList() ?? const <int>[];
      });
    }

    final bool isConsistent = _semanticsTree.keys.every(liveIds.keys.contains);
    final heading = 'The semantics node map is ${isConsistent ? 'consistent' : 'inconsistent'}';
    final message = StringBuffer('$heading:\n');
    message.writeln('  Nodes in tree:');
    for (final MapEntry<int, List<int>> entry in liveIds.entries) {
      message.writeln('    ${entry.key}: ${entry.value}');
    }
    message.writeln('  Nodes in map: [${_semanticsTree.keys.join(', ')}]');

    return (isConsistent, message.toString());
  }

  /// Updates the semantics tree from data in the [uiUpdate].
  void updateSemantics(ui.SemanticsUpdate uiUpdate) {
    EngineSemantics.instance.didReceiveSemanticsUpdate();

    if (!EngineSemantics.instance.semanticsEnabled) {
      return;
    }

    // Snapshot the DOM-focused element and its global offset before applying
    // any updates, so that after the update we can tell whether the focused
    // element moved on screen (see the check after [_finalizeTree]).
    final DomElement? previouslyFocusedElement = domDocument.activeElement;
    final SemanticsObject? previouslyFocusedObject =
        previouslyFocusedElement != null && semanticsHost.contains(previouslyFocusedElement)
        ? _semanticsObjectForElement(previouslyFocusedElement)
        : null;
    final ui.Offset? previouslyFocusedOffset = previouslyFocusedObject?._globalTranslationOffset();

    (bool, String)? preUpdateNodeMapConsistency;
    assert(() {
      preUpdateNodeMapConsistency = _computeNodeMapConsistencyMessage();
      return true;
    }());

    _phase = SemanticsUpdatePhase.updating;
    final update = uiUpdate as SemanticsUpdate;

    // First, update each object's information about itself. This information is
    // later used to fix the parent-child and sibling relationships between
    // objects.
    final List<SemanticsNodeUpdate> nodeUpdates = update._nodeUpdates!;
    for (final nodeUpdate in nodeUpdates) {
      final SemanticsObject object = getOrCreateObject(nodeUpdate.id);
      object.updateSelf(nodeUpdate);
    }

    final nodesWithDirtyPositionsAndSizes = <SemanticsObject>{};
    // Second, fix the tree structure. This is moved out into its own loop,
    // because each object's own information must be updated first.
    for (final nodeUpdate in nodeUpdates) {
      final SemanticsObject object = _semanticsTree[nodeUpdate.id]!;
      object.updateChildren();

      if (object.isRectDirty ||
          object.isTransformDirty ||
          object.isScrollPositionDirty ||
          object.isChildrenInTraversalOrderDirty) {
        nodesWithDirtyPositionsAndSizes.add(object);

        object.recomputeChildrenAdjustment(nodesWithDirtyPositionsAndSizes);
      }

      object._dirtyFields = 0;
    }

    for (final node in nodesWithDirtyPositionsAndSizes) {
      node.recomputePositionAndSize();
    }

    final SemanticsObject root = _semanticsTree[0]!;
    if (_rootSemanticsElement == null) {
      _rootSemanticsElement = root.element;
      semanticsHost.append(root.element);
    }

    _finalizeTree();

    // If the element that had DOM focus before this update is still focused,
    // but its global offset changed, force it to relayout so that the browser
    // re-serializes its accessibility bounds and notifies assistive
    // technologies of the new position.
    //
    // Semantics elements are positioned with CSS transforms, which do not
    // dirty layout. When a container moves (for example, when a centered
    // dialog resizes), only the container's transform changes; descendant
    // transforms stay invariant because their parent adjustments cancel the
    // container's movement. Chrome on macOS does not fire a layout-complete
    // accessibility event for such transform-only changes, so VoiceOver
    // keeps its focus ring at the element's previous position until focus
    // moves away and back. See
    // https://github.com/flutter/flutter/issues/198139.
    if (previouslyFocusedElement != null &&
        previouslyFocusedObject != null &&
        domDocument.activeElement == previouslyFocusedElement &&
        identical(_semanticsTree[previouslyFocusedObject.id], previouslyFocusedObject) &&
        previouslyFocusedObject._globalTranslationOffset() != previouslyFocusedOffset) {
      _forceElementRelayout(previouslyFocusedElement);
    }

    assert(() {
      // Validate that the node map only contains live elements, i.e. descendants
      // of the root node. If a node is not reachable from the root, it should
      // have been removed from the map.
      final (bool isConsistent, String description) = _computeNodeMapConsistencyMessage();
      if (!isConsistent) {
        // Use StateError because AssertionError escapes line breaks, but this
        // error message is very detailed and it needs line breaks for
        // legibility.
        throw StateError('''
Semantics node map was inconsistent after update:

BEFORE: ${preUpdateNodeMapConsistency?.$2}

AFTER: $description
''');
      }

      // Validate that each node in the final tree is self-consistent.
      _semanticsTree.forEach((int? id, SemanticsObject object) {
        assert(id == object.id);

        // Dirty fields should be cleared after the tree has been finalized.
        assert(object._dirtyFields == 0);

        // Ensure child ID list is consistent with the parent-child
        // relationship of the semantics tree.
        if (object._childrenInTraversalOrder != null) {
          for (final int childId in object._childrenInTraversalOrder!) {
            final SemanticsObject? child = _semanticsTree[childId];
            if (child == null) {
              throw AssertionError('Child #$childId is missing in the tree.');
            }
            if (child._parent == null) {
              throw AssertionError(
                'Child #$childId of parent #${object.id} has null parent '
                'reference.',
              );
            }
            if (!identical(child._parent, object)) {
              throw AssertionError(
                'Parent #${object.id} has child #$childId. However, the '
                'child is attached to #${child._parent!.id}.',
              );
            }
          }
        }
      });

      // Validate that all updates were applied
      for (final update in nodeUpdates) {
        // Node was added to the tree.
        assert(_semanticsTree.containsKey(update.id));
      }

      // Verify that `update._nodeUpdates` has not changed.
      assert(identical(update._nodeUpdates, nodeUpdates));

      return true;
    }());
  }

  /// Removes the semantics tree for this view from the page and collects all
  /// resources.
  ///
  /// The object remains usable after this operation, but because the previous
  /// semantics tree is completely removed, partial updates will not succeed as
  /// they rely on the prior state of the tree. There is no distinction between
  /// a full update and partial update, so the failure may be cryptic.
  void reset() {
    final List<int> keys = _semanticsTree.keys.toList();
    final int len = keys.length;
    for (var i = 0; i < len; i++) {
      _detachObject(keys[i]);
    }
    _finalizeTree();
    _rootSemanticsElement?.remove();
    _rootSemanticsElement = null;
    _semanticsTree.clear();
    _attachments.clear();
    _detachments.clear();
    _phase = SemanticsUpdatePhase.idle;
    _oneTimePostUpdateCallbacks.clear();
  }

  /// True, if any semantics node requested focus explicitly during the latest
  /// semantics update.
  ///
  /// The default value is `false`, and it is reset back to `false` after the
  /// semantics update at the end of [updateSemantics].
  ///
  /// Since focus can only be taken by no more than one element, the engine
  /// should not request focus for multiple elements. This flag helps resolve
  /// that.
  bool get hasNodeRequestingFocus => _hasNodeRequestingFocus;
  bool _hasNodeRequestingFocus = false;

  /// Declares that a semantics node will explicitly request focus.
  ///
  /// This prevents others, [SemanticDialog] in particular, from requesting autofocus,
  /// as focus can only be taken by one element. Explicit focus has higher
  /// precedence than autofocus.
  void willRequestFocus() {
    _hasNodeRequestingFocus = true;
  }
}

/// Computes the [longest increasing subsequence](http://en.wikipedia.org/wiki/Longest_increasing_subsequence).
///
/// Returns list of indices (rather than values) into [list].
///
/// Complexity: n*log(n)
List<int> longestIncreasingSubsequence(List<int> list) {
  final int len = list.length;
  final predecessors = <int>[];
  final mins = <int>[0];
  var longest = 0;
  for (var i = 0; i < len; i++) {
    // Binary search for the largest positive `j ≤ longest`
    // such that `list[mins[j]] < list[i]`
    final int elem = list[i];
    var lo = 1;
    var hi = longest;
    while (lo <= hi) {
      final int mid = (lo + hi) ~/ 2;
      if (list[mins[mid]] < elem) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    // After searching, `lo` is 1 greater than the
    // length of the longest prefix of `list[i]`
    final expansionIndex = lo;
    // The predecessor of `list[i]` is the last index of
    // the subsequence of length `newLongest - 1`
    predecessors.add(mins[expansionIndex - 1]);
    if (expansionIndex >= mins.length) {
      mins.add(i);
    } else {
      mins[expansionIndex] = i;
    }
    if (expansionIndex > longest) {
      // Record the longest subsequence found so far.
      longest = expansionIndex;
    }
  }
  // Reconstruct the longest subsequence
  final seq = List<int>.filled(longest, 0);
  int k = mins[longest];
  for (int i = longest - 1; i >= 0; i--) {
    seq[i] = k;
    k = predecessors[k];
  }
  return seq;
}

/// States that a [ui.SemanticsNode] can have.
///
/// SemanticsNodes can be in three distinct states (enabled, disabled,
/// no opinion).
enum EnabledState {
  /// Flag [ui.SemanticsFlag.hasEnabledState] is not set.
  ///
  /// The node does not have enabled/disabled state.
  noOpinion,

  /// Flag [ui.SemanticsFlag.hasEnabledState] and [ui.SemanticsFlag.isEnabled]
  /// are set.
  ///
  /// The node is enabled.
  enabled,

  /// Flag [ui.SemanticsFlag.hasEnabledState] is set and
  /// [ui.SemanticsFlag.isEnabled] is not set.
  ///
  /// The node is disabled.
  disabled,
}
