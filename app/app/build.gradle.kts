plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// Automatically bundle ../module into assets/droidtune before every build
val syncDroidTuneModule by tasks.registering(Sync::class) {
    from(rootProject.file("../module"))
    into(layout.projectDirectory.dir("src/main/assets/droidtune"))
}

tasks.matching { it.name == "preBuild" }.configureEach {
    dependsOn(syncDroidTuneModule)
}

android {
    namespace = "com.droidtune.app"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.droidtune.app"
        minSdk = 21
        targetSdk = 35
        versionCode = 100
        versionName = "1.0.0"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            // Sign release builds with debug key when no custom keystore is configured
            // so users & CI get an immediately installable APK.
            signingConfig = signingConfigs.getByName("debug")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        viewBinding = true
        buildConfig = true
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.appcompat:appcompat:1.7.0")
    implementation("com.google.android.material:material:1.12.0")
    implementation("androidx.constraintlayout:constraintlayout:2.1.4")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
