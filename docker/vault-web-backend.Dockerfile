FROM eclipse-temurin:21-jdk@sha256:8ad118b146aa92da815b576441acd6b42b38236797ad0b6edc8c200b85bb0734 AS build
WORKDIR /workspace

COPY services/vault-web/backend /workspace
RUN chmod +x mvnw && ./mvnw -DskipTests clean package
RUN JAR_PATH="$(ls target/*.jar | grep -Ev 'plain|original' | head -n1)" \
    && cp "$JAR_PATH" /workspace/app.jar

FROM eclipse-temurin:21-jre@sha256:d77e090ae1f6970c047b443c6f0a6c1358b0426d44432bb5a7753408cd43de0d
WORKDIR /app
COPY --from=build /workspace/app.jar /app/app.jar
RUN mkdir -p /app/uploads/profile-pictures \
    && chown 10001:10001 /app/uploads /app/uploads/profile-pictures

EXPOSE 8080
USER 10001:10001
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
