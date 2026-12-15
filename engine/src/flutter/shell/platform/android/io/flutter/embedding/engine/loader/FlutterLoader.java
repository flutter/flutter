// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine.loader;

import static io.flutter.Build.API_LEVELS;

import android.app.ActivityManager;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.res.AssetManager;
import android.hardware.display.DisplayManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Process;
import android.os.SystemClock;
import android.util.DisplayMetrics;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.VisibleForTesting;
import io.flutter.BuildConfig;
import io.flutter.FlutterInjector;
import io.flutter.Log;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.flags.FlutterEngineFlags;
import io.flutter.util.HandlerCompat;
import io.flutter.util.PathUtils;
import io.flutter.util.TraceSection;
import io.flutter.view.VsyncWaiter;
import java.io.File;
import java.io.IOException;
import java.util.*;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Future;
import org.json.JSONArray;
import org.json.JSONException;

/** Finds Flutter resources in an application APK and also loads Flutter's native library. */
public class FlutterLoader {
  private static final String TAG = "FlutterLoader";

  // Flags to only be set internally by default. Match values in flutter::switches.
  private static final String SNAPSHOT_ASSET_PATH_KEY = "snapshot-asset-path";
  private static final String AOT_VMSERVICE_SHARED_LIBRARY_NAME =
      "aot-vmservice-shared-library-name";

  // Resource names used for components of the precompiled snapshot.
  private static final String DEFAULT_LIBRARY = "libflutter.so";
  private static final String DEFAULT_KERNEL_BLOB = "kernel_blob.bin";
  private static final String VMSERVICE_SNAPSHOT_LIBRARY = "libvmservice_snapshot.so";
  private static final String VMSERVICE_SNAPSHOT_KERNEL = "vmservice_snapshot.dill";

  // The manifest metadata key for engine flags specified via the command line
  // that are injected into the application merged manifest to be loaded here in the
  // Flutter Android embedding.
  //
  // The key is set in the custom Gradle task found in
  // packages/flutter_tools/gradle/src/main/kotlin/tasks/GenerateEngineFlagsManifestTask.kt.
  // The command line flags set there are later loaded by ensureInitializationComplete.
  private static final String ANDROID_ENGINE_SHELL_ARGS_KEY =
      "io.flutter.app.androidEngineShellArgs";

  /**
   * Reads the {@code io.flutter.app.androidEngineShellArgs} metadata from the application manifest
   * and parses it into a List of Strings.
   *
   * @param applicationMetaData The application's metadata bundle.
   * @return A List of shell arguments if present and valid, otherwise null.
   */
  @Nullable
  public static List<String> getManifestEngineShellArgs(@Nullable Bundle applicationMetaData) {
    if (applicationMetaData == null) {
      return null;
    }
    String androidEngineShellArgsValue =
        applicationMetaData.getString(ANDROID_ENGINE_SHELL_ARGS_KEY);
    if (androidEngineShellArgsValue != null && !androidEngineShellArgsValue.isEmpty()) {
      try {
        JSONArray shellArgsJson = new JSONArray(androidEngineShellArgsValue);
        List<String> parsedArgs = new ArrayList<>();
        for (int i = 0; i < shellArgsJson.length(); i++) {
          parsedArgs.add(shellArgsJson.getString(i));
        }
        return parsedArgs;
      } catch (JSONException e) {
        Log.e(
            TAG,
            "Exception parsing shell arguments "
                + androidEngineShellArgsValue
                + " from manifest: "
                + e);
      }
    }
    return null;
  }

  private static FlutterLoader instance;

  private boolean enableSoftwareRendering = false;

  /**
   * Creates a {@code FlutterLoader} that uses a default constructed {@link FlutterJNI} and {@link
   * ExecutorService}.
   */
  public FlutterLoader() {
    this(FlutterInjector.instance().getFlutterJNIFactory().provideFlutterJNI());
  }

  /**
   * Creates a {@code FlutterLoader} that uses a default constructed {@link ExecutorService}.
   *
   * @param flutterJNI The {@link FlutterJNI} instance to use for loading the libflutter.so C++
   *     library, setting up the font manager, and calling into C++ initialization.
   */
  public FlutterLoader(@NonNull FlutterJNI flutterJNI) {
    this(flutterJNI, FlutterInjector.instance().executorService());
  }

  /**
   * Creates a {@code FlutterLoader} with the specified {@link FlutterJNI}.
   *
   * @param flutterJNI The {@link FlutterJNI} instance to use for loading the libflutter.so C++
   *     library, setting up the font manager, and calling into C++ initialization.
   * @param executorService The {@link ExecutorService} to use when creating new threads.
   */
  public FlutterLoader(@NonNull FlutterJNI flutterJNI, @NonNull ExecutorService executorService) {
    this.flutterJNI = flutterJNI;
    this.executorService = executorService;
  }

