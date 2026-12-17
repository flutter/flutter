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
import androidx.annotation.RestrictTo;
import androidx.annotation.UiThread;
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

  // Android has no public constants for this path format. Bionic loads uncompressed, page-aligned
  // "<apk>!/<entry>" directly from the APK (see kZipFileSeparator in
  // bionic/linker/linker_utils.cpp), and APKs put native libs under lib/<abi>/.
  private static final String APK_LIB_DIR_SUFFIX = "!/lib/";

  // PackageInstaller names installed splits "split_<name>.apk", and bundletool/Play names ABI
  // splits "config.<abi>" with '_' instead of '-'. This is only used to try the ABI split first;
  // other splits are still added after sourceDir.
  private static final String ABI_SPLIT_FILE_PREFIX = "split_config.";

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
  @NonNull private List<String> aotSharedLibraryPaths = Collections.emptyList();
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
      // Below API 33, Android's INSTALL_DONT_KILL_APP can install a new version without killing the
      // process (CVE-2022-20005). Read before loading flutterApplicationInfo so it cannot be newer
      // than that snapshot; see the matching read in ensureInitializationComplete.
      if (Build.VERSION.SDK_INT < API_LEVELS.API_33) {
        initialVersionCode = getVersionCode(appContext);
      }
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

      // Do not replace this with getPackageInfo(..., GET_META_DATA).applicationInfo to save a call:
      // in AOSP only getApplicationInfo runs maybeAdjustApplicationInfo, which adjusts
      // nativeLibraryDir for multiArch secondary-ABI processes.
      ApplicationInfo applicationInfo =
          applicationContext
              .getPackageManager()
              .getApplicationInfo(
                  applicationContext.getPackageName(), PackageManager.GET_META_DATA);
      // Below API 33, Android's INSTALL_DONT_KILL_APP can update the app without killing it
      // (CVE-2022-20005). Read after getApplicationInfo so it is at least as new as
      // applicationInfo; compared with initialVersionCode to skip fallbacks if the version changed.
      @Nullable
      Long freshVersionCode =
          Build.VERSION.SDK_INT < API_LEVELS.API_33 ? getVersionCode(applicationContext) : null;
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
      if (!isAotMode()) {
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
      List<String> initialAotPaths =
          isAotMode() ? extractAotSharedLibraryPaths(shellArgs) : Collections.emptyList();

      flutterJNI.init(
          applicationContext,
          shellArgs.toArray(new String[0]),
          kernelPath,
          result.appStoragePath,
          result.engineCachesPath,
          initTimeMillis,
          Build.VERSION.SDK_INT);

      aotSharedLibraryPaths = initialAotPaths;
      initialized = true;
    } catch (Exception e) {
      Log.e(TAG, "Flutter initialization failed.", e);
      throw new RuntimeException(e);
    }
  }

  /**
   * Returns the package's current version code, or null if it cannot be read from {@link
   * PackageManager}.
   */
  @Nullable
  @VisibleForTesting
  @SuppressWarnings("deprecation")
  static Long getVersionCode(@NonNull Context context) {
    try {
      PackageManager packageManager = context.getPackageManager();
      String packageName = context.getPackageName();
      if (packageManager == null || packageName == null) {
        return null;
      }
      PackageInfo packageInfo =
          Build.VERSION.SDK_INT >= API_LEVELS.API_33
              ? packageManager.getPackageInfo(packageName, PackageManager.PackageInfoFlags.of(0))
              : packageManager.getPackageInfo(packageName, 0);
      if (packageInfo == null) {
        return null;
      }
      // Inline rather than calling ResourceExtractor.getVersionCode to avoid triggering
      // ResourceExtractor's static initializer on the main thread in release builds.
      return Build.VERSION.SDK_INT >= API_LEVELS.API_28
          ? packageInfo.getLongVersionCode()
          : packageInfo.versionCode;
    } catch (PackageManager.NameNotFoundException | RuntimeException e) {
      // Fail closed so a PackageManager error cannot leave startInitialization half-done with
      // settings already set.
      return null;
    }
  }

  /** Returns whether this build loads Dart code from an AOT shared library. */
  @VisibleForTesting
  boolean isAotMode() {
    return !BuildConfig.DEBUG && !BuildConfig.JIT_RELEASE;
  }

  /**
   * Returns whether fresh fallback AOT library paths can be appended safely.
   *
   * <p>Always returns true on API 33+. Android 13 is the first release where every device has the
   * CVE-2022-20005 fix (it was also backported to Android 10-12L in the 2022-05 security patch),
   * which drops {@code INSTALL_DONT_KILL_APP} on full installs and when replacing or removing
   * existing APKs, and additive split installs must keep the same version code. On API 24-32,
   * returns true only if the version code was read in both {@link #startInitialization} and {@link
   * #ensureInitializationComplete} and matches.
   */
  @VisibleForTesting
  boolean shouldAllowFreshAotFallbacks(@Nullable Long freshVersionCode) {
    if (Build.VERSION.SDK_INT >= API_LEVELS.API_33) {
      return true;
    }
    return initialVersionCode != null && initialVersionCode.equals(freshVersionCode);
  }

  /**
   * Appends default {@code --aot-shared-library-name} arguments to {@code shellArgs}.
   *
   * <p>Adds the configured library name and, when non-empty, the cached {@code nativeLibraryDir}
   * path, after any override already added from the manifest or command line. When {@code
   * allowFreshFallbacks} is true and the name is a plain filename, also appends the updated {@code
   * nativeLibraryDir} (if it changed) and {@code <apk>!/lib/<abi>/<lib>} paths so the engine can
   * still find the library after an {@code INSTALL_DONT_KILL_APP} split install deletes the old
   * install dir. For each ABI, tries {@code split_config.<abi>.apk} (with {@code '-'} replaced by
   * {@code '_'}), then {@code sourceDir}, then other splits.
   */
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
    // See https://github.com/flutter/flutter/issues/35838.
    String cachedNativeLibDir = flutterApplicationInfo.nativeLibraryDir;
    if (cachedNativeLibDir != null && !cachedNativeLibDir.isEmpty()) {
      shellArgs.add(argPrefix + cachedNativeLibDir + File.separator + libraryName);
    }

    // After a same-version INSTALL_DONT_KILL_APP split install removes the old install dir, the
    // linker namespace can still point at it while PackageManager has the new paths. The engine
    // stops at the first candidate with the snapshot symbols, so these are unused on normal
    // launches.
    if (!allowFreshFallbacks || !isPlainFileName(libraryName)) {
      return;
    }

    List<String> freshPaths = new ArrayList<>();
    addFreshAotLibraryFallbackPaths(applicationInfo, libraryName, cachedNativeLibDir, freshPaths);
    for (String path : freshPaths) {
      shellArgs.add(argPrefix + path);
    }
  }

  /**
   * Appends fresh {@code nativeLibraryDir} and {@code <apk>!/lib/<abi>/<lib>} fallback paths for
   * {@code libraryName} to {@code paths}.
   */
  private void addFreshAotLibraryFallbackPaths(
      @NonNull ApplicationInfo applicationInfo,
      @NonNull String libraryName,
      @Nullable String excludedNativeLibDir,
      @NonNull List<String> paths) {
    String freshNativeLibDir = applicationInfo.nativeLibraryDir;
    if (freshNativeLibDir != null
        && !freshNativeLibDir.isEmpty()
        && !freshNativeLibDir.equals(excludedNativeLibDir)) {
      paths.add(freshNativeLibDir + File.separator + libraryName);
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
    for (String abi : getDeviceAbisForProcessBitness()) {
      if (abi == null || abi.isEmpty()) {
        continue;
      }
      String suffix = APK_LIB_DIR_SUFFIX + abi + "/" + libraryName;
      String expectedAbiSplitName = ABI_SPLIT_FILE_PREFIX + abi.replace('-', '_') + ".apk";
      List<String> otherSplits = new ArrayList<>();
      for (String splitPath : splitPaths) {
        if (expectedAbiSplitName.equals(new File(splitPath).getName())) {
          paths.add(splitPath + suffix);
        } else {
          otherSplits.add(splitPath);
        }
      }
      if (sourceDir != null) {
        paths.add(sourceDir + suffix);
      }
      for (String splitPath : otherSplits) {
        paths.add(splitPath + suffix);
      }
    }
  }

  /**
   * Returns the AOT shared library paths passed to the native engine during {@link
   * #ensureInitializationComplete}.
   *
   * <p>Internal embedding helper; do not call from application code.
   *
   * @return immutable list of AOT shared library paths configured during initialization.
   */
  @RestrictTo(RestrictTo.Scope.LIBRARY_GROUP)
  @NonNull
  public List<String> getAotSharedLibraryPaths() {
    return aotSharedLibraryPaths;
  }

  /**
   * Queries {@link PackageManager} for updated AOT shared library fallback paths when at least one
   * candidate differs from the paths passed during {@link #ensureInitializationComplete}.
   *
   * <p>Internal embedding helper; do not call from application code. Covers hosts (such as
   * pre-initialized {@code FlutterEngineGroup} instances) where an {@code INSTALL_DONT_KILL_APP}
   * split install moves the APK directory after {@link #ensureInitializationComplete} ran and
   * before the first Dart VM launch.
   *
   * @param applicationContext context used to query updated package paths.
   * @return deduplicated fresh candidate paths if any candidate differs from the initial paths, or
   *     an empty list otherwise.
   */
  @RestrictTo(RestrictTo.Scope.LIBRARY_GROUP)
  @UiThread
  @NonNull
  public List<String> getFreshAotSharedLibraryPaths(@NonNull Context applicationContext) {
    if (Looper.myLooper() != Looper.getMainLooper()) {
      throw new IllegalStateException(
          "getFreshAotSharedLibraryPaths must be called on the main thread");
    }
    if (!initialized || !isAotMode() || flutterApplicationInfo == null) {
      return Collections.emptyList();
    }
    String libraryName = flutterApplicationInfo.aotSharedLibraryName;
    if (!isPlainFileName(libraryName)) {
      return Collections.emptyList();
    }
    Context appContext = applicationContext.getApplicationContext();
    if (appContext == null) {
      appContext = applicationContext;
    }
    ApplicationInfo applicationInfo = getFreshApplicationInfo(appContext);
    if (applicationInfo == null) {
      return Collections.emptyList();
    }
    // Below API 33, read the version code after getApplicationInfo so freshVersionCode is at least
    // as new as applicationInfo; fail closed if the version code changed or cannot be read.
    @Nullable
    Long freshVersionCode =
        Build.VERSION.SDK_INT < API_LEVELS.API_33 ? getVersionCode(appContext) : null;
    if (!shouldAllowFreshAotFallbacks(freshVersionCode)) {
      return Collections.emptyList();
    }

    List<String> freshCandidates = new ArrayList<>();
    addFreshAotLibraryFallbackPaths(
        applicationInfo, libraryName, /* excludedNativeLibDir= */ null, freshCandidates);
    if (freshCandidates.isEmpty()) {
      return Collections.emptyList();
    }

    Set<String> existingPaths = new HashSet<>(aotSharedLibraryPaths);
    boolean hasNewPath = false;
    for (String candidate : freshCandidates) {
      if (!existingPaths.contains(candidate)) {
        hasNewPath = true;
        break;
      }
    }
    if (!hasNewPath) {
      return Collections.emptyList();
    }

    return Collections.unmodifiableList(new ArrayList<>(new LinkedHashSet<>(freshCandidates)));
  }

  @Nullable
  @SuppressWarnings("deprecation")
  private static ApplicationInfo getFreshApplicationInfo(@NonNull Context context) {
    try {
      PackageManager packageManager = context.getPackageManager();
      String packageName = context.getPackageName();
      if (packageManager == null || packageName == null) {
        return null;
      }
      // Use getApplicationInfo rather than getPackageInfo(...).applicationInfo: in AOSP only
      // getApplicationInfo runs maybeAdjustApplicationInfo, which adjusts nativeLibraryDir for
      // multiArch secondary-ABI processes.
      return Build.VERSION.SDK_INT >= API_LEVELS.API_33
          ? packageManager.getApplicationInfo(
              packageName, PackageManager.ApplicationInfoFlags.of(0))
          : packageManager.getApplicationInfo(packageName, 0);
    } catch (PackageManager.NameNotFoundException | RuntimeException e) {
      return null;
    }
  }

  @NonNull
  private static List<String> extractAotSharedLibraryPaths(@NonNull List<String> shellArgs) {
    String prefix = FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME.engineArgument;
    List<String> paths = new ArrayList<>();
    for (String arg : shellArgs) {
      if (arg.startsWith(prefix)) {
        String path = arg.substring(prefix.length());
        if (!path.isEmpty()) {
          paths.add(path);
        }
      }
    }
    return Collections.unmodifiableList(paths);
  }

  // AOTSharedLibraryName can be set in the manifest to a full path (handled earlier by
  // getSafeAotSharedLibraryName). Only append fresh dir/APK fallbacks for a plain filename like
  // "libapp.so", not a path or empty/dot segment.
  private static boolean isPlainFileName(@Nullable String libraryName) {
    return libraryName != null
        && !libraryName.isEmpty()
        && !libraryName.equals(".")
        && !libraryName.equals("..")
        && !libraryName.contains("/");
  }

  /**
   * Returns the device's supported ABIs for the current process's bitness, in preference order.
   * This comes from {@link Build} rather than the ABIs Flutter supports or bundles in the APK,
   * since {@code ApplicationInfo.primaryCpuAbi} is hidden.
   */
  @NonNull
  @VisibleForTesting
  String[] getDeviceAbisForProcessBitness() {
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
