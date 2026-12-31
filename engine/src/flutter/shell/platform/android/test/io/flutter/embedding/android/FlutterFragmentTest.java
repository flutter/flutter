// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.android;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyBoolean;
import static org.mockito.ArgumentMatchers.anyInt;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.annotation.TargetApi;
import android.content.Context;
import android.os.Bundle;
import android.os.Looper;
import android.view.View;
import androidx.activity.BackEventCompat;
import androidx.activity.OnBackPressedCallback;
import androidx.activity.OnBackPressedDispatcher;
import androidx.annotation.NonNull;
import androidx.fragment.app.FragmentActivity;
import androidx.test.core.app.ActivityScenario;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.Build;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngineCache;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.FlutterShellArgs;
import io.flutter.embedding.engine.dart.PlatformMessageHandler;
import io.flutter.embedding.engine.loader.FlutterLoader;
import io.flutter.plugin.common.JSONMethodCodec;
import io.flutter.plugin.common.MethodCall;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.After;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.robolectric.Shadows;
import org.robolectric.annotation.Config;
import org.robolectric.shadows.ShadowLog;

@RunWith(AndroidJUnit4.class)
public class FlutterFragmentTest {
  private final Context ctx = ApplicationProvider.getApplicationContext();
  private final List<FlutterEngine> enginesToDestroy = new ArrayList<>();
  boolean isDelegateAttached;

  @After
  public void tearDown() {
    for (FlutterEngine engine : enginesToDestroy) {
      if (FlutterEngine.engineForId(engine.getEngineId()) != null) {
        engine.destroy();
      }
    }
    enginesToDestroy.clear();
    FlutterEngineCache.getInstance().clear();
  }

  private static void sendFrameworkHandlesBack(
      PlatformMessageHandler messageHandler, boolean frameworkHandlesBack) {
    ByteBuffer encoded =
        JSONMethodCodec.INSTANCE.encodeMethodCall(
            new MethodCall("SystemNavigator.setFrameworkHandlesBack", frameworkHandlesBack));
    encoded.flip();
    messageHandler.handleMessageFromDart("flutter/platform", encoded, 0, 0);
    Shadows.shadowOf(Looper.getMainLooper()).idle();
  }

  class TestDelegateFactory implements FlutterActivityAndFragmentDelegate.DelegateFactory {
    FlutterActivityAndFragmentDelegate delegate;

    TestDelegateFactory(FlutterActivityAndFragmentDelegate delegate) {
      this.delegate = delegate;
    }

    public FlutterActivityAndFragmentDelegate createDelegate(
        FlutterActivityAndFragmentDelegate.Host host) {
      return delegate;
    }
  }

  @Test
  public void itCreatesDefaultFragmentWithExpectedDefaults() {
    FlutterFragment fragment = FlutterFragment.createDefault();
    TestDelegateFactory delegateFactory =
        new TestDelegateFactory(new FlutterActivityAndFragmentDelegate(fragment));
    fragment.setDelegateFactory(delegateFactory);

    assertEquals("main", fragment.getDartEntrypointFunctionName());
    assertNull(fragment.getDartEntrypointLibraryUri());
    assertNull(fragment.getDartEntrypointArgs());
    assertEquals("/", fragment.getInitialRoute());
    assertTrue(fragment.getFlutterEngineFlags().isEmpty());
    assertTrue(fragment.shouldAttachEngineToActivity());
    assertFalse(fragment.shouldHandleDeeplinking());
    assertNull(fragment.getCachedEngineId());
    assertTrue(fragment.shouldDestroyEngineWithHost());
    assertEquals(RenderMode.surface, fragment.getRenderMode());
    assertEquals(TransparencyMode.transparent, fragment.getTransparencyMode());
    assertFalse(fragment.shouldDelayFirstAndroidViewDraw());
  }