  @VisibleForTesting boolean initialized = false;
  @Nullable private Settings settings;
  private long initStartTimestampMillis;
  private FlutterApplicationInfo flutterApplicationInfo;
  @Nullable private Long initialVersionCode;
  private FlutterJNI flutterJNI;
  private ExecutorService executorService;

  private static class InitResult {
    final String appStoragePath;
    final String engineCachesPath;
    final String dataDirPath;

    private InitResult(String appStoragePath, String engineCachesPath, String dataDirPath) {
      this.appStoragePath = appStoragePath;
      this.engineCachesPath = engineCachesPath;
      this.dataDirPath = dataDirPath;
    }
  }

  @Nullable Future<InitResult> initResultFuture;

  /**
   * Starts initialization of the native system.
   *
   * @param applicationContext The Android application context.
   */
  public void startInitialization(@NonNull Context applicationContext) {
    startInitialization(applicationContext, new Settings());
  }

  /**
   * Starts initialization of the native system.
   *
   * <p>This loads the Flutter engine's native library to enable subsequent JNI calls. This also
   * starts locating and unpacking Dart resources packaged in the app's APK.
   *
   * <p>Calling this method multiple times has no effect.
   *
   * @param applicationContext The Android application context.
   * @param settings Configuration settings.
   */
  public void startInitialization(@NonNull Context applicationContext, @NonNull Settings settings) {
    // Do not run startInitialization more than once.
    if (this.settings != null) {
      return;
    }
    if (Looper.myLooper() != Looper.getMainLooper()) {
      throw new IllegalStateException("startInitialization must be called on the main thread");
    }

    try (TraceSection e = TraceSection.scoped("FlutterLoader#startInitialization")) {
      // Ensure that the context is actually the application context.
      final Context appContext = applicationContext.getApplicationContext();

      this.settings = settings;

      initStartTimestampMillis = SystemClock.uptimeMillis();
      // Read before ApplicationInfoLoader.load so initialVersionCode <= appInfo_start if a
      // concurrent --dont-kill update runs on API 24-32.
      initialVersionCode = getVersionCodeBeforeApi33(appContext);
      flutterApplicationInfo = ApplicationInfoLoader.load(appContext);

      final DisplayManager dm =
          (DisplayManager) appContext.getSystemService(Context.DISPLAY_SERVICE);
      VsyncWaiter waiter = VsyncWaiter.getInstance(dm, flutterJNI);
      waiter.init();

      // Use a background thread for initialization tasks that require disk access.
      Callable<InitResult> initTask =
          new Callable<InitResult>() {
            @Override
            public InitResult call() {
              try (TraceSection e = TraceSection.scoped("FlutterLoader initTask")) {
                ResourceExtractor resourceExtractor = initResources(appContext);

                try {
                  flutterJNI.loadLibrary(appContext);
                } catch (UnsatisfiedLinkError unsatisfiedLinkError) {
                  String couldntFindVersion = "couldn't find \"libflutter.so\"";
                  String notFoundVersion = "dlopen failed: library \"libflutter.so\" not found";

                  if (unsatisfiedLinkError.toString().contains(couldntFindVersion)
                      || unsatisfiedLinkError.toString().contains(notFoundVersion)) {
                    // To gather more information for
                    // https://github.com/flutter/flutter/issues/144291,
                    // log the contents of the native libraries directory as well as the
                    // cpu architecture.

                    String cpuArch = System.getProperty("os.arch");
                    File nativeLibsDir = getFileFromPath(flutterApplicationInfo.nativeLibraryDir);
                    String[] nativeLibsContents = nativeLibsDir.list();

                    // To gather more information for
                    // https://github.com/flutter/flutter/issues/151638,
                    // log the contents of the split libraries directory as well.

                    List<String> splitAndSourceDirs = new ArrayList<>();
                    // Get supported ABI and prepare path suffix for lib directories
                    String[] abis = Build.SUPPORTED_ABIS;
                    for (String abi : abis) {
                      String libPathSuffix = "!" + File.separator + "lib" + File.separator + abi;

                      // Get split APK lib paths
                      String[] splitSourceDirs = appContext.getApplicationInfo().splitSourceDirs;
                      List<String> splitLibPaths = new ArrayList<>();
                      if (splitSourceDirs != null) {
                        for (String splitSourceDir : splitSourceDirs) {
                          splitLibPaths.add(splitSourceDir + libPathSuffix);
                        }
                        splitAndSourceDirs.addAll(splitLibPaths);
                      }

                      String baseApkPath = appContext.getApplicationInfo().sourceDir;
                      if (baseApkPath != null && !baseApkPath.isEmpty()) {
                        String baseApkLibDir = baseApkPath + libPathSuffix;
                        splitAndSourceDirs.add(baseApkLibDir);
                      }
                    }

                    throw new UnsupportedOperationException(
                        "Could not load libflutter.so this is possibly because the application"
                            + " is running on an architecture that Flutter Android does not support (e.g. x86)"
                            + " see https://docs.flutter.dev/deployment/android#what-are-the-supported-target-architectures"
                            + " for more detail.\n"
                            + "App is using cpu architecture: "
                            + cpuArch
                            + ", and the native libraries directory (with path "
                            + nativeLibsDir.getAbsolutePath()
                            + ") "
                            + (nativeLibsDir.exists()
                                ? "contains the following files: "
                                    + Arrays.toString(nativeLibsContents)
                                : "does not exist")
                            + (splitAndSourceDirs.isEmpty()
                                ? ""
                                : ", and the split and source libraries directory (with path(s) "
                                    + splitAndSourceDirs
                                    + ")")
                            + ".",
                        unsatisfiedLinkError);
                  }

                  throw unsatisfiedLinkError;
                }

                flutterJNI.updateRefreshRate();

                // Prefetch the default font manager as soon as possible on a background thread.
                // It helps to reduce time cost of engine setup that blocks the platform thread.
                executorService.execute(() -> flutterJNI.prefetchDefaultFontManager());

                if (resourceExtractor != null) {
                  resourceExtractor.waitForCompletion();
                }

                return new InitResult(
                    PathUtils.getFilesDir(appContext),
                    PathUtils.getCacheDirectory(appContext),
                    PathUtils.getDataDirectory(appContext));
              }
            }
          };
      initResultFuture = executorService.submit(initTask);
    }
  }

