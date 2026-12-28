package io.github.mridang.codegen;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import org.junit.jupiter.api.Test;

class CliTest {

    private static final String SPEC = """
            openapi: 3.0.3
            info:
              title: Small
              version: 1.0.0
            paths:
              /things:
                get:
                  operationId: listThings
                  responses:
                    '204':
                      description: none
            """;

    /** A host whose disk is a map. */
    private static final class MapHost implements Host {

        final Map<String, String> files = new TreeMap<>(Map.of("spec.yaml", SPEC));

        final List<String> out = new ArrayList<>();

        final List<String> err = new ArrayList<>();

        @Override
        public String readFile(String path) {
            final String content = files.get(path);
            if (content == null) {
                throw new UncheckedIOException(new IOException("Cannot read " + path));
            }
            return content;
        }

        @Override
        public boolean exists(String path) {
            return files.containsKey(path);
        }

        @Override
        public void writeFile(String path, String content) {
            files.put(path, content);
        }

        @Override
        public void stdout(String line) {
            out.add(line);
        }

        @Override
        public void stderr(String line) {
            err.add(line);
        }
    }

    private static int run(MapHost host, String... args) {
        return Cli.run(args, host);
    }

    @Test
    void generatesOneLanguageIntoTheOutputFolder() {
        final MapHost host = new MapHost();

        final int status = run(host, "generate", "-i", "spec.yaml", "-g", "python", "-o", "out", "-p",
                "packageName=small");

        assertEquals(0, status, host.err.toString());
        assertTrue(host.files.containsKey("out/README.md"), host.files.keySet().toString());
        assertTrue(host.files.keySet().stream().anyMatch(path -> path.startsWith("out/small/")));
    }

    @Test
    void generatesEachLanguageIntoItsOwnFolder() {
        final MapHost host = new MapHost();

        assertEquals(0, run(host, "generate", "-i", "spec.yaml", "-g", "go,ruby-plus", "-o", "out"),
                host.err.toString());

        assertTrue(host.files.containsKey("out/go/README.md"));
        assertTrue(host.files.containsKey("out/ruby/README.md"));
        assertEquals(2, host.out.size());
    }

    @Test
    void readsTheOptionsOfAConfigurationFileAndTheCommandLineWins() {
        final MapHost host = new MapHost();
        host.files.put("config.yaml", "packageName: fromfile\nadditionalProperties:\n  clientClassName: Small\n");

        assertEquals(0, run(host, "generate", "-i", "spec.yaml", "-g", "python", "-o", "out", "-c", "config.yaml",
                "-p", "packageName=fromflag"), host.err.toString());

        assertTrue(host.files.keySet().stream().anyMatch(path -> path.startsWith("out/fromflag/")));
        assertTrue(host.files.values().stream().anyMatch(text -> text.contains("class Small")));
    }

    @Test
    void writesNoFileTheIgnoreFileNamesAndKeepsTheIgnoreFile() {
        final MapHost host = new MapHost();
        host.files.put("out/.openapi-generator-ignore", "README.md\n");

        assertEquals(0, run(host, "generate", "-i", "spec.yaml", "-g", "python", "-o", "out"), host.err.toString());

        assertTrue(!host.files.containsKey("out/README.md"));
        assertEquals("README.md\n", host.files.get("out/.openapi-generator-ignore"));
        assertTrue(!String.valueOf(host.files.get("out/.openapi-generator/FILES")).lines().anyMatch("README.md"::equals));
    }

    @Test
    void keepsAFileThatExistsWhenAskedTo() {
        final MapHost host = new MapHost();
        host.files.put("out/README.md", "mine");

        assertEquals(0, run(host, "generate", "-i", "spec.yaml", "-g", "python", "-o", "out", "-s"));

        assertEquals("mine", host.files.get("out/README.md"));
    }

    @Test
    void listsTheFilesOfADryRunAndWritesNothing() {
        final MapHost host = new MapHost();

        assertEquals(0, run(host, "generate", "-i", "spec.yaml", "-g", "python", "-o", "out", "--dry-run"));

        assertEquals(1, host.files.size());
        assertTrue(host.out.contains("out/README.md"));
    }

    @Test
    void printsTheHelpAndTheLanguages() {
        final MapHost host = new MapHost();

        assertEquals(2, run(host));
        assertEquals(0, run(host, "help"));
        assertEquals(0, run(host, "generate", "--help"));
        assertEquals(Cli.HELP, host.out.get(2));
        assertEquals(0, run(host, "list"));
        assertTrue(host.out.contains("swift"));
    }

    @Test
    void refusesArgumentsItCannotRun() {
        for (List<String> args : List.of(
                List.of("frobnicate"),
                List.of("generate", "-g", "python"),
                List.of("generate", "-i", "spec.yaml"),
                List.of("generate", "-i", "spec.yaml", "-g", "cobol"),
                List.of("generate", "-i", "spec.yaml", "-g", "python", "--nope"),
                List.of("generate", "-i", "spec.yaml", "-g", "python", "-t", "templates"),
                List.of("generate", "-i", "missing.yaml", "-g", "python"),
                List.of("generate", "-i", "spec.yaml", "-g", "python", "-c", "missing.yaml"))) {
            final MapHost host = new MapHost();

            assertEquals(2, Cli.run(args.toArray(String[]::new), host), args.toString());
            assertEquals(1, host.err.size(), args.toString());
            assertEquals(1, host.files.size(), args.toString());
        }
    }

    @Test
    void failsWithStatusOneWhenTheDocumentCannotBeGenerated() {
        final MapHost host = new MapHost();
        host.files.put("spec.yaml", "not: a document");

        assertEquals(1, run(host, "generate", "-i", "spec.yaml", "-g", "python"));
        assertTrue(host.err.get(0).startsWith("python was not generated: "), host.err.toString());
    }

    @Test
    void namesTheDocumentTheHostHasToFetch() {
        assertEquals("https://example.com/api.yaml",
                Cli.remoteSpec(new String[] {"generate", "-i", "https://example.com/api.yaml", "-g", "go"}));
        assertNull(Cli.remoteSpec(new String[] {"generate", "-i", "spec.yaml", "-g", "go"}));
        assertNull(Cli.remoteSpec(new String[] {"help"}));
    }
}