  @Test
  public void itCreatesNewEngineFragmentWithRequestedSettings() {
    FlutterFragment fragment =
        FlutterFragment.withNewEngine()
            .dartEntrypoint("custom_entrypoint")
            .dartLibraryUri("package:foo/bar.dart")
            .dartEntrypointArgs(new ArrayList<String>(Arrays.asList("foo", "bar")))
            .initialRoute("/custom/route")
            .shouldAttachEngineToActivity(false)
            .handleDeeplinking(true)
            .renderMode(RenderMode.texture)
            .transparencyMode(TransparencyMode.opaque)
            .build();
    TestDelegateFactory delegateFactory =
        new TestDelegateFactory(new FlutterActivityAndFragmentDelegate(fragment));
    fragment.setDelegateFactory(delegateFactory);

    assertEquals("custom_entrypoint", fragment.getDartEntrypointFunctionName());
    assertEquals("package:foo/bar.dart", fragment.getDartEntrypointLibraryUri());
    assertEquals("/custom/route", fragment.getInitialRoute());
    assertArrayEquals(new String[] {"foo", "bar"}, fragment.getDartEntrypointArgs().toArray());
    assertTrue(fragment.getFlutterEngineFlags().isEmpty());
    assertFalse(fragment.shouldAttachEngineToActivity());
    assertTrue(fragment.shouldHandleDeeplinking());
    assertNull(fragment.getCachedEngineId());
    assertTrue(fragment.shouldDestroyEngineWithHost());
    assertEquals(RenderMode.texture, fragment.getRenderMode());
    assertEquals(TransparencyMode.opaque, fragment.getTransparencyMode());
  }

  @Test
  public void itCreatesNewEngineInGroupFragmentWithRequestedSettings() {
    FlutterFragment fragment =
        FlutterFragment.withNewEngineInGroup("my_cached_engine_group")
            .dartEntrypoint("custom_entrypoint")
            .initialRoute("/custom/route")
            .shouldAttachEngineToActivity(false)
            .handleDeeplinking(true)
            .renderMode(RenderMode.texture)
            .transparencyMode(TransparencyMode.opaque)
            .build();

    TestDelegateFactory delegateFactory =
        new TestDelegateFactory(new FlutterActivityAndFragmentDelegate(fragment));

    fragment.setDelegateFactory(delegateFactory);

    assertEquals("my_cached_engine_group", fragment.getCachedEngineGroupId());
    assertEquals("custom_entrypoint", fragment.getDartEntrypointFunctionName());
    assertEquals("/custom/route", fragment.getInitialRoute());
    assertTrue(fragment.getFlutterEngineFlags().isEmpty());
    assertFalse(fragment.shouldAttachEngineToActivity());
    assertTrue(fragment.shouldHandleDeeplinking());
    assertNull(fragment.getCachedEngineId());
    assertTrue(fragment.shouldDestroyEngineWithHost());
    assertEquals(RenderMode.texture, fragment.getRenderMode());
    assertEquals(TransparencyMode.opaque, fragment.getTransparencyMode());
  }

  @Test
  public void itCreatesNewEngineFragmentThatDelaysFirstDrawWhenRequested() {
    FlutterFragment fragment =
        FlutterFragment.withNewEngine().shouldDelayFirstAndroidViewDraw(true).build();

    assertNotNull(fragment.shouldDelayFirstAndroidViewDraw());
  }

  @Test
  public void itDoesNotDestroyHostProvidedEngineByDefault() {
    FlutterActivityAndFragmentDelegate hostProvidedDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    when(hostProvidedDelegate.isFlutterEngineFromHost()).thenReturn(true);

    FlutterFragment newEngineFragment = FlutterFragment.withNewEngine().build();
    assertTrue(newEngineFragment.shouldDestroyEngineWithHost());
    newEngineFragment.setDelegateFactory(new TestDelegateFactory(hostProvidedDelegate));
    assertFalse(newEngineFragment.shouldDestroyEngineWithHost());

    FlutterFragment groupFragment =
        FlutterFragment.withNewEngineInGroup("my_cached_engine_group").build();
    assertTrue(groupFragment.shouldDestroyEngineWithHost());
    groupFragment.setDelegateFactory(new TestDelegateFactory(hostProvidedDelegate));
    assertFalse(groupFragment.shouldDestroyEngineWithHost());
  }

  @Test
  public void itCreatesCachedEngineFragmentWithExpectedDefaults() {
    FlutterFragment fragment = FlutterFragment.withCachedEngine("my_cached_engine").build();

    assertTrue(fragment.shouldAttachEngineToActivity());
    assertEquals("my_cached_engine", fragment.getCachedEngineId());
    assertFalse(fragment.shouldDestroyEngineWithHost());
    assertFalse(fragment.shouldDelayFirstAndroidViewDraw());
  }

