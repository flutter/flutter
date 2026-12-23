// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_page_tester.dart';

class TestIntent extends Intent {
  const TestIntent();
}

class TestAction extends Action<Intent> {
  TestAction();

  int calls = 0;

  @override
  void invoke(Intent intent) {
    calls += 1;
  }
}

void main() {
  testWidgets('WidgetsApp with builder only', (WidgetTester tester) async {
    final GlobalKey key = GlobalKey();
    await tester.pumpWidget(
      WidgetsApp(
        key: key,
        builder: (BuildContext context, Widget? child) {
          return const Placeholder();
        },
        color: const Color(0xFF123456),
      ),
    );
    expect(find.byKey(key), findsOneWidget);
  });

  testWidgets('WidgetsApp default key bindings', (WidgetTester tester) async {
    bool? checked = false;
    final GlobalKey key = GlobalKey();
    await tester.pumpWidget(
      WidgetsApp(
        key: key,
        builder: (BuildContext context, Widget? child) {
          return _BasicCheckbox(
            value: checked,
            autofocus: true,
            onChanged: (bool? value) {
              checked = value;
            },
          );
        },
        color: const Color(0xFF123456),
      ),
    );
    await tester.pump(); // Wait for focus to take effect.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    // Default key mapping worked.
    expect(checked, isTrue);
  });

  testWidgets('WidgetsApp can override default key bindings', (WidgetTester tester) async {
    final action = TestAction();
    bool? checked = false;
    final GlobalKey key = GlobalKey();
    await tester.pumpWidget(
      WidgetsApp(
        key: key,
        actions: <Type, Action<Intent>>{TestIntent: action},
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.space): TestIntent(),
        },
        builder: (BuildContext context, Widget? child) {
          return _BasicCheckbox(
            value: checked,
            autofocus: true,
            onChanged: (bool? value) {
              checked = value;
            },
          );
        },
        color: const Color(0xFF123456),
      ),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    // Default key mapping was not invoked.
    expect(checked, isFalse);
    // Overridden mapping was invoked.
    expect(action.calls, equals(1));
  });

  testWidgets('WidgetsApp default activation key mappings work', (WidgetTester tester) async {
    bool? checked = false;

    await tester.pumpWidget(
      WidgetsApp(
        builder: (BuildContext context, Widget? child) {
          return _BasicCheckbox(
            value: checked,
            autofocus: true,
            onChanged: (bool? value) {
              checked = value;
            },
          );
        },
        color: const Color(0xFF123456),
      ),
    );
    await tester.pump();

    // Test three default buttons for the activation action.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(checked, isTrue);

    // Only space is used as an activation key on web.
    if (kIsWeb) {
      return;
    }

    checked = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(checked, isTrue);

    checked = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
    await tester.pumpAndSettle();
    expect(checked, isTrue);

    checked = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
    await tester.pumpAndSettle();
    expect(checked, isTrue);

    checked = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(checked, isTrue);
  }, variant: KeySimulatorTransitModeVariant.all());

  testWidgets('Title is not created if title is not passed and kIsWeb', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF123456),
        builder: (BuildContext context, Widget? child) => Container(),
      ),
    );

    expect(find.byType(Title), kIsWeb ? findsNothing : findsOneWidget);
  });

  group('error control test', () {
    Future<void> expectFlutterError({
      required GlobalKey<NavigatorState> key,
      required Widget widget,
      required WidgetTester tester,
      required String errorMessage,
    }) async {
      await tester.pumpWidget(widget);
      late FlutterError error;
      try {
        key.currentState!.pushNamed('/path');
      } on FlutterError catch (e) {
        error = e;
      } finally {
        expect(error, isNotNull);
        expect(error, isFlutterError);
        expect(error.toStringDeep(), errorMessage);
      }
    }

    testWidgets('push unknown route when onUnknownRoute is null', (WidgetTester tester) async {
      final key = GlobalKey<NavigatorState>();
      await expectFlutterError(
        key: key,
        tester: tester,
        widget: TestWidgetsApp(navigatorKey: key, home: Container(), onGenerateRoute: (_) => null),
        errorMessage:
            'FlutterError\n'
            '   Could not find a generator for route RouteSettings("/path", null)\n'
            '   in the _WidgetsAppState.\n'
            '   Make sure your root app widget has provided a way to generate\n'
            '   this route.\n'
            '   Generators for routes are searched for in the following order:\n'
            '    1. For the "/" route, the "home" property, if non-null, is used.\n'
            '    2. Otherwise, the "routes" table is used, if it has an entry for\n'
            '   the route.\n'
            '    3. Otherwise, onGenerateRoute is called. It should return a\n'
            '   non-null value for any valid route not handled by "home" and\n'
            '   "routes".\n'
            '    4. Finally if all else fails onUnknownRoute is called.\n'
            '   Unfortunately, onUnknownRoute was not set.\n',
      );
    });

    testWidgets('push unknown route when onUnknownRoute returns null', (WidgetTester tester) async {
      final key = GlobalKey<NavigatorState>();
      await expectFlutterError(
        key: key,
        tester: tester,
        widget: TestWidgetsApp(
          navigatorKey: key,
          home: Container(),
          onGenerateRoute: (_) => null,
          onUnknownRoute: (_) => null,
        ),
        errorMessage:
            'FlutterError\n'
            '   The onUnknownRoute callback returned null.\n'
            '   When the _WidgetsAppState requested the route\n'
            '   RouteSettings("/path", null) from its onUnknownRoute callback,\n'
            '   the callback returned null. Such callbacks must never return\n'
            '   null.\n',
      );
    });
  });

  testWidgets('WidgetsApp can customize initial routes', (WidgetTester tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      WidgetsApp(
        navigatorKey: navigatorKey,
        onGenerateInitialRoutes: (String initialRoute) {
          expect(initialRoute, '/abc');
          return <Route<void>>[
            PageRouteBuilder<void>(
              pageBuilder:
                  (
                    BuildContext context,
                    Animation<double> animation,
                    Animation<double> secondaryAnimation,
                  ) {
                    return const Text('non-regular page one');
                  },
            ),
            PageRouteBuilder<void>(
              pageBuilder:
                  (
                    BuildContext context,
                    Animation<double> animation,
                    Animation<double> secondaryAnimation,
                  ) {
                    return const Text('non-regular page two');
                  },
            ),
          ];
        },
        initialRoute: '/abc',
        onGenerateRoute: (RouteSettings settings) {
          return PageRouteBuilder<void>(
            pageBuilder:
                (
                  BuildContext context,
                  Animation<double> animation,
                  Animation<double> secondaryAnimation,
                ) {
                  return const Text('regular page');
                },
          );
        },
        color: const Color(0xFF123456),
      ),
    );
    expect(find.text('non-regular page two'), findsOneWidget);
    expect(find.text('non-regular page one'), findsNothing);
    expect(find.text('regular page'), findsNothing);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('non-regular page two'), findsNothing);
    expect(find.text('non-regular page one'), findsOneWidget);
    expect(find.text('regular page'), findsNothing);
  });

  testWidgets('WidgetsApp.router works', (WidgetTester tester) async {
    final provider = PlatformRouteInformationProvider(
      initialRouteInformation: RouteInformation(uri: Uri.parse('initial')),
    );
    addTearDown(provider.dispose);
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return Text(information.uri.toString());
      },
      onPopPage: (Route<void> route, void result, SimpleNavigatorRouterDelegate delegate) {
        delegate.routeInformation = RouteInformation(uri: Uri.parse('popped'));
        return route.didPop(result);
      },
    );
    addTearDown(delegate.dispose);
    await tester.pumpWidget(
      WidgetsApp.router(
        routeInformationProvider: provider,
        routeInformationParser: SimpleRouteInformationParser(),
        routerDelegate: delegate,
        color: const Color(0xFF123456),
      ),
    );
    expect(find.text('initial'), findsOneWidget);

    // Simulate android back button intent.
    final ByteData message = const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute'));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      message,
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('popped'), findsOneWidget);
  });

  testWidgets('WidgetsApp.router route information parser is optional', (
    WidgetTester tester,
  ) async {
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return Text(information.uri.toString());
      },
      onPopPage: (Route<void> route, void result, SimpleNavigatorRouterDelegate delegate) {
        delegate.routeInformation = RouteInformation(uri: Uri.parse('popped'));
        return route.didPop(result);
      },
    );
    addTearDown(delegate.dispose);
    delegate.routeInformation = RouteInformation(uri: Uri.parse('initial'));
    await tester.pumpWidget(
      WidgetsApp.router(routerDelegate: delegate, color: const Color(0xFF123456)),
    );
    expect(find.text('initial'), findsOneWidget);

    // Simulate android back button intent.
    final ByteData message = const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute'));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      message,
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('popped'), findsOneWidget);
  });

  testWidgets(
    'WidgetsApp.router throw if route information provider is provided but no route information parser',
    (WidgetTester tester) async {
      final delegate = SimpleNavigatorRouterDelegate(
        builder: (BuildContext context, RouteInformation information) {
          return Text(information.uri.toString());
        },
        onPopPage: (Route<void> route, void result, SimpleNavigatorRouterDelegate delegate) {
          delegate.routeInformation = RouteInformation(uri: Uri.parse('popped'));
          return route.didPop(result);
        },
      );
      addTearDown(delegate.dispose);
      delegate.routeInformation = RouteInformation(uri: Uri.parse('initial'));
      final provider = PlatformRouteInformationProvider(
        initialRouteInformation: RouteInformation(uri: Uri.parse('initial')),
      );
      addTearDown(provider.dispose);
      await expectLater(() async {
        await tester.pumpWidget(
          WidgetsApp.router(
            routeInformationProvider: provider,
            routerDelegate: delegate,
            color: const Color(0xFF123456),
          ),
        );
      }, throwsAssertionError);
    },
  );

  testWidgets(
    'WidgetsApp.router throw if route configuration is provided along with other delegate',
    (WidgetTester tester) async {
      final delegate = SimpleNavigatorRouterDelegate(
        builder: (BuildContext context, RouteInformation information) {
          return Text(information.uri.toString());
        },
        onPopPage: (Route<void> route, void result, SimpleNavigatorRouterDelegate delegate) {
          delegate.routeInformation = RouteInformation(uri: Uri.parse('popped'));
          return route.didPop(result);
        },
      );
      addTearDown(delegate.dispose);
      delegate.routeInformation = RouteInformation(uri: Uri.parse('initial'));
      final routerConfig = RouterConfig<RouteInformation>(routerDelegate: delegate);
      await expectLater(() async {
        await tester.pumpWidget(
          WidgetsApp.router(
            routerDelegate: delegate,
            routerConfig: routerConfig,
            color: const Color(0xFF123456),
          ),
        );
      }, throwsAssertionError);
    },
  );

  testWidgets('WidgetsApp.router router config works', (WidgetTester tester) async {
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return Text(information.uri.toString());
      },
      onPopPage: (Route<void> route, void result, SimpleNavigatorRouterDelegate delegate) {
        delegate.routeInformation = RouteInformation(uri: Uri.parse('popped'));
        return route.didPop(result);
      },
    );
    addTearDown(delegate.dispose);
    final provider = PlatformRouteInformationProvider(
      initialRouteInformation: RouteInformation(uri: Uri.parse('initial')),
    );
    addTearDown(provider.dispose);
    final backButtonDispatcher = RootBackButtonDispatcher();
    final routerConfig = RouterConfig<RouteInformation>(
      routeInformationProvider: provider,
      routeInformationParser: SimpleRouteInformationParser(),
      routerDelegate: delegate,
      backButtonDispatcher: backButtonDispatcher,
    );
    await tester.pumpWidget(
      WidgetsApp.router(routerConfig: routerConfig, color: const Color(0xFF123456)),
    );
    expect(find.text('initial'), findsOneWidget);
    expect(
      tester.widget<Router<Object>>(find.byType(Router<Object>)).backButtonDispatcher,
      same(backButtonDispatcher),
    );

    // Simulate android back button intent.
    final ByteData message = const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute'));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      message,
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('popped'), findsOneWidget);
  });

  for (final provideRouteInformation in <bool>[false, true]) {
    testWidgets('WidgetsApp.router router config handles back without an explicit dispatcher '
        '(route information: $provideRouteInformation)', (WidgetTester tester) async {
      // Regression test for https://github.com/flutter/flutter/issues/166733.
      var systemPopCount = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'SystemNavigator.pop') {
          systemPopCount += 1;
        }
        return null;
      });
      final navigatorKey = GlobalKey<NavigatorState>();
      var showInitialPage = true;
      late final _TestRouterDelegate delegate;
      delegate = _TestRouterDelegate(
        builder: (BuildContext context, RouteInformation? information) => Navigator(
          key: navigatorKey,
          pages: <Page<void>>[
            const TestPage<void>(child: Text('popped')),
            if (showInitialPage)
              TestPage<void>(
                key: const ValueKey<String>('initial'),
                child: Text(information?.uri.toString() ?? 'initial'),
              ),
          ],
          onDidRemovePage: (Page<Object?> page) {
            showInitialPage = false;
            delegate.notifyListeners();
          },
        ),
        onPopRoute: () => navigatorKey.currentState!.maybePop(),
      );
      addTearDown(delegate.dispose);
      final PlatformRouteInformationProvider? provider = provideRouteInformation
          ? PlatformRouteInformationProvider(
              initialRouteInformation: RouteInformation(uri: Uri.parse('initial')),
            )
          : null;
      if (provider != null) {
        addTearDown(provider.dispose);
      }

      Widget buildApp() {
        return WidgetsApp.router(
          routerConfig: RouterConfig<RouteInformation>(
            routerDelegate: delegate,
            routeInformationProvider: provider,
            routeInformationParser: provideRouteInformation ? SimpleRouteInformationParser() : null,
          ),
          color: const Color(0xFF123456),
        );
      }

      await tester.pumpWidget(buildApp());
      final BackButtonDispatcher? defaultDispatcher = tester
          .widget<Router<Object>>(find.byType(Router<Object>))
          .backButtonDispatcher;
      expect(defaultDispatcher, isA<RootBackButtonDispatcher>());
      await tester.pumpWidget(buildApp());
      expect(
        tester.widget<Router<Object>>(find.byType(Router<Object>)).backButtonDispatcher,
        same(defaultDispatcher),
      );
      expect(find.text('initial'), findsOneWidget);

      final ByteData message = const JSONMethodCodec().encodeMethodCall(
        const MethodCall('popRoute'),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/navigation',
        message,
        (_) {},
      );
      await tester.pumpAndSettle();
      expect(find.text('popped'), findsOneWidget);
      expect(find.text('initial'), findsNothing);
      expect(systemPopCount, 0);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(systemPopCount, 1);
    });
  }

  testWidgets('WidgetsApp.router router config preserves the default dispatcher when switching', (
    WidgetTester tester,
  ) async {
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return Text(information.uri.toString());
      },
      onPopPage: (Route<void> route, void result, SimpleNavigatorRouterDelegate delegate) {
        delegate.routeInformation = RouteInformation(uri: Uri.parse('popped'));
        return route.didPop(result);
      },
    );
    addTearDown(delegate.dispose);
    delegate.routeInformation = RouteInformation(uri: Uri.parse('initial'));

    await tester.pumpWidget(
      WidgetsApp.router(routerDelegate: delegate, color: const Color(0xFF123456)),
    );
    final BackButtonDispatcher? dispatcher = tester
        .widget<Router<Object>>(find.byType(Router<Object>))
        .backButtonDispatcher;
    expect(dispatcher, isA<RootBackButtonDispatcher>());

    await tester.pumpWidget(
      WidgetsApp.router(
        routerConfig: RouterConfig<RouteInformation>(routerDelegate: delegate),
        color: const Color(0xFF123456),
      ),
    );
    expect(
      tester.widget<Router<Object>>(find.byType(Router<Object>)).backButtonDispatcher,
      same(dispatcher),
    );

    final ByteData message = const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute'));
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      message,
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.text('popped'), findsOneWidget);
  });

  testWidgets('WidgetsApp.router router config updates explicit and default dispatchers', (
    WidgetTester tester,
  ) async {
    var popCount = 0;
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return Text(information.uri.toString());
      },
      onPopPage: (Route<void> route, void result, SimpleNavigatorRouterDelegate delegate) {
        popCount += 1;
        delegate.routeInformation = RouteInformation(uri: Uri.parse('popped-$popCount'));
        return route.didPop(result);
      },
    );
    addTearDown(delegate.dispose);
    delegate.routeInformation = RouteInformation(uri: Uri.parse('initial'));
    final explicitDispatcher = RootBackButtonDispatcher();

    Future<void> pumpApp(BackButtonDispatcher? dispatcher) {
      return tester.pumpWidget(
        WidgetsApp.router(
          routerConfig: RouterConfig<RouteInformation>(
            routerDelegate: delegate,
            backButtonDispatcher: dispatcher,
          ),
          color: const Color(0xFF123456),
        ),
      );
    }

    Future<void> popRoute(int expectedCount) async {
      final ByteData message = const JSONMethodCodec().encodeMethodCall(
        const MethodCall('popRoute'),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/navigation',
        message,
        (_) {},
      );
      await tester.pumpAndSettle();
      expect(popCount, expectedCount);
      expect(find.text('popped-$expectedCount'), findsOneWidget);
    }

    await pumpApp(explicitDispatcher);
    final State<StatefulWidget> appState = tester.state(find.byType(WidgetsApp));
    final State<StatefulWidget> routerState = tester.state(find.byType(Router<Object>));
    expect(explicitDispatcher.hasCallbacks, isTrue);
    await popRoute(1);

    // Exercise didUpdateWidget without having created a default in initState.
    await pumpApp(null);
    expect(tester.state(find.byType(WidgetsApp)), same(appState));
    expect(tester.state(find.byType(Router<Object>)), same(routerState));
    final BackButtonDispatcher defaultDispatcher = tester
        .widget<Router<Object>>(find.byType(Router<Object>))
        .backButtonDispatcher!;
    expect(defaultDispatcher, isA<RootBackButtonDispatcher>());
    expect(defaultDispatcher, isNot(same(explicitDispatcher)));
    expect(defaultDispatcher.hasCallbacks, isTrue);
    expect(explicitDispatcher.hasCallbacks, isFalse);
    await popRoute(2);

    await pumpApp(explicitDispatcher);
    expect(tester.state(find.byType(WidgetsApp)), same(appState));
    expect(tester.state(find.byType(Router<Object>)), same(routerState));
    expect(
      tester.widget<Router<Object>>(find.byType(Router<Object>)).backButtonDispatcher,
      same(explicitDispatcher),
    );
    expect(defaultDispatcher.hasCallbacks, isFalse);
    expect(explicitDispatcher.hasCallbacks, isTrue);
    await popRoute(3);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(defaultDispatcher.hasCallbacks, isFalse);
    expect(explicitDispatcher.hasCallbacks, isFalse);
  });

  for (final changeCallback in <bool>[false, true]) {
    testWidgets('WidgetsApp.router swaps dispatchers with a BackButtonListener '
        '(change callback: $changeCallback)', (WidgetTester tester) async {
      final calls = <String>[];
      Future<bool> record(String name) {
        calls.add(name);
        return SynchronousFuture<bool>(false);
      }

      ValueGetter<Future<bool>> callback = () => record('listener');
      final delegate = _TestRouterDelegate(
        builder: (BuildContext context, RouteInformation? information) {
          return BackButtonListener(onBackButtonPressed: callback, child: const SizedBox.shrink());
        },
        onPopRoute: () => record('router'),
      );
      addTearDown(delegate.dispose);
      final explicitDispatcher = RootBackButtonDispatcher();
      final configDispatcher = RootBackButtonDispatcher();
      BackButtonDispatcher? previousDispatcher;
      Future<BackButtonDispatcher> switchTo(
        String name, {
        BackButtonDispatcher? dispatcher,
        bool useConfig = true,
      }) async {
        if (changeCallback) {
          callback = () => record(name);
        }
        await tester.pumpWidget(
          useConfig
              ? WidgetsApp.router(
                  routerConfig: RouterConfig<RouteInformation>(
                    routerDelegate: delegate,
                    backButtonDispatcher: dispatcher,
                  ),
                  color: const Color(0xFF123456),
                )
              : WidgetsApp.router(
                  routerDelegate: delegate,
                  backButtonDispatcher: dispatcher,
                  color: const Color(0xFF123456),
                ),
        );
        final BackButtonDispatcher current = tester
            .widget<Router<Object>>(find.byType(Router<Object>))
            .backButtonDispatcher!;
        if (dispatcher != null) {
          expect(current, same(dispatcher));
        }
        expect(previousDispatcher?.hasCallbacks, isNot(true));
        previousDispatcher = current;
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(calls, <String>[if (changeCallback) name else 'listener', 'router']);
        calls.clear();
        return current;
      }

      final BackButtonDispatcher firstDefault = await switchTo('default');
      final State<StatefulWidget> listenerState = tester.state(find.byType(BackButtonListener));
      await switchTo('delegates', dispatcher: explicitDispatcher, useConfig: false);
      await switchTo('config', dispatcher: configDispatcher);
      expect(await switchTo('default after config'), isNot(same(firstDefault)));
      await switchTo('config again', dispatcher: configDispatcher);
      await switchTo('delegates again', dispatcher: explicitDispatcher, useConfig: false);
      await switchTo('default after delegates');
      expect(tester.state(find.byType(BackButtonListener)), same(listenerState));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(previousDispatcher!.hasCallbacks, isFalse);
    });
  }

  testWidgets('WidgetsApp.router unregisters dispatchers with a nested BackButtonListener', (
    WidgetTester tester,
  ) async {
    final calls = <String>[];
    Future<bool> record(String name) {
      calls.add(name);
      return SynchronousFuture<bool>(false);
    }

    Future<bool> listenerCallback() => record('listener');
    final innerDelegate = _TestRouterDelegate(
      builder: (BuildContext context, RouteInformation? information) =>
          BackButtonListener(onBackButtonPressed: listenerCallback, child: const SizedBox.shrink()),
      onPopRoute: () => record('inner'),
    );
    final outerDelegate = _TestRouterDelegate(
      builder: (BuildContext context, RouteInformation? information) => Router<RouteInformation>(
        routerDelegate: innerDelegate,
        backButtonDispatcher: Router.of(context).backButtonDispatcher!
            .createChildBackButtonDispatcher(),
      ),
      onPopRoute: () => record('outer'),
    );
    addTearDown(innerDelegate.dispose);
    addTearDown(outerDelegate.dispose);
    Future<RootBackButtonDispatcher> pumpApp([RootBackButtonDispatcher? dispatcher]) async {
      await tester.pumpWidget(
        WidgetsApp.router(
          routerConfig: RouterConfig<RouteInformation>(
            routerDelegate: outerDelegate,
            backButtonDispatcher: dispatcher,
          ),
          color: const Color(0xFF123456),
        ),
      );
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(calls, <String>['listener', 'inner', 'outer']);
      calls.clear();
      return tester.widget<Router<Object>>(find.byType(Router<Object>)).backButtonDispatcher!
          as RootBackButtonDispatcher;
    }

    final RootBackButtonDispatcher defaultDispatcher = await pumpApp();
    final explicitDispatcher = RootBackButtonDispatcher();
    await pumpApp(explicitDispatcher);
    expect(defaultDispatcher.hasCallbacks, isFalse);
    expect(tester.binding.removeObserver(defaultDispatcher), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(explicitDispatcher.hasCallbacks, isFalse);
    expect(tester.binding.removeObserver(explicitDispatcher), isFalse);
  });

  testWidgets('WidgetsApp.router has correct default', (WidgetTester tester) async {
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return Text(information.uri.toString());
      },
      onPopPage: (Route<Object?> route, Object? result, SimpleNavigatorRouterDelegate delegate) =>
          true,
    );
    addTearDown(delegate.dispose);
    await tester.pumpWidget(
      WidgetsApp.router(
        routeInformationParser: SimpleRouteInformationParser(),
        routerDelegate: delegate,
        color: const Color(0xFF123456),
      ),
    );
    expect(find.text('/'), findsOneWidget);
  });

  testWidgets('WidgetsApp.router wraps routing in FocusScope', (WidgetTester tester) async {
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return Text(information.uri.toString());
      },
      onPopPage: (Route<Object?> route, Object? result, SimpleNavigatorRouterDelegate delegate) =>
          true,
    );
    addTearDown(delegate.dispose);
    await tester.pumpWidget(
      WidgetsApp.router(
        routeInformationParser: SimpleRouteInformationParser(),
        routerDelegate: delegate,
        color: const Color(0xFF123456),
      ),
    );

    final Finder focusScopeFinder = find.byWidgetPredicate(
      (Widget widget) => widget is FocusScope && widget.debugLabel == 'Navigator Scope',
    );
    expect(focusScopeFinder, findsOneWidget);

    final FocusScope focusScope = tester.widget(focusScopeFinder);
    expect(focusScope.autofocus, isTrue);
    expect(focusScope.child, isA<Router<Object>>());
    expect(
      delegate.navigatorKey.currentState!.focusNode.enclosingScope?.debugLabel,
      'Navigator Scope',
    );
  });

  testWidgets('WidgetsApp.router with routerConfig wraps routing in FocusScope', (
    WidgetTester tester,
  ) async {
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return Text(information.uri.toString());
      },
      onPopPage: (Route<Object?> route, Object? result, SimpleNavigatorRouterDelegate delegate) =>
          true,
    );
    addTearDown(delegate.dispose);
    delegate.routeInformation = RouteInformation(uri: Uri.parse('initial'));
    final routerConfig = RouterConfig<RouteInformation>(routerDelegate: delegate);
    await tester.pumpWidget(
      WidgetsApp.router(routerConfig: routerConfig, color: const Color(0xFF123456)),
    );

    final Finder focusScopeFinder = find.byWidgetPredicate(
      (Widget widget) => widget is FocusScope && widget.debugLabel == 'Navigator Scope',
    );
    expect(focusScopeFinder, findsOneWidget);

    final FocusScope focusScope = tester.widget(focusScopeFinder);
    expect(focusScope.autofocus, isTrue);
    expect(focusScope.child, isA<Router<Object>>());
    expect(
      delegate.navigatorKey.currentState!.focusNode.enclosingScope?.debugLabel,
      'Navigator Scope',
    );
  });

  testWidgets('WidgetsApp wraps navigator in FocusScope', (WidgetTester tester) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      WidgetsApp(
        navigatorKey: navigatorKey,
        color: const Color(0xFF123456),
        pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) {
          return PageRouteBuilder<T>(
            settings: settings,
            pageBuilder: (BuildContext context, Animation<double> _, Animation<double> _) =>
                builder(context),
          );
        },
        home: const Placeholder(),
      ),
    );

    final Finder focusScopeFinder = find.byWidgetPredicate(
      (Widget widget) => widget is FocusScope && widget.debugLabel == 'Navigator Scope',
    );
    expect(focusScopeFinder, findsOneWidget);

    final FocusScope focusScope = tester.widget(focusScopeFinder);
    expect(focusScope.autofocus, isTrue);
    expect(focusScope.child, isA<Navigator>());
    expect(navigatorKey.currentState!.focusNode.enclosingScope?.debugLabel, 'Navigator Scope');
  });

  testWidgets('WidgetsApp.router passes FocusScope as child to builder', (
    WidgetTester tester,
  ) async {
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return Text(information.uri.toString());
      },
      onPopPage: (Route<Object?> route, Object? result, SimpleNavigatorRouterDelegate delegate) =>
          true,
    );
    addTearDown(delegate.dispose);
    Widget? capturedChild;
    await tester.pumpWidget(
      WidgetsApp.router(
        routeInformationParser: SimpleRouteInformationParser(),
        routerDelegate: delegate,
        builder: (BuildContext context, Widget? child) {
          capturedChild = child;
          return child!;
        },
        color: const Color(0xFF123456),
      ),
    );

    expect(capturedChild, isA<FocusScope>());
    final focusScope = capturedChild! as FocusScope;
    expect(focusScope.debugLabel, 'Navigator Scope');
    expect(focusScope.child, isA<Router<Object>>());
  });

  testWidgets('WidgetsApp.router produces expected semantics tree structure', (
    WidgetTester tester,
  ) async {
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return const Text('route content', textDirection: TextDirection.ltr);
      },
      onPopPage: (Route<Object?> route, Object? result, SimpleNavigatorRouterDelegate delegate) =>
          true,
    );
    addTearDown(delegate.dispose);

    await tester.pumpWidget(
      WidgetsApp.router(
        routeInformationParser: SimpleRouteInformationParser(),
        routerDelegate: delegate,
        color: const Color(0xFF123456),
      ),
    );

    final Finder focusScopeFinder = find.byWidgetPredicate(
      (Widget widget) => widget is FocusScope && widget.debugLabel == 'Navigator Scope',
    );
    final SemanticsNode focusScopeNode = tester.semantics.find(focusScopeFinder);
    final SemanticsNode routeContentNode = tester.semantics.find(find.text('route content'));
    final SemanticsNode routeScopeNode = routeContentNode.parent!;

    // FocusScope's explicitChildNodes prevents WidgetsApp's Directionality from
    // merging with the route's semantics node, ensuring the route remains an
    // explicit child node even when it is the sole entry in the Navigator.
    expect(routeScopeNode, isNot(same(focusScopeNode)));
    expect(routeScopeNode.parent, same(focusScopeNode));

    // Inserting an overlay entry (such as Autocomplete options or a dialog) does
    // not reparent the route's semantics node.
    final entry = OverlayEntry(
      builder: (BuildContext context) =>
          const Text('overlay content', textDirection: TextDirection.ltr),
    );
    addTearDown(
      () => entry
        ..remove()
        ..dispose(),
    );
    delegate.navigatorKey.currentState!.overlay!.insert(entry);
    await tester.pump();

    expect(tester.semantics.find(find.text('route content')).parent, same(routeScopeNode));
    expect(routeScopeNode.parent, same(focusScopeNode));
    expect(tester.semantics.find(find.text('overlay content')).parent, same(focusScopeNode));
  });

  testWidgets('WidgetsApp.router with routerConfig produces expected semantics tree structure', (
    WidgetTester tester,
  ) async {
    final delegate = SimpleNavigatorRouterDelegate(
      builder: (BuildContext context, RouteInformation information) {
        return const Text('route content', textDirection: TextDirection.ltr);
      },
      onPopPage: (Route<Object?> route, Object? result, SimpleNavigatorRouterDelegate delegate) =>
          true,
    );
    addTearDown(delegate.dispose);
    delegate.routeInformation = RouteInformation(uri: Uri.parse('initial'));
    final routerConfig = RouterConfig<RouteInformation>(routerDelegate: delegate);

    await tester.pumpWidget(
      WidgetsApp.router(routerConfig: routerConfig, color: const Color(0xFF123456)),
    );

    final Finder focusScopeFinder = find.byWidgetPredicate(
      (Widget widget) => widget is FocusScope && widget.debugLabel == 'Navigator Scope',
    );
    final SemanticsNode focusScopeNode = tester.semantics.find(focusScopeFinder);
    final SemanticsNode routeContentNode = tester.semantics.find(find.text('route content'));
    final SemanticsNode routeScopeNode = routeContentNode.parent!;

    expect(routeScopeNode, isNot(same(focusScopeNode)));
    expect(routeScopeNode.parent, same(focusScopeNode));
  });

  testWidgets('WidgetsApp with navigator produces expected semantics tree structure', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF123456),
        pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) {
          return PageRouteBuilder<T>(
            settings: settings,
            pageBuilder: (BuildContext context, Animation<double> _, Animation<double> _) =>
                builder(context),
          );
        },
        home: const Text('route content', textDirection: TextDirection.ltr),
      ),
    );

    final Finder focusScopeFinder = find.byWidgetPredicate(
      (Widget widget) => widget is FocusScope && widget.debugLabel == 'Navigator Scope',
    );
    final SemanticsNode focusScopeNode = tester.semantics.find(focusScopeFinder);
    final SemanticsNode routeContentNode = tester.semantics.find(find.text('route content'));
    final SemanticsNode routeScopeNode = routeContentNode.parent!;

    expect(routeScopeNode, isNot(same(focusScopeNode)));
    expect(routeScopeNode.parent, same(focusScopeNode));
  });

  testWidgets('WidgetsApp has correct default ScrollBehavior', (WidgetTester tester) async {
    late BuildContext capturedContext;
    await tester.pumpWidget(
      WidgetsApp(
        builder: (BuildContext context, Widget? child) {
          capturedContext = context;
          return const Placeholder();
        },
        color: const Color(0xFF123456),
      ),
    );
    expect(ScrollConfiguration.of(capturedContext).runtimeType, ScrollBehavior);
  });

  test('basicLocaleListResolution', () {
    // Matches exactly for language code.
    expect(
      basicLocaleListResolution(
        <Locale>[const Locale('zh'), const Locale('un'), const Locale('en')],
        <Locale>[const Locale('en')],
      ),
      const Locale('en'),
    );

    // Matches exactly for language code and country code.
    expect(
      basicLocaleListResolution(
        <Locale>[const Locale('en'), const Locale('en', 'US')],
        <Locale>[const Locale('en', 'US')],
      ),
      const Locale('en', 'US'),
    );

    // Matches language+script over language+country
    expect(
      basicLocaleListResolution(
        <Locale>[
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'HK'),
        ],
        <Locale>[
          const Locale.fromSubtags(languageCode: 'zh', countryCode: 'HK'),
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        ],
      ),
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    );

    // Matches exactly for language code, script code and country code.
    expect(
      basicLocaleListResolution(
        <Locale>[
          const Locale.fromSubtags(languageCode: 'zh'),
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'TW'),
        ],
        <Locale>[
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'TW'),
        ],
      ),
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'TW'),
    );

    // Selects for country code if the language code is not found in the
    // preferred locales list.
    expect(
      basicLocaleListResolution(
        <Locale>[
          const Locale.fromSubtags(languageCode: 'en'),
          const Locale.fromSubtags(languageCode: 'ar', countryCode: 'tn'),
        ],
        <Locale>[const Locale.fromSubtags(languageCode: 'fr', countryCode: 'tn')],
      ),
      const Locale.fromSubtags(languageCode: 'fr', countryCode: 'tn'),
    );

    // Selects first (default) locale when no match at all is found.
    expect(
      basicLocaleListResolution(
        <Locale>[const Locale('tn')],
        <Locale>[const Locale('zh'), const Locale('un'), const Locale('en')],
      ),
      const Locale('zh'),
    );
  });

  testWidgets("WidgetsApp reports an exception if the selected locale isn't supported", (
    WidgetTester tester,
  ) async {
    late final List<Locale>? localesArg;
    late final Iterable<Locale> supportedLocalesArg;
    await tester.pumpWidget(
      TestWidgetsApp(
        localizationsDelegates: const <LocalizationsDelegate<Object?>>[TestLocalizationsDelegate()],
        localeListResolutionCallback: (List<Locale>? locales, Iterable<Locale> supportedLocales) {
          localesArg = locales;
          supportedLocalesArg = supportedLocales;
          return const Locale('C_UTF-8');
        },
        builder: (BuildContext context, Widget? child) => const Placeholder(),
        color: const Color(0xFF000000),
      ),
    );
    if (!kIsWeb) {
      // On web, `flutter test` does not guarantee a particular locale, but
      // when using `flutter_tester`, we guarantee that it's en-US, zh-CN.
      // https://github.com/flutter/flutter/issues/93290
      expect(localesArg, const <Locale>[Locale('en', 'US'), Locale('zh', 'CN')]);
    }
    expect(supportedLocalesArg, const <Locale>[Locale('en', 'US')]);
    expect(
      tester.takeException(),
      "Warning: This application's locale, C_UTF-8, is not supported by all of its localization delegates.",
    );
  });

  testWidgets("WidgetsApp doesn't have dependency on MediaQuery", (WidgetTester tester) async {
    var routeBuildCount = 0;

    final Widget widget = WidgetsApp(
      color: const Color.fromARGB(255, 255, 255, 255),
      onGenerateRoute: (_) {
        return PageRouteBuilder<void>(
          pageBuilder: (_, _, _) {
            routeBuildCount++;
            return const Placeholder();
          },
        );
      },
    );

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(10)),
        child: widget,
      ),
    );

    expect(routeBuildCount, equals(1));

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(20)),
        child: widget,
      ),
    );

    expect(routeBuildCount, equals(1));
  });

  testWidgets(
    'WidgetsApp provides meta based shortcuts for iOS and macOS',
    (WidgetTester tester) async {
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      final selectAllSpy = SelectAllSpy();
      final copySpy = CopySpy();
      final pasteSpy = PasteSpy();
      final actions = <Type, Action<Intent>>{
        // Copy Paste
        SelectAllTextIntent: selectAllSpy,
        CopySelectionTextIntent: copySpy,
        PasteTextIntent: pasteSpy,
      };
      await tester.pumpWidget(
        WidgetsApp(
          builder: (BuildContext context, Widget? child) {
            return Actions(
              actions: actions,
              child: Focus(focusNode: focusNode, child: const Placeholder()),
            );
          },
          color: const Color(0xFF123456),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();
      expect(selectAllSpy.invoked, isFalse);
      expect(copySpy.invoked, isFalse);
      expect(pasteSpy.invoked, isFalse);

      // Select all.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();

      expect(selectAllSpy.invoked, isTrue);
      expect(copySpy.invoked, isFalse);
      expect(pasteSpy.invoked, isFalse);

      // Copy.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();

      expect(selectAllSpy.invoked, isTrue);
      expect(copySpy.invoked, isTrue);
      expect(pasteSpy.invoked, isFalse);

      // Paste.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();

      expect(selectAllSpy.invoked, isTrue);
      expect(copySpy.invoked, isTrue);
      expect(pasteSpy.invoked, isTrue);
    },
    variant: const TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );

  group('Android Predictive Back', () {
    Future<void> setAppLifeCycleState(AppLifecycleState state) async {
      final ByteData? message = const StringCodec().encodeMessage(state.toString());
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/lifecycle',
        message,
        (ByteData? data) {},
      );
    }

    final frameworkHandlesBacks = <bool>[];
    setUp(() async {
      frameworkHandlesBacks.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall methodCall) async {
          if (methodCall.method == 'SystemNavigator.setFrameworkHandlesBack') {
            expect(methodCall.arguments, isA<bool>());
            frameworkHandlesBacks.add(methodCall.arguments as bool);
          }
          return;
        },
      );
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
      await setAppLifeCycleState(AppLifecycleState.resumed);
    });

    testWidgets(
      'WidgetsApp calls setFrameworkHandlesBack only when app is ready',
      (WidgetTester tester) async {
        // Start in the `resumed` state, where setFrameworkHandlesBack should be
        // called like normal.
        await setAppLifeCycleState(AppLifecycleState.resumed);

        late BuildContext currentContext;
        await tester.pumpWidget(
          WidgetsApp(
            color: const Color(0xFF123456),
            builder: (BuildContext context, Widget? child) {
              currentContext = context;
              return const Placeholder();
            },
          ),
        );

        expect(frameworkHandlesBacks, isEmpty);

        const NavigationNotification(canHandlePop: true).dispatch(currentContext);
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks, isNotEmpty);
        expect(frameworkHandlesBacks.last, isTrue);

        const NavigationNotification(canHandlePop: false).dispatch(currentContext);
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks.last, isFalse);

        // Set the app state to inactive, where setFrameworkHandlesBack is still
        // called. This could happen when responding to a tap on a notification
        // when the app is not active and immediately navigating, for example.
        // See https://github.com/flutter/flutter/pull/154313.
        await setAppLifeCycleState(AppLifecycleState.inactive);

        final int inactiveStartCallsLength = frameworkHandlesBacks.length;
        const NavigationNotification(canHandlePop: true).dispatch(currentContext);
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks, hasLength(inactiveStartCallsLength + 1));

        const NavigationNotification(canHandlePop: false).dispatch(currentContext);
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks, hasLength(inactiveStartCallsLength + 2));

        // Set the app state to detached, where setFrameworkHandlesBack shouldn't
        // be called.
        await setAppLifeCycleState(AppLifecycleState.detached);

        final int finalCallsLength = frameworkHandlesBacks.length;
        const NavigationNotification(canHandlePop: true).dispatch(currentContext);
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks, hasLength(finalCallsLength));

        const NavigationNotification(canHandlePop: false).dispatch(currentContext);
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks, hasLength(finalCallsLength));
      },
      skip: kIsWeb, // [intended] predictive back is only native Android.
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}),
    );

    testWidgets(
      'WidgetsApp flushes deferred PopScope back state when pre-warmed engine attaches',
      (WidgetTester tester) async {
        // Simulate a pre-warmed engine where no lifecycle state has been
        // reported yet.
        tester.binding.resetInternalState();
        expect(tester.binding.lifecycleState, isNull);

        await tester.pumpWidget(
          WidgetsApp(
            color: const Color(0xFF123456),
            pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
                PageRouteBuilder<T>(
                  settings: settings,
                  pageBuilder: (BuildContext context, _, _) => builder(context),
                ),
            home: const PopScope<void>(canPop: false, child: Placeholder()),
          ),
        );
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks, isEmpty);

        // Moving to detached should keep the deferred state buffered.
        await setAppLifeCycleState(AppLifecycleState.detached);
        expect(frameworkHandlesBacks, isEmpty);

        // Once attached/resumed, the buffered state is flushed once.
        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[true]);

        // Subsequent lifecycle transitions do not re-send stale state.
        await setAppLifeCycleState(AppLifecycleState.inactive);
        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[true]);
      },
      skip: kIsWeb, // [intended] predictive back is only native Android.
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}),
    );

    testWidgets(
      'WidgetsApp coalesces deferred NavigationNotifications while detached',
      (WidgetTester tester) async {
        await setAppLifeCycleState(AppLifecycleState.resumed);

        late BuildContext currentContext;
        await tester.pumpWidget(
          WidgetsApp(
            color: const Color(0xFF123456),
            builder: (BuildContext context, Widget? child) {
              currentContext = context;
              return const Placeholder();
            },
          ),
        );
        expect(frameworkHandlesBacks, isEmpty);

        await setAppLifeCycleState(AppLifecycleState.detached);
        const NavigationNotification(canHandlePop: true).dispatch(currentContext);
        const NavigationNotification(canHandlePop: false).dispatch(currentContext);
        expect(frameworkHandlesBacks, isEmpty);

        await setAppLifeCycleState(AppLifecycleState.inactive);
        expect(frameworkHandlesBacks, <bool>[false]);
      },
      skip: kIsWeb, // [intended] predictive back is only native Android.
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}),
    );

    testWidgets(
      'WidgetsApp clears deferred back state if custom onNavigationNotification is provided',
      (WidgetTester tester) async {
        await setAppLifeCycleState(AppLifecycleState.resumed);

        late BuildContext currentContext;
        Widget buildApp({NotificationListenerCallback<NavigationNotification>? onNav}) {
          return WidgetsApp(
            color: const Color(0xFF123456),
            onNavigationNotification: onNav,
            builder: (BuildContext context, Widget? child) {
              currentContext = context;
              return const Placeholder();
            },
          );
        }

        await tester.pumpWidget(buildApp());
        expect(frameworkHandlesBacks, isEmpty);

        await setAppLifeCycleState(AppLifecycleState.detached);
        const NavigationNotification(canHandlePop: true).dispatch(currentContext);
        expect(frameworkHandlesBacks, isEmpty);

        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[true]);
        frameworkHandlesBacks.clear();

        // Buffer a new notification while detached, swap to a custom
        // onNavigationNotification handler, and then swap back to the default
        // handler while still detached. didUpdateWidget must clear the buffered
        // value so resuming does not flush stale default state.
        await setAppLifeCycleState(AppLifecycleState.detached);
        const NavigationNotification(canHandlePop: false).dispatch(currentContext);
        expect(frameworkHandlesBacks, isEmpty);

        // AppLifecycleState.detached disables frame scheduling in
        // SchedulerBinding; resetInternalState() re-enables frames without
        // invoking didChangeAppLifecycleState so _WidgetsAppState remains
        // detached while pumpWidget runs didUpdateWidget.
        tester.binding.resetInternalState();
        await tester.pumpWidget(buildApp(onNav: (_) => true));
        await tester.pumpWidget(buildApp());
        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, isEmpty);
      },
      skip: kIsWeb, // [intended] predictive back is only native Android.
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}),
    );

    testWidgets(
      'WidgetsApp does not clobber newer direct SystemNavigator.setFrameworkHandlesBack on resume',
      (WidgetTester tester) async {
        // Pre-warmed engine (lifecycleState == null).
        tester.binding.resetInternalState();
        expect(tester.binding.lifecycleState, isNull);

        late BuildContext currentContext;
        await tester.pumpWidget(
          WidgetsApp(
            color: const Color(0xFF123456),
            builder: (BuildContext context, Widget? child) {
              currentContext = context;
              return const Placeholder();
            },
          ),
        );
        expect(frameworkHandlesBacks, isEmpty);

        // Buffer a deferred false notification while pre-warmed.
        const NavigationNotification(canHandlePop: false).dispatch(currentContext);
        expect(frameworkHandlesBacks, isEmpty);

        // Direct call sets true before attach/resume.
        await SystemNavigator.setFrameworkHandlesBack(true);
        expect(frameworkHandlesBacks, <bool>[true]);

        // Resuming must not overwrite the newer direct true with the stale buffered false.
        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[true]);

        // Verify the same ordering when detached.
        frameworkHandlesBacks.clear();
        await setAppLifeCycleState(AppLifecycleState.detached);
        const NavigationNotification(canHandlePop: false).dispatch(currentContext);
        expect(frameworkHandlesBacks, isEmpty);

        await SystemNavigator.setFrameworkHandlesBack(true);
        expect(frameworkHandlesBacks, <bool>[true]);

        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[true]);
      },
      skip: kIsWeb, // [intended] predictive back is only native Android.
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}),
    );

    testWidgets(
      'WidgetsApp flushes newer deferred NavigationNotification after direct SystemNavigator.setFrameworkHandlesBack',
      (WidgetTester tester) async {
        // Pre-warmed engine (lifecycleState == null).
        tester.binding.resetInternalState();
        expect(tester.binding.lifecycleState, isNull);

        late BuildContext currentContext;
        await tester.pumpWidget(
          WidgetsApp(
            color: const Color(0xFF123456),
            builder: (BuildContext context, Widget? child) {
              currentContext = context;
              return const Placeholder();
            },
          ),
        );

        // Direct call happens first while pre-warmed.
        await SystemNavigator.setFrameworkHandlesBack(true);
        expect(frameworkHandlesBacks, <bool>[true]);

        // A later NavigationNotification(false) is buffered while still pre-warmed.
        const NavigationNotification(canHandlePop: false).dispatch(currentContext);
        expect(frameworkHandlesBacks, <bool>[true]);

        // Resuming flushes the newer deferred false so false wins.
        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[true, false]);

        // Verify the same ordering when detached.
        frameworkHandlesBacks.clear();
        await setAppLifeCycleState(AppLifecycleState.detached);
        await SystemNavigator.setFrameworkHandlesBack(true);
        expect(frameworkHandlesBacks, <bool>[true]);

        const NavigationNotification(canHandlePop: false).dispatch(currentContext);
        expect(frameworkHandlesBacks, <bool>[true]);

        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[true, false]);
      },
      skip: kIsWeb, // [intended] predictive back is only native Android.
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}),
    );

    testWidgets(
      'Disposed pre-warmed WidgetsApp does not flush stale back state during lifecycle delivery',
      (WidgetTester tester) async {
        tester.binding.resetInternalState();
        expect(tester.binding.lifecycleState, isNull);

        // Register an observer BEFORE WidgetsApp so WidgetsBinding iterates it
        // first during handleAppLifecycleStateChanged (which uses a snapshot copy
        // of _observers).
        var replaced = false;
        final observer = _LifecycleCallbackObserver((AppLifecycleState state) {
          if (state == AppLifecycleState.resumed && !replaced) {
            replaced = true;
            // Synchronously unmount and finalize the pre-warmed WidgetsApp while
            // the lifecycle dispatch loop is still in flight.
            tester.binding.attachRootWidget(
              tester.binding.wrapWithDefaultView(const SizedBox.shrink()),
            );
            tester.binding.buildOwner!
              ..buildScope(tester.binding.rootElement!)
              ..finalizeTree();
          }
        });
        tester.binding.addObserver(observer);
        addTearDown(() => tester.binding.removeObserver(observer));

        await tester.pumpWidget(
          WidgetsApp(
            color: const Color(0xFF123456),
            pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
                PageRouteBuilder<T>(
                  settings: settings,
                  pageBuilder: (BuildContext context, _, _) => builder(context),
                ),
            home: const PopScope<void>(canPop: false, child: Placeholder()),
          ),
        );
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks, isEmpty);

        // Resuming runs our observer first, disposing WidgetsApp before
        // WidgetsBinding's snapshot loop reaches the disposed _WidgetsAppState.
        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(replaced, isTrue);
        expect(find.byType(WidgetsApp), findsNothing);
        expect(frameworkHandlesBacks, isEmpty);
      },
      skip: kIsWeb, // [intended] predictive back is only native Android.
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}),
    );

    testWidgets(
      'WidgetsApp flushes deferred multi-route PopScope state when pre-warmed engine attaches',
      (WidgetTester tester) async {
        tester.binding.resetInternalState();
        expect(tester.binding.lifecycleState, isNull);

        final navigatorKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          WidgetsApp(
            color: const Color(0xFF123456),
            navigatorKey: navigatorKey,
            pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
                PageRouteBuilder<T>(
                  settings: settings,
                  pageBuilder: (BuildContext context, _, _) => builder(context),
                ),
            home: const PopScope<void>(child: Placeholder()),
          ),
        );
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks, isEmpty);

        // Push a second route with PopScope(canPop: false) while still pre-warmed.
        navigatorKey.currentState!.push<void>(
          PageRouteBuilder<void>(
            pageBuilder: (BuildContext context, _, _) =>
                const PopScope<void>(canPop: false, child: Placeholder()),
          ),
        );
        await tester.pumpAndSettle();
        expect(frameworkHandlesBacks, isEmpty);

        // Attaching flushes true (two routes + PopScope(canPop: false)).
        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[true]);
      },
      skip: kIsWeb, // [intended] predictive back is only native Android.
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}),
    );

    testWidgets(
      'Nested WidgetsApps let newest deferred NavigationNotification win on resume',
      (WidgetTester tester) async {
        tester.binding.resetInternalState();
        expect(tester.binding.lifecycleState, isNull);

        late BuildContext outerContext;
        late BuildContext innerContext;
        await tester.pumpWidget(
          WidgetsApp(
            color: const Color(0xFF123456),
            builder: (BuildContext context, Widget? child) {
              outerContext = context;
              return WidgetsApp(
                color: const Color(0xFF654321),
                builder: (BuildContext context, Widget? child) {
                  innerContext = context;
                  return const Placeholder();
                },
              );
            },
          ),
        );
        const NavigationNotification(canHandlePop: false).dispatch(outerContext);
        const NavigationNotification(canHandlePop: true).dispatch(innerContext);
        expect(frameworkHandlesBacks, isEmpty);

        // Outer dispatches first, inner second: inner's newer true must not be
        // suppressed by outer's flush.
        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[false, true]);

        // Reverse order while detached: inner buffers true first, outer buffers false second.
        // Outer's newer false must win.
        frameworkHandlesBacks.clear();
        await setAppLifeCycleState(AppLifecycleState.detached);
        const NavigationNotification(canHandlePop: true).dispatch(innerContext);
        const NavigationNotification(canHandlePop: false).dispatch(outerContext);
        expect(frameworkHandlesBacks, isEmpty);

        await setAppLifeCycleState(AppLifecycleState.resumed);
        expect(frameworkHandlesBacks, <bool>[false]);
      },
      skip: kIsWeb, // [intended] predictive back is only native Android.
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.android}),
    );
  });

  testWidgets('WidgetsApp does not crash at zero area', (WidgetTester tester) async {
    await tester.pumpWidget(
      Center(
        child: SizedBox.shrink(
          child: WidgetsApp(builder: (_, _) => const Text('X'), color: const Color(0xFFAABBCC)),
        ),
      ),
    );
    expect(tester.getSize(find.byType(WidgetsApp)), Size.zero);
  });
}

