// Base de todos os módulos: Java 21, BOM do Spring Boot e JUnit 5.
import org.springframework.boot.gradle.plugin.SpringBootPlugin

plugins {
    java
}

group = "com.learn"
version = "0.0.1-SNAPSHOT"

java {
    toolchain {
        languageVersion = JavaLanguageVersion.of(21)
    }
}

repositories {
    mavenCentral()
}

dependencies {
    val bom = platform(SpringBootPlugin.BOM_COORDINATES)
    implementation(bom)
    annotationProcessor(bom)
    testImplementation(bom)
    testRuntimeOnly("org.junit.platform:junit-platform-launcher")
}

tasks.withType<Test> {
    useJUnitPlatform()
}
