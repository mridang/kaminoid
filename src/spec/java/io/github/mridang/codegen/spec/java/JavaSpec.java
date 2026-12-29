package io.github.mridang.codegen.spec.java;

import io.github.mridang.codegen.spec.DockerImageSpec;
import io.github.mridang.codegen.spec.LanguageSpec;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Tag;
import org.testcontainers.utility.DockerImageName;

@Tag("java")
interface JavaSpec extends LanguageSpec, DockerImageSpec {

  /* Maven Central answers some downloads with 429, so the containers try Google's mirror first. A
   * profile rather than a mirrorOf entry, so that Central stays the fallback. */
  String MIRROR_SETTINGS_COMMAND =
      """
      mkdir -p /root/.m2 && cat > /root/.m2/settings.xml <<'XML'
      <settings>
        <profiles><profile><id>mirror</id>
          <repositories><repository><id>google-central</id><url>https://maven-central.storage-download.googleapis.com/maven2/</url></repository></repositories>
          <pluginRepositories><pluginRepository><id>google-central</id><url>https://maven-central.storage-download.googleapis.com/maven2/</url></pluginRepository></pluginRepositories>
        </profile></profiles>
        <activeProfiles><activeProfile>mirror</activeProfile></activeProfiles>
      </settings>
      XML
      """;

  @Override
  default String getGeneratorName() {
    return "java-plus";
  }

  @Override
  default DockerImageName getRuntimeImage() {
    return DockerImageName.parse("maven:3.9-eclipse-temurin-25-alpine");
  }

  @Override
  default String getDockerImage() {
    return "eclipse-temurin:25-jdk-alpine";
  }

  @Override
  default List<String> getSetupCommands() {
    /* The Maven image is Alpine and ships without make, which the SDK's own
     * docs target needs. Installed once with the shared container, with
     * retries because the package mirror is flaky on CI runners. */
    return List.of(
        MIRROR_SETTINGS_COMMAND,
        "for i in 1 2 3 4 5; do apk add --no-cache make && break;"
            + " echo \"apk attempt $i failed; retrying\" >&2; sleep 3; done;"
            + " command -v make > /dev/null || { echo \"make missing after retries\" >&2; exit 1; }");
  }

  @Override
  default Map<String, Object> getCodegenProperties() {
    return Map.of(
        "modelPackage", "com.example.petstore.models",
        "apiPackage", "com.example.petstore.api",
        "invokerPackage", "com.example.petstore");
  }

  @Override
  default Map<String, String> getCacheEnv() {
    /* Maven reads its local repository path from -Dmaven.repo.local; routing
     * it under /root keeps resolved JARs around across JavaBuildSpec →
     * JavaClientSpec → JavaStaticAnalysisSpec → JavaFormattingSpec. Project
     * target/ stays local (relocating it would need a pom property), so this
     * caches deps only — which is most of the cold-start cost. */
    return Map.of("MAVEN_OPTS", "-Dmaven.repo.local=/root/.cache/java/m2");
  }
}
