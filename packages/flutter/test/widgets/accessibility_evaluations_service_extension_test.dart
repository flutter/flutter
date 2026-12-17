// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class AccessibilityEvaluationTestBinding extends AutomatedTestWidgetsFlutterBinding {
  static AccessibilityEvaluationTestBinding? _instance;

  static AccessibilityEvaluationTestBinding ensureInitialized() {
    return _instance ??= AccessibilityEvaluationTestBinding();
  }

  final Map<String, ServiceExtensionCallback> extensions = {};

  @override
  @protected
  void registerServiceExtension({
    required String name,
    required ServiceExtensionCallback callback,
  }) {
    extensions[name] = callback;
    super.registerServiceExtension(name: name, callback: callback);
  }

  Future<Map<String, Object?>> testExtension(String name, Map<String, String> arguments) async {
    if (!extensions.containsKey(name)) {
      throw StateError('Extension $name not found');
    }
    return (await extensions[name]!(arguments)).cast<String, Object?>();
  }
}

void main() {
  AccessibilityEvaluationTestBinding.ensureInitialized();

  testWidgets(
    'accessibilityEvaluations service extension returns violations for MinimumTapTargetEvaluation',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();

      // Pump a widget with a small tap target
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox.square(
              dimension: 40.0,
              child: Semantics(label: 'small button', onTap: () {}),
            ),
          ),
        ),
      );

      // Run MinimumTapTargetEvaluation
      final Map<String, Object?> tapTargetResult = await _runEvaluation(tester, <String, String>{
        'type': AccessibilityEvaluationType.minimumTapTarget.name,
        'targetSize': '48.0',
      });

      expect(tapTargetResult, contains('result'));
      final tapTargetViolations = tapTargetResult['result']! as List<Object?>;
      expect(tapTargetViolations, isNotEmpty);
      expect(
        tapTargetViolations.any(
          (Object? v) => (v! as Map<String, Object?>)['message'].toString().contains(
            'expected tap target size',
          ),
        ),
        isTrue,
      );

      handle.dispose();
    },
  );

  testWidgets(
    'accessibilityEvaluations service extension returns violations for LabeledTapTargetEvaluation',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();

      // Pump a widget with an unlabeled button
      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: SizedBox.square(dimension: 48.0, child: Semantics(onTap: () {})),
          ),
        ),
      );

      // Run LabeledTapTargetEvaluation
      final Map<String, Object?> labeledTapTargetResult = await _runEvaluation(
        tester,
        <String, String>{'type': AccessibilityEvaluationType.labeledTapTarget.name},
      );

      expect(labeledTapTargetResult.keys, contains('result'));
      final labeledTapTargetViolations = labeledTapTargetResult['result']! as List<Object?>;
      expect(labeledTapTargetViolations, isNotEmpty);
      expect(
        labeledTapTargetViolations.any(
          (Object? v) => (v! as Map<String, Object?>)['message'].toString().contains(
            'expected tappable node to have semantic label',
          ),
        ),
        isTrue,
      );

      handle.dispose();
    },
  );

  testWidgets(
    'accessibilityEvaluations service extension returns violations for MinimumTextContrastEvaluation',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();

      // Pump a widget with low contrast text
      await tester.pumpWidget(
        const TestWidgetsApp(
          home: ColoredBox(
            color: Color(0xFFFFFFFF),
            child: Center(
              child: SizedBox.square(
                dimension: 100,
                child: Center(
                  child: Text(
                    'low contrast',
                    style: TextStyle(color: Color(0xFFEEEEEE), fontSize: 14),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // Run MinimumTextContrastEvaluation
      final Map<String, Object?> contrastResult = await _runEvaluation(tester, <String, String>{
        'type': AccessibilityEvaluationType.minimumTextContrast.name,
        'minNormalTextContrastRatio': '4.5',
        'minLargeTextContrastRatio': '3.0',
      });

      expect(contrastResult.keys, contains('result'));
      final contrastViolations = contrastResult['result']! as List<Object?>;
      expect(contrastViolations, isNotEmpty);
      expect(
        contrastViolations.any(
          (Object? v) => (v! as Map<String, Object?>)['message'].toString().contains(
            'Expected contrast ratio',
          ),
        ),
        isTrue,
      );

      handle.dispose();
    },
  );

  testWidgets('accessibilityEvaluations service extension returns empty lists when no violations', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();

    // Pump a widget with NO violations
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Center(
          child: SizedBox.square(
            dimension: 48.0,
            child: Semantics(label: 'valid button', onTap: () {}),
          ),
        ),
      ),
    );

    // Run MinimumTapTargetEvaluation
    final Map<String, Object?> tapTargetResult = await _runEvaluation(tester, <String, String>{
      'type': AccessibilityEvaluationType.minimumTapTarget.name,
      'targetSize': '48.0',
    });
    expect(tapTargetResult['result'], isEmpty);

    // Run LabeledTapTargetEvaluation
    final Map<String, Object?> labeledTapTargetResult = await _runEvaluation(
      tester,
      <String, String>{'type': AccessibilityEvaluationType.labeledTapTarget.name},
    );
    expect(labeledTapTargetResult['result'], isEmpty);

    // Run MinimumTextContrastEvaluation
    final Map<String, Object?> contrastResult = await _runEvaluation(tester, <String, String>{
      'type': AccessibilityEvaluationType.minimumTextContrast.name,
      'minNormalTextContrastRatio': '4.5',
      'minLargeTextContrastRatio': '3.0',
    });
    expect(contrastResult['result'], isEmpty);

    handle.dispose();
  });

  testWidgets('accessibilityEvaluations service extension honors targetSize parameter', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();

    // Pump a widget that satisfies the default Android size (48x48) but not a larger custom size (e.g., 50x50)
    await tester.pumpWidget(
      TestWidgetsApp(
        home: Center(
          child: SizedBox.square(
            dimension: 48.0,
            child: Semantics(label: 'button', onTap: () {}),
          ),
        ),
      ),
    );

    // Run MinimumTapTargetEvaluation with default size - should pass (no violations)
    final Map<String, Object?> defaultResult = await _runEvaluation(tester, <String, String>{
      'type': AccessibilityEvaluationType.minimumTapTarget.name,
      'targetSize': '48.0',
    });

    expect(defaultResult['result'], isEmpty);

    // Run MinimumTapTargetEvaluation with custom size 50 - should fail (violations)
    final Map<String, Object?> customResult = await _runEvaluation(tester, <String, String>{
      'type': AccessibilityEvaluationType.minimumTapTarget.name,
      'targetSize': '50.0',
    });

    expect(customResult['result'], isNotEmpty);
    final List<Map<String, Object?>> violations = (customResult['result']! as List<Object?>)
        .cast<Map<String, Object?>>();
    expect(
      violations[0]['message'].toString(),
      contains('expected tap target size of at least Size(50.0, 50.0)'),
    );

    handle.dispose();
  });

  testWidgets('accessibilityEvaluations service extension honors contrast ratio parameters', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();

    Future<List<Object?>> violations(String normalRatio, String largeRatio) async {
      final Map<String, Object?> result = await _runEvaluation(tester, <String, String>{
        'type': AccessibilityEvaluationType.minimumTextContrast.name,
        'minNormalTextContrastRatio': normalRatio,
        'minLargeTextContrastRatio': largeRatio,
      });
      return result['result']! as List<Object?>;
    }

    Widget text(Color color, double fontSize, {FontWeight? fontWeight}) {
      return TestWidgetsApp(
        home: ColoredBox(
          color: const Color(0xFFFFFFFF),
          child: Center(
            child: Text(
              'text',
              style: TextStyle(color: color, fontSize: fontSize, fontWeight: fontWeight),
            ),
          ),
        ),
      );
    }

    // Normal text with a contrast ratio of 4.54 only uses the normal ratio.
    await tester.pumpWidget(text(const Color(0xFF767676), 14));
    expect(await violations('4.5', '3.0'), isEmpty);
    expect(await violations('7.0', '3.0'), hasLength(1));
    expect(await violations('4.5', '9.0'), isEmpty);

    // Large text with a contrast ratio of 3.03 only uses the large ratio.
    await tester.pumpWidget(text(const Color(0xFF949494), 18));
    expect(await violations('4.5', '3.0'), isEmpty);
    expect(await violations('4.5', '4.0'), hasLength(1));
    expect(await violations('9.0', '3.0'), isEmpty);

    // Bold 14px text is also treated as large text.
    await tester.pumpWidget(text(const Color(0xFF949494), 14, fontWeight: FontWeight.bold));
    expect(await violations('4.5', '3.0'), isEmpty);
    expect(await violations('4.5', '4.0'), hasLength(1));
    expect(await violations('9.0', '3.0'), isEmpty);

    handle.dispose();
  });

  testWidgets('accessibilityEvaluations service extension returns error when type is missing', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await _pumpTestWidget(tester);

    expect(
      () async {
        await _runEvaluation(tester, <String, String>{});
      },
      throwsA(
        isA<Exception>().having(
          (Exception e) => e.toString(),
          'message',
          contains('type parameter is required'),
        ),
      ),
    );

    handle.dispose();
  });

  testWidgets('accessibilityEvaluations service extension returns error when type is unknown', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await _pumpTestWidget(tester);

    expect(
      () async {
        await _runEvaluation(tester, <String, String>{'type': 'UnknownType'});
      },
      throwsA(
        isA<Exception>().having(
          (Exception e) => e.toString(),
          'message',
          contains('unknown type: UnknownType'),
        ),
      ),
    );

    handle.dispose();
  });

  testWidgets(
    'accessibilityEvaluations service extension returns error when MinimumTextContrastEvaluation params are missing',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _pumpTestWidget(tester);

      expect(
        () async {
          await _runEvaluation(tester, <String, String>{
            'type': AccessibilityEvaluationType.minimumTextContrast.name,
          });
        },
        throwsA(
          isA<Exception>().having(
            (Exception e) => e.toString(),
            'message',
            contains('Invalid arguments'),
          ),
        ),
      );

      handle.dispose();
    },
  );

  testWidgets(
    'accessibilityEvaluations service extension returns error when MinimumTextContrastEvaluation params are malformed',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _pumpTestWidget(tester);

      expect(() async {
        await _runEvaluation(tester, <String, String>{
          'type': AccessibilityEvaluationType.minimumTextContrast.name,
          'minNormalTextContrastRatio': 'foo',
          'minLargeTextContrastRatio': '3.0',
        });
      }, throwsA(isA<FormatException>()));

      handle.dispose();
    },
  );

  testWidgets(
    'accessibilityEvaluations service extension returns error when MinimumTapTargetEvaluation targetSize is missing',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _pumpTestWidget(tester);

      expect(
        () async {
          await _runEvaluation(tester, <String, String>{
            'type': AccessibilityEvaluationType.minimumTapTarget.name,
          });
        },
        throwsA(
          isA<Exception>().having(
            (Exception e) => e.toString(),
            'message',
            contains('Invalid arguments'),
          ),
        ),
      );

      handle.dispose();
    },
  );

  testWidgets(
    'accessibilityEvaluations service extension returns error when MinimumTapTargetEvaluation targetSize is malformed',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _pumpTestWidget(tester);

      expect(() async {
        await _runEvaluation(tester, <String, String>{
          'type': AccessibilityEvaluationType.minimumTapTarget.name,
          'targetSize': 'foo',
        });
      }, throwsA(isA<FormatException>()));

      handle.dispose();
    },
  );

  testWidgets('showSemanticsDebugger service extension shows and hides the semantics debugger', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const TestWidgetsApp(home: Text('Home')));
    expect(find.byType(SemanticsDebugger), findsNothing);

    expect(await _showSemanticsDebugger(tester, true), <String, Object?>{'enabled': 'true'});
    expect(find.byType(SemanticsDebugger), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);

    expect(await _showSemanticsDebugger(tester, false), <String, Object?>{'enabled': 'false'});
    expect(find.byType(SemanticsDebugger), findsNothing);
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets(
    'showSemanticsDebugger service extension does not add a second SemanticsDebugger when WidgetsApp.showSemanticsDebugger is true',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          showSemanticsDebugger: true,
          builder: (BuildContext context, Widget? child) => const Text('Home'),
        ),
      );
      expect(find.byType(SemanticsDebugger), findsOneWidget);

      expect(await _showSemanticsDebugger(tester, true), <String, Object?>{'enabled': 'true'});
      expect(find.byType(SemanticsDebugger), findsOneWidget);
    },
  );

  testWidgets(
    'showSemanticsDebugger service extension asks for a frame only when the value changes',
    (WidgetTester tester) async {
      await tester.pumpWidget(const TestWidgetsApp(home: Text('Home')));
      // The first frame of the app asks for one more.
      await tester.pumpAndSettle();

      final binding = tester.binding as AccessibilityEvaluationTestBinding;
      expect(binding.hasScheduledFrame, isFalse);

      // A read, an unknown parameter, and a write of the value it already has
      // leave the app alone.
      expect(
        await binding.testExtension(
          WidgetsServiceExtensions.showSemanticsDebugger.name,
          <String, String>{},
        ),
        <String, Object?>{'enabled': 'false'},
      );
      expect(binding.hasScheduledFrame, isFalse);

      expect(
        await binding.testExtension(
          WidgetsServiceExtensions.showSemanticsDebugger.name,
          <String, String>{'other': 'true'},
        ),
        <String, Object?>{'enabled': 'false'},
      );
      expect(binding.hasScheduledFrame, isFalse);

      expect(
        await binding.testExtension(
          WidgetsServiceExtensions.showSemanticsDebugger.name,
          <String, String>{'enabled': 'false'},
        ),
        <String, Object?>{'enabled': 'false'},
      );
      expect(binding.hasScheduledFrame, isFalse);

      expect(
        await binding.testExtension(
          WidgetsServiceExtensions.showSemanticsDebugger.name,
          <String, String>{'enabled': 'not-a-bool'},
        ),
        <String, Object?>{'enabled': 'false'},
      );
      expect(binding.hasScheduledFrame, isFalse);

      // A new value answers without waiting for a frame, and asks for one.
      expect(
        await binding.testExtension(
          WidgetsServiceExtensions.showSemanticsDebugger.name,
          <String, String>{'enabled': 'true'},
        ),
        <String, Object?>{'enabled': 'true'},
      );
      expect(binding.hasScheduledFrame, isTrue);
      await tester.pumpAndSettle();
      expect(find.byType(SemanticsDebugger), findsOneWidget);
      expect(binding.hasScheduledFrame, isFalse);

      // Writing the same true value does not ask for a frame.
      expect(
        await binding.testExtension(
          WidgetsServiceExtensions.showSemanticsDebugger.name,
          <String, String>{'enabled': 'true'},
        ),
        <String, Object?>{'enabled': 'true'},
      );
      expect(binding.hasScheduledFrame, isFalse);

      // Turning it back off asks for a frame.
      expect(
        await binding.testExtension(
          WidgetsServiceExtensions.showSemanticsDebugger.name,
          <String, String>{'enabled': 'false'},
        ),
        <String, Object?>{'enabled': 'false'},
      );
      expect(binding.hasScheduledFrame, isTrue);
      await tester.pump();
      expect(find.byType(SemanticsDebugger), findsNothing);
    },
  );

  testWidgets(
    'showSemanticsDebugger service extension keeps app state without recreating or reassembling it',
    (WidgetTester tester) async {
      final shellLog = _LifecycleLog();
      final detailsLog = _LifecycleLog();

      await tester.pumpWidget(
        TestWidgetsApp(
          home: const Text('Home'),
          builder: (BuildContext context, Widget? child) {
            return _StateTracker(log: shellLog, child: child!);
          },
          routes: <String, WidgetBuilder>{
            '/details': (BuildContext context) => _Details(log: detailsLog),
          },
        ),
      );
      tester.state<NavigatorState>(find.byType(Navigator)).pushNamed('/details');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), 'Some text');
      _listPosition(tester).jumpTo(500.0);
      await tester.pump();

      expect(shellLog.inits, 1);
      expect(shellLog.disposes, 0);
      expect(shellLog.reassembles, 0);
      expect(detailsLog.inits, 1);
      expect(detailsLog.disposes, 0);
      expect(detailsLog.reassembles, 0);

      for (final enabled in <bool>[true, false]) {
        await _showSemanticsDebugger(tester, enabled);
        expect(find.byType(SemanticsDebugger), enabled ? findsOneWidget : findsNothing);
        expect(find.text('Some text'), findsOneWidget);
        expect(_listPosition(tester).pixels, 500.0);
        // The text field keeps the focus and its connection to the keyboard.
        expect(
          tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasPrimaryFocus,
          isTrue,
        );
        expect(tester.testTextInput.hasAnyClients, isTrue);

        // State above the Navigator and inside the route is neither recreated
        // nor reassembled.
        expect(shellLog.inits, 1);
        expect(shellLog.disposes, 0);
        expect(shellLog.reassembles, 0);
        expect(detailsLog.inits, 1);
        expect(detailsLog.disposes, 0);
        expect(detailsLog.reassembles, 0);
      }

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(find.byType(_Details), findsNothing);
      expect(find.text('Home'), findsOneWidget);
    },
  );

  testWidgets(
    'showSemanticsDebugger service extension does not restart the router of WidgetsApp.router',
    (WidgetTester tester) async {
      final provider = PlatformRouteInformationProvider(
        initialRouteInformation: RouteInformation(uri: Uri.parse('/initial')),
      );
      addTearDown(provider.dispose);
      final delegate = _CountingRouterDelegate();
      addTearDown(delegate.dispose);
      await tester.pumpWidget(
        WidgetsApp.router(
          routeInformationProvider: provider,
          routeInformationParser: _IdentityRouteInformationParser(),
          routerDelegate: delegate,
          color: const Color(0xFF123456),
        ),
      );
      await tester.pumpAndSettle();
      expect(delegate.initialRoutePaths, 1);
      expect(delegate.pageLog.inits, 1);

      for (final enabled in <bool>[true, false]) {
        await _showSemanticsDebugger(tester, enabled);
        expect(find.byType(SemanticsDebugger), enabled ? findsOneWidget : findsNothing);
        // The Router does not ask for its initial route again, and the page
        // keeps its state.
        expect(delegate.initialRoutePaths, 1);
        expect(delegate.pageLog.inits, 1);
        expect(delegate.pageLog.disposes, 0);
      }
    },
  );

  testWidgets(
    'showSemanticsDebugger service extension delivers semantics actions instead of pointer events',
    (WidgetTester tester) async {
      var pointerDowns = 0;
      var semanticsTaps = 0;
      const targetKey = Key('target');

      await tester.pumpWidget(
        TestWidgetsApp(
          home: Center(
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (PointerDownEvent event) => pointerDowns += 1,
              child: Semantics(
                label: 'Target',
                onTap: () => semanticsTaps += 1,
                child: const SizedBox.square(key: targetKey, dimension: 100.0),
              ),
            ),
          ),
        ),
      );

      final Offset center = tester.getCenter(find.byKey(targetKey));
      await tester.tapAt(center);
      await tester.pump();
      expect(pointerDowns, 1);
      expect(semanticsTaps, 0);

      await _showSemanticsDebugger(tester, true);
      await tester.pumpAndSettle();

      await tester.tapAt(center);
      await tester.pump();
      expect(pointerDowns, 1);
      expect(semanticsTaps, 1);

      await _showSemanticsDebugger(tester, false);
      await tester.pumpAndSettle();

      await tester.tapAt(center);
      await tester.pump();
      expect(pointerDowns, 2);
      expect(semanticsTaps, 1);
    },
  );
}

