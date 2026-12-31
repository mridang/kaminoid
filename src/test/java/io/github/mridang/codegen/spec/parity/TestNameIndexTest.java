package io.github.mridang.codegen.spec.parity;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

class TestNameIndexTest {

  /** One shared test before, one in, and one after the specifics group of each language. */
  private static final Map<String, String> SOURCES =
      Map.ofEntries(
          Map.entry(
              "java",
              """
              class FooTest {
                @Test
                @Tag("foo001")
                @DisplayName("a value is " + "kept")
                void aValueIsKept() {}

                @Nested
                class LanguageSpecifics {
                  @DisplayName("a record is read")
                  @Test
                  void aRecordIsRead() {}
                }

                // @Test is not a test here
                @ParameterizedTest(name = "{0}")
                @ValueSource(strings = {"void main("})
                void aNullIsRefused(String s) {}
              }
              """),
          Map.entry(
              "kotlin",
              """
              class FooTest {
                @Test
                @DisplayName("a value is kept")
                fun aValueIsKept() = helper()

                @Nested
                inner class LanguageSpecifics {
                  @Test
                  fun aRecordIsRead() = helper()
                }

                @Test
                fun aNullIsRefused() {}
              }
              """),
          Map.entry(
              "csharp",
              """
              public class FooTest
              {
                  [Fact(DisplayName = "a value is kept")]
                  public void AValueIsKept() {}
              }

              public class LanguageSpecificsTest
              {
                  [Fact(DisplayName = "a record is read")]
                  public async Task ARecordIsRead() {}
              }

              public class BarTest
              {
                  [Trait("bhv", "foo001")]
                  [Theory]
                  [InlineData("x")]
                  public void ANullIsRefused(string x) {}
              }
              """),
          Map.entry(
              "swift",
              """
              @Suite final class FooTests {
                // bhv: foo001
                @Test(
                  "a value is kept")
                func testAValueIsKept() {}
              }

              @Suite struct LanguageSpecificsTests {
                @Test("a record is read")
                func testARecordIsRead() {}
              }

              @Suite struct BarTests {
                @Test(arguments: ["a sentence that is data"])
                func testANullIsRefused(_ s: String) {}
              }
              """),
          Map.entry(
              "go",
              """
              func TestFoo_AValueIsKept(t *testing.T) {
              }

              func TestLanguageSpecifics_ARecordIsRead(t *testing.T) {
              }

              func TestMain(m *testing.M) {
              }

              func TestANullIsRefused(t *testing.T) {
              }
              """),
          Map.entry(
              "rust",
              """
              #[test]
              /* bhv: foo001 */
              fn a_value_is_kept() {}

              mod language_specifics {
                  #[test]
                  fn a_record_is_read() {}
              }

              #[tokio::test(flavor = "multi_thread")]
              async fn a_null_is_refused() {}
              """),
          Map.entry(
              "python",
              """
              class TestFoo:
                  @pytest.mark.bhv("foo001")
                  def test_a_value_is_kept(self) -> None:
                      pass

              class TestLanguageSpecifics:
                  async def test_a_record_is_read(
                      self,
                  ) -> None:
                      pass

              def test_a_null_is_refused() -> None:
                  pass
              """),
          Map.entry(
              "elixir",
              """
              defmodule FooTest do
                @tag bhv: "foo001"
                test "a value is kept" do
                  test = self()
                end

                describe "language specifics" do
                  test "a record is read" do
                  end
                end

                test "a null is refused", %{a: b} do
                end
              end
              """),
          Map.entry(
              "ruby",
              """
              describe Foo do
                # bhv: foo001
                it 'a value is kept' do
                end

                describe 'language specifics' do
                  it 'a record is read' do
                  end
                end

                def test_a_null_is_refused
                end
              end
              """),
          Map.entry(
              "node",
              """
              describe("Foo", () => {
                // bhv: foo001
                it("a value is kept", () => {
                  /x/.test("a string that is no test");
                });

                describe("language specifics", () => {
                  test("a record is read", () => {});
                });

                test.each([
                  ["(", "a (row"], // it's a comment
                ])("a null is refused", () => {});
              });
              """),
          Map.entry(
              "php",
              """
              test('a value is kept', function (): void {
              })->group('foo001');

              describe('language specifics', function (): void {
                  test('a record is read', function (): void {
                  });
              });

              it('a null is refused', function (): void {
              });
              """),
          Map.entry(
              "dart",
              """
              void main() {
                test('a value is kept', tags: ['foo001'], () {});

                group(
                  'language specifics',
                  () {
                    test('a record is read', () {});
                  },
                );

                test(
                  'a null '
                  "is refused",
                  () {},
                );
              }
              """));

