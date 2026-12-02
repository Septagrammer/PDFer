// PDF page-analysis core: render a PDF page, OCR it with Tesseract and return ordered paragraphs and
// figure rectangles. Shared by PDFer (:app) and Lectus, which includes this directory as a module of
// its own build. Keep this file self-contained: plugins by id without versions (the including build
// puts AGP and Kotlin on the classpath) and literal dependency coordinates (no version catalog).
// Consumers also need the JitPack repository for tesseract4android.
plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.pavlo.pdfer.core"
    compileSdk = 35

    defaultConfig {
        minSdk = 26
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        consumerProguardFiles("consumer-rules.pro")
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

dependencies {
    // Public API: suspend functions and StateFlow.
    api("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")
    // OCR engine (JitPack, not Maven Central).
    implementation("cz.adaptech.tesseract4android:tesseract4android:4.9.0")
    // On-device language identification (bundled model, no Play services needed).
    implementation("com.google.mlkit:language-id:17.0.6")

    testImplementation("junit:junit:4.13.2")
    // Reads the shared repo-root testdata/ocr-languages.json.
    testImplementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")

    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
}
