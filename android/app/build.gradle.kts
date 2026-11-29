plugins {
    alias(libs.plugins.android.application)
}

android {
    namespace = "com.chalish.tabletbridge"
    compileSdk {
        version = release(37)
    }

    defaultConfig {
        applicationId = "com.chalish.tabletbridge"
        minSdk = 34
        // Kept at 35: from 36 on, Android ignores orientation locks on large screens, and the
        // drawing surface must stay landscape to match the monitor.
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
    }

    buildTypes {
        // The Mac app installs the release build. It's signed with the debug key: it never leaves
        // this machine, and the Mac reinstalls it whenever the APK changes.
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
