// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'basic.dart';
/// @docImport 'editable_text.dart';
/// @docImport 'framework.dart';
/// @docImport 'text.dart';
library;

import 'package:flutter/animation.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'text_plugin.dart';

/// One occurrence of the query of a [SearchInPagePlugin] in a text.
@immutable
class SearchMatch {
  /// Creates a match of [range] in the text of [delegate].
  const SearchMatch({required this.delegate, required this.range});

  /// The text that has the match.
  final TextDelegate delegate;

  /// Where the match is, in [TextDelegate.text].
  final TextRange range;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is SearchMatch && other.delegate == delegate && other.range == range;
  }

  @override
  int get hashCode => Object.hash(delegate, range);

  @override
  String toString() => '${objectRuntimeType(this, 'SearchMatch')}($range in "${delegate.text}")';
}

/// A [TextPlugin] that finds a query in the text of a part of an app, which
/// is the logic of "find in page" (`Ctrl+F`).
///
/// The plugin highlights every match of [query] in the [Text], [RichText] and
/// [EditableText] widgets below the [TextPluginScope] that it is installed
/// in. One match is the [activeMatch], which has another highlight, and
/// [nextMatch] and [previousMatch] move it through the page in document order
/// and scroll it into view.
///
/// The plugin has no user interface. A search bar is ordinary widgets that
/// set [query] and [caseSensitive], call [nextMatch] and [previousMatch], and
/// listen to the plugin to show [matchCount] and [activeMatchIndex]. Put the
/// search bar outside of the scope, or inside a [TextPluginScope.none], so
/// that the plugin does not search the search bar.
///
/// The plugin is created once, for example in a [State], and disposed by
/// whoever created it.
///
/// ## What is searched
///
/// Each text is searched on its own, in its plain text. A match can cross the
/// spans of a text, and it cannot cross an inline widget or go from one text
/// to another. Only text that is mounted is searched: a lazy list only has
/// the items near the viewport.
class SearchInPagePlugin extends TextPlugin with ChangeNotifier {
  /// Creates a plugin that searches for [query].
  SearchInPagePlugin({
    String query = '',
    bool caseSensitive = false,
    this.matchStyle = const TextStyle(backgroundColor: Color(0x66FFEB3B)),
    this.activeMatchStyle = const TextStyle(backgroundColor: Color(0xCCFF9800)),
  }) : // The parameters are public names for private fields.
       // ignore: prefer_initializing_formals
       _query = query,
       // ignore: prefer_initializing_formals
       _caseSensitive = caseSensitive {
    if (kFlutterMemoryAllocationsEnabled) {
      ChangeNotifier.maybeDispatchObjectCreation(this);
    }
  }

  /// The style that is applied to a match that is not the [activeMatch].
  ///
  /// Only properties that do not change the layout of the text should be
  /// set, such as a background color or an underline.
  final TextStyle matchStyle;

  /// The style that is applied to the [activeMatch].
  final TextStyle activeMatchStyle;

  /// The text to search for. No text is matched if this is empty.
  ///
  /// Setting this searches every text again and makes the first match of the
  /// page the [activeMatch].
  String get query => _query;
  String _query;
  set query(String value) {
    if (_query == value) {
      return;
    }
    _query = value;
    _userChoseActiveMatch = false;
    _searchAllTexts();
  }

  /// Whether a match has to have the same case as the [query].
  bool get caseSensitive => _caseSensitive;
  bool _caseSensitive;
  set caseSensitive(bool value) {
    if (_caseSensitive == value) {
      return;
    }
    _caseSensitive = value;
    _searchAllTexts();
  }

  // The texts that this plugin is given, and the matches of those that have
  // any. A text without a match is not in the map.
  final Set<TextDelegate> _delegates = <TextDelegate>{};
  final Map<TextDelegate, List<SearchMatch>> _matchesOf = <TextDelegate, List<SearchMatch>>{};

  // The matches in document order. The order is not known while texts are
  // being built, so the list is made when it is asked for.
  List<SearchMatch> _orderedMatches = const <SearchMatch>[];
  bool _orderIsDirty = false;

  SearchMatch? _activeMatch;

  // Whether the user moved the active match. Until then, the active match is
  // the first match of the page, also when a text above it appears.
  bool _userChoseActiveMatch = false;

  bool _updateScheduled = false;
  bool _isDisposed = false;

  /// The matches in document order.
  ///
  /// The order is that of [TextPlugin.sortInDocumentOrder]. It is known once
  /// a frame has been laid out.
  List<SearchMatch> get matches {
    _ensureOrdered();
    return List<SearchMatch>.unmodifiable(_orderedMatches);
  }

  /// The number of matches.
  int get matchCount {
    var count = 0;
    for (final List<SearchMatch> matches in _matchesOf.values) {
      count += matches.length;
    }
    return count;
  }

  /// The match that [nextMatch] and [previousMatch] move, or null if there
  /// is no match.
  SearchMatch? get activeMatch => _activeMatch;

  /// The index of the [activeMatch] in [matches], or -1 if there is no match.
  int get activeMatchIndex {
    final SearchMatch? active = _activeMatch;
    if (active == null) {
      return -1;
    }
    _ensureOrdered();
    return _orderedMatches.indexOf(active);
  }

  /// Makes the match after the [activeMatch] the active one, and scrolls it
  /// into view. After the last match comes the first one.
  void nextMatch() => _moveActiveMatch(1);

  /// Makes the match before the [activeMatch] the active one, and scrolls it
  /// into view. Before the first match comes the last one.
  void previousMatch() => _moveActiveMatch(-1);

