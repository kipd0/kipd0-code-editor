import org.gradle.api.tasks.Sync

plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
val editorAssets = layout.buildDirectory.dir("generated/editor-assets")
val prepareEditorAssets by tasks.registering(Sync::class) {
    from(layout.projectDirectory.dir("../node_modules/codemirror")) {
        into("codemirror")
        include("LICENSE", "lib/**", "mode/**", "addon/**")
    }
    into(editorAssets)
}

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
    sourceSets.getByName("main").assets.srcDirs("src/main/assets", "../../ios/Alpine/TerminalAssets", editorAssets)
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
}
dependencies {
    implementation("com.github.mwiede:jsch:0.2.26")
    testImplementation("junit:junit:4.13.2")
}

tasks.named("preBuild") { dependsOn(prepareEditorAssets) }
