import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import org.jetbrains.kotlin.gradle.tasks.KotlinCompile

allprojects {
    repositories {
        google()
        mavenCentral()
        maven { url = uri("https://jitpack.io") }
        maven { url = uri("https://www.jitpack.io") }
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// file_picker 11.0.2 在 AGP 9 下假定已启用 built-in Kotlin，跳过应用
// org.jetbrains.kotlin.android；但本项目当前保留 android.builtInKotlin=false
// 以兼容其余插件。这里把 file_picker 跳过的 KGP 补回来，否则它的 Kotlin 源
// 根本不编译，GeneratedPluginRegistrant 引用 FilePickerPlugin 时直接失败。
// 升级 file_picker 到 13.x 需同时升级 launch_at_startup（win32 5 → 6 冲突），
// 或整体迁移到 built-in Kotlin 后，应删除本兼容块。
subprojects {
    if (name == "file_picker") {
        pluginManager.withPlugin("com.android.library") {
            if (!pluginManager.hasPlugin("org.jetbrains.kotlin.android")) {
                pluginManager.apply("org.jetbrains.kotlin.android")
            }
            // file_picker 的 build.gradle 在 AGP 9 分支不配置 kotlinOptions，
            // KGP 2.4 默认取当前 JDK（21），与它的 Java 17 目标不一致会直接
            // 报 JVM target 校验失败；这里显式对齐到 Java 17。
            tasks.withType<KotlinCompile>().configureEach {
                compilerOptions.jvmTarget.set(JvmTarget.JVM_17)
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
