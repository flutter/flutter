// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert' show base64Decode;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widget_previews.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:material_ui/material_ui.dart';
import 'package:widget_preview_scaffold/src/dtd/dtd_services.dart';
import 'package:widget_preview_scaffold/src/dtd/editor_service.dart';
import 'package:widget_preview_scaffold/src/utils.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart';
import 'package:widget_preview_scaffold/src/widget_preview_scaffold_controller.dart';

import 'utils/widget_preview_scaffold_test_utils.dart';

const _kLightSurfaceColor = Color(0xFFF5F5FF);
const _kDarkSurfaceColor = Color(0xFF101828);
const _kLightCupertinoColor = Color(0xFF0066CC);
const _kDarkCupertinoColor = Color(0xFF66B2FF);

final class _DualPreviewTheme extends PreviewThemeData {
  const _DualPreviewTheme();

  @override
  Widget apply(BuildContext context, Widget child) {
    final Brightness brightness = MediaQuery.platformBrightnessOf(context);
    final isDark = brightness == Brightness.dark;
    final ThemeData base = isDark ? ThemeData.dark() : ThemeData.light();
    return Theme(
      data: base.copyWith(
        colorScheme: base.colorScheme.copyWith(
          surface: isDark ? _kDarkSurfaceColor : _kLightSurfaceColor,
        ),
      ),
      child: CupertinoTheme(
        data: CupertinoThemeData(
          brightness: brightness,
          primaryColor: isDark ? _kDarkCupertinoColor : _kLightCupertinoColor,
        ),
        child: child,
      ),
    );
  }
}

PreviewThemeData _buildTestTheme() => const _DualPreviewTheme();

// Standard 8-byte PNG file signature (\x89PNG\r\n\x1A\n).
const _kPngSignature = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

