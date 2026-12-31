// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.android;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.annotation.TargetApi;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.Looper;
import android.view.View;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.test.core.app.ActivityScenario;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.Build;
import io.flutter.FlutterInjector;
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngineCache;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.dart.PlatformMessageHandler;
import io.flutter.embedding.engine.loader.FlutterLoader;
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

@RunWith(AndroidJUnit4.class)
public class FlutterFragmentActivityTest {
  private final Context ctx = ApplicationProvider.getApplicationContext();
  private final List<FlutterEngine> enginesToDestroy = new ArrayList<>();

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
    FlutterFragmentActivityWithRetainedEngine.retainedEngine = null;
    FlutterFragmentActivityWithFreshProvidedEngine.providedEngine = null;
    FlutterFragmentActivityWithExplicitFragmentKeepArg.providedEngine = null;
    UnmanagedProvidedEngineFlutterFragment.providedEngine = null;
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
  public void createFlutterFragment_defaultRenderModeSurface() {
    final FlutterFragmentActivity activity = new FakeFlutterFragmentActivity();
    assertEquals(RenderMode.surface, activity.createFlutterFragment().getRenderMode());
  }

  @Test
  public void getInitialRoute_readsFromIntent() throws Exception {
    Intent intent =
        FlutterFragmentActivity.withNewEngine().initialRoute("/custom/route/intent").build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

    FlutterFragmentActivity spyFlutterActivity = spy(flutterActivity);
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
    Intent intent = FlutterFragmentActivity.withNewEngine().build(ctx);
    intent.removeExtra(FlutterActivityLaunchConfigs.EXTRA_INITIAL_ROUTE);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

    FlutterFragmentActivity spyFlutterActivity = spy(flutterActivity);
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
    Intent intent = FlutterFragmentActivity.withNewEngine().build(ctx);
    intent.removeExtra(FlutterActivityLaunchConfigs.EXTRA_INITIAL_ROUTE);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

    FlutterFragmentActivity spyFlutterActivity = spy(flutterActivity);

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
  public void createFlutterFragment_defaultRenderModeTexture() {
    final FlutterFragmentActivity activity =
        new FakeFlutterFragmentActivity() {
          @Override
          protected BackgroundMode getBackgroundMode() {
            return BackgroundMode.transparent;
          }
        };
    assertEquals(RenderMode.texture, activity.createFlutterFragment().getRenderMode());
  }

  @Test
  public void createFlutterFragment_customRenderMode() {
    final FlutterFragmentActivity activity =
        new FakeFlutterFragmentActivity() {
          @Override
          protected RenderMode getRenderMode() {
            return RenderMode.texture;
          }
        };
    assertEquals(RenderMode.texture, activity.createFlutterFragment().getRenderMode());
  }

  @Test
  public void createFlutterFragment_customDartEntrypointLibraryUri() {
    final FlutterFragmentActivity activity =
        new FakeFlutterFragmentActivity() {
          @Override
          public String getDartEntrypointLibraryUri() {
            return "package:foo/bar.dart";
          }
        };
    assertEquals(
        "package:foo/bar.dart", activity.createFlutterFragment().getDartEntrypointLibraryUri());
  }

  @Test
  public void createFlutterFragment_passesEngineFlags() {
    Intent intent = new Intent();
    intent.putExtra("verbose-logging", true);
    final FlutterFragmentActivity activity =
        new FakeFlutterFragmentActivity() {
          @Override
          public Intent getIntent() {
            return intent;
          }
        };
    assertTrue(
        activity.createFlutterFragment().getFlutterEngineFlags().contains("--verbose-logging"));
  }

  @Test
  public void hasRootLayoutId() {
    FlutterFragmentActivityWithRootLayout activity =
        Robolectric.buildActivity(FlutterFragmentActivityWithRootLayout.class).get();
    activity.onCreate(null);
    assertNotNull(activity.FRAGMENT_CONTAINER_ID);
    assertTrue(activity.FRAGMENT_CONTAINER_ID != View.NO_ID);
  }

  @Test
  public void itRegistersPluginsAtConfigurationTime() {
    try (ActivityScenario<FlutterFragmentActivity> scenario =
        ActivityScenario.launch(FlutterFragmentActivity.class)) {
      scenario.onActivity(
          activity -> {
            List<FlutterEngine> registeredEngines =
                GeneratedPluginRegistrant.getRegisteredEngines();
            assertEquals(1, registeredEngines.size());
            assertEquals(activity.getFlutterEngine(), registeredEngines.get(0));
          });
    }
  }

  @Test
  public void itDoesNotRegisterPluginsTwiceWhenUsingACachedEngine() {
    try (ActivityScenario<FlutterFragmentActivity> scenario =
        ActivityScenario.launch(FlutterFragmentActivity.class)) {
      scenario.onActivity(
          activity -> {
            List<FlutterEngine> registeredEngines =
                GeneratedPluginRegistrant.getRegisteredEngines();
            assertEquals(1, registeredEngines.size());
            assertEquals(activity.getFlutterEngine(), registeredEngines.get(0));
          });
    }

    List<FlutterEngine> registeredEngines = GeneratedPluginRegistrant.getRegisteredEngines();
    // This might cause the plugins to be registered twice, once by the FlutterEngine constructor,
    // and once by the default FlutterFragmentActivity.configureFlutterEngine implementation.
    // Test that it doesn't happen.
    assertEquals(1, registeredEngines.size());
  }

  @Test
  public void itReturnsValueFromMetaDataWhenCallsShouldHandleDeepLinkingCase1()
      throws PackageManager.NameNotFoundException {
    FlutterFragmentActivity activity =
        Robolectric.buildActivity(FlutterFragmentActivityWithProvidedEngine.class).get();
    assertTrue(GeneratedPluginRegistrant.getRegisteredEngines().isEmpty());
    Bundle bundle = new Bundle();
    bundle.putBoolean(FlutterActivityLaunchConfigs.HANDLE_DEEPLINKING_META_DATA_KEY, true);
    FlutterFragmentActivity spyFlutterActivity = spy(activity);
    when(spyFlutterActivity.getMetaData()).thenReturn(bundle);
    assertTrue(spyFlutterActivity.shouldHandleDeeplinking());
  }

  @Test
  public void itReturnsValueFromMetaDataWhenCallsShouldHandleDeepLinkingCase2()
      throws PackageManager.NameNotFoundException {
    FlutterFragmentActivity activity =
        Robolectric.buildActivity(FlutterFragmentActivityWithProvidedEngine.class).get();
    assertTrue(GeneratedPluginRegistrant.getRegisteredEngines().isEmpty());
    Bundle bundle = new Bundle();
    bundle.putBoolean(FlutterActivityLaunchConfigs.HANDLE_DEEPLINKING_META_DATA_KEY, false);
    FlutterFragmentActivity spyFlutterActivity = spy(activity);
    when(spyFlutterActivity.getMetaData()).thenReturn(bundle);
    assertFalse(spyFlutterActivity.shouldHandleDeeplinking());
  }

  @Test
  public void itReturnsValueFromMetaDataWhenCallsShouldHandleDeepLinkingCase3()
      throws PackageManager.NameNotFoundException {
    FlutterFragmentActivity activity =
        Robolectric.buildActivity(FlutterFragmentActivityWithProvidedEngine.class).get();
    assertTrue(GeneratedPluginRegistrant.getRegisteredEngines().isEmpty());
    // Creates an empty bundle.
    Bundle bundle = new Bundle();
    FlutterFragmentActivity spyFlutterActivity = spy(activity);
    when(spyFlutterActivity.getMetaData()).thenReturn(bundle);
    // Empty bundle should return true.
    assertTrue(spyFlutterActivity.shouldHandleDeeplinking());
  }

  @Test
  public void itAllowsRootLayoutOverride() {
    FlutterFragmentActivityWithRootLayout activity =
        Robolectric.buildActivity(FlutterFragmentActivityWithRootLayout.class).get();

    activity.onCreate(null);
    ViewGroup contentView = (ViewGroup) activity.findViewById(android.R.id.content);
    boolean foundCustomView = false;
    for (int i = 0; i < contentView.getChildCount(); i++) {
      foundCustomView =
          contentView.getChildAt(i) instanceof FlutterFragmentActivityWithRootLayout.CustomLayout;
      if (foundCustomView) {
        break;
      }
    }
    assertTrue(foundCustomView);
  }

  @Test
  public void itCreatesAValidFlutterFragment() {
    try (ActivityScenario<FlutterFragmentActivityWithProvidedEngine> scenario =
        ActivityScenario.launch(FlutterFragmentActivityWithProvidedEngine.class)) {
      scenario.onActivity(
          activity -> {
            assertNotNull(activity.getFlutterEngine());
            assertEquals(1, activity.numberOfEnginesCreated);
          });
    }
  }

  @Test
  public void itRetrievesExistingFlutterFragmentWhenRecreated() {
    FlutterFragmentActivityWithProvidedEngine activity =
        spy(Robolectric.buildActivity(FlutterFragmentActivityWithProvidedEngine.class).get());

    FlutterFragment fragment = mock(FlutterFragment.class);
    when(activity.retrieveExistingFlutterFragmentIfPossible()).thenReturn(fragment);

    FlutterEngine engine = mock(FlutterEngine.class);
    when(fragment.getFlutterEngine()).thenReturn(engine);

    activity.onCreate(null);
    assertEquals(engine, activity.getFlutterEngine());
    assertEquals(0, activity.numberOfEnginesCreated);
  }

  @Test
  public void itHandlesNewFragmentRecreationDuringRestoreWhenActivityIsRecreated() {
    FlutterFragmentActivityWithProvidedEngine activity =
        spy(Robolectric.buildActivity(FlutterFragmentActivityWithProvidedEngine.class).get());

    FlutterFragment fragment = mock(FlutterFragment.class);
    // Similar to the above case, except here, it's not just the activity that was destroyed and
    // could have its fragment restored in the fragment manager. Here, both activity and fragment
    // are destroyed. And the fragment manager recreated the fragment on activity recreate.
    when(activity.retrieveExistingFlutterFragmentIfPossible()).thenReturn(null, fragment);

    FlutterEngine engine = mock(FlutterEngine.class);
    when(fragment.getFlutterEngine()).thenReturn(engine);

    activity.onCreate(null);
    // The framework would have recreated a new fragment but the fragment activity wouldn't have
    // created a new one again.
    assertEquals(0, activity.numberOfEnginesCreated);
  }

  @Test
  public void configureFlutterEngine_doesNotRegisterPluginsWhenRecoveredInjectedFragmentIsFound() {
    FlutterFragmentActivityWithProvidedEngine activity =
        spy(Robolectric.buildActivity(FlutterFragmentActivityWithProvidedEngine.class).get());

    FlutterFragment fragment = mock(FlutterFragment.class);
    when(fragment.isFlutterEngineInjected()).thenReturn(true);
    when(activity.retrieveExistingFlutterFragmentIfPossible()).thenReturn(fragment);

    FlutterEngine engine = mock(FlutterEngine.class);
    activity.configureFlutterEngine(engine);

    assertTrue(GeneratedPluginRegistrant.getRegisteredEngines().isEmpty());
  }

  @Test
  public void recreate_withCachedEngine_doesNotRegisterPlugins() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    when(mockFlutterLoader.automaticallyRegisterPlugins()).thenReturn(false);

    FlutterEngine cachedEngine =
        new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni, new String[] {}, false);
    final String cachedEngineId = "recreate_cached_engine";
    FlutterEngineCache.getInstance().put(cachedEngineId, cachedEngine);
    Intent intent = FlutterFragmentActivity.withCachedEngine(cachedEngineId).build(ctx);

