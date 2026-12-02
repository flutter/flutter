// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class SemanticsDebuggerTestBinding extends AutomatedTestWidgetsFlutterBinding {
  static SemanticsDebuggerTestBinding? _instance;

  static SemanticsDebuggerTestBinding ensureInitialized() {
    return _instance ??= SemanticsDebuggerTestBinding();
  }

  final Map<String, ServiceExtensionCallback> extensions = .new();

  @override
  @protected
  void registerServiceExtension({
    required String name,
    required ServiceExtensionCallback callback,
  }) {
    extensions[name] = callback;
    super.registerServiceExtension(name: name, callback: callback);
  }
}

void main() {
  SemanticsDebuggerTestBinding.ensureInitialized();

  tearDown(() {
    WidgetsApp.showSemanticsDebuggerOverride = false;
  });

  testWidgets('showSemanticsDebugger service extension shows and hides the semantics debugger', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const TestWidgetsApp(home: Text('Home')));
    expect(find.byType(SemanticsDebugger), findsNothing);

    expect(await _showSemanticsDebugger(tester, true), <String, String>{'enabled': 'true'});
    expect(find.byType(SemanticsDebugger), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);

    expect(await _showSemanticsDebugger(tester, false), <String, String>{'enabled': 'false'});
    expect(find.byType(SemanticsDebugger), findsNothing);
    expect(find.text('Home'), findsOneWidget);
  });

  // The semantics debugger goes above the Navigator, which keeps its state
  // because it has a GlobalKey. A tool that toggles the debugger relies on
  // this, so that it does not reset what the user is looking at.
  testWidgets('showSemanticsDebugger service extension keeps the state of the routes', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      TestWidgetsApp(
        home: const Text('Home'),
        routes: <String, WidgetBuilder>{'/details': (BuildContext context) => const _Details()},
      ),
    );
    tester.state<NavigatorState>(find.byType(Navigator)).pushNamed('/details');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'Some text');
    _listPosition(tester).jumpTo(500.0);
    await tester.pump();

    for (final enabled in <bool>[true, false]) {
      await _showSemanticsDebugger(tester, enabled);
      expect(find.byType(SemanticsDebugger), enabled ? findsOneWidget : findsNothing);
      expect(find.text('Some text'), findsOneWidget);
      expect(_listPosition(tester).pixels, 500.0);
    }

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(find.byType(_Details), findsNothing);
    expect(find.text('Home'), findsOneWidget);
  });
}

/// Calls the `showSemanticsDebugger` service extension to show or hide the
/// semantics debugger, and returns what the extension returns.
Future<Map<String, dynamic>> _showSemanticsDebugger(WidgetTester tester, bool enabled) async {
  final binding = tester.binding as SemanticsDebuggerTestBinding;
  final Future<Map<String, dynamic>> result =
      binding.extensions[WidgetsServiceExtensions.showSemanticsDebugger.name]!(<String, String>{
        'enabled': '$enabled',
      });
  // The extension rebuilds the app, and returns at the end of that frame.
  await tester.pump();
  return result;
}

ScrollPosition _listPosition(WidgetTester tester) {
  return tester
      .state<ScrollableState>(
        find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)),
      )
      .position;
}

/// A page whose text and scroll position are lost if its state is.
class _Details extends StatefulWidget {
  const _Details();

  @override
  State<_Details> createState() => _DetailsState();
}

class _DetailsState extends State<_Details> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        EditableText(
          controller: _controller,
          focusNode: _focusNode,
          style: const TextStyle(),
          cursorColor: const Color(0xFF000000),
          backgroundCursorColor: const Color(0xFF000000),
        ),
        Expanded(
          child: ListView.builder(
            itemExtent: 50.0,
            itemCount: 100,
            itemBuilder: (BuildContext context, int index) => Text('Item $index'),
          ),
        ),
      ],
    );
  }
}
