package io.github.mridang.codegen.spec;

import static org.assertj.core.api.Assertions.assertThat;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.junit.jupiter.api.MethodOrderer;
import org.junit.jupiter.api.Order;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestMethodOrder;

/**
 * Base class for client integration specs. Validates that the pre-generated SDK
 * (committed to git) has the expected structure, then runs language-native tests
 * inside a Docker container. No code generation happens here — that is done once
 * via {@code GenerateClientsTest}.
 */
@TestMethodOrder(MethodOrderer.OrderAnnotation.class)
public abstract class AbstractClientSpec extends AbstractIntegrationSpec {

  protected abstract void assertGeneratedStructure(Path outputDir);

  @Test
  @Order(1)
  void shouldGenerateClient() {
    assertGeneratedStructure(tempOutputDir);
  }

  @Test
  @Order(2)
  void shouldRunClientTests() throws IOException {
    /* Clear the previous run's reports first, so the report printed and kept
     * below is only of what this run wrote. */
    Path reportsDir = tempOutputDir.resolve(".out/reports");
    if (Files.isDirectory(reportsDir)) {
      try (Stream<Path> reports = Files.list(reportsDir)) {
        for (Path report : reports.filter(p -> p.toString().endsWith(".xml")).collect(Collectors.toList())) {
          Files.delete(report);
        }
      }
    }

    String language = getGeneratorName().replace("-plus", "");
    ExecResult result;
    try {
      result = executeInRuntimeContainer(getBuildCommands());

      JUnitReportPrinter.printReport(reportsDir, getGeneratorName(), logger);
    } finally {
      keepReports(reportsDir, language);
    }

    assertThat(result.isSuccess())
        .withFailMessage("Client tests failed:\n%s", result.output())
        .isTrue();

    /* A run that exits with 0 but executed nothing must not pass. */
    assertThat(countTestCases(reportsDir))
        .withFailMessage(
            "The JUnit report of the %s run in %s holds no test case: the test run wrote no report,"
                + " or the reports are empty, so nothing was tested",
            getGeneratorName(), reportsDir)
        .isGreaterThan(0);
  }

  /**
   * The number of {@code <testcase>} elements across the JUnit XML reports of a run. The files are
   * read as ISO-8859-1 because captured test output can hold bytes that are not valid UTF-8.
   */
  private static long countTestCases(Path reportsDir) throws IOException {
    if (!Files.isDirectory(reportsDir)) {
      return 0;
    }
    long count = 0;
    try (Stream<Path> reports = Files.list(reportsDir)) {
      for (Path report : reports.filter(p -> p.toString().endsWith(".xml")).collect(Collectors.toList())) {
        count += Files.readString(report, StandardCharsets.ISO_8859_1).split("<testcase[\\s>/]", -1).length - 1;
      }
    }
    return count;
  }

  /**
   * Copies the language's JUnit XML reports to {@code build/test-reports/<language>} so a failed
   * run can be read with {@code etc/test-failures.py} after the temporary output folder is gone.
   */
  private static void keepReports(Path reportsDir, String language) throws IOException {
    if (!Files.isDirectory(reportsDir)) {
      return;
    }
    Path kept = Path.of("build/test-reports", language).toAbsolutePath();
    Files.createDirectories(kept);
    try (Stream<Path> reports = Files.list(reportsDir)) {
      for (Path report : reports.filter(p -> p.toString().endsWith(".xml")).collect(Collectors.toList())) {
        Files.copy(report, kept.resolve(report.getFileName()), java.nio.file.StandardCopyOption.REPLACE_EXISTING);
      }
    }
  }
}