  /**
   * Blocks until initialization of the native system has completed.
   *
   * <p>Calling this method multiple times has no effect.
   *
   * @param applicationContext The Android application context.
   * @param args Flags sent to the Flutter runtime.
   */
  public void ensureInitializationComplete(
      @NonNull Context applicationContext, @Nullable String[] args) {
    ensureInitializationComplete(applicationContext, args, BuildConfig.RELEASE);
  }

  /**
   * Blocks until initialization of the native system has completed.
   *
   * <p>Calling this method multiple times has no effect.
   *
   * @param applicationContext The Android application context.
   * @param args Flags sent to the Flutter runtime.
   * @param isRelease Whether or not the Flutter component is running in release mode.
   */
  @VisibleForTesting
  void ensureInitializationComplete(
      @NonNull Context applicationContext, @Nullable String[] args, @NonNull boolean isRelease) {
    if (initialized) {
      return;
    }
    if (Looper.myLooper() != Looper.getMainLooper()) {
      throw new IllegalStateException(
          "ensureInitializationComplete must be called on the main thread");
    }
    if (settings == null) {
      throw new IllegalStateException(
          "ensureInitializationComplete must be called after startInitialization");
    }

    try (TraceSection e = TraceSection.scoped("FlutterLoader#ensureInitializationComplete")) {
      InitResult result = initResultFuture.get();

      List<String> shellArgs = new ArrayList<>();

      // Add engine flags for which defaults set internally take precedent.
      shellArgs.add("--icu-symbol-prefix=_binary_icudtl_dat");
      shellArgs.add(
          "--icu-native-lib-path="
              + flutterApplicationInfo.nativeLibraryDir
              + File.separator
              + DEFAULT_LIBRARY);

      // Add engine flags provided by metadata in the application manifest. These settings will take
      // precedent over any defaults set below, but will be overridden if additionally set by the
      // command line.
      ApplicationInfo applicationInfo =
          applicationContext
              .getPackageManager()
              .getApplicationInfo(
                  applicationContext.getPackageName(), PackageManager.GET_META_DATA);
      // Read after getApplicationInfo so appInfo_fresh <= freshVersionCode on API 24-32.
      @Nullable Long freshVersionCode = getVersionCodeBeforeApi33(applicationContext);
      Bundle applicationMetaData = applicationInfo.metaData;
      boolean oldGenHeapSizeSet = false;
      boolean isLeakVMSet = false;

      if (applicationMetaData != null) {
        for (FlutterEngineFlags.Flag flag : FlutterEngineFlags.ALL_FLAGS) {
          String metadataKey = flag.metadataKey;
          if (!applicationMetaData.containsKey(metadataKey)) {
            continue;
          }

          // Check if flag is valid:

          if (flag == FlutterEngineFlags.TEST_FLAG) {
            Log.w(
                TAG,
                "For testing purposes only: test flag specified in the manifest was loaded by the FlutterLoader.");
            continue;
          } else if (FlutterEngineFlags.isDisabled(flag)) {
            // Do not allow disabled flags.
            throw new IllegalArgumentException(
                metadataKey
                    + " is disabled and no longer allowed. Please remove this flag from your application manifest.");
          } else if (FlutterEngineFlags.getReplacementFlagIfDeprecated(flag) != null) {
            Log.w(
                TAG,
                "If you are trying to specify "
                    + metadataKey
                    + " in your application manifest, please make sure to use the new metadata key name: "
                    + FlutterEngineFlags.getReplacementFlagIfDeprecated(flag).metadataKey);
          } else if (!flag.allowedInRelease && isRelease) {
            // Manifest flag is not allowed in release builds.
            Log.e(
                TAG,
                "Flag with metadata key "
                    + metadataKey
                    + " is not allowed in release builds and will be ignored if specified in the application manifest or via the command line.");
            continue;
          }

          // Handle special cases for specific flags:

          if (flag == FlutterEngineFlags.OLD_GEN_HEAP_SIZE) {
            // Mark if old gen heap size is set to track whether or not to set default
            // internally.
            oldGenHeapSizeSet = true;
          } else if (flag == FlutterEngineFlags.LEAK_VM) {
            // Mark if leak VM is set to track whether or not to set default internally.
            isLeakVMSet = true;
          } else if (flag == FlutterEngineFlags.ENABLE_SOFTWARE_RENDERING) {
            // Enabling software rendering impacts platform views, so save this value
            // so that the PlatformViewsController can be properly configured.
            enableSoftwareRendering =
                applicationMetaData.getBoolean(
                    FlutterEngineFlags.ENABLE_SOFTWARE_RENDERING.metadataKey, false);
          } else if (flag == FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME
              || flag == FlutterEngineFlags.DEPRECATED_AOT_SHARED_LIBRARY_NAME) {
            // Perform security check for path containing application's compiled Dart
            // code and potentially user-provided compiled native code.
            String aotSharedLibraryPath = applicationMetaData.getString(metadataKey);
            if (aotSharedLibraryPath == null) {
              Log.e(
                  TAG,
                  "Flag "
                      + metadataKey
                      + " was specified with an empty path. Please specify a path to the desired AOT shared library.");
            } else {
              maybeAddAotSharedLibraryNameArg(applicationContext, aotSharedLibraryPath, shellArgs);
            }
            continue;
          }

          // Add flag to shell args.
          String arg = flag.engineArgument;

          // Handle case where flag takes a value.
          if (flag.hasCommandLineValue()) {
            Object valueObj = applicationMetaData.get(metadataKey);
            String value = valueObj != null ? valueObj.toString() : null;
            if (value == null) {
              Log.e(
                  TAG,
                  "Flag with metadata key "
                      + metadataKey
                      + " requires a value, but no value was found. Please specify a value.");
              continue;
            }
            shellArgs.add(arg + value);
            continue;
          }

          // Check if a boolean value is specified and if so, use it to determine if the
          // flags should be added. If the value is missing or unparseable, default to
          // false (disabled) to ensure flags are only enabled when explicitly requested.
          if (applicationMetaData.getBoolean(metadataKey, false)) {
            shellArgs.add(arg);
          }
        }

        // Add engine flags specified by the command line that have been injected into
        // the manifest. These settings will take precedent over any flag configurations
        // specified by appplication manifest metadata.
        if (isRelease) {
          List<String> parsedArgs = getManifestEngineShellArgs(applicationMetaData);
          if (parsedArgs != null) {
            for (String arg : parsedArgs) {
              FlutterEngineFlags.Flag flag = FlutterEngineFlags.getFlagByEngineArgument(arg);
              if (flag == null) {
                // TODO(camsim99): Reject unknown flags specified on the command line:
                // https://github.com/flutter/flutter/issues/182557.
                shellArgs.add(arg);
                continue;
              } else if (flag.equals(FlutterEngineFlags.TEST_FLAG)) {
                Log.w(
                    TAG,
                    "For testing purposes only: test flag specified on the command line was loaded by the FlutterLoader.");
                continue;
              } else if (!flag.allowedInRelease) {
                Log.e(
                    TAG, "Flag " + arg + " is not allowed in release builds and will be ignored.");
                continue;
              } else if (flag.equals(FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME)
                  || flag.equals(FlutterEngineFlags.DEPRECATED_AOT_SHARED_LIBRARY_NAME)) {
                // Perform security check for path containing application's compiled Dart
                // code and potentially user-provided compiled native code.
                String aotSharedLibraryPath = arg.substring(flag.engineArgument.length());
                maybeAddAotSharedLibraryNameArg(
                    applicationContext, aotSharedLibraryPath, shellArgs);
                continue;
              }

              shellArgs.add(arg);
            }
          }
        }
      }

      // Add any remaining engine flags provided by the command line. These settings will take
      // precedent over any flag settings specified by application manifest
      // metadata and any defaults set below.
      if (args != null) {
        for (String arg : args) {
          FlutterEngineFlags.Flag flag = FlutterEngineFlags.getFlagByEngineArgument(arg);
          if (flag == null) {
            // TODO(camsim99): Reject unknown flags specified on the command line:
            // https://github.com/flutter/flutter/issues/182557.
            shellArgs.add(arg);
            continue;
          } else if (flag.equals(FlutterEngineFlags.TEST_FLAG)) {
            Log.w(
                TAG,
                "For testing purposes only: test flag specified on the command line was loaded by the FlutterLoader.");
            continue;
          } else if (flag.equals(FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME)
              || flag.equals(FlutterEngineFlags.DEPRECATED_AOT_SHARED_LIBRARY_NAME)) {
            // Perform security check for path containing application's compiled Dart
            // code and potentially user-provided compiled native code.
            String aotSharedLibraryPath =
                arg.substring(FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME.engineArgument.length());
            maybeAddAotSharedLibraryNameArg(applicationContext, aotSharedLibraryPath, shellArgs);
            continue;
          } else if (!flag.allowedInRelease && isRelease) {
            // Flag is not allowed in release builds.
            Log.e(
                TAG,
                "Command line argument "
                    + arg
                    + " is not allowed in release builds and will be ignored if specified in the application manifest or via the command line.");
            continue;
          }

          shellArgs.add(arg);
        }
      }

      // Add engine flags set by default internally. Some of these settings can be overridden
      // by command line args or application manifest metadata.

      String kernelPath = null;
      if (BuildConfig.DEBUG || BuildConfig.JIT_RELEASE) {
        String snapshotAssetPath =
            result.dataDirPath + File.separator + flutterApplicationInfo.flutterAssetsDir;
        kernelPath = snapshotAssetPath + File.separator + DEFAULT_KERNEL_BLOB;
        shellArgs.add("--" + SNAPSHOT_ASSET_PATH_KEY + "=" + snapshotAssetPath);
        shellArgs.add(
            FlutterEngineFlags.VM_SNAPSHOT_DATA.engineArgument
                + flutterApplicationInfo.vmSnapshotData);
        shellArgs.add(
            FlutterEngineFlags.ISOLATE_SNAPSHOT_DATA.engineArgument
                + flutterApplicationInfo.isolateSnapshotData);
      } else {
        addDefaultAotSharedLibraryNameArgs(
            applicationInfo, shouldAllowFreshAotFallbacks(freshVersionCode), shellArgs);

        // In profile mode, provide a separate library containing a snapshot for
        // launching the Dart VM service isolate.
        if (BuildConfig.PROFILE) {
          shellArgs.add(
              "--" + AOT_VMSERVICE_SHARED_LIBRARY_NAME + "=" + VMSERVICE_SNAPSHOT_LIBRARY);
        }
      }

      shellArgs.add("--cache-dir-path=" + result.engineCachesPath);
      if (flutterApplicationInfo.domainNetworkPolicy != null) {
        shellArgs.add("--domain-network-policy=" + flutterApplicationInfo.domainNetworkPolicy);
      }
      if (settings.getLogTag() != null) {
        shellArgs.add("--log-tag=" + settings.getLogTag());
      }

      if (!oldGenHeapSizeSet) {
        // Default to half of total memory.
        ActivityManager activityManager =
            (ActivityManager) applicationContext.getSystemService(Context.ACTIVITY_SERVICE);
        ActivityManager.MemoryInfo memInfo = new ActivityManager.MemoryInfo();
        activityManager.getMemoryInfo(memInfo);
        int oldGenHeapSizeMegaBytes = (int) (memInfo.totalMem / 1e6 / 2);
        shellArgs.add(
            FlutterEngineFlags.OLD_GEN_HEAP_SIZE.engineArgument + oldGenHeapSizeMegaBytes);
      }

      DisplayMetrics displayMetrics = applicationContext.getResources().getDisplayMetrics();
      int screenWidth = displayMetrics.widthPixels;
      int screenHeight = displayMetrics.heightPixels;
      // This is the formula Android uses.
      // https://android.googlesource.com/platform/frameworks/base/+/39ae5bac216757bc201490f4c7b8c0f63006c6cd/libs/hwui/renderthread/CacheManager.cpp#45
      int resourceCacheMaxBytesThreshold = screenWidth * screenHeight * 12 * 4;
      shellArgs.add("--resource-cache-max-bytes-threshold=" + resourceCacheMaxBytesThreshold);

      shellArgs.add("--prefetched-default-font-manager");

      if (!isLeakVMSet) {
        shellArgs.add(FlutterEngineFlags.LEAK_VM.engineArgument + "true");
      }

      long initTimeMillis = SystemClock.uptimeMillis() - initStartTimestampMillis;

      flutterJNI.init(
          applicationContext,
          shellArgs.toArray(new String[0]),
          kernelPath,
          result.appStoragePath,
          result.engineCachesPath,
          initTimeMillis,
          Build.VERSION.SDK_INT);

      initialized = true;
    } catch (Exception e) {
      Log.e(TAG, "Flutter initialization failed.", e);
      throw new RuntimeException(e);
    }
  }

