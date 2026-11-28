FROM eclipse-temurin:17-jre-alpine

RUN apk add --no-cache curl \
    && addgroup -S app \
    && adduser -S app -G app

WORKDIR /app

# This is the tested artifact, not a second Gradle build.
COPY --chown=app:app artifact/demo.jar demo.jar

USER app
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "demo.jar"]
