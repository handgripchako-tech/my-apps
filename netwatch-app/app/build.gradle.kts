plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// バージョン番号はビルド時刻（分）から。いつ入れても上書きできるように
val buildMinute = (System.currentTimeMillis() / 60000L).toInt()

android {
    namespace = "com.chako.netwatch"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.chako.netwatch"
        minSdk = 30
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

dependencies {
    // Shizuku（root なしで shell 権限のコマンドを実行する）
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
}
