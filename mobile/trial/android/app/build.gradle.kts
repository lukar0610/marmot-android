plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.yamabiko.yamabiko_trial"
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }
    buildFeatures { compose = true }
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.yamabiko.yamabiko_trial"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Local installs and intermediate CI artifacts use the debug key.
            // A separate runner replaces this signature with apksigner before publication.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.fragment:fragment-ktx:1.8.9")
    implementation("org.jetbrains.kotlinx:kotlinx-collections-immutable:0.5.2")
    implementation("androidx.compose.ui:ui:1.13.0")
    implementation("androidx.compose.foundation:foundation:1.13.0")
    implementation("androidx.compose.material3:material3:1.5.0")
    implementation("androidx.compose.material:material-icons-core:1.7.8")
    implementation("io.github.itoseo:coui:17.0.2")
    // Keep the MaterialKolor utilities ABI shared by miuix and Mochi, and
    // the Backdrop ABI used internally by Mochi.
    implementation("top.yukonga.miuix.kmp:miuix-ui:0.9.3")
    implementation("io.github.feice11:mochi-compose:0.6.6")
    implementation("io.github.kyant0:backdrop:1.0.6")
    implementation("com.materialkolor:material-kolor:4.1.1")
    implementation("sh.calvin.reorderable:reorderable:3.1.0")

    // The Go core AAR. The yamabiko_core plugin compiles against it with
    // compileOnly (a library module cannot package a local .aar into itself),
    // so the application module carries the same file into the final APK.
    implementation(files("../../packages/yamabiko_core/android/libs/yamabiko.aar"))
}
