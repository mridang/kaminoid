package io.github.mridang.codegen.spec.parity;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Stream;
import javax.annotation.Nullable;

/**
 * The name of every test of one generated SDK, read from the test declarations in its sources. It
 * finds a test by the marker its framework needs ({@code @Test}, {@code [Fact]}, {@code #[test]},
 * {@code def test_}, {@code it('...')}) and needs no id, no list and no metadata of ours.
 *
 * <p>A test that only one language needs sits in that language's specifics group: a class, module,
 * {@code describe} or {@code group} named "language specifics" in the idiom of the language, or a
 * file of that name. The end of a group is read from the indentation, which is reliable because a
 * formatter writes the goldens.
 */
public final class TestNameIndex {

  /**
   * One test declaration.
   *
   * @param name the name a runner shows: the display name when there is one, else the identifier
   * @param identifier the declared identifier, or the name again when a test has only a sentence
   * @param location the file and line of the declaration
   * @param specific whether the test is in the language's specifics group
   */
  public record Declaration(String name, String identifier, String location, boolean specific) {}

  /**
   * How one language declares a test.
   *
   * @param extension the end of the name of a source file that can hold tests
   * @param marker what starts a test, always at the start of a line
   * @param identifier the declared identifier after the marker, or null when the test has only a
   *     sentence, which then follows the marker directly
   * @param display the display name, or null when the language has none
   * @param group what opens a class, module or describe block, with its name in a group
   */
  private record Style(
      String extension,
      Pattern marker,
      @Nullable Pattern identifier,
      @Nullable Pattern display,
      Pattern group) {}

  /** One or more adjacent string literals, joined with {@code +}, {@code .} or nothing. */
  private static final String LITERAL =
      "(?:\"(?:[^\"\\\\\\n]|\\\\.)*\"|'(?:[^'\\\\\\n]|\\\\.)*'|`(?:[^`\\\\]|\\\\.)*`)";

  private static final String LITERALS = "(" + LITERAL + "(?:\\s*[+.]?\\s*" + LITERAL + ")*+)";

  private static final Pattern ONE_LITERAL = Pattern.compile(LITERAL);
  private static final Pattern SENTENCE = Pattern.compile("\\s*\\(?\\s*" + LITERALS);

  private static final Pattern JUNIT =
      line("@(?:Test|ParameterizedTest|RepeatedTest|TestFactory|TestTemplate)\\b");
  private static final Pattern JUNIT_DISPLAY =
      Pattern.compile("@DisplayName\\(\\s*" + LITERALS);
  private static final Pattern TYPE = line("(?:[\\w@]+\\s+)*(?:class|object|struct|enum)\\s+(\\w+)");

