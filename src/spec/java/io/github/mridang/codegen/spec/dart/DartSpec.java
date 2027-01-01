package io.github.mridang.codegen.spec.dart;

import io.github.mridang.codegen.spec.LanguageSpec;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Tag;

@Tag("dart")
interface DartSpec extends LanguageSpec {

  @Override
  default String getGeneratorName() {
    return "dart-plus";
  }



  @Override
  default List<String> getSetupCommands() {
    /* Setup only resolves dependencies. It must not rewrite sources: every
     * spec restores the tree this setup leaves behind, so a `dart format` or
     * `dart fix --apply` here would make DartFormattingSpec and
     * DartLintingSpec check the rewritten tree instead of the committed
     * golden. The generator already runs its fixes and `dart format` at
     * generation time. */
    return List.of(
"dart pub get");
  }

  @Override
  default Map<String, String> getCacheEnv() {
    /* PUB_CACHE owns the resolved package sources. Project .dart_tool/
     * stays local (no env var for it). */
    return Map.of("PUB_CACHE", "/root/.cache/dart/pub");
  }
}
