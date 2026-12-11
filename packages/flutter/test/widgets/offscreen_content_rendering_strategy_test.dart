// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const int _itemCount = 200;
const double _itemExtent = 100.0;

class _Item extends StatelessWidget {
  const _Item(this.index);

  final int index;

  @override
  Widget build(BuildContext context) => Text('item $index');
}

Widget _list({Key? key}) {
  return ListView.builder(
    key: key,
    itemCount: _itemCount,
    itemExtent: _itemExtent,
    itemBuilder: (BuildContext context, int index) => _Item(index),
  );
}

Widget _app({OffscreenRenderingPolicy? policy, Widget? child}) {
  Widget result = child ?? _list();
  if (policy != null) {
    result = OffscreenContentRenderingStrategy(policy: policy, child: result);
  }
  return Directionality(textDirection: TextDirection.ltr, child: result);
}

int _builtItems([Finder? within]) {
  final Finder items = find.byType(_Item, skipOffstage: false);
  if (within == null) {
    return items.evaluate().length;
  }
  return find.descendant(of: within, matching: items, skipOffstage: false).evaluate().length;
}

void main() {
  // The test surface is 800 by 600, so a viewport shows 6 items.

  testWidgets('a list is lazy when there is no strategy', (WidgetTester tester) async {
    await tester.pumpWidget(_app());

    // The viewport and the default cache extent after it.
    expect(_builtItems(), 11);
  });

  testWidgets('a lazy policy does not change the list', (WidgetTester tester) async {
    await tester.pumpWidget(_app(policy: const OffscreenRenderingPolicy.lazy()));

    expect(_builtItems(), 11);
  });

  testWidgets('an eager policy builds five viewports after the viewport by default', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_app(policy: const OffscreenRenderingPolicy.eager()));

    // 600 pixels of viewport and 5 * 600 pixels of cache.
    expect(_builtItems(), 36);
    expect(_builtItems(), lessThan(_itemCount));
  });

  testWidgets('an eager policy uses the given cache extent', (WidgetTester tester) async {
    await tester.pumpWidget(
      _app(
        policy: const OffscreenRenderingPolicy.eager(cacheExtent: ScrollCacheExtent.pixels(2000.0)),
      ),
    );

    expect(_builtItems(), 26);
  });

  testWidgets('a large cache extent builds every item', (WidgetTester tester) async {
    await tester.pumpWidget(
      _app(
        policy: const OffscreenRenderingPolicy.eager(
          cacheExtent: ScrollCacheExtent.pixels(_itemCount * _itemExtent),
        ),
      ),
    );

    expect(_builtItems(), _itemCount);
  });

  testWidgets('the list follows a change of the policy', (WidgetTester tester) async {
    await tester.pumpWidget(_app(policy: const OffscreenRenderingPolicy.lazy()));
    expect(_builtItems(), 11);

    await tester.pumpWidget(_app(policy: const OffscreenRenderingPolicy.eager()));
    expect(_builtItems(), 36);

    await tester.pumpWidget(_app(policy: const OffscreenRenderingPolicy.lazy()));
    expect(_builtItems(), 11);
  });

  testWidgets('an eager policy builds items before the viewport too', (WidgetTester tester) async {
    final controller = ScrollController(initialScrollOffset: 10000.0);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _app(
        policy: const OffscreenRenderingPolicy.eager(),
        child: ListView.builder(
          controller: controller,
          itemCount: _itemCount,
          itemExtent: _itemExtent,
          itemBuilder: (BuildContext context, int index) => _Item(index),
        ),
      ),
    );

    // 3000 pixels before, 600 pixels of viewport and 3000 pixels after.
    expect(_builtItems(), 66);
  });

  testWidgets('the closest strategy wins', (WidgetTester tester) async {
    const eagerKey = Key('eager');
    const lazyKey = Key('lazy');

    await tester.pumpWidget(
      _app(
        policy: const OffscreenRenderingPolicy.eager(),
        child: Column(
          children: <Widget>[
            Expanded(child: _list(key: eagerKey)),
            Expanded(
              child: OffscreenContentRenderingStrategy(
                policy: const OffscreenRenderingPolicy.lazy(),
                child: _list(key: lazyKey),
              ),
            ),
          ],
        ),
      ),
    );

    // Each list is 300 pixels tall. The eager one adds 5 * 300 pixels of
    // cache, and the lazy one adds the default cache extent.
    expect(_builtItems(find.byKey(eagerKey)), 18);
    expect(_builtItems(find.byKey(lazyKey)), 6);
  });

  testWidgets('a shrink-wrapping list follows the policy', (WidgetTester tester) async {
    Widget build(OffscreenRenderingPolicy policy) {
      return _app(
        policy: policy,
        child: Align(
          alignment: Alignment.topCenter,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: _itemCount,
            itemExtent: _itemExtent,
            itemBuilder: (BuildContext context, int index) => _Item(index),
          ),
        ),
      );
    }

    await tester.pumpWidget(build(const OffscreenRenderingPolicy.lazy()));
    expect(_builtItems(), 11);

    await tester.pumpWidget(build(const OffscreenRenderingPolicy.eager()));
    expect(_builtItems(), 36);
  });

  test('policies compare by value', () {
    expect(const OffscreenRenderingPolicy.lazy(), const OffscreenRenderingPolicy.lazy());
    expect(const OffscreenRenderingPolicy.eager(), const OffscreenRenderingPolicy.eager());
    expect(
      const OffscreenRenderingPolicy.eager(),
      isNot(const OffscreenRenderingPolicy.eager(cacheExtent: ScrollCacheExtent.pixels(10.0))),
    );
    expect(const OffscreenRenderingPolicy.lazy(), isNot(const OffscreenRenderingPolicy.eager()));
    expect(const OffscreenRenderingPolicy.lazy().cacheExtent, isNull);
    expect(
      const OffscreenRenderingPolicy.eager().cacheExtent,
      const ScrollCacheExtent.viewport(5.0),
    );
  });
}
