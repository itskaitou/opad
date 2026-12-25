import java.awt.AlphaComposite
import java.awt.Color
import java.awt.RenderingHints
import java.awt.geom.Ellipse2D
import java.awt.image.BufferedImage
import javax.imageio.ImageIO
import org.gradle.api.tasks.Sync

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
}

val repoResourcesDir = rootProject.projectDir.resolve("../Resources").canonicalFile
val sharedAssetsDir = layout.buildDirectory.dir("generated/sharedAssets").get().asFile
val sharedResDir = layout.buildDirectory.dir("generated/sharedRes").get().asFile
val pistachioIconSource = repoResourcesDir.resolve("AppIcons/appicon-opad-pistachio.png")

val syncSharedResources = tasks.register<Sync>("syncSharedResources") {
    from(repoResourcesDir) {
        include("Themes/**")
        include("Wallpapers/**")
        include("Fonts/**")
        include("AppIcons/**")
        include("Games/vibes/**")
        include("Catalog/**")
        exclude("Stock.xcassets/**")
        exclude("**/*.appiconset/**")
        exclude("**/.DS_Store")
    }
    into(sharedAssetsDir)
}

val generateLauncherIcons = tasks.register("generateLauncherIcons") {
    inputs.file(pistachioIconSource)
    outputs.dir(sharedResDir)
    doLast {
        check(pistachioIconSource.isFile) {
            "Missing shared pistachio OPad icon at ${pistachioIconSource.absolutePath}"
        }
        val src = ImageIO.read(pistachioIconSource)
        fun scaleImage(img: BufferedImage, w: Int, h: Int): BufferedImage {
            val out = BufferedImage(w, h, BufferedImage.TYPE_INT_ARGB)
            val g = out.createGraphics()
            g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC)
            g.setRenderingHint(RenderingHints.KEY_RENDERING, RenderingHints.VALUE_RENDER_QUALITY)
            g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON)
            g.drawImage(img, 0, 0, w, h, null)
            g.dispose()
            return out
        }

        // Legacy & launcher mipmap icons (square + round) directly from shared pistachio icon
        val densities = listOf(
            "mipmap-mdpi" to 48,
            "mipmap-hdpi" to 72,
            "mipmap-xhdpi" to 96,
            "mipmap-xxhdpi" to 144,
            "mipmap-xxxhdpi" to 192,
        )
        for ((bucket, px) in densities) {
            val dir = sharedResDir.resolve(bucket).apply { mkdirs() }
            val square = scaleImage(src, px, px)
            ImageIO.write(square, "PNG", dir.resolve("ic_launcher.png"))

            val round = BufferedImage(px, px, BufferedImage.TYPE_INT_ARGB)
            val rg = round.createGraphics()
            rg.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON)
            rg.clip = Ellipse2D.Double(0.0, 0.0, px.toDouble(), px.toDouble())
            rg.drawImage(square, 0, 0, null)
            rg.dispose()
            ImageIO.write(round, "PNG", dir.resolve("ic_launcher_round.png"))
        }

        // Adaptive icon foreground (432x432 = 108dp @ xxxhdpi): place exact pistachio icon inside
        // the 72dp visible mask (66.7%) with transparent outer canvas over #1A1B26 adaptive background.
        val fgSize = 432
        val innerSize = 296 // ~74dp so the 65% mark inside sits cleanly inside the 66dp safe zone
        val offset = (fgSize - innerSize) / 2
        val fg = BufferedImage(fgSize, fgSize, BufferedImage.TYPE_INT_ARGB)
        val fgG = fg.createGraphics()
        fgG.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC)
        fgG.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON)
        fgG.composite = AlphaComposite.Clear
        fgG.fillRect(0, 0, fgSize, fgSize)
        fgG.composite = AlphaComposite.SrcOver
        val scaledInner = scaleImage(src, innerSize, innerSize)
        fgG.drawImage(scaledInner, offset, offset, null)
        fgG.dispose()
        val drawableDir = sharedResDir.resolve("drawable-nodpi").apply { mkdirs() }
        ImageIO.write(fg, "PNG", drawableDir.resolve("ic_launcher_foreground.png"))
    }
}

android {
    namespace = "org.omarchypad.shell"
    compileSdk = 37

    defaultConfig {
        applicationId = "org.omarchypad.shell"
        minSdk = 31
        targetSdk = 35
        versionCode = 1
        versionName = "0.2.0"
        manifestPlaceholders["appLabel"] = "@string/app_name"

        ndk {
            abiFilters += listOf("arm64-v8a", "x86_64")
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
        }
        create("wingDebug") {
            initWith(getByName("debug"))
            applicationIdSuffix = ".wing"
            versionNameSuffix = "-wing"
            matchingFallbacks += listOf("debug")
            manifestPlaceholders["appLabel"] = "OPad Wing"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }

    sourceSets {
        getByName("main") {
            assets.directories.add(sharedAssetsDir.absolutePath)
            res.directories.add(sharedResDir.absolutePath)
        }
    }

    testOptions {
        unitTests.isIncludeAndroidResources = true
        unitTests.all {
            val osName = System.getProperty("os.name").lowercase()
            val osArch = System.getProperty("os.arch").lowercase()
            if (osName.contains("linux") && (osArch == "aarch64" || osArch == "arm64")) {
                it.exclude("**/FoldParityCaptureTest*")
                it.exclude("**/FoldBehaviorParityTest*")
            }
            System.getProperty("opad.parity.out")?.let { out ->
                it.systemProperty("opad.parity.out", out)
            }
            val hostRustLibDir = rootProject.projectDir.resolve("../shared/opad-core/target/release").canonicalFile
            val explicitJnaPath = System.getProperty("jna.library.path")?.takeIf { it.isNotBlank() }
            val resolvedJnaPath = when {
                hostRustLibDir.exists() -> hostRustLibDir.absolutePath
                explicitJnaPath != null -> explicitJnaPath
                else -> null
            }
            if (resolvedJnaPath != null) {
                it.systemProperty("jna.library.path", resolvedJnaPath)
                it.systemProperty("java.library.path", resolvedJnaPath)
            }
            val repoRootDir = rootProject.projectDir.resolve("..").canonicalFile
            it.systemProperty("opad.repo.root", repoRootDir.absolutePath)
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

tasks.named("preBuild") {
    dependsOn(syncSharedResources, generateLauncherIcons)
}

dependencies {
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-compose:1.13.0")
    implementation("androidx.webkit:webkit:1.12.1")
    implementation("androidx.fragment:fragment-ktx:1.8.6")
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("androidx.compose.ui:ui:1.12.1")
    implementation("androidx.compose.ui:ui-graphics:1.12.1")
    implementation("androidx.compose.foundation:foundation:1.12.1")
    implementation("androidx.compose.material3:material3:1.3.2")
    implementation("androidx.compose.ui:ui-tooling-preview:1.12.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("net.java.dev.jna:jna:5.14.0@aar")
    implementation("com.github.mwiede:jsch:2.28.8")
    implementation("org.apache.commons:commons-compress:1.28.0")

    testImplementation("junit:junit:4.13.2")
    testImplementation("net.java.dev.jna:jna:5.14.0")
    testImplementation("org.robolectric:robolectric:4.14.1")
    testImplementation("androidx.compose.ui:ui-test-junit4:1.12.1")
    debugImplementation("androidx.compose.ui:ui-test-manifest:1.12.1")
}
