package io.github.mridang.codegen.spec.parity;

import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.TreeSet;

/**
 * Compares the names of the shared tests of every SDK. The SDKs agree when each name is declared
 * the same number of times in each of them. Where they do not, the number most languages have is
 * taken as the expected one (the higher number on a tie), so a language that lacks a test the
 * others have reads as missing it, and a test few languages have reads as extra in those.
 *
 * <p>Names are compared as their letters and digits alone, because {@code AJSONBody} and "a JSON
 * body" are one name; they are shown in the spelling that separates the most words.
 */
public final class TestNameParity {

  /** One name that a language declares another number of times than expected. */
  record Gap(String name, int expected, int actual) {
    @Override
    public String toString() {
      return expected <= 1 && actual <= 1
          ? name
          : name + " (" + actual + " declared, " + expected + " expected)";
    }
  }

  /** The number of declarations by comparable name, then by language. */
  private final Map<String, Map<String, Integer>> counts = new TreeMap<>();

  private final Map<String, String> shown = new HashMap<>();
  private final Map<String, Integer> expected = new HashMap<>();
  private final Map<String, Integer> totals = new LinkedHashMap<>();
  private final Map<String, Integer> specifics = new LinkedHashMap<>();

  /** Compares the tests of each language; those in a specifics group are only counted. */
  public TestNameParity(Map<String, List<TestNameIndex.Declaration>> suites) {
    Set<String> vocabulary = new HashSet<>();
    suites.forEach(
        (language, tests) -> {
          totals.put(language, tests.size());
          specifics.put(
              language,
              (int) tests.stream().filter(TestNameIndex.Declaration::specific).count());
          for (TestNameIndex.Declaration test : tests) {
            if (!test.specific()) {
              String words = TestNameIndex.words(language, test.name());
              String key = words.replace(" ", "");
              counts.computeIfAbsent(key, k -> new TreeMap<>()).merge(language, 1, Integer::sum);
              shown.merge(key, words, (a, b) -> wordCount(b) > wordCount(a) ? b : a);
              if (!"go".equals(language)) {
                vocabulary.addAll(List.of(words.split(" ", -1)));
              }
            }
          }
        });
    shown.replaceAll((key, words) -> separateArticles(words, vocabulary));
    counts.forEach((key, languages) -> expected.put(key, usualCount(languages)));
  }

  /** The languages, in the order given. */
  Collection<String> languages() {
    return totals.keySet();
  }

  /** The number of tests of a language, the specific ones included. */
  int total(String language) {
    return totals.getOrDefault(language, 0);
  }

  /** The number of tests in the specifics group of a language. */
  int specific(String language) {
    return specifics.getOrDefault(language, 0);
  }

  /** The names the language declares fewer times than expected. */
  List<Gap> missing(String language) {
    return gaps(language).stream().filter(gap -> gap.actual() < gap.expected()).toList();
  }

  /** The names the language declares more times than expected. */
  List<Gap> extra(String language) {
    return gaps(language).stream().filter(gap -> gap.actual() > gap.expected()).toList();
  }

  /** The names the language declares more than once, where the languages do not all agree. */
  List<Gap> duplicated(String language) {
    List<Gap> found = new ArrayList<>();
    counts.forEach(
        (key, languages) -> {
          int actual = languages.getOrDefault(language, 0);
          if (actual > 1 && !agrees(key)) {
            found.add(gap(key, actual));
          }
        });
    return found;
  }

  /** The number of names any language declares that this one does not declare at all. */
  long absent(String language) {
    return counts.values().stream().filter(c -> !c.containsKey(language)).count();
  }

  private List<Gap> gaps(String language) {
    List<Gap> found = new ArrayList<>();
    counts.forEach(
        (key, languages) -> {
          int actual = languages.getOrDefault(language, 0);
          if (actual != expected.getOrDefault(key, 0)) {
            found.add(gap(key, actual));
          }
        });
    return found;
  }

  private Gap gap(String key, int actual) {
    return new Gap(shown.getOrDefault(key, key), expected.getOrDefault(key, 0), actual);
  }

  private boolean agrees(String key) {
    Map<String, Integer> languages = counts.getOrDefault(key, Map.of());
    return languages.size() == totals.size() && new HashSet<>(languages.values()).size() == 1;
  }

  private int usualCount(Map<String, Integer> languages) {
    Map<Integer, Integer> votes = new TreeMap<>();
    totals.keySet().forEach(l -> votes.merge(languages.getOrDefault(l, 0), 1, Integer::sum));
    int best = 0;
    for (Map.Entry<Integer, Integer> vote : votes.entrySet()) {
      if (vote.getValue() >= votes.getOrDefault(best, 0)) {
        best = vote.getKey();
      }
    }
    return best;
  }