typedef SimpleRouterDelegateBuilder = Widget Function(
  BuildContext context,
  RouteInformation information,
);
typedef SimpleNavigatorRouterDelegatePopPage<T> = bool Function(
  Route<T> route,
  T result,
  SimpleNavigatorRouterDelegate delegate,
);

class SelectAllSpy extends Action<SelectAllTextIntent> {
  bool invoked = false;
  @override
  void invoke(SelectAllTextIntent intent) {
    invoked = true;
  }
}

class CopySpy extends Action<CopySelectionTextIntent> {
  bool invoked = false;
  @override
  void invoke(CopySelectionTextIntent intent) {
    invoked = true;
  }
}

class PasteSpy extends Action<PasteTextIntent> {
  bool invoked = false;
  @override
  void invoke(PasteTextIntent intent) {
    invoked = true;
  }
}

class SimpleRouteInformationParser extends RouteInformationParser<RouteInformation> {
  SimpleRouteInformationParser();

  @override
  Future<RouteInformation> parseRouteInformation(RouteInformation information) {
    return SynchronousFuture<RouteInformation>(information);
  }

  @override
  RouteInformation restoreRouteInformation(RouteInformation configuration) {
    return configuration;
  }
}

class _TestRouterDelegate extends RouterDelegate<RouteInformation> with ChangeNotifier {
  _TestRouterDelegate({required this.builder, required this.onPopRoute});

