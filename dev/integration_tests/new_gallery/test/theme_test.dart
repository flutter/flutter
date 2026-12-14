// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gallery/themes/material_demo_theme_data.dart';

void main() {
  test('verify the activeColors of toggleable widget themes are set', () async {
    const primaryColor = Color(0xFF6200EE);
    final ThemeData themeData = MaterialDemoThemeData.themeData;

    expect(
      themeData.checkboxTheme.fillColor!.resolve(<WidgetState>{WidgetState.selected}),
      primaryColor,
    );
    expect(
      themeData.radioTheme.fillColor!.resolve(<WidgetState>{WidgetState.selected}),
      primaryColor,
    );
    expect(
      themeData.switchTheme.thumbColor!.resolve(<WidgetState>{WidgetState.selected}),
      primaryColor,
    );
    expect(
      themeData.switchTheme.trackColor!.resolve(<WidgetState>{WidgetState.selected}),
      primaryColor.withOpacity(0.5),
    );
  });
}