  void _moveActiveMatch(int by) {
    _ensureOrdered();
    if (_orderedMatches.isEmpty) {
      return;
    }
    final int index = (activeMatchIndex + by) % _orderedMatches.length;
    _userChoseActiveMatch = true;
    _setActiveMatch(_orderedMatches[index]);
    scrollToActiveMatch();
    notifyListeners();
  }

  /// Scrolls the [activeMatch] into view.
  void scrollToActiveMatch({
    Duration duration = const Duration(milliseconds: 250),
    Curve curve = Curves.easeInOut,
  }) {
    final SearchMatch? active = _activeMatch;
    active?.delegate.ensureVisible(active.range, duration: duration, curve: curve);
  }

  void _ensureOrdered() {
    if (!_orderIsDirty) {
      return;
    }
    _orderIsDirty = false;
    final List<TextDelegate> ordered = _matchesOf.keys.toList();
    TextPlugin.sortInDocumentOrder(ordered);
    _orderedMatches = <SearchMatch>[for (final delegate in ordered) ..._matchesOf[delegate]!];
  }

  // Changes the active match, and asks for the attributes of the one or two
  // texts whose highlight changes with it.
  void _setActiveMatch(SearchMatch? match) {
    final SearchMatch? previous = _activeMatch;
    if (previous == match) {
      return;
    }
    _activeMatch = match;
    previous?.delegate.markNeedsAttributes();
    if (match != null && match.delegate != previous?.delegate) {
      match.delegate.markNeedsAttributes();
    }
  }

  // Picks the active match when the matches changed. This needs the document
  // order, so it does not run while texts are being built.
  void _reconcileActiveMatch() {
    _ensureOrdered();
    if (_orderedMatches.isEmpty) {
      _userChoseActiveMatch = false;
      _setActiveMatch(null);
    } else if (!_userChoseActiveMatch || !_orderedMatches.contains(_activeMatch)) {
      _setActiveMatch(_orderedMatches.first);
    }
  }

  List<SearchMatch> _search(TextDelegate delegate) {
    if (_query.isEmpty) {
      return const <SearchMatch>[];
    }
    final String needle = _caseSensitive ? _query : _query.toLowerCase();
    final String haystack = _caseSensitive ? delegate.text : delegate.text.toLowerCase();
    final matches = <SearchMatch>[];
    var start = 0;
    while (true) {
      final int index = haystack.indexOf(needle, start);
      if (index == -1) {
        break;
      }
      matches.add(
        SearchMatch(
          delegate: delegate,
          range: TextRange(start: index, end: index + needle.length),
        ),
      );
      start = index + needle.length;
    }
    return matches;
  }

  // Runs when the query changes. That is outside of a frame, so the order of
  // the texts is known and the active match is picked right away.
  void _searchAllTexts() {
    for (final TextDelegate delegate in _delegates) {
      final List<SearchMatch> old = _matchesOf[delegate] ?? const <SearchMatch>[];
      final List<SearchMatch> matches = _search(delegate);
      if (matches.isEmpty) {
        _matchesOf.remove(delegate);
      } else {
        _matchesOf[delegate] = matches;
      }
      if (!listEquals(old, matches)) {
        delegate.markNeedsAttributes();
      }
    }
    _orderIsDirty = true;
    _reconcileActiveMatch();
    notifyListeners();
  }

  // Records the matches of one text. This runs from the lifecycle callbacks,
  // which can run while widgets are being built. The attributes of this text
  // are asked for right after, so nothing is invalidated here. What needs the
  // document order, and the notification of the listeners, wait for the end
  // of the frame.
  void _setMatches(TextDelegate delegate, List<SearchMatch> matches) {
    final List<SearchMatch> old = _matchesOf[delegate] ?? const <SearchMatch>[];
    if (listEquals(old, matches)) {
      return;
    }
    if (matches.isEmpty) {
      _matchesOf.remove(delegate);
    } else {
      _matchesOf[delegate] = matches;
    }
    _orderIsDirty = true;

    final SearchMatch? active = _activeMatch;
    if (active != null && active.delegate == delegate && !matches.contains(active)) {
      // The text of the active match changed, and the match is not where it
      // was. If the text still has matches, the active match stays in this
      // text. That needs no document order, so it is decided here, and the
      // attributes that are built right after are right in this frame.
      _activeMatch = matches.isEmpty
          ? null
          : matches[old.indexOf(active).clamp(0, matches.length - 1)];
    }
    _scheduleUpdate();
  }

  // Picks the active match and notifies the listeners: now if no frame is
  // being produced, and at the end of the frame otherwise. A listener that
  // rebuilds a widget must not run while widgets are being built.
  void _scheduleUpdate() {
    if (_updateScheduled) {
      return;
    }
    void update() {
      _updateScheduled = false;
      if (_isDisposed) {
        return;
      }
      _reconcileActiveMatch();
      notifyListeners();
    }

    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _updateScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback(
        (Duration timeStamp) => update(),
        debugLabel: 'SearchInPagePlugin.update',
      );
    } else {
      update();
    }
  }

  @override
  void didAddText(TextDelegate delegate) {
    _delegates.add(delegate);
    _setMatches(delegate, _search(delegate));
  }

  @override
  void didUpdateText(TextDelegate delegate) {
    _setMatches(delegate, _search(delegate));
  }

  @override
  void didRemoveText(TextDelegate delegate) {
    _delegates.remove(delegate);
    _setMatches(delegate, const <SearchMatch>[]);
  }

  @override
  List<TextAttribute> buildAttributes(TextDelegate delegate) {
    final List<SearchMatch>? matches = _matchesOf[delegate];
    if (matches == null) {
      return const <TextAttribute>[];
    }
    final SearchMatch? active = _activeMatch;
    return <TextAttribute>[
      for (final match in matches)
        TextAttribute(range: match.range, style: match == active ? activeMatchStyle : matchStyle),
    ];
  }

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}
