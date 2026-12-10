// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widget_previews.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:widget_preview_scaffold/src/controls.dart';
import 'package:widget_preview_scaffold/src/utils.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart';
import 'package:widget_preview_scaffold/src/widget_preview_rendering.dart';
import 'package:widget_preview_scaffold/src/widget_preview_scaffold_controller.dart';

import 'utils/widget_preview_scaffold_test_utils.dart';

List<Map<String, Object?>> _previewEntries(PreviewListResponse response) =>
    (response.toJson()['previews']! as List<Object?>)
        .cast<Map<String, Object?>>();

List<WidgetPreview> _controllerPreviews(
  WidgetPreviewScaffoldController controller,
) => <WidgetPreview>[
  for (final WidgetPreviewGroup group
      in controller.filteredPreviewSetListenable.value)
    ...group.previews,
];

class _ThrowingBuildWidget extends StatelessWidget {
  const _ThrowingBuildWidget({required this.shouldThrow});

  final bool shouldThrow;

  @override
  Widget build(BuildContext context) {
    if (shouldThrow) {
      throw StateError('descendant build failure');
    }
    return const Text('Recovered from build failure');
  }
}

class _ThrowingLayoutWidget extends LeafRenderObjectWidget {
  const _ThrowingLayoutWidget();

  @override
  RenderObject createRenderObject(BuildContext context) => _ThrowingRenderBox();
}

class _ThrowingRenderBox extends RenderBox {
  @override
  void performLayout() {
    throw StateError('custom layout failure');
  }
}

class _PrunerHolder {
  var calls = 0;

  void prune() {
    calls++;
  }
}

