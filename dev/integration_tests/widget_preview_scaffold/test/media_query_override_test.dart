// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/widget_previews.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart';
import 'package:widget_preview_scaffold/src/widget_preview_rendering.dart';

import 'utils/widget_preview_scaffold_test_utils.dart';

const _previewWidth = 360.0;
const _previewHeight = 240.0;
const _defaultViewportWidth = 800.0;
const _defaultViewportHeight = 600.0;

void main() {
  const cases = <(String, Size, Size)>[
    (
      'Size.fromWidth',
      Size.fromWidth(_previewWidth),
      Size(_previewWidth, _defaultViewportHeight),
    ),
    (
      'Size.fromHeight',
      Size.fromHeight(_previewHeight),
      Size(_defaultViewportWidth, _previewHeight),
    ),
  ];

  for (final (label, previewSize, expectedSize) in cases) {
    testWidgets(
      '$WidgetPreviewMediaQueryOverride preserves finite dimensions for $label',
      (WidgetTester tester) async {
        Size? observedSize;
        final controller = FakeWidgetPreviewScaffoldController();
        await tester.pumpWidget(
          WidgetPreviewerWidgetScaffolding(
            child: WidgetPreviewWidget(
              controller: controller,
              preview: WidgetPreview.test(
                builder: () => Builder(
                  builder: (BuildContext context) {
                    observedSize = MediaQuery.sizeOf(context);
                    return const SizedBox.shrink();
                  },
                ),
                previewData: Preview(size: previewSize),
              ),
            ),
          ),
        );

        expect(observedSize, expectedSize);
      },
    );
  }
}