  final Widget Function(BuildContext context, RouteInformation? information) builder;
  final ValueGetter<Future<bool>> onPopRoute;
  RouteInformation? _routeInformation;

  @override
  Future<void> setNewRoutePath(RouteInformation configuration) {
    _routeInformation = configuration;
    return SynchronousFuture<void>(null);
  }

  @override
  Future<bool> popRoute() => onPopRoute();

  @override
  Widget build(BuildContext context) => builder(context, _routeInformation);
}

class SimpleNavigatorRouterDelegate extends RouterDelegate<RouteInformation>
    with PopNavigatorRouterDelegateMixin<RouteInformation>, ChangeNotifier {
  SimpleNavigatorRouterDelegate({required this.builder, required this.onPopPage});

  @override
  GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  RouteInformation get routeInformation => _routeInformation;
  late RouteInformation _routeInformation;
  set routeInformation(RouteInformation newValue) {
    _routeInformation = newValue;
    notifyListeners();
  }

  final SimpleRouterDelegateBuilder builder;
  final SimpleNavigatorRouterDelegatePopPage<void> onPopPage;

  @override
  Future<void> setNewRoutePath(RouteInformation configuration) {
    _routeInformation = configuration;
    return SynchronousFuture<void>(null);
  }

  bool _handlePopPage(Route<void> route, void data) {
    return onPopPage(route, data, this);
  }

  @override
  Widget build(BuildContext context) {
    return Navigator(
      key: navigatorKey,
      onPopPage: _handlePopPage,
      pages: <Page<void>>[
        // We need at least two pages for the pop to propagate through.
        // Otherwise, the navigator will bubble the pop to the system navigator.
        const TestPage<void>(child: Text('base')),
        TestPage<void>(
          key: ValueKey<String>(routeInformation.uri.toString()),
          child: builder(context, routeInformation),
        ),
      ],
    );
  }
}

class TestLocalizationsDelegate extends LocalizationsDelegate<Object> {
  const TestLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'en';

  @override
  Future<Object> load(Locale locale) {
    return SynchronousFuture<Object>(const Object());
  }

  @override
  bool shouldReload(TestLocalizationsDelegate old) => false;
}

class _BasicCheckbox extends StatefulWidget {
  const _BasicCheckbox({required this.value, required this.onChanged, this.autofocus = false});

  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final bool autofocus;

  @override
  State<_BasicCheckbox> createState() => _BasicCheckboxState();
}

class _BasicCheckboxState extends State<_BasicCheckbox> {
  @override
  Widget build(BuildContext context) {
    return Actions(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onChanged?.call(!(widget.value ?? false));
            return null;
          },
        ),
      },
      child: Focus(autofocus: widget.autofocus, child: const SizedBox()),
    );
  }
}

class _LifecycleCallbackObserver with WidgetsBindingObserver {
  _LifecycleCallbackObserver(this.onLifecycleStateChanged);

  final ValueChanged<AppLifecycleState> onLifecycleStateChanged;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    onLifecycleStateChanged(state);
  }
}
