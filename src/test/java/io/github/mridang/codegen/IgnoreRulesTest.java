package io.github.mridang.codegen;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.File;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.openapitools.codegen.ignore.CodegenIgnoreProcessor;

class IgnoreRulesTest {

    private static final String RULES = """
            # kept by hand
            README.md
            docs/
            !docs/keep.md
            src/**
            !src/main.py
            *.lock
            **/model/*.py
            /Makefile
            """;

    private static final List<String> PATHS = List.of("README.md", "sub/README.md", "docs/a.md", "docs/keep.md",
            "src/a/b.py", "src/main.py", "poetry.lock", "a/poetry.lock", "pkg/model/pet.py", "Makefile",
            "sub/Makefile", "setup.py");

    @Test
    void decidesAsTheUpstreamProcessorDoesWithTheSameFile(@TempDir Path folder) throws IOException {
        final Path file = folder.resolve(".openapi-generator-ignore");
        Files.writeString(file, RULES, StandardCharsets.UTF_8);
        final CodegenIgnoreProcessor upstream = new CodegenIgnoreProcessor(file.toFile());
        final IgnoreRules rules = IgnoreRules.parse(RULES);

        for (String path : PATHS) {
            assertEquals(upstream.allowsFile(new File(folder.toFile(), path)), rules.allows(path), path);
        }
        assertFalse(rules.allows("README.md"));
        assertTrue(rules.allows("setup.py"));
    }

    @Test
    void allowsEveryFileWithoutRules() {
        assertTrue(IgnoreRules.parse("").allows("README.md"));
    }
}
