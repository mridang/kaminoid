package io.github.mridang.codegen.spec.csharp;

import io.github.mridang.codegen.spec.LanguageSpec;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Tag;

@Tag("csharp")
interface CSharpSpec extends LanguageSpec {

  @Override
  default String getGeneratorName() {
    return "csharp-plus";
  }



  @Override
  default Map<String, Object> getCodegenProperties() {
    return Map.of("packageName", "PetstoreClient", "sourceFolder", "src");
  }

  @Override
  default List<String> getSetupCommands() {
    return List.of(
        "dotnet restore",
        /* Fetches the pinned docfx and csharpier from the local tool manifest
         * into the shared package cache, so the docs target does not download
         * docfx during the test. */
        "dotnet tool restore");
  }

  @Override
  default Map<String, String> getCacheEnv() {
    /* NUGET_PACKAGES relocates the global package cache; .nuget/packages
     * subtree survives across CSharpBuildSpec → CSharpClientSpec →
     * CSharpStaticAnalysisSpec. Project bin/ and obj/ stay local (would
     * need MSBuild BaseOutputPath property to relocate). */
    return Map.of(
        "NUGET_PACKAGES", "/root/.cache/csharp/nuget",
        /* Skip the first-run experience and telemetry round trips. */
        "DOTNET_CLI_TELEMETRY_OPTOUT", "1",
        "DOTNET_SKIP_FIRST_TIME_EXPERIENCE", "1",
        "DOTNET_NOLOGO", "1");
  }
}
