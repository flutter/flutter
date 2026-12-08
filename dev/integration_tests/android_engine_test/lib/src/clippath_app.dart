// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';

/// Enum to represent the different clipper types that can be toggled in the
/// platform view `ClipPath` test apps.
enum ClipperType { triangle, cubicWave, overlappingNonZero, overlappingEvenOdd }

// Background and platform view square dimensions (logical pixels) inside the
// ClipOval so that the green underlay extends past the red platform view and
// clearly reveals clip boundaries.
const double _kBackgroundSquareDimension = 500.0;
const double _kPlatformViewSquareDimension = 400.0;

// Spacing around the row of clipper toggle buttons (logical pixels).
const double _kControlsPadding = 8.0;
const double _kControlsSpacing = 8.0;
const double _kControlsRunSpacing = 4.0;

/// Shared test app that wraps [platformView] in an inner `ClipOval` and one or
/// more toggleable `ClipPath` widgets.
///
/// Used by both Classic Hybrid Composition (`initExpensiveAndroidView`) and
/// HCPP (`initHybridAndroidView`) driver tests to verify `ClipPath` parity.
class ClipperToggleApp extends StatelessWidget {
  const ClipperToggleApp({super.key, required this.platformView});

  final Widget platformView;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData(elevatedButtonTheme: const ElevatedButtonThemeData()),
      home: ClipperHomePage(platformView: platformView),
    );
  }
}

class ClipperHomePage extends StatefulWidget {
  const ClipperHomePage({super.key, required this.platformView});

  final Widget platformView;

  @override
  State<ClipperHomePage> createState() => _ClipperHomePageState();
}

class _ClipperHomePageState extends State<ClipperHomePage> {
  // State map to track which clippers are active.
  // Initialize all clippers to off (false).
  final Map<ClipperType, bool> _clipperStates = <ClipperType, bool>{
    for (final ClipperType type in ClipperType.values) type: false,
  };

  // Instantiate clippers (keep these readily available).
  final Map<ClipperType, CustomClipper<Path>> _clippers = <ClipperType, CustomClipper<Path>>{
    ClipperType.triangle: TriangleClipper(),
    ClipperType.cubicWave: CubicWaveClipper(),
    ClipperType.overlappingNonZero: OverlappingRectClipper(fillType: PathFillType.nonZero),
    ClipperType.overlappingEvenOdd: OverlappingRectClipper(fillType: PathFillType.evenOdd),
  };

  // Define the order in which clippers will be nested (outermost to innermost).
  // The build logic will apply them in this sequence.
  final List<ClipperType> _clipperNestingOrder = <ClipperType>[
    ClipperType.triangle,
    ClipperType.cubicWave,
    ClipperType.overlappingNonZero,
    ClipperType.overlappingEvenOdd,
  ];

  // Method to toggle the state of a specific clipper.
  void _toggleClipper(ClipperType type) {
    setState(() {
      _clipperStates[type] = !(_clipperStates[type] ?? false);
    });
  }

  // Helper function to build the potentially nested ClipPath structure.
  Widget _buildClippedContent(Widget child) {
    var currentChild = child;
    // Iterate through the defined nesting order.
    for (final ClipperType clipperType in _clipperNestingOrder) {
      // If the clipper is active in the state map, wrap the current widget.
      if (_clipperStates[clipperType] ?? false) {
        currentChild = ClipPath(
          clipper: _clippers[clipperType], // Get the clipper instance.
          child: currentChild, // Wrap the previously built widget.
        );
      }
    }
    return currentChild; // Return the final potentially nested structure.
  }

  @override
  Widget build(BuildContext context) {
    // Content that will be clipped.
    final Widget contentToClip = ClipOval(
      // Inner ClipOval remains.
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          // Background.
          const SizedBox.square(
            dimension: _kBackgroundSquareDimension,
            child: ColoredBox(color: Colors.green),
          ),
          SizedBox.square(dimension: _kPlatformViewSquareDimension, child: widget.platformView),
        ],
      ),
    );

    return Scaffold(
      body: Column(
        children: <Widget>[
          // Row of buttons to toggle each clipper.
          Padding(
            padding: const EdgeInsets.all(_kControlsPadding),
            child: Wrap(
              spacing: _kControlsSpacing,
              runSpacing: _kControlsRunSpacing,
              alignment: WrapAlignment.center,
              children: ClipperType.values.map((ClipperType type) {
                return ElevatedButton(
                  key: ValueKey<String>('clipper_button_${type.name}'), // Use enum name in key.
                  onPressed: () => _toggleClipper(type),
                  child: Text(type.name), // Display clipper name on button.
                );
              }).toList(),
            ),
          ),
          // Expanded takes remaining space for the clipped content.
          Expanded(
            // Dynamically build the clipped structure.
            child: _buildClippedContent(contentToClip),
          ),
        ],
      ),
    );
  }
}