    try (ActivityScenario<FlutterFragmentActivity> scenario = ActivityScenario.launch(intent)) {
      scenario.onActivity(
          activity -> assertTrue(GeneratedPluginRegistrant.getRegisteredEngines().isEmpty()));

      scenario.recreate();

      scenario.onActivity(
          activity -> assertTrue(GeneratedPluginRegistrant.getRegisteredEngines().isEmpty()));
    } finally {
      FlutterEngineCache.getInstance().remove(cachedEngineId);
      cachedEngine.destroy();
    }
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
  @Config(minSdk = Build.API_LEVELS.API_34)
  @TargetApi(Build.API_LEVELS.API_34)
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

    Intent intent = FlutterFragmentActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityScenario<FlutterFragmentActivity> flutterFragmentActivityActivityScenario =
        ActivityScenario.launch(intent);

    // Set to framework handling via PlatformChannel, recreate, and verify state is preserved.
    flutterFragmentActivityActivityScenario.onActivity(
        activity -> {
          FlutterFragment flutterFragment = activity.retrieveExistingFlutterFragmentIfPossible();
          sendFrameworkHandlesBack(messageHandler, true);
          assertTrue(flutterFragment.onBackPressedCallback.isEnabled());
        });

    flutterFragmentActivityActivityScenario.recreate();

