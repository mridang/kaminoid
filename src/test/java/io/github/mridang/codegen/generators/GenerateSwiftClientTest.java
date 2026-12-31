package io.github.mridang.codegen.generators;

import static org.assertj.core.api.Assertions.assertThat;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.parallel.ResourceAccessMode;
import org.junit.jupiter.api.parallel.ResourceLock;

class GenerateSwiftClientTest {

  private static final Path OUTPUT_DIR =
      Path.of("src/spec/resources/generated/swift").toAbsolutePath();

  @Test
  @ResourceLock(value = "generated-swift", mode = ResourceAccessMode.READ_WRITE)
  void generatesTheSwiftClientFromThePetstoreSpec() throws IOException {
    ClientGenerator.generateClient("swift-plus", Map.of("packageName", "PetstoreClient"), OUTPUT_DIR);
  }

  /**
   * A query/header/form/cookie parameter declared {@code deprecated: true} in the
   * spec must surface that signal on the per-operation Options struct field, not
   * just on operations and model properties. The fixture op {@code
   * findPetsByStatus} has a {@code status} query parameter marked deprecated, so
   * its generated {@code FindPetsByStatusOptions.status} field must carry the
   * Swift {@code @available(*, deprecated, ...)} annotation, mirroring the
   * operation (api.mustache) and model-property (model.mustache) deprecation
   * idioms.
   *
   * <p>The type is intentionally left untouched ({@code String?}): {@code status}
   * has {@code allowEmptyValue: true} and must still accept an empty value — only
   * the deprecation marker is added.
   *
   * <p>Asserts against the committed golden tree (the same output the {@code
   * generate} test rewrites). A READ lock on the shared resource orders it after
   * {@code generate}'s READ_WRITE regeneration.
   */
  @Test
  @ResourceLock(value = "generated-swift", mode = ResourceAccessMode.READ)
  void deprecatedParamStatusIsMarkedDeprecatedInOptions() throws IOException {
    final String options =
        Files.readString(
            OUTPUT_DIR.resolve(
                "Sources/PetstoreClient/Api/Options/FindPetsByStatusOptions.swift"));

    // The status field must carry the Swift deprecation availability annotation.
    assertThat(options)
        .as("deprecated query param `status` must be marked deprecated in the Options struct")
        .contains("@available(*, deprecated, message: \"This parameter is deprecated.\")")
        .contains("public let status: String?");
  }

  /**
   * No line of generated Swift may end in whitespace. swift-format indents the blank lines of a
   * multi-line block comment, and the 6.4 formatter reports that as {@code
   * [TrailingWhitespace]} (the 6.2 formatter that formats the goldens accepts it), so a template
   * comment must never contain a blank line: one block comment per paragraph instead.
   *
   * <p>Reads the committed golden, so it fails until the goldens are regenerated after a template
   * edit, and needs no Docker.
   */
  @Test
  @ResourceLock(value = "generated-swift", mode = ResourceAccessMode.READ)
  void generatedSwiftHasNoTrailingWhitespace() throws IOException {
    final List<String> offenders;
    try (Stream<Path> walk = Files.walk(OUTPUT_DIR)) {
      offenders =
          walk.filter(Files::isRegularFile)
              .filter(p -> p.toString().endsWith(".swift"))
              .filter(p -> !p.toString().contains("/.build/"))
              .flatMap(
                  p -> {
                    try {
                      final List<String> lines = Files.readAllLines(p);
                      return java.util.stream.IntStream.range(0, lines.size())
                          .filter(i -> lines.get(i).matches(".*[ \\t]+$"))
                          .mapToObj(i -> OUTPUT_DIR.relativize(p) + ":" + (i + 1));
                    } catch (IOException e) {
                      throw new java.io.UncheckedIOException(e);
                    }
                  })
              .collect(Collectors.toList());
    }
    assertThat(offenders)
        .as("generated Swift lines that end in whitespace (a blank line inside a block comment?)")
        .isEmpty();
  }

  /**
   * The probe spec's only security scheme is a bearer token. The OAuth2 errors
   * belong to the root error hierarchy, so they must be generated anyway; the
   * authenticator tests, by contrast, must follow the schemes the spec declares,
   * which only works when they are registered after the spec has been read.
   */
  @Test
  void oauth2ErrorsAndSchemeTestsFollowTheSpec() throws IOException {
    final Path out = Path.of("build", "probe-schemes", "swift-plus").toAbsolutePath();
    if (Files.exists(out)) {
      try (Stream<Path> walk = Files.walk(out)) {
        walk.sorted(Comparator.reverseOrder()).forEach(p -> p.toFile().delete());
      }
    }
    ProbeGenerator.generate(
        "swift-plus",
        Map.of("packageName", "ProbeClient", "generateTests", "true", "skipFormatter", "true"),
        out);

    assertThat(out.resolve("Sources/ProbeClient/Errors/OAuth2ServerException.swift")).exists();
    assertThat(out.resolve("Sources/ProbeClient/Errors/OAuth2TokenException.swift")).exists();
    assertThat(out.resolve("Tests/ProbeClientTests/BearerAuthenticatorTests.swift")).exists();
    assertThat(out.resolve("Tests/ProbeClientTests/BasicAuthenticatorTests.swift")).doesNotExist();
    assertThat(out.resolve("Tests/ProbeClientTests/ApiKeyAuthenticatorTests.swift")).doesNotExist();
    assertThat(out.resolve("Tests/ProbeClientTests/OAuth2TokenManagerTests.swift")).doesNotExist();
    assertThat(out.resolve("Tests/ProbeClientTests/OpenIdConnectAuthenticatorTests.swift")).doesNotExist();
  }
}
