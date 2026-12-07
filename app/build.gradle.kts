plugins {
    id("com.android.application")
}

android {
    namespace = "com.grimfox.zperf"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.grimfox.zperf"
        minSdk = 26
        targetSdk = 34
        versionCode = 172
        versionName = "1.7.2"
    }

    buildFeatures {
        aidl = true
        buildConfig = true
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            // ditandatangani dengan debug key supaya APK langsung bisa dipasang
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
}