  private static final Map<String, Style> STYLES =
      Map.ofEntries(
          Map.entry(
              "java",
              new Style(
                  ".java", JUNIT, Pattern.compile("\\bvoid\\s+(\\w+)\\s*\\("), JUNIT_DISPLAY, TYPE)),
          Map.entry(
              "kotlin",
              new Style(
                  ".kt",
                  JUNIT,
                  Pattern.compile("\\bfun\\s+(\\w+|`[^`]+`)\\s*\\("),
                  JUNIT_DISPLAY,
                  TYPE)),
          Map.entry(
              "csharp",
              new Style(
                  ".cs",
                  line("\\[(?:Fact|Theory)\\b"),
                  Pattern.compile("\\b(?:void|Task)\\s+(\\w+)\\s*\\("),
                  Pattern.compile("\\bDisplayName\\s*=\\s*" + LITERALS),
                  TYPE)),
          Map.entry(
              "swift",
              new Style(
                  ".swift",
                  line("@Test\\b"),
                  Pattern.compile("\\bfunc\\s+(\\w+)\\s*\\("),
                  Pattern.compile("@Test\\(\\s*" + LITERALS),
                  line("(?:@\\w+(?:\\([^)]*\\))?\\s+)*(?:[\\w@]+\\s+)*(?:class|object|struct|enum)\\s+(\\w+)"))),
          Map.entry(
              "go",
              new Style(
                  "_test.go",
                  line("(?=func\\s+Test\\w*\\(\\w+ \\*testing\\.T\\))"),
                  Pattern.compile("func\\s+(\\w+)"),
                  null,
                  // Go has no group; a specific test is in language_specifics_test.go, or its
                  // subject is LanguageSpecifics.
                  Pattern.compile("^func\\s+Test(LanguageSpecifics)_", Pattern.MULTILINE))),
          Map.entry(
              "rust",
              new Style(
                  ".rs",
                  line("#\\[(?:\\w+::)?test\\b"),
                  Pattern.compile("\\bfn\\s+(\\w+)\\s*[(<]"),
                  null,
                  line("(?:pub\\s+)?mod\\s+(\\w+)\\s*\\{"))),
          Map.entry(
              "python",
              new Style(
                  ".py",
                  line("(?=(?:async\\s+)?def\\s+test\\w*\\()"),
                  Pattern.compile("def\\s+(\\w+)"),
                  null,
                  line("class\\s+(\\w+)"))),
          Map.entry(
              "elixir",
              new Style(
                  ".exs",
                  line("test(?=\\s+\")"),
                  null,
                  null,
                  line("describe\\s+" + LITERALS))),
          Map.entry(
              "ruby",
              new Style(
                  ".rb",
                  line("(?:(?:it|specify|test)(?=\\s*\\(?\\s*['\"])|(?=def\\s+test_))"),
                  null,
                  null,
                  line("(?:describe\\s+" + LITERALS + "|class\\s+(\\w+))"))),
          Map.entry(
              "node",
              new Style(
                  ".ts",
                  line("(?:test|it)(?:\\.\\w+)*(?=\\s*[(`])"),
                  null,
                  null,
                  line("describe(?:\\.\\w+)*\\(\\s*" + LITERALS))),
          Map.entry(
              "php",
              new Style(
                  ".php",
                  line("(?:test|it)(?=\\(\\s*['\"])"),
                  null,
                  null,
                  line("describe\\(\\s*" + LITERALS))),
          Map.entry(
              "dart",
              new Style(
                  ".dart",
                  line("test(?=\\()"),
                  null,
                  null,
                  line("group\\(\\s*" + LITERALS))));

  private static final Set<String> SKIPPED_DIRECTORIES =
      Set.of(
          "node_modules", "vendor", ".out", "build", "target", "deps", "_build", ".dart_tool",
          ".build", "bin", "obj", ".gradle", ".git", ".pytest", ".venv");

  private static final Pattern SPECIFICS = Pattern.compile("(?:test)?languagespecifics(?:tests?)?");
  private static final Pattern RUBY_METHOD = Pattern.compile("def\\s+(test_\\w+)");

  /** What Go puts in front of a test name: the subject, and the scheme it is about. */
  private static final Pattern GO_SUBJECT =
      Pattern.compile("^Test(SchemeAuthenticator_\\w*?Authenticator_?|[^_]*_|)");

  private static final Pattern TEST_PREFIX = Pattern.compile("^test(_|(?=[A-Z0-9]))");
  private static final Pattern ACRONYM = Pattern.compile("([A-Z]+)([A-Z][a-z])");
  private static final Pattern CAMEL = Pattern.compile("([a-z0-9])([A-Z])");

  private TestNameIndex() {}

  private static Pattern line(String pattern) {
    return Pattern.compile("^[ \\t]*" + pattern, Pattern.MULTILINE);
  }