  @Nullable
  @VisibleForTesting
  @SuppressWarnings("deprecation")
  static Long getVersionCodeBeforeApi33(@NonNull Context context) {
    // Android 13+ blocks INSTALL_DONT_KILL_APP on full-app installs (CVE-2022-20005) and enforces
    // matching versionCode on inherit-existing split installs, so skip the lookup on API 33+.
    // Keep getApplicationInfo separate so AOSP's maybeAdjustApplicationInfo still adjusts
    // nativeLibraryDir for multiArch secondary-ABI processes.
    if (Build.VERSION.SDK_INT >= API_LEVELS.API_33) {
      return null;
    }
    try {
      PackageManager packageManager = context.getPackageManager();
      String packageName = context.getPackageName();
      if (packageManager == null || packageName == null) {
        return null;
      }
      PackageInfo packageInfo = packageManager.getPackageInfo(packageName, 0);
      if (packageInfo == null) {
        return null;
      }
      // Inline rather than calling ResourceExtractor.getVersionCode to avoid triggering
      // ResourceExtractor's static initializer on the main thread in release builds.
      return Build.VERSION.SDK_INT >= API_LEVELS.API_28
          ? packageInfo.getLongVersionCode()
          : packageInfo.versionCode;
    } catch (PackageManager.NameNotFoundException e) {
      return null;
    }
  }

