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
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.annotation.SuppressLint;
import android.annotation.TargetApi;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.Looper;
import android.window.BackEvent;
import android.window.OnBackAnimationCallback;
import android.window.OnBackInvokedCallback;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.RequiresApi;
import androidx.lifecycle.DefaultLifecycleObserver;
import androidx.lifecycle.LifecycleOwner;
import androidx.test.core.app.ActivityScenario;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.Build.API_LEVELS;
import io.flutter.FlutterInjector;
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngineCache;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.FlutterShellArgs;
import io.flutter.embedding.engine.dart.PlatformMessageHandler;
import io.flutter.embedding.engine.loader.FlutterLoader;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding.OnSaveInstanceStateListener;
import io.flutter.plugin.common.JSONMethodCodec;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugins.GeneratedPluginRegistrant;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import org.junit.After;
import org.junit.Before;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.mockito.MockedStatic;
import org.robolectric.Robolectric;
import org.robolectric.Shadows;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.Config;
import org.robolectric.shadows.ShadowLog;

@RunWith(AndroidJUnit4.class)
public class FlutterActivityTest {
  private final Context ctx = ApplicationProvider.getApplicationContext();
  private final List<FlutterEngine> enginesToDestroy = new ArrayList<>();
  boolean isDelegateAttached;

  @Before
  public void setUp() {
    FlutterInjector.reset();
    GeneratedPluginRegistrant.clearRegisteredEngines();
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    when(mockFlutterJNI.isAttached()).thenReturn(true);
    FlutterJNI.Factory mockFlutterJNIFactory = mock(FlutterJNI.Factory.class);
    when(mockFlutterJNIFactory.provideFlutterJNI()).thenReturn(mockFlutterJNI);
    FlutterInjector.setInstance(
        new FlutterInjector.Builder().setFlutterJNIFactory(mockFlutterJNIFactory).build());
  }

  @After
  public void tearDown() {
    FlutterActivityWithRetainedEngine.retainedEngine = null;
    FlutterActivityWithFreshProvidedEngine.providedEngine = null;
    for (FlutterEngine engine : enginesToDestroy) {
      if (FlutterEngine.engineForId(engine.getEngineId()) != null) {
        engine.destroy();
      }
    }
    enginesToDestroy.clear();
    FlutterEngineCache.getInstance().clear();
    GeneratedPluginRegistrant.clearRegisteredEngines();
    FlutterInjector.reset();
  }

  @Test
  public void flutterViewHasId() {
    Intent intent = FlutterActivity.createDefaultIntent(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity activity = activityController.get();

    activity.onCreate(null);
    assertNotNull(activity.findViewById(FlutterActivity.FLUTTER_VIEW_ID));
    assertTrue(activity.findViewById(FlutterActivity.FLUTTER_VIEW_ID) instanceof FlutterView);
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

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  @TargetApi(API_LEVELS.API_34)
  public void whenUsingCachedEngine_predictiveBackStateIsPreservedOnRecreate() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    FlutterEngine cachedEngine = new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni);
    enginesToDestroy.add(cachedEngine);
    ArgumentCaptor<PlatformMessageHandler> handlerCaptor =
        ArgumentCaptor.forClass(PlatformMessageHandler.class);
    verify(mockFlutterJni).setPlatformMessageHandler(handlerCaptor.capture());
    PlatformMessageHandler messageHandler = handlerCaptor.getValue();
    FlutterEngineCache.getInstance().put("my_cached_engine", cachedEngine);

    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityScenario<FlutterActivity> flutterActivityScenario = ActivityScenario.launch(intent);

    // Set to framework handling via PlatformChannel, recreate, and verify state is preserved.
    flutterActivityScenario.onActivity(
        activity -> {
          sendFrameworkHandlesBack(messageHandler, true);
          assertTrue(activity.hasRegisteredBackCallback);
        });

    flutterActivityScenario.recreate();
    flutterActivityScenario.onActivity(activity -> assertTrue(activity.hasRegisteredBackCallback));

    // Clean up.
    flutterActivityScenario.close();
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  @TargetApi(API_LEVELS.API_34)
  public void whenUsingCachedEngine_freshEngineDoesNotRestoreStaleSavedBackState() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI firstJni = mock(FlutterJNI.class);
    when(firstJni.isAttached()).thenReturn(true);
    FlutterEngine firstEngine = new FlutterEngine(ctx, mockFlutterLoader, firstJni);
    enginesToDestroy.add(firstEngine);
    ArgumentCaptor<PlatformMessageHandler> handlerCaptor =
        ArgumentCaptor.forClass(PlatformMessageHandler.class);
    verify(firstJni).setPlatformMessageHandler(handlerCaptor.capture());
    PlatformMessageHandler messageHandler = handlerCaptor.getValue();
    FlutterEngineCache.getInstance().put("my_cached_engine", firstEngine);

    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterActivity> firstController =
        Robolectric.buildActivity(FlutterActivity.class, intent).setup();
    sendFrameworkHandlesBack(messageHandler, true);
    assertTrue(firstController.get().hasRegisteredBackCallback);

    Bundle savedState = new Bundle();
    firstController.pause().stop().saveInstanceState(savedState).destroy();
    // Explicitly seed the removed legacy bundle key to verify it is ignored even when present.
    savedState.putBoolean("enableOnBackInvokedCallbackState", true);

    // Simulate process death where a fresh engine (with no PlatformChannel back state yet) is
    // re-populated under the same cache ID before Activity restoration.
    FlutterJNI freshJni = mock(FlutterJNI.class);
    when(freshJni.isAttached()).thenReturn(true);
    FlutterEngine freshEngine = new FlutterEngine(ctx, mockFlutterLoader, freshJni);
    enginesToDestroy.add(freshEngine);
    FlutterEngineCache.getInstance().put("my_cached_engine", freshEngine);

    ActivityController<FlutterActivity> secondController =
        Robolectric.buildActivity(FlutterActivity.class, intent)
            .create(savedState)
            .start()
            .resume();
    try {
      assertFalse(secondController.get().hasRegisteredBackCallback);
    } finally {
      secondController.pause().stop().destroy();
    }
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  @TargetApi(API_LEVELS.API_34)
  public void whenNotUsingCachedEngine_predictiveBackStateIsNotSaved() {
    ActivityScenario<FlutterActivity> flutterActivityScenario =
        ActivityScenario.launch(FlutterActivity.class);

    // Set to framework handling and then recreate the activity and check the state is preserved.
    flutterActivityScenario.onActivity(activity -> activity.setFrameworkHandlesBack(true));

    flutterActivityScenario.recreate();
    flutterActivityScenario.onActivity(activity -> assertFalse(activity.hasRegisteredBackCallback));

    // Clean up.
    flutterActivityScenario.close();
  }

  // TODO(garyq): Robolectric does not yet support android api 33 yet. Switch to a robolectric
  // test that directly exercises the OnBackInvoked APIs when API 33 is supported.
  @Test
  @TargetApi(API_LEVELS.API_33)
  public void itRegistersOnBackInvokedCallbackOnChangingFrameworkHandlesBack() {
    Intent intent = FlutterActivityWithReportFullyDrawn.createDefaultIntent(ctx);
    ActivityController<FlutterActivityWithReportFullyDrawn> activityController =
        Robolectric.buildActivity(FlutterActivityWithReportFullyDrawn.class, intent);
    FlutterActivityWithReportFullyDrawn activity = spy(activityController.get());

    activity.onCreate(null);

    verify(activity, times(0)).registerOnBackInvokedCallback();

    activity.setFrameworkHandlesBack(false);
    verify(activity, times(0)).registerOnBackInvokedCallback();

    activity.setFrameworkHandlesBack(true);
    verify(activity, times(1)).registerOnBackInvokedCallback();
  }

  // TODO(garyq): Robolectric does not yet support android api 33 yet. Switch to a robolectric
  // test that directly exercises the OnBackInvoked APIs when API 33 is supported.
  @Test
  @TargetApi(API_LEVELS.API_33)
  public void itUnregistersOnBackInvokedCallbackOnRelease() {
    Intent intent = FlutterActivityWithReportFullyDrawn.createDefaultIntent(ctx);
    ActivityController<FlutterActivityWithReportFullyDrawn> activityController =
        Robolectric.buildActivity(FlutterActivityWithReportFullyDrawn.class, intent);
    FlutterActivityWithReportFullyDrawn activity = spy(activityController.get());

    activity.release();

    verify(activity, times(1)).unregisterOnBackInvokedCallback();
  }

  @Test
  @Config(sdk = {API_LEVELS.API_33, API_LEVELS.API_34})
  @TargetApi(API_LEVELS.API_33)
  public void itUnregistersOnBackInvokedCallbackWhenEvictedByAnotherActivity() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    FlutterEngine cachedEngine = new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni);
    enginesToDestroy.add(cachedEngine);
    ArgumentCaptor<PlatformMessageHandler> handlerCaptor =
        ArgumentCaptor.forClass(PlatformMessageHandler.class);
    verify(mockFlutterJni).setPlatformMessageHandler(handlerCaptor.capture());
    PlatformMessageHandler messageHandler = handlerCaptor.getValue();
    FlutterEngineCache.getInstance().put("my_cached_engine", cachedEngine);

    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterActivity> firstController =
        Robolectric.buildActivity(FlutterActivity.class, intent).setup();
    sendFrameworkHandlesBack(messageHandler, true);
    assertTrue(firstController.get().hasRegisteredBackCallback);