  @Test
  public void itCreatesCachedEngineFragmentThatDestroysTheEngine() {
    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .destroyEngineWithFragment(true)
            .build();

    assertTrue(fragment.shouldAttachEngineToActivity());
    assertEquals("my_cached_engine", fragment.getCachedEngineId());
    assertTrue(fragment.shouldDestroyEngineWithHost());
  }

  @Test
  public void itCreatesCachedEngineFragmentThatDelaysFirstDrawWhenRequested() {
    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .shouldDelayFirstAndroidViewDraw(true)
            .build();

    assertNotNull(fragment.shouldDelayFirstAndroidViewDraw());
  }

  @Test
  public void itCanBeDetachedFromTheEngineAndStopSendingFurtherEvents() {
    FlutterActivityAndFragmentDelegate mockDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    TestDelegateFactory delegateFactory = new TestDelegateFactory(mockDelegate);
    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .destroyEngineWithFragment(true)
            .build();

    isDelegateAttached = true;
    when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
    doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();

    fragment.setDelegateFactory(delegateFactory);
    fragment.onStart();
    fragment.onResume();
    fragment.onPostResume();

    verify(mockDelegate, times(1)).onStart();
    verify(mockDelegate, times(1)).onResume();
    verify(mockDelegate, times(1)).onPostResume();

    fragment.onPause();
    fragment.detachFromFlutterEngine();
    verify(mockDelegate, times(1)).onPause();
    verify(mockDelegate, times(1)).onDestroyView();
    verify(mockDelegate, times(1)).onDetach();

    fragment.onStop();
    verify(mockDelegate, never()).onStop();

    fragment.onStart();
    fragment.onResume();
    fragment.onPostResume();
    // No more events through to the delegate.
    verify(mockDelegate, times(1)).onStart();
    verify(mockDelegate, times(1)).onResume();
    verify(mockDelegate, times(1)).onPostResume();

    fragment.onDestroy();
    // 1 time same as before.
    verify(mockDelegate, times(1)).onDestroyView();
    verify(mockDelegate, times(1)).onDetach();
  }

  @Test
  public void itDoesNotReleaseEnginewhenDetachFromFlutterEngine() {
    FlutterActivityAndFragmentDelegate mockDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    isDelegateAttached = true;
    when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
    doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();
    TestDelegateFactory delegateFactory = new TestDelegateFactory(mockDelegate);

    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .destroyEngineWithFragment(true)
            .build();

    fragment.setDelegateFactory(delegateFactory);
    fragment.onStart();
    fragment.onResume();
    fragment.onPostResume();
    fragment.onPause();

    assertTrue(mockDelegate.isAttached());
    fragment.detachFromFlutterEngine();
    verify(mockDelegate, times(1)).onDetach();
    verify(mockDelegate, never()).release();
    assertFalse(mockDelegate.isAttached());
  }

  @Test
  @Config(sdk = {Build.API_LEVELS.API_32, Build.API_LEVELS.API_33, Build.API_LEVELS.API_34})
  public void itDisablesBackCallbackOnDetachFromFlutterEngine() {
    FlutterActivityAndFragmentDelegate mockDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    isDelegateAttached = true;
    when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
    doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();
    TestDelegateFactory delegateFactory = new TestDelegateFactory(mockDelegate);

    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build();
    fragment.setDelegateFactory(delegateFactory);

    fragment.setFrameworkHandlesBack(true);
    assertTrue(fragment.onBackPressedCallback.isEnabled());
    assertTrue(fragment.getBackCallbackState());

    fragment.detachFromFlutterEngine();
    assertFalse(fragment.onBackPressedCallback.isEnabled());
    assertFalse(fragment.getBackCallbackState());
  }

