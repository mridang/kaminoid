package io.github.mridang.codegen.spec.parity;

import static org.assertj.core.api.Assertions.assertThat;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.function.Consumer;
import java.util.regex.Pattern;
import java.util.stream.Stream;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;
import org.junit.jupiter.api.parallel.ResourceAccessMode;
import org.junit.jupiter.api.parallel.ResourceLock;
import org.junit.jupiter.api.parallel.ResourceLocks;

/**
 * Holds the test suites of the generated SDKs to one standard: the same test names, the same number
 * of times, in every language. Everything is read from the goldens; there is no list to maintain.
 * What only one language can test goes in its specifics group, see {@link TestNameIndex}.
 *
 * <p>A generator test rewrites its golden while this reads it, so every golden is read under its
 * lock.
 *
 * <p>{@code -DparityReport=<file>} also writes the whole comparison to a file to work from, and
 * {@code -DparityDump=<file>} writes every test as one tab separated row: language, shared or
 * specific, comparable words, name and location.
 */
@ResourceLocks({
  @ResourceLock(value = "generated-csharp", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-dart", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-elixir", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-go", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-java", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-kotlin", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-node", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-php", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-python", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-ruby", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-rust", mode = ResourceAccessMode.READ),
  @ResourceLock(value = "generated-swift", mode = ResourceAccessMode.READ)
})
class TestNamesParityTest {

  private static final Path GENERATED = Path.of("src/spec/resources/generated");
  private static final int SHOWN = 25;

  private static final Set<String> VAGUE =
      Set.of("works", "it works", "it just works", "basic", "happy path", "smoke test", "default");
  private static final Pattern ENDS_IN_DIGIT = Pattern.compile("\\d$");
  private static final Pattern BEHAVIOUR_ID =
      Pattern.compile("(?<![A-Za-z0-9])(?!(?:sha|s)256(?![A-Za-z0-9]))[a-z]+\\d{3}(?![A-Za-z0-9])");

  private static final Map<String, List<TestNameIndex.Declaration>> SUITES = new TreeMap<>();
  private static TestNameParity parity = new TestNameParity(Map.of());

  @BeforeAll
  static void scan() throws IOException {
    for (String language : languages()) {
      SUITES.put(language, TestNameIndex.scan(language, GENERATED.resolve(language)));
    }
    parity = new TestNameParity(SUITES);
    String dump = System.getProperty("parityDump");
    if (dump != null) {
      List<String> rows = new ArrayList<>();
      SUITES.forEach(
          (language, tests) ->
              tests.forEach(
                  test ->
                      rows.add(
                          String.join(
                              "\t",
                              language,
                              test.specific() ? "specific" : "shared",
                              TestNameIndex.words(language, test.name()),
                              test.name(),
                              test.location()))));
      Files.write(Path.of(dump), rows);
    }
    String report = System.getProperty("parityReport");
    if (report != null) {
      Files.writeString(Path.of(report), parity.report());
    }
  }

  /** The languages are the generated SDKs there are. */
  private static List<String> languages() throws IOException {
    try (Stream<Path> roots = Files.list(GENERATED)) {
      return roots
          .filter(Files::isDirectory)
          .map(root -> root.getFileName().toString())
          .sorted()
          .toList();
    }
  }

  @Test
  void everySdkHasTests() {
    assertThat(SUITES).hasSizeGreaterThan(1);
    assertThat(SUITES).allSatisfy((language, tests) -> assertThat(tests).as(language).isNotEmpty());
  }

  @TestFactory
  Stream<DynamicTest> everyLanguageHasTheSameTestNamesTheSameNumberOfTimes() {
    return forEachLanguage(TestNamesParityTest::assertSameNames);
  }

  private static void assertSameNames(String language) {
    List<TestNameParity.Gap> missing = parity.missing(language);
    List<TestNameParity.Gap> extra = parity.extra(language);
    assertThat(missing.size() + extra.size())
        .as(
            "%s does not have the test names of the other languages%n%s%s%s"
                + "Write every name with -DparityReport=<file>.%n",
            language,
            listed("missing", missing),
            listed("extra", extra),
            listed("duplicated", parity.duplicated(language)))
        .isZero();
  }

  @TestFactory
  Stream<DynamicTest> theTestsOfOneLanguageAloneAreBelowOnePercent() {
    return forEachLanguage(TestNamesParityTest::assertFewSpecifics);
  }

  private static void assertFewSpecifics(String language) {
    assertThat(parity.specific(language) * 100)
        .as(
            "%s has %d of its %d tests in its specifics group; the limit is 1 percent",
            language, parity.specific(language), parity.total(language))
        .isLessThan(parity.total(language));
  }

  @TestFactory
  Stream<DynamicTest> everyTestNameSaysWhatIsChecked() {
    return forEachLanguage(TestNamesParityTest::assertClearNames);
  }

  private static void assertClearNames(String language) {
    List<String> found = new ArrayList<>();
    for (TestNameIndex.Declaration test : SUITES.getOrDefault(language, List.of())) {
      String words = TestNameIndex.words(language, test.name());
      List<String> faults = new ArrayList<>();
      if (words.split(" ", -1).length < 3) {
        faults.add("fewer than three words");
      }
      if (VAGUE.contains(words)) {
        faults.add("vague");
      }
      if (ENDS_IN_DIGIT.matcher(words).find()) {
        faults.add("ends in a digit");
      }
      if (BEHAVIOUR_ID.matcher(test.name()).find()
          || BEHAVIOUR_ID.matcher(test.identifier().replace('_', ' ')).find()) {
        faults.add("contains a behaviour id");
      }
      if (!faults.isEmpty()) {
        found.add(test.location() + " " + test.name() + ": " + String.join(", ", faults));
      }
    }
    assertThat(found).as("%s test names that do not say what is checked", language).isEmpty();
  }

  private static Stream<DynamicTest> forEachLanguage(Consumer<String> check) {
    return SUITES.keySet().stream()
        .map(language -> DynamicTest.dynamicTest(language, () -> check.accept(language)));
  }

  private static String listed(String title, List<TestNameParity.Gap> gaps) {
    StringBuilder out = new StringBuilder(title + ": " + gaps.size() + "\n");
    gaps.stream().limit(SHOWN).forEach(gap -> out.append("  ").append(gap).append('\n'));
    if (gaps.size() > SHOWN) {
      out.append("  and ").append(gaps.size() - SHOWN).append(" more\n");
    }
    return out.toString();
  }
}