Future<({int height, Uint8List rgba, int width})> _decodePngRgba(
  String imageBase64,
) async {
  expect(imageBase64, isNot(startsWith('data:')));
  final Uint8List pngBytes = base64Decode(imageBase64);
  expect(pngBytes.sublist(0, _kPngSignature.length), equals(_kPngSignature));
  final ui.Codec codec = await ui.instantiateImageCodec(pngBytes);
  try {
    final ui.FrameInfo frame = await codec.getNextFrame();
    final ui.Image image = frame.image;
    try {
      final ByteData byteData = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      return (
        height: image.height,
        rgba: Uint8List.fromList(Uint8List.sublistView(byteData)),
        width: image.width,
      );
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

Future<void> _expectPng(
  String? imageBase64, {
  List<int>? firstPixelRgba,
  int? height,
  int? width,
}) async {
  expect(imageBase64, isNotNull);
  final decoded = await _decodePngRgba(imageBase64!);
  if (width != null) {
    expect(decoded.width, width);
  }
  if (height != null) {
    expect(decoded.height, height);
  }
  if (firstPixelRgba != null) {
    expect(decoded.rgba.sublist(0, 4), equals(firstPixelRgba));
  }
}

Matcher _throwsNotMountedRpcException() => throwsA(
  isA<RpcException>()
      .having(
        (RpcException e) => e.code,
        'code',
        WidgetPreviewScaffoldDtdServices.kCaptureUnavailableErrorCode,
      )
      .having(
        (RpcException e) => e.message,
        'message',
        contains('WidgetPreviewScaffold is not currently mounted'),
      ),
);

class _ThrowingDescendantBuildWidget extends StatelessWidget {
  const _ThrowingDescendantBuildWidget();

  @override
  Widget build(BuildContext context) {
    throw StateError('staged descendant build failure');
  }
}

final class _ThrowingApplyPreviewTheme extends PreviewThemeData {
  const _ThrowingApplyPreviewTheme();

  @override
  Widget apply(BuildContext context, Widget child) {
    throw StateError('staged theme apply failure');
  }
}

PreviewThemeData _throwingThemeCallback() {
  throw StateError('staged theme callback failure');
}

PreviewThemeData _throwingApplyThemeCallback() =>
    const _ThrowingApplyPreviewTheme();

PreviewLocalizationsData _throwingLocalizationsCallback() {
  throw StateError('staged localizations callback failure');
}

WidgetPreview _makeErrorPreview({
  required String fileStem,
  required String functionName,
}) => buildWidgetPreviewError(
  column: 1,
  dependencyHasErrors: false,
  functionName: functionName,
  libraryUri: 'package:my_app/$fileStem.dart',
  line: 10,
  packageName: 'my_app',
  scriptUri: 'file:///project/lib/$fileStem.dart',
);

void main() {
  final LiveTestWidgetsFlutterBinding binding =
      LiveTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets(
    'captures previews filtered out by _filterBySelectedFile or unbuilt off-screen in SliverList',
    (WidgetTester tester) async {
      final dtdServices = FakeWidgetPreviewScaffoldDtdServices();
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        dtdServices: dtdServices,
        previews: () => <WidgetPreview>[
          for (var i = 0; i < 24; i++)
            makeTestPreview(
              fileStem: 'spacers',
              functionName: 'spacerPreview$i',
              line: i + 1,
              previewData: Preview(group: 'Group $i', name: 'Spacer $i'),
              previewFunction: () => SizedBox(
                width: 200,
                height: 300,
                child: Text('Spacer Group $i'),
              ),
            ),
          makeTestPreview(
            column: 4,
            fileStem: 'offscreen',
            functionName: 'tailOffscreenPreview',
            line: 50,
            previewData: const Preview(group: 'Group 24', name: 'Tail Card'),
            previewFunction: () => const ColoredBox(
              color: Color(0xFF22AA44),
              child: SizedBox(
                width: 180,
                height: 90,
                child: Center(child: Text('Tail Offscreen Target')),
              ),
            ),
          ),
        ],
      );

      expect(controller.filterBySelectedFileListenable.value, isTrue);
      dtdServices.selectedSourceFile.value = TextDocument(
        uriAsString: 'file:///project/lib/spacers.dart',
        version: 1,
      );
      await tester.pump();
      expect(find.text('Tail Offscreen Target'), findsNothing);

      final CapturePreviewResponse filteredCapture = await controller
          .capturePreview(
            const PreviewCaptureRequest(
              previewId: 'package:my_app/offscreen.dart::tailOffscreenPreview',
            ),
          );
      expect(
        filteredCapture.previewId,
        'package:my_app/offscreen.dart::tailOffscreenPreview',
      );
      expect(filteredCapture.hasErrors, isFalse);
      expect(filteredCapture.diagnostics, isEmpty);
      expect(filteredCapture.name, 'Tail Card');
      expect(filteredCapture.pixelRatio, 1.0);
      expect(filteredCapture.renderedWidth, 180.0);
      expect(filteredCapture.renderedHeight, 90.0);
      await _expectPng(
        filteredCapture.imageBase64,
        firstPixelRgba: const <int>[0x22, 0xAA, 0x44, 0xFF],
        height: 90,
        width: 180,
      );
      expect(find.text('Tail Offscreen Target'), findsNothing);

      await controller.toggleFilterBySelectedFile();
      await tester.pump();
      expect(controller.filteredPreviewSetListenable.value, hasLength(25));
      expect(find.text('Spacer Group 0'), findsOneWidget);
      expect(find.text('Tail Offscreen Target'), findsNothing);

      final CapturePreviewResponse sliverCapture = await controller
          .capturePreview(const PreviewCaptureRequest(previewId: 'Tail Card'));
      expect(
        sliverCapture.previewId,
        'package:my_app/offscreen.dart::tailOffscreenPreview',
      );
      expect(sliverCapture.hasErrors, isFalse);
      expect(sliverCapture.renderedWidth, 180.0);
      expect(sliverCapture.renderedHeight, 90.0);
      expect(sliverCapture.imageBase64, isNotNull);
      expect(find.text('Tail Offscreen Target'), findsNothing);
    },
  );

  testWidgets(
    'applies width, height, and brightness overrides (light vs dark pixel diff)',
    (WidgetTester tester) async {
      Size? observedMediaQuerySize;
      Brightness? observedPlatformBrightness;
      Color? observedCupertinoPrimary;

      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        disableSelectedFileFilter: true,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'themed',
            functionName: 'themedCard',
            previewData: const Preview(
              brightness: Brightness.light,
              name: 'Themed Card',
              size: Size(240, 120),
              theme: _buildTestTheme,
            ),
            previewFunction: () => Builder(
              builder: (BuildContext context) {
                observedMediaQuerySize = MediaQuery.sizeOf(context);
                observedPlatformBrightness = MediaQuery.platformBrightnessOf(
                  context,
                );
                observedCupertinoPrimary = CupertinoTheme.of(
                  context,
                ).primaryColor;
                return ColoredBox(
                  color: Theme.of(context).colorScheme.surface,
                  child: const SizedBox.expand(),
                );
              },
            ),
          ),
          makeTestPreview(
            fileStem: 'themed',
            functionName: 'bareThemeCard',
            line: 30,
            previewData: const Preview(name: 'Bare Theme Card'),
            previewFunction: () => Builder(
              builder: (BuildContext context) => ColoredBox(
                color: Theme.of(context).colorScheme.surface,
                child: const SizedBox(width: 100, height: 60),
              ),
            ),
          ),
        ],
      );

      final CapturePreviewResponse lightCapture = await controller
          .capturePreview(
            const PreviewCaptureRequest(
              brightness: Brightness.light,
              height: 140,
              previewId: 'Themed Card',
              width: 320,
            ),
          );
      expect(lightCapture.hasErrors, isFalse);
      expect(observedMediaQuerySize, const Size(320, 140));
      expect(observedPlatformBrightness, Brightness.light);
      expect(observedCupertinoPrimary, _kLightCupertinoColor);

      final CapturePreviewResponse darkCapture = await controller
          .capturePreview(
            const PreviewCaptureRequest(
              brightness: Brightness.dark,
              height: 140,
              previewId: 'Themed Card',
              width: 320,
            ),
          );
      expect(darkCapture.hasErrors, isFalse);
      expect(observedPlatformBrightness, Brightness.dark);
      expect(observedCupertinoPrimary, _kDarkCupertinoColor);

      await _expectPng(
        lightCapture.imageBase64,
        firstPixelRgba: const <int>[0xF5, 0xF5, 0xFF, 0xFF],
      );
      await _expectPng(
        darkCapture.imageBase64,
        firstPixelRgba: const <int>[0x10, 0x18, 0x28, 0xFF],
      );

      final CapturePreviewResponse bareLight = await controller.capturePreview(
        const PreviewCaptureRequest(
          brightness: Brightness.light,
          previewId: 'Bare Theme Card',
        ),
      );
      final CapturePreviewResponse bareDark = await controller.capturePreview(
        const PreviewCaptureRequest(
          brightness: Brightness.dark,
          previewId: 'Bare Theme Card',
        ),
      );
      final bareLightPng = await _decodePngRgba(bareLight.imageBase64!);
      final bareDarkPng = await _decodePngRgba(bareDark.imageBase64!);
      expect(bareLightPng.rgba[0], greaterThan(200));
      expect(bareDarkPng.rgba[0], lessThan(60));
    },
  );

  testWidgets(
    'applies pixelRatio override, clamps raster dimension, and honors textScaleFactor and includeImage',
    (WidgetTester tester) async {
      double? observedPixelRatio;
      TextScaler? observedTextScaler;

      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        disableSelectedFileFilter: true,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'themed',
            functionName: 'themedCard',
            previewData: const Preview(
              name: 'Themed Card',
              size: Size(240, 120),
            ),
            previewFunction: () => Builder(
              builder: (BuildContext context) {
                observedPixelRatio = MediaQuery.devicePixelRatioOf(context);
                return const ColoredBox(
                  color: Color(0xFF2266AA),
                  child: SizedBox.expand(),
                );
              },
            ),
          ),
          makeTestPreview(
            fileStem: 'themed',
            functionName: 'scalableText',
            line: 45,
            previewData: const Preview(name: 'Scalable Text'),
            previewFunction: () => Builder(
              builder: (BuildContext context) {
                observedTextScaler = MediaQuery.textScalerOf(context);
                return const Text('Scale Target');
              },
            ),
          ),
        ],
      );

      final CapturePreviewResponse hiDpiCapture = await controller
          .capturePreview(
            const PreviewCaptureRequest(
              height: 60,
              pixelRatio: 2.0,
              previewId: 'Themed Card',
              width: 120,
            ),
          );
      expect(hiDpiCapture.renderedWidth, 120.0);
      expect(hiDpiCapture.renderedHeight, 60.0);
      expect(hiDpiCapture.pixelRatio, 2.0);
      expect(observedPixelRatio, 2.0);
      await _expectPng(hiDpiCapture.imageBase64, height: 120, width: 240);

      final CapturePreviewResponse clampedCapture = await controller
          .capturePreview(
            const PreviewCaptureRequest(
              height: 1440,
              pixelRatio: 2.0,
              previewId: 'Themed Card',
              width: 2560,
            ),
          );
      expect(clampedCapture.pixelRatio, closeTo(4096.0 / 2560.0, 1e-6));
      await _expectPng(clampedCapture.imageBase64, height: 2304, width: 4096);

      final CapturePreviewResponse scale1x = await controller.capturePreview(
        const PreviewCaptureRequest(
          previewId: 'Scalable Text',
          textScaleFactor: 1.0,
        ),
      );
      expect(observedTextScaler, const TextScaler.linear(1.0));
      final CapturePreviewResponse scale25x = await controller.capturePreview(
        const PreviewCaptureRequest(
          previewId: 'Scalable Text',
          textScaleFactor: 2.5,
        ),
      );
      expect(observedTextScaler, const TextScaler.linear(2.5));
      expect(scale25x.renderedWidth, closeTo(scale1x.renderedWidth * 2.5, 8.0));

      final CapturePreviewResponse metadataOnly = await controller
          .capturePreview(
            const PreviewCaptureRequest(
              height: 85,
              includeImage: false,
              previewId: 'Themed Card',
              width: 175,
            ),
          );
      expect(metadataOnly.imageBase64, isNull);
      expect(metadataOnly.renderedWidth, 175.0);
      expect(metadataOnly.renderedHeight, 85.0);
    },
  );

  testWidgets(
    'isolates ScaffoldMessenger from the outer MaterialApp scaffold',
    (WidgetTester tester) async {
      ScaffoldMessengerState? stagedMessenger;

      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        disableSelectedFileFilter: true,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'themed',
            functionName: 'isolatedMessenger',
            previewData: const Preview(name: 'Isolated Messenger'),
            previewFunction: () => Builder(
              builder: (BuildContext context) {
                stagedMessenger = ScaffoldMessenger.maybeOf(context);
                return const SizedBox(width: 120, height: 48);
              },
            ),
          ),
        ],
      );

      final ScaffoldMessengerState outerMessenger = ScaffoldMessenger.of(
        tester.element(find.byType(ListView).first),
      );
      final CapturePreviewResponse response = await controller.capturePreview(
        const PreviewCaptureRequest(
          includeImage: false,
          previewId: 'Isolated Messenger',
        ),
      );
      expect(response.hasErrors, isFalse);
      expect(stagedMessenger, isNotNull);
      expect(stagedMessenger, isNot(same(outerMessenger)));
    },
  );

  testWidgets(
    'captures RenderFlex overflow with valid PNG snapshot and structured overflow diagnostic',
    (WidgetTester tester) async {
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'overflow',
            functionName: 'overflowRow',
            previewData: const Preview(
              name: 'Overflow Row',
              size: Size(100, 40),
            ),
            previewFunction: () => const Row(
              children: <Widget>[
                SizedBox(
                  width: 148,
                  height: 40,
                  child: ColoredBox(color: Color(0xFF3366CC)),
                ),
              ],
            ),
          ),
        ],
      );

      final CapturePreviewResponse firstOverflow = await controller
          .capturePreview(
            const PreviewCaptureRequest(previewId: 'Overflow Row'),
          );
      expect(firstOverflow.hasErrors, isTrue);
      expect(firstOverflow.imageBase64, isNotNull);
      expect(
        firstOverflow.diagnostics,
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

      final CapturePreviewResponse secondOverflow = await controller
          .capturePreview(
            const PreviewCaptureRequest(previewId: 'Overflow Row'),
          );
      expect(secondOverflow.diagnostics, equals(firstOverflow.diagnostics));

      final CapturePreviewResponse wideEnough = await controller.capturePreview(
        const PreviewCaptureRequest(previewId: 'Overflow Row', width: 200),
      );
      expect(wideEnough.hasErrors, isFalse);
      expect(wideEnough.diagnostics, isEmpty);
      expect(wideEnough.renderedWidth, 200.0);
    },
  );

  testWidgets(
    'captures unconstrained SizedBox.expand(), compile errors, and build exceptions cleanly without crashing',
    (WidgetTester tester) async {
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'unconstrainedBox',
            previewData: const Preview(name: 'Unconstrained Box'),
            previewFunction: () => const SizedBox.expand(
              child: ColoredBox(color: Color(0xFFCC3344)),
            ),
          ),
          _makeErrorPreview(fileStem: 'broken', functionName: 'compileBroken'),
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'syncThrowing',
            previewData: const Preview(name: 'Sync Throw'),
            previewFunction: () => throw ArgumentError('staged sync throw'),
          ),
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'descendantThrowing',
            previewData: const Preview(name: 'Descendant Throw'),
            previewFunction: () => const _ThrowingDescendantBuildWidget(),
          ),
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'themeCallbackThrowing',
            previewData: const Preview(
              name: 'Theme Callback Throw',
              theme: _throwingThemeCallback,
            ),
            previewFunction: () => const SizedBox(width: 80, height: 40),
          ),
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'themeApplyThrowing',
            previewData: const Preview(
              name: 'Theme Apply Throw',
              theme: _throwingApplyThemeCallback,
            ),
            previewFunction: () => const SizedBox(width: 80, height: 40),
          ),
          makeTestPreview(
            fileStem: 'errors',
            functionName: 'localizationsCallbackThrowing',
            previewData: const Preview(
              localizations: _throwingLocalizationsCallback,
              name: 'Localizations Callback Throw',
            ),
            previewFunction: () => const SizedBox(width: 80, height: 40),
          ),
        ],
      );

      final CapturePreviewResponse unconstrained = await controller
          .capturePreview(
            const PreviewCaptureRequest(previewId: 'Unconstrained Box'),
          );
      expect(unconstrained.hasErrors, isTrue);
      expect(unconstrained.imageBase64, isNull);
      expect(unconstrained.renderedWidth, 0.0);
      expect(unconstrained.renderedHeight, 0.0);
      expect(
        unconstrained.diagnostics.single.phase,
        PreviewDiagnosticPhase.layout,
      );
      expect(
        unconstrained.diagnostics.single.kind,
        PreviewDiagnosticKind.unconstrained,
      );

      final CapturePreviewResponse bounded = await controller.capturePreview(
        const PreviewCaptureRequest(
          height: 70,
          previewId: 'Unconstrained Box',
          width: 130,
        ),
      );
      expect(bounded.hasErrors, isFalse);
      expect(bounded.diagnostics, isEmpty);
      expect(bounded.renderedWidth, 130.0);
      expect(bounded.renderedHeight, 70.0);
      expect(bounded.imageBase64, isNotNull);

      final CapturePreviewResponse compileError = await controller
          .capturePreview(
            const PreviewCaptureRequest(
              previewId: 'package:my_app/broken.dart::compileBroken',
            ),
          );
      expect(compileError.hasErrors, isTrue);
      expect(compileError.imageBase64, isNull);
      expect(
        compileError.diagnostics.single.phase,
        PreviewDiagnosticPhase.compile,
      );
      expect(
        compileError.diagnostics.single.kind,
        PreviewDiagnosticKind.compileError,
      );
      expect(
        compileError.diagnostics.single.summary,
        'package:my_app/broken.dart has errors!',
      );

      for (final (String name, String expectedSnippet)
          in const <(String, String)>[
            ('Sync Throw', 'staged sync throw'),
            ('Descendant Throw', 'staged descendant build failure'),
            ('Theme Callback Throw', 'staged theme callback failure'),
            ('Theme Apply Throw', 'staged theme apply failure'),
            (
              'Localizations Callback Throw',
              'staged localizations callback failure',
            ),
          ]) {
        final CapturePreviewResponse res = await controller.capturePreview(
          PreviewCaptureRequest(previewId: name),
        );
        expect(res.hasErrors, isTrue);
        expect(res.imageBase64, isNull);
        expect(res.renderedWidth, 0.0);
        expect(res.renderedHeight, 0.0);
        expect(res.diagnostics.single.phase, PreviewDiagnosticPhase.build);
        expect(res.diagnostics.single.kind, PreviewDiagnosticKind.exception);
        expect(res.diagnostics.single.summary, contains(expectedSnippet));
      }
    },
  );

  testWidgets(
    'resolves unique name shorthand, rejects ambiguous or missing IDs, and serializes concurrent captures',
    (WidgetTester tester) async {
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'a',
            functionName: 'alphaPreview',
            previewData: const Preview(name: 'Unique Alpha'),
            previewFunction: () => const ColoredBox(
              color: Color(0xFFFF0000),
              child: SizedBox(width: 110, height: 55),
            ),
          ),
          makeTestPreview(
            fileStem: 'a',
            functionName: 'dupOne',
            previewData: const Preview(name: 'Shared Name'),
            previewFunction: () => const ColoredBox(
              color: Color(0xFF00FF00),
              child: SizedBox(width: 220, height: 75),
            ),
          ),
          makeTestPreview(
            fileStem: 'b',
            functionName: 'dupTwo',
            previewData: const Preview(name: 'Shared Name'),
            previewFunction: () => const ColoredBox(
              color: Color(0xFF0000FF),
              child: SizedBox(width: 165, height: 95),
            ),
          ),
        ],
      );

      final CapturePreviewResponse alpha = await controller.capturePreview(
        const PreviewCaptureRequest(previewId: 'Unique Alpha'),
      );
      expect(alpha.previewId, 'package:my_app/a.dart::alphaPreview');
      expect(alpha.name, 'Unique Alpha');
      expect(alpha.renderedWidth, 110.0);
      expect(alpha.renderedHeight, 55.0);

      await expectLater(
        controller.capturePreview(
          const PreviewCaptureRequest(previewId: 'Shared Name'),
        ),
        throwsA(
          isA<RpcException>()
              .having(
                (RpcException e) => e.code,
                'code',
                WidgetPreviewScaffoldDtdServices.kAmbiguousPreviewNameErrorCode,
              )
              .having(
                (RpcException e) => e.message,
                'message',
                allOf(
                  contains('package:my_app/a.dart::dupOne'),
                  contains('package:my_app/b.dart::dupTwo'),
                ),
              ),
        ),
      );

      for (final String missing in const <String>[
        'package:my_app/missing.dart::missingFn',
        'Nonexistent Card',
      ]) {
        await expectLater(
          controller.capturePreview(PreviewCaptureRequest(previewId: missing)),
          throwsA(
            isA<RpcException>()
                .having(
                  (RpcException e) => e.code,
                  'code',
                  WidgetPreviewScaffoldDtdServices.kPreviewNotFoundErrorCode,
                )
                .having(
                  (RpcException e) => e.message,
                  'message',
                  contains('package:my_app/a.dart::alphaPreview'),
                ),
          ),
        );
      }

      final List<CapturePreviewResponse> concurrent =
          await Future.wait(<Future<CapturePreviewResponse>>[
            controller.capturePreview(
              const PreviewCaptureRequest(
                previewId: 'package:my_app/a.dart::alphaPreview',
              ),
            ),
            controller.capturePreview(
              const PreviewCaptureRequest(
                previewId: 'package:my_app/a.dart::dupOne',
              ),
            ),
            controller.capturePreview(
              const PreviewCaptureRequest(
                previewId: 'package:my_app/b.dart::dupTwo',
              ),
            ),
          ]);
      await _expectPng(
        concurrent[0].imageBase64,
        firstPixelRgba: const <int>[0xFF, 0x00, 0x00, 0xFF],
      );
      await _expectPng(
        concurrent[1].imageBase64,
        firstPixelRgba: const <int>[0x00, 0xFF, 0x00, 0xFF],
      );
      await _expectPng(
        concurrent[2].imageBase64,
        firstPixelRgba: const <int>[0x00, 0x00, 0xFF, 0xFF],
      );
    },
  );

  testWidgets(
    'waits for WidgetPreviewScaffold to mount when capturePreview is issued before mount and times out if never mounted',
    (WidgetTester tester) async {
      final controller = WidgetPreviewScaffoldController(
        dtdServicesOverride: FakeWidgetPreviewScaffoldDtdServices(),
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'startup',
            functionName: 'delayedMountPreview',
            previewData: const Preview(name: 'Delayed Mount Card'),
            previewFunction: () => const ColoredBox(
              color: Color(0xFF4488CC),
              child: SizedBox(width: 160, height: 80),
            ),
          ),
        ],
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      var completed = false;
      final Future<CapturePreviewResponse> pendingCapture = controller
          .capturePreview(
            const PreviewCaptureRequest(previewId: 'Delayed Mount Card'),
          )
          .whenComplete(() => completed = true);
      await pumpEventQueue();
      expect(completed, isFalse);

      await tester.pumpWidget(
        TestWidgetPreviewScaffold(controller: controller),
      );
      final CapturePreviewResponse response = await pendingCapture;
      expect(
        response.previewId,
        'package:my_app/startup.dart::delayedMountPreview',
      );
      expect(response.hasErrors, isFalse);
      expect(response.renderedWidth, 160.0);
      expect(response.renderedHeight, 80.0);
      await _expectPng(
        response.imageBase64,
        firstPixelRgba: const <int>[0x44, 0x88, 0xCC, 0xFF],
        height: 80,
        width: 160,
      );

      final unmountedController = WidgetPreviewScaffoldController(
        dtdServicesOverride: FakeWidgetPreviewScaffoldDtdServices(),
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'startup',
            functionName: 'unmountedPreview',
            previewData: const Preview(name: 'Unmounted Card'),
            previewFunction: () => const SizedBox(width: 50, height: 50),
          ),
        ],
        stageHostTimeout: const Duration(milliseconds: 40),
      );
      addTearDown(unmountedController.dispose);
      await unmountedController.initialize();
      await expectLater(
        unmountedController.capturePreview(
          const PreviewCaptureRequest(previewId: 'Unmounted Card'),
        ),
        _throwsNotMountedRpcException(),
      );
    },
  );

  testWidgets(
    'captures when AppLifecycleState is hidden (framesEnabled is false) and releases lock on frame timeout',
    (WidgetTester tester) async {
      addTearDown(() {
        binding.framePolicy =
            LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
        binding.resetInternalState();
      });

      WidgetPreview buildHiddenCard() => makeTestPreview(
        fileStem: 'hidden',
        functionName: 'hiddenTabPreview',
        previewData: const Preview(name: 'Hidden Tab Card'),
        previewFunction: () => const ColoredBox(
          color: Color(0xFFAA3377),
          child: SizedBox(
            width: 140,
            height: 70,
            child: Center(child: Text('Hidden Tab Target')),
          ),
        ),
      );

      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        previews: () => <WidgetPreview>[buildHiddenCard()],
      );

      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.benchmark;
      expect(SchedulerBinding.instance.framesEnabled, isFalse);

      final CapturePreviewResponse hiddenResponse = await controller
          .capturePreview(
            const PreviewCaptureRequest(previewId: 'Hidden Tab Card'),
          );
      expect(hiddenResponse.hasErrors, isFalse);
      expect(hiddenResponse.renderedWidth, 140.0);
      await _expectPng(
        hiddenResponse.imageBase64,
        firstPixelRgba: const <int>[0xAA, 0x33, 0x77, 0xFF],
      );

      binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      final WidgetPreviewScaffoldController timeoutController =
          await pumpTestScaffold(
            tester,
            stageFrameTimeout: const Duration(milliseconds: 50),
            previews: () => <WidgetPreview>[
              buildHiddenCard(),
              _makeErrorPreview(
                fileStem: 'hidden',
                functionName: 'compileBrokenAfterTimeout',
              ),
            ],
          );

      binding.framePolicy =
          LiveTestWidgetsFlutterBindingFramePolicy.fadePointers;
      await expectLater(
        timeoutController.capturePreview(
          const PreviewCaptureRequest(previewId: 'Hidden Tab Card'),
        ),
        throwsA(
          isA<RpcException>()
              .having(
                (RpcException e) => e.code,
                'code',
                WidgetPreviewScaffoldDtdServices.kCaptureTimeoutErrorCode,
              )
              .having(
                (RpcException e) => e.message,
                'message',
                contains('Timed out waiting for widget preview frame'),
              ),
        ),
      );

      final CapturePreviewResponse lockAcquired = await timeoutController
          .capturePreview(
            const PreviewCaptureRequest(
              previewId:
                  'package:my_app/hidden.dart::compileBrokenAfterTimeout',
            ),
          );
      expect(lockAcquired.hasErrors, isTrue);
      binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
      await tester.pump();
      expect(find.text('Hidden Tab Target'), findsNothing);
    },
  );

  testWidgets(
    'detaches stage host on unmount and fails fast after controller dispose without waiting for stageHostTimeout',
    (WidgetTester tester) async {
      WidgetPreview buildUnmountCard() => makeTestPreview(
        fileStem: 'unmount',
        functionName: 'unmountPreview',
        previewData: const Preview(name: 'Unmount Card'),
        previewFunction: () => const ColoredBox(
          color: Color(0xFF339966),
          child: SizedBox(width: 150, height: 75),
        ),
      );

      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        previews: () => <WidgetPreview>[buildUnmountCard()],
      );
      expect(
        (await controller.capturePreview(
          const PreviewCaptureRequest(previewId: 'Unmount Card'),
        )).renderedWidth,
        150.0,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      final Future<CapturePreviewResponse> waitingForRemount = controller
          .capturePreview(
            const PreviewCaptureRequest(previewId: 'Unmount Card'),
          );
      await tester.pumpWidget(
        TestWidgetPreviewScaffold(controller: controller),
      );
      expect((await waitingForRemount).hasErrors, isFalse);

      final Future<void> inFlightExpectation = expectLater(
        controller.capturePreview(
          const PreviewCaptureRequest(previewId: 'Unmount Card'),
        ),
        _throwsNotMountedRpcException(),
      );
      await Future<void>.value();
      await tester.pumpWidget(const SizedBox.shrink());
      await inFlightExpectation;
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        TestWidgetPreviewScaffold(controller: controller),
      );
      await tester.pump();
      expect(
        (await controller.capturePreview(
          const PreviewCaptureRequest(previewId: 'Unmount Card'),
        )).hasErrors,
        isFalse,
      );

      final disposedController = WidgetPreviewScaffoldController(
        dtdServicesOverride: FakeWidgetPreviewScaffoldDtdServices(),
        previews: () => <WidgetPreview>[buildUnmountCard()],
        stageHostTimeout: const Duration(seconds: 30),
      );
      await disposedController.initialize();
      final stopwatch = Stopwatch()..start();
      final Future<void> pendingBeforeDispose = expectLater(
        disposedController.capturePreview(
          const PreviewCaptureRequest(previewId: 'Unmount Card'),
        ),
        _throwsNotMountedRpcException(),
      );
      final Future<void> queuedBeforeDispose = expectLater(
        disposedController.capturePreview(
          const PreviewCaptureRequest(previewId: 'Unmount Card'),
        ),
        _throwsNotMountedRpcException(),
      );
      await pumpEventQueue();
      await disposedController.dispose();
      await pendingBeforeDispose;
      await queuedBeforeDispose;
      await expectLater(
        disposedController.capturePreview(
          const PreviewCaptureRequest(previewId: 'Unmount Card'),
        ),
        _throwsNotMountedRpcException(),
      );
      stopwatch.stop();
      expect(stopwatch.elapsedMilliseconds, lessThan(2000));
    },
  );

  testWidgets(
    'off-screen capturePreview renders a bare Material TextField with default localizations',
    (WidgetTester tester) async {
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'text_field',
            functionName: 'bareMaterialTextField',
            previewData: const Preview(name: 'Bare Material TextField'),
            previewFunction: () =>
                const SizedBox(width: 220, height: 80, child: TextField()),
          ),
        ],
      );

      final CapturePreviewResponse response = await controller.capturePreview(
        const PreviewCaptureRequest(previewId: 'Bare Material TextField'),
      );
      expect(response.hasErrors, isFalse);
      expect(response.diagnostics, isEmpty);
      expect(tester.takeException(), isNull);
      await _expectPng(response.imageBase64, height: 80, width: 220);
    },
  );

  testWidgets(
    'captures synchronous paint() exceptions (direct and inside descendant RepaintBoundary) once without forwarding to outer FlutterError.onError',
    (WidgetTester tester) async {
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'paint_error',
            functionName: 'throwingPaint',
            previewData: const Preview(
              name: 'Throwing Paint',
              size: Size(100, 50),
            ),
            previewFunction: () => const _ThrowingPaintWidget(),
          ),
          makeTestPreview(
            fileStem: 'paint_error',
            functionName: 'compositedThrowingPaint',
            previewData: const Preview(
              name: 'Composited Throwing Paint',
              size: Size(100, 50),
            ),
            previewFunction: () =>
                const RepaintBoundary(child: _ThrowingPaintWidget()),
          ),
        ],
      );

      for (final String previewName in const <String>[
        'Throwing Paint',
        'Composited Throwing Paint',
      ]) {
        final CapturePreviewResponse response = await controller.capturePreview(
          PreviewCaptureRequest(previewId: previewName),
        );
        expect(response.hasErrors, isTrue);
        expect(response.imageBase64, isNull);
        expect(response.diagnostics, hasLength(1));
        expect(response.diagnostics.single.phase, PreviewDiagnosticPhase.paint);
        expect(
          response.diagnostics.single.kind,
          PreviewDiagnosticKind.exception,
        );
        expect(
          response.diagnostics.single.summary,
          contains('staged paint failure'),
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'captures delayed descendant relayout-boundary layout exception during pumpMs without leaking',
    (WidgetTester tester) async {
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            fileStem: 'layout_error',
            functionName: 'delayedRelayoutError',
            previewData: const Preview(
              name: 'Delayed Relayout Error',
              size: Size(100, 50),
            ),
            previewFunction: () => const SizedBox(
              width: 100,
              height: 50,
              child: _DelayedThrowingLayoutWidget(),
            ),
          ),
        ],
      );

      final CapturePreviewResponse response = await controller.capturePreview(
        const PreviewCaptureRequest(
          previewId: 'Delayed Relayout Error',
          pumpMs: 100,
        ),
      );
      expect(response.hasErrors, isTrue);
      expect(response.imageBase64, isNull);
      expect(response.diagnostics, hasLength(1));
      expect(response.diagnostics.single.phase, PreviewDiagnosticPhase.layout);
      expect(response.diagnostics.single.kind, PreviewDiagnosticKind.exception);
      expect(
        response.diagnostics.single.summary,
        contains('delayed relayout boundary failure'),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'capturePreview emits zeroSize, textTruncated, and pendingFrame diagnostics without sibling animation false positives',
    (WidgetTester tester) async {
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        disableSelectedFileFilter: true,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            functionName: 'visibleSiblingTicker',
            previewData: const Preview(
              name: 'visibleSiblingTicker',
              size: Size(40, 40),
            ),
            previewFunction: () => const _ActiveTickerWidget(),
          ),
          makeTestPreview(
            functionName: 'staticCard',
            previewData: const Preview(name: 'staticCard', size: Size(80, 40)),
            previewFunction: () => const ColoredBox(
              color: Color(0xFF1177CC),
              child: SizedBox.expand(),
            ),
          ),
          makeTestPreview(
            functionName: 'zeroPreview',
            previewData: const Preview(name: 'zeroPreview'),
            previewFunction: () => const SizedBox.shrink(),
          ),
          makeTestPreview(
            functionName: 'truncatedText',
            previewData: const Preview(
              name: 'truncatedText',
              size: Size(80, 40),
            ),
            previewFunction: () => const Directionality(
              textDirection: TextDirection.ltr,
              child: SizedBox(
                width: 60,
                child: Text(
                  'Very long text that definitely overflows this narrow box',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          makeTestPreview(
            functionName: 'animatingPreview',
            previewData: const Preview(
              name: 'animatingPreview',
              size: Size(120, 80),
            ),
            previewFunction: () => const _ActiveTickerWidget(),
          ),
        ],
      );

      // A static staged preview must not report pending_frame just because a
      // visible sibling preview in the scaffold has an active animation.
      final CapturePreviewResponse staticResponse = await controller
          .capturePreview(const PreviewCaptureRequest(previewId: 'staticCard'));
      expect(staticResponse.hasErrors, isFalse);
      expect(staticResponse.diagnostics, isEmpty);

      for (final (
            String name,
            bool expectedHasErrors,
            PreviewDiagnosticKind expectedKind,
            PreviewDiagnosticSeverity expectedSeverity,
          )
          in const <
            (String, bool, PreviewDiagnosticKind, PreviewDiagnosticSeverity)
          >[
            ('zeroPreview', true, .zeroSize, .error),
            ('truncatedText', false, .textTruncated, .warning),
            ('animatingPreview', false, .pendingFrame, .warning),
          ]) {
        final CapturePreviewResponse response = await controller.capturePreview(
          PreviewCaptureRequest(previewId: name),
        );
        expect(response.hasErrors, expectedHasErrors);
        expect(
          response.diagnostics.any(
            (PreviewDiagnostic d) =>
                d.kind == expectedKind && d.severity == expectedSeverity,
          ),
          isTrue,
        );
      }
    },
  );

  testWidgets(
    'capturePreview pumpMs settles delayed state, clears stale frame-1 diagnostics, preserves persistent overflow, and clamps at max',
    (WidgetTester tester) async {
      final WidgetPreviewScaffoldController controller = await pumpTestScaffold(
        tester,
        maxCapturePumpMs: 120,
        previews: () => <WidgetPreview>[
          makeTestPreview(
            functionName: 'delayedPreview',
            previewData: const Preview(
              name: 'delayedPreview',
              size: Size(100, 40),
            ),
            previewFunction: () => const _DelayedSettlingWidget(),
          ),
          makeTestPreview(
            functionName: 'persistentOverflow',
            previewData: const Preview(
              name: 'persistentOverflow',
              size: Size(100, 40),
            ),
            previewFunction: () =>
                const Row(children: <Widget>[SizedBox(width: 140, height: 40)]),
          ),
        ],
      );

      final CapturePreviewResponse unsettled = await controller.capturePreview(
        const PreviewCaptureRequest(previewId: 'delayedPreview'),
      );
      expect(unsettled.hasErrors, isTrue);
      expect(unsettled.diagnostics.single.kind, PreviewDiagnosticKind.overflow);
      await _expectPng(
        unsettled.imageBase64,
        firstPixelRgba: const <int>[0xCC, 0x22, 0x22, 0xFF],
      );

      final CapturePreviewResponse settled = await controller.capturePreview(
        const PreviewCaptureRequest(previewId: 'delayedPreview', pumpMs: 100),
      );
      expect(settled.hasErrors, isFalse);
      expect(settled.diagnostics, isEmpty);
      await _expectPng(
        settled.imageBase64,
        firstPixelRgba: const <int>[0x22, 0xCC, 0x44, 0xFF],
      );

      final CapturePreviewResponse stillOverflowing = await controller
          .capturePreview(
            const PreviewCaptureRequest(
              previewId: 'persistentOverflow',
              pumpMs: 10,
            ),
          );
      expect(stillOverflowing.hasErrors, isTrue);
      expect(
        stillOverflowing.diagnostics.single.kind,
        PreviewDiagnosticKind.overflow,
      );

      final stopwatch = Stopwatch()..start();
      final CapturePreviewResponse clamped = await controller.capturePreview(
        const PreviewCaptureRequest(
          includeImage: false,
          previewId: 'delayedPreview',
          pumpMs: 5000,
        ),
      );
      stopwatch.stop();
      expect(clamped.hasErrors, isFalse);
      expect(stopwatch.elapsedMilliseconds, lessThan(2000));
    },
  );
}