  @Test
  public void itReleaseEngineWhenOnDetach() {
    FlutterActivityAndFragmentDelegate mockDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    isDelegateAttached = true;
    when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
    doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();
    TestDelegateFactory delegateFactory = new TestDelegateFactory(mockDelegate);

    FlutterFragment fragment =
        spy(
            FlutterFragment.withCachedEngine("my_cached_engine")
                .destroyEngineWithFragment(true)
                .build());
    when(fragment.getContext()).thenReturn(mock(Context.class));

    fragment.setDelegateFactory(delegateFactory);
    fragment.onStart();
    fragment.onResume();
    fragment.onPostResume();
    fragment.onPause();

    assertTrue(mockDelegate.isAttached());
    fragment.onDetach();
    verify(mockDelegate, times(1)).onDetach();
    verify(mockDelegate, times(1)).release();
    assertFalse(mockDelegate.isAttached());
  }

  @Test
  public void itReturnsExclusiveAppComponent() {
    FlutterFragment fragment = FlutterFragment.createDefault();
    FlutterActivityAndFragmentDelegate delegate = new FlutterActivityAndFragmentDelegate(fragment);
    TestDelegateFactory delegateFactory = new TestDelegateFactory(delegate);
    fragment.setDelegateFactory(delegateFactory);

    assertEquals(fragment.getExclusiveAppComponent(), delegate);
  }

  @Test
  @Config(sdk = Build.API_LEVELS.API_33)
  @TargetApi(Build.API_LEVELS.API_33)
  public void itDelegatesOnBackPressedWithSetFrameworkHandlesBackForSdk33() {
    // We need to mock FlutterJNI to avoid triggering native code.
    FlutterJNI flutterJNI = mock(FlutterJNI.class);
    when(flutterJNI.isAttached()).thenReturn(true);

    FlutterEngine flutterEngine =
        new FlutterEngine(ctx, new FlutterLoader(), flutterJNI, null, false);
    FlutterEngineCache.getInstance().put("my_cached_engine", flutterEngine);

    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            // This enables the use of onBackPressedCallback, which is what
            // sends backs to the framework if setFrameworkHandlesBack is true.
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build();

    try (ActivityScenario<FragmentActivity> scenario =
        ActivityScenario.launch(FragmentActivity.class)) {
      scenario.onActivity(
          activity -> {
            activity
                .getSupportFragmentManager()
                .beginTransaction()
                .add(android.R.id.content, fragment)
                .commitNow();

            FlutterActivityAndFragmentDelegate mockDelegate =
                mock(FlutterActivityAndFragmentDelegate.class);
            isDelegateAttached = true;
            when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
            doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();
            TestDelegateFactory delegateFactory = new TestDelegateFactory(mockDelegate);
            fragment.setDelegateFactory(delegateFactory);

            // Calling onBackPressed now will still be handled by Android (the default),
            // until setFrameworkHandlesBack is set to true.
            activity.getOnBackPressedDispatcher().onBackPressed();
            verify(mockDelegate, times(0)).onBackPressed();

            // Setting setFrameworkHandlesBack to true means the delegate will receive
            // the back and Android won't handle it.
            fragment.setFrameworkHandlesBack(true);
            activity.getOnBackPressedDispatcher().onBackPressed();
            verify(mockDelegate, times(1)).onBackPressed();
          });
    }
  }

  @Test
  @Config(sdk = {Build.API_LEVELS.API_33, Build.API_LEVELS.API_34})
  public void itPreservesFrameworkBackStateReplayedDuringAttach() {
    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build();
    FlutterActivityAndFragmentDelegate mockDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    when(mockDelegate.isAttached()).thenReturn(true);
    when(mockDelegate.onCreateView(any(), any(), any(), anyInt(), anyBoolean()))
        .thenReturn(new View(ctx));
    doAnswer(
            invocation -> {
              // PlatformPlugin replays the cached engine's back state during onAttach.
              fragment.setFrameworkHandlesBack(true);
              return null;
            })
        .when(mockDelegate)
        .onAttach(any());
    fragment.setDelegateFactory(new TestDelegateFactory(mockDelegate));

    try (ActivityScenario<FragmentActivity> scenario =
        ActivityScenario.launch(FragmentActivity.class)) {
      scenario.onActivity(
          activity -> {
            activity
                .getSupportFragmentManager()
                .beginTransaction()
                .add(android.R.id.content, fragment)
                .commitNow();

            activity.getOnBackPressedDispatcher().onBackPressed();

            if (android.os.Build.VERSION.SDK_INT >= Build.API_LEVELS.API_34) {
              verify(mockDelegate).commitBackGesture();
            } else {
              verify(mockDelegate).onBackPressed();
            }
          });
    }
  }

