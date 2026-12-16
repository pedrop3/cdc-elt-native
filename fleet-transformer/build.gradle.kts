plugins {
    id("fleet.spring-boot-app")
}

dependencies {
    implementation(project(":fleet-common"))
    implementation("org.springframework.boot:spring-boot-starter-batch")
    implementation("org.springframework.boot:spring-boot-starter-opentelemetry")
    testImplementation("org.springframework.boot:spring-boot-starter-test")
    testImplementation("org.springframework.boot:spring-boot-starter-opentelemetry-test")
}
