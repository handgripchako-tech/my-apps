plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// バージョン番号はビルド時刻（分）から。いつ入れても上書きできるように
val buildMinute = (System.currentTimeMillis() / 60000L).toInt()

android {
    namespace = "com.chako.downloader"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.chako.downloader"
        minSdk = 29
        targetSdk = 34
        versionCode = buildMinute
        versionName = "1.0." + (System.getenv("GITHUB_RUN_NUMBER") ?: "0")
    }

    signingConfigs {
        getByName("debug") {
            storeFile = rootProject.file("debug.keystore")
            storePassword = "android"
            keyAlias = "androiddebugkey"
            keyPassword = "android"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    lint {
        checkReleaseBuilds = false
        abortOnError = false
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
}

