// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine;

import static io.flutter.Build.API_LEVELS;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyInt;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.doNothing;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.inOrder;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import android.annotation.TargetApi;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.os.Build;
import android.os.LocaleList;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.embedding.engine.mutatorsstack.FlutterMutatorsStack;
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener;
import io.flutter.embedding.engine.renderer.FlutterUiResizeListener;
import io.flutter.embedding.engine.systemchannels.LocalizationChannel;
import io.flutter.plugin.localization.LocalizationPlugin;
import io.flutter.plugin.platform.PlatformViewsController;
import io.flutter.plugin.platform.PlatformViewsController2;
import java.nio.ByteBuffer;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.After;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.InOrder;
import org.robolectric.annotation.Config;
import org.robolectric.util.ReflectionHelpers;

@RunWith(AndroidJUnit4.class)
@TargetApi(API_LEVELS.API_24) // LocaleList and scriptCode are API 24+.
public class FlutterJNITest {
  @After
  public void tearDown() {
    ReflectionHelpers.setStaticField(FlutterJNI.class, "loadLibraryCalled", false);
  }

  @Test
  public void itAllowsFirstFrameListenersToRemoveThemselvesInline() {
    // --- Test Setup ---
    FlutterJNI flutterJNI = new FlutterJNI();

    AtomicInteger callbackInvocationCount = new AtomicInteger(0);
    FlutterUiDisplayListener callback =
        new FlutterUiDisplayListener() {
          @Override
          public void onFlutterUiDisplayed() {
            callbackInvocationCount.incrementAndGet();
            flutterJNI.removeIsDisplayingFlutterUiListener(this);
          }

          @Override
          public void onFlutterUiNoLongerDisplayed() {}
        };
    flutterJNI.addIsDisplayingFlutterUiListener(callback);

    // --- Execute Test ---
    flutterJNI.onFirstFrame();

    // --- Verify Results ---
    assertEquals(1, callbackInvocationCount.get());

    // --- Execute Test ---
    // The callback removed itself from the listener list. A second call doesn't call the callback.
    flutterJNI.onFirstFrame();

    // --- Verify Results ---
    assertEquals(1, callbackInvocationCount.get());
  }

  @Test
  public void computePlatformResolvedLocaleCallsLocalizationPluginProperly() {
    // --- Test Setup ---
    FlutterJNI flutterJNI = new FlutterJNI();

    Context context = mock(Context.class);
    Resources resources = mock(Resources.class);
    Configuration config = mock(Configuration.class);
    DartExecutor dartExecutor = mock(DartExecutor.class);
    LocaleList localeList =
        new LocaleList(
            new Locale.Builder().setLanguage("es").setRegion("MX").build(),
            new Locale.Builder().setLanguage("zh").setRegion("CN").build(),
            new Locale.Builder().setLanguage("en").setRegion("US").build());
    when(context.getResources()).thenReturn(resources);
    when(resources.getConfiguration()).thenReturn(config);
    when(config.getLocales()).thenReturn(localeList);

    flutterJNI.setLocalizationPlugin(
        new LocalizationPlugin(context, new LocalizationChannel(dartExecutor)));
    String[] supportedLocales =
        new String[] {
          "fr", "FR", "",
          "zh", "", "",
          "en", "CA", ""
        };
    String[] result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(3, result.length);
    assertEquals("zh", result[0]);
    assertEquals("", result[1]);
    assertEquals("", result[2]);

    supportedLocales =
        new String[] {
          "fr", "FR", "",
          "ar", "", "",
          "en", "CA", ""
        };
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(3, result.length);
    assertEquals("en", result[0]);
    assertEquals("CA", result[1]);
    assertEquals("", result[2]);

    supportedLocales =
        new String[] {
          "fr", "FR", "",
          "ar", "", "",
          "en", "US", ""
        };
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(3, result.length);
    assertEquals("en", result[0]);
    assertEquals("US", result[1]);
    assertEquals("", result[2]);

    supportedLocales =
        new String[] {
          "ar", "", "",
          "es", "MX", "",
          "en", "US", ""
        };
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(3, result.length);
    assertEquals("es", result[0]);
    assertEquals("MX", result[1]);
    assertEquals("", result[2]);

    // Empty supportedLocales.
    supportedLocales = new String[] {};
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(0, result.length);

    // Empty preferredLocales.
    supportedLocales =
        new String[] {
          "fr", "FR", "",
          "zh", "", "",
          "en", "CA", ""
        };
    localeList = new LocaleList();
    when(config.getLocales()).thenReturn(localeList);
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    // The first locale is default.
    assertEquals(3, result.length);
    assertEquals("fr", result[0]);
    assertEquals("FR", result[1]);
    assertEquals("", result[2]);
  }