  @VisibleForTesting
  boolean shouldAllowFreshAotFallbacks(@Nullable Long freshVersionCode) {
    if (Build.VERSION.SDK_INT >= API_LEVELS.API_33) {
      return true;
    }
    return initialVersionCode != null && initialVersionCode.equals(freshVersionCode);
  }

  @VisibleForTesting
  void addDefaultAotSharedLibraryNameArgs(
      @NonNull ApplicationInfo applicationInfo,
      boolean allowFreshFallbacks,
      @NonNull List<String> shellArgs) {
    String libraryName = flutterApplicationInfo.aotSharedLibraryName;
    String argPrefix = FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME.engineArgument;

    // Add default AOT shared library name arg. Note that if a different library
    // is set in the manifest, that value will take precedence and the default
    // libraries will be used as fallbacks in the order that they are added.
    shellArgs.add(argPrefix + libraryName);

    // Some devices cannot load the AOT shared library based on the library name
    // with no directory path. So, we provide a fully qualified path to the default library
    // as a workaround for devices where that fails.
    String cachedNativeLibDir = flutterApplicationInfo.nativeLibraryDir;
    if (cachedNativeLibDir != null && !cachedNativeLibDir.isEmpty()) {
      shellArgs.add(argPrefix + cachedNativeLibDir + File.separator + libraryName);
    }

    // After a same-version INSTALL_DONT_KILL_APP split install, once the previous install directory
    // is removed, the linker namespace can still reference the deleted path while PackageManager
    // reports the updated directory and APK paths. Append those as fallbacks; the engine stops at
    // the first candidate that resolves the snapshot symbols, so they are unused on normal
    // launches. Skip them if the version code changed between startInitialization and
    // ensureInitializationComplete (possible on non-Play --dont-kill updates on API 24-32) so we do
    // not load a mismatched version's AOT library.
    if (!allowFreshFallbacks || !isSimpleLibraryFileName(libraryName)) {
      return;
    }

    String freshNativeLibDir = applicationInfo.nativeLibraryDir;
    if (freshNativeLibDir != null
        && !freshNativeLibDir.isEmpty()
        && !freshNativeLibDir.equals(cachedNativeLibDir)) {
      shellArgs.add(argPrefix + freshNativeLibDir + File.separator + libraryName);
    }

    List<String> splitPaths = new ArrayList<>();
    if (applicationInfo.splitSourceDirs != null) {
      for (String splitSourceDir : applicationInfo.splitSourceDirs) {
        if (splitSourceDir != null && !splitSourceDir.isEmpty()) {
          splitPaths.add(splitSourceDir);
        }
      }
    }
    String sourceDir =
        applicationInfo.sourceDir != null && !applicationInfo.sourceDir.isEmpty()
            ? applicationInfo.sourceDir
            : null;
    if (splitPaths.isEmpty() && sourceDir == null) {
      return;
    }
    for (String abi : getSupportedAbis()) {
      if (abi == null || abi.isEmpty()) {
        continue;
      }
      String suffix = "!/lib/" + abi + "/" + libraryName;
      String expectedAbiSplitName = "split_config." + abi.replace('-', '_') + ".apk";
      List<String> otherSplits = new ArrayList<>();
      for (String splitPath : splitPaths) {
        if (expectedAbiSplitName.equals(new File(splitPath).getName())) {
          shellArgs.add(argPrefix + splitPath + suffix);
        } else {
          otherSplits.add(splitPath);
        }
      }
      if (sourceDir != null) {
        shellArgs.add(argPrefix + sourceDir + suffix);
      }
      for (String splitPath : otherSplits) {
        shellArgs.add(argPrefix + splitPath + suffix);
      }
    }
  }

