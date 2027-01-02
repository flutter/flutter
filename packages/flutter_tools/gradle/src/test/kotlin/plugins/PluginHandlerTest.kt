// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package com.flutter.gradle.plugins

import com.android.build.api.dsl.ApplicationBuildType
import com.android.build.api.dsl.Cmake
import com.android.build.api.dsl.ExternalNativeBuild
import com.android.build.api.dsl.LibraryBuildType
import com.flutter.gradle.FlutterExtension
import com.flutter.gradle.FlutterPluginUtilsTest.Companion.EXAMPLE_ENGINE_VERSION
import com.flutter.gradle.FlutterPluginUtilsTest.Companion.cameraDependency
import com.flutter.gradle.FlutterPluginUtilsTest.Companion.flutterPluginAndroidLifecycleDependency
import com.flutter.gradle.FlutterPluginUtilsTest.Companion.pluginListWithDevDependency
import com.flutter.gradle.FlutterPluginUtilsTest.Companion.pluginListWithoutDevDependency
import com.flutter.gradle.NativePluginLoaderReflectionBridge
import com.flutter.gradle.testing.setUpMockAndroidExtension
import com.flutter.gradle.testing.setUpMockLibraryAndroidExtension
import io.mockk.called
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.slot
import io.mockk.verify
import org.gradle.api.Action
import org.gradle.api.NamedDomainObjectContainer
import org.gradle.api.Project
import org.gradle.api.logging.Logger
import org.jetbrains.kotlin.gradle.plugin.extraProperties
import org.junit.jupiter.api.assertThrows
import org.junit.jupiter.api.io.TempDir
import java.io.File
import java.nio.file.Path
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class PluginHandlerTest {
    // getPluginListWithoutDevDependencies
    @Test
    fun `getPluginListWithoutDevDependencies removes dev dependencies from list`() {
        val project = mockk<Project>()
        val pluginHandler = PluginHandler(project)
        mockkObject(NativePluginLoaderReflectionBridge)
        every {
            NativePluginLoaderReflectionBridge.getPlugins(
                any(),
                any()
            )
        } returns pluginListWithDevDependency
        every { project.extraProperties } returns mockk()
        every { project.extensions.findByType(FlutterExtension::class.java) } returns FlutterExtension()
        every { project.file(any()) } returns mockk()

        val result = pluginHandler.getPluginListWithoutDevDependencies()
        assertEquals(pluginListWithoutDevDependency, result)
    }

    @Test
    fun `getPluginListWithoutDevDependencies does not modify list without dev dependencies`() {
        val project = mockk<Project>()
        val pluginHandler = PluginHandler(project)
        mockkObject(NativePluginLoaderReflectionBridge)
        every {
            NativePluginLoaderReflectionBridge.getPlugins(
                any(),
                any()
            )
        } returns pluginListWithoutDevDependency
        every { project.extraProperties } returns mockk()
        every { project.extensions.findByType(FlutterExtension::class.java) } returns FlutterExtension()
        every { project.file(any()) } returns mockk()

        val result = pluginHandler.getPluginListWithoutDevDependencies()
        assertEquals(pluginListWithoutDevDependency, result)
    }

    // pluginSupportsAndroidPlatform
    @Test
    fun `pluginSupportsAndroidPlatform returns true when android directory exists with gradle build file`(
        @TempDir tempDir: Path
    ) {
        val projectDir = tempDir.resolve("my-plugin")
        projectDir.toFile().mkdirs()

        val androidDir = tempDir.resolve("android")
        androidDir.toFile().mkdirs()
        File(androidDir.toFile(), "build.gradle").createNewFile()

        val mockProject =
            mockk<Project> {
                every { this@mockk.projectDir } returns projectDir.toFile()
            }

        assertTrue {
            PluginHandler.pluginSupportsAndroidPlatform(mockProject)
        }
    }

    @Test
    fun `pluginSupportsAndroidPlatform returns false when gradle build file does not exist`(
        @TempDir tempDir: Path
    ) {
        val projectDir = tempDir.resolve("my-plugin")
        projectDir.toFile().mkdirs()

        val mockProject =
            mockk<Project> {
                every { this@mockk.projectDir } returns projectDir.toFile()
            }

        assertFalse {
            PluginHandler.pluginSupportsAndroidPlatform(mockProject)
        }
    }

    @Test
    fun `configurePlugins throws IllegalArgumentException when plugin has no name`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val mockLogger = mockk<Logger>()
        every { project.logger } returns mockLogger

        setupMockProjectDir(project, tempDir)

        val pluginWithoutName: MutableMap<String?, Any?> = cameraDependency.toMutableMap()
        pluginWithoutName.remove("name")
        setupMockPluginLoader(project, listOf(pluginWithoutName))

        val pluginHandler = PluginHandler(project)
        assertThrows<IllegalArgumentException> {
            pluginHandler.configurePlugins(
                engineVersionValue = EXAMPLE_ENGINE_VERSION
            )
        }
    }

    @Test
    fun `configurePlugins adds plugin project and configures its dependencies`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val pluginProject = mockk<Project>()
        val pluginDependencyProject = mockk<Project>()
        val mockBuildType =
            mockk<ApplicationBuildType> {
                every { name } returns "debug"
                every { isDebuggable } returns true
                every { matchingFallbacks } returns mutableListOf()
            }
        val mockLogger = mockk<Logger>()
        every { project.logger } returns mockLogger

        setupMockProjectDir(project, tempDir)
        setupMockPluginProject(
            project,
            pluginProject,
            dependencyProject = pluginDependencyProject
        )

        setUpMockAndroidExtension(project, compileSdk = 35, buildTypes = listOf(mockBuildType))
        setUpMockLibraryAndroidExtension(pluginProject, compileSdk = 35)

        val captureActionSlot = slot<Action<Project>>()
        val capturePluginActionSlot = mutableListOf<Action<Project>>()

        val pluginWithDependencies: MutableMap<String?, Any?> = cameraDependency.toMutableMap()
        pluginWithDependencies["dependencies"] =
            listOf(flutterPluginAndroidLifecycleDependency["name"])
        setupMockPluginLoader(project, listOf(pluginWithDependencies))

        val pluginHandler = PluginHandler(project)
        pluginHandler.configurePlugins(
            engineVersionValue = EXAMPLE_ENGINE_VERSION
        )

        verify { project.afterEvaluate(capture(captureActionSlot)) }
        verify { pluginProject.afterEvaluate(capture(capturePluginActionSlot)) }
        captureActionSlot.captured.execute(project)
        capturePluginActionSlot[0].execute(pluginProject)
        capturePluginActionSlot[1].execute(pluginProject)

        verify { pluginProject.extensions.create("flutter", FlutterExtension::class.java) }
        verify {
            pluginProject.dependencies.add(
                "debugApi",
                "io.flutter:flutter_embedding_debug:$EXAMPLE_ENGINE_VERSION"
            )
        }
        verify { project.dependencies.add("debugApi", pluginProject) }
        verify { mockLogger wasNot called }
        verify { pluginProject.dependencies.add("implementation", pluginDependencyProject) }
    }

    @Test
    fun `configurePlugins throws IllegalArgumentException when plugin has null dependencies`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val pluginProject = mockk<Project>()
        val mockBuildType =
            mockk<ApplicationBuildType> {
                every { name } returns "debug"
                every { isDebuggable } returns true
                every { matchingFallbacks } returns mutableListOf()
            }
        every { project.logger } returns mockk(relaxed = true)

        setupMockProjectDir(project, tempDir)
        setupMockPluginProject(project, pluginProject)
        setUpMockAndroidExtension(project, compileSdk = 35, buildTypes = listOf(mockBuildType))
        setUpMockLibraryAndroidExtension(pluginProject, compileSdk = 35)

        val pluginWithNullDependencies: MutableMap<String?, Any?> = cameraDependency.toMutableMap()
        pluginWithNullDependencies["dependencies"] = null
        setupMockPluginLoader(project, listOf(pluginWithNullDependencies))

        val pluginHandler = PluginHandler(project)
        assertThrows<IllegalArgumentException> {
            pluginHandler.configurePlugins(
                engineVersionValue = EXAMPLE_ENGINE_VERSION
            )
        }
    }

    @Test
    fun `configurePlugins copies only library build type properties onto plugin build types`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val pluginProject = mockk<Project>()
        val appBuildType =
            mockk<ApplicationBuildType> {
                every { name } returns "staging"
                every { isDebuggable } returns true
                every { isMinifyEnabled } returns true
                every { matchingFallbacks } returns mutableListOf("debug")
            }
        every { project.logger } returns mockk(relaxed = true)

        setupMockProjectDir(project, tempDir)
        setupMockPluginProject(project, pluginProject)

        val pluginProjectBuildTypes = mockk<NamedDomainObjectContainer<LibraryBuildType>>(relaxed = true)
        val mockLibraryExtension = setUpMockLibraryAndroidExtension(pluginProject)
        every { mockLibraryExtension.buildTypes } returns pluginProjectBuildTypes

        setUpMockAndroidExtension(project, compileSdk = 35, buildTypes = listOf(appBuildType))
        setupMockPluginLoader(project, listOf(cameraDependency))

        every { pluginProjectBuildTypes.findByName("staging") } returns null
        // AGP uses one build type class for every module type, so a library build type is
        // also an ApplicationBuildType.
        val createdBuildType =
            mockk<LibraryBuildType>(relaxed = true, moreInterfaces = arrayOf(ApplicationBuildType::class))
        val createdMatchingFallbacks = mutableListOf<String>()
        every { createdBuildType.matchingFallbacks } returns createdMatchingFallbacks
        val createActionSlot = slot<Action<LibraryBuildType>>()
        every {
            pluginProjectBuildTypes.create("staging", capture(createActionSlot))
        } returns createdBuildType

        val pluginHandler = PluginHandler(project)
        pluginHandler.configurePlugins(
            engineVersionValue = EXAMPLE_ENGINE_VERSION
        )

        val capturePluginActionSlot = mutableListOf<Action<Project>>()
        verify { pluginProject.afterEvaluate(capture(capturePluginActionSlot)) }
        capturePluginActionSlot.forEach { it.execute(pluginProject) }

        createActionSlot.captured.execute(createdBuildType)
        // initWith would also copy app-only properties, such as applicationIdSuffix and
        // isShrinkResources, that AGP rejects in a library.
        verify(exactly = 0) { createdBuildType.initWith(any()) }
        // A minified library would strip the plugin classes that the app uses.
        verify(exactly = 0) { createdBuildType.isMinifyEnabled = any() }
        verify { (createdBuildType as ApplicationBuildType).isDebuggable = true }
        assertEquals(listOf("debug"), createdMatchingFallbacks)
        // The custom debuggable build type maps to the debug engine artifacts.
        verify {
            pluginProject.dependencies.add(
                "stagingApi",
                "io.flutter:flutter_embedding_debug:$EXAMPLE_ENGINE_VERSION"
            )
        }
    }

    @Test
    fun `configurePlugins warns when a plugin build type cannot copy isDebuggable`(
        @TempDir tempDir: Path
    ) {
        val logger = configurePluginWithLibraryOnlyBuildType(tempDir, appBuildTypeIsDebuggable = true)

        verify {
            logger.quiet(
                match {
                    it.contains("camera") &&
                        it.contains("qa") &&
                        it.contains("debuggable") &&
                        it.contains("https://github.com/flutter/flutter/issues/new/choose")
                }
            )
        }
    }

    @Test
    fun `configurePlugins does not warn when a non-debuggable build type cannot copy isDebuggable`(
        @TempDir tempDir: Path
    ) {
        val logger = configurePluginWithLibraryOnlyBuildType(tempDir, appBuildTypeIsDebuggable = false)

        // A plugin build type is non-debuggable by default, so no value is lost.
        verify(exactly = 0) { logger.quiet(match { it.contains("debuggable") }) }
    }

    /**
     * Copies an app build type named `qa` onto the camera plugin, whose build types
     * implement only [LibraryBuildType] and so have no isDebuggable setter.
     *
     * Returns the app project's logger.
     */
    private fun configurePluginWithLibraryOnlyBuildType(
        tempDir: Path,
        appBuildTypeIsDebuggable: Boolean
    ): Logger {
        val project = mockk<Project>()
        val pluginProject = mockk<Project>()
        val appBuildType =
            mockk<ApplicationBuildType> {
                every { name } returns "qa"
                every { isDebuggable } returns appBuildTypeIsDebuggable
                every { matchingFallbacks } returns mutableListOf()
            }
        val mockLogger = mockk<Logger>(relaxed = true)
        every { project.logger } returns mockLogger

        setupMockProjectDir(project, tempDir)
        setupMockPluginProject(project, pluginProject)
        every { pluginProject.name } returns "camera"

        val pluginProjectBuildTypes = mockk<NamedDomainObjectContainer<LibraryBuildType>>(relaxed = true)
        val mockLibraryExtension = setUpMockLibraryAndroidExtension(pluginProject)
        every { mockLibraryExtension.buildTypes } returns pluginProjectBuildTypes

        setUpMockAndroidExtension(project, compileSdk = 35, buildTypes = listOf(appBuildType))
        setupMockPluginLoader(project, listOf(cameraDependency))

        every { pluginProjectBuildTypes.findByName("qa") } returns null
        val createdBuildType =
            mockk<LibraryBuildType>(relaxed = true) {
                every { name } returns "qa"
                every { matchingFallbacks } returns mutableListOf()
            }
        val createActionSlot = slot<Action<LibraryBuildType>>()
        every {
            pluginProjectBuildTypes.create("qa", capture(createActionSlot))
        } returns createdBuildType

        val pluginHandler = PluginHandler(project)
        pluginHandler.configurePlugins(
            engineVersionValue = EXAMPLE_ENGINE_VERSION
        )

        val capturePluginActionSlot = mutableListOf<Action<Project>>()
        verify { pluginProject.afterEvaluate(capture(capturePluginActionSlot)) }
        capturePluginActionSlot.forEach { it.execute(pluginProject) }

        createActionSlot.captured.execute(createdBuildType)
        return mockLogger
    }

    @Test
    fun `configurePlugins skips creating build types that already exist on the plugin project`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val pluginProject = mockk<Project>()
        val appBuildType =
            mockk<ApplicationBuildType> {
                every { name } returns "staging"
                every { isDebuggable } returns true
            }
        val existingPluginBuildType =
            mockk<LibraryBuildType> {
                every { name } returns "staging"
            }
        every { project.logger } returns mockk(relaxed = true)

        setupMockProjectDir(project, tempDir)
        setupMockPluginProject(project, pluginProject)

        val pluginProjectBuildTypes = mockk<NamedDomainObjectContainer<LibraryBuildType>>(relaxed = true)
        val mockLibraryExtension = setUpMockLibraryAndroidExtension(pluginProject)
        every { mockLibraryExtension.buildTypes } returns pluginProjectBuildTypes

        setUpMockAndroidExtension(project, compileSdk = 35, buildTypes = listOf(appBuildType))
        setupMockPluginLoader(project, listOf(cameraDependency))

        every { pluginProjectBuildTypes.findByName("staging") } returns existingPluginBuildType

        val pluginHandler = PluginHandler(project)
        pluginHandler.configurePlugins(
            engineVersionValue = EXAMPLE_ENGINE_VERSION
        )

        val capturePluginActionSlot = mutableListOf<Action<Project>>()
        verify { pluginProject.afterEvaluate(capture(capturePluginActionSlot)) }
        capturePluginActionSlot.forEach { it.execute(pluginProject) }

        verify(exactly = 0) { pluginProjectBuildTypes.create(any(), any<Action<LibraryBuildType>>()) }
    }

    @Test
    fun `configurePlugins logs warning when plugin compileSdk is higher than project compileSdk`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val pluginProject = mockk<Project>()
        val mockBuildType =
            mockk<ApplicationBuildType> {
                every { name } returns "debug"
                every { isDebuggable } returns true
                every { matchingFallbacks } returns mutableListOf()
            }
        val mockLogger = mockk<Logger>(relaxed = true)
        every { project.logger } returns mockLogger

        setupMockProjectDir(project, tempDir)
        setupMockPluginProject(project, pluginProject)
        setUpMockAndroidExtension(project, compileSdk = 34, buildTypes = listOf(mockBuildType))
        setUpMockLibraryAndroidExtension(pluginProject, compileSdk = 35)
        setupMockPluginLoader(project, listOf(cameraDependency))

        val capturePluginActionSlot = mutableListOf<Action<Project>>()

        val pluginHandler = PluginHandler(project)
        pluginHandler.configurePlugins(
            engineVersionValue = EXAMPLE_ENGINE_VERSION
        )

        verify { pluginProject.afterEvaluate(capture(capturePluginActionSlot)) }
        capturePluginActionSlot.forEach { it.execute(pluginProject) }

        verify {
            mockLogger.quiet(
                match { message ->
                    message.contains("The plugin camera_android_camerax requires Android SDK version 35 or higher")
                }
            )
        }
    }

    @Test
    fun `configurePlugins relocates plugin cmake staging directory out of the plugin project`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val pluginProject = mockk<Project>()
        val mockBuildType =
            mockk<ApplicationBuildType> {
                every { name } returns "debug"
                every { isDebuggable } returns true
                every { matchingFallbacks } returns mutableListOf()
            }
        every { project.logger } returns mockk(relaxed = true)

        setupMockProjectDir(project, tempDir)
        setupMockPluginProject(project, pluginProject)
        every { project.rootDir } returns tempDir.toFile()
        every { pluginProject.name } returns cameraDependency["name"] as String

        val mockLibraryExtension = setUpMockLibraryAndroidExtension(pluginProject, compileSdk = 35)
        val mockCmake =
            mockk<Cmake>(relaxed = true) {
                every { path } returns File("src/CMakeLists.txt")
                every { buildStagingDirectory } returns null
            }
        every { mockLibraryExtension.externalNativeBuild } returns
            mockk<ExternalNativeBuild> {
                every { cmake } returns mockCmake
            }

        setUpMockAndroidExtension(project, compileSdk = 35, buildTypes = listOf(mockBuildType))
        setupMockPluginLoader(project, listOf(cameraDependency))

        val pluginHandler = PluginHandler(project)
        pluginHandler.configurePlugins(
            engineVersionValue = EXAMPLE_ENGINE_VERSION
        )

        val capturePluginActionSlot = mutableListOf<Action<Project>>()
        verify { pluginProject.afterEvaluate(capture(capturePluginActionSlot)) }
        capturePluginActionSlot.forEach { it.execute(pluginProject) }

        verify {
            mockCmake.buildStagingDirectory =
                File(tempDir.toFile(), ".cxx/${cameraDependency["name"]}")
        }
    }

    @Test
    fun `configurePlugins preserves an explicitly configured plugin cmake staging directory`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val pluginProject = mockk<Project>()
        val mockBuildType =
            mockk<ApplicationBuildType> {
                every { name } returns "debug"
                every { isDebuggable } returns true
                every { matchingFallbacks } returns mutableListOf()
            }
        every { project.logger } returns mockk(relaxed = true)

        setupMockProjectDir(project, tempDir)
        setupMockPluginProject(project, pluginProject)
        every { project.rootDir } returns tempDir.toFile()
        every { pluginProject.name } returns cameraDependency["name"] as String

        val mockLibraryExtension = setUpMockLibraryAndroidExtension(pluginProject, compileSdk = 35)
        val customStagingDir = File(tempDir.toFile(), "custom-staging")
        val mockCmake =
            mockk<Cmake>(relaxed = true) {
                every { path } returns File("src/CMakeLists.txt")
                every { buildStagingDirectory } returns customStagingDir
            }
        every { mockLibraryExtension.externalNativeBuild } returns
            mockk<ExternalNativeBuild> {
                every { cmake } returns mockCmake
            }

        setUpMockAndroidExtension(project, compileSdk = 35, buildTypes = listOf(mockBuildType))
        setupMockPluginLoader(project, listOf(cameraDependency))

        val pluginHandler = PluginHandler(project)
        pluginHandler.configurePlugins(
            engineVersionValue = EXAMPLE_ENGINE_VERSION
        )

        val capturePluginActionSlot = mutableListOf<Action<Project>>()
        verify { pluginProject.afterEvaluate(capture(capturePluginActionSlot)) }
        capturePluginActionSlot.forEach { it.execute(pluginProject) }

        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
    }

    @Test
    fun `configurePlugins does not set a staging directory for plugins without a cmake path`(
        @TempDir tempDir: Path
    ) {
        val project = mockk<Project>()
        val pluginProject = mockk<Project>()
        val mockBuildType =
            mockk<ApplicationBuildType> {
                every { name } returns "debug"
                every { isDebuggable } returns true
                every { matchingFallbacks } returns mutableListOf()
            }
        every { project.logger } returns mockk(relaxed = true)

        setupMockProjectDir(project, tempDir)
        setupMockPluginProject(project, pluginProject)
        every { project.rootDir } returns tempDir.toFile()
        every { pluginProject.name } returns cameraDependency["name"] as String

        val mockLibraryExtension = setUpMockLibraryAndroidExtension(pluginProject, compileSdk = 35)
        val mockCmake =
            mockk<Cmake>(relaxed = true) {
                every { path } returns null
            }
        every { mockLibraryExtension.externalNativeBuild } returns
            mockk<ExternalNativeBuild> {
                every { cmake } returns mockCmake
            }

        setUpMockAndroidExtension(project, compileSdk = 35, buildTypes = listOf(mockBuildType))
        setupMockPluginLoader(project, listOf(cameraDependency))

        val pluginHandler = PluginHandler(project)
        pluginHandler.configurePlugins(
            engineVersionValue = EXAMPLE_ENGINE_VERSION
        )

        val capturePluginActionSlot = mutableListOf<Action<Project>>()
        verify { pluginProject.afterEvaluate(capture(capturePluginActionSlot)) }
        capturePluginActionSlot.forEach { it.execute(pluginProject) }

        verify(exactly = 0) { mockCmake.buildStagingDirectory = any() }
    }

    private fun setupMockProjectDir(
        project: Project,
        tempDir: Path,
        projectName: String = "my-plugin"
    ) {
        val projectDir = tempDir.resolve(projectName)
        projectDir.toFile().mkdirs()
        every { project.projectDir } returns projectDir.toFile()
        val settingsGradle = File(projectDir.parent.toFile(), "settings.gradle")
        settingsGradle.createNewFile()
    }

    private fun setupMockPluginLoader(
        project: Project,
        pluginList: List<Map<String?, Any?>>
    ) {
        mockkObject(NativePluginLoaderReflectionBridge)
        every { NativePluginLoaderReflectionBridge.getPlugins(any(), any()) } returns pluginList
        every { project.extraProperties } returns mockk()
        every { project.extensions.findByType(FlutterExtension::class.java) } returns FlutterExtension()
        every { project.file(any()) } returns mockk()
    }

    private fun setupMockPluginProject(
        project: Project,
        pluginProject: Project,
        pluginName: String = cameraDependency["name"] as String,
        dependencyProject: Project? = null
    ) {
        every { pluginProject.hasProperty("local-engine-repo") } returns false
        every { pluginProject.hasProperty("android") } returns true
        every { project.rootProject.findProject(":$pluginName") } returns pluginProject
        if (dependencyProject != null) {
            every { project.rootProject.findProject(":${flutterPluginAndroidLifecycleDependency["name"]}") } returns dependencyProject
        }
        every { pluginProject.extensions.create(any(), any<Class<Any>>()) } returns mockk()
        every { project.afterEvaluate(any<Action<Project>>()) } returns Unit
        every { pluginProject.afterEvaluate(any<Action<Project>>()) } returns Unit
        every { pluginProject.configurations.named(any<String>()) } returns mockk()
        every { pluginProject.dependencies.add(any(), any()) } returns mockk()
        every { project.dependencies.add(any(), any()) } returns mockk()
    }
}