  /**
   * Every test of the SDK under {@code root}.
   *
   * @param language the short language id
   * @param root the generated SDK
   */
  public static List<Declaration> scan(String language, Path root) {
    String extension = style(language).extension();
    List<Declaration> found = new ArrayList<>();
    try (Stream<Path> files = Files.walk(root)) {
      for (Path file :
          files
              .filter(Files::isRegularFile)
              .filter(p -> p.toString().endsWith(extension))
              .filter(p -> !skipped(root.relativize(p)))
              .sorted()
              .toList()) {
        found.addAll(read(language, root.relativize(file).toString(), Files.readString(file)));
      }
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
    return found;
  }

  private static boolean skipped(Path file) {
    for (Path part : file) {
      if (SKIPPED_DIRECTORIES.contains(part.toString())) {
        return true;
      }
    }
    return false;
  }

  /** The tests of one source file. A marker whose name cannot be read is an error, never skipped. */
  static List<Declaration> read(String language, String file, String text) {
    Style style = style(language);
    String stem = file.substring(file.lastIndexOf('/') + 1).replaceFirst("\\..*$", "");
    boolean specificFile = isSpecifics(stem);
    List<int[]> groups = specificGroups(style, text);
    List<Declaration> found = new ArrayList<>();
    Matcher marker = style.marker().matcher(text);
    int previousEnd = 0;
    while (marker.find()) {
      int at = marker.start();
      String location = file + ":" + text.substring(0, marker.end() + 1).lines().count();
      String identifier;
      String name;
      if (style.identifier() == null) {
        name = sentence(text, marker);
        identifier = name;
      } else {
        // The declaration is looked for up to the next marker and outside literals, so that the
        // data of a table test is never read as one.
        Matcher next = style.marker().matcher(text);
        int until = next.find(Math.min(marker.end() + 1, text.length())) ? next.start() : text.length();
        String code = maskLiterals(text.substring(marker.end(), until));
        Matcher declared = style.identifier().matcher(code);
        if (!declared.find()) {
          throw new IllegalStateException("No test name after the marker at " + location);
        }
        int declaredAt = marker.end() + declared.start();
        identifier = declared.group(1);
        name = identifier;
        if (style.display() != null) {
          // The annotations of a test can come in any order, so the display name can precede the
          // marker, but never the end of the declaration before it.
          Matcher display = style.display().matcher(text);
          display.region(Math.max(previousEnd, annotationsStart(text, at)), declaredAt);
          if (display.find()) {
            name = unquote(display.group(1));
          }
        }
        previousEnd = marker.end() + declared.end();
      }
      if (name.isBlank()) {
        throw new IllegalStateException("No test name after the marker at " + location);
      }
      boolean specific =
          specificFile || groups.stream().anyMatch(g -> g[0] <= at && at < g[1]);
      found.add(new Declaration(name, identifier, location, specific));
    }
    return found;
  }

  /**
   * The lower-case words of a test name, without what the language adds to every name.
   *
   * @param language the short language id
   * @param name a declared name
   */
  static String words(String language, String name) {
    String bare = "go".equals(language) ? GO_SUBJECT.matcher(name).replaceFirst("") : name;
    bare = TEST_PREFIX.matcher(bare).replaceFirst("").replace("'", "");
    bare = ACRONYM.matcher(bare).replaceAll("$1 $2");
    bare = CAMEL.matcher(bare).replaceAll("$1 $2");
    return bare.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]+", " ").trim();
  }

  private static Style style(String language) {
    Style style = STYLES.get(language);
    if (style == null) {
      throw new IllegalArgumentException("No test style for the language " + language);
    }
    return style;
  }

  private static boolean isSpecifics(String name) {
    return SPECIFICS
        .matcher(name.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]", ""))
        .matches();
  }

  /** The start and end offset of every specifics group of the source. */
  private static List<int[]> specificGroups(Style style, String text) {
    List<int[]> groups = new ArrayList<>();
    Matcher m = style.group().matcher(text);
    while (m.find()) {
      String name = m.group(1);
      if (name == null && m.groupCount() > 1) {
        name = m.group(2);
      }
      if (name != null && isSpecifics(name)) {
        groups.add(new int[] {m.start(), groupEnd(text, m.start(), m.end())});
      }
    }
    return groups;
  }

  /**
   * Where the block opened at {@code start} ends: the first later line that is indented no deeper
   * than the opening one and does not merely open the body with a brace.
   */
  private static int groupEnd(String text, int start, int from) {
    int indent = indent(text, start);
    int newline = text.indexOf('\n', from);
    while (newline >= 0 && newline + 1 < text.length()) {
      int line = newline + 1;
      int first = line + indent(text, line);
      if (first < text.length()
          && text.charAt(first) != '\n'
          && text.charAt(first) != '\r'
          && text.charAt(first) != '{'
          && first - line <= indent) {
        return first;
      }
      newline = text.indexOf('\n', line);
    }
    return text.length();
  }