  /**
   * The names the languages do not agree on, grouped when two have the same words in another order,
   * or differ in one word that is replaced, added or left out. Such a group is most likely one test
   * under several names. A name that resembles no other is not in a group.
   */
  List<List<String>> similarNames() {
    List<String> open = counts.keySet().stream().filter(key -> !agrees(key)).toList();
    Map<String, String> parents = new HashMap<>();
    Map<String, String> firstWith = new HashMap<>();
    for (String key : open) {
      List<String> words = sortedWords(key);
      Set<String> signatures = new TreeSet<>(Set.of(String.join(" ", words)));
      if (words.size() > 3) {
        for (int i = 0; i < words.size(); i++) {
          List<String> without = new ArrayList<>(words);
          without.remove(i);
          signatures.add(String.join(" ", without));
        }
      }
      for (String signature : signatures) {
        String other = firstWith.putIfAbsent(signature, key);
        if (other != null) {
          parents.put(root(parents, key), root(parents, other));
        }
      }
    }
    Map<String, List<String>> groups = new TreeMap<>();
    for (String key : open) {
      groups.computeIfAbsent(root(parents, key), k -> new ArrayList<>()).add(key);
    }
    return groups.values().stream().filter(group -> group.size() > 1).toList();
  }

  private static String root(Map<String, String> parents, String key) {
    String at = key;
    String parent = parents.getOrDefault(at, at);
    while (!parent.equals(at)) {
      at = parent;
      parent = parents.getOrDefault(at, at);
    }
    return at;
  }

  private List<String> sortedWords(String key) {
    return List.of(shown.getOrDefault(key, key).split(" ", -1)).stream().sorted().toList();
  }

  /** The whole comparison as text to work from. */
  public String report() {
    StringBuilder out = new StringBuilder(1 << 20);
    long agreed = counts.keySet().stream().filter(this::agrees).count();
    out.append("TEST NAME PARITY\n\n")
        .append(counts.size()).append(" different names, ")
        .append(agreed).append(" the same in every language\n\n")
        .append("missing:    names declared fewer times than in most languages\n")
        .append("extra:      names declared more times than in most languages\n")
        .append("duplicated: names declared more than once, where the languages disagree\n")
        .append("absent:     names of any language that this one does not declare at all\n\n")
        .append(row("language", "tests", "specific", "missing", "extra", "duplicated", "absent"));
    for (String language : languages()) {
      out.append(
          row(
              language,
              total(language),
              specific(language),
              missing(language).size(),
              extra(language).size(),
              duplicated(language).size(),
              absent(language)));
    }

    List<List<String>> similar = similarNames();
    Map<String, Integer> groupOf = new HashMap<>();
    out.append("\n\nLIKELY RENAMES: ").append(similar.size())
        .append(" groups of names that differ in word order or in one word\n");
    for (int i = 0; i < similar.size(); i++) {
      out.append("\n[").append(i + 1).append("]\n");
      for (String key : similar.get(i)) {
        groupOf.put(shown.getOrDefault(key, key), i + 1);
        Map<String, Integer> languages = counts.getOrDefault(key, Map.of());
        out.append("  ").append(shown.getOrDefault(key, key)).append("\n      ")
            .append(languages.size()).append(": ").append(describe(languages)).append('\n');
      }
    }

    for (String language : languages()) {
      out.append("\n\n").append("=".repeat(20)).append(' ').append(language).append('\n');
      section(out, "missing", missing(language), groupOf);
      section(out, "extra", extra(language), groupOf);
      section(out, "duplicated", duplicated(language), groupOf);
    }
    return out.toString();
  }

  private static void section(
      StringBuilder out, String title, List<Gap> gaps, Map<String, Integer> groupOf) {
    out.append('\n').append(title).append(": ").append(gaps.size()).append('\n');
    for (Gap gap : gaps) {
      Integer group = groupOf.get(gap.name());
      out.append("  ").append(gap).append(group == null ? "" : "  [" + group + "]").append('\n');
    }
  }

  private static String describe(Map<String, Integer> languages) {
    List<String> parts = new ArrayList<>();
    languages.forEach((language, n) -> parts.add(n == 1 ? language : language + " x" + n));
    return String.join(", ", parts);
  }

  private static String row(Object... cells) {
    return String.format("%-10s %7s %9s %8s %7s %11s %7s%n", cells);
  }

  private static int wordCount(String words) {
    return words.split(" ", -1).length;
  }

  /** Go cannot separate an article from an acronym ({@code AJSONBody}), so it is done here. */
  private static String separateArticles(String words, Set<String> vocabulary) {
    List<String> out = new ArrayList<>();
    for (String word : words.split(" ", -1)) {
      boolean joined =
          word.length() > 2
              && word.startsWith("a")
              && !vocabulary.contains(word)
              && vocabulary.contains(word.substring(1));
      out.add(joined ? "a " + word.substring(1) : word);
    }
    return String.join(" ", out);
  }
}
