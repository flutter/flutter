// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';

// Translucent and opaque alpha levels toggled by the opacity driver tests.
const double _kTranslucentOpacity = 0.3;
const double _kFullOpacity = 1.0;

// Background and platform view square dimensions (logical pixels) so the green
// underlay frames the red platform view and both reflect the same opacity.
const double _kBackgroundSquareDimension = 300.0;
const double _kPlatformViewSquareDimension = 200.0;

/// Shared test app that wraps [platformView] in a toggleable [Opacity] widget.
///
/// Used by both Classic Hybrid Composition (`initExpensiveAndroidView`) and
/// HCPP (`initHybridAndroidView`) driver tests to verify `Opacity` parity.
final class OpacityToggleApp extends StatefulWidget {
  const OpacityToggleApp({super.key, required this.platformView});

  final Widget platformView;

  @override
  State<OpacityToggleApp> createState() => _OpacityToggleAppState();
}

class _OpacityToggleAppState extends State<OpacityToggleApp> {
  double _opacity = _kTranslucentOpacity;

  void _toggleOpacity() {
    setState(() {
      if (_opacity == _kFullOpacity) {
        _opacity = _kTranslucentOpacity;
      } else {
        _opacity = _kFullOpacity;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Opacity(
        opacity: _opacity,
        child: ColoredBox(
          color: Colors.white,
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              TextButton(
                key: const ValueKey<String>('ToggleOpacity'),
                onPressed: _toggleOpacity,
                child: const SizedBox.square(
                  dimension: _kBackgroundSquareDimension,
                  child: ColoredBox(color: Colors.green),
                ),
              ),
              SizedBox.square(dimension: _kPlatformViewSquareDimension, child: widget.platformView),
            ],
          ),
        ),
      ),
    );
  }
}
