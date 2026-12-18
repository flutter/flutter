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
///
/// ## When the result changes
///
/// A search action is a change of [query] or of [caseSensitive], or a call of
/// [nextMatch] or [previousMatch]. Only a search action puts the matches
/// into document order, changes the active match, and notifies the
/// listeners. [matches], [matchCount], [activeMatch] and [activeMatchIndex]
/// are what the last search action found.
///
/// A text that appears, changes or goes away between two search actions is
/// searched right away, and its matches are highlighted in the frame in
/// which it is built. It does not change the result. A search bar that shows
/// "3 of 12" keeps showing that until the next search action, which counts
/// the matches again.
///
/// The highlight of the active match stays with its text between two search
/// actions. It follows the match when the characters of the text change. It
/// is gone when the text is gone or no longer has a match, and no other
/// match takes its place before the next search action. A text that comes
/// back, such as an item of a lazy list that is scrolled back into view, is
/// a new text, and its match does not have the highlight of the active one.
///
/// Call a search action from an event handler, such as the handler of a key
/// or of a button, and not while widgets are built. It notifies the
/// listeners, and the document order is known once a frame has been laid
/// out.
class SearchInPagePlugin extends TextPlugin with ChangeNotifier {
  /// Creates a plugin that searches for [query].
  ///
  /// A [query] that is given here is searched for in each text that appears,
  /// and its matches are highlighted. Until the first search action no match
  /// is active, and [matchCount] is 0.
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

  /// The style that is applied to a match that is not the active one.
  ///
  /// Only properties that do not change the layout of the text should be
  /// set, such as a background color or an underline.
  final TextStyle matchStyle;

  /// The style that is applied to the active match.
  final TextStyle activeMatchStyle;

  /// The text to search for. No text is matched if this is empty.
  ///
  /// Setting this is a search action. It searches every text again and makes
  /// the first match of the page the [activeMatch].
  String get query => _query;
  String _query;
  set query(String value) {
    if (_query == value) {
      return;
    }
    _query = value;
    _searchAllTexts(keepActiveMatch: false);
  }

  /// Whether a match has to have the same case as the [query].
  ///
  /// Setting this is a search action. It searches every text again. The
  /// active match stays where it is if it is still a match. Otherwise the
  /// first match of the page becomes the [activeMatch].
  bool get caseSensitive => _caseSensitive;
  bool _caseSensitive;
  set caseSensitive(bool value) {
    if (_caseSensitive == value) {
      return;
    }
    _caseSensitive = value;
    _searchAllTexts(keepActiveMatch: true);
  }

  // The texts that this plugin is given, and the matches of those that have
  // any. A text without a match is not in the map. The lifecycle callbacks
  // keep both up to date, and the highlights are built from them.
  final Set<TextDelegate> _delegates = <TextDelegate>{};
  final Map<TextDelegate, List<SearchMatch>> _matchesOf = <TextDelegate, List<SearchMatch>>{};

  // The match that has [activeMatchStyle]. A search action picks it. Between
  // two search actions it only follows its text, see [_recordMatches].
  SearchMatch? _highlightedMatch;

  // What the last search action found: the matches in document order, and
  // the index of the active one. Only a search action changes them.
  List<SearchMatch> _matches = const <SearchMatch>[];
  int _activeMatchIndex = -1;

  /// The matches that the last search action found, in document order.
  ///
  /// The order is that of [TextPlugin.sortInDocumentOrder]. The list does
  /// not change when a text appears, changes or goes away, so a match in it
  /// can belong to a text that has changed or is gone since.
  List<SearchMatch> get matches => _matches;

  /// The number of [matches].
  int get matchCount => _matches.length;

  /// The match that the last search action made the active one, or null if
  /// it found no match.
  SearchMatch? get activeMatch => _activeMatchIndex == -1 ? null : _matches[_activeMatchIndex];

  /// The index of the [activeMatch] in [matches], or -1 if there is no
  /// active match.
  int get activeMatchIndex => _activeMatchIndex;

  /// Makes the match after the active one the [activeMatch], and scrolls it
  /// into view. After the last match comes the first one.
  ///
  /// This is a search action, so the matches are counted and put into
  /// document order again first. If there was no active match, the first
  /// match becomes the active one. If the text of the active match is gone
  /// or no longer has a match, the match that is now at the place that it
  /// had in [matches] becomes the active one.
  void nextMatch() => _moveActiveMatch(1);

  /// Makes the match before the active one the [activeMatch], and scrolls it
  /// into view. Before the first match comes the last one.
  ///
  /// This is a search action, so the matches are counted and put into
  /// document order again first. If there was no active match, the last
  /// match becomes the active one. If the text of the active match is gone
  /// or no longer has a match, the match before the place that it had in
  /// [matches] becomes the active one.
  void previousMatch() => _moveActiveMatch(-1);

