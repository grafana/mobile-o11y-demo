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
            // Other vulnerable transitive build-tooling libraries on the plugin classpath.
            when ("${requested.group}:${requested.name}") {
                "com.google.guava:guava" -> useVersion("33.7.2-jre")
                "org.apache.commons:commons-lang3" -> useVersion("3.18.0")
                "org.jdom:jdom2" -> useVersion("2.0.6.1")
                "org.bitbucket.b_c:jose4j" -> useVersion("0.9.6")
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
            // Other vulnerable transitive libraries in the UTP, annotation-processor
            // and unit-test configurations. None of them ship in the APK.
            when ("${requested.group}:${requested.name}") {
                "com.google.guava:guava" -> useVersion(
                    if (requested.version.orEmpty().endsWith("-android")) "33.7.2-android" else "33.7.2-jre",
                )
                "org.apache.commons:commons-lang3" -> useVersion("3.18.0")
                "org.apache.httpcomponents:httpclient" -> useVersion("4.5.14")
                "org.json:json" -> useVersion("20260719")
                "org.apache.logging.log4j:log4j-api",
                "org.apache.logging.log4j:log4j-core" -> useVersion("2.26.1")
            }
        }
    }
}