class _ThrowingPaintWidget extends LeafRenderObjectWidget {
  const _ThrowingPaintWidget();

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ThrowingPaintRenderBox();
}

class _ThrowingPaintRenderBox extends RenderBox {
  @override
  void performLayout() {
    size = constraints.constrain(const Size(100, 50));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    throw StateError('staged paint failure');
  }
}

class _DelayedThrowingLayoutWidget extends StatefulWidget {
  const _DelayedThrowingLayoutWidget();

  @override
  State<_DelayedThrowingLayoutWidget> createState() =>
      _DelayedThrowingLayoutWidgetState();
}

class _DelayedThrowingLayoutWidgetState
    extends State<_DelayedThrowingLayoutWidget> {
  var _shouldThrow = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 20), () {
      if (mounted) {
        setState(() => _shouldThrow = true);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _ConditionallyThrowingLayoutLeaf(shouldThrow: _shouldThrow);
}

class _ConditionallyThrowingLayoutLeaf extends LeafRenderObjectWidget {
  const _ConditionallyThrowingLayoutLeaf({required this.shouldThrow});

  final bool shouldThrow;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ConditionallyThrowingLayoutBox(shouldThrow: shouldThrow);

  @override
  void updateRenderObject(
    BuildContext context,
    _ConditionallyThrowingLayoutBox renderObject,
  ) {
    renderObject.shouldThrow = shouldThrow;
  }
}

class _ConditionallyThrowingLayoutBox extends RenderBox {
  _ConditionallyThrowingLayoutBox({required this._shouldThrow});

  bool _shouldThrow;
  set shouldThrow(bool value) {
    if (_shouldThrow == value) {
      return;
    }
    _shouldThrow = value;
    markNeedsLayout();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    if (_shouldThrow) {
      throw StateError('delayed relayout boundary failure');
    }
  }
}

class _DelayedSettlingWidget extends StatefulWidget {
  const _DelayedSettlingWidget();

  @override
  State<_DelayedSettlingWidget> createState() => _DelayedSettlingWidgetState();
}

class _DelayedSettlingWidgetState extends State<_DelayedSettlingWidget> {
  var _settled = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 25), () {
      if (mounted) {
        setState(() => _settled = true);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_settled) {
      return const ColoredBox(
        color: Color(0xFF22CC44),
        child: SizedBox.expand(),
      );
    }
    return const Row(
      children: <Widget>[
        ColoredBox(
          color: Color(0xFFCC2222),
          child: SizedBox(width: 140, height: 40),
        ),
      ],
    );
  }
}

class _ActiveTickerWidget extends StatefulWidget {
  const _ActiveTickerWidget();

  @override
  State<_ActiveTickerWidget> createState() => _ActiveTickerWidgetState();
}

class _ActiveTickerWidgetState extends State<_ActiveTickerWidget>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _controller,
    child: const SizedBox(width: 20, height: 20),
  );
}