  private static boolean isSimpleLibraryFileName(@Nullable String libraryName) {
    return libraryName != null
        && !libraryName.isEmpty()
        && !libraryName.equals(".")
        && !libraryName.equals("..")
        && libraryName.indexOf('/') == -1
        && libraryName.indexOf('\\') == -1
        && libraryName.indexOf('\0') == -1;
  }

  @NonNull
  @VisibleForTesting
  String[] getSupportedAbis() {
    String[] abis = Process.is64Bit() ? Build.SUPPORTED_64_BIT_ABIS : Build.SUPPORTED_32_BIT_ABIS;
    return abis != null ? abis : new String[0];
  }

  /**
   * Adds the AOT shared library name argument to the shell args if the provided path is safe.
   *
   * <p>If the path is safe, it will be added to the beginning of the arguments list of arguments.
   * The earlier specified path takes precedence over any later specified paths for the AOT shared
   * library name argument.
   */
  private void maybeAddAotSharedLibraryNameArg(
      @NonNull Context applicationContext,
      @NonNull String aotSharedLibraryPath,
      @NonNull List<String> shellArgs) {
    String safeAotSharedLibraryName = null;
    try {
      safeAotSharedLibraryName =
          getSafeAotSharedLibraryName(applicationContext, aotSharedLibraryPath);
    } catch (IOException exception) {
      Log.e(
          TAG,
          "Error while validating AOT shared library name flag: " + aotSharedLibraryPath,
          exception);
    }

    if (safeAotSharedLibraryName != null) {
      shellArgs.add(
          0, FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME.engineArgument + safeAotSharedLibraryName);
    } else {
      // If the library path is not safe, we will skip adding this argument.
      Log.e(
          TAG,
          "Skipping unsafe AOT shared library name flag: "
              + aotSharedLibraryPath
              + ". Please ensure that the library is vetted and placed in your application's internal storage.");
    }
  }

