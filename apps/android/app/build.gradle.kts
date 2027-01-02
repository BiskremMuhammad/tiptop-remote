import java.net.URI
import javax.inject.Inject
import org.gradle.api.artifacts.component.ModuleComponentIdentifier
import org.gradle.process.ExecOperations

plugins {
    alias(libs.plugins.android)
    alias(libs.plugins.compose)
}

val repository: File = rootDir.resolve("../..").canonicalFile
val cargoTarget: Provider<Directory> = layout.buildDirectory.dir("cargo")

android {
    namespace = "com.biskremer.tiptop"
    compileSdk = 37
    ndkVersion = "27.1.12297006"

    defaultConfig {
        applicationId = "com.biskremer.tiptop"
        // 28 is the first with a system prompt that unlocks a key for a single use.
        minSdk = 28
        targetSdk = 37
        // One version on every platform: VERSIONING.md. A release sets both.
        versionName = providers.gradleProperty("tiptop.version").orNull ?: Regex("""MARKETING_VERSION: "([^"]+)"""").find(repository.resolve("apps/mac/project.yml").readText())!!.groupValues[1]
        versionCode = providers.gradleProperty("tiptop.build").orNull?.toInt() ?: 1
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }   // the same as in Engine.targets
        val server = providers.gradleProperty("tiptop.server").getOrElse("")
        buildConfigField("String", "SERVER", "\"$server\"")
        val apple = providers.gradleProperty("tiptop.apple").orNull == "YES"
        require(!apple || server.startsWith("https://")) { "Apple only comes back to a server with https" }
        buildConfigField("boolean", "APPLE", "$apple")
        manifestPlaceholders += mapOf("appleSignIn" to "$apple", "serverHost" to if (apple) URI(server).host else "off.invalid")
        buildConfigField("String", "GOOGLE_CLIENT", "\"${providers.gradleProperty("tiptop.google.client").getOrElse("")}\"")
        // The project for notifications. Not secret. Without all four there are none, and nothing about them on the screen.
        for (name in listOf("app", "key", "project", "number")) buildConfigField("String", "FIREBASE_${name.uppercase()}", "\"${providers.gradleProperty("tiptop.firebase.$name").getOrElse("")}\"")
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "rules.pro")
        }
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    // So that a class with something of Android in it can be made in a test on this computer.
    testOptions { unitTests.isReturnDefaultValues = true }
    // The Mac app's pictures of computers, straight from where they are.
    sourceSets["main"].assets.directories += repository.resolve("apps/mac/Resources/Devices").path
    lint {
        warningsAsErrors = true
        abortOnError = true
        // New versions are taken on purpose, not because one came out. And there are no fragments here.
        disable += setOf("GradleDependency", "NewerVersionAvailable", "AndroidGradlePluginVersion", "InvalidFragmentVersionForActivityResult")
        // The lock's icon is drawn for each size. Everything else is made smaller from one.
        disable += setOf("IconDensities", "IconMissingDensityFolder")
    }
    packaging { resources.excludes += "/META-INF/{AL2.0,LGPL2.1}" }
}

dependencies {
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.foundation)
    implementation(libs.activity)
    implementation(libs.coroutines)
    implementation(variantOf(libs.jna) { artifactType("aar") })
    implementation(libs.credentials)
    implementation(libs.credentials.play)
    implementation(libs.google.id)
    implementation(libs.firebase.messaging)
    implementation(libs.play.base)
    implementation(libs.play.tasks)
    testImplementation(libs.junit)
    testImplementation(libs.json)
    testImplementation(libs.coroutines.test)
    androidTestImplementation(libs.test.runner)
    androidTestImplementation(libs.test.junit)
}

// MARK: The engine

object Engine {
    val targets = mapOf("arm64-v8a" to "aarch64-linux-android", "x86_64" to "x86_64-linux-android")
}

abstract class CargoTask : DefaultTask() {
    @get:Inject abstract val exec: ExecOperations
    @get:InputFiles @get:PathSensitive(PathSensitivity.RELATIVE) abstract val sources: ConfigurableFileCollection
    @get:Internal abstract val packages: DirectoryProperty
    @get:Internal abstract val target: DirectoryProperty
    @get:OutputDirectory abstract val out: DirectoryProperty

