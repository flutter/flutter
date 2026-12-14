// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:engine_integration_golden_test/primitive_shape_main.dart' as primitive_shape;
import 'package:engine_integration_golden_test/text_main.dart' as text_main;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('renders primitive shapes', (WidgetTester tester) async {
    await tester.pumpWidget(const primitive_shape.PrimitiveShapeApp());
    await tester.pumpAndSettle();

    await expectLater(
      find.byKey(const Key('primitive_shape_canvas')),
      matchesGoldenFile('primitive_shape_canvas_snapshot.png'),
    );
  });

  testWidgets('renders text', (WidgetTester tester) async {
    await tester.pumpWidget(const text_main.TextRenderingApp());
    await GoogleFonts.pendingFonts();
    await tester.pumpAndSettle();

    await expectLater(
      find.byKey(const Key('text_rendering_canvas')),
      matchesGoldenFile('text_rendering_canvas_snapshot.png'),
    );
  });
}
