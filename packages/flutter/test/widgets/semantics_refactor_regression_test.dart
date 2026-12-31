// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('unchanged semantics child updates its transform when reparented', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    final enabled = ValueNotifier<bool>(false);
    addTearDown(enabled.dispose);
    final childKey = UniqueKey();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Semantics(
          container: true,
          child: SizedBox(
            width: 400,
            height: 400,
            child: Stack(
              children: <Widget>[
                Positioned(
                  left: 100,
                  top: 200,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: enabled,
                    child: GestureDetector(
                      onTap: () {},
                      child: Semantics(
                        key: childKey,
                        container: true,
                        button: true,
                        enabled: true,
                        child: const SizedBox(width: 70, height: 36),
                      ),
                    ),
                    builder: (BuildContext context, bool value, Widget? child) {
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          GestureDetector(
                            onTap: value ? () {} : null,
                            child: Semantics(
                              container: true,
                              button: true,
                              enabled: value,
                              child: const SizedBox(width: 40, height: 36),
                            ),
                          ),
                          child!,
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final SemanticsNode node = tester.getSemantics(find.byKey(childKey));
    final SemanticsNode? originalParent = node.parent;
    expect(node.transform?.storage[12], 140);
    expect(node.transform?.storage[13], 200);

    // Adding a sibling tap action inserts a semantics parent around the stable child.
    enabled.value = true;
    await tester.pump();

    expect(tester.getSemantics(find.byKey(childKey)), same(node));
    expect(node.parent, isNot(same(originalParent)));
    expect(node.transform, isNull);

    enabled.value = false;
    await tester.pump();

    expect(tester.getSemantics(find.byKey(childKey)), same(node));
    expect(node.parent, same(originalParent));
    expect(node.transform?.storage[12], 140);
    expect(node.transform?.storage[13], 200);
    handle.dispose();
  });

  testWidgets('finder does not return dirty semantics nodes', (WidgetTester tester) async {
    final key1 = UniqueKey();
    final key2 = UniqueKey();
    const label = 'label';
    // not merged
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Semantics(
          key: key1,
          label: label,
          container: true,
          child: Semantics(
            key: key2,
            label: label,
            container: true,
            child: const SizedBox(width: 100, height: 100),
          ),
        ),
      ),
    );

    expect(find.bySemanticsLabel(label), findsExactly(2));

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        // key2 widget should merge up to key1, its dirty cached semantics node
        // should not show up in the finder.
        child: Semantics(
          key: key1,
          container: true,
          child: Semantics(key: key2, label: label, child: const SizedBox(width: 100, height: 100)),
        ),
      ),
    );
    expect(find.bySemanticsLabel(label), findsOneWidget);
  });
}