  void _moveActiveMatch(int by) {
    assert(by == 1 || by == -1);
    final int oldIndex = _activeMatchIndex;
    _sortMatches();
    final int count = _matches.length;
    if (count == 0) {
      _setActiveMatch(-1);
      notifyListeners();
      return;
    }
    final SearchMatch? highlighted = _highlightedMatch;
    final int current = highlighted == null ? -1 : _matches.indexOf(highlighted);
    final int index;
    if (current != -1) {
      index = (current + by) % count;
    } else if (oldIndex == -1) {
      // There was no active match.
      index = by > 0 ? 0 : count - 1;
    } else if (by > 0) {
      // The text of the active match is gone or lost its match. The match
      // that is now at its place is the next one. After the last place comes
      // the first.
      index = oldIndex < count ? oldIndex : 0;
    } else {
      // The match before its place. Before the first place comes the last.
      index = oldIndex == 0 || oldIndex > count ? count - 1 : oldIndex - 1;
    }
    _setActiveMatch(index);
    scrollToActiveMatch();
    notifyListeners();
  }

  /// Scrolls the active match into view.
  ///
  /// This does nothing if there is no active match, or if the text of the
  /// active match is gone or no longer has a match.
  void scrollToActiveMatch({
    Duration duration = const Duration(milliseconds: 250),
    Curve curve = Curves.easeInOut,
  }) {
    final SearchMatch? highlighted = _highlightedMatch;
    highlighted?.delegate.ensureVisible(highlighted.range, duration: duration, curve: curve);
  }

  // Puts the matches of all texts into document order. This is the only
  // place that sorts, and only a search action calls it. A search action runs
  // in an event handler, between two frames, so every text has been laid out
  // and the order is known.
  void _sortMatches() {
    final List<TextDelegate> ordered = _matchesOf.keys.toList();
    TextPlugin.sortInDocumentOrder(ordered);
    _matches = List<SearchMatch>.unmodifiable(<SearchMatch>[
      for (final delegate in ordered) ..._matchesOf[delegate]!,
    ]);
  }

  // Makes the match at [index] of [_matches] the active one, or no match if
  // the index is -1, and asks for the attributes of the one or two texts
  // whose highlight changes with it.
  void _setActiveMatch(int index) {
    _activeMatchIndex = index;
    final SearchMatch? match = index == -1 ? null : _matches[index];
    final SearchMatch? previous = _highlightedMatch;
    if (previous == match) {
      return;
    }
    _highlightedMatch = match;
    previous?.delegate.markNeedsAttributes();
    if (match != null && match.delegate != previous?.delegate) {
      match.delegate.markNeedsAttributes();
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

  // Runs when the query or the case sensitivity changes, which is a search
  // action: every text is searched again, the matches are put into document
  // order, and the listeners are notified.
  void _searchAllTexts({required bool keepActiveMatch}) {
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
    _sortMatches();
    final SearchMatch? highlighted = _highlightedMatch;
    int index = keepActiveMatch && highlighted != null ? _matches.indexOf(highlighted) : -1;
    if (index == -1 && _matches.isNotEmpty) {
      index = 0;
    }
    _setActiveMatch(index);
    notifyListeners();
  }

  // Records the matches of one text. This runs from the lifecycle callbacks,
  // which run while widgets are built, so it only keeps the books. It does
  // not sort, it does not change what the last search action found, and it
  // does not notify the listeners. The attributes of this text are asked for
  // right after, so its highlights are right in this frame.
  void _recordMatches(TextDelegate delegate, List<SearchMatch> matches) {
    final List<SearchMatch> old = _matchesOf[delegate] ?? const <SearchMatch>[];
    if (matches.isEmpty) {
      _matchesOf.remove(delegate);
    } else {
      _matchesOf[delegate] = matches;
    }
    final SearchMatch? highlighted = _highlightedMatch;
    if (highlighted != null && highlighted.delegate == delegate && !matches.contains(highlighted)) {
      // The text of the active match changed, and the match is not where it
      // was. If the text still has matches, the highlight stays in this
      // text, which needs no document order. If it has none, or the text is
      // gone, no match has the highlight until the next search action.
      _highlightedMatch = matches.isEmpty
          ? null
          : matches[old.indexOf(highlighted).clamp(0, matches.length - 1)];
    }
  }

  @override
  void didAddText(TextDelegate delegate) {
    _delegates.add(delegate);
    _recordMatches(delegate, _search(delegate));
  }

  @override
  void didUpdateText(TextDelegate delegate) {
    _recordMatches(delegate, _search(delegate));
  }

  @override
  void didRemoveText(TextDelegate delegate) {
    _delegates.remove(delegate);
    _recordMatches(delegate, const <SearchMatch>[]);
  }

  @override
  List<TextAttribute> buildAttributes(TextDelegate delegate) {
    final List<SearchMatch>? matches = _matchesOf[delegate];
    if (matches == null) {
      return const <TextAttribute>[];
    }
    final SearchMatch? highlighted = _highlightedMatch;
    return <TextAttribute>[
      for (final match in matches)
        TextAttribute(
          range: match.range,
          style: match == highlighted ? activeMatchStyle : matchStyle,
        ),
    ];
  }
}
