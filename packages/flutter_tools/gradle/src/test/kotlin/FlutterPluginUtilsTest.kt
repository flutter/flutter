// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package com.flutter.gradle

import com.android.build.api.AndroidPluginVersion
import com.android.build.api.dsl.ApplicationBuildType
import com.android.build.api.dsl.ApplicationExtension
import com.android.build.api.dsl.DynamicFeatureBuildType
import com.android.build.api.dsl.LibraryBuildType
import com.android.build.api.variant.AndroidComponentsExtension
import com.android.build.api.variant.LifecycleTasks
import com.android.build.api.variant.Variant
import com.android.build.api.variant.VariantBuilder
import com.flutter.gradle.FlutterPluginUtils.BUILT_IN_KOTLIN_DOCS
import com.flutter.gradle.FlutterPluginUtils.BUILT_IN_KOTLIN_DOCS_FOR_APPS
import com.flutter.gradle.FlutterPluginUtils.BUILT_IN_KOTLIN_DOCS_FOR_PLUGINS
import com.flutter.gradle.FlutterPluginUtils.BUILT_IN_KOTLIN_DOCS_TO_REPORT_UNMIGRATED_PLUGINS
import com.flutter.gradle.FlutterPluginUtils.detectApplyingKotlinGradlePlugin
import com.flutter.gradle.plugins.PluginHandler
import com.flutter.gradle.tasks.EnableHcppManifestTask
import com.flutter.gradle.tasks.PrintTask
import com.flutter.gradle.testing.setUpMockExternalNativeBuild
import io.mockk.Runs
import io.mockk.every
import io.mockk.just
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.slot
import io.mockk.unmockkObject
import io.mockk.verify
import org.gradle.api.Action
import org.gradle.api.GradleException
import org.gradle.api.Project
import org.gradle.api.UnknownTaskException
import org.gradle.api.internal.project.ProjectInternal
import org.gradle.api.invocation.Gradle
import org.gradle.api.logging.Logger
import org.gradle.api.plugins.PluginManager
import org.gradle.api.plugins.UnknownPluginException
import org.gradle.api.provider.Provider
import org.gradle.api.provider.ProviderFactory
import org.gradle.kotlin.dsl.support.serviceOf
import org.gradle.process.ExecOperations
import org.gradle.process.ExecResult
import org.gradle.process.ExecSpec
import org.jetbrains.kotlin.gradle.plugin.extraProperties
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assumptions.assumeFalse
import org.junit.jupiter.api.BeforeEach
import org.junit.jupiter.api.Nested
import org.junit.jupiter.api.assertThrows
import org.junit.jupiter.api.io.TempDir
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.util.Properties
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Configuration for a mock Gradle subproject.
 *
 * @property name The name of the subproject.
 * @property declarativelyAppliedPlugins Plugins applied via the modern Gradle `plugins {}` block.
 *           For more details, see [Gradle Plugins Block Docs](https://docs.gradle.org/current/userguide/plugins_intermediate.html#sec:plugins_block).
 * @property imperativelyAppliedPlugins Plugins applied via the imperative `apply plugin:` statement.
 *           For more details, see [Gradle Old Plugin Application Docs](https://docs.gradle.org/current/userguide/plugins_intermediate.html#sec:old_plugin_application).
 */
private data class SubprojectConfig(
    val name: String,
    val declarativelyAppliedPlugins: List<String> = emptyList(),
    val imperativelyAppliedPlugins: List<String> = emptyList()
)

private class TestEnvironment(
    val appProject: Project,
    val plugins: List<Project>,
    val subprojectsActionSlot: io.mockk.CapturingSlot<Action<Project>> = slot(),
    val projectsEvaluatedActionSlot: io.mockk.CapturingSlot<Action<Gradle>> = slot()
) {
    val appPluginManager: PluginManager get() = appProject.pluginManager
    val plugin1Manager: PluginManager get() = plugins[0].pluginManager
    val plugin2Manager: PluginManager get() = plugins[1].pluginManager
}

class FlutterPluginUtilsTest {
    companion object {
        const val EXAMPLE_ENGINE_VERSION = "1.0.0-e0676b47c7550ecdc0f0c4fa759201449b2c5f23"

        val devDependency: Map<String?, Any?> =
            mapOf(
                Pair("name", "grays_fun_dev_dependency"),
                Pair(
                    "path",
                    "/Users/someuser/.pub-cache/hosted/pub.dev/grays_fun_dev_dependency-1.1.1/"
                ),
                Pair("native_build", true),
                Pair("dependencies", emptyList<String>()),
                Pair("dev_dependency", true)
            )

        val cameraDependency: Map<String?, Any?> =
            mapOf(
                Pair("name", "camera_android_camerax"),
                Pair(
                    "path",
                    "/Users/someuser/.pub-cache/hosted/pub.dev/camera_android_camerax-0.6.14+1/"
                ),
                Pair("native_build", true),
                Pair("dependencies", emptyList<String>()),
                Pair("dev_dependency", false)
            )

        val flutterPluginAndroidLifecycleDependency: Map<String?, Any?> =
            mapOf(
                Pair("name", "flutter_plugin_android_lifecycle"),
                Pair(
                    "path",
                    "/Users/someuser/.pub-cache/hosted/pub.dev/flutter_plugin_android_lifecycle-2.0.27/"
                ),
                Pair("native_build", true),
                Pair("dependencies", emptyList<String>()),
                Pair("dev_dependency", false)
            )

        val pluginListWithoutDevDependency: List<Map<String?, Any?>> =
            listOf(
                cameraDependency,
                flutterPluginAndroidLifecycleDependency,
                mapOf(
                    Pair("name", "in_app_purchase_android"),
                    Pair(
                        "path",
                        "/Users/someuser/.pub-cache/hosted/pub.dev/in_app_purchase_android-0.4.0+1/"
                    ),
                    Pair("native_build", true),
                    Pair("dependencies", emptyList<String>()),
                    Pair("dev_dependency", false)
                )
            )

        val pluginListWithDevDependency: List<Map<String?, Any?>> =
            listOf(
                cameraDependency,
                flutterPluginAndroidLifecycleDependency,
                devDependency,
                mapOf(
                    Pair("name", "in_app_purchase_android"),
                    Pair(
                        "path",
                        "/Users/someuser/.pub-cache/hosted/pub.dev/in_app_purchase_android-0.4.0+1/"
                    ),
                    Pair("native_build", true),
                    Pair("dependencies", emptyList<String>()),
                    Pair("dev_dependency", false)
                )
            )
        val manifestText =
            """
                <manifest xmlns:android="http://schemas.android.com/apk/res/android">
                    <!-- Permissions do not break parsing -->
                    <uses-permission android:name="android.permission.INTERNET"/>

                    <application android:label="Flutter Task Helper Test" android:icon="@mipmap/ic_launcher">
                        <activity android:name="com.example.FlutterActivity1"
                                  android:exported="true"
                                  android:theme="@android:style/Theme.Black.NoTitleBar">
                            <intent-filter>
                                <action android:name="android.intent.action.MAIN"/>
                                <category android:name="android.intent.category.LAUNCHER"/>
                            </intent-filter>
                        </activity>
                        <activity android:name="com.example.FlutterActivity2"
                                  android:exported="false"
                                  android:theme="@android:style/Theme.Black.NoTitleBar">
                            <intent-filter>
                              <action android:name="android.intent.action.VIEW" />
                              <category android:name="android.intent.category.DEFAULT" />
                              <category android:name="android.intent.category.BROWSABLE" />
                              <data
                                android:scheme="poc"
                                android:host="deeplink.flutter.dev"
                                android:pathPrefix="some.prefix"
                                />
                            </intent-filter>
                            <meta-data android:name="flutter_deeplinking_enabled" android:value="true" />
                        </activity>
                        <meta-data
                            android:name="flutterEmbedding"
                            android:value="2" />

                    </application>
            </manifest>
            """.trimIndent()
    }

    // toCamelCase
    @Test
    fun `toCamelCase converts a list of strings to camel case`() {
        val result = FlutterPluginUtils.toCamelCase(listOf("hello", "world"))
        assertEquals("helloWorld", result)
    }

    @Test
    fun `toCamelCase handles empty list`() {
        val result = FlutterPluginUtils.toCamelCase(emptyList())
        assertEquals("", result)
    }

    @Test
    fun `toCamelCase handles single-element list`() {
        val result = FlutterPluginUtils.toCamelCase(listOf("hello"))
        assertEquals("hello", result)
    }

    // compareVersionStrings
    @Test
    fun `compareVersionStrings compares last element of version string correctly`() {
        val result = FlutterPluginUtils.compareVersionStrings("1.2.3", "1.2.4")
        assertEquals(-1, result)
    }

    @Test
    fun `compareVersionStrings compares middle element of version string correctly`() {
        val result = FlutterPluginUtils.compareVersionStrings("1.2.3", "1.1.4")
        assertEquals(1, result)
    }

    @Test
    fun `compareVersionStrings compares first element of version string correctly`() {
        val result = FlutterPluginUtils.compareVersionStrings("1.2.3", "2.2.4")
        assertEquals(-1, result)
    }

    @Test
    fun `compareVersionStrings considers rc candidates the same`() {
        val result = FlutterPluginUtils.compareVersionStrings("1.2.3-rc", "1.2.3")
        assertEquals(0, result)
    }

    // formatPlatformString
    @Test
    fun `formatPlatformString returns correct string`() {
        val result = FlutterPluginUtils.formatPlatformString("android-arm64")
        assertEquals("arm64_v8a", result)
    }

    // shouldShrinkResources
    @Test
    fun `shouldShrinkResources returns true by default`() {
        val project = mockk<Project>()
        every { project.hasProperty(any()) } returns false
        val result = FlutterPluginUtils.shouldShrinkResources(project)
        assertEquals(true, result)
    }

    @Test
    fun `shouldShrinkResources returns true when property is set to true`() {
        val project = mockk<Project>()
        every { project.hasProperty(FlutterPluginUtils.PROP_SHOULD_SHRINK_RESOURCES) } returns true
        every { project.property(FlutterPluginUtils.PROP_SHOULD_SHRINK_RESOURCES) } returns true
        val result = FlutterPluginUtils.shouldShrinkResources(project)
        assertEquals(true, result)
    }

    // settingsGradleFile
    @Test
    fun `settingsGradleFile returns groovy settings gradle file when it exists`(
        @TempDir tempDir: Path
    ) {
        val projectDir = tempDir.resolve("android").resolve("app")
        projectDir.toFile().mkdirs()

        val settingsGradle = File(projectDir.parent.toFile(), "settings.gradle")
        settingsGradle.createNewFile()

        val result =
            FlutterPluginUtils.getSettingsGradleFileFromProjectDir(projectDir.toFile(), mockk())
        assertEquals(settingsGradle, result)
    }

    @Test
    fun `settingsGradleFile returns groovy settings file and logs when both groovy and kotlin exist`(
        @TempDir tempDir: Path
    ) {
        val projectDir = tempDir.resolve("android").resolve("app")
        projectDir.toFile().mkdirs()

        val groovySettingsGradle = File(projectDir.parent.toFile(), "settings.gradle")
        groovySettingsGradle.createNewFile()
        val kotlinSettingsGradle = File(projectDir.parent.toFile(), "settings.gradle.kts")
        kotlinSettingsGradle.createNewFile()

        val mockLogger = mockk<Logger>()
        every { mockLogger.error(any()) } returns Unit

        val result =
            FlutterPluginUtils.getSettingsGradleFileFromProjectDir(projectDir.toFile(), mockLogger)
        assertEquals(groovySettingsGradle, result)
        verify { mockLogger.error(any()) }
    }

    // buildGradleFile
    @Test
    fun `buildGradleFile returns groovy build gradle file when it exists`(
        @TempDir tempDir: Path
    ) {
        val projectDir = tempDir.resolve("android").resolve("app")
        projectDir.toFile().mkdirs()

        val buildGradle = File(projectDir.parent.resolve("app").toFile(), "build.gradle")
        buildGradle.createNewFile()

        val result =
            FlutterPluginUtils.getBuildGradleFileFromProjectDir(projectDir.toFile(), mockk())
        assertEquals(buildGradle, result)
    }

    @Test
    fun `buildGradleFile returns groovy build file and logs when both groovy and kotlin exist`(
        @TempDir tempDir: Path
    ) {
        val projectDir = tempDir.resolve("android").resolve("app")
        projectDir.toFile().mkdirs()

        val groovyBuildGradle = File(projectDir.parent.resolve("app").toFile(), "build.gradle")
        groovyBuildGradle.createNewFile()
        val kotlinBuildGradle = File(projectDir.parent.resolve("app").toFile(), "build.gradle.kts")
        kotlinBuildGradle.createNewFile()

        val mockLogger = mockk<Logger>()
        every { mockLogger.error(any()) } returns Unit

        val result =
            FlutterPluginUtils.getBuildGradleFileFromProjectDir(projectDir.toFile(), mockLogger)
        assertEquals(groovyBuildGradle, result)
        verify { mockLogger.error(any()) }
    }

    // shouldProjectSplitPerAbi
    @Test
    fun `shouldProjectSplitPerAbi returns false by default`() {
        val project = mockk<Project>()
        every { project.findProperty(FlutterPluginUtils.PROP_SPLIT_PER_ABI) } returns null
        val result = FlutterPluginUtils.shouldProjectSplitPerAbi(project)
        assertEquals(false, result)
    }

    @Test
    fun `shouldProjectSplitPerAbi returns true when property is set to true`() {
        val project = mockk<Project>()
        every { project.findProperty(FlutterPluginUtils.PROP_SPLIT_PER_ABI) } returns "true"
        val result = FlutterPluginUtils.shouldProjectSplitPerAbi(project)
        assertEquals(true, result)
    }

    // shouldProjectUseLocalEngine skipped as it is a wrapper for a single getter

    // isProjectVerbose
    @Test
    fun `isProjectVerbose returns false by default`() {
        val project = mockk<Project>()
        every { project.findProperty(FlutterPluginUtils.PROP_IS_VERBOSE) } returns null
        val result = FlutterPluginUtils.isProjectVerbose(project)
        assertEquals(false, result)
    }

    // isProjectVerbose
    @Test
    fun `isProjectVerbose returns true when the property is set to true`() {
        val project = mockk<Project>()
        every { project.findProperty(FlutterPluginUtils.PROP_IS_VERBOSE) } returns true
        val result = FlutterPluginUtils.isProjectVerbose(project)
        assertEquals(true, result)
    }

    // shouldConfigureFlutterTask
    @Test
    fun `shouldConfigureFlutterTask returns true for assemble task`() {
        val project = mockk<Project>()

        every { project.gradle.startParameter.taskNames } returns listOf("assemble")

        val result = FlutterPluginUtils.shouldConfigureFlutterTask(project, "assemble")
        assertEquals(true, result)
    }

    @Test
    fun `shouldConfigureFlutterTask returns true when taskname and assembleTask end with Release`() {
        val project = mockk<Project>()

        every { project.gradle.startParameter.taskNames } returns listOf("assembleRelease")

        val result = FlutterPluginUtils.shouldConfigureFlutterTask(project, "assembleSomethingElseRelease")
        assertEquals(true, result)
    }

    @Test
    fun `shouldConfigureFlutterTask with assembleTaskName string parameter`() {
        val project = mockk<Project>()

        every { project.gradle.startParameter.taskNames } returns listOf("assembleDebug")

        val result = FlutterPluginUtils.shouldConfigureFlutterTask(project, "assembleDebug")
        assertEquals(true, result)
    }

    @Test
    fun `shouldConfigureFlutterTask returns true when taskname and assembleTask end with Profile`() {
        val project = mockk<Project>()

        every { project.gradle.startParameter.taskNames } returns listOf("assembleProfile")

        val result = FlutterPluginUtils.shouldConfigureFlutterTask(project, "assembleSomethingElseProfile")
        assertEquals(true, result)
    }

    @Test
    fun `shouldConfigureFlutterTask with assembleTaskName string parameter for Profile`() {
        val project = mockk<Project>()

        every { project.gradle.startParameter.taskNames } returns listOf("assembleProfile")

        val result = FlutterPluginUtils.shouldConfigureFlutterTask(project, "assembleProfile")
        assertEquals(true, result)
    }

    @Test
    fun `shouldConfigureFlutterTask returns false when taskname is Debug and assembleTask is Profile`() {
        val project = mockk<Project>()

        every { project.gradle.startParameter.taskNames } returns listOf("assembleDebug")

        val result = FlutterPluginUtils.shouldConfigureFlutterTask(project, "assembleSomethingElseProfile")
        assertEquals(false, result)
    }

    // getFlutterSourceDirectory
    @Test
    fun `getFlutterSourceDirectory returns the flutter source directory`() {
        val flutterExtension = FlutterExtension()
        val project = mockk<Project>()

        flutterExtension.source = "my/flutter/source/directory"
        every { project.extensions.findByType(FlutterExtension::class.java) } returns flutterExtension
        every { project.file(any()) } returns mockk()

        FlutterPluginUtils.getFlutterSourceDirectory(project)
        verify { project.file("my/flutter/source/directory") }
    }

    @Test
    fun `getFlutterSourceDirectory throws exception when flutter source directory is not set`() {
        val flutterExtension = FlutterExtension()
        val project = mockk<Project>()

        flutterExtension.source = null
        every { project.extensions.findByType(FlutterExtension::class.java) } returns flutterExtension

        assertThrows<GradleException> {
            FlutterPluginUtils.getFlutterSourceDirectory(project)
        }
    }

    // getFlutterTarget
    @Test
    fun `getFlutterTarget returns the target when the project property is set`() {
        val project = mockk<Project>()
        every { project.hasProperty(FlutterPluginUtils.PROP_TARGET) } returns true
        every { project.property(FlutterPluginUtils.PROP_TARGET) } returns "my/target"

        val result = FlutterPluginUtils.getFlutterTarget(project)
        assertEquals("my/target", result)
    }

    @Test
    fun `getFlutterTarget returns the target from the FlutterExtension when it is set and project property is not set`() {
        val flutterExtension = FlutterExtension()
        val project = mockk<Project>()
        flutterExtension.target = "my/target"
        every { project.hasProperty(FlutterPluginUtils.PROP_TARGET) } returns false
        every { project.extensions.findByType(FlutterExtension::class.java) } returns flutterExtension

        val result = FlutterPluginUtils.getFlutterTarget(project)
        assertEquals(flutterExtension.target, result)
    }

    @Test
    fun `getFlutterTarget returns the default target when it is not set`() {
        val project = mockk<Project>()
        every { project.hasProperty(FlutterPluginUtils.PROP_TARGET) } returns false
        every { project.extensions.findByType(FlutterExtension::class.java)!!.target } returns null

        val result = FlutterPluginUtils.getFlutterTarget(project)
        assertEquals("lib/main.dart", result)
    }

    // isBuiltAsApp skipped as it is a wrapper for a single getter

    // addApiDependencies
    @Test
    fun `addApiDependencies adds the dependency with the correct name when no UnknownTaskException`() {
        val project = mockk<Project>()
        val variantName = "debug"
        val dependency = mockk<Any>()

        every { project.configurations.named("api") } returns mockk()
        every { project.dependencies.add(any(), any()) } returns mockk()

        FlutterPluginUtils.addApiDependencies(project, variantName, dependency)

        verify { project.dependencies.add("debugApi", dependency) }
    }

    @Test
    fun `addApiDependencies adds the dependency with the correct name when UnknownTaskException`() {
        val project = mockk<Project>()
        val variantName = "debug"
        val dependency = mockk<Any>()

        every { project.configurations.named("api") } throws
            UnknownTaskException(
                "message",
                mockk()
            )
        every { project.dependencies.add(any(), any()) } returns mockk()

        FlutterPluginUtils.addApiDependencies(project, variantName, dependency)

        verify { project.dependencies.add("debugCompile", dependency) }
    }

    // buildModeFor
    @Test
    fun `buildModeFor with a name and debuggable flag prefers the profile name over debuggability`() {
        assertEquals("profile", FlutterPluginUtils.buildModeFor("profile", isDebuggable = true))
        assertEquals("debug", FlutterPluginUtils.buildModeFor("staging", isDebuggable = true))
        assertEquals("release", FlutterPluginUtils.buildModeFor("staging", isDebuggable = false))
    }

    @Test
    fun `buildModeFor reads isDebuggable from new-DSL application build types`() {
        val buildType = mockk<ApplicationBuildType>()
        every { buildType.name } returns "staging"
        every { buildType.isDebuggable } returns true

        assertEquals("debug", FlutterPluginUtils.buildModeFor(buildType))
    }

    @Test
    fun `buildModeFor reads isDebuggable from new-DSL dynamic feature build types`() {
        val buildType = mockk<DynamicFeatureBuildType>()
        every { buildType.name } returns "staging"
        every { buildType.isDebuggable } returns true

        assertEquals("debug", FlutterPluginUtils.buildModeFor(buildType))
    }

    @Test
    fun `buildModeFor falls back to the conventional debug name for new-DSL library build types`() {
        // LibraryBuildType has no public isDebuggable flag at DSL scope, so the name is the only signal.
        // For custom build types (e.g. host app 'staging'), DSL-scope loops fall back to "release"
        // until unified with Component.debuggable at variant scope in PR 8.
        val profileBuildType = mockk<LibraryBuildType>()
        every { profileBuildType.name } returns "profile"
        assertEquals("profile", FlutterPluginUtils.buildModeFor(profileBuildType))

        val debugBuildType = mockk<LibraryBuildType>()
        every { debugBuildType.name } returns "debug"
        assertEquals("debug", FlutterPluginUtils.buildModeFor(debugBuildType))

        val customBuildType = mockk<LibraryBuildType>()
        every { customBuildType.name } returns "staging"
        assertEquals("release", FlutterPluginUtils.buildModeFor(customBuildType))
    }

    // supportsBuildMode
    @Test
    fun `supportsBuildMode returns true if project should not use local engine`() {
        val project = mockk<Project>()
        every { project.hasProperty(FlutterPluginUtils.PROP_LOCAL_ENGINE_REPO) } returns false
        val result = FlutterPluginUtils.supportsBuildMode(project, "debug")
        assertEquals(true, result)
    }

    @Test
    fun `supportsBuildMode returns false if project should use local engine and build mode does not match`() {
        val project = mockk<Project>()
        every { project.hasProperty(FlutterPluginUtils.PROP_LOCAL_ENGINE_REPO) } returns true
        every { project.hasProperty(FlutterPluginUtils.PROP_LOCAL_ENGINE_BUILD_MODE) } returns true
        every { project.property(FlutterPluginUtils.PROP_LOCAL_ENGINE_BUILD_MODE) } returns "debug"

        val result = FlutterPluginUtils.supportsBuildMode(project, "release")
        assertEquals(false, result)
    }

    // getTargetPlatforms
    @Test
    fun `getTargetPlatforms the default if property is not set`() {
        val project = mockk<Project>()
        every { project.hasProperty(FlutterPluginUtils.PROP_TARGET_PLATFORM) } returns false
        val result = FlutterPluginUtils.getTargetPlatforms(project)
        assertEquals(listOf("android-arm", "android-arm64", "android-x64"), result)
    }

    @Test
    fun `getTargetPlatforms the value if property is set`() {
        val project = mockk<Project>()
        every { project.hasProperty(FlutterPluginUtils.PROP_TARGET_PLATFORM) } returns true
        every { project.property(FlutterPluginUtils.PROP_TARGET_PLATFORM) } returns "android-arm64,android-arm"
        val result = FlutterPluginUtils.getTargetPlatforms(project)
        assertEquals(listOf("android-arm64", "android-arm"), result)
    }

    @Test
    fun `getTargetPlatforms throws GradleException if property is set to invalid value`() {
        val project = mockk<Project>()
        every { project.hasProperty(FlutterPluginUtils.PROP_TARGET_PLATFORM) } returns true
        every { project.property(FlutterPluginUtils.PROP_TARGET_PLATFORM) } returns "android-invalid"
        val gradleException: GradleException =
            assertThrows<GradleException> {
                FlutterPluginUtils.getTargetPlatforms(project)
            }
        assertContains(gradleException.message!!, "android-invalid")
    }

    // readPropertiesIfExist
    @Test
    fun `readPropertiesIfExist returns empty Properties when file does not exist`(
        @TempDir tempDir: Path
    ) {
        val propertiesFile = tempDir.resolve("file_that_doesnt_exist.properties")
        val result = FlutterPluginUtils.readPropertiesIfExist(propertiesFile.toFile())
        assertEquals(Properties(), result)
    }

    @Test
    fun `readPropertiesIfExist returns Properties when file exists`(
        @TempDir tempDir: Path
    ) {
        val propertiesFile = tempDir.resolve("file_that_exists.properties").toFile()
        propertiesFile.writeText(
            """
            sdk.dir=/Users/someuser/Library/Android/sdk
            flutter.sdk=/Users/someuser/development/flutter/flutter
            flutter.buildMode=release
            flutter.versionName=1.0.0
            flutter.versionCode=1
            """.trimIndent()
        )

        val result = FlutterPluginUtils.readPropertiesIfExist(propertiesFile)
        assertEquals(5, result.size)
        assertEquals("/Users/someuser/Library/Android/sdk", result["sdk.dir"])
        assertEquals("/Users/someuser/development/flutter/flutter", result["flutter.sdk"])
        assertEquals("release", result["flutter.buildMode"])
        assertEquals("1.0.0", result["flutter.versionName"])
        assertEquals("1", result["flutter.versionCode"])
    }

    // getCompileSdkFromProject
    @Test
    fun `getCompileSdkFromProject returns the compileSdk from the project`() {
        val project = mockk<Project>()
        val androidExtension = mockk<ApplicationExtension>()
        every { project.extensions.findByName("android") } returns androidExtension
        every { androidExtension.compileSdk } returns 35
        every { androidExtension.compileSdkPreview } returns null
        val result = FlutterPluginUtils.getCompileSdkFromProject(project)
        assertEquals(CompileSdkVersion(apiLevel = 35, previewCodename = null), result)
        assertEquals("35", result.toString())
    }

    @Test
    fun `getCompileSdkFromProject returns the preview codename from the project`() {
        val project = mockk<Project>()
        val androidExtension = mockk<ApplicationExtension>()
        every { project.extensions.findByName("android") } returns androidExtension
        every { androidExtension.compileSdk } returns null
        every { androidExtension.compileSdkPreview } returns "Baklava"
        val result = FlutterPluginUtils.getCompileSdkFromProject(project)
        assertEquals(CompileSdkVersion(apiLevel = null, previewCodename = "Baklava"), result)
        assertEquals("Baklava", result.toString())
    }

    // Regression test for https://github.com/flutter/flutter/issues/191081: a plugin that also
    // sets compileSdkExtension (required by AARs with a minCompileSdkExtension AAR metadata
    // constraint, e.g. androidx.health.connect:connect-client) must not affect the reported
    // compile SDK. compileSdk and compileSdkExtension are distinct typed AGP properties, so the
    // extension level plays no part in this apiLevel/previewCodename result or in any downstream
    // isHigherThan comparison.
    @Test
    fun `getCompileSdkFromProject ignores compileSdkExtension`() {
        val project = mockk<Project>()
        val androidExtension = mockk<ApplicationExtension>()
        every { project.extensions.findByName("android") } returns androidExtension
        every { androidExtension.compileSdk } returns 36
        every { androidExtension.compileSdkPreview } returns null
        every { androidExtension.compileSdkExtension } returns 19
        val result = FlutterPluginUtils.getCompileSdkFromProject(project)
        assertEquals(CompileSdkVersion(apiLevel = 36, previewCodename = null), result)
        assertEquals("36", result.toString())
        assertFalse(result.isHigherThan(CompileSdkVersion(apiLevel = 37, previewCodename = null)))
        assertFalse(result.isHigherThan(CompileSdkVersion(apiLevel = 36, previewCodename = null)))
    }

    @Test
    fun `getCompileSdkFromProject prioritizes preview and sanitizes when both compileSdk and compileSdkPreview are set`() {
        val project = mockk<Project>()
        val androidExtension = mockk<ApplicationExtension>()
        every { project.extensions.findByName("android") } returns androidExtension
        every { androidExtension.compileSdk } returns 35
        every { androidExtension.compileSdkPreview } returns "Baklava"
        val result = FlutterPluginUtils.getCompileSdkFromProject(project)
        assertEquals(CompileSdkVersion(apiLevel = null, previewCodename = "Baklava"), result)
        assertEquals("Baklava", result.toString())
    }

    private data class DetectLowCompileSdkHarness(
        val project: Project,
        val taskContainer: org.gradle.api.tasks.TaskContainer,
        val taskProvider: org.gradle.api.tasks.TaskProvider<com.flutter.gradle.tasks.ValidateCompileSdkVersionTask>,
        val androidComponents: AndroidComponentsExtension<Any, VariantBuilder, Variant>,
        val onVariantsSlot: io.mockk.CapturingSlot<(Variant) -> Unit>
    )

    private fun stubDetectLowCompileSdkProject(): DetectLowCompileSdkHarness {
        val project = mockk<Project>()
        val taskContainer = mockk<org.gradle.api.tasks.TaskContainer>()
        val taskProvider = mockk<org.gradle.api.tasks.TaskProvider<com.flutter.gradle.tasks.ValidateCompileSdkVersionTask>>()
        val androidComponents = mockk<AndroidComponentsExtension<Any, VariantBuilder, Variant>>()
        val onVariantsSlot = slot<(Variant) -> Unit>()

        every { project.tasks } returns taskContainer
        every {
            taskContainer.register(
                "validateCompileSdkVersion",
                com.flutter.gradle.tasks.ValidateCompileSdkVersionTask::class.java,
                any<org.gradle.api.Action<com.flutter.gradle.tasks.ValidateCompileSdkVersionTask>>()
            )
        } returns taskProvider
        every {
            project.extensions.getByType(AndroidComponentsExtension::class.java)
        } returns androidComponents as AndroidComponentsExtension<*, *, *>
        every { androidComponents.finalizeDsl(match<(Any) -> Unit> { true }) } returns Unit
        every { androidComponents.selector() } returns mockk { every { all() } returns mockk() }
        every { androidComponents.onVariants(any(), capture(onVariantsSlot)) } returns Unit

        return DetectLowCompileSdkHarness(
            project = project,
            taskContainer = taskContainer,
            taskProvider = taskProvider,
            androidComponents = androidComponents,
            onVariantsSlot = onVariantsSlot
        )
    }

    private fun mockVariantWithLifecycleTasks(): Pair<Variant, LifecycleTasks> {
        val variant = mockk<Variant>()
        val lifecycleTasks = mockk<LifecycleTasks>()
        every { variant.lifecycleTasks } returns lifecycleTasks
        every { lifecycleTasks.registerPreBuild(*anyVararg()) } returns Unit
        return variant to lifecycleTasks
    }

    @Test
    fun `detectLowCompileSdkVersionOrNdkVersion registers ValidateCompileSdkVersionTask`() {
        val harness = stubDetectLowCompileSdkProject()
        val (variant, lifecycleTasks) = mockVariantWithLifecycleTasks()

        FlutterPluginUtils.detectLowCompileSdkVersionOrNdkVersion(harness.project, emptyList())
        harness.onVariantsSlot.captured.invoke(variant)

        verify(exactly = 1) {
            harness.taskContainer.register(
                "validateCompileSdkVersion",
                com.flutter.gradle.tasks.ValidateCompileSdkVersionTask::class.java,
                any()
            )
        }
        verify { harness.androidComponents.finalizeDsl(match<(Any) -> Unit> { true }) }
        verify(exactly = 1) { lifecycleTasks.registerPreBuild(harness.taskProvider) }
        verify(exactly = 0) { harness.taskContainer.named(any<String>()) }
    }

    @Test
    fun `detectLowCompileSdkVersionOrNdkVersion registers shared task as preBuild on each variant`() {
        val harness = stubDetectLowCompileSdkProject()
        val (debugVariant, debugLifecycleTasks) = mockVariantWithLifecycleTasks()
        val (releaseVariant, releaseLifecycleTasks) = mockVariantWithLifecycleTasks()

        FlutterPluginUtils.detectLowCompileSdkVersionOrNdkVersion(harness.project, emptyList())
        harness.onVariantsSlot.captured.invoke(debugVariant)
        harness.onVariantsSlot.captured.invoke(releaseVariant)

        verify(exactly = 1) {
            harness.taskContainer.register(
                "validateCompileSdkVersion",
                com.flutter.gradle.tasks.ValidateCompileSdkVersionTask::class.java,
                any()
            )
        }
        verify(exactly = 1) { debugLifecycleTasks.registerPreBuild(harness.taskProvider) }
        verify(exactly = 1) { releaseLifecycleTasks.registerPreBuild(harness.taskProvider) }
        verify(exactly = 0) { harness.taskContainer.named(any<String>()) }
    }

    @Test
    fun `detectLowCompileSdkVersionOrNdkVersion handles non-Android plugins safely`() {
        val project = mockk<Project>()
        val rootProject = mockk<Project>()
        val taskContainer = mockk<org.gradle.api.tasks.TaskContainer>()
        val taskProvider = mockk<org.gradle.api.tasks.TaskProvider<com.flutter.gradle.tasks.ValidateCompileSdkVersionTask>>()
        val androidComponents = mockk<AndroidComponentsExtension<Any, VariantBuilder, Variant>>()
        val pluginProject = mockk<Project>()
        val extensionContainer = mockk<org.gradle.api.plugins.ExtensionContainer>()

        val pluginSdks = mockk<org.gradle.api.provider.MapProperty<String, Int>>(relaxed = true)
        val pluginNdks = mockk<org.gradle.api.provider.MapProperty<String, String>>(relaxed = true)
        val mapPropertyObjects = mockk<org.gradle.api.model.ObjectFactory>()

        every { project.rootProject } returns rootProject
        every { project.tasks } returns taskContainer
        every { project.objects } returns mapPropertyObjects
        every { mapPropertyObjects.mapProperty(String::class.java, Int::class.java) } returns pluginSdks
        every { mapPropertyObjects.mapProperty(String::class.java, String::class.java) } returns pluginNdks
        every { project.provider(any<java.util.concurrent.Callable<Any>>()) } answers {
            val callable = firstArg<java.util.concurrent.Callable<Any>>()
            mockk<org.gradle.api.provider.Provider<Any>> {
                every { get() } answers { callable.call() }
            }
        }
        every {
            taskContainer.register(
                "validateCompileSdkVersion",
                com.flutter.gradle.tasks.ValidateCompileSdkVersionTask::class.java,
                any<org.gradle.api.Action<com.flutter.gradle.tasks.ValidateCompileSdkVersionTask>>()
            )
        } returns taskProvider

        every {
            project.extensions.getByType(AndroidComponentsExtension::class.java)
        } returns androidComponents as AndroidComponentsExtension<*, *, *>
        every { androidComponents.finalizeDsl(match<(Any) -> Unit> { true }) } returns Unit
        every { androidComponents.selector() } returns mockk { every { all() } returns mockk() }
        every { androidComponents.onVariants(any(), any<(Variant) -> Unit>()) } returns Unit

        val pluginList: List<Map<String?, Any?>> = listOf(mapOf("name" to "nonAndroidPlugin"))
        every { rootProject.findProject(":nonAndroidPlugin") } returns pluginProject
        every { pluginProject.extensions } returns extensionContainer
        every { extensionContainer.findByName("android") } returns null // Simulates non-Android project

        val actionSlot = slot<org.gradle.api.Action<com.flutter.gradle.tasks.ValidateCompileSdkVersionTask>>()
        every {
            taskContainer.register(
                "validateCompileSdkVersion",
                com.flutter.gradle.tasks.ValidateCompileSdkVersionTask::class.java,
                capture(actionSlot)
            )
        } returns taskProvider

        FlutterPluginUtils.detectLowCompileSdkVersionOrNdkVersion(project, pluginList)

        // We don't execute the action here as it requires complex stubbing of project.provider
        // which is hard to do in this setup. The fact that this method completes without crashing
        // is enough to verify that it handles non-Android plugins safely during registration.

        verify {
            taskContainer.register(
                "validateCompileSdkVersion",
                com.flutter.gradle.tasks.ValidateCompileSdkVersionTask::class.java,
                any()
            )
        }
    }

    private fun writeBuildFile(
        buildFile: File,
        declarativelyAppliedPlugins: List<String> = emptyList(),
        imperativelyAppliedPlugins: List<String> = emptyList()
    ) {
        buildFile.apply {
            parentFile.mkdirs()
            if (!exists()) {
                createNewFile()
            }
            val declarativeBlock =
                if (declarativelyAppliedPlugins.isNotEmpty()) {
                    // Expected output of declarativeBlock if declarativelyAppliedPlugins contains ["kotlin-android"]:
                    // plugins {
                    //     id("kotlin-android")
                    // }
                    "plugins {\n" + declarativelyAppliedPlugins.joinToString("\n") { "    id(\"$it\")" } + "\n}\n"
                } else {
                    ""
                }
            val imperativeBlock =
                if (imperativelyAppliedPlugins.isNotEmpty()) {
                    // Expected output of imperativeBlock if imperativelyAppliedPlugins contains ["kotlin-android"]:
                    // apply plugin: 'kotlin-android'
                    imperativelyAppliedPlugins.joinToString("\n") { "apply plugin: '$it'" } + "\n"
                } else {
                    ""
                }
            writeText(declarativeBlock + imperativeBlock)
        }
    }

    enum class DslType { GROOVY, KOTLIN }

    @Nested
    inner class SupportBuiltInKotlinTests {
        @Nested
        inner class TestApplyingPluginsRegexTests {
            @Test
            fun `AGP app regex on single line apply`() {
                assertSingeLinePluginDetection(FlutterPluginUtils.appPluginRegexKotlin, "com.android.application", DslType.KOTLIN)
                assertSingeLinePluginDetection(FlutterPluginUtils.appPluginRegexGroovy, "com.android.application", DslType.GROOVY)
            }

            @Test
            fun `AGP lib regex on single line apply`() {
                assertSingeLinePluginDetection(FlutterPluginUtils.libPluginRegexKotlin, "com.android.library", DslType.KOTLIN)
                assertSingeLinePluginDetection(FlutterPluginUtils.libPluginRegexGroovy, "com.android.library", DslType.GROOVY)
            }

            @Test
            fun `KGP regex on single line apply`() {
                assertSingeLinePluginDetection(FlutterPluginUtils.kgpRegexKotlin, "kotlin-android", DslType.KOTLIN)
                assertSingeLinePluginDetection(FlutterPluginUtils.kgpRegexGroovy, "kotlin-android", DslType.GROOVY)
                assertSingeLinePluginDetection(FlutterPluginUtils.kgpRegexKotlin, "org.jetbrains.kotlin.android", DslType.KOTLIN)
                assertSingeLinePluginDetection(FlutterPluginUtils.kgpRegexGroovy, "org.jetbrains.kotlin.android", DslType.GROOVY)
            }

            @Test
            fun `Regexes are successful when multiple plugins are applied`() {
                val appProjectBuildGradlePluginsBlock =
                    """
                    plugins {
                        id("com.android.application")
                        id("kotlin-android")
                    }
                    """.trimIndent()
                assertTrue(
                    FlutterPluginUtils.appPluginRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsBlock)
                )
                assertTrue(
                    FlutterPluginUtils.kgpRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsBlock)
                )

                assertTrue(
                    FlutterPluginUtils.appPluginRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsBlock)
                )
                assertTrue(
                    FlutterPluginUtils.kgpRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsBlock)
                )

                val libProjectBuildGradlePluginsBlock =
                    """
                    plugins {
                        id("com.android.library")
                        id("org.jetbrains.kotlin.android")
                    }
                    """.trimIndent()
                assertTrue(
                    FlutterPluginUtils.libPluginRegexKotlin.containsMatchIn(libProjectBuildGradlePluginsBlock)
                )
                assertTrue(
                    FlutterPluginUtils.kgpRegexKotlin.containsMatchIn(libProjectBuildGradlePluginsBlock)
                )

                assertTrue(
                    FlutterPluginUtils.libPluginRegexGroovy.containsMatchIn(libProjectBuildGradlePluginsBlock)
                )
                assertTrue(
                    FlutterPluginUtils.kgpRegexGroovy.containsMatchIn(libProjectBuildGradlePluginsBlock)
                )

                val appProjectBuildGradlePluginsBlockNoParens =
                    """
                    plugins {
                        id 'com.android.application'
                        id 'kotlin-android'
                    }
                    """.trimIndent()
                assertTrue(
                    FlutterPluginUtils.appPluginRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsBlockNoParens)
                )
                assertTrue(
                    FlutterPluginUtils.kgpRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsBlockNoParens)
                )

                assertFalse(
                    FlutterPluginUtils.appPluginRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsBlockNoParens)
                )
                assertFalse(
                    FlutterPluginUtils.kgpRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsBlockNoParens)
                )

                val appProjectBuildGradlePluginsBlockMixed =
                    """
                    plugins {
                        id 'com.android.application'
                        alias 'kotlin-android'
                    }
                    """.trimIndent()
                assertTrue(
                    FlutterPluginUtils.appPluginRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsBlockMixed)
                )
                assertTrue(
                    FlutterPluginUtils.kgpRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsBlockMixed)
                )

                assertFalse(
                    FlutterPluginUtils.appPluginRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsBlockMixed)
                )
                assertFalse(
                    FlutterPluginUtils.kgpRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsBlockMixed)
                )
            }

            @Test
            fun `Regexes fail when multiple plugins are applied`() {
                val kotlinSameLine =
                    """
                    plugins {
                        id("com.android.application") id("kotlin-android")
                    }
                    """.trimIndent()

                assertFalse(
                    FlutterPluginUtils.appPluginRegexKotlin.containsMatchIn(kotlinSameLine),
                    "Should fail: multi-id on one line"
                )
                assertFalse(
                    FlutterPluginUtils.kgpRegexKotlin.containsMatchIn(kotlinSameLine),
                    "Should fail: multi-id on one line"
                )

                val groovySameLine =
                    """
                    plugins {
                        id 'com.android.application' id 'kotlin-android'
                    }
                    """.trimIndent()

                assertFalse(
                    FlutterPluginUtils.appPluginRegexGroovy.containsMatchIn(groovySameLine),
                    "Should fail: multi-id on one line"
                )
                assertFalse(
                    FlutterPluginUtils.kgpRegexGroovy.containsMatchIn(groovySameLine),
                    "Should fail: multi-id on one line"
                )

                val appProjectBuildGradlePluginsCommentOnePlugin =
                    """
                    plugins {
                       id 'com.android.application'
                       // alias 'kotlin-android'
                    }
                    """.trimIndent()
                assertTrue(
                    FlutterPluginUtils.appPluginRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsCommentOnePlugin)
                )
                assertFalse(
                    FlutterPluginUtils.kgpRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsCommentOnePlugin)
                )

                assertFalse(
                    FlutterPluginUtils.appPluginRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsCommentOnePlugin)
                )
                assertFalse(
                    FlutterPluginUtils.kgpRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsCommentOnePlugin)
                )

                val appProjectBuildGradlePluginsComment =
                    """
                    // plugins {
                    //    id 'com.android.application'
                    //    alias 'kotlin-android'
                    // }
                    """.trimIndent()
                assertFalse(
                    FlutterPluginUtils.appPluginRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsComment)
                )
                assertFalse(
                    FlutterPluginUtils.kgpRegexGroovy.containsMatchIn(appProjectBuildGradlePluginsComment)
                )

                assertFalse(
                    FlutterPluginUtils.appPluginRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsComment)
                )
                assertFalse(
                    FlutterPluginUtils.kgpRegexKotlin.containsMatchIn(appProjectBuildGradlePluginsComment)
                )
            }
        }

        fun assertSingeLinePluginDetection(
            regex: Regex,
            pluginId: String,
            dslType: DslType
        ) {
            if (dslType == DslType.GROOVY) {
                assertTrue(regex.containsMatchIn("apply plugin: '$pluginId'"))
                assertTrue(regex.containsMatchIn("apply plugin: \"$pluginId\""))
                assertTrue(regex.containsMatchIn("plugins { id '$pluginId' }"))
                assertTrue(regex.containsMatchIn("plugins { id \"$pluginId\" }"))
                assertTrue(regex.containsMatchIn("plugins {\n  id '$pluginId'\n}"))
                assertTrue(regex.containsMatchIn("plugins { alias '$pluginId' }"))

                assertFalse(regex.containsMatchIn("apply plugin\n:'$pluginId'"), "Newline before colon failure")
                assertFalse(regex.containsMatchIn("plugins { id\n'$pluginId' }"), "newline before opening quote")
            }
            if (dslType == DslType.KOTLIN) {
                assertTrue(regex.containsMatchIn("plugins {\n  id(\"$pluginId\")\n}"))
                assertTrue(regex.containsMatchIn("plugins { id(\n'$pluginId'\n) }"))

                assertFalse(regex.containsMatchIn("plugins { id '$pluginId' }"), "Kotlin DSL requires parentheses")
                assertFalse(regex.containsMatchIn("apply plugin: '$pluginId'"), "Kotlin DSL does not use apply plugin: for AGP/KGP")
            }

            assertTrue(regex.containsMatchIn("plugins { id('$pluginId') }"))
            assertTrue(regex.containsMatchIn("plugins { id(\"$pluginId\") }"))
            assertTrue(regex.containsMatchIn("plugins { alias('$pluginId') }"))
            assertTrue(regex.containsMatchIn("plugins { alias(\"$pluginId\") }"))

            assertFalse(regex.containsMatchIn("// id '$pluginId'"), "Failed to ignore single line comment")
            assertFalse(regex.containsMatchIn("// id('$pluginId')"), "Failed to ignore single line comment")

            // Check newline constraints
            assertFalse(regex.containsMatchIn("plugins\n{ id('$pluginId') }"), "Newline before opening bracket should fail")
            assertFalse(regex.containsMatchIn("plugins { id\n('$pluginId') }"), "Newline before opening parentheses should fail")
            // Check spacing inside quotes
            assertFalse(regex.containsMatchIn("id ' $pluginId '"), "Should fail when there are spaces in quotes")
        }

        @Nested
        inner class GetSubprojectPluginStateTests {
            @Test
            fun `returns null if build file does not exist`() {
                val subproject = mockk<Project>()
                val file = mockk<File>()
                every { subproject.buildFile } returns file
                every { file.exists() } returns false

                val result = FlutterPluginUtils.getSubprojectPluginState(subproject)

                assertNull(result)
            }

            @Test
            fun `returns null if build file path contains ephemeral android directory`() {
                val subproject = mockk<Project>()
                val file = mockk<File>()
                every { subproject.buildFile } returns file
                every { file.exists() } returns true
                every { file.absolutePath } returns "/path/to/.android/build.gradle"

                val result = FlutterPluginUtils.getSubprojectPluginState(subproject)

                assertNull(result)
            }

            @Test
            fun `returns null and logs error when IOException is thrown during read`(
                @TempDir tempDir: Path
            ) {
                val subproject = mockk<Project>()
                // A directory exists but cannot be read as text, so readText() throws an
                // IOException (FileNotFoundException) on every platform. This avoids mocking
                // java.io.File, whose internal call order differs across JDK versions.
                val unreadableBuildFile = tempDir.resolve("build.gradle").toFile()
                assertTrue(unreadableBuildFile.mkdir())
                val mockLogger = mockk<Logger>(relaxed = true)

                every { subproject.buildFile } returns unreadableBuildFile
                every { subproject.projectDir } returns tempDir.toFile()
                every { subproject.logger } returns mockLogger

                val result = FlutterPluginUtils.getSubprojectPluginState(subproject)

                assertNull(result)
                verify(exactly = 1) {
                    mockLogger.error(
                        "Failed to read build file: ${unreadableBuildFile.absolutePath}",
                        any<IOException>()
                    )
                }
            }

            @Test
            fun `detects KGP and AGP in app subproject indicated by AGP app id in Groovy DSL`(
                @TempDir tempDir: Path
            ) {
                val buildFile = tempDir.resolve("build.gradle").toFile()
                writeBuildFile(
                    buildFile = buildFile,
                    imperativelyAppliedPlugins = listOf("com.android.application", "kotlin-android")
                )
                val subproject = mockk<Project>()
                every { subproject.buildFile } returns buildFile
                every { subproject.projectDir } returns tempDir.toFile()
                every { subproject.logger } returns mockk(relaxed = true)

                val state = FlutterPluginUtils.getSubprojectPluginState(subproject)

                assertNotNull(state)
                assertTrue(state.hasAppPlugin)
                assertTrue(state.hasKgpPlugin)
                assertFalse(state.hasLibPlugin)
            }

            @Test
            fun `detects KGP and AGP in library subproject indicated by AGP library id in Groovy DSL`(
                @TempDir tempDir: Path
            ) {
                val buildFile = tempDir.resolve("build.gradle").toFile()
                writeBuildFile(
                    buildFile = buildFile,
                    imperativelyAppliedPlugins = listOf("com.android.library", "kotlin-android")
                )
                val subproject = mockk<Project>()
                every { subproject.buildFile } returns buildFile
                every { subproject.projectDir } returns tempDir.toFile()
                every { subproject.logger } returns mockk(relaxed = true)

                val state = FlutterPluginUtils.getSubprojectPluginState(subproject)

                assertNotNull(state)
                assertFalse(state.hasAppPlugin)
                assertTrue(state.hasKgpPlugin)
                assertTrue(state.hasLibPlugin)
            }

            @Test
            fun `does not detect KGP or AGP in Groovy DSL`(
                @TempDir tempDir: Path
            ) {
                val buildFile = tempDir.resolve("build.gradle").toFile()
                writeBuildFile(
                    buildFile = buildFile,
                    imperativelyAppliedPlugins = listOf("java")
                )
                val subproject = mockk<Project>()
                every { subproject.buildFile } returns buildFile
                every { subproject.projectDir } returns tempDir.toFile()
                every { subproject.logger } returns mockk(relaxed = true)

                val state = FlutterPluginUtils.getSubprojectPluginState(subproject)

                assertNotNull(state)
                assertFalse(state.hasAppPlugin)
                assertFalse(state.hasKgpPlugin)
                assertFalse(state.hasLibPlugin)
            }

            @Test
            fun `detects KGP and AGP in app subproject indicated by AGP app id in Kotlin DSL`(
                @TempDir tempDir: Path
            ) {
                val buildFile = tempDir.resolve("build.gradle.kts").toFile()
                writeBuildFile(
                    buildFile = buildFile,
                    declarativelyAppliedPlugins = listOf("com.android.application", "org.jetbrains.kotlin.android")
                )
                val subproject = mockk<Project>()
                every { subproject.buildFile } returns buildFile
                every { subproject.projectDir } returns tempDir.toFile()
                every { subproject.logger } returns mockk(relaxed = true)

                val state = FlutterPluginUtils.getSubprojectPluginState(subproject)

                assertNotNull(state)
                assertTrue(state.hasAppPlugin)
                assertTrue(state.hasKgpPlugin)
                assertFalse(state.hasLibPlugin)
            }

            @Test
            fun `detects KGP and AGP in library subproject indicated by AGP library id in Kotlin DSL`(
                @TempDir tempDir: Path
            ) {
                val buildFile = tempDir.resolve("build.gradle.kts").toFile()
                writeBuildFile(
                    buildFile = buildFile,
                    declarativelyAppliedPlugins = listOf("com.android.library", "org.jetbrains.kotlin.android")
                )
                val subproject = mockk<Project>()
                every { subproject.buildFile } returns buildFile
                every { subproject.projectDir } returns tempDir.toFile()
                every { subproject.logger } returns mockk(relaxed = true)

                val state = FlutterPluginUtils.getSubprojectPluginState(subproject)

                assertNotNull(state)
                assertFalse(state.hasAppPlugin)
                assertTrue(state.hasKgpPlugin)
                assertTrue(state.hasLibPlugin)
            }

            @Test
            fun `does not detect KGP or AGP in Kotlin DSL`(
                @TempDir tempDir: Path
            ) {
                val buildFile = tempDir.resolve("build.gradle.kts").toFile()
                writeBuildFile(
                    buildFile = buildFile,
                    declarativelyAppliedPlugins = listOf("kotlin(\"jvm\") version \"1.9.0\"")
                )
                val subproject = mockk<Project>()
                every { subproject.buildFile } returns buildFile
                every { subproject.projectDir } returns tempDir.toFile()
                every { subproject.logger } returns mockk(relaxed = true)

                val state = FlutterPluginUtils.getSubprojectPluginState(subproject)

                assertNotNull(state)
                assertFalse(state.hasAppPlugin)
                assertFalse(state.hasKgpPlugin)
                assertFalse(state.hasLibPlugin)
            }
        }

        @Nested
        inner class DetectApplyingKotlinGradlePluginTests {
            private val rootProject = mockk<Project>()
            private val mockGradle = mockk<Gradle>()
            private val mockLogger = mockk<Logger>(relaxed = true)

            // This AGP version will should match the Flutter create template values.
            // In //packages/flutter_tools/lib/src/android/gradle_utils.dart
            private val templateAgpVersion = AndroidPluginVersion(9, 3, 1)

            // Any AGP version below 9, which does not support built-in Kotlin.
            private val agp8Version = AndroidPluginVersion(8, 13, 0)

            private fun mockBuiltInKotlinProperty(value: String?) {
                val mockProvider = mockk<Provider<String>>()
                every { mockProvider.orNull } returns value
                val mockProviders = mockk<ProviderFactory>()
                every { mockProviders.gradleProperty("android.builtInKotlin") } returns mockProvider
                every { rootProject.providers } returns mockProviders
                every { rootProject.findProperty("android.builtInKotlin") } returns value
            }

            @Nested
            inner class IsBuiltInKotlinEnabledTests {
                private fun setupProjectWithProperty(propertyValue: String?): Project {
                    val project = mockk<Project>()
                    every { project.rootProject } returns rootProject
                    every { project.providers } answers { rootProject.providers }
                    mockBuiltInKotlinProperty(propertyValue)
                    return project
                }

                @Test
                fun `returns false when AGP version is null`() {
                    val project = setupProjectWithProperty("true")

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(project, null)

                    assertFalse(result)
                }

                @Test
                fun `returns false when AGP is less than 9 and builtInKotlin is set to true`() {
                    val subproject = setupProjectWithProperty("true")

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(subproject, agp8Version)

                    assertFalse(result)
                }

                @Test
                fun `returns false when AGP is less than 9 and builtInKotlin is set to TRUE`() {
                    val subproject = setupProjectWithProperty("TRUE")

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(subproject, agp8Version)

                    assertFalse(result)
                }

                @Test
                fun `returns false when AGP is less than 9 and builtInKotlin is set to false`() {
                    val subproject = setupProjectWithProperty("false")

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(subproject, agp8Version)

                    assertFalse(result)
                }

                @Test
                fun `returns false when AGP is less than 9 and builtInKotlin is set to FALSE`() {
                    val subproject = setupProjectWithProperty("FALSE")

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(subproject, agp8Version)

                    assertFalse(result)
                }

                @Test
                fun `returns true when AGP is 9 or higher and builtInKotlin is set to true`() {
                    val subproject = setupProjectWithProperty("true")

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(subproject, templateAgpVersion)

                    assertTrue(result)
                }

                @Test
                fun `returns true when AGP is 9 or higher and builtInKotlin is set to TRUE`() {
                    val subproject = setupProjectWithProperty("TRUE")

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(subproject, templateAgpVersion)

                    assertTrue(result)
                }

                @Test
                fun `returns false when AGP is 9 or higher and builtInKotlin is set to false`() {
                    val subproject = setupProjectWithProperty("false")

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(subproject, templateAgpVersion)

                    assertFalse(result)
                }

                @Test
                fun `returns false when AGP is 9 or higher and builtInKotlin is set to FALSE`() {
                    val subproject = setupProjectWithProperty("FALSE")

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(subproject, templateAgpVersion)

                    assertFalse(result)
                }

                @Test
                fun `defaults to true when property is null and AGP is 9 or higher`() {
                    val subproject = setupProjectWithProperty(null)

                    val result = FlutterPluginUtils.isBuiltInKotlinEnabled(subproject, templateAgpVersion)

                    assertTrue(result)
                }
            }

            @BeforeEach
            fun setUp() {
                mockkObject(VersionFetcher)
            }

            @AfterEach
            fun tearDown() {
                unmockkObject(VersionFetcher)
            }

            private fun writeGradleProperties(
                rootDir: File,
                content: String
            ) {
                File(rootDir, "gradle.properties").apply {
                    createNewFile()
                    writeText(content)
                }
            }

            private fun createSubproject(
                tempDir: Path,
                projectName: String,
                declarativelyAppliedPlugins: List<String> = emptyList(),
                imperativelyAppliedPlugins: List<String> = emptyList()
            ): Project {
                val rootDir = tempDir.toFile()
                every { rootProject.file("gradle.properties") } returns File(rootDir, "gradle.properties")
                every { rootProject.projectDir } returns rootDir

                val projectDir = tempDir.resolve(projectName).toFile().apply { mkdirs() }
                val buildGradleFile = File(projectDir, "build.gradle")
                writeBuildFile(buildGradleFile, declarativelyAppliedPlugins, imperativelyAppliedPlugins)
                val pluginManager = mockk<PluginManager>(relaxed = true)
                val project = mockk<Project>()
                every { project.name } returns projectName
                every { project.projectDir } returns projectDir
                every { project.buildFile } returns buildGradleFile
                every { project.logger } returns mockLogger
                every { project.pluginManager } returns pluginManager
                every { project.rootProject } returns rootProject
                every { project.providers } answers { rootProject.providers }
                every { project.gradle } returns mockGradle
                every { project.findProperty(any()) } answers { rootProject.findProperty(arg(0)) }

                val pluginContainer = mockk<org.gradle.api.plugins.PluginContainer>(relaxed = true)
                every { pluginContainer.withId(any(), any()) } answers {
                    // Cast is required because star-projecting Action (a consumer) yields Action<Nothing>, making it unexecutable.
                    @Suppress("UNCHECKED_CAST")
                    val action = args[1] as Action<org.gradle.api.Plugin<*>>
                    action.execute(mockk(relaxed = true))
                }
                every { project.plugins } returns pluginContainer

                return project
            }

            private fun setupTest(
                tempDir: Path,
                agpVersion: AndroidPluginVersion,
                builtInKotlin: String?,
                appConfig: SubprojectConfig,
                pluginConfigs: List<SubprojectConfig>,
                captureActions: Boolean = true
            ): TestEnvironment {
                val rootDir = tempDir.toFile()
                if (builtInKotlin != null) {
                    writeGradleProperties(rootDir, "android.builtInKotlin=$builtInKotlin\n")
                } else {
                    writeGradleProperties(rootDir, "")
                }
                every { VersionFetcher.getAGPVersion(any()) } returns agpVersion

                val appProject =
                    createSubproject(
                        tempDir = tempDir,
                        projectName = appConfig.name,
                        declarativelyAppliedPlugins = appConfig.declarativelyAppliedPlugins,
                        imperativelyAppliedPlugins = appConfig.imperativelyAppliedPlugins
                    )

                val pluginProjects =
                    pluginConfigs.map { config ->
                        createSubproject(
                            tempDir = tempDir,
                            projectName = config.name,
                            declarativelyAppliedPlugins = config.declarativelyAppliedPlugins,
                            imperativelyAppliedPlugins = config.imperativelyAppliedPlugins
                        )
                    }

                val allProjects = setOf(appProject) + pluginProjects
                every { rootProject.subprojects } returns allProjects
                mockBuiltInKotlinProperty(builtInKotlin)

                val testProject = TestEnvironment(appProject, pluginProjects)

                if (captureActions) {
                    every { rootProject.subprojects(capture(testProject.subprojectsActionSlot)) } answers {
                        val action = firstArg<Action<Project>>()
                        allProjects.forEach { action.execute(it) }
                    }
                    every { mockGradle.projectsEvaluated(capture(testProject.projectsEvaluatedActionSlot)) } returns Unit
                }

                return testProject
            }

            private fun executeDetectApplyingKotlinGradlePlugin(testProject: TestEnvironment) {
                detectApplyingKotlinGradlePlugin(testProject.appProject)

                verify { rootProject.subprojects(any<Action<Project>>()) }

                if (testProject.projectsEvaluatedActionSlot.isCaptured) {
                    verify { mockGradle.projectsEvaluated(capture(testProject.projectsEvaluatedActionSlot)) }
                    testProject.projectsEvaluatedActionSlot.captured.execute(mockGradle)
                } else {
                    verify(exactly = 0) { mockGradle.projectsEvaluated(any<Action<Gradle>>()) }
                }
            }

            @Nested
            inner class BuiltInKotlinIsEnabledAndAgpIs9OrHigher {
                @Test
                fun `does not log nor apply KGP`(
                    @TempDir tempDir: Path
                ) {
                    val testProject =
                        setupTest(
                            tempDir = tempDir,
                            agpVersion = templateAgpVersion,
                            builtInKotlin = "true",
                            appConfig = SubprojectConfig("app", declarativelyAppliedPlugins = listOf("com.android.application")),
                            pluginConfigs = listOf(SubprojectConfig("plugin", declarativelyAppliedPlugins = listOf("com.android.library")))
                        )

                    detectApplyingKotlinGradlePlugin(testProject.appProject)

                    verify(exactly = 1) { rootProject.subprojects(any<Action<Project>>()) }
                    verify(exactly = 0) { testProject.appPluginManager.apply("kotlin-android") }
                    verify(exactly = 0) { testProject.plugin1Manager.apply("kotlin-android") }
                }

                @Test
                fun `does not log nor apply KGP when property is null`(
                    @TempDir tempDir: Path
                ) {
                    val testProject =
                        setupTest(
                            tempDir = tempDir,
                            agpVersion = templateAgpVersion,
                            builtInKotlin = null,
                            appConfig = SubprojectConfig("app", declarativelyAppliedPlugins = listOf("com.android.application")),
                            pluginConfigs = listOf(SubprojectConfig("plugin", declarativelyAppliedPlugins = listOf("com.android.library")))
                        )

                    detectApplyingKotlinGradlePlugin(testProject.appProject)

                    verify(exactly = 1) { rootProject.subprojects(any<Action<Project>>()) }
                    verify(exactly = 0) { testProject.appPluginManager.apply("kotlin-android") }
                    verify(exactly = 0) { testProject.plugin1Manager.apply("kotlin-android") }
                }
            }

            @Nested
            inner class BuiltInKotlinIsDisabled {
                @Nested
                inner class AgpIs9OrHigher {
                    @Test
                    fun `logs warning when KGP is only applied in app`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = templateAgpVersion,
                                builtInKotlin = "false",
                                appConfig =
                                    SubprojectConfig(
                                        "app",
                                        declarativelyAppliedPlugins = listOf("com.android.application", "kotlin-android")
                                    ),
                                pluginConfigs =
                                    listOf(
                                        SubprojectConfig("plugin", declarativelyAppliedPlugins = listOf("com.android.library"))
                                    )
                            )

                        executeDetectApplyingKotlinGradlePlugin(testProject)

                        verify {
                            mockLogger.error(
                                match {
                                    it.contains("WARNING: Your Android app project") &&
                                        it.contains("applies the Kotlin Gradle Plugin") &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS_FOR_APPS)
                                }
                            )
                        }

                        verify(exactly = 0) {
                            mockLogger.error(match { it.contains("WARNING: Your app uses the following plugins") })
                        }
                        val appPluginManager = testProject.appPluginManager
                        val plugin1Manager = testProject.plugin1Manager
                        verify(exactly = 0) { appPluginManager.apply("kotlin-android") }
                        verify(exactly = 1) { plugin1Manager.apply("kotlin-android") }
                    }

                    @Test
                    fun `logs warning when KGP is only applied in one plugin`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = templateAgpVersion,
                                builtInKotlin = "false",
                                appConfig = SubprojectConfig("app", declarativelyAppliedPlugins = listOf("com.android.application")),
                                pluginConfigs =
                                    listOf(
                                        SubprojectConfig(
                                            "plugin",
                                            declarativelyAppliedPlugins = listOf("com.android.library", "kotlin-android")
                                        )
                                    )
                            )

                        executeDetectApplyingKotlinGradlePlugin(testProject)

                        verify {
                            mockLogger.error(
                                match {
                                    it.contains("WARNING: Your app uses the following plugins") &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS_TO_REPORT_UNMIGRATED_PLUGINS) &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS_FOR_PLUGINS)
                                }
                            )
                        }

                        verify(exactly = 0) {
                            mockLogger.error(match { it.contains("WARNING: Your Android app project") })
                        }
                        val appPluginManager = testProject.appPluginManager
                        val plugin1Manager = testProject.plugin1Manager
                        verify(exactly = 1) { appPluginManager.apply("kotlin-android") }
                        verify(exactly = 0) { plugin1Manager.apply("kotlin-android") }
                    }

                    @Test
                    fun `logs warning when KGP is applied in both app and plugin`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = templateAgpVersion,
                                builtInKotlin = "false",
                                appConfig =
                                    SubprojectConfig(
                                        "app",
                                        declarativelyAppliedPlugins = listOf("com.android.application", "kotlin-android")
                                    ),
                                pluginConfigs =
                                    listOf(
                                        SubprojectConfig(
                                            "plugin",
                                            declarativelyAppliedPlugins = listOf("com.android.library", "kotlin-android")
                                        )
                                    )
                            )

                        executeDetectApplyingKotlinGradlePlugin(testProject)

                        verify {
                            mockLogger.error(
                                match {
                                    it.contains("WARNING: Your Android app project") &&
                                        it.contains("applies the Kotlin Gradle Plugin") &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS_FOR_APPS)
                                }
                            )
                        }

                        verify {
                            mockLogger.error(
                                match {
                                    it.contains("WARNING: Your app uses the following plugins") &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS_TO_REPORT_UNMIGRATED_PLUGINS) &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS_FOR_PLUGINS)
                                }
                            )
                        }

                        verify(exactly = 0) { testProject.appPluginManager.apply("kotlin-android") }
                        verify(exactly = 0) { testProject.plugin1Manager.apply("kotlin-android") }
                    }

                    @Test
                    fun `logs warning when KGP is imperatively applied in both app and plugins`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = templateAgpVersion,
                                builtInKotlin = "false",
                                appConfig =
                                    SubprojectConfig(
                                        "app",
                                        imperativelyAppliedPlugins =
                                            listOf(
                                                "com.android.application",
                                                "kotlin-android"
                                            )
                                    ),
                                pluginConfigs =
                                    listOf(
                                        SubprojectConfig(
                                            "plugin1",
                                            imperativelyAppliedPlugins =
                                                listOf(
                                                    "com.android.library",
                                                    "kotlin-android"
                                                )
                                        ),
                                        SubprojectConfig(
                                            "plugin2",
                                            imperativelyAppliedPlugins =
                                                listOf(
                                                    "com.android.library",
                                                    "kotlin-android"
                                                )
                                        )
                                    )
                            )

                        executeDetectApplyingKotlinGradlePlugin(testProject)

                        verify {
                            mockLogger.error(
                                match {
                                    it.contains("WARNING: Your Android app project") &&
                                        it.contains("applies the Kotlin Gradle Plugin") &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS_FOR_APPS)
                                }
                            )
                        }

                        verify {
                            mockLogger.error(
                                match {
                                    it.contains("WARNING: Your app uses the following plugins") &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS_TO_REPORT_UNMIGRATED_PLUGINS) &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS_FOR_PLUGINS)
                                }
                            )
                        }

                        verify(exactly = 0) { testProject.appPluginManager.apply("kotlin-android") }
                        verify(exactly = 0) { testProject.plugin1Manager.apply("kotlin-android") }
                        verify(exactly = 0) { testProject.plugin2Manager.apply("kotlin-android") }
                    }

                    @Test
                    fun `does not log when migrated`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = templateAgpVersion,
                                builtInKotlin = "false",
                                appConfig = SubprojectConfig("app", imperativelyAppliedPlugins = listOf("com.android.application")),
                                pluginConfigs =
                                    listOf(
                                        SubprojectConfig("plugin", imperativelyAppliedPlugins = listOf("com.android.library"))
                                    )
                            )

                        executeDetectApplyingKotlinGradlePlugin(testProject)

                        verify(exactly = 0) {
                            mockLogger.error(any())
                        }

                        val appPluginManager = testProject.appPluginManager
                        val plugin1Manager = testProject.plugin1Manager
                        verify(exactly = 1) { appPluginManager.apply("kotlin-android") }
                        verify(exactly = 1) { plugin1Manager.apply("kotlin-android") }
                    }

                    @Test
                    fun `logs quiet warning when KGP fails to apply`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = templateAgpVersion,
                                builtInKotlin = "false",
                                appConfig =
                                    SubprojectConfig(
                                        "app",
                                        declarativelyAppliedPlugins = listOf("com.android.application")
                                    ),
                                pluginConfigs =
                                    listOf(
                                        SubprojectConfig(
                                            "plugin",
                                            declarativelyAppliedPlugins = listOf("com.android.library")
                                        )
                                    )
                            )

                        val appPluginManager = testProject.appPluginManager
                        val plugin1Manager = testProject.plugin1Manager

                        every { appPluginManager.apply("kotlin-android") } throws UnknownPluginException("KGP not on classpath")
                        every { plugin1Manager.apply("kotlin-android") } throws UnknownPluginException("KGP not on classpath")

                        executeDetectApplyingKotlinGradlePlugin(testProject)

                        verify(exactly = 0) {
                            mockLogger.error(any())
                        }

                        verify {
                            mockLogger.quiet(
                                match {
                                    it.contains("Applying the Kotlin Android Plugin (KGP) was unsuccessful") &&
                                        it.contains("ensure KGP is declared in the root plugins block") &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS)
                                }
                            )
                        }
                    }

                    @Test
                    fun `propagates a KGP failure that is not a missing plugin`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = templateAgpVersion,
                                builtInKotlin = "false",
                                appConfig =
                                    SubprojectConfig(
                                        "app",
                                        declarativelyAppliedPlugins = listOf("com.android.application")
                                    ),
                                pluginConfigs = emptyList()
                            )
                        val kgpFailure = GradleException("KGP rejected android.newDsl=true")
                        every { testProject.appPluginManager.apply("kotlin-android") } throws kgpFailure

                        val thrown =
                            assertThrows<GradleException> {
                                detectApplyingKotlinGradlePlugin(testProject.appProject)
                            }

                        assertEquals(kgpFailure, thrown)
                        verify(exactly = 0) {
                            mockLogger.quiet(match { it.contains("KGP was not found on the classpath") })
                        }
                    }
                }

                @Nested
                inner class AgpIsLessThan9 {
                    @Test
                    fun `applies KGP without logging`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = agp8Version,
                                builtInKotlin = "false",
                                appConfig = SubprojectConfig("app", declarativelyAppliedPlugins = listOf("com.android.application")),
                                pluginConfigs =
                                    listOf(
                                        SubprojectConfig("plugin", declarativelyAppliedPlugins = listOf("com.android.library"))
                                    )
                            )

                        val appPluginManager = testProject.appPluginManager
                        val plugin1Manager = testProject.plugin1Manager

                        executeDetectApplyingKotlinGradlePlugin(testProject)

                        // No warnings should be logged because AGP version is < 9.
                        verify(exactly = 0) { mockLogger.error(any()) }

                        // KGP is still applied in case the entire project has been migrated.
                        verify(exactly = 1) { appPluginManager.apply("kotlin-android") }
                        verify(exactly = 1) { plugin1Manager.apply("kotlin-android") }
                    }

                    @Test
                    fun `does not re-apply KGP and does not log`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = agp8Version,
                                builtInKotlin = "false",
                                appConfig =
                                    SubprojectConfig(
                                        "app",
                                        declarativelyAppliedPlugins = listOf("com.android.application", "kotlin-android")
                                    ),
                                pluginConfigs =
                                    listOf(
                                        SubprojectConfig(
                                            "plugin",
                                            declarativelyAppliedPlugins = listOf("com.android.library", "kotlin-android")
                                        )
                                    )
                            )

                        val appPluginManager = testProject.appPluginManager
                        val plugin1Manager = testProject.plugin1Manager

                        executeDetectApplyingKotlinGradlePlugin(testProject)

                        // No warnings should be logged because AGP version is < 9.
                        verify(exactly = 0) { mockLogger.error(any()) }
                        verify(exactly = 0) { appPluginManager.apply("kotlin-android") }
                        verify(exactly = 0) { plugin1Manager.apply("kotlin-android") }
                    }

                    @Test
                    fun `logs quiet warning when KGP fails to apply`(
                        @TempDir tempDir: Path
                    ) {
                        val testProject =
                            setupTest(
                                tempDir = tempDir,
                                agpVersion = agp8Version,
                                builtInKotlin = "false",
                                appConfig =
                                    SubprojectConfig(
                                        "app",
                                        declarativelyAppliedPlugins = listOf("com.android.application")
                                    ),
                                pluginConfigs =
                                    listOf(
                                        SubprojectConfig(
                                            "plugin",
                                            declarativelyAppliedPlugins = listOf("com.android.library")
                                        )
                                    )
                            )

                        val appPluginManager = testProject.appPluginManager
                        val plugin1Manager = testProject.plugin1Manager

                        every { appPluginManager.apply("kotlin-android") } throws UnknownPluginException("KGP not on classpath")
                        every { plugin1Manager.apply("kotlin-android") } throws UnknownPluginException("KGP not on classpath")

                        executeDetectApplyingKotlinGradlePlugin(testProject)

                        verify(exactly = 0) {
                            mockLogger.error(any())
                        }

                        verify {
                            mockLogger.quiet(
                                match {
                                    it.contains("Applying the Kotlin Android Plugin (KGP) was unsuccessful") &&
                                        it.contains("ensure KGP is declared in the root plugins block") &&
                                        it.contains(BUILT_IN_KOTLIN_DOCS)
                                }
                            )
                        }
                    }
                }
            }
        }
    }

    private fun captureFinalizeDslAction(project: Project) =
        slot<(Any) -> Unit>().also { finalizeDslSlot ->
            val androidComponents =
                mockk<AndroidComponentsExtension<Any, VariantBuilder, Variant>>()
            every {
                project.extensions.findByType(AndroidComponentsExtension::class.java)
            } returns androidComponents as AndroidComponentsExtension<*, *, *>
            every { androidComponents.finalizeDsl(capture(finalizeDslSlot)) } returns Unit
        }

    // forceNdkDownload
    @Test
    fun `forceNdkDownload skips projects which are already configuring a native build`(
        @TempDir tempDir: Path
    ) {
        val fakeCmakeFile = tempDir.resolve("CMakeLists.txt").toFile().apply { createNewFile() }
        val project = mockk<Project>()
        val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project, cmakePath = fakeCmakeFile)

        FlutterPluginUtils.forceNdkDownload(project, "ignored")

        // Verifies the guard checked the cmake.path getter
        verify(exactly = 1) { mockCmake.path }
        // Verifies synthetic fallback was not configured (setter never invoked, buildTypes untouched)
        verify(exactly = 0) { mockCmake.path = any() }
        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
        verify(exactly = 0) { mockAndroidExtension.buildTypes }
    }

    @Test
    fun `forceNdkDownload skips projects which are already configuring an ndk-build`(
        @TempDir tempDir: Path
    ) {
        val fakeAndroidMkFile = tempDir.resolve("Android.mk").toFile().apply { createNewFile() }
        val project = mockk<Project>()
        val (mockAndroidExtension, mockCmake, mockNdkBuild) =
            setUpMockExternalNativeBuild(project, ndkBuildPath = fakeAndroidMkFile)

        FlutterPluginUtils.forceNdkDownload(project, "ignored")

        // Verifies the guard checked both cmake.path and ndkBuild.path getters
        verify(exactly = 1) { mockCmake.path }
        verify(exactly = 1) { mockNdkBuild.path }
        // Verifies synthetic fallback was not configured
        verify(exactly = 0) { mockCmake.path = any() }
        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
        verify(exactly = 0) { mockAndroidExtension.buildTypes }
    }

    @Test
    fun `forceNdkDownload installs a missing ndk when tool properties are provided`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val execActionSlot = slot<Action<ExecSpec>>()
        val mockExecSpec = mockk<ExecSpec>()
        val mockExecResult = mockk<ExecResult>()
        val mockExecOperations = mockk<ExecOperations>()
        val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns tempDir.toString()
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations
        every { mockExecOperations.exec(capture(execActionSlot)) } answers {
            execActionSlot.captured.execute(mockExecSpec)
            File(tempDir.toFile(), "ndk/29.0.13846066/source.properties").apply {
                parentFile.mkdirs()
                createNewFile()
            }
            mockExecResult
        }
        every { mockExecResult.assertNormalExitValue() } returns mockExecResult
        every { mockExecSpec.commandLine(any<List<String>>()) } returns mockExecSpec

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        finalizeDslSlot.captured.invoke(Any())

        verify(exactly = 1) { mockExecOperations.exec(any<Action<ExecSpec>>()) }
        verify {
            mockExecSpec.commandLine(
                listOf(
                    "/sdkmanager",
                    "--sdk_root=$tempDir",
                    "--install",
                    "ndk;29.0.13846066"
                )
            )
        }
        verify(exactly = 0) { mockCmake.path = any() }
        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
        verify(exactly = 0) { mockAndroidExtension.buildTypes }
    }

    @Test
    fun `forceNdkDownload quotes the ndk package when sdkmanager is a batch file`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val execActionSlot = slot<Action<ExecSpec>>()
        val mockExecSpec = mockk<ExecSpec>()
        val mockExecResult = mockk<ExecResult>()
        val mockExecOperations = mockk<ExecOperations>()
        val sdkManagerPath = """C:\Android\sdk\cmdline-tools\latest\bin\sdkmanager.bat"""
        setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns sdkManagerPath
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns tempDir.toString()
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations
        every { mockExecOperations.exec(capture(execActionSlot)) } answers {
            execActionSlot.captured.execute(mockExecSpec)
            File(tempDir.toFile(), "ndk/29.0.13846066/source.properties").apply {
                parentFile.mkdirs()
                createNewFile()
            }
            mockExecResult
        }
        every { mockExecResult.assertNormalExitValue() } returns mockExecResult
        every { mockExecSpec.commandLine(any<List<String>>()) } returns mockExecSpec

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        finalizeDslSlot.captured.invoke(Any())

        // cmd.exe splits unquoted arguments at ';', so a batch file would
        // receive `ndk` and the version as two separate packages.
        verify {
            mockExecSpec.commandLine(
                listOf(
                    sdkManagerPath,
                    "--sdk_root=$tempDir",
                    "--install",
                    "\"ndk;29.0.13846066\""
                )
            )
        }
    }

    @Test
    fun `forceNdkDownload skips sdkmanager install when the requested ndk is already installed`() {
        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val mockExecOperations = mockk<ExecOperations>()
        val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns "/sdk/root"
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns "29.0.13846066"
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        finalizeDslSlot.captured.invoke(Any())

        verify(exactly = 0) { mockExecOperations.exec(any<Action<ExecSpec>>()) }
        verify(exactly = 0) { mockCmake.path = any() }
        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
        verify(exactly = 0) { mockAndroidExtension.buildTypes }
    }

    @Test
    fun `forceNdkDownload does not overwrite native build configured before dsl finalization`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        var cmakePath: File? = null
        val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { mockCmake.path } answers { cmakePath }
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns "/sdk/root"
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        cmakePath = tempDir.resolve("CMakeLists.txt").toFile()
        finalizeDslSlot.captured.invoke(Any())

        verify(exactly = 0) { mockCmake.path = any() }
        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
        verify(exactly = 0) { mockAndroidExtension.buildTypes }
    }

    @Test
    fun `forceNdkDownload waits for finalized ndkVersion before checking installed versions`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val execActionSlot = slot<Action<ExecSpec>>()
        val mockExecSpec = mockk<ExecSpec>()
        val mockExecResult = mockk<ExecResult>()
        val mockExecOperations = mockk<ExecOperations>()
        var configuredNdkVersion = "26.3.11579264"
        val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project, ndkVersion = null)
        every { mockAndroidExtension.ndkVersion } answers { configuredNdkVersion }
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns tempDir.toString()
        every {
            project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS)
        } returns "26.3.11579264"
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations
        every { mockExecOperations.exec(capture(execActionSlot)) } answers {
            File(tempDir.toFile(), "ndk/27.3.13750724/source.properties").apply {
                parentFile.mkdirs()
                createNewFile()
            }
            mockExecResult
        }
        every { mockExecResult.assertNormalExitValue() } returns mockExecResult
        every { mockExecSpec.commandLine(any<List<String>>()) } returns mockExecSpec

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        configuredNdkVersion = "27.3.13750724"
        finalizeDslSlot.captured.invoke(Any())
        execActionSlot.captured.execute(mockExecSpec)

        verify(exactly = 1) { mockExecOperations.exec(any<Action<ExecSpec>>()) }
        verify {
            mockExecSpec.commandLine(
                listOf(
                    "/sdkmanager",
                    "--sdk_root=$tempDir",
                    "--install",
                    "ndk;27.3.13750724"
                )
            )
        }
        verify(exactly = 0) { mockCmake.path = any() }
        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
        verify(exactly = 0) { mockAndroidExtension.buildTypes }
    }

    @Test
    fun `forceNdkDownload skips fallback when sdkmanager is unavailable but the requested ndk is already installed`() {
        val project = mockk<Project>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns "/sdk/root"
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns "29.0.13846066"
        every { project.gradle.startParameter.taskNames } returns emptyList()

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        finalizeDslSlot.captured.invoke(Any())

        verify(exactly = 0) { mockCmake.path = any() }
        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
        verify(exactly = 0) { mockAndroidExtension.buildTypes }
    }

    @Test
    fun `forceNdkDownload throws when sdkmanager install does not produce the requested ndk`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val mockExecResult = mockk<ExecResult>()
        val mockExecOperations = mockk<ExecOperations>()
        val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns tempDir.toString()
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations
        every { mockExecOperations.exec(any<Action<ExecSpec>>()) } returns mockExecResult
        every { mockExecResult.assertNormalExitValue() } returns mockExecResult

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")

        assertThrows<GradleException> {
            finalizeDslSlot.captured.invoke(Any())
        }

        verify(exactly = 0) { mockCmake.path = any() }
        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
        verify(exactly = 0) { mockAndroidExtension.buildTypes }
    }

    @Test
    fun `forceNdkDownload skips when invoking the ndk metadata task`() {
        val project = mockk<Project>()
        val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project)
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns null
        every { project.gradle.startParameter.taskNames } returns listOf(FlutterPluginUtils.TASK_PRINT_NDK_VERSION)

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")

        verify(exactly = 0) { mockCmake.path = any() }
        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
        verify(exactly = 0) { mockAndroidExtension.buildTypes }
    }

    @Test
    fun `forceNdkDownload configures synthetic cmake fallback when AndroidComponentsExtension is missing`() {
        val project = mockk<Project>()
        val (_, mockCmake, _, cmakeArguments) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns "/sdk/root"
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.extensions.findByType(AndroidComponentsExtension::class.java) } returns null
        val basePath = "/base/path"

        FlutterPluginUtils.forceNdkDownload(project, basePath)

        verify(exactly = 1) {
            mockCmake.path = File("$basePath/packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt")
        }
        verify(exactly = 1) { mockCmake.buildStagingDirectory = any() }
        assertEquals(
            listOf("-Wno-dev", "--no-warn-unused-cli", "-DCMAKE_BUILD_TYPE=Debug"),
            cmakeArguments
        )
    }

    @Test
    fun `forceNdkDownload configures synthetic cmake fallback when tool properties are present but sdkmanager is unavailable`() {
        val project = mockk<Project>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val (_, mockCmake, _, cmakeArguments) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns "/sdk/root"
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        val basePath = "/base/path"

        FlutterPluginUtils.forceNdkDownload(project, basePath)
        finalizeDslSlot.captured.invoke(Any())

        verify(exactly = 1) {
            mockCmake.path = File("$basePath/packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt")
        }
        verify(exactly = 1) { mockCmake.buildStagingDirectory = any() }
        assertEquals(
            listOf("-Wno-dev", "--no-warn-unused-cli", "-DCMAKE_BUILD_TYPE=Debug"),
            cmakeArguments
        )
    }

    @Test
    fun `forceNdkDownload configures synthetic cmake fallback when Gradle is offline`() {
        val project = mockk<Project>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val (_, mockCmake, _, cmakeArguments) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns "/sdk/root"
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns true
        val basePath = "/base/path"

        FlutterPluginUtils.forceNdkDownload(project, basePath)
        finalizeDslSlot.captured.invoke(Any())

        verify(exactly = 1) {
            mockCmake.path = File("$basePath/packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt")
        }
        verify(exactly = 1) { mockCmake.buildStagingDirectory = any() }
        assertEquals(
            listOf("-Wno-dev", "--no-warn-unused-cli", "-DCMAKE_BUILD_TYPE=Debug"),
            cmakeArguments
        )
    }

    @Test
    fun `forceNdkDownload installs missing ndk with Android CLI when provided`(
        @TempDir tempDir: Path
    ) {
        for (cliPath in listOf("/opt/android", """C:\My Tools\android.exe""")) {
            val sdkDir = Files.createTempDirectory(tempDir, "sdk dir ").toFile()
            val project = mockk<ProjectInternal>()
            val finalizeDslSlot = captureFinalizeDslAction(project)
            val execActionSlot = slot<Action<ExecSpec>>()
            val mockExecSpec = mockk<ExecSpec>()
            val mockExecResult = mockk<ExecResult>()
            val mockExecOperations = mockk<ExecOperations>()
            val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
            // Use the literal property name here to guard against drift from gradle.dart.
            every { project.findProperty("flutter.internal.androidCliPath") } returns cliPath
            every { project.findProperty("flutter.androidSdkRoot") } returns sdkDir.path
            every { project.findProperty("flutter.installedNdkVersions") } returns ""
            every { project.gradle.startParameter.taskNames } returns emptyList()
            every { project.gradle.startParameter.isOffline } returns false
            every { project.serviceOf<ExecOperations>() } returns mockExecOperations
            every { mockExecOperations.exec(capture(execActionSlot)) } answers {
                execActionSlot.captured.execute(mockExecSpec)
                File(sdkDir, "ndk/29.0.13846066/source.properties").apply {
                    parentFile.mkdirs()
                    createNewFile()
                }
                mockExecResult
            }
            every { mockExecResult.assertNormalExitValue() } returns mockExecResult
            every { mockExecSpec.commandLine(any<List<String>>()) } returns mockExecSpec

            FlutterPluginUtils.forceNdkDownload(project, "/base/path")
            finalizeDslSlot.captured.invoke(Any())

            verify(exactly = 1) { mockExecOperations.exec(any<Action<ExecSpec>>()) }
            verify {
                mockExecSpec.commandLine(
                    listOf(
                        cliPath,
                        "--no-metrics",
                        "--sdk=${sdkDir.path}",
                        "sdk",
                        "install",
                        "ndk/29.0.13846066"
                    )
                )
            }
            verify(exactly = 0) { mockCmake.path = any() }
            verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
            verify(exactly = 0) { mockAndroidExtension.buildTypes }
        }
    }

    @Test
    fun `forceNdkDownload prefers Android CLI over sdkmanager when both are non-blank`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val execActionSlot = slot<Action<ExecSpec>>()
        val mockExecSpec = mockk<ExecSpec>()
        val mockExecResult = mockk<ExecResult>()
        val mockExecOperations = mockk<ExecOperations>()
        setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns "/opt/android"
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns tempDir.toString()
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations
        every { mockExecOperations.exec(capture(execActionSlot)) } answers {
            execActionSlot.captured.execute(mockExecSpec)
            File(tempDir.toFile(), "ndk/29.0.13846066/source.properties").apply {
                parentFile.mkdirs()
                createNewFile()
            }
            mockExecResult
        }
        every { mockExecResult.assertNormalExitValue() } returns mockExecResult
        every { mockExecSpec.commandLine(any<List<String>>()) } returns mockExecSpec

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        finalizeDslSlot.captured.invoke(Any())

        verify {
            mockExecSpec.commandLine(
                listOf(
                    "/opt/android",
                    "--no-metrics",
                    "--sdk=$tempDir",
                    "sdk",
                    "install",
                    "ndk/29.0.13846066"
                )
            )
        }
    }

    @Test
    fun `forceNdkDownload falls back to sdkmanager when Android CLI property is blank`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val execActionSlot = slot<Action<ExecSpec>>()
        val mockExecSpec = mockk<ExecSpec>()
        val mockExecResult = mockk<ExecResult>()
        val mockExecOperations = mockk<ExecOperations>()
        setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns "   "
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns tempDir.toString()
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations
        every { mockExecOperations.exec(capture(execActionSlot)) } answers {
            execActionSlot.captured.execute(mockExecSpec)
            File(tempDir.toFile(), "ndk/29.0.13846066/source.properties").apply {
                parentFile.mkdirs()
                createNewFile()
            }
            mockExecResult
        }
        every { mockExecResult.assertNormalExitValue() } returns mockExecResult
        every { mockExecSpec.commandLine(any<List<String>>()) } returns mockExecSpec

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        finalizeDslSlot.captured.invoke(Any())

        verify {
            mockExecSpec.commandLine(
                listOf(
                    "/sdkmanager",
                    "--sdk_root=$tempDir",
                    "--install",
                    "ndk;29.0.13846066"
                )
            )
        }
    }

    @Test
    fun `forceNdkDownload treats blank sdkmanager property as absent`() {
        val project = mockk<Project>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val (_, mockCmake, _, _) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "  "
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns "/sdk/root"
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        finalizeDslSlot.captured.invoke(Any())

        verify(exactly = 1) {
            mockCmake.path = File("/base/path/packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt")
        }
    }

    @Test
    fun `forceNdkDownload ignores blank sdk root and does not invoke Android CLI`() {
        for (blankRoot in listOf("", "   ")) {
            val project = mockk<ProjectInternal>()
            val mockExecOperations = mockk<ExecOperations>()
            val (_, mockCmake, _, _) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
            every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns "/opt/android"
            every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns blankRoot
            every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
            every { project.serviceOf<ExecOperations>() } returns mockExecOperations

            FlutterPluginUtils.forceNdkDownload(project, "/base/path")

            verify(exactly = 0) { mockExecOperations.exec(any<Action<ExecSpec>>()) }
            verify(exactly = 1) {
                mockCmake.path = File("/base/path/packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt")
            }
        }
    }

    @Test
    fun `forceNdkDownload normalizes dot segments in sdk root for Android CLI`(
        @TempDir tempDir: Path
    ) {
        val rawRoot = File(tempDir.toFile(), ".").path
        val expectedRoot = tempDir.toFile().normalize().path
        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val execActionSlot = slot<Action<ExecSpec>>()
        val mockExecSpec = mockk<ExecSpec>()
        val mockExecResult = mockk<ExecResult>()
        val mockExecOperations = mockk<ExecOperations>()
        setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns "/opt/android"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns rawRoot
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations
        every { mockExecOperations.exec(capture(execActionSlot)) } returns mockExecResult
        every { mockExecResult.assertNormalExitValue() } returns mockExecResult
        every { mockExecSpec.commandLine(any<List<String>>()) } returns mockExecSpec

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        val error =
            assertThrows<GradleException> {
                finalizeDslSlot.captured.invoke(Any())
            }
        execActionSlot.captured.execute(mockExecSpec)

        assertContains(error.message!!, "Android CLI did not install NDK 29.0.13846066 into $expectedRoot.")
        verify {
            mockExecSpec.commandLine(
                listOf(
                    "/opt/android",
                    "--no-metrics",
                    "--sdk=$expectedRoot",
                    "sdk",
                    "install",
                    "ndk/29.0.13846066"
                )
            )
        }
    }

    @Test
    fun `forceNdkDownload falls back when Android CLI sdk root has unresolvable dotdot`(
        @TempDir tempDir: Path
    ) {
        val unresolvableRoots = mutableListOf<String>()
        val isWindows = System.getProperty("os.name").lowercase().contains("win")
        if (!isWindows) {
            unresolvableRoots.add(File(tempDir.toFile(), "missing/..").path)
            val aliasDir = Files.createDirectories(tempDir.resolve("alias-broken"))
            val brokenLink = Files.createSymbolicLink(aliasDir.resolve("broken"), tempDir.resolve("nope"))
            unresolvableRoots.add(brokenLink.resolve("..").toString())
        } else {
            unresolvableRoots.add(File(tempDir.toFile(), "missing/sub/..").path)
        }
        for (rawRoot in unresolvableRoots) {
            val project = mockk<ProjectInternal>()
            val finalizeDslSlot = captureFinalizeDslAction(project)
            val mockLogger = mockk<Logger>()
            val mockExecOperations = mockk<ExecOperations>()
            val (_, mockCmake, _, _) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
            every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns "/opt/android"
            every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
            every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns rawRoot
            every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
            every { project.logger } returns mockLogger
            every { mockLogger.info(any<String>()) } just Runs
            every { project.gradle.startParameter.taskNames } returns emptyList()
            every { project.gradle.startParameter.isOffline } returns false
            every { project.serviceOf<ExecOperations>() } returns mockExecOperations

            FlutterPluginUtils.forceNdkDownload(project, "/base/path")
            finalizeDslSlot.captured.invoke(Any())

            verify(exactly = 0) { mockExecOperations.exec(any<Action<ExecSpec>>()) }
            verify(exactly = 1) {
                mockCmake.path = File("/base/path/packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt")
            }
        }
    }

    @Test
    fun `forceNdkDownload resolves canonical path for existing symlink dotdot sdk root`(
        @TempDir tempDir: Path
    ) {
        assumeFalse(System.getProperty("os.name").lowercase().contains("win"))
        val realRoot = Files.createDirectories(tempDir.resolve("real"))
        val realNested = Files.createDirectories(realRoot.resolve("nested"))
        val aliasDir = Files.createDirectories(tempDir.resolve("alias"))
        val symlink = Files.createSymbolicLink(aliasDir.resolve("link"), realNested)
        val rawRoot = symlink.resolve("..").toString()
        val expectedRoot = realRoot.toRealPath().toString()

        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val execActionSlot = slot<Action<ExecSpec>>()
        val mockExecSpec = mockk<ExecSpec>()
        val mockExecResult = mockk<ExecResult>()
        val mockExecOperations = mockk<ExecOperations>()
        setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns "/opt/android"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns rawRoot
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations
        every { mockExecOperations.exec(capture(execActionSlot)) } answers {
            execActionSlot.captured.execute(mockExecSpec)
            File(expectedRoot, "ndk/29.0.13846066/source.properties").apply {
                parentFile.mkdirs()
                createNewFile()
            }
            mockExecResult
        }
        every { mockExecResult.assertNormalExitValue() } returns mockExecResult
        every { mockExecSpec.commandLine(any<List<String>>()) } returns mockExecSpec

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        finalizeDslSlot.captured.invoke(Any())

        verify {
            mockExecSpec.commandLine(
                listOf(
                    "/opt/android",
                    "--no-metrics",
                    "--sdk=$expectedRoot",
                    "sdk",
                    "install",
                    "ndk/29.0.13846066"
                )
            )
        }
    }

    @Test
    fun `forceNdkDownload does not fall back to sdkmanager when Android CLI exits non-zero`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<ProjectInternal>()
        val finalizeDslSlot = captureFinalizeDslAction(project)
        val execActionSlot = slot<Action<ExecSpec>>()
        val mockExecSpec = mockk<ExecSpec>()
        val mockExecResult = mockk<ExecResult>()
        val mockExecOperations = mockk<ExecOperations>()
        val (_, mockCmake) = setUpMockExternalNativeBuild(project, ndkVersion = "29.0.13846066")
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns "/opt/android"
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns "/sdkmanager"
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns tempDir.toString()
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { project.gradle.startParameter.taskNames } returns emptyList()
        every { project.gradle.startParameter.isOffline } returns false
        every { project.serviceOf<ExecOperations>() } returns mockExecOperations
        every { mockExecOperations.exec(capture(execActionSlot)) } returns mockExecResult
        every { mockExecResult.assertNormalExitValue() } throws GradleException("exit 1")
        every { mockExecSpec.commandLine(any<List<String>>()) } returns mockExecSpec

        FlutterPluginUtils.forceNdkDownload(project, "/base/path")
        val error =
            assertThrows<GradleException> {
                finalizeDslSlot.captured.invoke(Any())
            }
        assertEquals("exit 1", error.message)
        execActionSlot.captured.execute(mockExecSpec)

        verify(exactly = 1) { mockExecOperations.exec(any<Action<ExecSpec>>()) }
        verify {
            mockExecSpec.commandLine(
                listOf(
                    "/opt/android",
                    "--no-metrics",
                    "--sdk=$tempDir",
                    "sdk",
                    "install",
                    "ndk/29.0.13846066"
                )
            )
        }
        verify(exactly = 0) { mockCmake.path = any() }
    }

    @Test
    fun `forceNdkDownload respects offline and already-installed when Android CLI is provided`(
        @TempDir tempDir: Path
    ) {
        // Use an unresolvable `..` root without stubbing `project.logger` to also
        // verify SDK root resolution is deferred until NDK installation is needed.
        val unresolvableRoot = File(tempDir.toFile(), "missing/sub/..").path

        val installedProject = mockk<ProjectInternal>()
        val installedSlot = captureFinalizeDslAction(installedProject)
        val installedExecOperations = mockk<ExecOperations>()
        val (_, installedCmake) = setUpMockExternalNativeBuild(installedProject, ndkVersion = "29.0.13846066")
        every { installedProject.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns "/opt/android"
        every { installedProject.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns unresolvableRoot
        every { installedProject.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns "29.0.13846066"
        every { installedProject.gradle.startParameter.taskNames } returns emptyList()
        every { installedProject.serviceOf<ExecOperations>() } returns installedExecOperations

        FlutterPluginUtils.forceNdkDownload(installedProject, "/base/path")
        installedSlot.captured.invoke(Any())
        verify(exactly = 0) { installedExecOperations.exec(any<Action<ExecSpec>>()) }
        verify(exactly = 0) { installedCmake.path = any() }

        val offlineProject = mockk<ProjectInternal>()
        val offlineSlot = captureFinalizeDslAction(offlineProject)
        val offlineExecOperations = mockk<ExecOperations>()
        val (_, offlineCmake) = setUpMockExternalNativeBuild(offlineProject, ndkVersion = "29.0.13846066")
        every { offlineProject.findProperty(FlutterPluginUtils.PROP_ANDROID_CLI_PATH) } returns "/opt/android"
        every { offlineProject.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns unresolvableRoot
        every { offlineProject.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns ""
        every { offlineProject.gradle.startParameter.taskNames } returns emptyList()
        every { offlineProject.gradle.startParameter.isOffline } returns true
        every { offlineProject.serviceOf<ExecOperations>() } returns offlineExecOperations

        FlutterPluginUtils.forceNdkDownload(offlineProject, "/base/path")
        offlineSlot.captured.invoke(Any())
        verify(exactly = 0) { offlineExecOperations.exec(any<Action<ExecSpec>>()) }
        verify(exactly = 1) {
            offlineCmake.path = File("/base/path/packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt")
        }
    }

    @Test
    fun `forceNdkDownload sets externalNativeBuild properties`() {
        val project = mockk<Project>()
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns null

        val (_, mockCmake, _, cmakeArguments) = setUpMockExternalNativeBuild(project)
        val basePath = "/base/path"

        FlutterPluginUtils.forceNdkDownload(project, basePath)

        verify(exactly = 1) { mockCmake.path }
        verify(exactly = 1) {
            mockCmake.path = File("$basePath/packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt")
        }
        verify(exactly = 1) { mockCmake.buildStagingDirectory = any() }
        assertEquals(
            listOf("-Wno-dev", "--no-warn-unused-cli", "-DCMAKE_BUILD_TYPE=Debug"),
            cmakeArguments
        )
    }

    @Test
    fun `forceNdkDownload configures cmake arguments for all build types`() {
        val project = mockk<Project>()
        every { project.findProperty(FlutterPluginUtils.PROP_SDK_MANAGER_PATH) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_ANDROID_SDK_ROOT) } returns null
        every { project.findProperty(FlutterPluginUtils.PROP_INSTALLED_NDK_VERSIONS) } returns null

        val debugArgs = mutableListOf<String>()
        val releaseArgs = mutableListOf<String>()
        val debugBuildType =
            mockk<ApplicationBuildType>(relaxed = true) {
                every { name } returns "debug"
                every { externalNativeBuild.cmake.arguments } returns debugArgs
            }
        val releaseBuildType =
            mockk<ApplicationBuildType>(relaxed = true) {
                every { name } returns "release"
                every { externalNativeBuild.cmake.arguments } returns releaseArgs
            }

        val (mockAndroidExtension, mockCmake) = setUpMockExternalNativeBuild(project)
        every { mockAndroidExtension.buildTypes.iterator() } answers {
            mutableListOf(debugBuildType, releaseBuildType).iterator()
        }
        val basePath = "/base/path"

        FlutterPluginUtils.forceNdkDownload(project, basePath)

        verify(exactly = 1) {
            mockCmake.path = File("$basePath/packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt")
        }
        verify(exactly = 1) { mockCmake.buildStagingDirectory = any() }
        assertEquals(listOf("-Wno-dev", "--no-warn-unused-cli", "-DCMAKE_BUILD_TYPE=debug"), debugArgs)
        assertEquals(listOf("-Wno-dev", "--no-warn-unused-cli", "-DCMAKE_BUILD_TYPE=release"), releaseArgs)
    }

    @Test
    fun `addTaskForPrintNdkVersion adds task for printing ndk version`() {
        val project = mockk<Project>(relaxed = true)
        val androidExtension = mockk<ApplicationExtension>()
        every { androidExtension.ndkVersion } returns "29.0.13846066"
        every { project.extensions.findByName("android") } returns androidExtension
        every { project.tasks.register(any(), eq(PrintTask::class.java), any()) } returns mockk()
        val captureSlot = slot<Action<PrintTask>>()

        FlutterPluginUtils.addTaskForPrintNdkVersion(project)

        verify { project.tasks.register("printNdkVersion", eq(PrintTask::class.java), capture(captureSlot)) }
        val mockPrintTask = mockk<PrintTask>(relaxed = true)
        captureSlot.captured.execute(mockPrintTask)

        verify {
            mockPrintTask.description = "Prints out the configured ndkVersion for this Android project"
        }
    }

    // isFlutterAppProject skipped as it is a wrapper for a single getter that we would have to mock

    // addFlutterDependencies
    @Test
    fun `addFlutterDependencies returns early if buildMode is not supported`() {
        val project = mockk<Project>()
        every { project.extraProperties } returns mockk()
        every { project.extensions.findByType(FlutterExtension::class.java) } returns FlutterExtension()
        every { project.file(any()) } returns mockk()
        val pluginHandler = PluginHandler(project)
        mockkObject(NativePluginLoaderReflectionBridge)
        every { NativePluginLoaderReflectionBridge.getPlugins(any(), any()) } returns pluginListWithoutDevDependency
        val buildType = mockk<ApplicationBuildType>()
        every { buildType.name } returns "debug"
        every { buildType.isDebuggable } returns true
        every { project.hasProperty("local-engine-repo") } returns true
        every { project.hasProperty("local-engine-build-mode") } returns true
        every { project.property("local-engine-build-mode") } returns "release"
        every { project.logger.quiet(any()) } returns Unit

        FlutterPluginUtils.addFlutterDependencies(
            project = project,
            buildType = buildType,
            pluginHandler = pluginHandler,
            engineVersion = "1.0.0-e0676b47c7550ecdc0f0c4fa759201449b2c5f23"
        )

        verify(exactly = 1) {
            project.logger.quiet(
                "Project does not support Flutter build mode: debug, " +
                    "skipping adding Flutter dependencies"
            )
        }
    }

    @Test
    fun `addFlutterDependencies adds libflutter dependency but not embedding dependency when is a flutter app`() {
        val project = mockk<Project>()
        every { project.extraProperties } returns mockk()
        every { project.extensions.findByType(FlutterExtension::class.java) } returns FlutterExtension()
        every { project.file(any()) } returns mockk()
        val pluginHandler = PluginHandler(project)
        mockkObject(NativePluginLoaderReflectionBridge)
        every { NativePluginLoaderReflectionBridge.getPlugins(any(), any()) } returns pluginListWithoutDevDependency
        val buildType = mockk<ApplicationBuildType>()
        val engineVersion = EXAMPLE_ENGINE_VERSION
        every { buildType.name } returns "debug"
        every { buildType.isDebuggable } returns true
        every { project.hasProperty("local-engine-repo") } returns false
        every { project.extensions.findByType(ApplicationExtension::class.java) } returns mockk<ApplicationExtension>()
        every { project.hasProperty("target-platform") } returns false
        every { project.configurations.named("api") } returns mockk()
        every { project.dependencies.add(any(), any()) } returns mockk()

        FlutterPluginUtils.addFlutterDependencies(
            project = project,
            buildType = buildType,
            pluginHandler = pluginHandler,
            engineVersion = engineVersion
        )

        verify(exactly = 3) { project.dependencies.add(any(), any()) }
        verify {
            project.dependencies.add(
                "debugApi",
                "io.flutter:armeabi_v7a_debug:$engineVersion"
            )
        }
        verify { project.dependencies.add("debugApi", "io.flutter:arm64_v8a_debug:$engineVersion") }
        verify { project.dependencies.add("debugApi", "io.flutter:x86_64_debug:$engineVersion") }
    }

    @Test
    fun `addFlutterDependencies adds libflutter and embedding dep when only dep is dev dep in release mode`() {
        val project = mockk<Project>()
        val pluginListWithSingleDevDependency = listOf(devDependency)
        every { project.extraProperties } returns mockk()
        every { project.extensions.findByType(FlutterExtension::class.java) } returns FlutterExtension()
        every { project.file(any()) } returns mockk()
        val pluginHandler = PluginHandler(project)
        mockkObject(NativePluginLoaderReflectionBridge)
        every { NativePluginLoaderReflectionBridge.getPlugins(any(), any()) } returns pluginListWithSingleDevDependency
        val buildType = mockk<ApplicationBuildType>()
        val engineVersion = EXAMPLE_ENGINE_VERSION
        every { buildType.name } returns "release"
        every { buildType.isDebuggable } returns false
        every { project.hasProperty("local-engine-repo") } returns false
        every { project.extensions.findByType(ApplicationExtension::class.java) } returns mockk<ApplicationExtension>()
        every { project.hasProperty("target-platform") } returns false
        every { project.configurations.named("api") } returns mockk()
        every { project.dependencies.add(any(), any()) } returns mockk()

        FlutterPluginUtils.addFlutterDependencies(
            project = project,
            buildType = buildType,
            pluginHandler = pluginHandler,
            engineVersion = engineVersion
        )

        verify(exactly = 4) { project.dependencies.add(any(), any()) }
        verify {
            project.dependencies.add(
                "releaseApi",
                "io.flutter:flutter_embedding_release:$engineVersion"
            )
        }
        verify {
            project.dependencies.add(
                "releaseApi",
                "io.flutter:armeabi_v7a_release:$engineVersion"
            )
        }
        verify {
            project.dependencies.add(
                "releaseApi",
                "io.flutter:arm64_v8a_release:$engineVersion"
            )
        }
        verify {
            project.dependencies.add(
                "releaseApi",
                "io.flutter:x86_64_release:$engineVersion"
            )
        }
    }

    @Test
    fun `addFlutterDependencies adds libflutter dep but not embedding dep when only dep is dev dep in debug mode`() {
        val project = mockk<Project>()
        val pluginListWithSingleDevDependency = listOf(devDependency)
        every { project.extraProperties } returns mockk()
        every { project.extensions.findByType(FlutterExtension::class.java) } returns FlutterExtension()
        every { project.file(any()) } returns mockk()
        val pluginHandler = PluginHandler(project)
        mockkObject(NativePluginLoaderReflectionBridge)
        every { NativePluginLoaderReflectionBridge.getPlugins(any(), any()) } returns pluginListWithSingleDevDependency
        val buildType = mockk<ApplicationBuildType>()
        val engineVersion = EXAMPLE_ENGINE_VERSION
        every { buildType.name } returns "debug"
        every { buildType.isDebuggable } returns true
        every { project.hasProperty("local-engine-repo") } returns false
        every { project.extensions.findByType(ApplicationExtension::class.java) } returns mockk<ApplicationExtension>()
        every { project.hasProperty("target-platform") } returns false
        every { project.configurations.named("api") } returns mockk()
        every { project.dependencies.add(any(), any()) } returns mockk()

        FlutterPluginUtils.addFlutterDependencies(
            project = project,
            buildType = buildType,
            pluginHandler = pluginHandler,
            engineVersion = engineVersion
        )

        verify(exactly = 3) { project.dependencies.add(any(), any()) }
        verify {
            project.dependencies.add(
                "debugApi",
                "io.flutter:armeabi_v7a_debug:$engineVersion"
            )
        }
        verify {
            project.dependencies.add(
                "debugApi",
                "io.flutter:arm64_v8a_debug:$engineVersion"
            )
        }
        verify {
            project.dependencies.add(
                "debugApi",
                "io.flutter:x86_64_debug:$engineVersion"
            )
        }
    }

    @Test
    fun `addTaskForJavaVersion adds task for Java version`() {
        val project = mockk<Project>()
        every { project.tasks.register(any(), eq(PrintTask::class.java), any()) } returns mockk()
        val captureSlot = slot<Action<PrintTask>>()

        FlutterPluginUtils.addTaskForJavaVersion(project)
        verify { project.tasks.register("javaVersion", eq(PrintTask::class.java), capture(captureSlot)) }

        val mockPrintTask = mockk<PrintTask>(relaxed = true)
        captureSlot.captured.execute(mockPrintTask)

        verify {
            mockPrintTask.description = "Print the current java version used by gradle. see: " +
                "https://docs.gradle.org/current/javadoc/org/gradle/api/JavaVersion.html"
        }
    }

    // addTaskForKGPVersion
    @Test
    fun `addTaskForKGPVersion adds task for KGP version`() {
        val project = mockk<Project>(relaxed = true)
        every { project.tasks.register(any(), eq(PrintTask::class.java), any()) } returns mockk()
        val captureSlot = slot<Action<PrintTask>>()

        mockkObject(VersionFetcher)
        every { VersionFetcher.getKGPVersion(project) } returns Version(2, 2, 0)

        try {
            FlutterPluginUtils.addTaskForKGPVersion(project)
            verify { project.tasks.register("kgpVersion", eq(PrintTask::class.java), capture(captureSlot)) }

            val mockPrintTask = mockk<PrintTask>(relaxed = true)
            captureSlot.captured.execute(mockPrintTask)

            verify {
                mockPrintTask.description = "Print the current kgp version used by the project."
            }
        } finally {
            io.mockk.unmockkObject(VersionFetcher)
        }
    }

    // addTaskForPrintBuildVariants
    @Test
    fun `addTaskForPrintBuildVariants adds task for printing build variants`() {
        val project = mockk<Project>()
        val androidComponents = mockk<AndroidComponentsExtension<*, *, *>>(relaxed = true)
        val listProperty = mockk<org.gradle.api.provider.ListProperty<String>>(relaxed = true)

        every { project.extensions } returns mockk()
        every { project.extensions.getByType(AndroidComponentsExtension::class.java) } returns androidComponents
        every { project.objects.listProperty(String::class.java) } returns listProperty
        every { project.tasks.register(any(), eq(PrintTask::class.java), any()) } returns mockk()

        val captureSlot = slot<Action<PrintTask>>()

        FlutterPluginUtils.addTaskForPrintBuildVariants(project)
        verify { project.tasks.register("printBuildVariants", eq(PrintTask::class.java), capture(captureSlot)) }

        val mockPrintTask = mockk<PrintTask>(relaxed = true)
        captureSlot.captured.execute(mockPrintTask)

        verify {
            mockPrintTask.description = "Prints out all build variants for this Android project"
        }
    }

    // addTasksForEnableHcppManifest
    @Test
    fun `addTasksForEnableHcppManifest skips module (library) projects`() {
        // Injecting into a library manifest would propagate into the host app's merged
        // manifest, where a conflicting explicit host value fails the build in the manifest
        // merger instead of taking priority. See addTasksForEnableHcppManifest.
        val project = mockk<Project>()
        every { project.extensions.findByType(ApplicationExtension::class.java) } returns null

        FlutterPluginUtils.addTasksForEnableHcppManifest(project)

        // The function must return before reading properties or registering any tasks.
        verify(exactly = 0) { project.findProperty(any()) }
        verify(exactly = 0) { project.tasks }
    }

    @Test
    fun `addTasksForEnableHcppManifest skips app projects when enable-hcpp is not true and no explicit flag passed`() {
        val project = mockk<Project>()
        every { project.extensions.findByType(ApplicationExtension::class.java) } returns mockk<ApplicationExtension>()
        every { project.findProperty(FlutterPluginUtils.PROP_ENABLE_HCPP) } returns "false"
        every { project.findProperty(FlutterPluginUtils.PROP_EXPLICIT_ENABLE_HCPP) } returns null

        FlutterPluginUtils.addTasksForEnableHcppManifest(project)

        verify(exactly = 0) { project.tasks }
    }

    /**
     * Sets up [project] as an application project with the given hcpp properties, and drives
     * [FlutterPluginUtils.addTasksForEnableHcppManifest] through a single "debug" variant.
     *
     * Returns the [EnableHcppManifestTask] the registration action was applied to, so callers can
     * verify how it was configured.
     */
    private fun registerHcppTaskForDebugVariant(
        enableHcppProperty: String,
        explicitEnableHcppProperty: String?
    ): EnableHcppManifestTask {
        val project = mockk<Project>(relaxed = true)
        val androidComponents = mockk<AndroidComponentsExtension<*, *, *>>()
        every { project.extensions.findByType(ApplicationExtension::class.java) } returns mockk<ApplicationExtension>()
        every { project.extensions.getByType(AndroidComponentsExtension::class.java) } returns androidComponents
        every { project.findProperty(FlutterPluginUtils.PROP_ENABLE_HCPP) } returns enableHcppProperty
        every {
            project.findProperty(FlutterPluginUtils.PROP_EXPLICIT_ENABLE_HCPP)
        } returns explicitEnableHcppProperty
        every { project.tasks.register(any(), eq(EnableHcppManifestTask::class.java), any()) } returns mockk(relaxed = true)

        // AGP's onVariants takes a defaulted selector, so selector().all() has to be stubbed for
        // the call to get through to the captured callback.
        every { androidComponents.selector() } returns mockk { every { all() } returns mockk() }
        val onVariantsSlot = slot<(Variant) -> Unit>()
        every { androidComponents.onVariants(any(), capture(onVariantsSlot)) } answers {
            onVariantsSlot.captured.invoke(mockk<Variant>(relaxed = true) { every { name } returns "debug" })
        }

        FlutterPluginUtils.addTasksForEnableHcppManifest(project)

        val configureSlot = slot<Action<EnableHcppManifestTask>>()
        verify(exactly = 1) {
            project.tasks.register(
                "enableHcppInManifestDebug",
                eq(EnableHcppManifestTask::class.java),
                capture(configureSlot)
            )
        }
        val task = mockk<EnableHcppManifestTask>(relaxed = true)
        configureSlot.captured.execute(task)
        return task
    }

    @Test
    fun `addTasksForEnableHcppManifest registers manifest transform on app projects when enable-hcpp is true`() {
        val task = registerHcppTaskForDebugVariant(enableHcppProperty = "true", explicitEnableHcppProperty = null)

        verify(exactly = 1) { task.requestedEnableHcpp.set(true) }
        // Without an explicit flag there is nothing to warn about, so the task must not be told
        // to compare against one.
        verify(exactly = 0) { task.explicitEnableHcpp.set(any<Boolean>()) }
    }

    @Test
    fun `addTasksForEnableHcppManifest registers manifest transform when explicit-enable-hcpp is present even if enable-hcpp is false`() {
        val task = registerHcppTaskForDebugVariant(enableHcppProperty = "false", explicitEnableHcppProperty = "false")

        // Nothing is injected, but the task still runs so that it can warn when the manifest
        // explicitly disagrees with --no-enable-hcpp.
        verify(exactly = 1) { task.requestedEnableHcpp.set(false) }
        verify(exactly = 1) { task.explicitEnableHcpp.set(false) }
    }
}
