import java.util.Properties
import java.io.FileInputStream
import java.security.MessageDigest
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "pro.momin.localmind"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    buildFeatures {
        aidl = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "pro.momin.localmind"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
      versionCode = flutter.versionCode
      versionName = flutter.versionName
      multiDexEnabled = true
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = keystoreProperties["storeFile"]?.let { file(it) }
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    packaging {
        resources {
            // MSAL/Apache jars arrive with colliding META-INF/DEPENDENCIES
            // resources; they carry no behavior for this app.
            excludes += "/META-INF/DEPENDENCIES"
        }
    }

    buildTypes {
        release {
            // Use the release signing config when key.properties is provided,
            // otherwise fall back to the debug signing config so contributors
            // without a keystore can still build the project.
            signingConfig = if (keystorePropertiesFile.exists())
                signingConfigs.getByName("release")
            else
                signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

// ---------------------------------------------------------------------------
// Build info hook
// ---------------------------------------------------------------------------

/// Records every SUCCESSFUL release build in `docs/build-info.md` so the next
/// build — from any branch, worktree or chat — can bump `version:` above it.
/// Android refuses to install a lower build number ("App not installed"), and
/// a rejected sideload is otherwise invisible to the next session.
fun recordBuildInfo() {
    val repoRoot = rootProject.projectDir.parentFile
    val pubspec = File(repoRoot, "pubspec.yaml")
    if (!pubspec.exists()) return
    val versionLine = pubspec.readLines()
        .firstOrNull { it.trimStart().startsWith("version:") }
        ?.substringAfter("version:")?.trim()
        ?.takeIf { it.isNotEmpty() } ?: return
    val versionName = versionLine.substringBefore("+")
    val buildNumber = versionLine.substringAfter("+", "")

    fun git(vararg args: String): String = runCatching {
        val process = ProcessBuilder("git", *args)
            .directory(repoRoot)
            .redirectErrorStream(true)
            .start()
        val output = process.inputStream.bufferedReader().readText().trim()
        if (process.waitFor() == 0) output else ""
    }.getOrDefault("")

    fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(1 shl 20)
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    // Gradle's packaging output is final by the time this runs; Flutter only
    // copies it to `flutter-apk/` after the Gradle build returns, so hashing
    // that directory here would record the PREVIOUS build.
    val apkDirs = listOf(
        File(repoRoot, "build/app/outputs/apk/release"),
        File(repoRoot, "build/app/outputs/flutter-apk"),
    )
    val apks = apkDirs
        .flatMap { dir ->
            dir.listFiles { file -> file.isFile && file.name.endsWith("-release.apk") }
                ?.toList() ?: emptyList()
        }
        .distinctBy { it.name }
        .sortedBy { it.name }

    val timestamp = ZonedDateTime
        .now(ZoneId.of("America/Los_Angeles"))
        .format(DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm z"))

    val entry = buildString {
        appendLine("## $versionLine — $timestamp")
        appendLine("- versionName: $versionName")
        appendLine("- build: ${buildNumber.ifEmpty { "unknown" }}")
        appendLine("- branch: ${git("rev-parse", "--abbrev-ref", "HEAD")}")
        appendLine("- commit: ${git("rev-parse", "--short", "HEAD")}")
        for (apk in apks) {
            val mb = "%.1f".format(apk.length() / 1_000_000.0) // decimal MB, like Flutter
            appendLine("- apk: ${apk.relativeTo(repoRoot).path} ($mb MB)")
            appendLine("- sha256: ${sha256(apk)}")
        }
    }

    val infoFile = File(repoRoot, "docs/build-info.md")
    infoFile.parentFile.mkdirs()
    val marker = "<!-- BUILD INFO START -->"
    val text = if (infoFile.exists()) infoFile.readText() else "# Build info\n\n"
    val markerIndex = text.indexOf(marker)
    val updated = if (markerIndex >= 0) {
        val insertAt = markerIndex + marker.length
        val rest = text.substring(insertAt).trimStart('\n')
        text.substring(0, insertAt) + "\n\n" + entry + "\n" + rest
    } else {
        text.trimEnd() + "\n\n" + marker + "\n\n" + entry
    }
    infoFile.writeText(updated)
}

// `doLast` only runs when the task succeeds: a failed package step records
// nothing. `assembleRelease` is what `flutter build apk` executes.
tasks.matching { it.name == "assembleRelease" }.configureEach {
    doLast { recordBuildInfo() }
}
