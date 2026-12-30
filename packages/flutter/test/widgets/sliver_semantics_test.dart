// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'semantics_tester.dart';

void main() {
  setUp(() {
    debugResetSemanticsIdCounter();
  });

  testWidgets('excludeFromScrollable works correctly', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);

    const appBarExpandedHeight = 200.0;

    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    final listChildren = List<Widget>.generate(30, (int i) {
      return SizedBox(height: appBarExpandedHeight, child: Text('Item $i'));
    });
    await tester.pumpWidget(
      Semantics(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: const Locale('en', 'us'),
          delegates: const <LocalizationsDelegate<dynamic>>[DefaultWidgetsLocalizations.delegate],
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: MediaQuery(
              data: const MediaQueryData(),
              child: CustomScrollView(
                controller: scrollController,
                slivers: <Widget>[
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _TestSliverHeaderDelegate(
                      label: 'Semantics Test with Slivers',
                      maxExtent: appBarExpandedHeight,
                    ),
                  ),
                  SliverList.list(children: listChildren),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    // AppBar is child of node with semantic scroll actions.
    expect(
      semantics,
      hasSemantics(
        TestSemantics.root(
          children: <TestSemantics>[
            TestSemantics(
              textDirection: TextDirection.ltr,
              children: <TestSemantics>[
                TestSemantics(
                  children: <TestSemantics>[
                    TestSemantics(
                      children: <TestSemantics>[
                        TestSemantics(
                          children: <TestSemantics>[
                            TestSemantics(
                              flags: <SemanticsFlag>[
                                SemanticsFlag.namesRoute,
                                SemanticsFlag.isHeader,
                              ],
                              label: 'Semantics Test with Slivers',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                        TestSemantics(
                          flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                          actions: <SemanticsAction>[
                            SemanticsAction.scrollUp,
                            SemanticsAction.scrollToOffset,
                          ],
                          children: <TestSemantics>[
                            TestSemantics(label: 'Item 0', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 1', textDirection: TextDirection.ltr),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 2',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 3',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 4',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        ignoreRect: true,
        ignoreTransform: true,
        ignoreId: true,
      ),
    );

    // Scroll down far enough to reach the pinned state of the app bar.
    scrollController.jumpTo(appBarExpandedHeight);
    await tester.pump();

    // App bar is NOT a child of node with semantic scroll actions.
    expect(
      semantics,
      hasSemantics(
        TestSemantics.root(
          children: <TestSemantics>[
            TestSemantics(
              textDirection: TextDirection.ltr,
              children: <TestSemantics>[
                TestSemantics(
                  children: <TestSemantics>[
                    TestSemantics(
                      children: <TestSemantics>[
                        TestSemantics(
                          tags: <SemanticsTag>[RenderViewport.excludeFromScrolling],
                          children: <TestSemantics>[
                            TestSemantics(
                              flags: <SemanticsFlag>[
                                SemanticsFlag.namesRoute,
                                SemanticsFlag.isHeader,
                              ],
                              label: 'Semantics Test with Slivers',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                        TestSemantics(
                          actions: <SemanticsAction>[
                            SemanticsAction.scrollUp,
                            SemanticsAction.scrollDown,
                            SemanticsAction.scrollToOffset,
                          ],
                          flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                          children: <TestSemantics>[
                            TestSemantics(label: 'Item 0', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 1', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 2', textDirection: TextDirection.ltr),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 3',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 4',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 5',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        ignoreRect: true,
        ignoreTransform: true,
        ignoreId: true,
      ),
    );

    // Scroll halfway back to the top, app bar is no longer in pinned state.
    scrollController.jumpTo(appBarExpandedHeight / 2);
    await tester.pump();

    // AppBar is child of node with semantic scroll actions.
    expect(
      semantics,
      hasSemantics(
        TestSemantics.root(
          children: <TestSemantics>[
            TestSemantics(
              textDirection: TextDirection.ltr,
              children: <TestSemantics>[
                TestSemantics(
                  children: <TestSemantics>[
                    TestSemantics(
                      children: <TestSemantics>[
                        TestSemantics(
                          children: <TestSemantics>[
                            TestSemantics(
                              flags: <SemanticsFlag>[
                                SemanticsFlag.namesRoute,
                                SemanticsFlag.isHeader,
                              ],
                              label: 'Semantics Test with Slivers',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                        TestSemantics(
                          flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                          actions: <SemanticsAction>[
                            SemanticsAction.scrollUp,
                            SemanticsAction.scrollDown,
                            SemanticsAction.scrollToOffset,
                          ],
                          children: <TestSemantics>[
                            TestSemantics(label: 'Item 0', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 1', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 2', textDirection: TextDirection.ltr),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 3',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 4',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        ignoreRect: true,
        ignoreTransform: true,
        ignoreId: true,
      ),
    );

    semantics.dispose();
  });

  testWidgets('Offscreen sliver are hidden in semantics tree', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);

    const containerHeight = 200.0;

    final scrollController = ScrollController(initialScrollOffset: containerHeight * 1.5);
    addTearDown(scrollController.dispose);
    final slivers = List<Widget>.generate(30, (int i) {
      return SliverToBoxAdapter(
        child: SizedBox(
          height: containerHeight,
          child: Text('Item $i', textDirection: TextDirection.ltr),
        ),
      );
    });
    await tester.pumpWidget(
      Semantics(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: const Locale('en', 'us'),
          delegates: const <LocalizationsDelegate<dynamic>>[DefaultWidgetsLocalizations.delegate],
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                height: containerHeight,
                child: CustomScrollView(controller: scrollController, slivers: slivers),
              ),
            ),
          ),
        ),
      ),
    );

    expect(
      semantics,
      hasSemantics(
        TestSemantics.root(
          children: <TestSemantics>[
            TestSemantics(
              textDirection: TextDirection.ltr,
              children: <TestSemantics>[
                TestSemantics(
                  children: <TestSemantics>[
                    TestSemantics(
                      children: <TestSemantics>[
                        TestSemantics(
                          flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                          actions: <SemanticsAction>[
                            SemanticsAction.scrollUp,
                            SemanticsAction.scrollDown,
                            SemanticsAction.scrollToOffset,
                          ],
                          children: <TestSemantics>[
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 0',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(label: 'Item 1', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 2', textDirection: TextDirection.ltr),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 3',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        ignoreRect: true,
        ignoreTransform: true,
        ignoreId: true,
      ),
    );

    semantics.dispose();
  });

  testWidgets('SemanticsNodes of Slivers are in paint order', (WidgetTester tester) async {
    final semantics = SemanticsTester(tester);

    final slivers = List<Widget>.generate(5, (int i) {
      return SliverToBoxAdapter(child: SizedBox(height: 20.0, child: Text('Item $i')));
    });
    await tester.pumpWidget(
      Semantics(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: const Locale('en', 'us'),
          delegates: const <LocalizationsDelegate<dynamic>>[DefaultWidgetsLocalizations.delegate],
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: CustomScrollView(slivers: slivers),
          ),
        ),
      ),
    );

    expect(
      semantics,
      hasSemantics(
        TestSemantics.root(
          children: <TestSemantics>[
            TestSemantics(
              textDirection: TextDirection.ltr,
              children: <TestSemantics>[
                TestSemantics(
                  children: <TestSemantics>[
                    TestSemantics(
                      children: <TestSemantics>[
                        TestSemantics(
                          flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                          children: <TestSemantics>[
                            TestSemantics(label: 'Item 4', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 3', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 2', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 1', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 0', textDirection: TextDirection.ltr),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        ignoreRect: true,
        ignoreTransform: true,
        ignoreId: true,
        childOrder: DebugSemanticsDumpOrder.inverseHitTest,
      ),
    );

    semantics.dispose();
  });

  testWidgets(
    'SemanticsNodes of a sliver fully covered by another overlapping sliver are excluded',
    (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);

      final listChildren = List<Widget>.generate(10, (int i) {
        return SizedBox(height: 200.0, child: Text('Item $i', textDirection: TextDirection.ltr));
      });
      final controller = ScrollController(initialScrollOffset: 280.0);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Semantics(
          textDirection: TextDirection.ltr,
          child: Localizations(
            locale: const Locale('en', 'us'),
            delegates: const <LocalizationsDelegate<dynamic>>[DefaultWidgetsLocalizations.delegate],
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: MediaQuery(
                data: const MediaQueryData(),
                child: CustomScrollView(
                  slivers: <Widget>[
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: _TestSliverHeaderDelegate(label: 'AppBar'),
                    ),
                    SliverList.list(children: listChildren),
                  ],
                  controller: controller,
                ),
              ),
            ),
          ),
        ),
      );

      expect(
        semantics,
        hasSemantics(
          TestSemantics.root(
            children: <TestSemantics>[
              TestSemantics(
                textDirection: TextDirection.ltr,
                children: <TestSemantics>[
                  TestSemantics(
                    children: <TestSemantics>[
                      TestSemantics(
                        children: <TestSemantics>[
                          TestSemantics(
                            tags: <SemanticsTag>[RenderViewport.excludeFromScrolling],
                            children: <TestSemantics>[
                              TestSemantics(
                                flags: <SemanticsFlag>[
                                  SemanticsFlag.namesRoute,
                                  SemanticsFlag.isHeader,
                                ],
                                label: 'AppBar',
                                textDirection: TextDirection.ltr,
                              ),
                            ],
                          ),
                          TestSemantics(
                            actions: <SemanticsAction>[
                              SemanticsAction.scrollUp,
                              SemanticsAction.scrollDown,
                              SemanticsAction.scrollToOffset,
                            ],
                            flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                            children: <TestSemantics>[
                              TestSemantics(
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Item 0',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(label: 'Item 1', textDirection: TextDirection.ltr),
                              TestSemantics(label: 'Item 2', textDirection: TextDirection.ltr),
                              TestSemantics(label: 'Item 3', textDirection: TextDirection.ltr),
                              TestSemantics(
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Item 4',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Item 5',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Item 6',
                                textDirection: TextDirection.ltr,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          ignoreTransform: true,
          ignoreId: true,
          ignoreRect: true,
        ),
      );

      semantics.dispose();
    },
  );

  testWidgets('Slivers fully covered by another overlapping sliver are hidden', (
    WidgetTester tester,
  ) async {
    final semantics = SemanticsTester(tester);

    final controller = ScrollController(initialScrollOffset: 280.0);
    addTearDown(controller.dispose);
    final slivers = List<Widget>.generate(10, (int i) {
      return SliverToBoxAdapter(
        child: SizedBox(height: 200.0, child: Text('Item $i', textDirection: TextDirection.ltr)),
      );
    });
    await tester.pumpWidget(
      Semantics(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: const Locale('en', 'us'),
          delegates: const <LocalizationsDelegate<dynamic>>[DefaultWidgetsLocalizations.delegate],
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: MediaQuery(
              data: const MediaQueryData(),
              child: CustomScrollView(
                controller: controller,
                slivers: <Widget>[
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _TestSliverHeaderDelegate(label: 'AppBar'),
                  ),
                  ...slivers,
                ],
              ),
            ),
          ),
        ),
      ),
    );

    expect(
      semantics,
      hasSemantics(
        TestSemantics.root(
          children: <TestSemantics>[
            TestSemantics(
              textDirection: TextDirection.ltr,
              children: <TestSemantics>[
                TestSemantics(
                  children: <TestSemantics>[
                    TestSemantics(
                      children: <TestSemantics>[
                        TestSemantics(
                          tags: <SemanticsTag>[RenderViewport.excludeFromScrolling],
                          children: <TestSemantics>[
                            TestSemantics(
                              flags: <SemanticsFlag>[
                                SemanticsFlag.namesRoute,
                                SemanticsFlag.isHeader,
                              ],
                              label: 'AppBar',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                        TestSemantics(
                          actions: <SemanticsAction>[
                            SemanticsAction.scrollUp,
                            SemanticsAction.scrollDown,
                            SemanticsAction.scrollToOffset,
                          ],
                          flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                          children: <TestSemantics>[
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 0',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(label: 'Item 1', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 2', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 3', textDirection: TextDirection.ltr),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 4',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 5',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 6',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        ignoreTransform: true,
        ignoreRect: true,
        ignoreId: true,
      ),
    );

    semantics.dispose();
  });

  testWidgets(
    'SemanticsNodes of a sliver fully covered by another overlapping sliver are excluded (reverse)',
    (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);

      final listChildren = List<Widget>.generate(10, (int i) {
        return SizedBox(height: 200.0, child: Text('Item $i', textDirection: TextDirection.ltr));
      });
      final controller = ScrollController(initialScrollOffset: 280.0);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        Semantics(
          textDirection: TextDirection.ltr,
          child: Localizations(
            locale: const Locale('en', 'us'),
            delegates: const <LocalizationsDelegate<dynamic>>[DefaultWidgetsLocalizations.delegate],
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: MediaQuery(
                data: const MediaQueryData(),
                child: CustomScrollView(
                  reverse: true, // This is the important setting for this test.
                  slivers: <Widget>[
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: _TestSliverHeaderDelegate(label: 'AppBar'),
                    ),
                    SliverList.list(children: listChildren),
                  ],
                  controller: controller,
                ),
              ),
            ),
          ),
        ),
      );

      expect(
        semantics,
        hasSemantics(
          TestSemantics.root(
            children: <TestSemantics>[
              TestSemantics(
                textDirection: TextDirection.ltr,
                children: <TestSemantics>[
                  TestSemantics(
                    children: <TestSemantics>[
                      TestSemantics(
                        children: <TestSemantics>[
                          TestSemantics(
                            flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                            actions: <SemanticsAction>[
                              SemanticsAction.scrollUp,
                              SemanticsAction.scrollDown,
                              SemanticsAction.scrollToOffset,
                            ],
                            children: <TestSemantics>[
                              TestSemantics(
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Item 6',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Item 5',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Item 4',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(label: 'Item 3', textDirection: TextDirection.ltr),
                              TestSemantics(label: 'Item 2', textDirection: TextDirection.ltr),
                              TestSemantics(label: 'Item 1', textDirection: TextDirection.ltr),
                              TestSemantics(
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Item 0',
                                textDirection: TextDirection.ltr,
                              ),
                            ],
                          ),
                          TestSemantics(
                            tags: <SemanticsTag>[RenderViewport.excludeFromScrolling],
                            children: <TestSemantics>[
                              TestSemantics(
                                flags: <SemanticsFlag>[
                                  SemanticsFlag.namesRoute,
                                  SemanticsFlag.isHeader,
                                ],
                                label: 'AppBar',
                                textDirection: TextDirection.ltr,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          ignoreTransform: true,
          ignoreId: true,
          ignoreRect: true,
        ),
      );

      semantics.dispose();
    },
  );

  testWidgets('Slivers fully covered by another overlapping sliver are hidden (reverse)', (
    WidgetTester tester,
  ) async {
    final semantics = SemanticsTester(tester);

    final controller = ScrollController(initialScrollOffset: 280.0);
    addTearDown(controller.dispose);
    final slivers = List<Widget>.generate(10, (int i) {
      return SliverToBoxAdapter(
        child: SizedBox(height: 200.0, child: Text('Item $i', textDirection: TextDirection.ltr)),
      );
    });
    await tester.pumpWidget(
      Semantics(
        textDirection: TextDirection.ltr,
        child: Localizations(
          locale: const Locale('en', 'us'),
          delegates: const <LocalizationsDelegate<dynamic>>[DefaultWidgetsLocalizations.delegate],
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: MediaQuery(
              data: const MediaQueryData(),
              child: CustomScrollView(
                reverse: true, // This is the important setting for this test.
                controller: controller,
                slivers: <Widget>[
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _TestSliverHeaderDelegate(label: 'AppBar'),
                  ),
                  ...slivers,
                ],
              ),
            ),
          ),
        ),
      ),
    );

    expect(
      semantics,
      hasSemantics(
        TestSemantics.root(
          children: <TestSemantics>[
            TestSemantics(
              textDirection: TextDirection.ltr,
              children: <TestSemantics>[
                TestSemantics(
                  children: <TestSemantics>[
                    TestSemantics(
                      children: <TestSemantics>[
                        TestSemantics(
                          flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                          actions: <SemanticsAction>[
                            SemanticsAction.scrollUp,
                            SemanticsAction.scrollDown,
                            SemanticsAction.scrollToOffset,
                          ],
                          children: <TestSemantics>[
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 6',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 5',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 4',
                              textDirection: TextDirection.ltr,
                            ),
                            TestSemantics(label: 'Item 3', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 2', textDirection: TextDirection.ltr),
                            TestSemantics(label: 'Item 1', textDirection: TextDirection.ltr),
                            TestSemantics(
                              flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                              label: 'Item 0',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                        TestSemantics(
                          tags: <SemanticsTag>[RenderViewport.excludeFromScrolling],
                          children: <TestSemantics>[
                            TestSemantics(
                              flags: <SemanticsFlag>[
                                SemanticsFlag.namesRoute,
                                SemanticsFlag.isHeader,
                              ],
                              label: 'AppBar',
                              textDirection: TextDirection.ltr,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        ignoreTransform: true,
        ignoreId: true,
        ignoreRect: true,
      ),
    );

    semantics.dispose();
  });

  testWidgets(
    'Slivers fully covered by another overlapping sliver are hidden (with center sliver)',
    (WidgetTester tester) async {
      final semantics = SemanticsTester(tester);

      final controller = ScrollController(initialScrollOffset: 280.0);
      addTearDown(controller.dispose);
      final GlobalKey forwardAppBarKey = GlobalKey(debugLabel: 'forward app bar');
      final forwardChildren = List<Widget>.generate(10, (int i) {
        return SizedBox(
          height: 200.0,
          child: Text('Forward Item $i', textDirection: TextDirection.ltr),
        );
      });
      final backwardChildren = List<Widget>.generate(10, (int i) {
        return SizedBox(
          height: 200.0,
          child: Text('Backward Item $i', textDirection: TextDirection.ltr),
        );
      });
      await tester.pumpWidget(
        Semantics(
          textDirection: TextDirection.ltr,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Localizations(
              locale: const Locale('en', 'us'),
              delegates: const <LocalizationsDelegate<dynamic>>[
                DefaultWidgetsLocalizations.delegate,
              ],
              child: MediaQuery(
                data: const MediaQueryData(),
                child: Scrollable(
                  controller: controller,
                  viewportBuilder: (BuildContext context, ViewportOffset offset) {
                    return Viewport(
                      offset: offset,
                      center: forwardAppBarKey,
                      slivers: <Widget>[
                        SliverList.list(children: backwardChildren),
                        SliverPersistentHeader(
                          pinned: true,
                          delegate: _TestSliverHeaderDelegate(label: 'Backward app bar'),
                        ),
                        SliverPersistentHeader(
                          key: forwardAppBarKey,
                          pinned: true,
                          delegate: _TestSliverHeaderDelegate(label: 'Forward app bar'),
                        ),
                        SliverList.list(children: forwardChildren),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );

      // 'Forward Item 0' is covered by app bar.
      expect(
        semantics,
        hasSemantics(
          TestSemantics.root(
            children: <TestSemantics>[
              TestSemantics(
                textDirection: TextDirection.ltr,
                children: <TestSemantics>[
                  TestSemantics(
                    children: <TestSemantics>[
                      TestSemantics(
                        children: <TestSemantics>[
                          TestSemantics(
                            tags: <SemanticsTag>[
                              RenderViewport.excludeFromScrolling,
                              RenderViewport.useTwoPaneSemantics,
                            ],
                            children: <TestSemantics>[
                              TestSemantics(
                                flags: <SemanticsFlag>[
                                  SemanticsFlag.namesRoute,
                                  SemanticsFlag.isHeader,
                                ],
                                label: 'Forward app bar',
                                textDirection: TextDirection.ltr,
                              ),
                            ],
                          ),
                          TestSemantics(
                            actions: <SemanticsAction>[
                              SemanticsAction.scrollUp,
                              SemanticsAction.scrollDown,
                              SemanticsAction.scrollToOffset,
                            ],
                            flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                            children: <TestSemantics>[
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Backward Item 0',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Forward Item 0',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                label: 'Forward Item 1',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                label: 'Forward Item 2',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                label: 'Forward Item 3',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Forward Item 4',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Forward Item 5',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Forward Item 6',
                                textDirection: TextDirection.ltr,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          ignoreTransform: true,
          ignoreRect: true,
          ignoreId: true,
        ),
      );

      controller.jumpTo(-880.0);
      await tester.pumpAndSettle();

      // 'Backward Item 0' is covered by app bar.
      expect(
        semantics,
        hasSemantics(
          TestSemantics.root(
            children: <TestSemantics>[
              TestSemantics(
                textDirection: TextDirection.ltr,
                children: <TestSemantics>[
                  TestSemantics(
                    children: <TestSemantics>[
                      TestSemantics(
                        children: <TestSemantics>[
                          TestSemantics(
                            flags: <SemanticsFlag>[SemanticsFlag.hasImplicitScrolling],
                            actions: <SemanticsAction>[
                              SemanticsAction.scrollUp,
                              SemanticsAction.scrollDown,
                              SemanticsAction.scrollToOffset,
                            ],
                            children: <TestSemantics>[
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Backward Item 6',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Backward Item 5',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Backward Item 4',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                label: 'Backward Item 3',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                label: 'Backward Item 2',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                label: 'Backward Item 1',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Backward Item 0',
                                textDirection: TextDirection.ltr,
                              ),
                              TestSemantics(
                                tags: <SemanticsTag>[RenderViewport.useTwoPaneSemantics],
                                flags: <SemanticsFlag>[SemanticsFlag.isHidden],
                                label: 'Forward Item 0',
                                textDirection: TextDirection.ltr,
                              ),
                            ],
                          ),
                          TestSemantics(
                            tags: <SemanticsTag>[
                              RenderViewport.excludeFromScrolling,
                              RenderViewport.useTwoPaneSemantics,
                            ],
                            children: <TestSemantics>[
                              TestSemantics(
                                flags: <SemanticsFlag>[
                                  SemanticsFlag.namesRoute,
                                  SemanticsFlag.isHeader,
                                ],
                                label: 'Backward app bar',
                                textDirection: TextDirection.ltr,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          ignoreTransform: true,
          ignoreRect: true,
          ignoreId: true,
        ),
      );

      semantics.dispose();
    },
  );

  testWidgets(
    'SliverCrossAxisGroup does not visit unlaid-out children when a child sliver returns scrollOffsetCorrection',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();

      final controller = ScrollController(initialScrollOffset: 250.0);
      addTearDown(controller.dispose);
      var item1Height = 100.0;
      late StateSetter setState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setter) {
              setState = setter;
              return CustomScrollView(
                controller: controller,
                cacheExtent: 0.0,
                slivers: <Widget>[
                  SliverCrossAxisGroup(
                    slivers: <Widget>[
                      const SliverToBoxAdapter(child: SizedBox(height: 1000.0)),
                      SliverList.builder(
                        itemCount: 10,
                        itemBuilder: (BuildContext context, int index) {
                          return SizedBox(
                            key: ValueKey<int>(index),
                            height: index == 1 ? item1Height : 100.0,
                            child: Semantics(container: true, child: Text('Item $index')),
                          );
                        },
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      );

      // Mark item 2's non-boundary SizedBox layout-dirty, grow item 1 beyond
      // the 250px offset, and scroll back so SliverList returns early with
      // scrollOffsetCorrection.
      final RenderObject item2 = tester.renderObject(find.byKey(const ValueKey<int>(2)));
      item2.markNeedsLayout();
      setState(() {
        item1Height = 300.0;
      });
      controller.jumpTo(100.0);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(item2.debugNeedsLayout, isTrue);

      // A subsequent scroll resolves the correction and lays out item 2 cleanly,
      // restoring its semantics.
      controller.jumpTo(200.0);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(item2.debugNeedsLayout, isFalse);
      expect(find.semantics.byLabel('Item 2'), findsOne);
      handle.dispose();
    },
  );

  testWidgets(
    'SliverConstrainedCrossAxis with SliverEnsureSemantics does not visit unlaid-out children on scrollOffsetCorrection',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();

      final controller = ScrollController(initialScrollOffset: 250.0);
      addTearDown(controller.dispose);
      var item1Height = 100.0;
      late StateSetter setState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setter) {
              setState = setter;
              return CustomScrollView(
                controller: controller,
                cacheExtent: 0.0,
                slivers: <Widget>[
                  SliverEnsureSemantics(
                    sliver: SliverConstrainedCrossAxis(
                      maxExtent: 200.0,
                      sliver: SliverList.builder(
                        itemCount: 10,
                        itemBuilder: (BuildContext context, int index) {
                          return SizedBox(
                            key: ValueKey<int>(index),
                            height: index == 1 ? item1Height : 100.0,
                            child: Semantics(container: true, child: Text('Item $index')),
                          );
                        },
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );

      final RenderObject item2 = tester.renderObject(find.byKey(const ValueKey<int>(2)));
      item2.markNeedsLayout();
      setState(() {
        item1Height = 300.0;
      });
      controller.jumpTo(100.0);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(item2.debugNeedsLayout, isTrue);

      // A subsequent scroll resolves the correction and lays out item 2 cleanly,
      // restoring its semantics.
      controller.jumpTo(200.0);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(item2.debugNeedsLayout, isFalse);
      expect(find.semantics.byLabel('Item 2'), findsOne);
      handle.dispose();
    },
  );

  testWidgets(
    'RenderViewport exceeding maxLayoutCycles does not throw a secondary semantics error for unlaid-out trailing slivers',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();

      final controller = ScrollController(initialScrollOffset: 10300.0);
      addTearDown(controller.dispose);
      var earlyItemHeight = 100.0;
      late StateSetter setState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setter) {
              setState = setter;
              return CustomScrollView(
                controller: controller,
                cacheExtent: 0.0,
                slivers: <Widget>[
                  const SliverToBoxAdapter(child: SizedBox(height: 10000.0)),
                  SliverList.builder(
                    itemCount: 10,
                    itemBuilder: (BuildContext context, int index) {
                      return SizedBox(
                        height: index < 3 ? earlyItemHeight : 100.0,
                        child: Text('Item $index'),
                      );
                    },
                  ),
                  const SliverEnsureSemantics(
                    sliver: SliverToBoxAdapter(child: SizedBox(height: 100.0, child: Text('End'))),
                  ),
                ],
              );
            },
          ),
        ),
      );
      expect(tester.takeException(), isNull);

      // Mark trailing sliver dirty, grow items 0..2, and jump to 0 so Sliver 0
      // absorbs scrollOffsetCorrection and RenderViewport exhausts maxLayoutCycles.
      tester
          .renderObject(find.byType(SliverEnsureSemantics, skipOffstage: false))
          .markNeedsLayout();
      setState(() {
        earlyItemHeight = 150.0;
      });
      controller.jumpTo(0.0);
      final errors = <FlutterErrorDetails>[];
      final FlutterExceptionHandler? oldOnError = FlutterError.onError;
      try {
        FlutterError.onError = errors.add;
        await tester.pump();
      } finally {
        FlutterError.onError = oldOnError;
      }

      expect(
        tester
            .renderObject(find.byType(SliverEnsureSemantics, skipOffstage: false))
            .debugNeedsLayout,
        isTrue,
      );
      expect(errors, hasLength(1));
      expect(errors.single.exception.toString(), contains('maximum number of layout cycles'));
      handle.dispose();
    },
  );

  testWidgets(
    'SliverMainAxisGroup does not visit unlaid-out trailing slivers when an earlier child returns scrollOffsetCorrection',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();

      final controller = ScrollController(initialScrollOffset: 250.0);
      addTearDown(controller.dispose);
      var item1Height = 100.0;
      late StateSetter setState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setter) {
              setState = setter;
              return CustomScrollView(
                controller: controller,
                cacheExtent: 0.0,
                slivers: <Widget>[
                  SliverCrossAxisGroup(
                    slivers: <Widget>[
                      const SliverToBoxAdapter(child: SizedBox(height: 1500.0)),
                      SliverMainAxisGroup(
                        slivers: <Widget>[
                          SliverList.builder(
                            itemCount: 10,
                            itemBuilder: (BuildContext context, int index) {
                              return SizedBox(
                                height: index == 1 ? item1Height : 100.0,
                                child: Text('Item $index'),
                              );
                            },
                          ),
                          const SliverEnsureSemantics(
                            sliver: SliverToBoxAdapter(
                              child: SizedBox(height: 100.0, child: Text('Trailing')),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      );

      // Mark the trailing sliver dirty, then trigger scrollOffsetCorrection in
      // SliverList so SliverMainAxisGroup returns early before laying out the
      // trailing sliver.
      tester
          .renderObject(find.byType(SliverEnsureSemantics, skipOffstage: false))
          .markNeedsLayout();
      setState(() {
        item1Height = 300.0;
      });
      controller.jumpTo(100.0);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester
            .renderObject(find.byType(SliverEnsureSemantics, skipOffstage: false))
            .debugNeedsLayout,
        isTrue,
      );
      handle.dispose();
    },
  );

  testWidgets(
    'RenderSliver default visitChildrenForSemantics skips unlaid-out children when returning scrollOffsetCorrection',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      var requestCorrection = false;
      late StateSetter setState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setter) {
              setState = setter;
              return CustomScrollView(
                slivers: <Widget>[
                  SliverCrossAxisGroup(
                    slivers: <Widget>[
                      const SliverToBoxAdapter(child: SizedBox(height: 1000.0)),
                      _TestScrollOffsetCorrectionSliver(
                        requestCorrection: requestCorrection,
                        child: const SizedBox(
                          key: ValueKey<String>('sliver_child'),
                          height: 100.0,
                          child: Text('Sliver Child'),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      );

      final RenderObject sliverChild = tester.renderObject(
        find.byKey(const ValueKey<String>('sliver_child')),
      );
      sliverChild.markNeedsLayout();
      setState(() {
        requestCorrection = true;
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(sliverChild.debugNeedsLayout, isTrue);
      expect(find.semantics.byLabel('Sliver Child'), findsNothing);

      // Once scrollOffsetCorrection clears, the child lays out and rejoins
      // the semantics tree.
      setState(() {
        requestCorrection = false;
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(sliverChild.debugNeedsLayout, isFalse);
      expect(find.semantics.byLabel('Sliver Child'), findsOne);
      handle.dispose();
    },
  );

  testWidgets(
    'SliverOpacity and SliverFadeTransition skip child semantics when returning scrollOffsetCorrection',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      var requestCorrection = false;
      late StateSetter setState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setter) {
              setState = setter;
              return CustomScrollView(
                slivers: <Widget>[
                  SliverCrossAxisGroup(
                    slivers: <Widget>[
                      const SliverToBoxAdapter(child: SizedBox(height: 1000.0)),
                      SliverOpacity(
                        opacity: 1.0,
                        sliver: _TestScrollOffsetCorrectionSliver(
                          requestCorrection: requestCorrection,
                          semanticsLabel: 'Opacity Sliver',
                          child: const SizedBox(height: 100.0),
                        ),
                      ),
                      SliverFadeTransition(
                        opacity: const AlwaysStoppedAnimation<double>(1.0),
                        sliver: _TestScrollOffsetCorrectionSliver(
                          requestCorrection: requestCorrection,
                          semanticsLabel: 'Fade Sliver',
                          child: const SizedBox(height: 100.0),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      );

      expect(find.semantics.byLabel('Opacity Sliver'), findsOne);
      expect(find.semantics.byLabel('Fade Sliver'), findsOne);

      setState(() {
        requestCorrection = true;
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
      final visitedOpacity = <RenderObject>[];
      tester.renderObject(find.byType(SliverOpacity)).visitChildrenForSemantics(visitedOpacity.add);
      expect(visitedOpacity, isEmpty);
      final visitedFade = <RenderObject>[];
      tester
          .renderObject(find.byType(SliverFadeTransition))
          .visitChildrenForSemantics(visitedFade.add);
      expect(visitedFade, isEmpty);
      expect(find.semantics.byLabel('Opacity Sliver'), findsNothing);
      expect(find.semantics.byLabel('Fade Sliver'), findsNothing);

      setState(() {
        requestCorrection = false;
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
      visitedOpacity.clear();
      tester.renderObject(find.byType(SliverOpacity)).visitChildrenForSemantics(visitedOpacity.add);
      expect(visitedOpacity, hasLength(1));
      visitedFade.clear();
      tester
          .renderObject(find.byType(SliverFadeTransition))
          .visitChildrenForSemantics(visitedFade.add);
      expect(visitedFade, hasLength(1));
      expect(find.semantics.byLabel('Opacity Sliver'), findsOne);
      expect(find.semantics.byLabel('Fade Sliver'), findsOne);
      handle.dispose();
    },
  );

  testWidgets(
    'RenderSliverFillViewport with allowImplicitScrolling false skips children when returning scrollOffsetCorrection',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      var requestCorrection = false;
      late StateSetter setState;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: StatefulBuilder(
            builder: (BuildContext context, StateSetter setter) {
              setState = setter;
              return CustomScrollView(
                slivers: <Widget>[
                  SliverCrossAxisGroup(
                    slivers: <Widget>[
                      const SliverToBoxAdapter(child: SizedBox(height: 1000.0)),
                      _TestScrollOffsetCorrectionFillViewport(
                        requestCorrection: requestCorrection,
                        delegate: SliverChildListDelegate(const <Widget>[
                          Text('Page 0'),
                          Text('Page 1'),
                        ]),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      );

      expect(find.semantics.byLabel('Page 0'), findsOne);

      setState(() {
        requestCorrection = true;
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.semantics.byLabel('Page 0'), findsNothing);

      setState(() {
        requestCorrection = false;
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.semantics.byLabel('Page 0'), findsOne);
      handle.dispose();
    },
  );

  testWidgets(
    'SliverList lays out active siblings dirtied during child insertion and garbage collection',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final item0Relayout = ChangeNotifier();
      addTearDown(item0Relayout.dispose);
      final item1Relayout = ChangeNotifier();
      addTearDown(item1Relayout.dispose);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var spawned = false;
      var deactivated = false;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 200.0,
              height: 150.0,
              child: ListView.builder(
                controller: controller,
                cacheExtent: 0.0,
                itemCount: 10,
                itemBuilder: (BuildContext context, int index) {
                  if (index == 0) {
                    return _LifecycleNotifierWidget(
                      onDeactivate: () {
                        deactivated = true;
                        item1Relayout.notifyListeners();
                      },
                      child: CustomSingleChildLayout(
                        delegate: _FixedHeightRelayoutDelegate(item0Relayout),
                        child: const Text('Item 0'),
                      ),
                    );
                  }
                  if (index == 1) {
                    return CustomSingleChildLayout(
                      delegate: _FixedHeightRelayoutDelegate(item1Relayout),
                      child: const Text('Item 1'),
                    );
                  }
                  if (index == 2) {
                    return _LifecycleNotifierWidget(
                      onInit: () {
                        spawned = true;
                        item0Relayout.notifyListeners();
                      },
                      child: const SizedBox(height: 100.0, child: Text('Item 2')),
                    );
                  }
                  return SizedBox(height: 100.0, child: Text('Item $index'));
                },
              ),
            ),
          ),
        ),
      );
      expect(spawned, isFalse);
      expect(deactivated, isFalse);

      // Spawning item 2 dirties already-laid-out item 0.
      controller.jumpTo(60.0);
      await tester.pump();
      expect(spawned, isTrue);
      expect(tester.takeException(), isNull);

      // Garbage-collecting item 0 dirties surviving item 1 synchronously in
      // deactivate() during collectGarbage's layout callback.
      controller.jumpTo(120.0);
      await tester.pump();
      expect(deactivated, isTrue);
      expect(tester.takeException(), isNull);
      handle.dispose();
    },
  );

  testWidgets(
    'SliverList lays out lastChild when scrolling past all items dirties it during garbage collection',
    (WidgetTester tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final lastChildRelayout = ChangeNotifier();
      addTearDown(lastChildRelayout.dispose);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var deactivated = false;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 200.0,
              height: 150.0,
              child: CustomScrollView(
                controller: controller,
                cacheExtent: 0.0,
                slivers: <Widget>[
                  SliverCrossAxisGroup(
                    slivers: <Widget>[
                      const SliverToBoxAdapter(child: SizedBox(height: 1000.0)),
                      SliverList.builder(
                        itemCount: 2,
                        itemBuilder: (BuildContext context, int index) {
                          if (index == 0) {
                            return _LifecycleNotifierWidget(
                              onDeactivate: () {
                                deactivated = true;
                                lastChildRelayout.notifyListeners();
                              },
                              child: const SizedBox(height: 100.0, child: Text('Item 0')),
                            );
                          }
                          return CustomSingleChildLayout(
                            delegate: _FixedHeightRelayoutDelegate(lastChildRelayout),
                            child: const Text('Item 1'),
                          );
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(deactivated, isFalse);

      // Scroll past both items (total height 200) so SliverList takes its
      // leadingGarbage == childCount early-return path while keeping Item 1.
      controller.jumpTo(300.0);
      await tester.pump();
      expect(deactivated, isTrue);
      expect(tester.takeException(), isNull);
      handle.dispose();
    },
  );
}

class _TestScrollOffsetCorrectionSliver extends SingleChildRenderObjectWidget {
  const _TestScrollOffsetCorrectionSliver({
    required this.requestCorrection,
    this.semanticsLabel,
    super.child,
  });

  final bool requestCorrection;
  final String? semanticsLabel;

  @override
  _RenderTestScrollOffsetCorrectionSliver createRenderObject(BuildContext context) {
    return _RenderTestScrollOffsetCorrectionSliver(
      requestCorrection: requestCorrection,
      semanticsLabel: semanticsLabel,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTestScrollOffsetCorrectionSliver renderObject,
  ) {
    renderObject
      ..requestCorrection = requestCorrection
      ..semanticsLabel = semanticsLabel;
  }
}

class _RenderTestScrollOffsetCorrectionSliver extends RenderSliverToBoxAdapter {
  _RenderTestScrollOffsetCorrectionSliver({required this._requestCorrection, this._semanticsLabel});

  bool get requestCorrection => _requestCorrection;
  bool _requestCorrection;
  set requestCorrection(bool value) {
    if (_requestCorrection == value) {
      return;
    }
    _requestCorrection = value;
    markNeedsLayout();
  }

  String? get semanticsLabel => _semanticsLabel;
  String? _semanticsLabel;
  set semanticsLabel(String? value) {
    if (_semanticsLabel == value) {
      return;
    }
    _semanticsLabel = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    if (semanticsLabel != null) {
      config.isSemanticBoundary = true;
      config.label = semanticsLabel!;
      config.textDirection = TextDirection.ltr;
    }
  }

  @override
  void performLayout() {
    if (requestCorrection) {
      geometry = const SliverGeometry(scrollOffsetCorrection: 10.0);
      return;
    }
    super.performLayout();
  }
}

class _TestScrollOffsetCorrectionFillViewport extends SliverMultiBoxAdaptorWidget {
  const _TestScrollOffsetCorrectionFillViewport({
    required this.requestCorrection,
    required super.delegate,
  });

  final bool requestCorrection;

  @override
  _RenderTestScrollOffsetCorrectionFillViewport createRenderObject(BuildContext context) {
    return _RenderTestScrollOffsetCorrectionFillViewport(
      childManager: context as SliverMultiBoxAdaptorElement,
      requestCorrection: requestCorrection,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTestScrollOffsetCorrectionFillViewport renderObject,
  ) {
    renderObject.requestCorrection = requestCorrection;
  }
}

class _RenderTestScrollOffsetCorrectionFillViewport extends RenderSliverFillViewport {
  _RenderTestScrollOffsetCorrectionFillViewport({
    required super.childManager,
    required this._requestCorrection,
  }) : super(allowImplicitScrolling: false);

  bool get requestCorrection => _requestCorrection;
  bool _requestCorrection;
  set requestCorrection(bool value) {
    if (_requestCorrection == value) {
      return;
    }
    _requestCorrection = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    if (requestCorrection) {
      geometry = const SliverGeometry(scrollOffsetCorrection: 10.0);
      return;
    }
    super.performLayout();
  }
}

class _LifecycleNotifierWidget extends StatefulWidget {
  const _LifecycleNotifierWidget({this.onInit, this.onDeactivate, required this.child});

  final VoidCallback? onInit;
  final VoidCallback? onDeactivate;
  final Widget child;

  @override
  State<_LifecycleNotifierWidget> createState() => _LifecycleNotifierWidgetState();
}

class _LifecycleNotifierWidgetState extends State<_LifecycleNotifierWidget> {
  @override
  void initState() {
    super.initState();
    widget.onInit?.call();
  }

  @override
  void deactivate() {
    widget.onDeactivate?.call();
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _FixedHeightRelayoutDelegate extends SingleChildLayoutDelegate {
  _FixedHeightRelayoutDelegate(Listenable relayout) : super(relayout: relayout);

  @override
  Size getSize(BoxConstraints constraints) => Size(constraints.maxWidth, 100.0);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tight(Size(constraints.maxWidth, 100.0));

  @override
  bool shouldRelayout(_FixedHeightRelayoutDelegate oldDelegate) => false;
}

/// Minimal [SliverPersistentHeaderDelegate] used as a non-Material replacement
/// for `SliverAppBar` in these tests. Produces the same `namesRoute + isHeader`
/// semantics that a Material app bar title emits on Android.
class _TestSliverHeaderDelegate extends SliverPersistentHeaderDelegate {
  _TestSliverHeaderDelegate({required this.label, this.maxExtent = 100.0});

  final String label;

  @override
  final double maxExtent;

  @override
  double get minExtent => 56.0;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    return SizedBox.expand(
      child: Align(
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          child: Semantics(
            namesRoute: true,
            header: true,
            child: Text(label, textDirection: TextDirection.ltr),
          ),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(_TestSliverHeaderDelegate oldDelegate) =>
      oldDelegate.label != label || oldDelegate.maxExtent != maxExtent;
}
