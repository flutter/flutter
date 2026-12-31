// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';

@JS('eval')
external JSAny? _eval(JSString code);

@JS('window._capturedDeferredModulesLoader')
external JSAny? get _capturedDeferredModulesLoader;

@JS('window._capturedDeferredModulesLoader')
external set _capturedDeferredModulesLoader(JSAny? value);

@JS('window.fetch')
external JSFunction get _fetch;

@JS('window.fetch')
external set _fetch(JSFunction value);

@JS('window.location.origin')
external String get _locationOrigin;

@JS('document.baseURI')
external String get _documentBaseUri;

@JS('document.head')
external JSObject get _documentHead;

@JS('document.createElement')
external JSObject _createElement(JSString tagName);

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<JSObject> createEntrypointLoader() async {
  final promise = _eval('import("/flutter_js/src/entrypoint_loader.js")'.toJS) as JSPromise?;
  final module = await promise!.toDart as JSObject?;
  final JSFunction constructor = module!.getProperty<JSFunction>('FlutterEntrypointLoader'.toJS);
  return constructor.callAsConstructor<JSObject>();
}

String createFakeRuntimeModuleCode() {
  return '''
export function compileStreaming(promise) {
  return Promise.resolve({
    instantiate: async (imports, options) => {
      globalThis._capturedDeferredModulesLoader =
          options.loadDeferredModules;
      return {
        invokeMain: async () => {}
      };
    }
  });
}
''';
}

JSString createFakeRuntimeUrl() {
  final String code = createFakeRuntimeModuleCode();
  return _eval(
        'URL.createObjectURL(new Blob([${jsonEncode(code)}], {type: "application/javascript"}))'
            .toJS,
      )!
      as JSString;
}

typedef _DeferredLoadResult = ({
  List<String> fetchedUrls,
  List<String> scriptUrls,
  Map<String, JSObject> responsesByUrl,
  Map<String, JSAny?> handledModules,
});

JSObject createDummyWasmBuild({
  String mainWasmPath = 'data:application/wasm,',
  String? jsSupportRuntimePath,
}) {
  return <String, Object>{
        'compileTarget': 'dart2wasm',
        'mainWasmPath': mainWasmPath,
        'jsSupportRuntimePath': jsSupportRuntimePath ?? createFakeRuntimeUrl().toDart,
      }.jsify()!
      as JSObject;
}