  /**
   * Returns whether software rendering is enabled.
   *
   * <p>{@link #ensureInitializationComplete} must be called first in order to retrieve this value.
   * Otherwise, this will return false.
   */
  public boolean getSofwareRenderingEnabledViaManifest() {
    return enableSoftwareRendering;
  }

  /**
   * Returns the canonical path to the AOT shared library that the engine will use to load the
   * application's Dart code if it lives within a path we consider safe, which is a path within the
   * application's internal storage. Otherwise, returns null.
   *
   * <p>If the library lives within the application's internal storage, this means that the
   * application developer either explicitly placed the library there or set the Android Gradle
   * Plugin jniLibs packaging option {@code useLegacyPackaging} to true; see
   * https://developer.android.com/build/releases/past-releases/agp-4-2-0-release-notes#compress-native-libs-dsl
   * for more information.
   */
  private String getSafeAotSharedLibraryName(
      @NonNull Context applicationContext, @NonNull String aotSharedLibraryPath)
      throws IOException {
    // Canocalize path for safety analysis.
    File aotSharedLibraryFile = getFileFromPath(aotSharedLibraryPath);

    String aotSharedLibraryPathCanonicalPath;
    try {
      aotSharedLibraryPathCanonicalPath = aotSharedLibraryFile.getCanonicalPath();
    } catch (IOException e) {
      Log.e(
          TAG,
          "External path "
              + aotSharedLibraryFile.getPath()
              + " is not a valid path. Please ensure this shared AOT library exists.");
      return null;
    }

    // Check if library lives within application's internal storage.
    File internalStorageDirectory = applicationContext.getApplicationContext().getFilesDir();
    String internalStorageDirectoryPathCanonicalPath = internalStorageDirectory.getCanonicalPath();
    boolean livesWithinInternalStorage =
        aotSharedLibraryPathCanonicalPath.startsWith(
            internalStorageDirectoryPathCanonicalPath + File.separator);
    boolean isSoFile = aotSharedLibraryPathCanonicalPath.endsWith(".so");

    if (livesWithinInternalStorage && isSoFile) {
      return aotSharedLibraryPathCanonicalPath;
    }
    // If the library does not live within the application's internal storage, we will not use it.
    Log.e(
        TAG,
        "External path "
            + aotSharedLibraryPathCanonicalPath
            + " rejected; not overriding aot-shared-library-name.");
    return null;
  }

