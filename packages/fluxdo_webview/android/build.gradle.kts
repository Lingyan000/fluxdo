plugins {
    id("com.android.library")
}

group = "com.github.lingyan000.fluxdo.webview"
version = "0.1.0"

android {
    namespace = "com.github.lingyan000.fluxdo.webview"
    compileSdk = 37
    defaultConfig { minSdk = 24 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation("androidx.webkit:webkit:1.15.0")
}