void testMain() {
  group('Deferred loading helper', () {
    late JSFunction originalFetch;

    setUp(() {
      _capturedDeferredModulesLoader = null;
      originalFetch = _fetch;
    });

    tearDown(() {
      _fetch = originalFetch;
    });

    Future<_DeferredLoadResult> runDefaultDeferredLoader({
      required String mainWasmPath,
      String jsSupportRuntimePath = 'flutter_build/deadbeef/main.dart.mjs',
      String? entrypointBaseUrl,
      required List<String> moduleNames,
    }) async {
      final fetchedUrls = <String>[];
      final scriptUrls = <String>[];
      final responsesByUrl = <String, JSObject>{};
      _fetch = ((JSString url) {
        final String urlString = url.toDart;
        fetchedUrls.add(urlString);
        final response = _eval('new Response()'.toJS)! as JSObject;
        responsesByUrl[urlString] = response;
        return Future<JSObject>.value(response).toJS;
      }).toJS;

      final JSObject entrypointLoader = await createEntrypointLoader();
      final JSString fakeRuntimeUrl = createFakeRuntimeUrl();
      final ttPolicy = JSObject();
      ttPolicy.setProperty(
        'createScriptURL'.toJS,
        ((JSString url) {
          scriptUrls.add(url.toDart);
          return fakeRuntimeUrl;
        }).toJS,
      );
      entrypointLoader.callMethod<JSAny?>('setTrustedTypesPolicy'.toJS, ttPolicy);

      final JSObject build = createDummyWasmBuild(
        mainWasmPath: mainWasmPath,
        jsSupportRuntimePath: jsSupportRuntimePath,
      );
      final config = JSObject();
      if (entrypointBaseUrl != null) {
        config.setProperty('entrypointBaseUrl'.toJS, entrypointBaseUrl.toJS);
      }

      final JSPromise loadPromise = entrypointLoader.callMethodVarArgs<JSPromise>(
        'load'.toJS,
        <JSAny?>[build, JSObject(), config, null, (() {}).toJS],
      );
      await loadPromise.toDart;

      final loader = _capturedDeferredModulesLoader! as JSFunction;
      final handledModules = <String, JSAny?>{};
      final JSFunction handleModule = ((JSString moduleName, JSAny? response) {
        handledModules[moduleName.toDart] = response;
        return Future<void>.value().toJS;
      }).toJS;

      final JSArray<JSString> jsModuleNames = moduleNames
          .map((String name) => name.toJS)
          .toList()
          .toJS;
      final deferredPromise =
          loader.callAsFunction(null, jsModuleNames, handleModule)! as JSPromise;
      await deferredPromise.toDart;

      return (
        fetchedUrls: fetchedUrls,
        scriptUrls: scriptUrls,
        responsesByUrl: responsesByUrl,
        handledModules: handledModules,
      );
    }

    test('config options configure Wasm deferred loader in FlutterEntrypointLoader', () async {
      final JSObject entrypointLoader = await createEntrypointLoader();
      final JSFunction dummyModulesLoader = (() {}).toJS;

      final config = JSObject();
      config.setProperty('wasmDeferredModulesLoader'.toJS, dummyModulesLoader);

      final JSObject dummyBuild = createDummyWasmBuild();

      final JSPromise promise = entrypointLoader.callMethodVarArgs<JSPromise>('load'.toJS, <JSAny?>[
        dummyBuild,
        JSObject(),
        config,
      ]);
      await promise.toDart;

      expect(_capturedDeferredModulesLoader, equals(dummyModulesLoader));
    });

    test('Wasm entrypoint load passes explicit deferred modules loader to instantiate', () async {
      final JSObject entrypointLoader = await createEntrypointLoader();
      final JSFunction dummyModulesLoader = (() {}).toJS;

      final JSObject dummyBuild = createDummyWasmBuild();

      final JSPromise promise = entrypointLoader.callMethodVarArgs<JSPromise>(
        '_loadWasmEntrypoint'.toJS,
        <JSAny?>[dummyBuild, JSObject(), ''.toJS, (() {}).toJS, dummyModulesLoader],
      );
      await promise.toDart;

      expect(_capturedDeferredModulesLoader, equals(dummyModulesLoader));
    });

    test('Wasm entrypoint load provides default fallback loader when unconfigured', () async {
      final JSObject entrypointLoader = await createEntrypointLoader();

      final JSObject dummyBuild = createDummyWasmBuild();

      final JSPromise promise = entrypointLoader.callMethod<JSPromise>(
        '_loadWasmEntrypoint'.toJS,
        dummyBuild,
        JSObject(),
        ''.toJS,
        (() {}).toJS,
      );
      await promise.toDart;

      expect(_capturedDeferredModulesLoader, isNotNull);
      expect(_capturedDeferredModulesLoader!.isA<JSFunction>(), isTrue);
    });

    test(
      'default loader resolves deferred modules relative to subdirectory mainWasmPath',
      () async {
        final Uri baseUri = Uri.parse(_documentBaseUri);
        final _DeferredLoadResult result = await runDefaultDeferredLoader(
          mainWasmPath: 'flutter_build/deadbeef/main.dart.wasm',
          moduleNames: <String>['main.dart_module1.wasm', 'main.dart_module2.wasm'],
        );

        final expectedMain = baseUri.resolve('flutter_build/deadbeef/main.dart.wasm').toString();
        final expectedMod1 = baseUri
            .resolve('flutter_build/deadbeef/main.dart_module1.wasm')
            .toString();
        final expectedMod2 = baseUri
            .resolve('flutter_build/deadbeef/main.dart_module2.wasm')
            .toString();

        expect(result.fetchedUrls, <String>[expectedMain, expectedMod1, expectedMod2]);
        expect(result.scriptUrls, <String>[
          baseUri.resolve('flutter_build/deadbeef/main.dart.mjs').toString(),
        ]);
        expect(
          result.handledModules.keys,
          unorderedEquals(<String>['main.dart_module1.wasm', 'main.dart_module2.wasm']),
        );
        expect(
          result.handledModules['main.dart_module1.wasm'],
          equals(result.responsesByUrl[expectedMod1]),
        );
        expect(
          result.handledModules['main.dart_module2.wasm'],
          equals(result.responsesByUrl[expectedMod2]),
        );
      },
    );

    test('default loader preserves flat mainWasmPath resolution', () async {
      final Uri baseUri = Uri.parse(_documentBaseUri);
      final _DeferredLoadResult result = await runDefaultDeferredLoader(
        mainWasmPath: 'main.dart.wasm',
        jsSupportRuntimePath: 'main.dart.mjs',
        moduleNames: <String>['main.dart_module1.wasm'],
      );

      final expectedMain = baseUri.resolve('main.dart.wasm').toString();
      final expectedMod1 = baseUri.resolve('main.dart_module1.wasm').toString();

      expect(result.fetchedUrls, <String>[expectedMain, expectedMod1]);
      expect(result.scriptUrls, <String>[baseUri.resolve('main.dart.mjs').toString()]);
      expect(
        result.handledModules['main.dart_module1.wasm'],
        equals(result.responsesByUrl[expectedMod1]),
      );
    });

    test('default loader respects relative and absolute entrypointBaseUrl', () async {
      final Uri baseUri = Uri.parse(_documentBaseUri);

      final _DeferredLoadResult relativeResult = await runDefaultDeferredLoader(
        mainWasmPath: 'flutter_build/deadbeef/main.dart.wasm',
        entrypointBaseUrl: 'app/',
        moduleNames: <String>['main.dart_module1.wasm'],
      );
      expect(relativeResult.fetchedUrls, <String>[
        baseUri.resolve('app/flutter_build/deadbeef/main.dart.wasm').toString(),
        baseUri.resolve('app/flutter_build/deadbeef/main.dart_module1.wasm').toString(),
      ]);

      final _DeferredLoadResult absoluteResult = await runDefaultDeferredLoader(
        mainWasmPath: 'flutter_build/deadbeef/main.dart.wasm',
        entrypointBaseUrl: 'https://cdn.example.com/static/',
        moduleNames: <String>['main.dart_module1.wasm'],
      );
      expect(absoluteResult.fetchedUrls, <String>[
        'https://cdn.example.com/static/flutter_build/deadbeef/main.dart.wasm',
        'https://cdn.example.com/static/flutter_build/deadbeef/main.dart_module1.wasm',
      ]);
      expect(absoluteResult.scriptUrls, <String>[
        'https://cdn.example.com/static/flutter_build/deadbeef/main.dart.mjs',
      ]);
    });

    test('default loader respects non-root <base href="/sub/">', () async {
      final JSObject baseElement = _createElement('base'.toJS);
      baseElement.callMethod<JSAny?>('setAttribute'.toJS, 'href'.toJS, '/sub/'.toJS);
      _documentHead.callMethod<JSAny?>('append'.toJS, baseElement);
      try {
        final _DeferredLoadResult defaultBaseResult = await runDefaultDeferredLoader(
          mainWasmPath: 'flutter_build/deadbeef/main.dart.wasm',
          moduleNames: <String>['main.dart_module1.wasm'],
        );
        expect(defaultBaseResult.fetchedUrls, <String>[
          '$_locationOrigin/sub/flutter_build/deadbeef/main.dart.wasm',
          '$_locationOrigin/sub/flutter_build/deadbeef/main.dart_module1.wasm',
        ]);

        final _DeferredLoadResult relativeBaseResult = await runDefaultDeferredLoader(
          mainWasmPath: 'flutter_build/deadbeef/main.dart.wasm',
          entrypointBaseUrl: 'app/',
          moduleNames: <String>['main.dart_module1.wasm'],
        );
        expect(relativeBaseResult.fetchedUrls, <String>[
          '$_locationOrigin/sub/app/flutter_build/deadbeef/main.dart.wasm',
          '$_locationOrigin/sub/app/flutter_build/deadbeef/main.dart_module1.wasm',
        ]);
      } finally {
        baseElement.callMethod<JSAny?>('remove'.toJS);
      }
    });
  });
}
