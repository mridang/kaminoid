package io.github.mridang.codegen.spec.rust;

import io.github.mridang.codegen.spec.LanguageSpec;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Tag;

@Tag("rust")
interface RustSpec extends LanguageSpec {

    @Override
    default String getGeneratorName() {
        return "rust-plus";
    }



    @Override
    default Map<String, Object> getCodegenProperties() {
        return Map.of("packageName", "petstore");
    }

    @Override
    default List<String> getSetupCommands() {
        /* `cargo nextest` is the runner that emits JUnit XML (cargo test
         * itself has no XML reporter, only stdout); the image installs it. The .config dir +
         * nextest.toml below tells nextest where to write the XML. */
        return List.of(
                /* The snapshot every spec restores is taken from the host's
                 * golden directory, which still holds the previous run's JUnit
                 * report; drop it so no later spec copies it back. */
                "find .out/reports -mindepth 1 -delete 2>/dev/null; true",
                "mkdir -p .config && printf '%s\\n%s\\n' '[profile.ci.junit]'"
                        + " 'path = \"junit.xml\"' > .config/nextest.toml");
    }

    @Override
    default Map<String, String> getCacheEnv() {
        /* CARGO_HOME holds the registry index + downloaded crate sources;
         * CARGO_TARGET_DIR holds compiled artifacts (debug/release/test/clippy
         * each get their own profile-keyed subdir, so cargo test → cargo
         * clippy doesn't invalidate cargo build). Together they let
         * RustBuildSpec → RustClientSpec → RustLintingSpec share every byte
         * of compile output across the inter-spec /work wipe. */
        return Map.of(
                "CARGO_HOME", "/root/.cache/rust/cargo",
                "CARGO_TARGET_DIR", "/root/.cache/rust/target");
    }
}
