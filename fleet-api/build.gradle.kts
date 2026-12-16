plugins {
    id("fleet.spring-boot-app")
}

dependencies {
    implementation(project(":fleet-common"))
    implementation("org.springframework.boot:spring-boot-starter-webmvc")
    implementation("org.springframework.boot:spring-boot-starter-opentelemetry")
    testImplementation("org.springframework.boot:spring-boot-starter-webmvc-test")
    testImplementation("org.springframework.boot:spring-boot-starter-opentelemetry-test")
}