    flutterFragmentActivityActivityScenario.onActivity(
        activity -> {
          assertTrue(
              activity
                  .retrieveExistingFlutterFragmentIfPossible()
                  .onBackPressedCallback
                  .isEnabled());
        });

    // Clean up.
    flutterFragmentActivityActivityScenario.close();
  }

  @Test
  @Config(minSdk = Build.API_LEVELS.API_34)
  @TargetApi(Build.API_LEVELS.API_34)
  public void whenUsingProvidedEngine_predictiveBackStateIsPreservedOnRecreate() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    FlutterEngine retainedEngine = new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni);
    enginesToDestroy.add(retainedEngine);
    ArgumentCaptor<PlatformMessageHandler> handlerCaptor =
        ArgumentCaptor.forClass(PlatformMessageHandler.class);
    verify(mockFlutterJni).setPlatformMessageHandler(handlerCaptor.capture());
    PlatformMessageHandler messageHandler = handlerCaptor.getValue();
    FlutterFragmentActivityWithRetainedEngine.retainedEngine = retainedEngine;

    ActivityController<FlutterFragmentActivityWithRetainedEngine> controller =
        Robolectric.buildActivity(FlutterFragmentActivityWithRetainedEngine.class).setup();
    try {
      FlutterFragment fragment = controller.get().retrieveExistingFlutterFragmentIfPossible();
      sendFrameworkHandlesBack(messageHandler, true);
      assertTrue(fragment.onBackPressedCallback.isEnabled());

      controller.recreate();

      FlutterFragment recreatedFragment =
          controller.get().retrieveExistingFlutterFragmentIfPossible();
      assertNotNull(recreatedFragment);
      assertTrue(recreatedFragment.onBackPressedCallback.isEnabled());
    } finally {
      controller.pause().stop().destroy();
    }
  }

  @Test
  @Config(minSdk = Build.API_LEVELS.API_34)
  @TargetApi(Build.API_LEVELS.API_34)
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

    Intent intent =
        new FlutterFragmentActivity.CachedEngineIntentBuilder(
                FlutterFragmentActivityWithLegacyBackStateFragment.class, "my_cached_engine")
            .build(ctx);
    ActivityController<FlutterFragmentActivityWithLegacyBackStateFragment> firstController =
        Robolectric.buildActivity(FlutterFragmentActivityWithLegacyBackStateFragment.class, intent)
            .setup();
    Bundle savedState = new Bundle();
    try {
      sendFrameworkHandlesBack(messageHandler, true);
      assertTrue(
          firstController
              .get()
              .retrieveExistingFlutterFragmentIfPossible()
              .onBackPressedCallback
              .isEnabled());
    } finally {
      firstController.pause().stop().saveInstanceState(savedState).destroy();
    }

    FlutterJNI freshJni = mock(FlutterJNI.class);
    when(freshJni.isAttached()).thenReturn(true);
    FlutterEngine freshEngine = new FlutterEngine(ctx, mockFlutterLoader, freshJni);
    enginesToDestroy.add(freshEngine);
    FlutterEngineCache.getInstance().put("my_cached_engine", freshEngine);

    ActivityController<FlutterFragmentActivityWithLegacyBackStateFragment> secondController =
        Robolectric.buildActivity(FlutterFragmentActivityWithLegacyBackStateFragment.class, intent)
            .create(savedState)
            .start()
            .resume();
    try {
      assertFalse(
          secondController
              .get()
              .retrieveExistingFlutterFragmentIfPossible()
              .onBackPressedCallback
              .isEnabled());
    } finally {
      secondController.pause().stop().destroy();
    }
  }

  public static class LegacyBackStateFlutterFragment extends FlutterFragment {
    @Override
    public void onSaveInstanceState(Bundle outState) {
      super.onSaveInstanceState(outState);
      // Explicitly seed the removed legacy bundle key into the Fragment's own saved state so
      // restoring into a fresh engine would catch a reintroduced reader in onCreate().
      outState.putBoolean("enableOnBackInvokedCallbackState", true);
    }
  }

  static class FlutterFragmentActivityWithLegacyBackStateFragment extends FlutterFragmentActivity {
    @NonNull
    @Override
    protected FlutterFragment createFlutterFragment() {
      return new FlutterFragment.CachedEngineFragmentBuilder(
              LegacyBackStateFlutterFragment.class, getCachedEngineId())
          .destroyEngineWithFragment(shouldDestroyEngineWithHost())
          .shouldAutomaticallyHandleOnBackPressed(true)
          .build();
    }
  }

  @Test
  @Config(minSdk = Build.API_LEVELS.API_34)
  @TargetApi(Build.API_LEVELS.API_34)
  public void whenUsingCachedEngine_liveEngineFalseWinsOverStaleSavedTrue() {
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

    Intent intent = FlutterFragmentActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterFragmentActivity> firstController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent).setup();
    Bundle savedState = new Bundle();
    try {
      sendFrameworkHandlesBack(messageHandler, true);
      assertTrue(
          firstController
              .get()
              .retrieveExistingFlutterFragmentIfPossible()
              .onBackPressedCallback
              .isEnabled());
    } finally {
      firstController.pause().stop().saveInstanceState(savedState).destroy();
    }

    // Update engine state while detached; recreated host should observe the live engine state
    // rather than any stale savedInstanceState value.
    sendFrameworkHandlesBack(messageHandler, false);

    ActivityController<FlutterFragmentActivity> secondController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent)
            .create(savedState)
            .start()
            .resume();
    try {
      assertFalse(
          secondController
              .get()
              .retrieveExistingFlutterFragmentIfPossible()
              .onBackPressedCallback
              .isEnabled());
    } finally {
      secondController.pause().stop().destroy();
    }
  }

  @Test
  @Config(minSdk = Build.API_LEVELS.API_34)
  @TargetApi(Build.API_LEVELS.API_34)
  public void whenUsingCachedEngine_liveEngineTrueWinsOverStaleSavedFalse() {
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

    Intent intent = FlutterFragmentActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterFragmentActivity> firstController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent).setup();
    Bundle savedState = new Bundle();
    try {
      sendFrameworkHandlesBack(messageHandler, false);
      assertFalse(
          firstController
              .get()
              .retrieveExistingFlutterFragmentIfPossible()
              .onBackPressedCallback
              .isEnabled());
    } finally {
      firstController.pause().stop().saveInstanceState(savedState).destroy();
    }

    // Update engine state while detached; recreated host should observe the live engine state
    // rather than any stale savedInstanceState value.
    sendFrameworkHandlesBack(messageHandler, true);

    ActivityController<FlutterFragmentActivity> secondController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent)
            .create(savedState)
            .start()
            .resume();
    try {
      assertTrue(
          secondController
              .get()
              .retrieveExistingFlutterFragmentIfPossible()
              .onBackPressedCallback
              .isEnabled());
    } finally {
      secondController.pause().stop().destroy();
    }
  }

  @Test
  @Config(sdk = {Build.API_LEVELS.API_32, Build.API_LEVELS.API_33, Build.API_LEVELS.API_34})
  public void itDisablesBackCallbackWhenEvictedByAnotherActivity() {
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

    Intent intent = FlutterFragmentActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterFragmentActivity> firstController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent).setup();
    sendFrameworkHandlesBack(messageHandler, true);
    FlutterFragment firstFragment =
        firstController.get().retrieveExistingFlutterFragmentIfPossible();
    assertTrue(firstFragment.onBackPressedCallback.isEnabled());

    // Launching a second FlutterFragmentActivity on the same cached engine evicts the first via
    // detachFromFlutterEngine() and replays the engine's back state to the second.
    ActivityController<FlutterFragmentActivity> secondController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent).setup();
    try {
      FlutterFragment secondFragment =
          secondController.get().retrieveExistingFlutterFragmentIfPossible();
      assertFalse(firstFragment.onBackPressedCallback.isEnabled());
      assertTrue(secondFragment.onBackPressedCallback.isEnabled());
    } finally {
      secondController.pause().stop().destroy();
      firstController.pause().stop().destroy();
    }
  }

  @Test
  @Config(minSdk = Build.API_LEVELS.API_34)
  @TargetApi(Build.API_LEVELS.API_34)
  public void onBackPressedCallsGetForwardedToFragment() {
    FlutterFragmentActivityWithProvidedEngine activity =
        spy(Robolectric.buildActivity(FlutterFragmentActivityWithProvidedEngine.class).get());

    FlutterFragment fragment = mock(FlutterFragment.class);
    when(activity.retrieveExistingFlutterFragmentIfPossible()).thenReturn(null, fragment);
    FlutterEngine engine = mock(FlutterEngine.class);
    when(fragment.getFlutterEngine()).thenReturn(engine);
    activity.onCreate(null);

    activity.onBackPressed();
    verify(fragment).onBackPressed();
  }

  @Test
  @Config(minSdk = Build.API_LEVELS.API_34)
  @TargetApi(Build.API_LEVELS.API_34)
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

  @Test
  public void getCachedEngineId_returnsIdWhenSelfSent() {
    Intent intent = FlutterFragmentActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
    Intent intent = FlutterFragmentActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
        FlutterFragmentActivity.withNewEngineInGroup("my_cached_engine_group")
            .dartEntrypoint("main")
            .build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
        FlutterFragmentActivity.withNewEngineInGroup("my_cached_engine_group")
            .dartEntrypoint("main")
            .build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
        FlutterFragmentActivity.withNewEngine()
            .build(ctx)
            .putExtra(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT, "custom_entrypoint");
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
        FlutterFragmentActivity.withNewEngine()
            .build(ctx)
            .putExtra(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT, "custom_entrypoint");
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
        FlutterFragmentActivity.withNewEngine()
            .dartEntrypointArgs(new ArrayList<String>(Arrays.asList("foo", "bar")))
            .build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
        FlutterFragmentActivity.withNewEngine()
            .dartEntrypointArgs(new ArrayList<String>(Arrays.asList("foo", "bar")))
            .build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
    Intent intent =
        FlutterFragmentActivity.withNewEngine().initialRoute("/custom/route").build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
    Intent intent =
        FlutterFragmentActivity.withNewEngine().initialRoute("/custom/route").build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = activityController.get();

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
    Intent intent =
        FlutterFragmentActivity.withNewEngine().initialRoute("/custom/route").build(ctx);
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = spy(activityController.get());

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
        FlutterFragmentActivity.withNewEngine()
            .build(ctx)
            .putExtra(FlutterActivityLaunchConfigs.EXTRA_DART_ENTRYPOINT, "custom_entrypoint");
    ActivityController<FlutterFragmentActivity> activityController =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent);
    FlutterFragmentActivity flutterActivity = spy(activityController.get());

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
  public void itDoesNotDestroyHostProvidedEngineWhenDestroyed() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    FlutterEngine retainedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni));
    enginesToDestroy.add(retainedEngine);
    FlutterFragmentActivityWithRetainedEngine.retainedEngine = retainedEngine;

    ActivityController<FlutterFragmentActivityWithRetainedEngine> controller =
        Robolectric.buildActivity(FlutterFragmentActivityWithRetainedEngine.class).setup();
    try {
      FlutterFragment fragment = controller.get().retrieveExistingFlutterFragmentIfPossible();
      assertNotNull(fragment);
      assertFalse(controller.get().shouldDestroyEngineWithHost());
      assertFalse(fragment.shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }

    verify(retainedEngine, never()).destroy();
  }

  @Test
  public void itDoesNotDestroyHostProvidedEngineWhenLaunchedWithNewEngineIntentBuilder() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    FlutterEngine retainedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni));
    enginesToDestroy.add(retainedEngine);
    FlutterFragmentActivityWithRetainedEngine.retainedEngine = retainedEngine;

    Intent intent =
        new FlutterFragmentActivity.NewEngineIntentBuilder(
                FlutterFragmentActivityWithRetainedEngine.class)
            .build(ctx);
    ActivityController<FlutterFragmentActivityWithRetainedEngine> controller =
        Robolectric.buildActivity(FlutterFragmentActivityWithRetainedEngine.class, intent).setup();
    try {
      FlutterFragment fragment = controller.get().retrieveExistingFlutterFragmentIfPossible();
      assertNotNull(fragment);
      assertFalse(controller.get().shouldDestroyEngineWithHost());
      assertFalse(fragment.shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }

    verify(retainedEngine, never()).destroy();
  }

  @Test
  public void itDoesNotDestroyHostProvidedEngineWhenLaunchedWithNewEngineInGroupIntentBuilder() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    FlutterEngine retainedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni));
    enginesToDestroy.add(retainedEngine);
    FlutterFragmentActivityWithRetainedEngine.retainedEngine = retainedEngine;

    Intent intent =
        new FlutterFragmentActivity.NewEngineInGroupIntentBuilder(
                FlutterFragmentActivityWithRetainedEngine.class, "my_group")
            .build(ctx);
    ActivityController<FlutterFragmentActivityWithRetainedEngine> controller =
        Robolectric.buildActivity(FlutterFragmentActivityWithRetainedEngine.class, intent).setup();
    try {
      FlutterFragment fragment = controller.get().retrieveExistingFlutterFragmentIfPossible();
      assertNotNull(fragment);
      assertFalse(controller.get().shouldDestroyEngineWithHost());
      assertFalse(fragment.shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }

    verify(retainedEngine, never()).destroy();
  }

  @Test
  public void itDestroysHostProvidedEngineWhenExplicitlyRequested() {
    List<Intent> intents =
        Arrays.asList(
            new Intent(ctx, FlutterFragmentActivityWithFreshProvidedEngine.class),
            new FlutterFragmentActivity.NewEngineIntentBuilder(
                    FlutterFragmentActivityWithFreshProvidedEngine.class)
                .build(ctx),
            new FlutterFragmentActivity.NewEngineInGroupIntentBuilder(
                    FlutterFragmentActivityWithFreshProvidedEngine.class, "my_group")
                .build(ctx));

    for (Intent intent : intents) {
      FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
      FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
      when(mockFlutterJni.isAttached()).thenReturn(true);
      FlutterEngine freshEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni));
      enginesToDestroy.add(freshEngine);
      FlutterFragmentActivityWithFreshProvidedEngine.providedEngine = freshEngine;

      ActivityController<FlutterFragmentActivityWithFreshProvidedEngine> controller =
          Robolectric.buildActivity(FlutterFragmentActivityWithFreshProvidedEngine.class, intent)
              .setup();
      try {
        FlutterFragment fragment = controller.get().retrieveExistingFlutterFragmentIfPossible();
        assertNotNull(fragment);
        assertTrue(controller.get().shouldDestroyEngineWithHost());
        assertTrue(fragment.shouldDestroyEngineWithHost());
      } finally {
        controller.pause().stop().destroy();
      }

      verify(freshEngine, times(1)).destroy();
    }
  }

  @Test
  public void itDestroysFragmentCreatedEngineByDefault() {
    List<Intent> intents =
        Arrays.asList(
            new Intent(ctx, FlutterFragmentActivity.class),
            FlutterFragmentActivity.withNewEngine().build(ctx));

    for (Intent intent : intents) {
      ActivityController<FlutterFragmentActivity> controller =
          Robolectric.buildActivity(FlutterFragmentActivity.class, intent).setup();
      long engineId;
      try {
        FlutterFragment fragment = controller.get().retrieveExistingFlutterFragmentIfPossible();
        assertNotNull(fragment);
        FlutterEngine engine = fragment.getFlutterEngine();
        assertNotNull(engine);
        enginesToDestroy.add(engine);
        engineId = engine.getEngineId();
        assertTrue(controller.get().shouldDestroyEngineWithHost());
        assertTrue(fragment.shouldDestroyEngineWithHost());
        assertNotNull(FlutterEngine.engineForId(engineId));
      } finally {
        controller.pause().stop().destroy();
      }

      assertNull(FlutterEngine.engineForId(engineId));
    }
  }

  @Test
  public void itDestroysFallbackEngineWhenCachedEngineIdIsNotSelfSent() {
    Intent intent = FlutterFragmentActivity.withCachedEngine("my_cached_engine").build(ctx);
    try (MockedStatic<IntentUtils> mockedIntentUtils = mockStatic(IntentUtils.class)) {
      mockedIntentUtils
          .when(
              () ->
                  IntentUtils.safeGetStringExtra(
                      any(), eq(FlutterActivityLaunchConfigs.EXTRA_CACHED_ENGINE_ID)))
          .thenReturn(null);

      ActivityController<FlutterFragmentActivity> controller =
          Robolectric.buildActivity(FlutterFragmentActivity.class, intent).setup();
      long engineId;
      try {
        FlutterFragmentActivity activity = controller.get();
        FlutterFragment fragment = activity.retrieveExistingFlutterFragmentIfPossible();
        assertNotNull(fragment);
        assertNull(activity.getCachedEngineId());
        assertNull(fragment.getCachedEngineId());
        assertFalse(fragment.isFlutterEngineInjected());
        assertTrue(activity.shouldDestroyEngineWithHost());
        assertTrue(fragment.shouldDestroyEngineWithHost());
        FlutterEngine engine = fragment.getFlutterEngine();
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

    Intent intent = FlutterFragmentActivity.withCachedEngine("my_cached_engine").build(ctx);
    ActivityController<FlutterFragmentActivity> controller =
        Robolectric.buildActivity(FlutterFragmentActivity.class, intent).setup();
    try {
      FlutterFragment fragment = controller.get().retrieveExistingFlutterFragmentIfPossible();
      assertNotNull(fragment);
      assertEquals("my_cached_engine", fragment.getCachedEngineId());
      assertFalse(controller.get().shouldDestroyEngineWithHost());
      assertFalse(fragment.shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }
    verify(cachedEngine, never()).destroy();
  }

  @Test
  public void itHonorsExplicitKeepOverrideForFragmentCreatedEngine() {
    ActivityController<FlutterFragmentActivityWithKeepCreatedEngine> controller =
        Robolectric.buildActivity(FlutterFragmentActivityWithKeepCreatedEngine.class).setup();
    long engineId;
    try {
      FlutterFragment fragment = controller.get().retrieveExistingFlutterFragmentIfPossible();
      assertNotNull(fragment);
      FlutterEngine engine = fragment.getFlutterEngine();
      assertNotNull(engine);
      enginesToDestroy.add(engine);
      engineId = engine.getEngineId();
      assertFalse(controller.get().shouldDestroyEngineWithHost());
      assertFalse(fragment.shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }
    assertNotNull(FlutterEngine.engineForId(engineId));
  }

  @Test
  public void itDoesNotApplyActivityDestroyOverrideToUnmanagedSecondaryFragment() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI primaryJni = mock(FlutterJNI.class);
    when(primaryJni.isAttached()).thenReturn(true);
    FlutterEngine primaryEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, primaryJni));
    enginesToDestroy.add(primaryEngine);
    FlutterFragmentActivityWithFreshProvidedEngine.providedEngine = primaryEngine;

    FlutterJNI secondaryJni = mock(FlutterJNI.class);
    when(secondaryJni.isAttached()).thenReturn(true);
    FlutterEngine secondaryEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, secondaryJni));
    enginesToDestroy.add(secondaryEngine);

    ActivityController<FlutterFragmentActivityWithFreshProvidedEngine> controller =
        Robolectric.buildActivity(FlutterFragmentActivityWithFreshProvidedEngine.class).setup();
    try {
      FlutterFragment primaryFragment =
          controller.get().retrieveExistingFlutterFragmentIfPossible();
      assertNotNull(primaryFragment);
      assertTrue(primaryFragment.shouldDestroyEngineWithHost());

      UnmanagedProvidedEngineFlutterFragment.providedEngine = secondaryEngine;
      FlutterFragment secondaryFragment =
          new FlutterFragment.NewEngineFragmentBuilder(UnmanagedProvidedEngineFlutterFragment.class)
              .build();
      controller
          .get()
          .getSupportFragmentManager()
          .beginTransaction()
          .add(secondaryFragment, "secondary_flutter_fragment")
          .commitNow();
      assertFalse(secondaryFragment.shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }
    verify(primaryEngine, times(1)).destroy();
    verify(secondaryEngine, never()).destroy();
  }

  public static class UnmanagedProvidedEngineFlutterFragment extends FlutterFragment {
    @Nullable static FlutterEngine providedEngine;

    @Nullable
    @Override
    public FlutterEngine provideFlutterEngine(@NonNull Context context) {
      return providedEngine;
    }
  }

  @Test
  public void itHonorsExplicitFragmentArgOverActivityPolicy() {
    FlutterLoader mockFlutterLoader = mock(FlutterLoader.class);
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    when(mockFlutterJni.isAttached()).thenReturn(true);
    FlutterEngine retainedEngine = spy(new FlutterEngine(ctx, mockFlutterLoader, mockFlutterJni));
    enginesToDestroy.add(retainedEngine);
    FlutterFragmentActivityWithExplicitFragmentKeepArg.providedEngine = retainedEngine;

    ActivityController<FlutterFragmentActivityWithExplicitFragmentKeepArg> controller =
        Robolectric.buildActivity(FlutterFragmentActivityWithExplicitFragmentKeepArg.class).setup();
    try {
      FlutterFragment fragment = controller.get().retrieveExistingFlutterFragmentIfPossible();
      assertNotNull(fragment);
      assertTrue(controller.get().shouldDestroyEngineWithHost());
      assertFalse(fragment.shouldDestroyEngineWithHost());
    } finally {
      controller.pause().stop().destroy();
    }
    verify(retainedEngine, never()).destroy();
  }

  static class FlutterFragmentActivityWithKeepCreatedEngine extends FlutterFragmentActivity {
    @Override
    public boolean shouldDestroyEngineWithHost() {
      return false;
    }
  }

  static class FlutterFragmentActivityWithExplicitFragmentKeepArg extends FlutterFragmentActivity {
    @Nullable static FlutterEngine providedEngine;

    @NonNull
    @Override
    protected FlutterFragment createFlutterFragment() {
      FlutterFragment fragment = super.createFlutterFragment();
      fragment.getArguments().putBoolean(FlutterFragment.ARG_DESTROY_ENGINE_WITH_FRAGMENT, false);
      return fragment;
    }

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

  static class FlutterFragmentActivityWithRetainedEngine extends FlutterFragmentActivity {
    @Nullable static FlutterEngine retainedEngine;

    @Nullable
    @Override
    public FlutterEngine provideFlutterEngine(@NonNull Context context) {
      return retainedEngine;
    }
  }

  static class FlutterFragmentActivityWithFreshProvidedEngine extends FlutterFragmentActivity {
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

  static class FlutterFragmentActivityWithProvidedEngine extends FlutterFragmentActivity {
    int numberOfEnginesCreated = 0;

    @Override
    protected FlutterFragment createFlutterFragment() {
      return FlutterFragment.createDefault();
    }

    @Nullable
    @Override
    public FlutterEngine provideFlutterEngine(@NonNull Context context) {
      FlutterJNI flutterJNI = mock(FlutterJNI.class);
      FlutterLoader flutterLoader = mock(FlutterLoader.class);
      when(flutterJNI.isAttached()).thenReturn(true);
      when(flutterLoader.automaticallyRegisterPlugins()).thenReturn(true);

      numberOfEnginesCreated++;
      return new FlutterEngine(context, flutterLoader, flutterJNI, new String[] {}, true);
    }

    @Override
    public boolean shouldDestroyEngineWithHost() {
      return true;
    }
  }

  private static class FakeFlutterFragmentActivity extends FlutterFragmentActivity {
    @Override
    public Intent getIntent() {
      return new Intent();
    }

    @Override
    public String getDartEntrypointFunctionName() {
      return "";
    }

    @Nullable
    public String getDartEntrypointLibraryUri() {
      return null;
    }

    @Override
    protected String getInitialRoute() {
      return "";
    }

    @Override
    protected String getAppBundlePath() {
      return "";
    }

    @Override
    protected boolean shouldHandleDeeplinking() {
      return false;
    }
  }

  private static class FlutterFragmentActivityWithRootLayout
      extends FlutterFragmentActivityWithProvidedEngine {
    public static class CustomLayout extends FrameLayout {
      public CustomLayout(Context context) {
        super(context);
      }
    }

    @Override
    protected FrameLayout provideRootLayout(Context context) {
      return new CustomLayout(context);
    }
  }

  // This is just a compile time check to ensure that it's possible for FlutterFragmentActivity
  // subclasses
  // to provide their own intent builders which builds their own runtime types.
  private static class FlutterFragmentActivityWithIntentBuilders extends FlutterFragmentActivity {
    public static NewEngineIntentBuilder withNewEngine() {
      return new NewEngineIntentBuilder(FlutterFragmentActivityWithIntentBuilders.class);
    }

    public static CachedEngineIntentBuilder withCachedEngine(@NonNull String cachedEngineId) {
      return new CachedEngineIntentBuilder(
          FlutterFragmentActivityWithIntentBuilders.class, cachedEngineId);
    }

    public static NewEngineInGroupIntentBuilder withNewEngineInGroup(
        @NonNull String engineGroupId) {
      return new NewEngineInGroupIntentBuilder(
          FlutterFragmentActivityWithIntentBuilders.class, engineGroupId);
    }
  }
}
