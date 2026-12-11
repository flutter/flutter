// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records the texts that it has, and what it is told.
class _RecordingPlugin extends TextPlugin {
  final Set<TextDelegate> delegates = <TextDelegate>{};
  final List<String> log = <String>[];

  List<String> get texts =>
      delegates.map((TextDelegate delegate) => delegate.text).toList()..sort();

  @override
  void didAddText(TextDelegate delegate) {
    delegates.add(delegate);
    log.add('add:${delegate.text}');
  }

  @override
  void didRemoveText(TextDelegate delegate) {
    delegates.remove(delegate);
    log.add('remove:${delegate.text}');
  }
}

Widget _app(Widget child) {
  return Directionality(textDirection: TextDirection.ltr, child: child);
}

void main() {
  testWidgets('text in a route that is covered by an opaque route is not given to plugins', (
    WidgetTester tester,
  ) async {
    final plugin = _RecordingPlugin();
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _app(
        TextPluginScope(
          plugins: <TextPlugin>[plugin],
          child: Navigator(
            key: navigatorKey,
            onGenerateRoute: (RouteSettings settings) => PageRouteBuilder<void>(
              pageBuilder: (BuildContext context, Animation<double> a, Animation<double> b) =>
                  const Text('First page'),
            ),
          ),
        ),
      ),
    );
    expect(plugin.texts, <String>['First page']);

    navigatorKey.currentState!.push(
      PageRouteBuilder<void>(
        pageBuilder: (BuildContext context, Animation<double> a, Animation<double> b) =>
            const Text('Second page'),
      ),
    );
    await tester.pumpAndSettle();
    // The first page is still mounted, and the plugin does not have it.
    expect(find.text('First page', skipOffstage: false), findsOneWidget);
    expect(plugin.texts, <String>['Second page']);
    expect(plugin.log, contains('remove:First page'));

    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(plugin.texts, <String>['First page']);
  });

  testWidgets('Visibility.of is false in an overlay entry below an opaque entry', (
    WidgetTester tester,
  ) async {
    bool? lowerIsVisible;
    final lower = OverlayEntry(
      maintainState: true,
      builder: (BuildContext context) {
        lowerIsVisible = Visibility.of(context);
        return const SizedBox();
      },
    );
    final upper = OverlayEntry(opaque: true, builder: (BuildContext context) => const SizedBox());
    addTearDown(() {
      lower
        ..remove()
        ..dispose();
      upper.dispose();
    });
    await tester.pumpWidget(_app(Overlay(initialEntries: <OverlayEntry>[lower])));
    expect(lowerIsVisible, isTrue);

    tester.state<OverlayState>(find.byType(Overlay)).insert(upper);
    await tester.pump();
    expect(lowerIsVisible, isFalse);

    upper.remove();
    await tester.pump();
    expect(lowerIsVisible, isTrue);
  });

  testWidgets('text that Visibility.of says is hidden is not given to plugins', (
    WidgetTester tester,
  ) async {
    final plugin = _RecordingPlugin();
    Widget build({required int tab, required bool visible}) {
      return _app(
        TextPluginScope(
          plugins: <TextPlugin>[plugin],
          child: Column(
            children: <Widget>[
              const Text('always'),
              IndexedStack(index: tab, children: const <Widget>[Text('tab 0'), Text('tab 1')]),
              Visibility(visible: visible, maintainState: true, child: const Text('maintained')),
            ],
          ),
        ),
      );
    }

    await tester.pumpWidget(build(tab: 0, visible: true));
    expect(plugin.texts, <String>['always', 'maintained', 'tab 0']);

    // The hidden text stays mounted. The plugin is told that it is gone.
    await tester.pumpWidget(build(tab: 1, visible: false));
    expect(find.text('tab 0', skipOffstage: false), findsOneWidget);
    expect(find.text('maintained', skipOffstage: false), findsOneWidget);
    expect(plugin.texts, <String>['always', 'tab 1']);

    await tester.pumpWidget(build(tab: 0, visible: true));
    expect(plugin.texts, <String>['always', 'maintained', 'tab 0']);
  });

  testWidgets('a scope below the widget that hides does not give its text either', (
    WidgetTester tester,
  ) async {
    final plugin = _RecordingPlugin();
    await tester.pumpWidget(
      _app(
        IndexedStack(
          children: <Widget>[
            const Text('shown'),
            TextPluginScope(plugins: <TextPlugin>[plugin], child: const Text('hidden tab')),
          ],
        ),
      ),
    );
    expect(plugin.texts, isEmpty);
  });

  testWidgets('the child of a bare Offstage is still given to plugins', (
    WidgetTester tester,
  ) async {
    final plugin = _RecordingPlugin();
    await tester.pumpWidget(
      _app(
        TextPluginScope(
          plugins: <TextPlugin>[plugin],
          child: const Column(
            children: <Widget>[
              Text('visible'),
              Offstage(child: Text('offstage')),
            ],
          ),
        ),
      ),
    );
    // Offstage does not say that its child is hidden (Visibility.of).
    expect(plugin.texts, <String>['offstage', 'visible']);
  });
}