  private static int indent(String text, int line) {
    int i = line;
    while (i < text.length() && (text.charAt(i) == ' ' || text.charAt(i) == '\t')) {
      i++;
    }
    return i - line;
  }

  /** Where the run of annotations that holds the marker at {@code at} starts. */
  private static int annotationsStart(String text, int at) {
    int start = at;
    while (start > 0) {
      int line = text.lastIndexOf('\n', start - 2) + 1;
      String previous = text.substring(line, start).trim();
      if (!previous.startsWith("@") && !previous.startsWith("[")) {
        break;
      }
      start = line;
    }
    return start;
  }

  /** The sentence that names the test after a call marker, past the table of an {@code each}. */
  private static String sentence(String text, Matcher marker) {
    int at = marker.end();
    if (marker.group().endsWith(".each")) {
      at = skipTable(text, at);
    }
    Matcher sentence = SENTENCE.matcher(text);
    sentence.region(at, text.length());
    if (sentence.lookingAt()) {
      return unquote(sentence.group(1));
    }
    Matcher method = RUBY_METHOD.matcher(text);
    method.region(at, text.length());
    return method.lookingAt() ? method.group(1) : "";
  }

  /** The offset after a balanced {@code (...)} or a template literal that opens at {@code at}. */
  private static int skipTable(String text, int at) {
    int depth = 0;
    int i = at;
    while (i < text.length()) {
      char c = text.charAt(i);
      if (c == '"' || c == '\'' || c == '`') {
        Matcher literal = ONE_LITERAL.matcher(text);
        literal.region(i, text.length());
        i = literal.lookingAt() ? literal.end() : i + 1;
      } else if (text.startsWith("//", i)) {
        int end = text.indexOf('\n', i);
        i = end < 0 ? text.length() : end;
      } else {
        if ("([{".indexOf(c) >= 0) {
          depth++;
        } else if (")]}".indexOf(c) >= 0) {
          depth--;
        }
        i++;
      }
      if (depth == 0) {
        return i;
      }
    }
    return i;
  }

  /** The text of a run of literals, with an escaped quote as itself and a control as a space. */
  private static String unquote(String literals) {
    StringBuilder joined = new StringBuilder();
    Matcher m = ONE_LITERAL.matcher(literals);
    while (m.find()) {
      joined.append(m.group(), 1, m.group().length() - 1);
    }
    return joined.toString().replaceAll("\\\\[nrt]", " ").replaceAll("\\\\(.)", "$1");
  }

  /**
   * The source with every comment and string literal blanked out, keeping every offset and every
   * line break, so that a keyword in a display name ("a class range") is never read as code.
   */
  private static String maskLiterals(String text) {
    StringBuilder out = new StringBuilder(text);
    int n = text.length();
    int i = 0;
    while (i < n) {
      int end;
      if (text.startsWith("//", i)) {
        end = text.indexOf('\n', i);
        end = end < 0 ? n : end;
      } else if (text.startsWith("/*", i)) {
        end = text.indexOf("*/", i + 2);
        end = end < 0 ? n : end + 2;
      } else if (text.startsWith("\"\"\"", i)) {
        end = text.indexOf("\"\"\"", i + 3);
        end = end < 0 ? n : end + 3;
      } else if (text.charAt(i) == '"' || text.charAt(i) == '\'') {
        end = literalEnd(text, i);
      } else {
        i++;
        continue;
      }
      for (int k = i; k < end; k++) {
        if (out.charAt(k) != '\n') {
          out.setCharAt(k, ' ');
        }
      }
      i = end;
    }
    return out.toString();
  }

  /** Where the quoted literal that opens at {@code start} ends, after its closing quote. */
  private static int literalEnd(String text, int start) {
    char quote = text.charAt(start);
    int j = start + 1;
    while (j < text.length() && text.charAt(j) != quote && text.charAt(j) != '\n') {
      j += text.charAt(j) == '\\' ? 2 : 1;
    }
    return j < text.length() && text.charAt(j) == quote ? j + 1 : Math.min(j, text.length());
  }
}