Future<void> _pumpTestWidget(WidgetTester tester) async {
  await tester.pumpWidget(
    TestWidgetsApp(
      home: Center(
        child: SizedBox.square(
          dimension: 48.0,
          child: Semantics(label: 'button', onTap: () {}),
        ),
      ),
    ),
  );
}

Future<Map<String, Object?>> _runEvaluation(WidgetTester tester, Map<String, String> params) async {
  Object? error;
  final Map<String, Object?>? result = await tester.runAsync<Map<String, Object?>?>(() async {
    try {
      final binding = tester.binding as AccessibilityEvaluationTestBinding;
      return await binding.testExtension('accessibilityEvaluations', params);
    } catch (e) {
      error = e;
      return null;
    }
  });
  if (error != null) {
    throw error!;
  }
  return result ?? <String, Object?>{};
}

/// Calls the `showSemanticsDebugger` service extension to show or hide the
/// semantics debugger, pumps a frame, and returns what the extension returns.
Future<Map<String, Object?>> _showSemanticsDebugger(WidgetTester tester, bool enabled) async {
  final binding = tester.binding as AccessibilityEvaluationTestBinding;
  final Map<String, Object?> result = await binding.testExtension(
    WidgetsServiceExtensions.showSemanticsDebugger.name,
    <String, String>{'enabled': '$enabled'},
  );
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

class _LifecycleLog {
  int inits = 0;
  int disposes = 0;
  int reassembles = 0;
  int builds = 0;
}

class _IdentityRouteInformationParser extends RouteInformationParser<RouteInformation> {
  @override
  Future<RouteInformation> parseRouteInformation(RouteInformation information) {
    return SynchronousFuture<RouteInformation>(information);
  }

  @override
  RouteInformation restoreRouteInformation(RouteInformation configuration) => configuration;
}

/// A router delegate that counts how often it is asked for the initial route
/// and builds a page that logs its lifecycle.
class _CountingRouterDelegate extends RouterDelegate<RouteInformation> with ChangeNotifier {
  int initialRoutePaths = 0;
  final _LifecycleLog pageLog = _LifecycleLog();

  @override
  Future<void> setInitialRoutePath(RouteInformation configuration) {
    initialRoutePaths += 1;
    return super.setInitialRoutePath(configuration);
  }

  @override
  Future<void> setNewRoutePath(RouteInformation configuration) {
    return SynchronousFuture<void>(null);
  }

  @override
  Future<bool> popRoute() => SynchronousFuture<bool>(false);

  @override
  Widget build(BuildContext context) {
    return _StateTracker(log: pageLog, child: const SizedBox());
  }
}

class _StateTracker extends StatefulWidget {
  const _StateTracker({required this.log, required this.child});

  final _LifecycleLog log;
  final Widget child;

  @override
  State<_StateTracker> createState() => _StateTrackerState();
}

class _StateTrackerState extends State<_StateTracker> {
  @override
  void initState() {
    super.initState();
    widget.log.inits += 1;
  }

  @override
  void reassemble() {
    super.reassemble();
    widget.log.reassembles += 1;
  }

  @override
  void dispose() {
    widget.log.disposes += 1;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    widget.log.builds += 1;
    return widget.child;
  }
}

/// A page whose text, focus and scroll position are lost if its state is.
class _Details extends StatefulWidget {
  const _Details({required this.log});

  final _LifecycleLog log;

  @override
  State<_Details> createState() => _DetailsState();
}

class _DetailsState extends State<_Details> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.log.inits += 1;
  }

  @override
  void reassemble() {
    super.reassemble();
    widget.log.reassembles += 1;
  }

  @override
  void dispose() {
    widget.log.disposes += 1;
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    widget.log.builds += 1;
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