    /** Android Studio doesn't read the shell's PATH, so look where rustup and Homebrew put cargo too. */
    protected fun ExecSpec.cargo() {
        val home = System.getProperty("user.home")
        environment("PATH", listOf("$home/.cargo/bin", "/opt/homebrew/opt/rustup/bin", "/usr/local/opt/rustup/bin", System.getenv("PATH")).joinToString(File.pathSeparator))
        environment("CARGO_TARGET_DIR", target.get().asFile.path)
        workingDir(packages.get().asFile.resolve("engine"))
    }
}

/** `libtiptop_engine.so` for every kind of processor. */
abstract class BuildEngine : CargoTask() {
    @get:Internal abstract val ndk: DirectoryProperty
    @get:Input abstract val minSdk: Property<Int>
    @get:Input abstract val targets: MapProperty<String, String>

    @TaskAction fun build() {
        val tools = ndk.get().asFile.resolve("toolchains/llvm/prebuilt").listFiles()!!.first { it.isDirectory }.resolve("bin")
        exec.exec {
            cargo()
            commandLine(listOf("/usr/bin/env", "cargo", "build", "--release", "--locked", "--package", "tiptop-engine", "--lib") + targets.get().values.flatMap { listOf("--target", it) })
            environment("CARGO_PROFILE_RELEASE_STRIP", "symbols")
            environment("CARGO_PROFILE_RELEASE_LTO", "thin")
            for (triple in targets.get().values) {
                val name = "CARGO_TARGET_" + triple.uppercase().replace('-', '_')
                val clang = tools.resolve("$triple${minSdk.get()}-clang").path
                environment("${name}_LINKER", clang)
                // The library behind TLS is partly in C.
                environment("CC_$triple", clang)
                environment("AR_$triple", tools.resolve("llvm-ar").path)
                // Newer phones use memory pages of 16 KB.
                environment("${name}_RUSTFLAGS", "-Clink-arg=-Wl,-z,max-page-size=16384")
            }
        }
        for ((abi, triple) in targets.get()) {
            target.get().asFile.resolve("$triple/release/libtiptop_engine.so").copyTo(out.get().asFile.resolve("$abi/libtiptop_engine.so"), overwrite = true)
        }
    }
}

/** The Kotlin side of `packages/engine/src/bindings.rs`. */
abstract class GenerateBindings : CargoTask() {
    @TaskAction fun generate() {
        out.get().asFile.deleteRecursively()
        exec.exec { cargo(); commandLine("./generate-kotlin.sh", out.get().asFile.path) }
    }
}

fun CargoTask.engine() {
    packages = repository.resolve("packages")
    target = cargoTarget
    sources.from(fileTree(repository.resolve("packages")) { include("engine/**", "account/**"); exclude("**/tests/**", "**/examples/**") }, repository.resolve("Cargo.toml"), repository.resolve("Cargo.lock"), repository.resolve("rust-toolchain.toml"))
}

val buildEngine = tasks.register<BuildEngine>("buildEngine") {
    engine()
    ndk = androidComponents.sdkComponents.ndkDirectory
    minSdk = 28
    targets = Engine.targets
}
val generateBindings = tasks.register<GenerateBindings>("generateBindings") {
    engine()
    mustRunAfter(buildEngine)
}

// MARK: Licences

/** The page of licences, which the app reads from itself. */
abstract class TakeLicences : DefaultTask() {
    @get:InputFile @get:PathSensitive(PathSensitivity.NONE) abstract val page: RegularFileProperty
    @get:OutputDirectory abstract val out: DirectoryProperty

    @TaskAction fun take() { page.get().asFile.copyTo(out.get().asFile.resolve("licences.txt"), overwrite = true) }
}
val takeLicences = tasks.register<TakeLicences>("takeLicences") { page = repository.resolve("licences/android.txt") }

/** Every library that goes into the app and where it is, for licences/licences.py. */
tasks.register("libraries") {
    val inside = configurations.named("releaseRuntimeClasspath").flatMap { it.incoming.artifacts.resolvedArtifacts }
    doLast { for (one in inside.get()) (one.id.componentIdentifier as? ModuleComponentIdentifier)?.let { println("library ${it.group}:${it.module}:${it.version} ${one.file}") } }
}

androidComponents.onVariants { variant ->
    variant.sources.jniLibs?.addGeneratedSourceDirectory(buildEngine, BuildEngine::out)
    variant.sources.assets?.addGeneratedSourceDirectory(takeLicences, TakeLicences::out)
    variant.sources.kotlin?.addGeneratedSourceDirectory(generateBindings, GenerateBindings::out)
}
