// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';

/// Flutter code sample for [InheritedWidget].

void main() {
  runApp(const MaterialApp(home: FrogColorExample()));
}

/// An inherited widget that provides a color to its descendants.
class FrogColor extends InheritedWidget {
  const FrogColor({super.key, required this.color, required super.child});

  final Color color;

  static FrogColor of(BuildContext context) {
    final FrogColor? result = context
        .dependOnInheritedWidgetOfExactType<FrogColor>();
    assert(result != null, 'No FrogColor found in context');
    return result!;
  }

  @override
  bool updateShouldNotify(FrogColor oldWidget) => color != oldWidget.color;
}

/// A stateful widget that updates the [FrogColor] inherited widget.
class FrogColorStateful extends StatefulWidget {
  const FrogColorStateful({super.key, required this.child});

  final Widget child;

  @override
  State<FrogColorStateful> createState() => _FrogColorStatefulState();
}

class _FrogColorStatefulState extends State<FrogColorStateful> {
  Color _color = Colors.green;

  void _changeColor() {
    setState(() {
      _color = _color == Colors.green ? Colors.red : Colors.green;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        FrogColor(color: _color, child: widget.child),
        ElevatedButton(
          onPressed: _changeColor,
          child: const Text('Change color'),
        ),
      ],
    );
  }
}

/// A widget that reads the color provided by [FrogColor].
class FrogColorConsumer extends StatelessWidget {
  const FrogColorConsumer({super.key});

  @override
  Widget build(BuildContext context) {
    final Color color = FrogColor.of(context).color;

    return ColoredBox(
      color: color,
      child: const SizedBox(width: 100, height: 100),
    );
  }
}

/// Demonstrates updating an [InheritedWidget] from a [StatefulWidget].
class FrogColorExample extends StatelessWidget {
  const FrogColorExample({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('InheritedWidget example')),
      body: Center(child: FrogColorStateful(child: const FrogColorConsumer())),
    );
  }
}