  @Test
  @Config(sdk = Build.API_LEVELS.API_34)
  @TargetApi(Build.API_LEVELS.API_34)
  public void itDelegatesOnBackPressedWithSetFrameworkHandlesBackForSdk34OrHigher() {
    // We need to mock FlutterJNI to avoid triggering native code.
    FlutterJNI flutterJNI = mock(FlutterJNI.class);
    when(flutterJNI.isAttached()).thenReturn(true);

    FlutterEngine flutterEngine =
        new FlutterEngine(ctx, new FlutterLoader(), flutterJNI, null, false);
    FlutterEngineCache.getInstance().put("my_cached_engine", flutterEngine);

    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            // This enables the use of onBackPressedCallback, which is what
            // sends backs to the framework if setFrameworkHandlesBack is true.
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build();

    try (ActivityScenario<FragmentActivity> scenario =
        ActivityScenario.launch(FragmentActivity.class)) {
      scenario.onActivity(
          activity -> {
            activity
                .getSupportFragmentManager()
                .beginTransaction()
                .add(android.R.id.content, fragment)
                .commitNow();

            FlutterActivityAndFragmentDelegate mockDelegate =
                mock(FlutterActivityAndFragmentDelegate.class);
            isDelegateAttached = true;
            when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
            doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();
            TestDelegateFactory delegateFactory = new TestDelegateFactory(mockDelegate);
            fragment.setDelegateFactory(delegateFactory);

            BackEventCompat mockBackEvent = mock(BackEventCompat.class);
            OnBackPressedDispatcher dispatcher = activity.getOnBackPressedDispatcher();

            // Back gesture events now will still be handled by Android (the default),
            // until setFrameworkHandlesBack is set to true.
            dispatcher.dispatchOnBackStarted(mockBackEvent);
            dispatcher.dispatchOnBackProgressed(mockBackEvent);
            dispatcher.onBackPressed();
            dispatcher.dispatchOnBackCancelled();
            verify(mockDelegate, times(0)).startBackGesture(any());
            verify(mockDelegate, times(0)).updateBackGestureProgress(any());
            verify(mockDelegate, times(0)).commitBackGesture();
            verify(mockDelegate, times(0)).cancelBackGesture();

            // Setting setFrameworkHandlesBack to true means the delegate will receive
            // the back and Android won't handle it.
            fragment.setFrameworkHandlesBack(true);
            dispatcher.dispatchOnBackStarted(mockBackEvent);
            dispatcher.dispatchOnBackProgressed(mockBackEvent);
            dispatcher.onBackPressed();
            dispatcher.dispatchOnBackCancelled();
            verify(mockDelegate, times(1)).startBackGesture(any());
            verify(mockDelegate, times(1)).updateBackGestureProgress(any());
            verify(mockDelegate, times(1)).commitBackGesture();
            verify(mockDelegate, times(1)).cancelBackGesture();
          });
    }
  }

  @Test
  public void itHandlesPopSystemNavigationAutomaticallyWhenEnabled() {
    // We need to mock FlutterJNI to avoid triggering native code.
    FlutterJNI flutterJNI = mock(FlutterJNI.class);
    when(flutterJNI.isAttached()).thenReturn(true);

    FlutterEngine flutterEngine =
        new FlutterEngine(ctx, new FlutterLoader(), flutterJNI, null, false);
    FlutterEngineCache.getInstance().put("my_cached_engine", flutterEngine);

    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build();

    try (ActivityScenario<FragmentActivity> scenario =
        ActivityScenario.launch(FragmentActivity.class)) {
      scenario.onActivity(
          activity -> {
            activity
                .getSupportFragmentManager()
                .beginTransaction()
                .add(android.R.id.content, fragment)
                .commitNow();
            final AtomicBoolean onBackPressedCalled = new AtomicBoolean(false);
            OnBackPressedCallback callback =
                new OnBackPressedCallback(true) {
                  @Override
                  public void handleOnBackPressed() {
                    onBackPressedCalled.set(true);
                  }
                };
            activity.getOnBackPressedDispatcher().addCallback(callback);

            FlutterActivityAndFragmentDelegate mockDelegate =
                mock(FlutterActivityAndFragmentDelegate.class);
            TestDelegateFactory delegateFactory = new TestDelegateFactory(mockDelegate);
            fragment.setDelegateFactory(delegateFactory);

            assertTrue(callback.isEnabled());

            assertTrue(fragment.popSystemNavigator());

            verify(mockDelegate, never()).onBackPressed();
            assertTrue(onBackPressedCalled.get());
            assertTrue(callback.isEnabled());

            callback.setEnabled(false);
            assertFalse(callback.isEnabled());
            assertTrue(fragment.popSystemNavigator());

            verify(mockDelegate, never()).onBackPressed();
            assertFalse(callback.isEnabled());
          });
    }
  }

