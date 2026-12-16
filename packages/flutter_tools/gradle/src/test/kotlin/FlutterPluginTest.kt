package com.flutter.gradle

import com.android.build.api.artifact.InAndOutDirectoryOperationRequest
import com.android.build.api.artifact.SingleArtifact
import com.android.build.api.artifact.TaskBasedOperation
import com.android.build.api.dsl.ApplicationBuildType
import com.android.build.api.dsl.ApplicationDefaultConfig
import com.android.build.api.dsl.ApplicationExtension
import com.android.build.api.dsl.ApplicationProductFlavor
import com.android.build.api.dsl.LibraryBuildType
import com.android.build.api.dsl.LibraryExtension
import com.android.build.api.variant.AndroidComponentsExtension
import com.android.build.api.variant.ApplicationVariant
import com.android.build.api.variant.BuiltArtifactsLoader
import com.android.build.api.variant.LibraryVariant
import com.android.build.api.variant.SourceDirectories
import com.android.build.api.variant.Sources
import com.android.build.api.variant.Variant
import com.android.build.api.variant.VariantBuilder
import com.android.build.api.variant.VariantOutput
import com.android.build.gradle.AbstractAppExtension
import com.android.build.gradle.BaseExtension
import com.android.build.gradle.api.AndroidSourceDirectorySet
import com.flutter.gradle.tasks.CopyFlutterApksTask
import com.flutter.gradle.tasks.CopyFlutterAssetsTask
import com.flutter.gradle.tasks.CopyFlutterJniLibsTask
import com.flutter.gradle.tasks.FlutterTask
import com.flutter.gradle.tasks.GenerateEngineFlagsManifestTask
import com.flutter.gradle.tasks.ManifestVersionCodeTask
import com.flutter.gradle.tasks.ManifestVersionCodeTaskHelper
import com.flutter.gradle.tasks.PrintTask
import com.flutter.gradle.testing.mockAbiFilters
import com.flutter.gradle.testing.mockProductFlavors
import io.mockk.Runs
import io.mockk.every
import io.mockk.just
import io.mockk.mockk
import io.mockk.mockkObject
import io.mockk.mockkStatic
import io.mockk.slot
import io.mockk.unmockkAll
import io.mockk.verify
import io.mockk.verifyOrder
import org.gradle.api.Action
import org.gradle.api.GradleException
import org.gradle.api.NamedDomainObjectContainer
import org.gradle.api.Project
import org.gradle.api.Task
import org.gradle.api.Transformer
import org.gradle.api.file.Directory
import org.gradle.api.file.RegularFile
import org.gradle.api.provider.Property
import org.gradle.api.provider.Provider
import org.gradle.api.specs.Spec
import org.gradle.api.tasks.TaskProvider
import org.gradle.testfixtures.ProjectBuilder
import org.jetbrains.kotlin.gradle.plugin.extraProperties
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.assertThrows
import org.junit.jupiter.api.io.TempDir
import java.io.File
import java.nio.charset.StandardCharsets
import java.nio.file.Path
import java.util.Base64
import kotlin.io.path.writeText
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class FlutterPluginTest {
    // Clear global singleton mocks to prevent mock state leaking into other tests in the same JVM.
    @AfterEach
    fun tearDown() {
        unmockkAll()
    }

    @Test
    fun `FlutterPlugin apply() adds expected tasks`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        setupMockApplicationExtension(env.project)
        setupMockComponentsExtension(env.project)
        setupMockNativePluginLoader(env.project, env.flutterExtension)

        val flutterPlugin = FlutterPlugin()
        flutterPlugin.apply(env.project)

        verify { env.project.tasks.register("generateLockfiles", any()) }
        val registeredPrintTasks = mutableListOf<String>()
        verify {
            env.project.tasks.register(capture(registeredPrintTasks), PrintTask::class.java, any())
        }

        assertContains(registeredPrintTasks, "javaVersion")
        assertContains(registeredPrintTasks, "kgpVersion")
        assertContains(registeredPrintTasks, "printBuildVariants")
        assertContains(registeredPrintTasks, "printNdkVersion")
    }

    @Test
    fun `FlutterPlugin apply checks dependency versions before configuring project`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        val mockApplicationExtension = setupMockApplicationExtension(project)
        val mockComponentsExtension = setupMockComponentsExtension(project)
        setupMockNativePluginLoader(project, env.flutterExtension)
        mockkStatic(FlutterPluginUtils::class)
        mockkStatic(DependencyVersionChecker::class)
        every { DependencyVersionChecker.checkDependencyVersions(project) } just Runs

        FlutterPlugin().apply(project)

        verifyOrder {
            FlutterPluginUtils.detectApplyingKotlinGradlePlugin(project)
            DependencyVersionChecker.checkDependencyVersions(project)
            project.tasks.register("javaVersion", PrintTask::class.java, any())
            mockComponentsExtension.onVariants(any(), any<(Variant) -> Unit>())
            mockComponentsExtension.finalizeDsl(any<(Any) -> Unit>())
            mockApplicationExtension.buildTypes
        }
    }

    @Test
    fun `FlutterPlugin apply rethrows DependencyValidationException and logs other exceptions`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        setupMockApplicationExtension(project)
        setupMockComponentsExtension(project)
        setupMockNativePluginLoader(project, env.flutterExtension)
        mockkStatic(DependencyVersionChecker::class)

        val validationException = DependencyValidationException("Unsupported AGP version")
        every { DependencyVersionChecker.checkDependencyVersions(project) } throws validationException

        val thrown =
            assertThrows<DependencyValidationException> {
                FlutterPlugin().apply(project)
            }
        assertEquals(validationException, thrown)

        val unexpectedException = IllegalStateException("Unexpected failure")
        every { DependencyVersionChecker.checkDependencyVersions(project) } throws unexpectedException

        FlutterPlugin().apply(project)

        verify {
            project.logger.error(
                "Warning: Flutter was unable to detect project Gradle, Java, " +
                    "AGP, and KGP versions. Skipping dependency version checking. Error was: " +
                    unexpectedException
            )
        }
    }

    @Test
    fun `FlutterPlugin apply wires flutter embedding dependencies on all build types`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        setupMockApplicationExtension(env.project)
        setupMockComponentsExtension(env.project)
        setupMockNativePluginLoader(env.project, env.flutterExtension)

        val flutterPlugin = FlutterPlugin()
        flutterPlugin.apply(env.project)

        verify {
            env.project.dependencies.add(
                "debugApi",
                "io.flutter:flutter_embedding_debug:1.0.0-$FAKE_ENGINE_STAMP"
            )
        }
        verify {
            env.project.dependencies.add(
                "releaseApi",
                "io.flutter:flutter_embedding_release:1.0.0-$FAKE_ENGINE_STAMP"
            )
        }
    }

    @Test
    fun `apply adds task for generating manifest with engine shell arguments`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        val engineShellArgsJson = """["--enable-impeller=true"]"""
        val base64EngineShellArgs =
            Base64.getEncoder().encodeToString(engineShellArgsJson.toByteArray(StandardCharsets.UTF_8))
        every { project.findProperty("flutter.engineShellArgs") } returns base64EngineShellArgs

        setupMockApplicationExtension(project)
        setupMockComponentsExtension(project)
        setupMockNativePluginLoader(project, env.flutterExtension)

        mockkObject(FlutterPluginUtils)
        val flutterPlugin = FlutterPlugin()
        flutterPlugin.apply(project)

        verify {
            FlutterPluginUtils.addTaskForGeneratingEngineShellArgumentManifest(project)
        }
    }

    @Test
    fun `onVariants registers compile and asset tasks and transforms the merged assets`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        val mockCompileTaskProvider = mockk<TaskProvider<FlutterTask>>(relaxed = true)
        val mockCopyAssetsTaskProvider = mockk<TaskProvider<CopyFlutterAssetsTask>>(relaxed = true)
        every {
            project.tasks.register("compileFlutterBuildDebug", FlutterTask::class.java, any())
        } returns mockCompileTaskProvider
        every {
            project.tasks.register("copyFlutterAssetsDebug", CopyFlutterAssetsTask::class.java, any())
        } returns mockCopyAssetsTaskProvider

        val onVariant = applyPluginCapturingVariantCallback(env)
        val variant = mockApplicationVariant()
        val assetsTransform = stubAssetsTransform(variant, mockCopyAssetsTaskProvider)
        onVariant(variant)

        verify {
            project.tasks.register("compileFlutterBuildDebug", FlutterTask::class.java, any())
        }
        verify {
            project.tasks.register("copyFlutterAssetsDebug", CopyFlutterAssetsTask::class.java, any())
        }
        // A transform of the merged assets, not an assets source directory, because AGP filters
        // assets source directories with ignoreAssetsPattern, which drops assets such as `.env`.
        verify { assetsTransform.toTransform(SingleArtifact.ASSETS) }
    }

    @Test
    fun `onVariants skips Flutter compile and asset task registration when shouldConfigureFlutterTask is false`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        // A single assembleDebug on the command line must not configure Flutter for androidTest.
        val mockStartParameter = mockk<org.gradle.StartParameter>()
        every { mockStartParameter.taskNames } returns listOf("assembleDebug")
        val mockGradle = mockk<org.gradle.api.invocation.Gradle>()
        every { mockGradle.startParameter } returns mockStartParameter
        every { project.gradle } returns mockGradle

        val onVariant = applyPluginCapturingVariantCallback(env)
        onVariant(mockApplicationVariant(name = "androidTest"))

        val taskContainer = project.tasks
        verify(exactly = 0) {
            taskContainer.register("compileFlutterBuildAndroidTest", FlutterTask::class.java, any())
        }
        verify(exactly = 0) {
            taskContainer.register("copyFlutterAssetsAndroidTest", CopyFlutterAssetsTask::class.java, any())
        }
        verify(exactly = 0) {
            taskContainer.register("copyFlutterApksAndroidTest", CopyFlutterApksTask::class.java, any())
        }
        verify(exactly = 0) {
            taskContainer.register("copyJniLibsflutterBuildAndroidTest", CopyFlutterJniLibsTask::class.java, any())
        }
    }

    @Test
    fun `onVariants wires the jniLibs copy to the output of the variant's compile task`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        val compileTaskProvider = project.stubTaskRegistration<FlutterTask>("compileFlutterBuildDebug")
        val compileOutputSlot = slot<Transformer<File, FlutterTask>>()
        val compileOutput = mockk<Provider<File>>()
        every { compileTaskProvider.map(capture(compileOutputSlot)) } returns compileOutput
        val compileOutputDir = mockk<Provider<Directory>>()
        every { project.layout.dir(compileOutput) } returns compileOutputDir
        val configureJniLibsTask = project.captureTaskConfiguration<CopyFlutterJniLibsTask>("copyJniLibsflutterBuildDebug")

        applyPluginCapturingVariantCallback(env)(mockApplicationVariant())
        val jniLibsTask = configureJniLibsTask()

        verify { jniLibsTask.intermediateDir.set(compileOutputDir) }
        val compileTask = mockk<FlutterTask>()
        val outputDirectory = File("build/intermediates/flutter/debug")
        every { compileTask.outputDirectory } returns outputDirectory
        assertEquals(outputDirectory, compileOutputSlot.captured.transform(compileTask))
        // The provider carries the task dependency, so the compile task is not looked up by name.
        val taskContainer = project.tasks
        verify(exactly = 0) { taskContainer.findByName(any()) }
        verify(exactly = 0) { taskContainer.matching(any<Spec<Task>>()) }
    }

    @Test
    fun `onVariants configures a module variant for any command line task, without APK wiring`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        // A host task, whose name matches none of the module's variant names.
        project.setCommandLineTasks(":app:assembleDemoStaging")
        val copyAssetsTaskProvider = project.stubTaskRegistration<CopyFlutterAssetsTask>("copyFlutterAssetsDebug")
        val copyJniLibsTaskProvider = project.stubTaskRegistration<CopyFlutterJniLibsTask>("copyJniLibsflutterBuildDebug")
        val jniLibsSource = mockk<SourceDirectories.Layered>(relaxed = true)
        val variant = mockLibraryVariant(jniLibsSource = jniLibsSource)
        val assetsTransform = stubAssetsTransform(variant, copyAssetsTaskProvider)

        applyPluginToModuleCapturingVariantCallback(env)(variant)

        val taskContainer = project.tasks
        verify { taskContainer.register("compileFlutterBuildDebug", FlutterTask::class.java, any()) }
        verify { assetsTransform.toTransform(SingleArtifact.ASSETS) }
        verify { jniLibsSource.addGeneratedSourceDirectory(copyJniLibsTaskProvider, CopyFlutterJniLibsTask::destinationDir) }
        verify(exactly = 0) { taskContainer.register(any(), CopyFlutterApksTask::class.java, any()) }
        verify(exactly = 0) { taskContainer.configureEach(any<Action<in Task>>()) }
    }

    @Test
    fun `onVariants compiles each module variant in the build mode of its build type`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val configureCompileTasks =
            listOf("Debug", "Profile", "Release").associateWith { variantName ->
                env.project.captureTaskConfiguration<FlutterTask>("compileFlutterBuild$variantName")
            }

        val onVariant = applyPluginToModuleCapturingVariantCallback(env)
        onVariant(mockLibraryVariant(name = "debug", buildType = "debug", debuggable = true, minSdkApiLevel = 24))
        // The plugin creates `profile` with initWith(debug), so it is debuggable too.
        onVariant(mockLibraryVariant(name = "profile", buildType = "profile", debuggable = true))
        onVariant(mockLibraryVariant(name = "release", buildType = "release", debuggable = false))

        val buildModes =
            configureCompileTasks.mapValues { (_, configureCompileTask) ->
                val task = configureCompileTask()
                val buildModeSlot = slot<String>()
                verify { task.buildMode = capture(buildModeSlot) }
                buildModeSlot.captured
            }
        assertEquals(mapOf("Debug" to "debug", "Profile" to "profile", "Release" to "release"), buildModes)
    }

    @Test
    fun `apply warns that flutter hostAppProjectName has no effect in a module and does not look up the host`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        every { project.providers.gradleProperty(FlutterPlugin.PROP_HOST_APP_PROJECT_NAME).isPresent } returns true

        applyPluginToModuleCapturingVariantCallback(env)

        val logger = project.logger
        verify {
            logger.warn(match<String> { it.contains("'flutter.hostAppProjectName' has no effect") })
        }
        val rootProject = project.rootProject
        verify(exactly = 0) { rootProject.findProject(any()) }
    }

    @Test
    fun `apply does not warn about flutter hostAppProjectName when it is not set`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        every { project.providers.gradleProperty(FlutterPlugin.PROP_HOST_APP_PROJECT_NAME).isPresent } returns false

        applyPluginToModuleCapturingVariantCallback(env)

        val logger = project.logger
        verify(exactly = 0) { logger.warn(match<String> { it.contains("hostAppProjectName") }) }
    }

    @Test
    fun `onVariants offsets the defaultConfig versionCode for each per-ABI output for split-per-abi builds`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.findProperty("split-per-abi") } returns "true"
        val arm32 = mockVariantOutput(abi = "armeabi-v7a")
        val arm64 = mockVariantOutput(abi = "arm64-v8a")
        val x64 = mockVariantOutput(abi = "x86_64")
        val universal = mockVariantOutput(abi = null)

        val onVariant = applyPluginCapturingVariantCallback(env, defaultConfigVersionCode = 42)
        onVariant(mockApplicationVariant(outputs = listOf(arm32, arm64, x64, universal).map { it.output }))

        verify { arm32.versionCode.set(1042) }
        verify { arm64.versionCode.set(2042) }
        verify { x64.versionCode.set(4042) }
        verify(exactly = 0) { universal.versionCode.set(any<Int>()) }
    }

    @Test
    fun `onVariants offsets the versionCode of the variant's product flavor for split-per-abi builds`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.findProperty("split-per-abi") } returns "true"
        val arm64 = mockVariantOutput(abi = "arm64-v8a")

        val onVariant =
            applyPluginCapturingVariantCallback(
                env,
                defaultConfigVersionCode = 42,
                productFlavorVersionCodes = mapOf("free" to 7, "paid" to 9)
            )
        onVariant(
            mockApplicationVariant(
                name = "paidDebug",
                flavorName = "paid",
                productFlavors = listOf("tier" to "paid"),
                outputs = listOf(arm64.output)
            )
        )

        verify { arm64.versionCode.set(2009) }
    }

    @Test
    fun `onVariants offsets a versionCode that a later finalizeDsl callback sets`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.findProperty("split-per-abi") } returns "true"
        val arm64 = mockVariantOutput(abi = "arm64-v8a")
        val onVariant = applyPluginCapturingVariantCallback(env, defaultConfigVersionCode = null)
        // Like a finalizeDsl block in the app's build script, which AGP runs after Flutter's
        // callbacks and before any onVariants callback.
        val appExtension = env.project.extensions.getByType(ApplicationExtension::class.java)
        every { appExtension.defaultConfig.versionCode } returns 55

        onVariant(mockApplicationVariant(outputs = listOf(arm64.output)))

        verify { arm64.versionCode.set(2055) }
    }

    @Test
    fun `onVariants fails instead of overflowing a split APK versionCode`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.findProperty("split-per-abi") } returns "true"
        val arm32 = mockVariantOutput(abi = "armeabi-v7a")
        val arm64 = mockVariantOutput(abi = "arm64-v8a")
        val onVariant = applyPluginCapturingVariantCallback(env, defaultConfigVersionCode = 2147482000)

        val error =
            assertThrows<GradleException> {
                onVariant(mockApplicationVariant(outputs = listOf(arm32.output, arm64.output)))
            }

        // 1000 + 2147482000 still fits in an Int; 2000 + 2147482000 does not.
        verify { arm32.versionCode.set(2147483000) }
        assertContains(error.message!!, "arm64-v8a split APK of variant 'debug'")
        assertContains(error.message!!, "2000 + 2147482000 is larger than 2147483647")
        assertContains(error.message!!, "force-version-code-ignoring-abi=true")
    }

    @Test
    fun `splitApkVersionCode allows versionCodes up to Int MAX_VALUE`() {
        assertEquals(Int.MAX_VALUE, FlutterPlugin.splitApkVersionCode("release", "x86_64", 4, Int.MAX_VALUE - 4000))
        assertThrows<GradleException> {
            FlutterPlugin.splitApkVersionCode("release", "x86_64", 4, Int.MAX_VALUE - 3999)
        }
    }

    @Test
    fun `onVariants reads the main manifest versionCode in a task when the DSL declares none`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.findProperty("split-per-abi") } returns "true"
        val arm64 = mockVariantOutput(abi = "arm64-v8a")
        val versionCodeProvider = slot<Provider<Int>>()
        every { arm64.versionCode.set(capture(versionCodeProvider)) } just Runs
        val onVariant = applyPluginCapturingVariantCallback(env, defaultConfigVersionCode = null)
        val project = stubManifestVersionCodeTaskRegistration(env, tempDir)
        val debugManifest = tempDir.resolve("debug.xml").toFile()
        val mainManifest = tempDir.resolve("main.xml").toFile()
        val variant = mockApplicationVariant(outputs = listOf(arm64.output))
        // AGP's ManifestFiles.all lists the main manifest last.
        every { variant.sources.manifests.all } returns
            project.provider { listOf(debugManifest, mainManifest).map { project.layout.projectDirectory.file(it.path) } }

        onVariant(variant)
        // Written after configuration, so the value must be read when the task runs.
        debugManifest.writeText(
            """<manifest xmlns:android="http://schemas.android.com/apk/res/android" android:versionCode="9"/>"""
        )
        mainManifest.writeText(
            """<manifest xmlns:android="http://schemas.android.com/apk/res/android" android:versionCode="7"/>"""
        )

        verify(exactly = 0) { arm64.versionCode.set(any<Int>()) }
        assertTrue(versionCodeProvider.isCaptured)
        val task = project.tasks.getByName("resolveManifestVersionCodeDebug") as ManifestVersionCodeTask
        val versionCodeFile = task.versionCodeFile.get().asFile
        // Gradle creates the parent of an @OutputFile before it runs the task.
        versionCodeFile.parentFile.mkdirs()
        task.writeVersionCode()
        // Gradle refuses to query the offset provider outside a build, because it maps a task
        // output. flutter_build_apk_split_per_abi_test checks the offset values.
        assertEquals("7", versionCodeFile.readText())
        mainManifest.writeText("""<manifest xmlns:android="http://schemas.android.com/apk/res/android"/>""")
        val error = assertThrows<GradleException> { task.writeVersionCode() }
        assertContains(error.message!!, "variant 'debug'")
        assertContains(error.message!!, "$mainManifest does not set android:versionCode")
        assertContains(error.message!!, "versionCode = flutter.versionCode")
    }

    @Test
    fun `onVariants reads the manifest versionCode after tasks that generate manifests`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.findProperty("split-per-abi") } returns "true"
        val arm64 = mockVariantOutput(abi = "arm64-v8a")
        val versionCodeProvider = slot<Provider<Int>>()
        every { arm64.versionCode.set(capture(versionCodeProvider)) } just Runs
        val onVariant = applyPluginCapturingVariantCallback(env, defaultConfigVersionCode = null)
        val project = stubManifestVersionCodeTaskRegistration(env, tempDir)
        // Like AGP's ManifestFiles.all after addGeneratedManifestFile: the reversed list of the
        // main manifest and then the generated one, which a task produces.
        val generateManifest =
            project.tasks.register("generateEngineFlagsManifestDebug", GenerateEngineFlagsManifestTask::class.java) {
                manifestOutputFile.set(project.layout.buildDirectory.file("generated/AndroidManifest.xml"))
            }
        val manifestFiles = project.objects.listProperty(RegularFile::class.java)
        manifestFiles.add(project.layout.projectDirectory.file("src/main/AndroidManifest.xml"))
        manifestFiles.add(generateManifest.flatMap { it.manifestOutputFile })
        val variant = mockApplicationVariant(outputs = listOf(arm64.output))
        every { variant.sources.manifests.all } returns manifestFiles.map { it.reversed() }

        onVariant(variant)

        // Building the task graph must not query the generated manifest before its task ran.
        val processManifest =
            project.tasks.register("processDebugMainManifest") {
                inputs.property("versionCode", versionCodeProvider.captured)
            }
        val resolveVersionCode = project.tasks.getByName("resolveManifestVersionCodeDebug")
        assertEquals(setOf(resolveVersionCode), processManifest.get().taskDependencies.getDependencies(null))
        assertEquals(setOf(generateManifest.get()), resolveVersionCode.taskDependencies.getDependencies(null))
    }

    @Test
    fun `onVariants leaves versionCodes unchanged without split-per-abi`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val arm64 = mockVariantOutput(abi = "arm64-v8a")

        val onVariant = applyPluginCapturingVariantCallback(env, defaultConfigVersionCode = 42)
        onVariant(mockApplicationVariant(outputs = listOf(arm64.output)))

        verify(exactly = 0) { arm64.versionCode.set(any<Int>()) }
    }

    @Test
    fun `onVariants leaves DSL versionCodes unchanged when force-version-code-ignoring-abi is set`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.findProperty("split-per-abi") } returns "true"
        every { env.project.findProperty("force-version-code-ignoring-abi") } returns "true"
        val arm64 = mockVariantOutput(abi = "arm64-v8a")

        val onVariant = applyPluginCapturingVariantCallback(env, defaultConfigVersionCode = 42)
        onVariant(mockApplicationVariant(outputs = listOf(arm64.output)))

        verify(exactly = 0) { arm64.versionCode.set(any<Int>()) }
        verify(exactly = 0) { arm64.versionCode.set(any<Provider<Int>>()) }
    }

    @Test
    fun `onVariants uses the checked main manifest versionCode without an offset when force-version-code-ignoring-abi is set`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.findProperty("split-per-abi") } returns "true"
        every { env.project.findProperty("force-version-code-ignoring-abi") } returns "true"
        val arm64 = mockVariantOutput(abi = "arm64-v8a")
        val versionCodeProvider = slot<Provider<Int>>()
        every { arm64.versionCode.set(capture(versionCodeProvider)) } just Runs
        val onVariant = applyPluginCapturingVariantCallback(env, defaultConfigVersionCode = null)
        val variant = mockApplicationVariant(outputs = listOf(arm64.output))
        // Stands in for the ManifestVersionCodeTask output, which fails the build when the main
        // manifest sets no positive versionCode.
        mockkObject(ManifestVersionCodeTaskHelper)
        every { ManifestVersionCodeTaskHelper.registerTask(env.project, variant) } returns
            ProjectBuilder.builder().build().provider { 7 }

        onVariant(variant)

        verify(exactly = 1) { ManifestVersionCodeTaskHelper.registerTask(env.project, variant) }
        // 7, not 2007: with the flag, every split APK gets the manifest versionCode.
        assertEquals(7, versionCodeProvider.captured.get())
    }

    @Test
    fun `onVariants configures the APK copy from the variant artifacts, outputs, flavor, and build mode`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        val copyApksActionSlot = slot<Action<CopyFlutterApksTask>>()
        every {
            project.tasks.register("copyFlutterApksFreeRelease", CopyFlutterApksTask::class.java, capture(copyApksActionSlot))
        } returns mockk()
        val flutterApkDir = mockk<Provider<Directory>>()
        every { project.layout.buildDirectory.dir("outputs/flutter-apk") } returns flutterApkDir
        val variant =
            mockApplicationVariant(
                name = "freeRelease",
                buildType = "release",
                debuggable = false,
                flavorName = "free",
                outputs =
                    listOf(
                        mockVariantOutput(abi = "armeabi-v7a").output,
                        mockVariantOutput(abi = null).output
                    )
            )
        val apkDir = mockk<Provider<Directory>>()
        every { variant.artifacts.get(SingleArtifact.APK) } returns apkDir
        val loader = mockk<BuiltArtifactsLoader>()
        every { variant.artifacts.getBuiltArtifactsLoader() } returns loader

        val onVariant = applyPluginCapturingVariantCallback(env)
        onVariant(variant)

        val mockCopyApksTask = mockk<CopyFlutterApksTask>(relaxed = true)
        copyApksActionSlot.captured.execute(mockCopyApksTask)

        verify { mockCopyApksTask.apkDirectory.set(apkDir) }
        verify { mockCopyApksTask.builtArtifactsLoader.set(loader) }
        verify { mockCopyApksTask.destinationDir.set(flutterApkDir) }
        verify { mockCopyApksTask.outputAbis.set(listOf("armeabi-v7a", CopyFlutterApksTask.NO_ABI)) }
        verify { mockCopyApksTask.flavorName.set("free") }
        verify { mockCopyApksTask.buildMode.set("release") }
    }

    @Test
    fun `onVariants names the APK copy by Flutter build mode for profile and custom build types`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        val profileActionSlot = slot<Action<CopyFlutterApksTask>>()
        every {
            project.tasks.register("copyFlutterApksProfile", CopyFlutterApksTask::class.java, capture(profileActionSlot))
        } returns mockk()
        val stagingActionSlot = slot<Action<CopyFlutterApksTask>>()
        every {
            project.tasks.register("copyFlutterApksStaging", CopyFlutterApksTask::class.java, capture(stagingActionSlot))
        } returns mockk()

        val onVariant = applyPluginCapturingVariantCallback(env)
        onVariant(mockApplicationVariant(name = "profile", buildType = "profile", debuggable = false))
        onVariant(mockApplicationVariant(name = "staging", buildType = "staging", debuggable = true))

        val profileCopyTask = mockk<CopyFlutterApksTask>(relaxed = true)
        profileActionSlot.captured.execute(profileCopyTask)
        val stagingCopyTask = mockk<CopyFlutterApksTask>(relaxed = true)
        stagingActionSlot.captured.execute(stagingCopyTask)

        verify { profileCopyTask.buildMode.set("profile") }
        // A debuggable custom build type uses debug artifacts, so its APK is named as debug.
        verify { stagingCopyTask.buildMode.set("debug") }
    }

    @Test
    fun `onVariants makes only the variant's assemble task depend on its APK copy`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        val mockCopyApksTaskProvider = mockk<TaskProvider<CopyFlutterApksTask>>()
        every {
            project.tasks.register("copyFlutterApksDebug", CopyFlutterApksTask::class.java, any())
        } returns mockCopyApksTaskProvider
        val configureEachSlot = slot<Action<in Task>>()
        every { project.tasks.configureEach(capture(configureEachSlot)) } returns Unit

        val onVariant = applyPluginCapturingVariantCallback(env)
        onVariant(mockApplicationVariant())

        val assembleDebug = mockk<Task>()
        every { assembleDebug.name } returns "assembleDebug"
        every { assembleDebug.dependsOn(*anyVararg()) } returns assembleDebug
        val assembleRelease = mockk<Task>()
        every { assembleRelease.name } returns "assembleRelease"
        configureEachSlot.captured.execute(assembleDebug)
        configureEachSlot.captured.execute(assembleRelease)

        verify { assembleDebug.dependsOn(mockCopyApksTaskProvider) }
        verify(exactly = 0) { assembleRelease.dependsOn(*anyVararg()) }
    }

    // How each Gradle property is parsed is covered by FlutterCompileOptionsTest. This covers the
    // mapping of those options, and of the variant's own values, onto the FlutterTask.
    @Test
    fun `registerFlutterCompileTask applies compile options and variant values to the task`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val project = env.project
        every { project.findProperty("filesystem-scheme") } returns "custom-scheme"
        every { project.findProperty("track-widget-creation") } returns "false"
        every { project.findProperty("frontend-server-starter-path") } returns "starter.dart"
        every { project.findProperty("extra-front-end-options") } returns "--opt1"
        every { project.findProperty("extra-gen-snapshot-options") } returns "--opt2"
        every { project.findProperty("split-debug-info") } returns "debug/info"
        every { project.findProperty("tree-shake-icons") } returns "true"
        every { project.findProperty("dart-obfuscation") } returns "true"
        every { project.findProperty("dart-defines") } returns "key=val"
        every { project.findProperty("performance-measurement-file") } returns "perf.json"
        every { project.findProperty("code-size-directory") } returns "code/size"
        every { project.findProperty("deferred-components") } returns "true"
        every { project.findProperty("validate-deferred-components") } returns "false"

        val compileActionSlot = slot<Action<FlutterTask>>()
        every {
            project.tasks.register("compileFlutterBuildDebug", FlutterTask::class.java, capture(compileActionSlot))
        } returns mockk(relaxed = true)

        val onVariant = applyPluginCapturingVariantCallback(env)
        onVariant(mockApplicationVariant(flavorName = "free", minSdkApiLevel = 24))

        val mockFlutterTask = mockk<FlutterTask>(relaxed = true)
        compileActionSlot.captured.execute(mockFlutterTask)

        verify { mockFlutterTask.buildMode = "debug" }
        verify { mockFlutterTask.minSdkVersion = 24 }
        verify { mockFlutterTask.flavor = "free" }
        verify { mockFlutterTask.trackWidgetCreation = false }
        verify { mockFlutterTask.dartObfuscation = true }
        verify { mockFlutterTask.treeShakeIcons = true }
        verify { mockFlutterTask.deferredComponents = true }
        verify { mockFlutterTask.validateDeferredComponents = false }
        verify { mockFlutterTask.fileSystemScheme = "custom-scheme" }
        verify { mockFlutterTask.frontendServerStarterPath = "starter.dart" }
        verify { mockFlutterTask.extraFrontEndOptions = "--opt1" }
        verify { mockFlutterTask.extraGenSnapshotOptions = "--opt2" }
        verify { mockFlutterTask.splitDebugInfo = "debug/info" }
        verify { mockFlutterTask.dartDefines = "key=val" }
        verify { mockFlutterTask.performanceMeasurementFile = "perf.json" }
        verify { mockFlutterTask.codeSizeDirectory = "code/size" }
    }

    @Test
    fun `finalizeDsl sets default abiFilters to all Flutter target platforms when none configured`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val harness = applyPluginForAbiFilterTesting(env)

        harness.runFinalizeDsl()

        assertEquals(setOf("armeabi-v7a", "arm64-v8a", "x86_64"), harness.defaultAbiFilters)
    }

    @Test
    fun `finalizeDsl sets abiFilters strictly from target-platform property`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.hasProperty("target-platform") } returns true
        every { env.project.property("target-platform") } returns "android-arm64"
        val harness = applyPluginForAbiFilterTesting(env)

        harness.runFinalizeDsl()

        assertEquals(setOf("arm64-v8a"), harness.defaultAbiFilters)
    }

    @Test
    fun `finalizeDsl preserves user defaultConfig abiFilters without requiring clear`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val harness = applyPluginForAbiFilterTesting(env)
        // Simulate user DSL running after plugin apply() and before finalizeDsl().
        harness.defaultAbiFilters.add("arm64-v8a")

        harness.runFinalizeDsl()

        assertEquals(setOf("arm64-v8a"), harness.defaultAbiFilters)
    }

    @Test
    fun `finalizeDsl respects buildType abiFilters without polluting defaultConfig`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val harness = applyPluginForAbiFilterTesting(env)
        harness.releaseAbiFilters.add("arm64-v8a")

        harness.runFinalizeDsl()

        assertTrue(harness.defaultAbiFilters.isEmpty())
        assertEquals(setOf("arm64-v8a"), harness.releaseAbiFilters)
        assertEquals(setOf("armeabi-v7a", "arm64-v8a", "x86_64"), harness.debugAbiFilters)
    }

    @Test
    fun `finalizeDsl respects productFlavor abiFilters without polluting defaultConfig`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val harness =
            applyPluginForAbiFilterTesting(
                env,
                productFlavorAbiFilters = mapOf("arm64" to mutableSetOf("arm64-v8a"))
            )

        harness.runFinalizeDsl()

        assertTrue(harness.defaultAbiFilters.isEmpty())
        assertEquals(setOf("arm64-v8a"), harness.productFlavorAbiFilters.getValue("arm64"))
    }

    @Test
    fun `finalizeDsl skips abiFilters when splits abi is enabled in DSL`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        val harness = applyPluginForAbiFilterTesting(env, splitsAbiEnabled = true)

        harness.runFinalizeDsl()

        assertTrue(harness.defaultAbiFilters.isEmpty())
    }

    @Test
    fun `finalizeDsl skips default abiFilters when disable-abi-filtering is true`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.findProperty("disable-abi-filtering") } returns "true"
        val harness = applyPluginForAbiFilterTesting(env)

        harness.runFinalizeDsl()

        assertTrue(harness.defaultAbiFilters.isEmpty())
    }

    @Test
    fun `finalizeDsl warns when user abiFilters include ABIs absent from Flutter target platforms`(
        @TempDir tempDir: Path
    ) {
        val env = setupTestProjectEnvironment(tempDir)
        every { env.project.hasProperty("target-platform") } returns true
        every { env.project.property("target-platform") } returns "android-arm64"
        val harness = applyPluginForAbiFilterTesting(env)
        harness.defaultAbiFilters.addAll(listOf("arm64-v8a", "armeabi-v7a", "x86"))

        harness.runFinalizeDsl()

        val logger = env.project.logger
        verify {
            logger.warn(
                match<String> {
                    it.contains("[armeabi-v7a, x86]") && it.contains("[arm64-v8a]")
                }
            )
        }
    }

    private data class AbiFilterTestHarness(
        val defaultAbiFilters: MutableSet<String>,
        val debugAbiFilters: MutableSet<String>,
        val releaseAbiFilters: MutableSet<String>,
        val productFlavorAbiFilters: Map<String, MutableSet<String>>,
        val runFinalizeDsl: () -> Unit
    )

    private fun applyPluginForAbiFilterTesting(
        env: TestProjectEnvironment,
        productFlavorAbiFilters: Map<String, MutableSet<String>> = emptyMap(),
        splitsAbiEnabled: Boolean = false
    ): AbiFilterTestHarness {
        val defaultAbiFilters = linkedSetOf<String>()
        val debugAbiFilters = linkedSetOf<String>()
        val releaseAbiFilters = linkedSetOf<String>()

        val debugBuildType =
            mockk<ApplicationBuildType>(relaxed = true) {
                every { name } returns "debug"
                every { isDebuggable } returns true
                every { ndk.abiFilters } returns debugAbiFilters
            }
        val releaseBuildType =
            mockk<ApplicationBuildType>(relaxed = true) {
                every { name } returns "release"
                every { isDebuggable } returns false
                every { ndk.abiFilters } returns releaseAbiFilters
            }

        val appExtension =
            setupMockApplicationExtension(
                env.project,
                mockDebugBuildType = debugBuildType,
                mockReleaseBuildType = releaseBuildType
            )
        every { appExtension.defaultConfig.ndk.abiFilters } returns defaultAbiFilters
        every { appExtension.splits.abi.isEnable } returns splitsAbiEnabled

        val buildTypesList = listOf(debugBuildType, releaseBuildType)
        val buildTypesContainer = appExtension.buildTypes
        every { buildTypesContainer.iterator() } answers { buildTypesList.toMutableList().iterator() }

        val flavorObjects =
            productFlavorAbiFilters.map { (flavorName, filters) ->
                mockk<ApplicationProductFlavor>(relaxed = true) {
                    every { name } returns flavorName
                    every { ndk.abiFilters } returns filters
                }
            }
        val flavorContainer = mockk<NamedDomainObjectContainer<ApplicationProductFlavor>>(relaxed = true)
        every { flavorContainer.iterator() } answers { flavorObjects.toMutableList().iterator() }
        every { appExtension.productFlavors } returns flavorContainer

        val mockComponentsExtension = setupMockComponentsExtension(env.project)
        setupMockNativePluginLoader(env.project, env.flutterExtension)

        val finalizeDslCallbacks = mutableListOf<(Any) -> Unit>()
        every { mockComponentsExtension.finalizeDsl(capture(finalizeDslCallbacks)) } returns Unit

        FlutterPlugin().apply(env.project)
        return AbiFilterTestHarness(
            defaultAbiFilters = defaultAbiFilters,
            debugAbiFilters = debugAbiFilters,
            releaseAbiFilters = releaseAbiFilters,
            productFlavorAbiFilters = productFlavorAbiFilters,
            runFinalizeDsl = { finalizeDslCallbacks.forEach { callback -> callback(appExtension) } }
        )
    }

    /**
     * Applies the plugin to [env]'s project, runs its `finalizeDsl` callbacks as AGP would, and
     * returns a function that invokes all of its `onVariants` callbacks.
     */
    private fun applyPluginCapturingVariantCallback(
        env: TestProjectEnvironment,
        defaultConfigVersionCode: Int? = null,
        productFlavorVersionCodes: Map<String, Int?> = emptyMap()
    ): (Variant) -> Unit {
        val appExtension = setupMockApplicationExtension(env.project)
        val defaultConfig = appExtension.defaultConfig
        every { defaultConfig.versionCode } returns defaultConfigVersionCode
        val productFlavors = mockProductFlavors(productFlavorVersionCodes)
        every { appExtension.productFlavors } returns productFlavors
        val mockComponentsExtension = setupMockComponentsExtension(env.project)
        setupMockNativePluginLoader(env.project, env.flutterExtension)

        val finalizeDslCallbacks = mutableListOf<(Any) -> Unit>()
        every { mockComponentsExtension.finalizeDsl(capture(finalizeDslCallbacks)) } returns Unit
        val onVariantCallbacks = mutableListOf<(Variant) -> Unit>()
        every { mockComponentsExtension.onVariants(any(), capture(onVariantCallbacks)) } returns Unit

        FlutterPlugin().apply(env.project)
        finalizeDslCallbacks.forEach { callback -> callback(appExtension) }
        assertTrue(onVariantCallbacks.isNotEmpty(), "Expected FlutterPlugin.apply to register at least one onVariants callback")
        return { variant -> onVariantCallbacks.forEach { callback -> callback(variant) } }
    }

    /** [applyPluginCapturingVariantCallback] for an add-to-app module (Android library plugin). */
    private fun applyPluginToModuleCapturingVariantCallback(env: TestProjectEnvironment): (Variant) -> Unit {
        val project = env.project
        every { project.plugins.hasPlugin("com.android.application") } returns false
        every { project.extensions.findByType(ApplicationExtension::class.java) } returns null

        val mockLibraryExtension = mockk<LibraryExtension>(relaxed = true)
        every { project.extensions.findByName("android") } returns mockLibraryExtension
        every { project.extensions.getByType(LibraryExtension::class.java) } returns mockLibraryExtension
        val mockDebugBuildType =
            mockk<LibraryBuildType>(relaxed = true) {
                every { name } returns "debug"
            }
        val mockReleaseBuildType =
            mockk<LibraryBuildType>(relaxed = true) {
                every { name } returns "release"
            }
        val container = mockk<NamedDomainObjectContainer<LibraryBuildType>>(relaxed = true)
        every { container.getByName("debug") } returns mockDebugBuildType
        every { container.getByName("release") } returns mockReleaseBuildType
        every { container.all(any<Action<in LibraryBuildType>>()) } answers {
            val action = firstArg<Action<in LibraryBuildType>>()
            action.execute(mockDebugBuildType)
            action.execute(mockReleaseBuildType)
        }
        every { mockLibraryExtension.buildTypes } returns container

        val mockComponentsExtension = setupMockComponentsExtension(project)
        setupMockNativePluginLoader(project, env.flutterExtension)
        val onVariantCallbacks = mutableListOf<(Variant) -> Unit>()
        every { mockComponentsExtension.onVariants(any(), capture(onVariantCallbacks)) } returns Unit

        FlutterPlugin().apply(project)
        assertTrue(onVariantCallbacks.isNotEmpty(), "Expected FlutterPlugin.apply to register at least one onVariants callback")
        return { variant -> onVariantCallbacks.forEach { callback -> callback(variant) } }
    }

    /**
     * An [ApplicationVariant] that answers everything the plugin reads while configuring a
     * variant. Pass the values a test is about; the rest are stubbed so the plugin can run.
     */
    private fun mockApplicationVariant(
        name: String = "debug",
        buildType: String = "debug",
        debuggable: Boolean = true,
        flavorName: String? = null,
        productFlavors: List<Pair<String, String>> = emptyList(),
        minSdkApiLevel: Int = 21,
        outputs: List<VariantOutput> = emptyList()
    ): ApplicationVariant {
        val mockVariant = mockk<ApplicationVariant>(relaxed = true)
        every { mockVariant.name } returns name
        every { mockVariant.buildType } returns buildType
        every { mockVariant.debuggable } returns debuggable
        every { mockVariant.flavorName } returns flavorName
        every { mockVariant.productFlavors } returns productFlavors
        every { mockVariant.minSdk.apiLevel } returns minSdkApiLevel
        every { mockVariant.outputs } returns outputs
        return mockVariant
    }

    /** [mockApplicationVariant] for an add-to-app module. */
    private fun mockLibraryVariant(
        name: String = "debug",
        buildType: String = "debug",
        debuggable: Boolean = true,
        minSdkApiLevel: Int = 21,
        jniLibsSource: SourceDirectories.Layered? = mockk(relaxed = true)
    ): LibraryVariant {
        val mockVariant = mockk<LibraryVariant>(relaxed = true)
        val mockSources = mockk<Sources>(relaxed = true)
        every { mockVariant.name } returns name
        every { mockVariant.buildType } returns buildType
        every { mockVariant.debuggable } returns debuggable
        every { mockVariant.flavorName } returns null
        every { mockVariant.productFlavors } returns emptyList()
        every { mockVariant.minSdk.apiLevel } returns minSdkApiLevel
        every { mockVariant.sources } returns mockSources
        every { mockSources.jniLibs } returns jniLibsSource
        return mockVariant
    }

    /** A mocked [VariantOutput] and the mocked `versionCode` property it returns. */
    private data class MockVariantOutput(
        val output: VariantOutput,
        val versionCode: Property<Int>
    )

    /**
     * Stubs [variant]'s artifacts so that [taskProvider] can only be wired as a transform from
     * `mergedAssetsDir` to `destinationDir`, and returns the request to verify `toTransform` on.
     */
    private fun stubAssetsTransform(
        variant: Variant,
        taskProvider: TaskProvider<CopyFlutterAssetsTask>
    ): InAndOutDirectoryOperationRequest<CopyFlutterAssetsTask> {
        val operation = mockk<TaskBasedOperation<CopyFlutterAssetsTask>>()
        val request = mockk<InAndOutDirectoryOperationRequest<CopyFlutterAssetsTask>>(relaxed = true)
        every { variant.artifacts.use(taskProvider) } returns operation
        every {
            operation.wiredWithDirectories(
                CopyFlutterAssetsTask::mergedAssetsDir,
                CopyFlutterAssetsTask::destinationDir
            )
        } returns request
        return request
    }

    /** Stubs registering task [name] to return a relaxed provider, which is returned. */
    private inline fun <reified T : Task> Project.stubTaskRegistration(name: String): TaskProvider<T> {
        val provider = mockk<TaskProvider<T>>(relaxed = true)
        every { tasks.register(name, T::class.java, any()) } returns provider
        return provider
    }

    /**
     * Captures the configuration action registered for task [name]. The returned function runs
     * that action on a relaxed mock task and returns the task, for verifying what it set.
     */
    private inline fun <reified T : Task> Project.captureTaskConfiguration(name: String): () -> T {
        val action = slot<Action<T>>()
        every { tasks.register(name, T::class.java, capture(action)) } returns mockk(relaxed = true)
        return { mockk<T>(relaxed = true).also { action.captured.execute(it) } }
    }

    private fun Project.setCommandLineTasks(vararg taskNames: String) {
        every { gradle.startParameter.taskNames } returns taskNames.toList()
    }

    /**
     * A [VariantOutput] with an ABI filter for [abi] (none if null). Only `set` is stubbed on its
     * versionCode, so any read fails the test, as AGP's strict mode would.
     */
    private fun mockVariantOutput(abi: String?): MockVariantOutput {
        val versionCodeProperty = mockk<Property<Int>>()
        every { versionCodeProperty.set(any<Int>()) } just Runs
        val output = mockk<VariantOutput>()
        every { output.filters } returns mockAbiFilters(abi)
        every { output.versionCode } returns versionCodeProperty
        return MockVariantOutput(output, versionCodeProperty)
    }

    /**
     * Makes [env]'s project register the `resolveManifestVersionCodeDebug` task in a real project
     * in [tempDir], which is returned, so the task's properties and dependencies are real. Call it
     * after [applyPluginCapturingVariantCallback], which stubs the build directory too.
     */
    private fun stubManifestVersionCodeTaskRegistration(
        env: TestProjectEnvironment,
        tempDir: Path
    ): Project {
        val project = ProjectBuilder.builder().withProjectDir(tempDir.toFile()).build()
        every {
            env.project.layout.buildDirectory
                .file(any<String>())
        } answers
            { project.layout.buildDirectory.file(firstArg<String>()) }
        every {
            env.project.tasks.register("resolveManifestVersionCodeDebug", ManifestVersionCodeTask::class.java, any())
        } answers { project.tasks.register(firstArg(), ManifestVersionCodeTask::class.java, thirdArg()) }
        return project
    }

    private data class TestProjectEnvironment(
        val projectDir: File,
        val fakeFlutterSdkDir: File,
        val project: Project,
        val flutterExtension: FlutterExtension
    )

    private fun setupTestProjectEnvironment(
        tempDir: Path,
        engineStamp: String = FAKE_ENGINE_STAMP,
        engineRealm: String = FAKE_ENGINE_REALM
    ): TestProjectEnvironment {
        val projectDir = tempDir.resolve("project-dir").resolve("android").resolve("app")
        projectDir.toFile().mkdirs()
        val settingsFile = projectDir.parent.resolve("settings.gradle")
        settingsFile.writeText("empty for now")
        val fakeFlutterSdkDir = tempDir.resolve("fake-flutter-sdk")
        fakeFlutterSdkDir.toFile().mkdirs()
        val fakeCacheDir = fakeFlutterSdkDir.resolve("bin").resolve("cache")
        fakeCacheDir.toFile().mkdirs()
        val fakeEngineStampFile = fakeCacheDir.resolve("engine.stamp")
        fakeEngineStampFile.writeText(engineStamp)
        val fakeEngineRealmFile = fakeCacheDir.resolve("engine.realm")
        fakeEngineRealmFile.writeText(engineRealm)

        val project = mockk<Project>(relaxed = true)
        every { project.projectDir } returns projectDir.toFile()
        every { project.findProperty("flutter.sdk") } returns fakeFlutterSdkDir.toString()
        every { project.file(fakeFlutterSdkDir.toString()) } returns fakeFlutterSdkDir.toFile()
        every { project.plugins.hasPlugin("com.android.application") } returns true
        every { project.rootProject } returns project
        every { project.state.failure as Throwable? } returns null
        every { project.configurations.named("api") } returns mockk()
        every { project.gradle.gradleVersion } returns DependencyVersionChecker.warnGradleVersion.toString()

        val flutterExtension = FlutterExtension()
        every { project.extensions.create("flutter", any<Class<*>>()) } returns flutterExtension
        every { project.extensions.findByType(FlutterExtension::class.java) } returns flutterExtension

        return TestProjectEnvironment(
            projectDir.toFile(),
            fakeFlutterSdkDir.toFile(),
            project,
            flutterExtension
        )
    }

    private fun setupMockApplicationExtension(
        project: Project,
        mockDebugBuildType: ApplicationBuildType =
            mockk<ApplicationBuildType>(relaxed = true) {
                every { name } returns "debug"
                every { isDebuggable } returns true
            },
        mockReleaseBuildType: ApplicationBuildType =
            mockk<ApplicationBuildType>(relaxed = true) {
                every { name } returns "release"
                every { isDebuggable } returns false
            }
    ): ApplicationExtension {
        val mockAbstractAppExtension =
            mockk<AbstractAppExtension>(
                moreInterfaces = arrayOf(ApplicationExtension::class),
                relaxed = true
            )
        val mockApplicationExtension = mockAbstractAppExtension as ApplicationExtension
        val mockLibraryExtension = mockk<LibraryExtension>(relaxed = true)
        every { project.extensions.findByType(AbstractAppExtension::class.java) } returns mockAbstractAppExtension
        every { project.extensions.getByType(AbstractAppExtension::class.java) } returns mockAbstractAppExtension
        every { project.extensions.getByType(LibraryExtension::class.java) } returns mockLibraryExtension
        every { project.extensions.findByName("android") } returns mockAbstractAppExtension

        every { project.extensions.findByType(BaseExtension::class.java) } returns mockk(relaxed = true)
        every { project.extensions.findByType(ApplicationExtension::class.java) } returns mockApplicationExtension
        every { project.extensions.getByType(ApplicationExtension::class.java) } returns mockApplicationExtension

        val container = mockk<NamedDomainObjectContainer<ApplicationBuildType>>(relaxed = true)
        every { container.getByName("debug") } returns mockDebugBuildType
        every { container.getByName("release") } returns mockReleaseBuildType
        every { container.all(any<Action<in ApplicationBuildType>>()) } answers {
            val action = firstArg<Action<in ApplicationBuildType>>()
            action.execute(mockDebugBuildType)
            action.execute(mockReleaseBuildType)
        }
        every { mockApplicationExtension.buildTypes } returns container

        val mockApplicationDefaultConfig =
            mockk<com.android.build.gradle.internal.dsl.DefaultConfig>(
                moreInterfaces = arrayOf(ApplicationDefaultConfig::class),
                relaxed = true
            )
        every { mockApplicationExtension.defaultConfig } returns mockApplicationDefaultConfig
        val mockDirectory = mockk<Directory>(relaxed = true)
        every { project.layout.buildDirectory.get() } returns mockDirectory
        val mockAndroidSourceSet = mockk<com.android.build.gradle.api.AndroidSourceSet>(relaxed = true)
        val mockAndroidSourceDirectorySet = mockk<AndroidSourceDirectorySet>(relaxed = true)
        every { mockAndroidSourceSet.jniLibs.srcDir(any()) } returns mockAndroidSourceDirectorySet
        every { mockAbstractAppExtension.sourceSets.getByName("main") } returns mockAndroidSourceSet

        return mockApplicationExtension
    }

    private fun setupMockComponentsExtension(project: Project): AndroidComponentsExtension<Any, VariantBuilder, Variant> {
        val mockAndroidComponentsExtension =
            mockk<AndroidComponentsExtension<Any, VariantBuilder, Variant>>(relaxed = true)
        every {
            mockAndroidComponentsExtension.pluginVersion
        } returns DependencyVersionChecker.warnAGPVersion
        every {
            project.extensions.getByType(AndroidComponentsExtension::class.java)
        } returns (mockAndroidComponentsExtension as AndroidComponentsExtension<*, *, *>)
        every {
            project.extensions.findByType(AndroidComponentsExtension::class.java)
        } returns (mockAndroidComponentsExtension as AndroidComponentsExtension<*, *, *>)
        val mockSelector = mockk<com.android.build.api.variant.VariantSelector>(relaxed = true)
        every { mockAndroidComponentsExtension.selector() } returns mockSelector
        every { mockSelector.all() } returns mockSelector
        every { mockSelector.withName(any<String>()) } returns mockSelector
        return mockAndroidComponentsExtension
    }

    private fun setupMockNativePluginLoader(
        project: Project,
        flutterExtension: FlutterExtension
    ) {
        mockkObject(NativePluginLoaderReflectionBridge)
        every { NativePluginLoaderReflectionBridge.getPlugins(any(), any()) } returns listOf()
        every { project.extraProperties } returns mockk()
        every { project.file(flutterExtension.source!!) } returns mockk()
    }

    companion object {
        const val FAKE_ENGINE_STAMP = "901b0f1afe77c3555abee7b86a26aaa37f131379"
        const val FAKE_ENGINE_REALM = "made_up_realm"
    }
}
