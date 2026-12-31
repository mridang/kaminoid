package io.github.mridang.codegen.spec.python;

import io.github.mridang.codegen.spec.LanguageSpec;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Tag;

@Tag("python")
interface PythonSpec extends LanguageSpec {

  @Override
  default String getGeneratorName() {
    return "python-plus";
  }



  @Override
  default Map<String, Object> getCodegenProperties() {
    return Map.of("packageName", "petstore_client", "projectName", "petstore-client");
  }

  @Override
  default List<String> getSetupCommands() {
    return List.of(
        /* pip runs as root here and turns its cache off ("The cache has been disabled")
         * when the cache folder is not owned by root. The mounted folder belongs to the
         * runner user, and a restored cache is extracted as that user too, so it is handed
         * to root before pip runs. */
        "mkdir -p /root/.cache/python/pip && chown -R root:root /root/.cache/python/pip",
        "pip install --quiet -e . --group dev");
  }

  @Override
  default Map<String, String> getCacheEnv() {
    /* PIP_CACHE_DIR redirects the wheel cache. No compile artifacts to
     * cache for Python. */
    return Map.of(
        "PIP_CACHE_DIR", "/root/.cache/python/pip",
        /* The type checker and linter keep content-keyed caches, so a warm
         * cache only skips unchanged files and never hides a finding. */
        "MYPY_CACHE_DIR", "/root/.cache/python/mypy",
        "RUFF_CACHE_DIR", "/root/.cache/python/ruff");
  }
}