  @Test
  @Config(sdk = {Build.API_LEVELS.API_32, Build.API_LEVELS.API_33, Build.API_LEVELS.API_34})
  public void itDoesNotReEnableBackCallbackWhenEvictedDuringPopSystemNavigator() {
    FlutterJNI flutterJNI = mock(FlutterJNI.class);
    when(flutterJNI.isAttached()).thenReturn(true);
    FlutterEngine flutterEngine =
        new FlutterEngine(ctx, new FlutterLoader(), flutterJNI, null, false);
    enginesToDestroy.add(flutterEngine);
    ArgumentCaptor<PlatformMessageHandler> handlerCaptor =
        ArgumentCaptor.forClass(PlatformMessageHandler.class);
    verify(flutterJNI).setPlatformMessageHandler(handlerCaptor.capture());
    PlatformMessageHandler messageHandler = handlerCaptor.getValue();
    FlutterEngineCache.getInstance().put("my_cached_engine", flutterEngine);

    FlutterFragment firstFragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build();
    FlutterFragment secondFragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build();

    try (ActivityScenario<FragmentActivity> scenario =
        ActivityScenario.launch(FragmentActivity.class)) {
      scenario.onActivity(
          activity -> {
            final AtomicBoolean fallbackCalled = new AtomicBoolean(false);
            // Register fallback callback before adding firstFragment so OnBackPressedDispatcher
            // invokes it when firstFragment temporarily disables its own callback.
            activity
                .getOnBackPressedDispatcher()
                .addCallback(
                    new OnBackPressedCallback(true) {
                      @Override
                      public void handleOnBackPressed() {
                        fallbackCalled.set(true);
                        // Synchronously attaching secondFragment to the same engine evicts
                        // firstFragment during dispatch.
                        activity
                            .getSupportFragmentManager()
                            .beginTransaction()
                            .add(android.R.id.content, secondFragment)
                            .commitNow();
                      }
                    });

            activity
                .getSupportFragmentManager()
                .beginTransaction()
                .add(android.R.id.content, firstFragment)
                .commitNow();

            sendFrameworkHandlesBack(messageHandler, true);
            assertTrue(firstFragment.onBackPressedCallback.isEnabled());

            assertTrue(firstFragment.popSystemNavigator());
            assertTrue(fallbackCalled.get());
            assertFalse(firstFragment.onBackPressedCallback.isEnabled());
            assertTrue(secondFragment.onBackPressedCallback.isEnabled());
          });
    }
  }

