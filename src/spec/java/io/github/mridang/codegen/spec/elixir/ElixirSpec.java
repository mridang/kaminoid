package io.github.mridang.codegen.spec.elixir;

import io.github.mridang.codegen.spec.LanguageSpec;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Tag;

@Tag("elixir")
interface ElixirSpec extends LanguageSpec {

  @Override
  default String getGeneratorName() {
    return "elixir-plus";
  }



  @Override
  default List<String> getSetupCommands() {
    /* The snapshot every spec restores is taken from the host's golden
     * directory, which still holds the previous run's JUnit report; drop it so
     * no later spec copies it back. */
    return List.of(
"find .out/reports -mindepth 1 -delete 2>/dev/null; true",
        "mix local.hex --if-missing --force && mix local.rebar --if-missing --force",
        "mix deps.get",
        /* Compile the dependencies once here so every spec starts from the
         * compiled snapshot instead of rebuilding them: the lint spec uses the
         * dev environment, the client spec the test environment. */
        "MIX_ENV=dev mix deps.compile",
        "MIX_ENV=test mix deps.compile");
  }

  @Override
  default Map<String, String> getCacheEnv() {
    /* MIX_HOME (runtime archives / hex+rebar plugin state), HEX_HOME
     * (registry cache), MIX_DEPS_PATH (downloaded dep sources) — all safe
     * to relocate outside /work. MIX_BUILD_PATH was tried in the previous
     * wave but broke the generated discriminator deserialization test
     * (ComposedSchemaTest oneOf → WetFood): Mix's runtime BEAM module
     * discovery resolves Model modules relative to the on-disk _build/
     * tree, and moving _build/ outside the project root made
     * Code.ensure_loaded?/1 miss the generated structs at the moment
     * the discriminator routes the JSON map into a typed struct,
     * leaving the result as a raw map. Keeping _build/ project-local
     * trades the per-spec compile cache for correctness — the wins on
     * Hex / deps still survive. */
    return Map.of(
        "MIX_HOME", "/root/.cache/elixir/mix",
        "HEX_HOME", "/root/.cache/elixir/hex",
        "MIX_DEPS_PATH", "/root/.cache/elixir/deps");
  }
}