// Clips to show the top portion of the area, with a cubic wave as the dividing
// line.
class CubicWaveClipper extends CustomClipper<Path> {
  // Normalized vertical position and cubic control-point ratios defining the wave.
  static const double _kWaveHeightFraction = 0.65;
  static const double _kFirstControlXFraction = 0.25;
  static const double _kFirstControlYScale = 0.8;
  static const double _kSecondControlXFraction = 0.75;
  static const double _kSecondControlYScale = 1.2;

  @override
  Path getClip(Size size) {
    final path = Path();
    // Closer to 1 moves the wave lower, closer to 0 moves it higher.
    final double waveHeight = size.height * _kWaveHeightFraction;

    path.lineTo(0, waveHeight);

    path.cubicTo(
      size.width * _kFirstControlXFraction,
      waveHeight * _kFirstControlYScale,
      size.width * _kSecondControlXFraction,
      waveHeight * _kSecondControlYScale,
      size.width,
      waveHeight,
    );

    path.lineTo(size.width, 0);
    path.lineTo(0, 0);

    path.close();
    return path;
  }

  @override
  bool shouldReclip(CustomClipper<Path> oldClipper) {
    return false;
  }
}

// Clips a triangle off the top left of the area.
class TriangleClipper extends CustomClipper<Path> {
  // Midpoint divisor placing the hypotenuse from (width/2, 0) to (0, height/2).
  static const double _kHalfDivisor = 2.0;

  @override
  Path getClip(Size size) {
    final path = Path();
    path.lineTo(0, size.height);
    path.lineTo(size.width, size.height);
    path.lineTo(size.width, 0);
    path.lineTo(size.width / _kHalfDivisor, 0);
    path.lineTo(0, size.height / _kHalfDivisor);
    path.lineTo(0, size.height);
    path.close();
    return path;
  }

  @override
  bool shouldReclip(CustomClipper<Path> oldClipper) {
    return false;
  }
}

// Clips based on two overlapping rectangles to distinguish nonZero vs evenOdd
// path fill types.
class OverlappingRectClipper extends CustomClipper<Path> {
  OverlappingRectClipper({required this.fillType});

  // Normalized rectangle size and offsets chosen so the two rects overlap by
  // 0.25 of the widget's width and height.
  static const double _kRectSizeFraction = 0.4;
  static const double _kFirstRectOffsetFraction = 0.1;
  static const double _kSecondRectOffsetFraction = 0.25;

  final PathFillType fillType;

  @override
  Path getClip(Size size) {
    // Note: Path coordinates are relative to the widget being clipped.
    final path = Path();

    // Define the two rectangles relative to the widget's size.
    final double rectWidth = size.width * _kRectSizeFraction;
    final double rectHeight = size.height * _kRectSizeFraction;
    final double offsetX1 = size.width * _kFirstRectOffsetFraction;
    final double offsetY1 = size.height * _kFirstRectOffsetFraction;
    final double offsetX2 = size.width * _kSecondRectOffsetFraction;
    final double offsetY2 = size.height * _kSecondRectOffsetFraction;

    final rect1 = Rect.fromLTWH(offsetX1, offsetY1, rectWidth, rectHeight);
    final rect2 = Rect.fromLTWH(offsetX2, offsetY2, rectWidth, rectHeight); // Overlaps rect1.

    // Add the rectangles to the path.
    path.addRect(rect1);
    path.addRect(rect2);

    path.fillType = fillType;

    return path;
  }

  @override
  bool shouldReclip(covariant OverlappingRectClipper oldClipper) {
    // Reclip only if the fillType changes.
    return oldClipper.fillType != fillType;
  }
}