  @Test
  @Config(sdk = {Build.API_LEVELS.API_32, Build.API_LEVELS.API_33, Build.API_LEVELS.API_34})
  public void itRestoresBackCallbackAfterPopSystemNavigatorWhenStillAttached() {
    FlutterJNI flutterJNI = mock(FlutterJNI.class);
    when(flutterJNI.isAttached()).thenReturn(true);
    FlutterEngine flutterEngine =
        new FlutterEngine(ctx, new FlutterLoader(), flutterJNI, null, false);
    enginesToDestroy.add(flutterEngine);
    ArgumentCaptor<PlatformMessageHandler> handlerCaptor =
        ArgumentCaptor.forClass(PlatformMessageHandler.class);
    verify(flutterJNI).setPlatformMessageHandler(handlerCaptor.capture());
    PlatformMessageHandler messageHandler = handlerCaptor.getValue();
    FlutterEngineCache.getInstance().put("my_cached_engine", flutterEngine);

    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build();

    try (ActivityScenario<FragmentActivity> scenario =
        ActivityScenario.launch(FragmentActivity.class)) {
      scenario.onActivity(
          activity -> {
            final AtomicBoolean fallbackCalled = new AtomicBoolean(false);
            activity
                .getOnBackPressedDispatcher()
                .addCallback(
                    new OnBackPressedCallback(true) {
                      @Override
                      public void handleOnBackPressed() {
                        fallbackCalled.set(true);
                      }
                    });

            activity
                .getSupportFragmentManager()
                .beginTransaction()
                .add(android.R.id.content, fragment)
                .commitNow();

            sendFrameworkHandlesBack(messageHandler, true);
            assertTrue(fragment.onBackPressedCallback.isEnabled());

            assertTrue(fragment.popSystemNavigator());
            assertTrue(fallbackCalled.get());
            assertTrue(fragment.onBackPressedCallback.isEnabled());
          });
    }
  }

  @Test
  @Config(sdk = {Build.API_LEVELS.API_32, Build.API_LEVELS.API_33, Build.API_LEVELS.API_34})
  public void itDoesNotReEnableBackCallbackWhenDisabledDuringPopSystemNavigator() {
    FlutterJNI flutterJNI = mock(FlutterJNI.class);
    when(flutterJNI.isAttached()).thenReturn(true);
    FlutterEngine flutterEngine =
        new FlutterEngine(ctx, new FlutterLoader(), flutterJNI, null, false);
    enginesToDestroy.add(flutterEngine);
    ArgumentCaptor<PlatformMessageHandler> handlerCaptor =
        ArgumentCaptor.forClass(PlatformMessageHandler.class);
    verify(flutterJNI).setPlatformMessageHandler(handlerCaptor.capture());
    PlatformMessageHandler messageHandler = handlerCaptor.getValue();
    FlutterEngineCache.getInstance().put("my_cached_engine", flutterEngine);

    FlutterFragment fragment =
        FlutterFragment.withCachedEngine("my_cached_engine")
            .shouldAutomaticallyHandleOnBackPressed(true)
            .build();

    try (ActivityScenario<FragmentActivity> scenario =
        ActivityScenario.launch(FragmentActivity.class)) {
      scenario.onActivity(
          activity -> {
            final AtomicBoolean fallbackCalled = new AtomicBoolean(false);
            activity
                .getOnBackPressedDispatcher()
                .addCallback(
                    new OnBackPressedCallback(true) {
                      @Override
                      public void handleOnBackPressed() {
                        fallbackCalled.set(true);
                        // Explicitly disable framework back handling while the same delegate
                        // remains attached.
                        fragment.setFrameworkHandlesBack(false);
                      }
                    });

            activity
                .getSupportFragmentManager()
                .beginTransaction()
                .add(android.R.id.content, fragment)
                .commitNow();

            sendFrameworkHandlesBack(messageHandler, true);
            assertTrue(fragment.onBackPressedCallback.isEnabled());

            assertTrue(fragment.popSystemNavigator());
            assertTrue(fallbackCalled.get());
            assertTrue(fragment.delegate.isAttached());
            assertFalse(fragment.onBackPressedCallback.isEnabled());
          });
    }
  }

  @Test
  public void itRegistersComponentCallbacks() {
    FlutterActivityAndFragmentDelegate mockDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    isDelegateAttached = true;
    when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
    doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();
    TestDelegateFactory delegateFactory = new TestDelegateFactory(mockDelegate);

    Context spyCtx = spy(ctx);
    // We need to mock FlutterJNI to avoid triggering native code.
    FlutterJNI flutterJNI = mock(FlutterJNI.class);
    when(flutterJNI.isAttached()).thenReturn(true);

    FlutterEngine flutterEngine =
        new FlutterEngine(spyCtx, new FlutterLoader(), flutterJNI, null, false);
    FlutterEngineCache.getInstance().put("my_cached_engine", flutterEngine);

    FlutterFragment fragment = spy(FlutterFragment.withCachedEngine("my_cached_engine").build());
    when(fragment.getContext()).thenReturn(spyCtx);
    fragment.setDelegateFactory(delegateFactory);

    fragment.onAttach(spyCtx);
    verify(spyCtx, times(1)).registerComponentCallbacks(any());
    verify(spyCtx, never()).unregisterComponentCallbacks(any());

    fragment.onDetach();
    verify(spyCtx, times(1)).registerComponentCallbacks(any());
    verify(spyCtx, times(1)).unregisterComponentCallbacks(any());
  }

