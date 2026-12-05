plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
android {
    namespace = "dev.kipd0.workbench"
    compileSdk = 35
    defaultConfig {
        applicationId = "dev.kipd0.workbench"
        minSdk = 26
        targetSdk = 34
        versionCode = 1
        versionName = "0.1.0"
    }
    sourceSets.getByName("main").assets.srcDirs("src/main/assets", "../../ios/Alpine/TerminalAssets", "../node_modules")
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
}
dependencies { implementation("com.github.mwiede:jsch:0.2.26") }
