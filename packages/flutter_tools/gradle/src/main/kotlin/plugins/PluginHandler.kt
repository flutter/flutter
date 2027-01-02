// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package com.flutter.gradle.plugins

import com.android.build.api.dsl.ApplicationBuildType
import com.flutter.gradle.CompileSdkVersion
import com.flutter.gradle.FlutterExtension
import com.flutter.gradle.FlutterPluginUtils
import com.flutter.gradle.FlutterPluginUtils.addApiDependencies
import com.flutter.gradle.FlutterPluginUtils.buildModeFor
import com.flutter.gradle.FlutterPluginUtils.getAndroidExtension
import com.flutter.gradle.FlutterPluginUtils.getCompileSdkFromProject
import com.flutter.gradle.FlutterPluginUtils.supportsBuildMode
import com.flutter.gradle.NativePluginLoaderReflectionBridge
import org.gradle.api.Project
import org.jetbrains.kotlin.gradle.plugin.extraProperties
import java.io.File
import com.android.build.api.dsl.BuildType as DslBuildType

/**
 * Handles interactions with the flutter plugins (not Gradle plugins) used by the Flutter project,
 * such as retrieving them as a list and configuring them as Gradle dependencies of the main Gradle
 * project.
 */
class PluginHandler(
    val project: Project
) {
    private var pluginList: List<Map<String?, Any?>>? = null
    private var pluginDependencies: List<Map<String?, Any?>>? = null

    /**
     * Gets the list of plugins (as map) that support the Android platform.
     *
     * The map contains the following key - value pairs:
     *  `name` - the plugins name (String),
     *  `path` - it's path (String),
     *  `dependencies` - a list of its dependencies names (List<String>)
     *  `dev_dependency` - a boolean indicating whether the plugin is a dev dependency (Boolean)
     *  `native_build` - a boolean indicating whether the plugin has native code (Boolean)
     *
     * This format is defined in packages/flutter_tools/lib/src/flutter_plugins.dart, in the
     * _createPluginMapOfPlatform method.
     * See also [NativePluginLoader#getPlugins] in packages/flutter_tools/gradle/src/main/scripts/native_plugin_loader.gradle.kts
     */
    internal fun getPluginList(): List<Map<String?, Any?>> {
        if (pluginList == null) {
            pluginList =
                NativePluginLoaderReflectionBridge.getPlugins(
                    project.extraProperties,
                    FlutterPluginUtils.getFlutterSourceDirectory(project)
                )
        }
        return pluginList!!
    }

    internal fun configurePlugins(engineVersionValue: String) {
        val pluginList: List<Map<String?, Any?>> = getPluginList()
        pluginList.forEach { plugin: Map<String?, Any?> ->
            configurePluginProject(
                project,
                plugin,
                engineVersionValue
            )
        }
        pluginList.forEach { plugin: Map<String?, Any?> ->
            configurePluginDependencies(project, plugin)
        }
    }

    /**
     * Gets the list of plugins (as map) that support the Android platform and are dependencies of the
     * Android project excluding dev dependencies.
     *
     * The map value contains either the plugins `name` (String),
     * its `path` (String), or its `dependencies` (List<String>).
     * See [NativePluginLoader#getPlugins] in packages/flutter_tools/gradle/src/main/scripts/native_plugin_loader.gradle.kts
     */
    internal fun getPluginListWithoutDevDependencies(): List<Map<String?, Any?>> =
        getPluginList().filter { pluginObject -> pluginObject["dev_dependency"] == false }

    companion object {
        /**
         * Flutter Docs Website URLs for help messages.
         */
        private const val WEBSITE_DEPLOYMENT_ANDROID_BUILD_CONFIG = "https://flutter.dev/to/review-gradle-config"

        /**
         * Where users report Flutter bugs that they cannot fix in their own project.
         */
        private const val FLUTTER_NEW_ISSUE_URL = "https://github.com/flutter/flutter/issues/new/choose"

        /**
         * Performs configuration related to the plugin's Gradle [Project], including
         * 1. Adding the plugin itself as a dependency to the main project.
         * 2. Adding the main project's build types to the plugin's build types.
         * 3. Adding a dependency on the Flutter embedding to the plugin.
         *
         * Should only be called on plugins that support the Android platform.
         */
        private fun configurePluginProject(
            project: Project,
            pluginObject: Map<String?, Any?>,
            engineVersion: String
        ) {
            val pluginName =
                requireNotNull(pluginObject["name"] as? String) { "Plugin name must be a string for plugin object: $pluginObject" }
            val pluginProject: Project = project.rootProject.findProject(":$pluginName") ?: return

            // Apply the "flutter" Gradle extension to plugins so that they can use it's vended
            // compile/target/min sdk values.
            pluginProject.extensions.create("flutter", FlutterExtension::class.java)

            // Add plugin dependency to the app project. We only want to add dependency
            // for dev dependencies in non-release builds.
            project.afterEvaluate {
                getAndroidExtension(project).buildTypes.forEach { buildType ->
                    if (!(pluginObject["dev_dependency"] as Boolean) || buildType.name != "release") {
                        project.dependencies.add("${buildType.name}Api", pluginProject)
                    }
                }
            }

            // Wait until the Android plugin loaded.
            pluginProject.afterEvaluate {
                // Checks if there is a mismatch between the plugin compileSdkVersion and the project compileSdkVersion.
                val projectCompileSdkVersion: CompileSdkVersion = getCompileSdkFromProject(project)
                val pluginCompileSdkVersion: CompileSdkVersion = getCompileSdkFromProject(pluginProject)
                if (pluginCompileSdkVersion.isHigherThan(projectCompileSdkVersion)) {
                    project.logger.quiet(
                        "Warning: The plugin $pluginName requires Android SDK version $pluginCompileSdkVersion or higher."
                    )
                    project.logger.quiet(
                        "For more information about build configuration, see ${WEBSITE_DEPLOYMENT_ANDROID_BUILD_CONFIG}."
                    )
                }

                copyAppBuildTypesToPlugin(project, pluginProject)
                relocatePluginCmakeStagingDirectory(project, pluginProject)

                getAndroidExtension(project).buildTypes.forEach { buildType ->
                    addEmbeddingDependencyToPlugin(project, pluginProject, buildType, engineVersion)
                }
            }
        }

        private fun copyAppBuildTypesToPlugin(
            project: Project,
            pluginProject: Project
        ) {
            if (!pluginProject.hasProperty("android")) {
                return
            }

            // Give the plugin project every build type that the app project has, so that the
            // plugin's variants resolve. Build types that the plugin already defines are left
            // alone. Plugins are always Android libraries: an app cannot depend on a module
            // that applies com.android.application.
            val pluginProjectBuildTypes = getAndroidExtension(pluginProject).buildTypes
            getAndroidExtension(project).buildTypes.forEach { appBuildType ->
                if (pluginProjectBuildTypes.findByName(appBuildType.name) == null) {
                    pluginProjectBuildTypes.create(appBuildType.name) {
                        copyLibraryBuildTypeProperties(project, pluginProject, appBuildType, this)
                    }
                }
            }
        }

        /**
         * Moves the plugin's CMake build staging directory out of the plugin's project
         * directory when the plugin relies on AGP's default location and does not
         * configure one explicitly.
         *
         * Flutter plugins are built from their installed location, which for hosted
         * plugins is inside the shared Pub cache. AGP's default staging directory
         * (`<plugin>/android/.cxx`) would then write native build artifacts into the
         * Pub cache, where they persist across `flutter clean` and are shared by every
         * project that uses the plugin. The staging directory is redirected to a
         * per-plugin directory under the consuming build's root project so the
         * artifacts are scoped to that build. The location is deliberately outside
         * the project's temporary `build/` directory because AGP requires staging
         * directories to persist through clean builds.
         */
        private fun relocatePluginCmakeStagingDirectory(
            appProject: Project,
            pluginProject: Project
        ) {
            if (!pluginProject.hasProperty("android")) {
                return
            }
            val externalNativeBuild =
                try {
                    getAndroidExtension(pluginProject).externalNativeBuild
                } catch (e: IllegalStateException) {
                    return
                }
            val cmake = externalNativeBuild.cmake
            if (cmake.path == null || cmake.buildStagingDirectory != null) {
                return
            }
            cmake.buildStagingDirectory =
                File(appProject.rootDir, ".cxx/${pluginProject.name}")
        }

        /**
         * Copies the properties of [appBuildType] that a library plugin needs onto
         * [libraryBuildType], which belongs to [pluginProject].
         */
        private fun copyLibraryBuildTypeProperties(
            project: Project,
            pluginProject: Project,
            appBuildType: DslBuildType,
            libraryBuildType: DslBuildType
        ) {
            // Unlike initWith, this skips app-only properties, such as applicationIdSuffix,
            // that AGP rejects in a library (https://github.com/flutter/flutter/issues/196412).
            // It also skips isMinifyEnabled, because the app's R8 run already shrinks the
            // plugin code.
            libraryBuildType.matchingFallbacks.addAll(appBuildType.matchingFallbacks)
            // LibraryBuildType does not expose isDebuggable on its public interface, even though
            // library variants still read it (for example, to set BuildConfig.DEBUG). Today AGP
            // backs both library and application build types with the same runtime class, so
            // libraryBuildType implements ApplicationBuildType.
            if (libraryBuildType is ApplicationBuildType && appBuildType is ApplicationBuildType) {
                libraryBuildType.isDebuggable = appBuildType.isDebuggable
            } else if (appBuildType is ApplicationBuildType && appBuildType.isDebuggable) {
                // Not an app-plugin fallback; plugins are always Android libraries. This guards
                // against a future AGP release splitting LibraryBuildType's runtime class away
                // from ApplicationBuildType: android_plugin_example_app_build_test.dart catches
                // that on the template AGP version, and this warning alerts users on newer AGP
                // versions instead of silently building the plugin as non-debuggable.
                project.logger.quiet(
                    "Warning: The plugin ${pluginProject.name} cannot be made debuggable for the " +
                        "${libraryBuildType.name} build type with this Android Gradle Plugin version. " +
                        "The plugin's BuildConfig.DEBUG is false for that build type. " +
                        "Please file an issue at $FLUTTER_NEW_ISSUE_URL."
                )
            }
        }

        private fun addEmbeddingDependencyToPlugin(
            project: Project,
            pluginProject: Project,
            buildType: DslBuildType,
            engineVersion: String
        ) {
            val flutterBuildMode: String = buildModeFor(buildType)
            // TODO(gmackall): this should be safe to remove, as the minimum required AGP is well above
            //                 3.5. We should try to remove it.
            // In AGP 3.5, the embedding must be added as an API implementation,
            // so java8 features are desugared against the runtime classpath.
            // For more, see https://github.com/flutter/flutter/issues/40126
            if (!supportsBuildMode(pluginProject, flutterBuildMode)) {
                return
            }
            if (!pluginProject.hasProperty("android")) {
                return
            }

            // The embedding is API dependency of the plugin, so the AGP is able to desugar
            // default method implementations when the interface is implemented by a plugin.
            //
            // See https://issuetracker.google.com/139821726, and
            // https://github.com/flutter/flutter/issues/72185 for more details.
            addApiDependencies(pluginProject, buildType.name, "io.flutter:flutter_embedding_$flutterBuildMode:$engineVersion")
        }

        /**
         * Returns `true` if the given project is a plugin project having an `android` directory
         * containing a `build.gradle` or `build.gradle.kts` file.
         */
        internal fun pluginSupportsAndroidPlatform(project: Project): Boolean {
            val buildGradle = File(File(project.projectDir.parentFile, "android"), "build.gradle")
            val buildGradleKts =
                File(File(project.projectDir.parentFile, "android"), "build.gradle.kts")
            return buildGradle.exists() || buildGradleKts.exists()
        }

        /**
         * Add the dependencies on other plugin projects to the plugin project.
         * A plugin A can depend on plugin B. As a result, this dependency must be surfaced by
         * making the Gradle plugin project A depend on the Gradle plugin project B.
         */
        private fun configurePluginDependencies(
            project: Project,
            pluginObject: Map<String?, Any?>
        ) {
            val pluginName: String =
                requireNotNull(pluginObject["name"] as? String) {
                    "Missing valid \"name\" property for plugin object: $pluginObject"
                }
            val pluginProject: Project = project.rootProject.findProject(":$pluginName") ?: return

            // Warning: Iterating buildTypes causes the project-level 'implementation' dependency to be added multiple times.
            // When an app defines 3 build types (debug, profile, release), this registers 3
            // separate afterEvaluate actions adding the same dependencyProject.
            getAndroidExtension(project).buildTypes.forEach { buildType ->
                val flutterBuildMode: String = buildModeFor(buildType)
                if (flutterBuildMode == "release" && (pluginObject["dev_dependency"] as? Boolean == true)) {
                    // This plugin is a dev dependency will not be included in the
                    // release build, so no need to add its dependencies.
                    return@forEach
                }
                val dependencies = requireNotNull(pluginObject["dependencies"] as? List<*>)
                dependencies.forEach innerForEach@{ pluginDependencyName ->
                    check(pluginDependencyName is String)
                    if (pluginDependencyName.isEmpty()) {
                        return@innerForEach
                    }

                    val dependencyProject =
                        project.rootProject.findProject(":$pluginDependencyName") ?: return@innerForEach
                    pluginProject.afterEvaluate {
                        pluginProject.dependencies.add("implementation", dependencyProject)
                    }
                }
            }
        }
    }
}
