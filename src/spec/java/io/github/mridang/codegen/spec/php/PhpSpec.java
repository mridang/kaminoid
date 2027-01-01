package io.github.mridang.codegen.spec.php;

import io.github.mridang.codegen.spec.LanguageSpec;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Tag;

@Tag("php")
interface PhpSpec extends LanguageSpec {

  @Override
  default String getGeneratorName() {
    return "php-plus";
  }



  @Override
  default Map<String, Object> getCodegenProperties() {
    return Map.of("invokerPackage", "PetstoreClient");
  }

  @Override
  default List<String> getSetupCommands() {
    /* The extensions and phpDocumentor are part of the image; only the SDK's own dependencies are
     * installed here, into the cached Composer folder. */
    return List.of("COMPOSER_PROCESS_TIMEOUT=600 composer install --no-interaction --prefer-dist");
  }

  @Override
  default Map<String, String> getCacheEnv() {
    /* COMPOSER_HOME owns composer config + the package cache; vendor/
     * stays project-local (no env-var redirect for it). */
    return Map.of("COMPOSER_HOME", "/root/.cache/php/composer");
  }
}