void main() {
  test('diagnosticsFor returns compile error for invalid previews', () async {
    final WidgetPreview errorPreview = buildWidgetPreviewError(
      column: 1,
      dependencyHasErrors: true,
      functionName: 'brokenPreview',
      libraryUri: 'package:my_app/broken.dart',
      line: 8,
      packageName: 'my_app',
      scriptUri: 'file:///c:/proj/lib/broken.dart',
    );
    final controller = WidgetPreviewScaffoldController(
      dtdServicesOverride: FakeWidgetPreviewScaffoldDtdServices(),
      previews: () => <WidgetPreview>[errorPreview],
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    expect(
      controller.diagnosticsFor(errorPreview),
      equals(<PreviewDiagnostic>[
        const PreviewDiagnostic(
          kind: .compileError,
          phase: .compile,
          summary: 'Dependency of package:my_app/broken.dart has errors!',
        ),
      ]),
    );
  });

  testWidgets(
    'captures RenderFlex paint overflow without replacing card with '
    'WidgetPreviewErrorWidget, isolates sibling previews, and resets on rebuild and hot reload',
    (WidgetTester tester) async {
      final overflowWidth = ValueNotifier<double>(148);
      addTearDown(overflowWidth.dispose);

      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        disableSelectedFileFilter: true,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'overflow',
            functionName: 'overflowPreview',
            previewData: const Preview(name: 'Overflow Card'),
            previewFunction: () => ValueListenableBuilder<double>(
              valueListenable: overflowWidth,
              builder: (BuildContext _, double width, _) => SizedBox(
                width: 100,
                height: 40,
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: width,
                      height: 20,
                      child: const Text('Wide'),
                    ),
                  ],
                ),
              ),
            ),
          ),
          makeTestPreview(
            fileStem: 'healthy',
            functionName: 'healthyPreview',
            line: 20,
            previewData: const Preview(name: 'Healthy Card'),
            previewFunction: () =>
                const SizedBox(width: 80, height: 40, child: Text('Healthy')),
          ),
        ],
      );

      expect(
        (tester.takeException()! as FlutterError).message,
        contains('RenderFlex overflowed by 48 pixels on the right'),
      );
      await tester.pump();
      expect(find.byType(WidgetPreviewErrorWidget), findsNothing);
      expect(find.text('Wide'), findsOneWidget);
      expect(find.text('Healthy'), findsOneWidget);

      final List<WidgetPreview> currentPreviews = _controllerPreviews(
        controller,
      );
      expect(
        controller.diagnosticsFor(currentPreviews[0]),
        equals(<PreviewDiagnostic>[
          const PreviewDiagnostic(
            kind: .overflow,
            overflowAxis: 'horizontal',
            overflowPixels: 48.0,
            overflowSide: 'right',
            phase: .paint,
            summary: 'A RenderFlex overflowed by 48 pixels on the right.',
            targetType: 'RenderFlex',
          ),
        ]),
      );
      expect(controller.diagnosticsFor(currentPreviews[1]), isEmpty);

      final List<Map<String, Object?>> listWithOverflow = _previewEntries(
        controller.getPreviews(),
      );
      expect(listWithOverflow[0]['hasError'], isTrue);
      expect(
        listWithOverflow[0]['errorMessage'],
        'A RenderFlex overflowed by 48 pixels on the right.',
      );
      expect(listWithOverflow[1]['hasError'], isFalse);
      expect(listWithOverflow[1]['errorMessage'], isNull);

      for (final String query in const <String>['Overflow', 'Healthy', '']) {
        controller.updateSearchQuery(query);
        await tester.pump();
        while (tester.takeException() != null) {}
        final Map<String, Object?> overflowEntry = _previewEntries(
          controller.getPreviews(),
        )[0];
        expect(overflowEntry['hasError'], isTrue);
        expect(
          overflowEntry['errorMessage'],
          'A RenderFlex overflowed by 48 pixels on the right.',
        );
      }

      await tester.tap(find.byType(BrightnessToggleButton).first);
      await tester.pump();
      expect(controller.diagnosticsFor(currentPreviews[0]), hasLength(1));

      overflowWidth.value = 80;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(controller.diagnosticsFor(currentPreviews[0]), isEmpty);
      expect(_previewEntries(controller.getPreviews())[0]['hasError'], isFalse);

      var verticalOverflow = true;
      final WidgetPreviewScaffoldController reloadController =
          await pumpTestScaffold(
            tester,
            disableSelectedFileFilter: true,
            previews: () => <WidgetPreview>[
              makeTestPreview(
                fileStem: 'vertical',
                functionName: 'verticalPreview',
                previewData: const Preview(name: 'Vertical Card'),
                previewFunction: () => SizedBox(
                  width: 100,
                  height: 50,
                  child: Column(
                    children: <Widget>[
                      SizedBox(width: 40, height: verticalOverflow ? 75 : 30),
                    ],
                  ),
                ),
              ),
            ],
          );
      expect(tester.takeException(), isA<FlutterError>());
      expect(
        reloadController.diagnosticsFor(
          _controllerPreviews(reloadController).single,
        ),
        equals(<PreviewDiagnostic>[
          const PreviewDiagnostic(
            kind: .overflow,
            overflowAxis: 'vertical',
            overflowPixels: 25.0,
            overflowSide: 'bottom',
            phase: .paint,
            summary: 'A RenderFlex overflowed by 25 pixels on the bottom.',
            targetType: 'RenderFlex',
          ),
        ]),
      );
      expect(
        _previewEntries(reloadController.getPreviews()).single['hasError'],
        isTrue,
      );

      verticalOverflow = false;
      reloadController.onHotReload();
      unawaited(tester.binding.reassembleApplication());
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        reloadController.diagnosticsFor(
          _controllerPreviews(reloadController).single,
        ),
        isEmpty,
      );
      expect(
        _previewEntries(reloadController.getPreviews()).single['hasError'],
        isFalse,
      );
    },
  );

  testWidgets(
    'captures build and layout diagnostics per preview and resets on rebuild/reassemble',
    (WidgetTester tester) async {
      final shouldFailDescendantBuild = ValueNotifier<bool>(true);
      addTearDown(shouldFailDescendantBuild.dispose);
      var failSyncBuilder = true;
      var failUnconstrainedLayout = true;
      var failCustomLayout = true;

      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        disableSelectedFileFilter: true,
        viewSize: const Size(1200, 2400),
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'syncBuildPreview',
            previewData: const Preview(name: 'Sync Build'),
            previewFunction: () => failSyncBuilder
                ? throw ArgumentError('sync previewBuilder boom')
                : const Text('Sync Fixed'),
          ),
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'descendantBuildPreview',
            line: 20,
            previewData: const Preview(name: 'Descendant Build'),
            previewFunction: () => ValueListenableBuilder<bool>(
              valueListenable: shouldFailDescendantBuild,
              builder: (BuildContext _, bool shouldThrow, _) =>
                  _ThrowingBuildWidget(shouldThrow: shouldThrow),
            ),
          ),
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'unconstrainedPreview',
            line: 30,
            previewData: const Preview(name: 'Unconstrained Layout'),
            previewFunction: () => failUnconstrainedLayout
                ? const SizedBox.expand(child: Text('Infinite'))
                : const SizedBox(width: 60, height: 30, child: Text('Bounded')),
          ),
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'customLayoutPreview',
            line: 40,
            previewData: const Preview(name: 'Custom Layout'),
            previewFunction: () => failCustomLayout
                ? const _ThrowingLayoutWidget()
                : const SizedBox(
                    width: 60,
                    height: 30,
                    child: Text('Layout OK'),
                  ),
          ),
        ],
      );
      while (tester.takeException() != null) {}
      await tester.pump();

      final List<WidgetPreview> initialPreviews = _controllerPreviews(
        controller,
      );
      final expectedSpecs =
          <(int, PreviewDiagnosticPhase, PreviewDiagnosticKind, String?)>[
            (0, .build, .exception, 'sync previewBuilder boom'),
            (1, .build, .exception, 'descendant build failure'),
            (2, .layout, .unconstrained, null),
            (3, .layout, .exception, 'custom layout failure'),
          ];
      for (final (
            int idx,
            PreviewDiagnosticPhase phase,
            PreviewDiagnosticKind kind,
            String? snippet,
          )
          in expectedSpecs) {
        final PreviewDiagnostic diag = controller
            .diagnosticsFor(initialPreviews[idx])
            .single;
        expect(diag.phase, phase);
        expect(diag.kind, kind);
        if (snippet != null) {
          expect(diag.summary, contains(snippet));
        }
      }

      expect(
        _previewEntries(controller.getPreviews()).every(
          (Map<String, Object?> e) =>
              e['hasError'] == true && e['errorMessage'] != null,
        ),
        isTrue,
      );
      controller.updateSearchQuery('Unconstrained');
      await tester.pump();
      expect(
        _previewEntries(
          controller.getPreviews(),
        ).every((Map<String, Object?> e) => e['hasError'] == true),
        isTrue,
      );
      controller.updateSearchQuery('');
      await tester.pump();
      while (tester.takeException() != null) {}
      await tester.pump();

      shouldFailDescendantBuild.value = false;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(controller.diagnosticsFor(initialPreviews[1]), isEmpty);
      expect(_previewEntries(controller.getPreviews())[1]['hasError'], isFalse);
      expect(find.text('Recovered from build failure'), findsOneWidget);

      // Re-fail as a dirty descendant outside PreviewWidgetElement.{mount,update}.
      shouldFailDescendantBuild.value = true;
      await tester.pump();
      expect(tester.takeException(), isA<StateError>());
      expect(
        controller.diagnosticsFor(initialPreviews[1]).single.phase,
        PreviewDiagnosticPhase.build,
      );
      shouldFailDescendantBuild.value = false;
      await tester.pump();
      expect(controller.diagnosticsFor(initialPreviews[1]), isEmpty);

      failSyncBuilder = false;
      failUnconstrainedLayout = false;
      failCustomLayout = false;
      controller.onHotReload();
      unawaited(tester.binding.reassembleApplication());
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.byType(WidgetPreviewErrorWidget), findsNothing);
      expect(
        _previewEntries(
          controller.getPreviews(),
        ).every((Map<String, Object?> e) => e['hasError'] == false),
        isTrue,
      );
    },
  );

  group('non-finite Size and textScaleFactor handling', () {
    final cases =
        <
          ({
            String label,
            Size? size,
            double? textScaleFactor,
            double? w,
            double? h,
          })
        >[
          (
            label: 'Size.infinite and infinite textScaleFactor',
            size: Size.infinite,
            textScaleFactor: double.infinity,
            w: null,
            h: null,
          ),
          (
            label: 'Size.fromWidth with NaN textScaleFactor',
            size: Size.fromWidth(120),
            textScaleFactor: double.nan,
            w: 120.0,
            h: null,
          ),
          (
            label: 'Size.fromHeight',
            size: Size.fromHeight(80),
            textScaleFactor: null,
            w: null,
            h: 80.0,
          ),
        ];

    for (final (:label, :size, :textScaleFactor, :w, :h) in cases) {
      testWidgets(label, (WidgetTester tester) async {
        late Size observedSize;
        late TextScaler observedTextScaler;
        final WidgetPreview preview = makeTestPreview(
          fileStem: 'sizing',
          functionName: 'sizingPreview',
          previewData: Preview(size: size, textScaleFactor: textScaleFactor),
          previewFunction: () => Builder(
            builder: (BuildContext context) {
              observedSize = MediaQuery.sizeOf(context);
              observedTextScaler = MediaQuery.textScalerOf(context);
              return const SizedBox(width: 40, height: 20, child: Text('Ok'));
            },
          ),
        );
        final WidgetPreviewScaffoldController controller =
            await pumpTestScaffold(
              tester,
              disableSelectedFileFilter: true,
              previews: () => <WidgetPreview>[preview],
            );

        expect(tester.takeException(), isNull);
        expect(preview.finiteWidth, w);
        expect(preview.finiteHeight, h);
        expect(preview.finiteTextScaleFactor, isNull);
        expect(observedSize.isFinite, isTrue);
        if (w != null) {
          expect(observedSize.width, w);
        }
        if (h != null) {
          expect(observedSize.height, h);
        }
        expect(observedTextScaler.scale(10), 10.0);

        final Map<String, Object?> entry = _previewEntries(
          controller.getPreviews(),
        ).single;
        expect(entry['width'], w);
        expect(entry['height'], h);
        expect(entry['textScaleFactor'], isNull);
      });
    }
  });

  testWidgets(
    'const broken descendant keeps build diagnostic across window resize',
    (WidgetTester tester) async {
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        disableSelectedFileFilter: true,
        viewSize: const Size(800, 600),
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'const_err',
            functionName: 'constBrokenPreview',
            previewFunction: () =>
                const _ThrowingBuildWidget(shouldThrow: true),
          ),
        ],
      );
      expect(tester.takeException(), isA<StateError>());

      tester.view.physicalSize = const Size(900, 700);
      await tester.pump();
      expect(tester.takeException(), isNull);

      final List<PreviewDiagnostic> diagnostics = controller.diagnosticsFor(
        _controllerPreviews(controller).single,
      );
      expect(diagnostics, hasLength(1));
      expect(diagnostics.single.phase, PreviewDiagnosticPhase.build);
    },
  );

  testWidgets(
    'PreviewAssetBundle aliases AssetManifest.bin and AssetManifest.bin.json package paths',
    (WidgetTester tester) async {
      final rawManifest = <Object?, Object?>{
        'packages/my_app/assets/logo.png': <Object?>[
          <String, Object?>{'asset': 'packages/my_app/assets/logo.png'},
        ],
        'packages/other_pkg/icon.png': <Object?>[
          <String, Object?>{'asset': 'packages/other_pkg/icon.png'},
        ],
      };
      final ByteData binPayload = const StandardMessageCodec().encodeMessage(
        rawManifest,
      )!;
      final ByteData binJsonPayload = ByteData.sublistView(
        Uint8List.fromList(
          utf8.encode(
            jsonEncode(base64Encode(Uint8List.sublistView(binPayload))),
          ),
        ),
      );

      tester.binding.defaultBinaryMessenger.setMockMessageHandler(
        'flutter/assets',
        (ByteData? message) async {
          final String key = utf8.decode(Uint8List.sublistView(message!));
          return switch (key) {
            'AssetManifest.bin' => binPayload,
            'AssetManifest.bin.json' => binJsonPayload,
            _ => null,
          };
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMessageHandler(
          'flutter/assets',
          null,
        ),
      );

      final bundle = PreviewAssetBundle(packageName: 'my_app');

      final Object? decodedBin = const StandardMessageCodec().decodeMessage(
        await bundle.load('AssetManifest.bin'),
      );
      expect(decodedBin, isA<Map<Object?, Object?>>());
      final binMap = decodedBin! as Map<Object?, Object?>;
      expect(binMap.containsKey('assets/logo.png'), isTrue);
      expect(binMap.containsKey('packages/my_app/assets/logo.png'), isTrue);
      expect(binMap.containsKey('packages/other_pkg/icon.png'), isTrue);
      expect(binMap.containsKey('icon.png'), isFalse);

      final ByteData loadedBinJson = await bundle.load(
        'AssetManifest.bin.json',
      );
      final String encodedBinJson =
          jsonDecode(utf8.decode(Uint8List.sublistView(loadedBinJson)))!
              as String;
      final Object? decodedFromJson = const StandardMessageCodec()
          .decodeMessage(ByteData.sublistView(base64Decode(encodedBinJson)));
      expect(decodedFromJson, isA<Map<Object?, Object?>>());
      final binJsonMap = decodedFromJson! as Map<Object?, Object?>;
      expect(binJsonMap.containsKey('assets/logo.png'), isTrue);
      expect(binJsonMap.containsKey('packages/my_app/assets/logo.png'), isTrue);
      expect(binJsonMap.containsKey('packages/other_pkg/icon.png'), isTrue);
      expect(binJsonMap.containsKey('icon.png'), isFalse);
    },
  );

  test(
    'unregisterDiagnosticPruner matches instance method tear-offs by equality',
    () async {
      final WidgetPreview preview = makeTestPreview(
        functionName: 'prunerPreview',
        previewFunction: () => const SizedBox.shrink(),
      );
      final controller = WidgetPreviewScaffoldController(
        dtdServicesOverride: FakeWidgetPreviewScaffoldDtdServices(),
        previews: () => <WidgetPreview>[preview],
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      final holderA = _PrunerHolder();
      final holderB = _PrunerHolder();
      controller.registerDiagnosticPruner(preview, holderA.prune);
      controller.diagnosticsFor(preview);
      expect(holderA.calls, 1);

      controller.unregisterDiagnosticPruner(preview, holderB.prune);
      controller.diagnosticsFor(preview);
      expect(holderA.calls, 2);

      controller.unregisterDiagnosticPruner(preview, holderA.prune);
      controller.diagnosticsFor(preview);
      expect(holderA.calls, 2);
    },
  );
}
