// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  late _MockFinalizer mockFinalizer;
  final Finalizer originalFinalizer = UniqueRef.finalizer;
  final bool originalInstrumentationEnabled = Instrumentation.enabled;

  setUp(() {
    UniqueRef.finalizer = mockFinalizer = _MockFinalizer();
  });

  tearDown(() {
    UniqueRef.finalizer = originalFinalizer;
    Instrumentation.enabled = originalInstrumentationEnabled;
  });

  group(UniqueRef, () {
    test('create-dispose cycle', () {
      final owner = Object();
      final nativeObject = _MockNativeObject();
      var disposeCount = 0;
      final ref = UniqueRef<_MockNativeObject>(
        owner,
        nativeObject,
        'TestObject',
        onDispose: (obj) {
          expect(obj, same(nativeObject));
          disposeCount++;
        },
      );

      expect(ref.isDisposed, isFalse);
      expect(ref.nativeObject, nativeObject);
      expect(disposeCount, 0);
      expect(mockFinalizer.registeredPairs.single.target, same(owner));
      expect(mockFinalizer.registeredPairs.single.value, same(ref));

      ref.dispose();
      expect(ref.isDisposed, isTrue);
      expect(disposeCount, 1);
      expect(
        reason: 'Manually disposed object should be detached from the registry.',
        mockFinalizer.registeredPairs,
        isEmpty,
      );
      expect(
        reason: 'Cannot access object that was disposed',
        () => ref.nativeObject,
        throwsA(isA<AssertionError>()),
      );
      expect(
        reason: 'Cannot dispose object more than once',
        () => ref.dispose(),
        throwsA(isA<AssertionError>()),
      );
      expect(disposeCount, 1);
    });

    test('collect calls onDispose', () {
      final owner = Object();
      final nativeObject = _MockNativeObject();
      var disposeCount = 0;
      final ref = UniqueRef<_MockNativeObject>(
        owner,
        nativeObject,
        'TestObject',
        onDispose: (obj) => disposeCount++,
      );

      ref.collect();
      expect(ref.isDisposed, isTrue);
      expect(disposeCount, 1);

      ref.collect();
      expect(reason: 'Collecting a disposed object is a no-op.', disposeCount, 1);
    });

    test('dispose instrumentation', () {
      Instrumentation.enabled = true;
      Instrumentation.instance.debugCounters.clear();

      final ref = UniqueRef<_MockNativeObject>(
        Object(),
        _MockNativeObject(),
        'TestObject',
        onDispose: (obj) {},
      );
      expect(Instrumentation.instance.debugCounters, <String, int>{'TestObject Created': 1});

      ref.dispose();
      expect(Instrumentation.instance.debugCounters, <String, int>{
        'TestObject Created': 1,
        'TestObject Deleted': 1,
      });
    });

    test('collect instrumentation', () {
      Instrumentation.enabled = true;
      Instrumentation.instance.debugCounters.clear();

      final ref = UniqueRef<_MockNativeObject>(
        Object(),
        _MockNativeObject(),
        'TestObject',
        onDispose: (obj) {},
      );
      expect(Instrumentation.instance.debugCounters, <String, int>{'TestObject Created': 1});

      ref.collect();
      expect(Instrumentation.instance.debugCounters, <String, int>{
        'TestObject Created': 1,
        'TestObject Leaked': 1,
        'TestObject Deleted': 1,
      });
    });
  });

  group(CountedRef, () {
    test('reference counting', () {
      final nativeObject = _MockNativeObject();
      var nativeDisposeCount = 0;
      _MockStackTraceDebugger? disposedReferrer;
      final referrer1 = _MockStackTraceDebugger();
      final referrer2 = _MockStackTraceDebugger();

      final ref = CountedRef<_MockStackTraceDebugger, _MockNativeObject>(
        nativeObject,
        referrer1,
        'TestObject',
        onDispose: (obj) => nativeDisposeCount++,
        onDisposed: (referrer) => disposedReferrer = referrer,
      );

      expect(ref.refCount, 1);
      expect(ref.debugReferrers, <_MockStackTraceDebugger>{referrer1});
      expect(ref.nativeObject, same(nativeObject));
      expect(nativeDisposeCount, 0);
      expect(disposedReferrer, isNull);
      expect(mockFinalizer.registeredPairs.single.target, same(ref));

      ref.ref(referrer2);
      expect(ref.refCount, 2);
      expect(ref.debugReferrers, <_MockStackTraceDebugger>{referrer1, referrer2});
      expect(
        reason:
            'Additional referrers do not add more native object owners. '
            'The underlying shared UniqueRef is the only one.',
        mockFinalizer.registeredPairs,
        hasLength(1),
      );
      expect(
        reason: 'The same referrer cannot increment the ref count more than once.',
        () => ref.ref(referrer2),
        throwsA(isA<AssertionError>()),
      );

      ref.unref(referrer1);
      expect(ref.refCount, 1);
      expect(ref.debugReferrers, <_MockStackTraceDebugger>{referrer2});
      expect(ref.nativeObject, same(nativeObject));
      expect(nativeDisposeCount, 0);
      expect(disposedReferrer, isNull);
      expect(
        reason: 'The same referrer cannot unref more than once, even while the ref is alive.',
        () => ref.unref(referrer1),
        throwsA(isA<AssertionError>()),
      );
      expect(ref.refCount, 1);

      ref.unref(referrer2);
      expect(ref.refCount, 0);
      expect(ref.debugReferrers, isEmpty);
      expect(ref.isDisposed, isTrue);
      expect(nativeDisposeCount, 1);
      expect(disposedReferrer, same(referrer2));
      expect(
        reason: 'Manually disposed object should be detached from the registry.',
        mockFinalizer.registeredPairs,
        isEmpty,
      );
      expect(
        reason: 'Cannot access object that was disposed',
        () => ref.nativeObject,
        throwsA(isA<AssertionError>()),
      );
      expect(
        reason: 'Cannot unref an object that was disposed',
        () => ref.unref(referrer2),
        throwsA(isA<AssertionError>()),
      );
      expect(
        reason: 'Cannot ref an object that was disposed',
        () => ref.ref(referrer1),
        throwsA(isA<AssertionError>()),
      );
      expect(nativeDisposeCount, 1);
    });
  });
}

class _MockNativeObject {}

class _MockStackTraceDebugger implements StackTraceDebugger {
  @override
  StackTrace get debugStackTrace => StackTrace.current;
}

class _MockFinalizer implements Finalizer {
  final List<({Object target, Object value, Object? detach})> _registeredPairs = [];

  List<({Object target, Object value, Object? detach})> get registeredPairs => _registeredPairs;

  @override
  void attach(Object target, Object value, {Object? detach}) {
    _registeredPairs.add((target: target, value: value, detach: detach));
  }

  @override
  void detach(Object detach) {
    _registeredPairs.removeWhere((pair) => pair.detach == detach);
  }
}