  @Test
  public void newEngineFragmentBuilderSetsFlutterEngineFlags() {
    List<String> flags = Arrays.asList("--trace-startup", "--verbose-logging");
    FlutterFragment fragment = FlutterFragment.withNewEngine().flutterEngineFlags(flags).build();

    assertEquals(flags, fragment.getFlutterEngineFlags());
  }

  @Test
  @SuppressWarnings("deprecation")
  public void newEngineFragmentBuilderSetsFlutterShellArgsViaFlutterEngineFlags() {
    FlutterShellArgs shellArgs =
        new FlutterShellArgs(new String[] {"--trace-startup", "--verbose-logging"});
    FlutterFragment fragment = FlutterFragment.withNewEngine().flutterShellArgs(shellArgs).build();

    assertEquals(
        Arrays.asList("--trace-startup", "--verbose-logging"), fragment.getFlutterEngineFlags());
  }

  @Test
  public void flutterFragment_forwardsOverriddenFlutterShellArgsToEngineFlags() {
    FragmentWithOverriddenShellArgs fragment = new FragmentWithOverriddenShellArgs();
    Bundle args = new Bundle();
    fragment.setArguments(args);

    List<String> flags = fragment.getFlutterEngineFlags();
    assertEquals(2, flags.size());
    assertTrue(flags.contains("--frag-flag-1"));
    assertTrue(flags.contains("--frag-flag-2"));

    List<ShadowLog.LogItem> logs = ShadowLog.getLogsForTag("FlutterFragment");
    boolean hasDeprecationWarning = false;
    for (ShadowLog.LogItem log : logs) {
      if (log.msg.contains("FlutterShellArgs is deprecated")) {
        hasDeprecationWarning = true;
        break;
      }
    }
    assertTrue(hasDeprecationWarning);
  }

  @Test
  public void flutterFragment_superGetFlutterShellArgsDoesNotCauseRecursion() {
    FragmentWithSuperShellArgs fragment = new FragmentWithSuperShellArgs();
    Bundle args = new Bundle();
    fragment.setArguments(args);

    List<String> flags = fragment.getFlutterEngineFlags();
    assertEquals(1, flags.size());
    assertTrue(flags.contains(FragmentWithSuperShellArgs.APPENDED_FLAG));
  }

  @Test
  public void flutterFragment_superGetFlutterShellArgsIncludesInitialFlagsAndAppendedFlag() {
    FragmentWithSuperShellArgs fragment = new FragmentWithSuperShellArgs();
    Bundle args = new Bundle();
    args.putStringArray(
        FlutterFragment.ARG_FLUTTER_INITIALIZATION_ARGS, new String[] {"--frag-flag-1"});
    fragment.setArguments(args);

    List<String> flags = fragment.getFlutterEngineFlags();
    assertEquals(2, flags.size());
    assertTrue(flags.contains("--frag-flag-1"));
    assertTrue(flags.contains(FragmentWithSuperShellArgs.APPENDED_FLAG));
  }

  public static class FragmentWithOverriddenShellArgs extends FlutterFragment {
    @NonNull
    @Override
    @SuppressWarnings("deprecation")
    public FlutterShellArgs getFlutterShellArgs() {
      return new FlutterShellArgs(new String[] {"--frag-flag-1", "--frag-flag-2"});
    }
  }

  public static class FragmentWithSuperShellArgs extends FlutterFragment {
    public static final String APPENDED_FLAG = "--appended-frag-flag";

    @NonNull
    @Override
    @SuppressWarnings("deprecation")
    public FlutterShellArgs getFlutterShellArgs() {
      FlutterShellArgs args = super.getFlutterShellArgs();
      args.add(APPENDED_FLAG);
      return args;
    }
  }
}
