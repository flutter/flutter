// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';

@JS('eval')
external JSAny? _eval(JSString code);

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

Future<JSFunction> importPolicyConstructor() async {
  final promise = _eval('import("/flutter_js/src/trusted_types.js")'.toJS) as JSPromise?;
  final module = await promise!.toDart as JSObject?;
  return module!.getProperty<JSFunction>('FlutterTrustedTypesPolicy'.toJS);
}

/// Lists the policy names this page may create, without 'allow-duplicates',
/// so creating a second policy with the same name throws.
///
/// A Content Security Policy can't be relaxed once set, which is why these
/// tests live in their own file.
void allowPolicyNames(List<String> names) {
  final DomHTMLMetaElement meta = createDomHTMLMetaElement()
    ..setAttribute('http-equiv', 'Content-Security-Policy')
    ..content = 'trusted-types ${names.join(' ')}';
  domDocument.head!.append(meta);
}

void testMain() {
  group('FlutterTrustedTypesPolicy', () {
    late JSFunction policyConstructor;

    // The test page's own flutter.js has already created `flutter-js`, from a
    // separate copy of the module, so these tests use other names.
    const testPolicyName = 'flutter-js-test';
    const otherPolicyName = 'flutter-js-test-other';

    // Leaves out a missing policyName rather than passing null, because a JS
    // default parameter applies to `undefined` and not to `null`.
    JSObject? createPolicy({JSAny? validPatterns, String? policyName}) {
      final JSObject instance = policyConstructor.callAsConstructorVarArgs<JSObject>(<JSAny?>[
        if (validPatterns != null || policyName != null) validPatterns,
        if (policyName != null) policyName.toJS,
      ]);
      return instance.getProperty<JSObject?>('policy'.toJS);
    }

    // Every browser's error names the policy, which tells a CSP refusal apart
    // from any other throw.
    Matcher throwsRefusalOf(String policyName) =>
        throwsA(predicate((Object error) => error.toString().contains(policyName)));

    // Compares in JS, because dart2wasm wraps each JS value it returns.
    bool isSamePolicy(JSObject? a, JSObject? b) => a.strictEquals(b).toDart;

    setUpAll(() async {
      policyConstructor = await importPolicyConstructor();
      allowPolicyNames(<String>[testPolicyName, otherPolicyName]);
    });

    test('reuses the policy when constructed again', () {
      final JSObject? first = createPolicy(policyName: testPolicyName);
      final JSObject? second = createPolicy(policyName: testPolicyName);

      expect(first, isNotNull);
      expect(isSamePolicy(second, first), isTrue);
    });

    test('creates a separate policy for each name', () {
      final JSObject? testPolicy = createPolicy(policyName: testPolicyName);
      final JSObject? otherPolicy = createPolicy(policyName: otherPolicyName);

      expect(isSamePolicy(otherPolicy, testPolicy), isFalse);
      expect(otherPolicy!.getProperty<JSString>('name'.toJS).toDart, otherPolicyName);
      expect(isSamePolicy(createPolicy(policyName: otherPolicyName), otherPolicy), isTrue);
    });

    test('does not reuse a policy for different URL patterns', () {
      createPolicy(policyName: testPolicyName);
      final JSAny? wasmPatterns = _eval(r'[/\.wasm$/]'.toJS);

      expect(
        () => createPolicy(validPatterns: wasmPatterns, policyName: testPolicyName),
        throwsRefusalOf(testPolicyName),
      );
    });

    test('does not remember a creation that threw', () {
      const blockedPolicyName = 'flutter-js-blocked';
      expect(() => createPolicy(policyName: blockedPolicyName), throwsRefusalOf(blockedPolicyName));
      expect(() => createPolicy(policyName: blockedPolicyName), throwsRefusalOf(blockedPolicyName));
    });
  }, skip: domWindow.trustedTypes == null);
}
