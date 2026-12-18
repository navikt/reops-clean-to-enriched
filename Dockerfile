# Stage 1: Build the jar. bootJar also downloads fresh IPtoASN country data (fetchIpCountry in build.gradle.kts).
FROM eclipse-temurin:25-jdk AS builder
WORKDIR /build

COPY gradlew gradlew
COPY gradle gradle
RUN ./gradlew --version

COPY build.gradle.kts settings.gradle.kts gradle.properties ./
RUN ./gradlew dependencies --no-daemon || true

COPY src src
RUN ./gradlew bootJar --no-daemon

# Stage 2: Runtime image
FROM europe-north1-docker.pkg.dev/cgr-nav/pull-through/nav.no/jre:openjdk-25
LABEL maintainer="team-researchops"
WORKDIR /app
COPY --from=builder /build/build/libs/app.jar ./app.jar
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "app.jar"]