  @Test
  public void setAccessibilityIfAttached() {
    // --- Test Setup ---
    FlutterJNITester flutterJNI = new FlutterJNITester(true);
    int expectedFlag = 100;

    flutterJNI.setAccessibilityFeatures(expectedFlag);
    assertEquals(expectedFlag, flutterJNI.flags);

    flutterJNI.setSemanticsEnabled(true);
    assertTrue(flutterJNI.semanticsEnabled);
  }

  @Test
  public void doesNotSetAccessibilityIfNotAttached() {
    // --- Test Setup ---
    FlutterJNITester flutterJNI = new FlutterJNITester(false);
    int flags = 100;

    flutterJNI.setAccessibilityFeatures(flags);
    assertEquals(0, flutterJNI.flags);

    flutterJNI.setSemanticsEnabled(true);
    assertFalse(flutterJNI.semanticsEnabled);
  }

  public void onDisplayPlatformView_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);
    FlutterMutatorsStack stack = new FlutterMutatorsStack();
    // --- Execute Test ---
    flutterJNI.onDisplayPlatformView(
        /*viewId=*/ 1,
        /*x=*/ 10,
        /*y=*/ 20,
        /*width=*/ 100,
        /*height=*/ 200,
        /*viewWidth=*/ 100,
        /*viewHeight=*/ 200,
        /*mutatorsStack=*/ stack);

    // --- Verify Results ---
    verify(platformViewsController, times(1))
        .onDisplayPlatformView(
            /*viewId=*/ 1,
            /*x=*/ 10,
            /*y=*/ 20,
            /*width=*/ 100,
            /*height=*/ 200,
            /*viewWidth=*/ 100,
            /*viewHeight=*/ 200,
            /*mutatorsStack=*/ stack);
  }

  @Test
  public void onDisplayOverlaySurface_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);

    // --- Execute Test ---
    flutterJNI.onDisplayOverlaySurface(
        /*id=*/ 1, /*x=*/ 10, /*y=*/ 20, /*width=*/ 100, /*height=*/ 200);

    // --- Verify Results ---
    verify(platformViewsController, times(1))
        .onDisplayOverlaySurface(/*id=*/ 1, /*x=*/ 10, /*y=*/ 20, /*width=*/ 100, /*height=*/ 200);
  }

  @Test
  public void onBeginFrame_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    // --- Test Setup ---
    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);

    // --- Execute Test ---
    flutterJNI.onBeginFrame();

    // --- Verify Results ---
    verify(platformViewsController, times(1)).onBeginFrame();
  }

  @Test
  public void onEndFrame_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    // --- Test Setup ---
    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);

    // --- Execute Test ---
    flutterJNI.onEndFrame();

    // --- Verify Results ---
    verify(platformViewsController, times(1)).onEndFrame();
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  public void beginFrame2_callsPlatformViewsController2() {
    PlatformViewsController2 platformViewsController2 = mock(PlatformViewsController2.class);
    when(platformViewsController2.onBeginFrame(false, 1L)).thenReturn(true);
    when(platformViewsController2.onBeginFrame(true, 2L)).thenReturn(false);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController2(platformViewsController2);

    assertTrue(flutterJNI.beginFrame2(false, 1L));
    assertFalse(flutterJNI.beginFrame2(true, 2L));

    verify(platformViewsController2, times(1)).onBeginFrame(false, 1L);
    verify(platformViewsController2, times(1)).onBeginFrame(true, 2L);
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  public void onDirectTransactionsCommitted_callsPlatformViewsController2AndNoOpsWhenNull() {
    FlutterJNI withoutController = new FlutterJNI();
    withoutController.onDirectTransactionsCommitted();

    PlatformViewsController2 platformViewsController2 = mock(PlatformViewsController2.class);
    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController2(platformViewsController2);

    flutterJNI.onDirectTransactionsCommitted();

    verify(platformViewsController2, times(1)).onDirectTransactionsCommitted();
  }

  @Test
  public void onEndFrameTransactionCommitted_noOpsWhenDetachedOrNonPositive() {
    FlutterJNI detachedJNI = new FlutterJNI();
    // Should not throw or attempt to call native when detached.
    detachedJNI.onEndFrameTransactionCommitted(1);
    detachedJNI.onEndFrameTransactionCommitted(0);
    detachedJNI.onEndFrameTransactionCommitted(-1);

    // Non-positive counts must also no-op even when attached (otherwise calling the unlinked
    // native method under Robolectric would throw UnsatisfiedLinkError).
    FlutterJNITester attachedJNI = new FlutterJNITester(true);
    attachedJNI.onEndFrameTransactionCommitted(0);
    attachedJNI.onEndFrameTransactionCommitted(-2);
  }

  @Test
  public void setHasPendingOverlaySync_noOpsWhenDetached() {
    FlutterJNI detachedJNI = new FlutterJNI();
    detachedJNI.setHasPendingOverlaySync(true);
    detachedJNI.setHasPendingOverlaySync(false);
  }

  @Test
  public void cancelUnappliedTransaction_noOpsWhenHandleZeroOrLibraryNotLoaded() {
    FlutterJNI jni = new FlutterJNI();
    jni.cancelUnappliedTransaction(0L);
    jni.cancelUnappliedTransaction(42L);
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  public void publishTransaction_forwardsCancelHandleToPlatformViewsController2() {
    PlatformViewsController2 platformViewsController2 = mock(PlatformViewsController2.class);
    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController2(platformViewsController2);
    android.view.SurfaceControl.Transaction tx =
        mock(android.view.SurfaceControl.Transaction.class);

    flutterJNI.publishTransaction(tx, 77L);

    verify(platformViewsController2, times(1)).publishTransaction(tx, 77L);
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  public void frameTransactionLifecycleForwardsFrameIdAndDiscardToPlatformViewsController2() {
    PlatformViewsController2 platformViewsController2 = mock(PlatformViewsController2.class);
    when(platformViewsController2.sealFrameTransactions()).thenReturn(9L);
    when(platformViewsController2.onBeginFrame(true, 9L)).thenReturn(true);
    when(platformViewsController2.onBeginFrame(false, 8L)).thenReturn(false);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController2(platformViewsController2);

    assertEquals(9L, flutterJNI.sealFrameTransactions());
    assertTrue(flutterJNI.beginFrame2(/* waitForDirectCommit= */ true, /* frameId= */ 9L));
    assertFalse(flutterJNI.beginFrame2(/* waitForDirectCommit= */ false, /* frameId= */ 8L));
    flutterJNI.discardPendingTransactions();

    verify(platformViewsController2, times(1)).sealFrameTransactions();
    verify(platformViewsController2, times(1)).onBeginFrame(true, 9L);
    verify(platformViewsController2, times(1)).onBeginFrame(false, 8L);
    verify(platformViewsController2, times(1)).discardPendingTransactions();
  }

  @Test
  @Config(minSdk = API_LEVELS.API_34)
  public void maybeResizeSurfaceView_defersThroughPlatformViewsController2WhenDeferring() {
    PlatformViewsController2 controller = mock(PlatformViewsController2.class);
    FlutterUiResizeListener listener = mock(FlutterUiResizeListener.class);
    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController2(controller);
    flutterJNI.addResizingFlutterUiListener(listener);

    final Runnable[] capturedOp = new Runnable[1];
    when(controller.deferResizeOperationIfNeeded(any(Runnable.class)))
        .thenAnswer(
            invocation -> {
              capturedOp[0] = invocation.getArgument(0);
              return true;
            });

    flutterJNI.maybeResizeSurfaceView(300, 400);
    verify(listener, never()).resizeEngineView(anyInt(), anyInt());

    capturedOp[0].run();
    verify(listener, times(1)).resizeEngineView(300, 400);
  }

  @Test
  public void createOverlaySurface_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);

    // --- Execute Test ---
    flutterJNI.createOverlaySurface();

    // --- Verify Results ---
    verify(platformViewsController, times(1)).createOverlaySurface();
  }

  @Test
  public void createOverlaySurface2_callsPlatformViewsController2WithDimensions() {
    PlatformViewsController2 platformViewsController2 = mock(PlatformViewsController2.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController2(platformViewsController2);

    // --- Execute Test ---
    flutterJNI.createOverlaySurface2(1080, 2400);

    // --- Verify Results ---
    verify(platformViewsController2, times(1)).createOverlaySurface(1080, 2400);
  }

  @Test
  public void setSemanticsTreeEnabled_callsAccessibilityDelegate() {
    FlutterJNI.AccessibilityDelegate accessibilityDelegate =
        mock(FlutterJNI.AccessibilityDelegate.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setAccessibilityDelegate(accessibilityDelegate);

    // --- Execute Test ---
    flutterJNI.setSemanticsTreeEnabled(true);

    // --- Verify Results ---
    verify(accessibilityDelegate, never()).resetSemantics();
  }

  @Test
  public void setSemanticsTreeEnabled_callsAccessibilityDelegateWhenFalse() {
    FlutterJNI.AccessibilityDelegate accessibilityDelegate =
        mock(FlutterJNI.AccessibilityDelegate.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setAccessibilityDelegate(accessibilityDelegate);

    // --- Execute Test ---
    flutterJNI.setSemanticsTreeEnabled(false);

    // --- Verify Results ---
    verify(accessibilityDelegate, times(1)).resetSemantics();
  }

  @Test(expected = IllegalArgumentException.class)
  public void invokePlatformMessageResponseCallback_wantsDirectBuffer() {
    FlutterJNI flutterJNI = new FlutterJNI();
    ByteBuffer buffer = ByteBuffer.allocate(4);
    flutterJNI.invokePlatformMessageResponseCallback(0, buffer, buffer.position());
  }

  @Test
  public void setRefreshRateFPS_callsUpdateRefreshRate() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    // --- Execute Test ---
    flutterJNI.setRefreshRateFPS(120.0f);
    // --- Verify Results ---
    verify(flutterJNI, times(1)).updateRefreshRate();
  }

  @Test
  public void addAndRemoveFlutterUiResizeListener() {
    // Setup test.
    FlutterJNI flutterJNI = new FlutterJNI();
    FlutterUiResizeListener listener = mock(FlutterUiResizeListener.class);

    // Execute behavior under test.
    flutterJNI.addResizingFlutterUiListener(listener);
    flutterJNI.maybeResizeSurfaceView(100, 200);

    // Verify results.
    verify(listener, times(1)).resizeEngineView(100, 200);

    // Execute behavior under test.
    flutterJNI.removeResizingFlutterUiListener(listener);
    flutterJNI.maybeResizeSurfaceView(100, 200);

    // Verify results.
    verify(listener, times(1)).resizeEngineView(100, 200);
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_usesSystemLinkerFirstBelowApi37() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    doNothing().when(flutterJNI).loadFlutterLibraryWithSystemLinker();

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1)).loadFlutterLibraryWithSystemLinker();
    verify(flutterJNI, never()).loadFlutterLibraryFromPath(anyString());
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
    verify(context, never()).getPackageManager();
  }

  @Test
  @Config(sdk = API_LEVELS.API_33)
  public void loadLibrary_loadsFromFreshNativeLibraryDirBeforeApkAndReLinker() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    ApplicationInfo staleInfo = new ApplicationInfo();
    staleInfo.nativeLibraryDir = "/data/app/old/lib/arm64";
    staleInfo.sourceDir = "/data/app/old/base.apk";
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    freshInfo.splitSourceDirs = new String[] {"/data/app/new/split_config.arm64_v8a.apk"};
    freshInfo.sourceDir = "/data/app/new/base.apk";
    when(context.getApplicationInfo()).thenReturn(staleInfo);
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getApplicationInfo(
            eq("com.example.app"), argThat(flags -> flags != null && flags.getValue() == 0L)))
        .thenReturn(freshInfo);
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doNothing()
        .when(flutterJNI)
        .loadFlutterLibraryFromPath("/data/app/new/lib/arm64/libflutter.so");

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1))
        .loadFlutterLibraryFromPath("/data/app/new/lib/arm64/libflutter.so");
    verify(flutterJNI, times(1)).loadFlutterLibraryFromPath(anyString());
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_loadsFromFreshSplitApkBeforeBaseApkAndReLinker() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    ApplicationInfo staleInfo = new ApplicationInfo();
    staleInfo.splitSourceDirs = new String[] {"/data/app/old/split_config.arm64_v8a.apk"};
    staleInfo.sourceDir = "/data/app/old/base.apk";
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    freshInfo.splitSourceDirs =
        new String[] {
          "/data/app/new/split_config.en.apk", "/data/app/new/split_config.arm64_v8a.apk"
        };
    freshInfo.sourceDir = "/data/app/new/base.apk";
    when(context.getApplicationInfo()).thenReturn(staleInfo);
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getApplicationInfo(
            eq("com.example.app"), argThat(flags -> flags != null && flags.getValue() == 0L)))
        .thenReturn(freshInfo);
    doReturn(new String[] {"arm64-v8a"}).when(flutterJNI).getDeviceAbisForProcessBitness();
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doThrow(new UnsatisfiedLinkError("miss"))
        .when(flutterJNI)
        .loadFlutterLibraryFromPath(anyString());
    String expectedPath = "/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libflutter.so";
    doNothing().when(flutterJNI).loadFlutterLibraryFromPath(expectedPath);

    flutterJNI.loadLibrary(context);

    InOrder order = inOrder(flutterJNI);
    order.verify(flutterJNI).loadFlutterLibraryWithSystemLinker();
    order.verify(flutterJNI).loadFlutterLibraryFromPath("/data/app/new/lib/arm64/libflutter.so");
    order.verify(flutterJNI).loadFlutterLibraryFromPath(expectedPath);
    verify(flutterJNI, never())
        .loadFlutterLibraryFromPath("/data/app/new/base.apk!/lib/arm64-v8a/libflutter.so");
    verify(flutterJNI, never())
        .loadFlutterLibraryFromPath(
            "/data/app/new/split_config.en.apk!/lib/arm64-v8a/libflutter.so");
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
  }

  @Test
  @Config(sdk = API_LEVELS.API_32)
  @SuppressWarnings("deprecation")
  public void loadLibrary_triesSupportedAbisAndBaseApkInOrderBelowApi33() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.splitSourceDirs = new String[] {"/data/app/new/split.apk"};
    freshInfo.sourceDir = "/data/app/new/base.apk";
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getApplicationInfo("com.example.app", 0)).thenReturn(freshInfo);
    doReturn(new String[] {"x86_64", "arm64-v8a"})
        .when(flutterJNI)
        .getDeviceAbisForProcessBitness();
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doThrow(new UnsatisfiedLinkError("miss"))
        .when(flutterJNI)
        .loadFlutterLibraryFromPath(anyString());
    String expectedPath = "/data/app/new/base.apk!/lib/arm64-v8a/libflutter.so";
    doNothing().when(flutterJNI).loadFlutterLibraryFromPath(expectedPath);

    flutterJNI.loadLibrary(context);

    InOrder order = inOrder(flutterJNI);
    order
        .verify(flutterJNI)
        .loadFlutterLibraryFromPath("/data/app/new/base.apk!/lib/x86_64/libflutter.so");
    order
        .verify(flutterJNI)
        .loadFlutterLibraryFromPath("/data/app/new/split.apk!/lib/x86_64/libflutter.so");
    order.verify(flutterJNI).loadFlutterLibraryFromPath(expectedPath);
    verify(flutterJNI, never())
        .loadFlutterLibraryFromPath("/data/app/new/split.apk!/lib/arm64-v8a/libflutter.so");
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_fallsBackToContextApplicationInfoWhenPackageManagerThrows()
      throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    ApplicationInfo contextInfo = new ApplicationInfo();
    contextInfo.sourceDir = "/data/app/ctx/base.apk";
    when(context.getApplicationInfo()).thenReturn(contextInfo);
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getApplicationInfo(
            eq("com.example.app"), any(PackageManager.ApplicationInfoFlags.class)))
        .thenThrow(new PackageManager.NameNotFoundException("missing"));
    doReturn(new String[] {"arm64-v8a"}).when(flutterJNI).getDeviceAbisForProcessBitness();
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    String expectedPath = "/data/app/ctx/base.apk!/lib/arm64-v8a/libflutter.so";
    doNothing().when(flutterJNI).loadFlutterLibraryFromPath(expectedPath);

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1)).loadFlutterLibraryFromPath(expectedPath);
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_fallsBackToReLinkerBelowApi37WhenDirectLoadsFail() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.sourceDir = "/data/app/new/base.apk";
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getApplicationInfo(
            eq("com.example.app"), argThat(flags -> flags != null && flags.getValue() == 0L)))
        .thenReturn(freshInfo);
    doReturn(new String[] {"arm64-v8a"}).when(flutterJNI).getDeviceAbisForProcessBitness();
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doThrow(new UnsatisfiedLinkError("miss"))
        .when(flutterJNI)
        .loadFlutterLibraryFromPath(anyString());
    doNothing().when(flutterJNI).loadFlutterLibraryWithReLinker(any());

    flutterJNI.loadLibrary(context);

    InOrder order = inOrder(flutterJNI);
    order
        .verify(flutterJNI)
        .loadFlutterLibraryFromPath("/data/app/new/base.apk!/lib/arm64-v8a/libflutter.so");
    order.verify(flutterJNI).loadFlutterLibraryWithReLinker(context);
  }

  @Test
  public void loadLibrary_usesSystemLinkerOnApi37AndAbove() {
    // TODO(gmackall): Update when robolectric supports testing on API 37.
    // Robolectric 4.16 has no shadow for API 37 yet, so override SDK_INT directly rather than
    // relying on @Config(sdk = API_LEVELS.API_37).
    int originalSdkInt = Build.VERSION.SDK_INT;
    try {
      ReflectionHelpers.setStaticField(Build.VERSION.class, "SDK_INT", API_LEVELS.API_37);

      FlutterJNI flutterJNI = spy(new FlutterJNI());
      Context context = mock(Context.class);
      // Avoid actually loading the native library during the test.
      doNothing().when(flutterJNI).loadFlutterLibraryWithReLinker(any());
      doNothing().when(flutterJNI).loadFlutterLibraryWithSystemLinker();

      flutterJNI.loadLibrary(context);

      verify(flutterJNI, times(1)).loadFlutterLibraryWithSystemLinker();
      verify(flutterJNI, never()).loadFlutterLibraryFromPath(anyString());
      verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
    } finally {
      ReflectionHelpers.setStaticField(Build.VERSION.class, "SDK_INT", originalSdkInt);
    }
  }

  @Test
  @Config(sdk = API_LEVELS.API_37)
  public void loadLibrary_loadsFromFreshApkOnApi37AndAboveWithoutReLinker() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.splitSourceDirs = new String[] {"/data/app/new/split_config.arm64_v8a.apk"};
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getApplicationInfo(
            eq("com.example.app"), any(PackageManager.ApplicationInfoFlags.class)))
        .thenReturn(freshInfo);
    doReturn(new String[] {"arm64-v8a"}).when(flutterJNI).getDeviceAbisForProcessBitness();
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    String expectedPath = "/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libflutter.so";
    doNothing().when(flutterJNI).loadFlutterLibraryFromPath(expectedPath);

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1)).loadFlutterLibraryFromPath(expectedPath);
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
  }

  @Test
  @Config(sdk = API_LEVELS.API_37)
  public void loadLibrary_rethrowsOriginalErrorOnApi37AndAboveWhenDirectLoadsFail()
      throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.sourceDir = "/data/app/new/base.apk";
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getApplicationInfo(
            eq("com.example.app"), any(PackageManager.ApplicationInfoFlags.class)))
        .thenReturn(freshInfo);
    doReturn(new String[] {"arm64-v8a"}).when(flutterJNI).getDeviceAbisForProcessBitness();
    UnsatisfiedLinkError expected = new UnsatisfiedLinkError("original");
    doThrow(expected).when(flutterJNI).loadFlutterLibraryWithSystemLinker();
    doThrow(new UnsatisfiedLinkError("apk miss"))
        .when(flutterJNI)
        .loadFlutterLibraryFromPath(anyString());

    UnsatisfiedLinkError actual =
        assertThrows(UnsatisfiedLinkError.class, () -> flutterJNI.loadLibrary(context));

    assertSame(expected, actual);
    verify(flutterJNI, times(1))
        .loadFlutterLibraryFromPath("/data/app/new/base.apk!/lib/arm64-v8a/libflutter.so");
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
    assertFalse(ReflectionHelpers.getStaticField(FlutterJNI.class, "loadLibraryCalled"));
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_handlesNullOrThrowingPackageManagerAndEmptyEntries() throws Exception {
    // PackageManager throwing RuntimeException falls back to context.getApplicationInfo() and skips
    // null/empty paths and ABIs.
    FlutterJNI runtimeErrJni = spy(new FlutterJNI());
    Context runtimeErrCtx = mock(Context.class);
    ApplicationInfo ctxInfo = new ApplicationInfo();
    ctxInfo.nativeLibraryDir = "";
    ctxInfo.splitSourceDirs = new String[] {null, "", "/data/app/ctx/split.apk"};
    ctxInfo.sourceDir = "";
    when(runtimeErrCtx.getApplicationInfo()).thenReturn(ctxInfo);
    when(runtimeErrCtx.getPackageManager()).thenThrow(new RuntimeException("dead system"));
    doReturn(new String[] {null, "", "arm64-v8a"})
        .when(runtimeErrJni)
        .getDeviceAbisForProcessBitness();
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(runtimeErrJni)
        .loadFlutterLibraryWithSystemLinker();
    String expectedPath = "/data/app/ctx/split.apk!/lib/arm64-v8a/libflutter.so";
    doNothing().when(runtimeErrJni).loadFlutterLibraryFromPath(expectedPath);

    runtimeErrJni.loadLibrary(runtimeErrCtx);

    verify(runtimeErrJni, times(1)).loadFlutterLibraryFromPath(expectedPath);
    verify(runtimeErrJni, times(1)).loadFlutterLibraryFromPath(anyString());
    verify(runtimeErrJni, never()).loadFlutterLibraryWithReLinker(any());

    // PackageManager returning null falls back to context.getApplicationInfo().
    FlutterJNI nullInfoJni = spy(new FlutterJNI());
    Context nullInfoCtx = mock(Context.class);
    PackageManager pm = mock(PackageManager.class);
    ApplicationInfo fallbackInfo = new ApplicationInfo();
    fallbackInfo.nativeLibraryDir = "/data/app/ctx/lib/arm64/";
    when(nullInfoCtx.getApplicationInfo()).thenReturn(fallbackInfo);
    when(nullInfoCtx.getPackageManager()).thenReturn(pm);
    when(nullInfoCtx.getPackageName()).thenReturn("com.example.app");
    when(pm.getApplicationInfo(
            eq("com.example.app"), any(PackageManager.ApplicationInfoFlags.class)))
        .thenReturn(null);
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(nullInfoJni)
        .loadFlutterLibraryWithSystemLinker();
    doNothing()
        .when(nullInfoJni)
        .loadFlutterLibraryFromPath("/data/app/ctx/lib/arm64/libflutter.so");

    nullInfoJni.loadLibrary(nullInfoCtx);

    verify(nullInfoJni, times(1))
        .loadFlutterLibraryFromPath("/data/app/ctx/lib/arm64/libflutter.so");
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_rethrowsOriginalErrorWhenContextIsNullBelowApi37() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    UnsatisfiedLinkError expected = new UnsatisfiedLinkError("original");
    doThrow(expected).when(flutterJNI).loadFlutterLibraryWithSystemLinker();

    UnsatisfiedLinkError actual =
        assertThrows(UnsatisfiedLinkError.class, () -> flutterJNI.loadLibrary(null));

    assertSame(expected, actual);
    verify(flutterJNI, never()).loadFlutterLibraryFromPath(anyString());
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
  }

  @Test
  @Config(sdk = API_LEVELS.API_37)
  public void loadLibrary_rethrowsOriginalErrorWhenContextIsNullOnApi37() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    UnsatisfiedLinkError expected = new UnsatisfiedLinkError("original");
    doThrow(expected).when(flutterJNI).loadFlutterLibraryWithSystemLinker();

    UnsatisfiedLinkError actual =
        assertThrows(UnsatisfiedLinkError.class, () -> flutterJNI.loadLibrary(null));

    assertSame(expected, actual);
    verify(flutterJNI, never()).loadFlutterLibraryFromPath(anyString());
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_fallsBackToReLinkerWhenApplicationInfoIsNull() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doNothing().when(flutterJNI).loadFlutterLibraryWithReLinker(any());

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, never()).loadFlutterLibraryFromPath(anyString());
    verify(flutterJNI, times(1)).loadFlutterLibraryWithReLinker(context);
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_skipsPackageManagerAndDirectLoadsWhenPackageNameAndPathsAreEmpty() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager pm = mock(PackageManager.class);
    when(context.getPackageManager()).thenReturn(pm);
    when(context.getPackageName()).thenReturn("");
    when(context.getApplicationInfo()).thenReturn(new ApplicationInfo());
    doThrow(new UnsatisfiedLinkError("stale"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doNothing().when(flutterJNI).loadFlutterLibraryWithReLinker(any());

    flutterJNI.loadLibrary(context);

    verifyNoInteractions(pm);
    verify(flutterJNI, never()).loadFlutterLibraryFromPath(anyString());
    verify(flutterJNI, times(1)).loadFlutterLibraryWithReLinker(context);
  }

  @Test
  @Config(sdk = API_LEVELS.API_37)
  public void loadLibrary_suppressesFirstNonMissingErrorOverLaterNotFound() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager pm = mock(PackageManager.class);
    ApplicationInfo info = new ApplicationInfo();
    info.splitSourceDirs =
        new String[] {
          "/data/app/new/split_config.arm64_v8a.apk", "/data/app/new/split_config.en.apk"
        };
    info.sourceDir = "/data/app/new/base.apk";
    when(context.getPackageManager()).thenReturn(pm);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(pm.getApplicationInfo(
            eq("com.example.app"), any(PackageManager.ApplicationInfoFlags.class)))
        .thenReturn(info);
    doReturn(new String[] {"arm64-v8a"}).when(flutterJNI).getDeviceAbisForProcessBitness();
    UnsatisfiedLinkError original = new UnsatisfiedLinkError("original");
    UnsatisfiedLinkError specific =
        new UnsatisfiedLinkError("dlopen failed: file offset is not page aligned");
    doThrow(original).when(flutterJNI).loadFlutterLibraryWithSystemLinker();
    doThrow(specific)
        .when(flutterJNI)
        .loadFlutterLibraryFromPath(
            "/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libflutter.so");
    doThrow(new UnsatisfiedLinkError("dlopen failed: library \"libflutter.so\" not found"))
        .when(flutterJNI)
        .loadFlutterLibraryFromPath("/data/app/new/base.apk!/lib/arm64-v8a/libflutter.so");
    doThrow(new UnsatisfiedLinkError("dlopen failed: library \"libflutter.so\" not found"))
        .when(flutterJNI)
        .loadFlutterLibraryFromPath(
            "/data/app/new/split_config.en.apk!/lib/arm64-v8a/libflutter.so");

    UnsatisfiedLinkError actual =
        assertThrows(UnsatisfiedLinkError.class, () -> flutterJNI.loadLibrary(context));

    assertSame(original, actual);
    assertEquals(1, actual.getSuppressed().length);
    assertSame(specific, actual.getSuppressed()[0]);
  }

  @Test
  @Config(sdk = API_LEVELS.API_37)
  public void loadLibrary_suppressesNeededByNotFoundErrorOverLaterNotFound() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager pm = mock(PackageManager.class);
    ApplicationInfo info = new ApplicationInfo();
    info.splitSourceDirs = new String[] {"/data/app/new/split_config.arm64_v8a.apk"};
    info.sourceDir = "/data/app/new/base.apk";
    when(context.getPackageManager()).thenReturn(pm);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(pm.getApplicationInfo(
            eq("com.example.app"), any(PackageManager.ApplicationInfoFlags.class)))
        .thenReturn(info);
    doReturn(new String[] {"arm64-v8a"}).when(flutterJNI).getDeviceAbisForProcessBitness();
    UnsatisfiedLinkError original = new UnsatisfiedLinkError("original");
    UnsatisfiedLinkError neededBy =
        new UnsatisfiedLinkError(
            "dlopen failed: library \"libfoo.so\" not found: needed by libflutter.so");
    doThrow(original).when(flutterJNI).loadFlutterLibraryWithSystemLinker();
    doThrow(neededBy)
        .when(flutterJNI)
        .loadFlutterLibraryFromPath(
            "/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libflutter.so");
    doThrow(new UnsatisfiedLinkError("dlopen failed: library \"libflutter.so\" not found"))
        .when(flutterJNI)
        .loadFlutterLibraryFromPath("/data/app/new/base.apk!/lib/arm64-v8a/libflutter.so");

    UnsatisfiedLinkError actual =
        assertThrows(UnsatisfiedLinkError.class, () -> flutterJNI.loadLibrary(context));

    assertSame(original, actual);
    assertEquals(1, actual.getSuppressed().length);
    assertSame(neededBy, actual.getSuppressed()[0]);
  }

  @Test
  @Config(sdk = API_LEVELS.API_37)
  public void loadLibrary_doesNotSelfSuppressWhenFallbackThrowsSameInstance() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    ApplicationInfo info = new ApplicationInfo();
    info.sourceDir = "/data/app/new/base.apk";
    when(context.getApplicationInfo()).thenReturn(info);
    doReturn(new String[] {"arm64-v8a"}).when(flutterJNI).getDeviceAbisForProcessBitness();
    UnsatisfiedLinkError shared = new UnsatisfiedLinkError("shared");
    doThrow(shared).when(flutterJNI).loadFlutterLibraryWithSystemLinker();
    doThrow(shared).when(flutterJNI).loadFlutterLibraryFromPath(anyString());

    UnsatisfiedLinkError actual =
        assertThrows(UnsatisfiedLinkError.class, () -> flutterJNI.loadLibrary(context));

    assertSame(shared, actual);
    assertEquals(0, actual.getSuppressed().length);
  }

  static class FlutterJNITester extends FlutterJNI {
    FlutterJNITester(boolean attached) {
      this.isAttached = attached;
    }

    final boolean isAttached;
    boolean semanticsEnabled = false;
    int flags = 0;

    @Override
    public boolean isAttached() {
      return isAttached;
    }

    @Override
    public void setSemanticsEnabledInNative(boolean enabled) {
      semanticsEnabled = enabled;
    }

    @Override
    public void setAccessibilityFeaturesInNative(int flags) {
      this.flags = flags;
    }
  }
}
