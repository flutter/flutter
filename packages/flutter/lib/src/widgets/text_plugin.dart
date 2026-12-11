// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'basic.dart';
/// @docImport 'text.dart';
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import 'framework.dart';
import 'indexed_stack.dart';

export 'package:flutter/rendering.dart' show TextDelegate, TextPlugin;

/// Installs [TextPlugin]s for the text in a part of the widget tree.
///
/// Every [Text] and [RichText] below a scope is given the plugins of the
/// scope. A plugin is told about each of these texts
/// ([TextPlugin.didAddText]), reads its plain text, and returns the
/// attributes that it wants applied to ranges of it
/// ([TextPlugin.buildAttributes]).
///
/// {@tool dartpad}
/// This example installs a plugin that underlines every occurrence of a word
/// in the [Text] widgets below the scope. The widgets themselves are ordinary
/// [Text] widgets.
///
/// ** See code in examples/api/lib/widgets/text_plugin/text_plugin_scope.0.dart **
/// {@end-tool}
///
/// ## Nested scopes
///
/// A scope adds its [plugins] to those of the enclosing scopes. The plugins
/// of a text are ordered as they are installed: those of the outermost scope
/// first, and within a scope in the order of its list. Where two plugins
/// attribute the same range of a text, the later one wins for a style
/// property that both set.
///
/// A text has at most one plugin of a type ([Object.runtimeType]). A plugin of
/// an inner scope replaces a plugin of the same type from an outer scope, for
/// the texts below the inner scope. It is ordered where the inner scope
/// installs it.
///
/// [TextPluginScope.exclude] removes the plugins of some types for a part of
/// the tree, and [TextPluginScope.none] removes all of them. Use
/// [TextPluginScope.none] around text that a plugin should not see or change,
/// such as a toolbar, or the search field of a plugin that searches.
///
/// ## Text that is not visible
///
/// A text that is mounted but marked as not visible is not given to any
/// plugin. A text is not visible when [Visibility.of] is false for it: below
/// a hidden [Visibility], in a child of an [IndexedStack] that is not shown,
/// and in a route that is covered by an opaque route. A plugin gets
/// [TextPlugin.didRemoveText] when the text is hidden and
/// [TextPlugin.didAddText] when it is shown again.
///
/// ## Who owns a plugin
///
/// A scope does not create or dispose its plugins. A plugin that has state is
/// created once, for example in a [State], and not in a `build` method: a new
/// plugin instance removes every text from the old instance and adds it to
/// the new one.
///
/// See also:
///
///  * [TextPlugin], the interface of a plugin.
///  * [TextDelegate], which stands for one text towards one plugin.
///  * [RichText.textPlugins], which gives one text its plugins directly.
class TextPluginScope extends StatelessWidget {
  /// Creates a scope that adds [plugins] to the plugins of the enclosing
  /// scopes, for the text in [child].
  const TextPluginScope({super.key, required List<TextPlugin> this.plugins, required this.child})
    : types = null,
      _removesAll = false;

  /// Creates a scope that removes the plugins of the given [types] from the
  /// plugins of the enclosing scopes, for the text in [child].
  ///
  /// A plugin is removed if its [Object.runtimeType] is equal to one of the
  /// [types]. A plugin whose type is a subclass of one of them is not
  /// removed.
  const TextPluginScope.exclude({super.key, required Set<Type> this.types, required this.child})
    : plugins = null,
      _removesAll = false;

  /// Creates a scope that removes every plugin of the enclosing scopes, for
  /// the text in [child].
  const TextPluginScope.none({super.key, required this.child})
    : plugins = null,
      types = null,
      _removesAll = true;

  /// The plugins that this scope adds, in the order in which their attributes
  /// are applied.
  ///
  /// Null for a scope that was created with [TextPluginScope.exclude] or
  /// [TextPluginScope.none].
  final List<TextPlugin>? plugins;

  /// The types of the plugins that this scope removes.
  ///
  /// Null unless this scope was created with [TextPluginScope.exclude].
  final Set<Type>? types;

  final bool _removesAll;

  /// The widget below this widget in the tree.
  ///
  /// {@macro flutter.widgets.ProxyWidget.child}
  final Widget child;

  /// The plugins that a text at [context] is given, in the order in which
  /// their attributes are applied, or null if there are none.
  ///
  /// The [context] is rebuilt when the plugins change.
  ///
  /// Also returns null if [context] is not visible ([Visibility.of]): a text
  /// that is mounted but hidden is not given to plugins. That is the case
  /// below a hidden [Visibility], in a child of an [IndexedStack] that is not
  /// shown, and in a route that is covered by an opaque route.
  static List<TextPlugin>? maybeOf(BuildContext context) {
    final _TextPluginScopeMarker? marker = context
        .dependOnInheritedWidgetOfExactType<_TextPluginScopeMarker>();
    if (marker == null || marker.plugins.isEmpty) {
      return null;
    }
    // Asked only when there are plugins, so a text outside of any scope does
    // not depend on the visibility of its ancestors.
    if (!Visibility.of(context)) {
      return null;
    }
    return marker.plugins;
  }

  @override
  Widget build(BuildContext context) {
    if (_removesAll) {
      return _TextPluginScopeMarker(plugins: const <TextPlugin>[], child: child);
    }
    final _TextPluginScopeMarker? ancestor = context
        .dependOnInheritedWidgetOfExactType<_TextPluginScopeMarker>();
    // A map keeps the order in which its keys were added, which is the order
    // in which the plugins are applied.
    final byType = <Type, TextPlugin>{};
    if (ancestor != null) {
      for (final TextPlugin plugin in ancestor.plugins) {
        if (!(types?.contains(plugin.runtimeType) ?? false)) {
          byType[plugin.runtimeType] = plugin;
        }
      }
    }
    for (final TextPlugin plugin in plugins ?? const <TextPlugin>[]) {
      // Removed first, so that a plugin that replaces one of the same type
      // from an outer scope is ordered where this scope installs it.
      byType.remove(plugin.runtimeType);
      byType[plugin.runtimeType] = plugin;
    }
    return _TextPluginScopeMarker(
      plugins: List<TextPlugin>.unmodifiable(byType.values),
      child: child,
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(IterableProperty<TextPlugin>('plugins', plugins, defaultValue: null));
    properties.add(IterableProperty<Type>('types', types, defaultValue: null));
    properties.add(FlagProperty('removesAll', value: _removesAll, ifTrue: 'removes all plugins'));
  }
}

// Carries the plugins of the enclosing scopes, in the order in which they are
// applied, with at most one plugin of a type.
class _TextPluginScopeMarker extends InheritedWidget {
  const _TextPluginScopeMarker({required this.plugins, required super.child});

  final List<TextPlugin> plugins;

  @override
  bool updateShouldNotify(_TextPluginScopeMarker oldWidget) {
    return !listEquals(plugins, oldWidget.plugins);
  }
}