    // Launching a second Activity on the same cached engine evicts the first via
    // detachFromFlutterEngine().
    ActivityController<FlutterActivity> secondController =
        Robolectric.buildActivity(FlutterActivity.class, intent).setup();
    try {
      assertFalse(firstController.get().hasRegisteredBackCallback);
      assertTrue(secondController.get().hasRegisteredBackCallback);
    } finally {
      secondController.pause().stop().destroy();
      firstController.pause().stop().destroy();
    }
  }

  @Test
  @Config(sdk = API_LEVELS.API_32)
  public void onBackInvokedCallbackIsNullForSdk32OrLower() {
    Intent intent = FlutterActivity.createDefaultIntent(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    assertNull(
        "onBackInvokedCallback should be null for SDK 32 or lower",
        flutterActivity.getOnBackInvokedCallback());
  }

  @Test
  @Config(sdk = API_LEVELS.API_33)
  @TargetApi(API_LEVELS.API_33)
  public void onBackInvokedCallbackCallsOnBackPressedForSdk33() {
    Intent intent = FlutterActivityWithMockBackInvokedHandling.createDefaultIntent(ctx);
    ActivityController<FlutterActivityWithMockBackInvokedHandling> activityController =
        Robolectric.buildActivity(FlutterActivityWithMockBackInvokedHandling.class, intent);
    FlutterActivityWithMockBackInvokedHandling activity = activityController.get();

    OnBackInvokedCallback callback = activity.getOnBackInvokedCallback();
    assertNotNull("onBackInvokedCallback should not be null for SDK 33", callback);

    callback.onBackInvoked();
    assertEquals("Expected onBackPressed to be called 1 times", 1, activity.onBackPressedCounter);
  }

  @Test
  @Config(sdk = API_LEVELS.API_34)
  @TargetApi(API_LEVELS.API_34)
  public void itHandlesOnBackAnimationCallbackAsExpectedForSdk34OrHigher() {
    Intent intent = FlutterActivityWithMockBackInvokedHandling.createDefaultIntent(ctx);
    ActivityController<FlutterActivityWithMockBackInvokedHandling> activityController =
        Robolectric.buildActivity(FlutterActivityWithMockBackInvokedHandling.class, intent);
    FlutterActivityWithMockBackInvokedHandling activity = activityController.get();

    assertTrue(
        "onBackInvokedCallback should be an instance of OnBackAnimationCallback for SDK 34 or higher",
        activity.getOnBackInvokedCallback() instanceof OnBackAnimationCallback);

    OnBackAnimationCallback callback =
        (OnBackAnimationCallback) activity.getOnBackInvokedCallback();

    BackEvent mockBackEvent = mock(BackEvent.class);
    callback.onBackStarted(mockBackEvent);
    assertEquals(
        "Expected startBackGesture to be called 1 times", 1, activity.startBackGestureCounter);

    callback.onBackProgressed(mockBackEvent);
    assertEquals(
        "Expected updateBackGestureProgress to be called 1 times",
        1,
        activity.updateBackGestureProgressCounter);

    callback.onBackInvoked();
    assertEquals(
        "Expected commitBackGesture to be called 1 times", 1, activity.commitBackGestureCounter);

    callback.onBackCancelled();
    assertEquals(
        "Expected cancelBackGesture to be called 1 times", 1, activity.cancelBackGestureCounter);
  }

  @Test
  public void itCreatesDefaultIntentWithExpectedDefaults() {
    Intent intent = FlutterActivity.createDefaultIntent(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();
    flutterActivity.setDelegate(new FlutterActivityAndFragmentDelegate(flutterActivity));

    assertEquals("main", flutterActivity.getDartEntrypointFunctionName());
    assertNull(flutterActivity.getDartEntrypointLibraryUri());
    assertNull(flutterActivity.getDartEntrypointArgs());
    assertEquals("/", flutterActivity.getInitialRoute());
    assertTrue(flutterActivity.getFlutterEngineFlags().isEmpty());
    assertTrue(flutterActivity.shouldAttachEngineToActivity());
    assertNull(flutterActivity.getCachedEngineId());
    assertTrue(flutterActivity.shouldDestroyEngineWithHost());
    assertEquals(BackgroundMode.opaque, flutterActivity.getBackgroundMode());
    assertEquals(RenderMode.surface, flutterActivity.getRenderMode());
    assertEquals(TransparencyMode.opaque, flutterActivity.getTransparencyMode());
  }

  @Test
  public void itDestroysNewEngineWhenIntentIsMissingParameter() {
    // All clients should use the static members of FlutterActivity to construct an
    // Intent. Missing extras is an error. However, Flutter has number of tests that
    // don't seem to use the static members of FlutterActivity to construct the
    // launching Intent, so this test explicitly verifies that even illegal Intents
    // result in the automatic destruction of a non-cached FlutterEngine, which prevents
    // the breakage of memory usage benchmark tests.
    Intent intent = new Intent(ctx, FlutterActivity.class);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();
    flutterActivity.setDelegate(new FlutterActivityAndFragmentDelegate(flutterActivity));

    assertTrue(flutterActivity.shouldDestroyEngineWithHost());
  }

  @Test
  public void itDoesNotDestroyFlutterEngineWhenProvidedByHost() {
    Intent intent = new Intent(ctx, FlutterActivityWithProvidedEngine.class);
    ActivityController<FlutterActivityWithProvidedEngine> activityController =
        Robolectric.buildActivity(FlutterActivityWithProvidedEngine.class, intent);
    activityController.create();
    FlutterActivityWithProvidedEngine flutterActivity = activityController.get();

    assertFalse(flutterActivity.shouldDestroyEngineWithHost());
  }

  @Test
  public void itCreatesNewEngineIntentWithRequestedSettings() {
    Intent intent =
        FlutterActivity.withNewEngine()
            .initialRoute("/custom/route")
            .dartEntrypointArgs(new ArrayList<String>(Arrays.asList("foo", "bar")))
            .backgroundMode(BackgroundMode.transparent)
            .build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();
    flutterActivity.setDelegate(new FlutterActivityAndFragmentDelegate(flutterActivity));

    assertEquals("/custom/route", flutterActivity.getInitialRoute());
    assertArrayEquals(
        new String[] {"foo", "bar"}, flutterActivity.getDartEntrypointArgs().toArray());
    assertTrue(flutterActivity.getFlutterEngineFlags().isEmpty());
    assertTrue(flutterActivity.shouldAttachEngineToActivity());
    assertNull(flutterActivity.getCachedEngineId());
    assertTrue(flutterActivity.shouldDestroyEngineWithHost());
    assertEquals(BackgroundMode.transparent, flutterActivity.getBackgroundMode());
    assertEquals(RenderMode.texture, flutterActivity.getRenderMode());
    assertEquals(TransparencyMode.transparent, flutterActivity.getTransparencyMode());
  }

  @Test
  public void itCreatesNewEngineInGroupIntentWithRequestedSettings() {
    Intent intent =
        FlutterActivity.withNewEngineInGroup("my_cached_engine_group")
            .dartEntrypoint("custom_entrypoint")
            .initialRoute("/custom/route")
            .backgroundMode(BackgroundMode.transparent)
            .build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();
    flutterActivity.setDelegate(new FlutterActivityAndFragmentDelegate(flutterActivity));

    assertEquals("my_cached_engine_group", flutterActivity.getCachedEngineGroupId());
    assertEquals("custom_entrypoint", flutterActivity.getDartEntrypointFunctionName());
    assertEquals("/custom/route", flutterActivity.getInitialRoute());
    assertTrue(flutterActivity.getFlutterEngineFlags().isEmpty());
    assertTrue(flutterActivity.shouldAttachEngineToActivity());
    assertTrue(flutterActivity.shouldDestroyEngineWithHost());
    assertNull(flutterActivity.getCachedEngineId());
    assertEquals(BackgroundMode.transparent, flutterActivity.getBackgroundMode());
    assertEquals(RenderMode.texture, flutterActivity.getRenderMode());
    assertEquals(TransparencyMode.transparent, flutterActivity.getTransparencyMode());
  }

  @Test
  public void getInitialRoute_readsFromIntent() throws Exception {
    Intent intent = FlutterActivity.withNewEngine().initialRoute("/custom/route/intent").build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    FlutterActivity spyFlutterActivity = spy(flutterActivity);
    PackageManager mockPackageManager = mock(PackageManager.class);
    when(spyFlutterActivity.getPackageManager()).thenReturn(mockPackageManager);
    ApplicationInfo mockApplicationInfo = new ApplicationInfo();
    mockApplicationInfo.metaData = new Bundle();
    mockApplicationInfo.metaData.putString(
        "io.flutter.app.androidEngineShellArgs", "[\"--route=/custom/route/args\"]");
    when(mockPackageManager.getApplicationInfo(
            org.mockito.ArgumentMatchers.anyString(), org.mockito.ArgumentMatchers.anyInt()))
        .thenReturn(mockApplicationInfo);

    assertEquals("/custom/route/intent", spyFlutterActivity.getInitialRoute());
  }

  @Test
  public void getInitialRoute_readsFromCommandLineArgs() throws Exception {
    Intent intent = FlutterActivity.withNewEngine().build(ctx);
    intent.removeExtra(FlutterActivityLaunchConfigs.EXTRA_INITIAL_ROUTE);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    FlutterActivity spyFlutterActivity = spy(flutterActivity);
    PackageManager mockPackageManager = mock(PackageManager.class);
    when(spyFlutterActivity.getPackageManager()).thenReturn(mockPackageManager);
    ApplicationInfo mockApplicationInfo = new ApplicationInfo();
    mockApplicationInfo.metaData = new Bundle();
    mockApplicationInfo.metaData.putString(
        "io.flutter.app.androidEngineShellArgs", "[\"--route=/custom/route\"]");
    when(mockPackageManager.getApplicationInfo(
            org.mockito.ArgumentMatchers.anyString(), org.mockito.ArgumentMatchers.anyInt()))
        .thenReturn(mockApplicationInfo);

    Bundle activityMetaData = new Bundle();
    activityMetaData.putString(
        FlutterActivityLaunchConfigs.INITIAL_ROUTE_META_DATA_KEY, "/fallback/route");
    doReturn(activityMetaData).when(spyFlutterActivity).getMetaData();

    assertEquals("/custom/route", spyFlutterActivity.getInitialRoute());
  }

  @Test
  public void getInitialRoute_readsFromActivityInfoFallback() throws Exception {
    Intent intent = FlutterActivity.withNewEngine().build(ctx);
    intent.removeExtra(FlutterActivityLaunchConfigs.EXTRA_INITIAL_ROUTE);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    FlutterActivity spyFlutterActivity = spy(flutterActivity);

    PackageManager mockPackageManager = mock(PackageManager.class);
    when(spyFlutterActivity.getPackageManager()).thenReturn(mockPackageManager);
    ApplicationInfo mockApplicationInfo = new ApplicationInfo();
    when(mockPackageManager.getApplicationInfo(
            org.mockito.ArgumentMatchers.anyString(), org.mockito.ArgumentMatchers.anyInt()))
        .thenReturn(mockApplicationInfo);

    Bundle activityMetaData = new Bundle();
    activityMetaData.putString(
        FlutterActivityLaunchConfigs.INITIAL_ROUTE_META_DATA_KEY, "/fallback/route");
    doReturn(activityMetaData).when(spyFlutterActivity).getMetaData();

    assertEquals("/fallback/route", spyFlutterActivity.getInitialRoute());
  }

  @Test
  public void itReturnsValueFromMetaDataWhenCallsShouldHandleDeepLinkingCase1()
      throws PackageManager.NameNotFoundException {
    Intent intent =
        FlutterActivity.withNewEngine().backgroundMode(BackgroundMode.transparent).build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();
    Bundle bundle = new Bundle();
    bundle.putBoolean(FlutterActivityLaunchConfigs.HANDLE_DEEPLINKING_META_DATA_KEY, true);
    FlutterActivity spyFlutterActivity = spy(flutterActivity);
    when(spyFlutterActivity.getMetaData()).thenReturn(bundle);
    assertTrue(spyFlutterActivity.shouldHandleDeeplinking());
  }

  @Test
  public void itReturnsValueFromMetaDataWhenCallsShouldHandleDeepLinkingCase2()
      throws PackageManager.NameNotFoundException {
    Intent intent =
        FlutterActivity.withNewEngine().backgroundMode(BackgroundMode.transparent).build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();
    Bundle bundle = new Bundle();
    bundle.putBoolean(FlutterActivityLaunchConfigs.HANDLE_DEEPLINKING_META_DATA_KEY, false);
    FlutterActivity spyFlutterActivity = spy(flutterActivity);
    when(spyFlutterActivity.getMetaData()).thenReturn(bundle);
    assertFalse(spyFlutterActivity.shouldHandleDeeplinking());
  }

  @Test
  public void itReturnsValueFromMetaDataWhenCallsShouldHandleDeepLinkingCase3()
      throws PackageManager.NameNotFoundException {
    Intent intent =
        FlutterActivity.withNewEngine().backgroundMode(BackgroundMode.transparent).build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();
    // Creates an empty bundle.
    Bundle bundle = new Bundle();
    FlutterActivity spyFlutterActivity = spy(flutterActivity);
    when(spyFlutterActivity.getMetaData()).thenReturn(bundle);
    // Empty bundle should return true.
    assertTrue(spyFlutterActivity.shouldHandleDeeplinking());
  }

  @Test
  public void itCreatesCachedEngineIntentThatDoesNotDestroyTheEngine() {
    Intent intent =
        FlutterActivity.withCachedEngine("my_cached_engine")
            .destroyEngineWithActivity(false)
            .build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    assertTrue(flutterActivity.getFlutterEngineFlags().isEmpty());
    assertTrue(flutterActivity.shouldAttachEngineToActivity());
    assertEquals("my_cached_engine", flutterActivity.getCachedEngineId());
    assertFalse(flutterActivity.shouldDestroyEngineWithHost());
  }

  @Test
  public void itCreatesCachedEngineIntentThatDestroysTheEngine() {
    Intent intent =
        FlutterActivity.withCachedEngine("my_cached_engine")
            .destroyEngineWithActivity(true)
            .build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    assertTrue(flutterActivity.getFlutterEngineFlags().isEmpty());
    assertTrue(flutterActivity.shouldAttachEngineToActivity());
    assertEquals("my_cached_engine", flutterActivity.getCachedEngineId());
    assertTrue(flutterActivity.shouldDestroyEngineWithHost());
  }

  @Test
  public void itRegistersPluginsAtConfigurationTime() {
    Intent intent = FlutterActivity.createDefaultIntent(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity activity = activityController.get();

    // This calls onAttach on FlutterActivityAndFragmentDelegate and subsequently
    // configureFlutterEngine which registers the plugins.
    activity.onCreate(null);

    List<FlutterEngine> registeredEngines = GeneratedPluginRegistrant.getRegisteredEngines();
    assertEquals(1, registeredEngines.size());
    assertEquals(activity.getFlutterEngine(), registeredEngines.get(0));
  }

  @Test
  public void itCanBeDetachedFromTheEngineAndStopSendingFurtherEvents() {
    FlutterActivityAndFragmentDelegate mockDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    FlutterEngine mockEngine = mock(FlutterEngine.class);
    FlutterEngineCache.getInstance().put("my_cached_engine", mockEngine);

    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    isDelegateAttached = true;
    when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
    doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();

    flutterActivity.setDelegate(mockDelegate);
    flutterActivity.onStart();
    flutterActivity.onResume();

    verify(mockDelegate, times(1)).onStart();
    verify(mockDelegate, times(1)).onResume();

    flutterActivity.onPause();
    flutterActivity.detachFromFlutterEngine();
    verify(mockDelegate, times(1)).onPause();
    verify(mockDelegate, times(1)).onDestroyView();
    verify(mockDelegate, times(1)).onDetach();

    flutterActivity.onStop();
    verify(mockDelegate, never()).onStop();

    // Simulate the disconnected activity resuming again.
    flutterActivity.onStart();
    flutterActivity.onResume();
    // Shouldn't send more events to the delegates as before and shouldn't crash.
    verify(mockDelegate, times(1)).onStart();
    verify(mockDelegate, times(1)).onResume();

    flutterActivity.onDestroy();
    // 1 time same as before.
    verify(mockDelegate, times(1)).onDestroyView();
    verify(mockDelegate, times(1)).onDetach();
    verify(mockDelegate, times(1)).release();
  }

  @Test
  public void itReturnsExclusiveAppComponent() {
    Intent intent = FlutterActivity.createDefaultIntent(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();
    FlutterActivityAndFragmentDelegate delegate =
        new FlutterActivityAndFragmentDelegate(flutterActivity);
    flutterActivity.setDelegate(delegate);

    assertEquals(flutterActivity.getExclusiveAppComponent(), delegate);
  }

  @Test
  public void itDelaysDrawing() {
    Intent intent = FlutterActivity.createDefaultIntent(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    flutterActivity.onCreate(null);

    assertNotNull(flutterActivity.delegate.activePreDrawListener);
  }

  @Test
  public void itDoesNotDelayDrawingWhenUsingTextureRendering() {
    Intent intent = FlutterActivityWithTextureRendering.createDefaultIntent(ctx);
    ActivityController<FlutterActivityWithTextureRendering> activityController =
        Robolectric.buildActivity(FlutterActivityWithTextureRendering.class, intent);
    FlutterActivityWithTextureRendering flutterActivity = activityController.get();

    flutterActivity.onCreate(null);

    assertNull(flutterActivity.delegate.activePreDrawListener);
  }

  @Test
  public void itRestoresPluginStateBeforePluginOnCreate() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    FlutterEngine cachedEngine = new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni);
    FakeFlutterPlugin fakeFlutterPlugin = new FakeFlutterPlugin();
    cachedEngine.getPlugins().add(fakeFlutterPlugin);
    FlutterEngineCache.getInstance().put("my_cached_engine", cachedEngine);

    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    Robolectric.buildActivity(FlutterActivity.class, intent).setup();
    assertTrue(
        "Expected FakeFlutterPlugin onCreateCalled to be true", fakeFlutterPlugin.onCreateCalled);
  }

  @Test
  public void itDoesNotRegisterPluginsTwiceWhenUsingACachedEngine() {
    Intent intent = new Intent(ctx, FlutterActivityWithProvidedEngine.class);
    ActivityController<FlutterActivityWithProvidedEngine> activityController =
        Robolectric.buildActivity(FlutterActivityWithProvidedEngine.class, intent);
    activityController.create();
    FlutterActivityWithProvidedEngine flutterActivity = activityController.get();
    flutterActivity.configureFlutterEngine(flutterActivity.getFlutterEngine());

    List<FlutterEngine> registeredEngines = GeneratedPluginRegistrant.getRegisteredEngines();
    // This might cause the plugins to be registered twice, once by the FlutterEngine constructor,
    // and once by the default FlutterActivity.configureFlutterEngine implementation.
    // Test that it doesn't happen.
    assertEquals(1, registeredEngines.size());
  }

  @Test
  public void itDoesNotReleaseEngineWhenDetachFromFlutterEngine() {
    FlutterActivityAndFragmentDelegate mockDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    isDelegateAttached = true;
    when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
    doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();
    FlutterEngine mockEngine = mock(FlutterEngine.class);
    FlutterEngineCache.getInstance().put("my_cached_engine", mockEngine);

    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    flutterActivity.setDelegate(mockDelegate);
    flutterActivity.onStart();
    flutterActivity.onResume();
    flutterActivity.onPause();

    assertTrue(mockDelegate.isAttached());
    flutterActivity.detachFromFlutterEngine();
    verify(mockDelegate, times(1)).onDetach();
    verify(mockDelegate, never()).release();
    assertFalse(mockDelegate.isAttached());
  }

  @Test
  public void itReleaseEngineWhenOnDestroy() {
    FlutterActivityAndFragmentDelegate mockDelegate =
        mock(FlutterActivityAndFragmentDelegate.class);
    isDelegateAttached = true;
    when(mockDelegate.isAttached()).thenAnswer(invocation -> isDelegateAttached);
    doAnswer(invocation -> isDelegateAttached = false).when(mockDelegate).onDetach();
    FlutterEngine mockEngine = mock(FlutterEngine.class);
    FlutterEngineCache.getInstance().put("my_cached_engine", mockEngine);

    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    flutterActivity.setDelegate(mockDelegate);
    flutterActivity.onStart();
    flutterActivity.onResume();
    flutterActivity.onPause();

    assertTrue(mockDelegate.isAttached());
    flutterActivity.onDestroy();
    verify(mockDelegate, times(1)).onDetach();
    verify(mockDelegate, times(1)).release();
    assertFalse(mockDelegate.isAttached());
  }

  @Test
  @Config(minSdk = API_LEVELS.FLUTTER_MIN, maxSdk = API_LEVELS.API_28)
  public void fullyDrawn_beforeAndroidQ() {
    Intent intent = FlutterActivityWithReportFullyDrawn.createDefaultIntent(ctx);
    ActivityController<FlutterActivityWithReportFullyDrawn> activityController =
        Robolectric.buildActivity(FlutterActivityWithReportFullyDrawn.class, intent);
    FlutterActivityWithReportFullyDrawn flutterActivity = activityController.get();

    // See https://github.com/flutter/flutter/issues/46172, and
    // https://github.com/flutter/flutter/issues/88767.
    flutterActivity.onFlutterUiDisplayed();
    assertFalse("reportFullyDrawn isn't used", flutterActivity.isFullyDrawn());
  }

  @Test
  @Config(minSdk = API_LEVELS.API_29)
  public void fullyDrawn_fromAndroidQ() {
    Intent intent = FlutterActivityWithReportFullyDrawn.createDefaultIntent(ctx);
    ActivityController<FlutterActivityWithReportFullyDrawn> activityController =
        Robolectric.buildActivity(FlutterActivityWithReportFullyDrawn.class, intent);
    FlutterActivityWithReportFullyDrawn flutterActivity = activityController.get();

    flutterActivity.onFlutterUiDisplayed();
    assertTrue("reportFullyDrawn is used", flutterActivity.isFullyDrawn());
    flutterActivity.resetFullyDrawn();
  }

  @Test
  public void getCachedEngineId_returnsIdWhenSelfSent() {
    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_CACHED_ENGINE_ID)))
          .thenReturn("my_cached_engine");
      assertEquals("my_cached_engine", flutterActivity.getCachedEngineId());
    }
  }

  @Test
  public void getCachedEngineId_returnsNullWhenNotSelfSent() {
    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_CACHED_ENGINE_ID)))
          .thenReturn(null);
      assertNull(flutterActivity.getCachedEngineId());
    }
  }

  @Test
  public void getCachedEngineGroupId_returnsIdWhenSelfSent() {
    Intent intent =
        FlutterActivity.withNewEngineInGroup("my_cached_engine_group")
            .dartEntrypoint("main")
            .build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_CACHED_ENGINE_GROUP_ID)))
          .thenReturn("my_cached_engine_group");
      assertEquals("my_cached_engine_group", flutterActivity.getCachedEngineGroupId());
    }
  }

  @Test
  public void getCachedEngineGroupId_returnsNullWhenNotSelfSent() {
    Intent intent =
        FlutterActivity.withNewEngineInGroup("my_cached_engine_group")
            .dartEntrypoint("main")
            .build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_CACHED_ENGINE_GROUP_ID)))
          .thenReturn(null);
      assertNull(flutterActivity.getCachedEngineGroupId());
    }
  }

  @Test
  public void getDartEntrypointFunctionName_returnsNameWhenSelfSent() {
    Intent intent =
        FlutterActivity.withNewEngine()
            .build(ctx)
            .putExtra(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT, "custom_entrypoint");
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT)))
          .thenReturn("custom_entrypoint");
      assertEquals("custom_entrypoint", flutterActivity.getDartEntrypointFunctionName());
    }
  }

  @Test
  public void getDartEntrypointFunctionName_returnsDefaultWhenNotSelfSent() {
    Intent intent =
        FlutterActivity.withNewEngine()
            .build(ctx)
            .putExtra(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT, "custom_entrypoint");
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT)))
          .thenReturn(null);
      assertEquals("main", flutterActivity.getDartEntrypointFunctionName());
    }
  }

  @Test
  public void getDartEntrypointArgs_returnsArgsWhenSelfSent() {
    Intent intent =
        FlutterActivity.withNewEngine()
            .dartEntrypointArgs(new ArrayList<String>(Arrays.asList("foo", "bar")))
            .build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetSerializableExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT_ARGS)))
          .thenReturn(new ArrayList<String>(Arrays.asList("foo", "bar")));
      assertEquals(Arrays.asList("foo", "bar"), flutterActivity.getDartEntrypointArgs());
    }
  }

  @Test
  public void getDartEntrypointArgs_returnsNullWhenNotSelfSent() {
    Intent intent =
        FlutterActivity.withNewEngine()
            .dartEntrypointArgs(new ArrayList<String>(Arrays.asList("foo", "bar")))
            .build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetSerializableExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT_ARGS)))
          .thenReturn(null);
      assertNull(flutterActivity.getDartEntrypointArgs());
    }
  }

  @Test
  public void getInitialRoute_returnsRouteWhenSelfSent() {
    Intent intent = FlutterActivity.withNewEngine().initialRoute("/custom/route").build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_INITIAL_ROUTE)))
          .thenReturn("/custom/route");
      assertEquals("/custom/route", flutterActivity.getInitialRoute());
    }
  }

  @Test
  public void getInitialRoute_returnsNullWhenNotSelfSent() {
    Intent intent = FlutterActivity.withNewEngine().initialRoute("/custom/route").build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = activityController.get();

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_INITIAL_ROUTE)))
          .thenReturn(null);
      assertNull(flutterActivity.getInitialRoute());
    }
  }

  @Test
  public void getInitialRoute_returnsRouteFromMetaDataWhenNotSelfSent()
      throws PackageManager.NameNotFoundException {
    Intent intent = FlutterActivity.withNewEngine().initialRoute("/custom/route").build(ctx);
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = spy(activityController.get());

    Bundle bundle = new Bundle();
    bundle.putString(FlutterActivityLaunchConfigs.INITIAL_ROUTE_META_DATA_KEY, "/meta/route");
    when(flutterActivity.getMetaData()).thenReturn(bundle);

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_INITIAL_ROUTE)))
          .thenReturn(null);
      assertEquals("/meta/route", flutterActivity.getInitialRoute());
    }
  }

  @Test
  public void getDartEntrypointFunctionName_returnsNameFromMetaDataWhenNotSelfSent()
      throws PackageManager.NameNotFoundException {
    Intent intent =
        FlutterActivity.withNewEngine()
            .build(ctx)
            .putExtra(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT, "custom_entrypoint");
    ActivityController<FlutterActivity> activityController =
        Robolectric.buildActivity(FlutterActivity.class, intent);
    FlutterActivity flutterActivity = spy(activityController.get());

    Bundle bundle = new Bundle();
    bundle.putString(FlutterActivityLaunchConfigs.DART_ENTRYPOINT_META_DATA_KEY, "meta_entrypoint");
    when(flutterActivity.getMetaData()).thenReturn(bundle);

    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT)))
          .thenReturn(null);
      assertEquals("meta_entrypoint", flutterActivity.getDartEntrypointFunctionName());
    }
  }

  @Test
  public void itDoesNotDestroyHostProvidedEngineWhenLaunchedWithNewEngineIntentBuilders() {
    List<Intent> intents =
        Arrays.asList(
            new Intent(ctx, FlutterActivityWithRetainedEngine.class),
            new FlutterActivity.NewEngineIntentBuilder(FlutterActivityWithRetainedEngine.class)
                .build(ctx),
            new FlutterActivity.NewEngineInGroupIntentBuilder(
                    FlutterActivityWithRetainedEngine.class, "my_group")
                .build(ctx));

    for (Intent intent : intents) {
      FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
      FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
      when(mockFlutterJni.isAttached()).thenReturn(true);
      FlutterEngine retainedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni));
      enginesToDestroy.add(retainedEngine);
      FlutterActivityWithRetainedEngine.retainedEngine = retainedEngine;

      ActivityController<FlutterActivityWithRetainedEngine> controller =
          Robolectric.buildActivity(FlutterActivityWithRetainedEngine.class, intent).setup();
      try {
        assertFalse(controller.get().shouldDestroyEngineWithHost());
      } finally {
        controller.pause().stop().destroy();
      }
      verify(retainedEngine, never()).destroy();
    }
  }

  @Test
  public void itDestroysHostProvidedEngineWhenExplicitlyRequested() {
    List<Intent> intents =
        Arrays.asList(
            new Intent(ctx, FlutterActivityWithFreshProvidedEngine.class),
            new FlutterActivity.NewEngineIntentBuilder(FlutterActivityWithFreshProvidedEngine.class)
                .build(ctx),
            new FlutterActivity.NewEngineInGroupIntentBuilder(
                    FlutterActivityWithFreshProvidedEngine.class, "my_group")
                .build(ctx));

    for (Intent intent : intents) {
      FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
      FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
      when(mockFlutterJni.isAttached()).thenReturn(true);
      FlutterEngine freshEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni));
      enginesToDestroy.add(freshEngine);
      FlutterActivityWithFreshProvidedEngine.providedEngine = freshEngine;

      ActivityController<FlutterActivityWithFreshProvidedEngine> controller =
          Robolectric.buildActivity(FlutterActivityWithFreshProvidedEngine.class, intent).setup();
      try {
        assertTrue(controller.get().shouldDestroyEngineWithHost());
      } finally {
        controller.pause().stop().destroy();
      }
      verify(freshEngine, times(1)).destroy();
    }
  }

  @Test
  public void itDestroysFallbackEngineWhenCachedEngineIdIsNotSelfSent() {
    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_CACHED_ENGINE_ID)))
          .thenReturn(null);

      ActivityController<FlutterActivity> controller =
          Robolectric.buildActivity(FlutterActivity.class, intent).setup();
      long engineId;
      try {
        FlutterActivity activity = controller.get();
        assertNull(activity.getCachedEngineId());
        assertFalse(activity.delegate.isFlutterEngineFromHost());
        assertTrue(activity.shouldDestroyEngineWithHost());
        FlutterEngine engine = activity.getFlutterEngine();
        assertNotNull(engine);
        enginesToDestroy.add(engine);
        engineId = engine.getEngineId();
        assertNotNull(FlutterEngine.engineForId(engineId));
      } finally {
        controller.pause().stop().destroy();
      }
      assertNull(FlutterEngine.engineForId(engineId));
    }
  }

  @Test
  public void itDoesNotDestroyAcceptedCachedEngineByDefault() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    FlutterEngine cachedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni));
    enginesToDestroy.add(cachedEngine);
    FlutterEngineCache.getInstance().put("my_cached_engine", cachedEngine);

    Intent intent = FlutterActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterActivity> controller =
        Robolectric.buildActivity(FlutterActivity.class, intent).setup();
    try {
      assertEquals("my_cached_engine", controller.get().getCachedEngineId());
      assertFalse(controller.get().shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }
    verify(cachedEngine, never()).destroy();
  }

  @Test
  public void itDoesNotThrowWhenShouldDestroyEngineWithHostCalledBeforeAttach() {
    Intent intent = FlutterActivity.withNewEngine().build(ctx);
    FlutterActivity activity = Robolectric.buildActivity(FlutterActivity.class, intent).get();
    assertNull(activity.delegate);
    assertTrue(activity.shouldDestroyEngineWithHost());
  }

  @Test
  public void itDestroysCreatedEngineWithoutEvictingUnrelatedCachedEngineAfterSetIntent() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI cachedJni = mock(FlutterJNI.class);
    when(cachedJni.isAttached()).thenReturn(true);
    FlutterEngine unrelatedCachedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, cachedJni));
    enginesToDestroy.add(unrelatedCachedEngine);
    FlutterEngineCache.getInstance().put("unrelated_cached_engine", unrelatedCachedEngine);

    ActivityController<FlutterActivity> controller =
        Robolectric.buildActivity(FlutterActivity.class).setup();
    long createdEngineId;
    try {
      FlutterActivity activity = controller.get();
      FlutterEngine createdEngine = activity.getFlutterEngine();
      assertNotNull(createdEngine);
      enginesToDestroy.add(createdEngine);
      createdEngineId = createdEngine.getEngineId();
      assertNotNull(FlutterEngine.engineForId(createdEngineId));

      // Replacing the Intent after attach (e.g. from singleTop onNewIntent) must not prevent
      // destroying the created engine or evict the unrelated cached engine.
      activity.setIntent(FlutterActivity.withCachedEngine("unrelated_cached_engine").build(ctx));
      assertTrue(activity.shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }

    assertNull(FlutterEngine.engineForId(createdEngineId));
    assertEquals(
        unrelatedCachedEngine, FlutterEngineCache.getInstance().get("unrelated_cached_engine"));
    verify(unrelatedCachedEngine, never()).destroy();
  }

  @Test
  public void itPreservesProvidedEngineAndUnrelatedCachedEngineAfterSetIntentWithDestroyTrue() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI providedJni = mock(FlutterJNI.class);
    when(providedJni.isAttached()).thenReturn(true);
    FlutterEngine providedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, providedJni));
    enginesToDestroy.add(providedEngine);
    FlutterActivityWithRetainedEngine.retainedEngine = providedEngine;

    FlutterJNI cachedJni = mock(FlutterJNI.class);
    when(cachedJni.isAttached()).thenReturn(true);
    FlutterEngine unrelatedCachedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, cachedJni));
    enginesToDestroy.add(unrelatedCachedEngine);
    FlutterEngineCache.getInstance().put("unrelated_cached_engine", unrelatedCachedEngine);

    ActivityController<FlutterActivityWithRetainedEngine> controller =
        Robolectric.buildActivity(FlutterActivityWithRetainedEngine.class).setup();
    try {
      FlutterActivityWithRetainedEngine activity = controller.get();
      activity.setIntent(
          FlutterActivity.withCachedEngine("unrelated_cached_engine")
              .destroyEngineWithActivity(true)
              .build(ctx));
      assertFalse(activity.shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }

    verify(providedEngine, never()).destroy();
    assertEquals(
        unrelatedCachedEngine, FlutterEngineCache.getInstance().get("unrelated_cached_engine"));
    verify(unrelatedCachedEngine, never()).destroy();
  }

  @Test
  public void itDestroysAndRemovesSelectedCachedEngineWhenDestroyExplicitlyRequested() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI cachedJni = mock(FlutterJNI.class);
    when(cachedJni.isAttached()).thenReturn(true);
    FlutterEngine cachedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, cachedJni));
    enginesToDestroy.add(cachedEngine);
    FlutterEngineCache.getInstance().put("selected_cached_engine", cachedEngine);

    FlutterJNI otherJni = mock(FlutterJNI.class);
    when(otherJni.isAttached()).thenReturn(true);
    FlutterEngine otherCachedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, otherJni));
    enginesToDestroy.add(otherCachedEngine);
    FlutterEngineCache.getInstance().put("other_cached_engine", otherCachedEngine);

    Intent intent =
        FlutterActivity.withCachedEngine("selected_cached_engine")
            .destroyEngineWithActivity(true)
            .build(ctx);
    ActivityController<FlutterActivity> controller =
        Robolectric.buildActivity(FlutterActivity.class, intent).setup();
    try {
      // Replacing the Intent after attach must not override the launch-time destroy policy or
      // remove the unrelated cache entry.
      controller
          .get()
          .setIntent(
              FlutterActivity.withCachedEngine("other_cached_engine")
                  .destroyEngineWithActivity(false)
                  .build(ctx));
      assertTrue(controller.get().shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }

    verify(cachedEngine, times(1)).destroy();
    assertNull(FlutterEngineCache.getInstance().get("selected_cached_engine"));
    assertEquals(otherCachedEngine, FlutterEngineCache.getInstance().get("other_cached_engine"));
    verify(otherCachedEngine, never()).destroy();
  }

  static class FlutterActivityWithRetainedEngine extends FlutterActivity {
    @Nullable static FlutterEngine retainedEngine;

    @Nullable
    @Override
    public FlutterEngine provideFlutterEngine(@NonNull Context context) {
      return retainedEngine;
    }
  }

  static class FlutterActivityWithFreshProvidedEngine extends FlutterActivity {
    @Nullable static FlutterEngine providedEngine;

    @Nullable
    @Override
    public FlutterEngine provideFlutterEngine(@NonNull Context context) {
      return providedEngine;
    }

    @Override
    public boolean shouldDestroyEngineWithHost() {
      return true;
    }
  }

  static class FlutterActivityWithProvidedEngine extends FlutterActivity {
    @Override
    @SuppressLint("MissingSuperCall")
    protected void onCreate(@Nullable Bundle savedInstanceState) {
      super.delegate = new FlutterActivityAndFragmentDelegate(this);
      super.delegate.setUpFlutterEngine();
    }

    @Nullable
    @Override
    public FlutterEngine provideFlutterEngine(@NonNull Context context) {
      FlutterJNI flutterJNI = mock(FlutterJNI.class);
      FlutterLoader flutterLoader = mock(FlutterLoader.class);
      when(flutterJNI.isAttached()).thenReturn(true);
      when(flutterLoader.automaticallyRegisterPlugins()).thenReturn(true);

      return new FlutterEngine(context, flutterLoader, flutterJNI, new String[] {}, true);
    }
  }

  // This is just a compile time check to ensure that it's possible for FlutterActivity subclasses
  // to provide their own intent builders which builds their own runtime types.
  static class FlutterActivityWithIntentBuilders extends FlutterActivity {

    public static NewEngineIntentBuilder withNewEngine() {
      return new NewEngineIntentBuilder(FlutterActivityWithIntentBuilders.class);
    }

    public static CachedEngineIntentBuilder withCachedEngine(@NonNull String cachedEngineId) {
      return new CachedEngineIntentBuilder(FlutterActivityWithIntentBuilders.class, cachedEngineId);
    }
  }

  private static class FlutterActivityWithTextureRendering extends FlutterActivity {
    @Override
    public RenderMode getRenderMode() {
      return RenderMode.texture;
    }
  }

  private static class FlutterActivityWithReportFullyDrawn extends FlutterActivity {
    private boolean fullyDrawn = false;

    @Override
    public void reportFullyDrawn() {
      fullyDrawn = true;
    }

    public boolean isFullyDrawn() {
      return fullyDrawn;
    }

    public void resetFullyDrawn() {
      fullyDrawn = false;
    }
  }

  private static class FlutterActivityWithMockBackInvokedHandling extends FlutterActivity {

    int onBackPressedCounter = 0;
    int startBackGestureCounter = 0;
    int updateBackGestureProgressCounter = 0;
    int commitBackGestureCounter = 0;
    int cancelBackGestureCounter = 0;

    @Override
    public void onBackPressed() {
      onBackPressedCounter++;
    }

    @TargetApi(API_LEVELS.API_34)
    @RequiresApi(API_LEVELS.API_34)
    @Override
    public void startBackGesture(@NonNull BackEvent backEvent) {
      startBackGestureCounter++;
    }

    @TargetApi(API_LEVELS.API_34)
    @RequiresApi(API_LEVELS.API_34)
    @Override
    public void updateBackGestureProgress(@NonNull BackEvent backEvent) {
      updateBackGestureProgressCounter++;
    }

    @TargetApi(API_LEVELS.API_34)
    @RequiresApi(API_LEVELS.API_34)
    @Override
    public void commitBackGesture() {
      commitBackGestureCounter++;
    }

    @TargetApi(API_LEVELS.API_34)
    @RequiresApi(API_LEVELS.API_34)
    @Override
    public void cancelBackGesture() {
      cancelBackGestureCounter++;
    }
  }

  private static final class FakeFlutterPlugin
      implements FlutterPlugin,
          ActivityAware,
          OnSaveInstanceStateListener,
          DefaultLifecycleObserver {

    private ActivityPluginBinding activityPluginBinding;
    private boolean stateRestored = false;
    private boolean onCreateCalled = false;

    @Override
    public void onAttachedToEngine(@NonNull FlutterPluginBinding binding) {}

    @Override
    public void onDetachedFromEngine(@NonNull FlutterPluginBinding binding) {}

    @Override
    public void onAttachedToActivity(@NonNull ActivityPluginBinding binding) {
      activityPluginBinding = binding;
      binding.addOnSaveStateListener(this);
      ((FlutterActivity) binding.getActivity()).getLifecycle().addObserver(this);
    }

    @Override
    public void onDetachedFromActivityForConfigChanges() {
      onDetachedFromActivity();
    }

    @Override
    public void onReattachedToActivityForConfigChanges(@NonNull ActivityPluginBinding binding) {
      onAttachedToActivity(binding);
    }

    @Override
    public void onDetachedFromActivity() {
      ((FlutterActivity) activityPluginBinding.getActivity()).getLifecycle().removeObserver(this);
      activityPluginBinding.removeOnSaveStateListener(this);
      activityPluginBinding = null;
    }

    @Override
    public void onSaveInstanceState(@NonNull Bundle bundle) {}

    @Override
    public void onRestoreInstanceState(@Nullable Bundle bundle) {
      stateRestored = true;
    }

    @Override
    public void onCreate(@NonNull LifecycleOwner lifecycleOwner) {
      assertTrue("State was restored before onCreate", stateRestored);
      onCreateCalled = true;
    }
  }

  @Test
  public void flutterActivity_forwardsOverriddenFlutterShellArgsToEngineFlags() {
    ActivityController<FlutterActivityWithOverriddenShellArgs> activityController =
        Robolectric.buildActivity(FlutterActivityWithOverriddenShellArgs.class);
    FlutterActivityWithOverriddenShellArgs activity = activityController.get();

    List<String> flags = activity.getFlutterEngineFlags();
    assertEquals(2, flags.size());
    assertTrue(flags.contains("--custom-flag-1"));
    assertTrue(flags.contains("--custom-flag-2"));

    List<ShadowLog.LogItem> logs = ShadowLog.getLogsForTag("FlutterActivity");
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
  public void flutterActivity_superGetFlutterShellArgsDoesNotCauseRecursion() {
    ActivityController<FlutterActivityWithSuperShellArgs> activityController =
        Robolectric.buildActivity(FlutterActivityWithSuperShellArgs.class);
    FlutterActivityWithSuperShellArgs activity = activityController.get();

    List<String> flags = activity.getFlutterEngineFlags();
    assertEquals(1, flags.size());
    assertTrue(flags.contains(FlutterActivityWithSuperShellArgs.APPENDED_FLAG));
  }

  @Test
  public void flutterActivity_superGetFlutterShellArgsIncludesIntentFlagsAndAppendedFlag() {
    Intent intent = new Intent(ctx, FlutterActivityWithSuperShellArgs.class);
    intent.putExtra("trace-startup", true);
    ActivityController<FlutterActivityWithSuperShellArgs> activityController =
        Robolectric.buildActivity(FlutterActivityWithSuperShellArgs.class, intent);
    FlutterActivityWithSuperShellArgs activity = activityController.get();

    List<String> flags = activity.getFlutterEngineFlags();
    assertEquals(2, flags.size());
    assertTrue(flags.contains("--trace-startup"));
    assertTrue(flags.contains(FlutterActivityWithSuperShellArgs.APPENDED_FLAG));
  }

  @Test
  public void flutterActivity_returnsEngineFlagsDirectlyWhenShellArgsNotOverridden() {
    Intent intent = FlutterActivity.createDefaultIntent(ctx);
    intent.putExtra("trace-startup", true);
    FlutterActivity activity = RobolectricFlutterActivity.createFlutterActivity(intent);

    List<String> flags = activity.getFlutterEngineFlags();
    assertEquals(1, flags.size());
    assertTrue(flags.contains("--trace-startup"));
  }

  static class FlutterActivityWithOverriddenShellArgs extends FlutterActivity {
    @NonNull
    @Override
    @SuppressWarnings("deprecation")
    public FlutterShellArgs getFlutterShellArgs() {
      return new FlutterShellArgs(new String[] {"--custom-flag-1", "--custom-flag-2"});
    }
  }

  static class FlutterActivityWithSuperShellArgs extends FlutterActivity {
    static final String APPENDED_FLAG = "--appended-flag";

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
