buildscript {
    // Lock the resolved plugin/buildscript classpath including transitive plugin dependencies.
    configurations.classpath {
        resolutionStrategy.activateDependencyLocking()
        // AGP 9.1.1 pulls Bouncy Castle 1.79, which has critical CVEs. Keep the
        // bcprov/bcpkix/bcutil trio on one version; they share internal classes.
        resolutionStrategy.eachDependency {
            if (requested.group == "org.bouncycastle" && requested.name.endsWith("-jdk18on")) {
                useVersion("1.85")
                because("CVE-2025-14813, CVE-2026-8763")
            }
        }
    }
}

plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.android.library) apply false
    alias(libs.plugins.kotlin.compose) apply false
    alias(libs.plugins.hilt) apply false
    alias(libs.plugins.ksp) apply false
    alias(libs.plugins.bytebuddy) apply false
}

// Enable dependency locking for every project configuration.
allprojects {
    dependencyLocking {
        lockAllConfigurations()
    }

    // AGP's internal unified-test-platform configurations resolve old Netty and
    // Bouncy Castle. They are build tooling and never ship in the APK, but the
    // lockfiles record them, so the vulnerability scanner flags them. Remove this
    // once AGP ships fixed versions.
    configurations.configureEach {
        resolutionStrategy.eachDependency {
            if (requested.group == "io.netty" && requested.name.startsWith("netty-") &&
                !requested.name.startsWith("netty-tcnative")
            ) {
                useVersion("4.1.141.Final")
                because("CVE-2026-42581, CVE-2026-42584, CVE-2026-75595")
            }
            if (requested.group == "org.bouncycastle" && requested.name.endsWith("-jdk18on")) {
                useVersion("1.85")
                because("CVE-2025-14813, CVE-2026-8763")
            }
        }
    }
}
