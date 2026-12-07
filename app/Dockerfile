FROM maven:3.9.9-eclipse-temurin-21 AS build
WORKDIR /build
COPY pom.xml .
COPY src src
RUN mvn -B -DskipTests package

FROM eclipse-temurin:21-jre
WORKDIR /opt/jvm-demo
COPY --from=build /build/target/jvm-demo.jar app.jar
USER 10001:10001
EXPOSE 8080
ENTRYPOINT ["java", "-Xms256m", "-Xmx256m", "-XX:+UseG1GC", "-XX:G1HeapRegionSize=1m", "-jar", "app.jar"]
