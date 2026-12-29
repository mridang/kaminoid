package io.github.mridang.codegen.spec.parity;

import static org.assertj.core.api.Assertions.assertThat;

import com.google.common.base.Splitter;
import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.regex.Pattern;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;

/**
 * Holds the test suites of the twelve generated SDKs to one standard, as {@link TestIdIndex}
 * reads them from the goldens: names that say what is checked, one name per behaviour in every
 * language, and every behaviour in every language.
 *
 * <p>What does not meet the standard yet is listed in {@code test-standardisation-pending.txt},
 * one {@code rule | id} per line. The list only shrinks: a new violation fails, and so does a line
 * that no longer names one.
 */
class TestIdIndexSuitesTest {

  private static final Path GENERATED = Path.of("src/spec/resources/generated");
  private static final Path PENDING =
      Path.of("src/spec/resources/test-standardisation-pending.txt");

  private static final Pattern ENDS_IN_DIGIT = Pattern.compile("\\d$");
  private static final Pattern SIZE = Pattern.compile("(^| )(100|150)( |$)");
  private static final Set<String> VAGUE =
      Set.of("works", "it works", "it just works", "basic", "happy path", "smoke test", "default");
  private static final Pattern GO_SUBJECT = Pattern.compile("^Test(SchemeAuthenticator_\\w*?Authenticator_?|[^_]*_)");
  private static final Pattern TEST_PREFIX = Pattern.compile("^test(_|(?=[A-Z0-9]))");
  private static final Pattern ACRONYM = Pattern.compile("([A-Z]+)([A-Z][a-z])");
  private static final Pattern CAMEL = Pattern.compile("([a-z0-9])([A-Z])");

  /** The names of the tests of each behaviour, by id and then by language. */
  private static final Map<String, Map<String, List<String>>> SUITES = new TreeMap<>();

  @BeforeAll
  static void scan() {
    for (String language : TestCatalogueExceptions.LANGUAGES) {
      for (TestIdIndex.Entry entry :
          TestIdIndex.scan(language, GENERATED.resolve(language)).entries()) {
        SUITES
            .computeIfAbsent(entry.id(), id -> new LinkedHashMap<>())
            .computeIfAbsent(language, l -> new ArrayList<>())
            .add(entry.names().get(entry.names().size() - 1));
      }
    }
  }

  @Test
  void everyTestNameSaysWhatItChecks() throws IOException {
    TreeSet<String> found = new TreeSet<>();
    SUITES.forEach(
        (id, languages) ->
            languages.forEach(
                (language, names) -> {
                  for (String name : names) {
                    String words = words(language, name);
                    if (ENDS_IN_DIGIT.matcher(words).find()
                        || SIZE.matcher(words).find()
                        || VAGUE.contains(words)
                        || words.split(" ", -1).length < 3) {
                      found.add(id);
                    }
                  }
                }));
    assertMatchesPending("vague-name", found);
  }

  @Test
  void aSharedBehaviourHasOneTestNameInEveryLanguage() throws IOException {
    TreeSet<String> found = new TreeSet<>();
    SUITES.forEach(
        (id, languages) -> {
          if (!id.startsWith("lang")) {
            Set<List<String>> names = new java.util.HashSet<>();
            languages.forEach(
                (language, tests) ->
                    names.add(
                        tests.stream()
                            .map(name -> words(language, name).replace(" ", ""))
                            .sorted()
                            .distinct()
                            .toList()));
            if (names.size() > 1) {
              found.add(id);
            }
          }
        });
    assertMatchesPending("name-differs", found);
  }

  @Test
  void aSharedBehaviourIsTestedInEveryLanguage() throws IOException {
    TestCatalogueExceptions exceptions =
        TestCatalogueExceptions.load(
            Path.of("src/spec/resources/test-catalogue-exceptions.txt"));
    TestCatalogue catalogue =
        TestCatalogue.load(Path.of("src/spec/resources/test-catalogue.txt"));
    TreeSet<String> found = new TreeSet<>();
    for (TestCatalogue.Behaviour behaviour : catalogue.all()) {
      if (behaviour.id().startsWith("lang")) {
        continue;
      }
      Map<String, List<String>> languages = SUITES.getOrDefault(behaviour.id(), Map.of());
      for (String language : TestCatalogueExceptions.LANGUAGES) {
        if (!languages.containsKey(language) && !exceptions.allows(language, behaviour.id())) {
          found.add(behaviour.id());
        }
      }
    }
    assertMatchesPending("language-missing", found);
  }

  @Test
  void aBehaviourOfOneLanguageIsNotAdded() throws IOException {
    TreeSet<String> found = new TreeSet<>();
    SUITES.keySet().stream().filter(id -> id.startsWith("lang")).forEach(found::add);
    assertMatchesPending("language-only", found);
  }

  @Test
  void everyBehaviourOfOneLanguageHasATest() throws IOException {
    TestCatalogue catalogue =
        TestCatalogue.load(Path.of("src/spec/resources/test-catalogue.txt"));
    TreeSet<String> orphaned = new TreeSet<>();
    for (TestCatalogue.Behaviour behaviour : catalogue.all()) {
      if (behaviour.id().startsWith("lang") && !SUITES.containsKey(behaviour.id())) {
        orphaned.add(behaviour.id());
      }
    }
    assertThat(orphaned).as("catalogue lines of one language that no test carries").isEmpty();
  }

  private static void assertMatchesPending(String rule, Set<String> found) throws IOException {
    TreeSet<String> listed = new TreeSet<>(TestStandardisationPending.load(PENDING).ids(rule));
    TreeSet<String> added = new TreeSet<>(found);
    added.removeAll(listed);
    TreeSet<String> stale = new TreeSet<>(listed);
    stale.removeAll(found);
    assertThat(added).as("new '%s' violations", rule).isEmpty();
    assertThat(stale).as("'%s' lines to remove from %s", rule, PENDING).isEmpty();
  }

  /** The lower-case words of a test name, without what the language adds to every name. */
  private static String words(String language, String name) {
    String bare = "go".equals(language) ? GO_SUBJECT.matcher(name).replaceFirst("") : name;
    bare = TEST_PREFIX.matcher(bare).replaceFirst("").replace("'", "");
    bare = ACRONYM.matcher(bare).replaceAll("$1 $2");
    bare = CAMEL.matcher(bare).replaceAll("$1 $2");
    return bare.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]+", " ").trim();
  }
}
