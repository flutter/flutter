// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'page.dart';

class WindowManagerIntegrationsPage extends PageWidget {
  const WindowManagerIntegrationsPage({super.key})
    : super('Window Manager Integrations Tests', const ValueKey<String>('WmIntegrationsListTile'));

  @override
  Widget build(BuildContext context) => const WindowManagerBody();
}

class WindowManagerBody extends StatefulWidget {
  const WindowManagerBody({super.key});

  @override
  State<WindowManagerBody> createState() => WindowManagerBodyState();
}

enum _LastTestStatus { pending, success, error }

class WindowManagerBodyState extends State<WindowManagerBody> {
  static const String _windowAddedStatus = 'Window added';

  MethodChannel? viewChannel;
  _LastTestStatus _lastTestStatus = _LastTestStatus.pending;
  String? lastError;
  String? windowStatus;
  int windowClickCount = 0;

  @override
  void dispose() {
    viewChannel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Window Manager Integrations')),
      body: Column(
        children: <Widget>[
          SizedBox(
            height: 300,
            child: AndroidView(
              key: const ValueKey<String>('PlatformView'),
              viewType: 'simple_virtual_display_view',
              onPlatformViewCreated: onPlatformViewCreated,
            ),
          ),
          if (_lastTestStatus != _LastTestStatus.pending) _statusWidget(),
          if (viewChannel != null) ...<Widget>[
            ElevatedButton(
              key: const ValueKey<String>('ShowAlertDialog'),
              onPressed: onShowAlertDialogPressed,
              child: const Text('SHOW ALERT DIALOG'),
            ),
            Row(
              children: <Widget>[
                ElevatedButton(
                  key: const ValueKey<String>('AddWindow'),
                  onPressed: onAddWindowPressed,
                  child: const Text('ADD WINDOW'),
                ),
                if (windowStatus != null)
                  Flexible(child: Text(windowStatus!, key: const ValueKey<String>('WindowStatus'))),
                if (windowClickCount > 0)
                  Text(
                    'Click count: $windowClickCount',
                    key: const ValueKey<String>('WindowClickCount'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _statusWidget() {
    assert(_lastTestStatus != _LastTestStatus.pending);
    final String? message = _lastTestStatus == _LastTestStatus.success ? 'Success' : lastError;
    return ColoredBox(
      color: _lastTestStatus == _LastTestStatus.success ? Colors.green : Colors.red,
      child: Text(
        message!,
        key: const ValueKey<String>('Status'),
        style: TextStyle(color: _lastTestStatus == _LastTestStatus.error ? Colors.yellow : null),
      ),
    );
  }

  Future<void> onShowAlertDialogPressed() async {
    if (_lastTestStatus != _LastTestStatus.pending) {
      setState(() {
        _lastTestStatus = _LastTestStatus.pending;
      });
    }
    try {
      await viewChannel?.invokeMethod<void>('showAndHideAlertDialog');
      setState(() {
        _lastTestStatus = _LastTestStatus.success;
      });
    } catch (e) {
      setState(() {
        _lastTestStatus = _LastTestStatus.error;
        lastError = '$e';
      });
    }
  }

  Future<void> onAddWindowPressed() async {
    final MethodChannel? channel = viewChannel;
    if (channel == null) {
      setState(() {
        windowStatus = 'Error: Platform view channel is not initialized';
      });
      return;
    }
    if (windowStatus != null) {
      setState(() {
        windowStatus = null;
      });
    }
    try {
      await channel.invokeMethod<void>('addWindow');
      if (!mounted) {
        return;
      }
      setState(() {
        windowStatus = _windowAddedStatus;
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        windowStatus = 'Error: $e';
      });
    }
  }

  Future<void> _onViewMethodCall(MethodCall call) async {
    if (call.method == 'onWindowClicked' && mounted) {
      setState(() {
        windowStatus = null;
        windowClickCount++;
      });
    }
  }

  void onPlatformViewCreated(int id) {
    final channel = MethodChannel('simple_view/$id')..setMethodCallHandler(_onViewMethodCall);
    setState(() {
      viewChannel = channel;
    });
  }
}
