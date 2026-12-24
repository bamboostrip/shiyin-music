import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    //id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

// 按 flutter 传入的 target-platform（-Ptarget-platform=android-arm,android-arm64）
// 决定本机库（Rust 引擎）与 APK abiFilters：token 精确匹配——
// "android-arm" 是 32 位，"android-arm64" 含 "android-arm" 前缀，不能用 contains。
val flutterTargetPlatformTokens: List<String> =
    (project.findProperty("target-platform") as? String)
        ?.split(",")
        ?.map { it.trim() }
        ?.filter { it.isNotEmpty() }
        ?: listOf("android-arm64")
val rustAbis: List<String> = buildList {
    if (flutterTargetPlatformTokens.contains("android-arm")) add("armeabi-v7a")
    if (flutterTargetPlatformTokens.contains("android-arm64")) add("arm64-v8a")
    if (isEmpty()) add("arm64-v8a")
}

android {
    namespace = "shiyin.famlife.top"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }


    defaultConfig {
        // 渠道定制包名：`-PcustomPackageName=com.xxx.yyy` 可打出独立
        // applicationId 的渠道包（Flutter 侧等价传
        // `--android-project-arg=customPackageName=com.xxx.yyy`），缺省仍为
        // 官方包名 shiyin.famlife.top。namespace 与 Kotlin 包名（源码目录
        // src/main/kotlin/shiyin/famlife/top）保持不变——它们只决定 R/
        // BuildConfig 生成与 Manifest 合并的类路径，与安装身份无关。
        //
        // 注意：自定义 applicationId 等于「另一个独立应用」：
        // 1) 数据隔离：SharedPreferences/数据库/应用私有目录均按 applicationId
        //    分目录，与原版互不可见（用户需重新登录、重新扫描本地音乐）；
        // 2) 应用内更新隔离：README/Release 里的官方包 applicationId 仍是
        //    shiyin.famlife.top，自定义包无法被官方 APK 覆盖升级（同签名会
        //    并存成两个「时音」，不同签名直接安装失败），必须按渠道自行发版。
        //    已内置运行时包名识别（MainActivity 的 getPackageName +
        //    Dart 侧 AppUpdateService.isOfficialPackage）：非官方包名会自动
        //    跳过自动/手动更新检查，不会引导用户安装官方包，渠道方无需改代码；
        // 3) 其余随包名走的项已自动跟随或与包名无关：FileProvider authority
        //    是 `${applicationId}.fileprovider`（Manifest 占位符自动跟随），
        //    MainActivity 里 `"$packageName.fileprovider"` 取运行时包名；
        //    LyricsOverlayService 的 ACTION_* 是进程内广播 action 名（Intent
        //    已用 setPackage(packageName) 限定同进程），不按包名解析，保持原样。
        //    传入值需是合法 Android applicationId（字母/数字/下划线/点），格式
        //    错误由 AGP 直接报错。
        val customPkg =
            (project.findProperty("customPackageName") as? String)?.trim()
        applicationId =
            if (!customPkg.isNullOrEmpty()) customPkg else "shiyin.famlife.top"
        // You may update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // 车载歌词依赖 SuperLyricApi 3.4 声明 minSdk 26，原 flutter.minSdkVersion(24) 会在 Manifest 合并失败
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // Flutter 3.35+ Gradle 插件会在 build.gradle 处理前自动把
        // abiFilters 设为 armeabi-v7a,arm64-v8a,x86_64(防止 x86 误判),
        // 导致原来的 `+= listOf("arm64-v8a")` 失效、APK 塞进 3 套架构。
        // 必须先 clear() 清掉注入值,再按 flutter 传入的 target-platform
        // 精确设置（--target-platform android-arm → 仅 armeabi-v7a，
        // 老车机 32 位包；默认/ android-arm64 → 仅 arm64-v8a）。
        // 参考: https://docs.flutter.dev/release/breaking-changes/default-abi-filters-android
        ndk {
            abiFilters.clear()
            abiFilters.addAll(rustAbis)
        }
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    // 渲染引擎双变体：skia（老 GPU 稳定）/ impeller（默认，Vulkan）。
    // 仅控制 Manifest 的 io.flutter.embedding.android.EnableImpeller 开关；
    // 包名、签名、versionCode 两变体完全一致，同版本跨变体可直接覆盖安装、
    // 数据保留。构建必须带 --flavor（CI / build_apk.bat 已处理）。
    flavorDimensions += "renderer"
    productFlavors {
        create("skia") {
            dimension = "renderer"
            manifestPlaceholders["enableImpeller"] = "false"
        }
        create("impeller") {
            dimension = "renderer"
            manifestPlaceholders["enableImpeller"] = "true"
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // R8 代码裁剪 + 资源裁剪：release 包体积/启动的主要优化项。
            // keep 规则见 proguard-rules.pro（含 XML 反射实例化的自定义 View、
            // SuperLyricApi、audio_service/just_audio 等）。两者必须成对开启，
            // 否则 AGP 会报 "Removing unused resources requires unused code
            // shrinking to be turned on"。
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    sourceSets {
        getByName("main") {
            jniLibs.srcDirs("src/main/jniLibs")
        }
    }
}
kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}


// 依赖全部走本地/公共仓库缓存，构建不依赖 JitPack 可达性（见下方 SuperLyricApi）。

dependencies {
    // SuperLyricApi 3.4，车载歌词广播（Xposed 侧按类名反射调用）。
    //
    // 这里用**随仓库携带的 AAR**而不是 `com.github.HChenX:SuperLyricApi:3.4`：
    // 旧写法同时开了 `isChanging = true` + `cacheChangingModulesFor(0, "seconds")`，
    // 也就是每次构建都必须回源校验一次 pom——JitPack 一旦握手失败（大陆网络常见
    // 「Remote host terminated the handshake」），任何一次打包都会硬失败，
    // 连 `--offline` 都救不回来（changing module 离线不可用）。
    // 这个库只有 23KB 且长期稳定，直接放进 app/libs 让构建变成 hermetic。
    //
    // 来源：https://github.com/HChenX/SuperLyricApi （LGPL-2.1，v3.4）
    // 升级时：把新 aar 覆盖到 android/app/libs/ 并改这里的版本号；
    // SHA-256(3.4) = A7D1D4A05921DD931B04B256739C64CADA4EF1AF9E2FA0B4183BDDDABB02AE78
    implementation(files("libs/SuperLyricApi-3.4.aar"))
    // 桌面小部件收藏按钮：WidgetFavoriteReceiver 经 MediaBrowserCompat/
    // MediaControllerCompat 连接 AudioService 的 MediaSession 发送自定义动作。
    implementation("androidx.media:media:1.7.0")
    // JVM 单测（纯逻辑，不依赖 Android 运行时）：
    // ./gradlew :app:testSkiaDebugUnitTest
    testImplementation("junit:junit:4.13.2")
}

flutter {
    source = "../.."
}

tasks.register<Exec>("cargoBuildArm64") {
    workingDir = file("${project.projectDir}/../../rust")
    commandLine(
        "cargo", "ndk",
        "-t", "arm64-v8a",
        "-o", "../android/app/src/main/jniLibs",
        "build", "--release"
    )
}

tasks.register<Exec>("cargoBuildArm32") {
    workingDir = file("${project.projectDir}/../../rust")
    commandLine(
        "cargo", "ndk",
        "-t", "armeabi-v7a",
        "-o", "../android/app/src/main/jniLibs",
        "build", "--release"
    )
}

tasks.configureEach {
    if (name.startsWith("merge") && name.endsWith("JniLibFolders")) {
        if (rustAbis.contains("arm64-v8a")) dependsOn("cargoBuildArm64")
        if (rustAbis.contains("armeabi-v7a")) dependsOn("cargoBuildArm32")
    }
}