  @Test
  void readsTheNamesAndTheSpecificsGroupOfEachLanguage() {
    assertThat(SOURCES)
        .allSatisfy(
            (language, source) -> {
              List<TestNameIndex.Declaration> tests = TestNameIndex.read(language, "foo", source);
              assertThat(tests.stream().map(t -> TestNameIndex.words(language, t.name())))
                  .as(language)
                  .containsExactly("a value is kept", "a record is read", "a null is refused");
              assertThat(tests.stream().map(TestNameIndex.Declaration::specific))
                  .as(language)
                  .containsExactly(false, true, false);
            });
  }

  @Test
  void aFileNamedLanguageSpecificsIsAGroup() {
    Map<String, Boolean> files =
        Map.of(
            "language_specifics_test.go", true,
            "a/LanguageSpecificsTest.php", true,
            "a/test_language_specifics.py", true,
            "language-specifics.test.ts", true,
            "a/language_specifics/foo_test.go", false,
            "a/more_language_specifics_test.go", false);
    assertThat(files)
        .allSatisfy(
            (file, specific) ->
                assertThat(TestNameIndex.read("go", file, "func TestFoo_ABC(t *testing.T) {\n}\n"))
                    .as(file)
                    .extracting(TestNameIndex.Declaration::specific)
                    .containsExactly(specific));
  }

  @Test
  void aSwiftSuiteWithAnAttributeArgumentIsAGroup() {
    String source =
        """
        @Suite("shared") final class SharedTests {
          @Test("a value is kept")
          func testAValueIsKept() {}
        }

        @Suite("language specifics") final class LanguageSpecifics {
          @Test("a record is read")
          func testARecordIsRead() {}
        }
        """;
    assertThat(TestNameIndex.read("swift", "foo.swift", source))
        .extracting(TestNameIndex.Declaration::specific)
        .containsExactly(false, true);
  }

  @Test
  void aTestWhoseNameCannotBeReadIsAnError() {
    assertThatThrownBy(() -> TestNameIndex.read("dart", "foo.dart", "void main() {\n  test(name);\n"))
        .isInstanceOf(IllegalStateException.class)
        .hasMessage("No test name after the marker at foo.dart:2");
  }

  @Test
  void theNumberMostLanguagesHaveIsTheExpectedOne() {
    TestNameParity parity =
        parity(
            Map.of(
                "java", List.of("a JSON body is read", "a value is kept", "a value is kept"),
                "node", List.of("a JSON body is read", "a value is kept"),
                "php", List.of("the value is kept", "a value is kept"),
                "go", List.of("TestFoo_AJSONBodyIsRead", "TestFoo_AValueIsKept")));

    assertThat(parity.missing("php")).hasToString("[a json body is read]");
    assertThat(parity.extra("php")).hasToString("[the value is kept]");
    assertThat(parity.extra("java")).hasToString("[a value is kept (2 declared, 1 expected)]");
    assertThat(parity.duplicated("java")).hasSize(1);
    assertThat(parity.missing("go")).isEmpty();
    assertThat(parity.extra("go")).isEmpty();
    assertThat(parity.similarNames()).containsExactly(List.of("avalueiskept", "thevalueiskept"));
    assertThat(parity.report()).contains("the value is kept\n      1: php\n");
  }

  private static TestNameParity parity(Map<String, List<String>> names) {
    Map<String, List<TestNameIndex.Declaration>> suites = new LinkedHashMap<>();
    names.forEach(
        (language, tests) ->
            suites.put(
                language,
                tests.stream()
                    .map(name -> new TestNameIndex.Declaration(name, name, "foo:1", false))
                    .toList()));
    return new TestNameParity(suites);
  }
}
