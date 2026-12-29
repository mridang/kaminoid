package io.github.mridang.codegen.spec.parity;

import com.google.common.base.Splitter;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;

/**
 * The known gaps of the generated test suites, as {@code test-standardisation-pending.txt} lists
 * them, one {@code rule | behaviour id} per line. The static guard over the test sources and the
 * comparison of the tests that ran both read this one list, so there is no second allowance.
 */
public final class TestStandardisationPending {

  /** A shared behaviour that not every language declares a test for. */
  public static final String LANGUAGE_MISSING = "language-missing";

  /** A behaviour id that belongs to one language. */
  public static final String LANGUAGE_ONLY = "language-only";

  private final Map<String, Set<String>> byRule;

  private TestStandardisationPending(Map<String, Set<String>> byRule) {
    this.byRule = byRule;
  }

  /** A list with no known gaps. */
  public static TestStandardisationPending empty() {
    return new TestStandardisationPending(Map.of());
  }

  /** Reads the list from {@code file}. */
  public static TestStandardisationPending load(Path file) {
    try {
      return parse(Files.readString(file, StandardCharsets.UTF_8));
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }

  /** Reads the list from the text of the file; blank lines and {@code #} lines are ignored. */
  public static TestStandardisationPending parse(String text) {
    Map<String, Set<String>> byRule = new HashMap<>();
    for (String line : Splitter.on('\n').split(text)) {
      List<String> parts = Splitter.on('|').trimResults().splitToList(line);
      if (!line.startsWith("#") && parts.size() == 2) {
        byRule.computeIfAbsent(parts.get(0), rule -> new TreeSet<>()).add(parts.get(1));
      }
    }
    return new TestStandardisationPending(byRule);
  }

  /** The ids listed under {@code rule}. */
  public Set<String> ids(String rule) {
    return Set.copyOf(byRule.getOrDefault(rule, Set.of()));
  }

  /** Whether {@code id} is listed under {@code rule}. */
  public boolean lists(String rule, String id) {
    return byRule.getOrDefault(rule, Set.of()).contains(id);
  }
}