  @VisibleForTesting
  File getFileFromPath(String path) {
    return new File(path);
  }

  /**
   * Same as {@link #ensureInitializationComplete(Context, String[])} but waiting on a background
   * thread, then invoking {@code callback} on the {@code callbackHandler}.
   */
  public void ensureInitializationCompleteAsync(
      @NonNull Context applicationContext,
      @Nullable String[] args,
      @NonNull Handler callbackHandler,
      @NonNull Runnable callback) {
    if (Looper.myLooper() != Looper.getMainLooper()) {
      throw new IllegalStateException(
          "ensureInitializationComplete must be called on the main thread");
    }
    if (settings == null) {
      throw new IllegalStateException(
          "ensureInitializationComplete must be called after startInitialization");
    }
    if (initialized) {
      callbackHandler.post(callback);
      return;
    }
    executorService.execute(
        () -> {
          InitResult result;
          try {
            result = initResultFuture.get();
          } catch (Exception e) {
            Log.e(TAG, "Flutter initialization failed.", e);
            throw new RuntimeException(e);
          }
          HandlerCompat.createAsyncHandler(Looper.getMainLooper())
              .post(
                  () -> {
                    ensureInitializationComplete(applicationContext.getApplicationContext(), args);
                    callbackHandler.post(callback);
                  });
        });
  }

  /** Returns whether the FlutterLoader has finished loading the native library. */
  public boolean initialized() {
    return initialized;
  }

  /** Extract assets out of the APK that need to be cached as uncompressed files on disk. */
  private ResourceExtractor initResources(@NonNull Context applicationContext) {
    ResourceExtractor resourceExtractor = null;
    if (BuildConfig.DEBUG || BuildConfig.JIT_RELEASE) {
      final String dataDirPath = PathUtils.getDataDirectory(applicationContext);
      final String packageName = applicationContext.getPackageName();
      final PackageManager packageManager = applicationContext.getPackageManager();
      final AssetManager assetManager = applicationContext.getResources().getAssets();
      resourceExtractor =
          new ResourceExtractor(dataDirPath, packageName, packageManager, assetManager);

      // In debug/JIT mode these assets will be written to disk and then
      // mapped into memory so they can be provided to the Dart VM.
      resourceExtractor
          .addResource(fullAssetPathFrom(flutterApplicationInfo.vmSnapshotData))
          .addResource(fullAssetPathFrom(flutterApplicationInfo.isolateSnapshotData))
          .addResource(fullAssetPathFrom(DEFAULT_KERNEL_BLOB))
          .addResource(fullAssetPathFrom(VMSERVICE_SNAPSHOT_KERNEL));

      resourceExtractor.start();
    }
    return resourceExtractor;
  }

  @NonNull
  public String findAppBundlePath() {
    return flutterApplicationInfo.flutterAssetsDir;
  }

  /**
   * Returns the file name for the given asset. The returned file name can be used to access the
   * asset in the APK through the {@link android.content.res.AssetManager} API.
   *
   * @param asset the name of the asset. The name can be hierarchical
   * @return the filename to be used with {@link android.content.res.AssetManager}
   */
  @NonNull
  public String getLookupKeyForAsset(@NonNull String asset) {
    return fullAssetPathFrom(asset);
  }

  /**
   * Returns the file name for the given asset which originates from the specified packageName. The
   * returned file name can be used to access the asset in the APK through the {@link
   * android.content.res.AssetManager} API.
   *
   * @param asset the name of the asset. The name can be hierarchical
   * @param packageName the name of the package from which the asset originates
   * @return the file name to be used with {@link android.content.res.AssetManager}
   */
  @NonNull
  public String getLookupKeyForAsset(@NonNull String asset, @NonNull String packageName) {
    return getLookupKeyForAsset("packages" + File.separator + packageName + File.separator + asset);
  }

  /** Returns the configuration on whether flutter engine should automatically register plugins. */
  @NonNull
  public boolean automaticallyRegisterPlugins() {
    return flutterApplicationInfo.automaticallyRegisterPlugins;
  }

  @NonNull
  private String fullAssetPathFrom(@NonNull String filePath) {
    return flutterApplicationInfo.flutterAssetsDir + File.separator + filePath;
  }

  public static class Settings {
    private String logTag;

    @Nullable
    public String getLogTag() {
      return logTag;
    }

    /**
     * Set the tag associated with Flutter app log messages.
     *
     * @param tag Log tag.
     */
    public void setLogTag(String tag) {
      logTag = tag;
    }
  }
}
