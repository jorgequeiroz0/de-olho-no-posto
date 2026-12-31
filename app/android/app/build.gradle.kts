import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "br.postos.postos_uberlandia_anp"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "br.postos.postos_uberlandia_anp"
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

    signingConfigs {
        create("release") {
            val props = Properties()
            val f = rootProject.file("key.properties")
            if (f.exists()) {
                props.load(FileInputStream(f))
                storeFile = file(props.getProperty("storeFile"))
                storePassword = props.getProperty("storePassword")
                keyAlias = props.getProperty("keyAlias")
                keyPassword = props.getProperty("keyPassword")
            } else {
                // Sem key.properties o release sai assinado com a chave
                // de DEBUG (ver buildTypes): não serve p/ distribuir e
                // não atualiza instalação assinada com a chave real.
                // Aviso alto, sem quebrar build debug.
                println("""
                    |
                    |================================================================
                    |  AVISO: android/key.properties NAO encontrado!
                    |  O build RELEASE sera assinado com a chave de DEBUG.
                    |  NAO distribua esse APK/AAB como release.
                    |  Crie android/key.properties (storeFile, storePassword,
                    |  keyAlias, keyPassword) p/ assinar com a chave real.
                    |================================================================
                    |""".trimMargin())
            }
        }
    }
    buildTypes {
        release {
            signingConfig = if (rootProject.file("key.properties").exists())
                signingConfigs.getByName("release")
            else signingConfigs.getByName("debug")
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
