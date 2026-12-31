package io.github.mridang.codegen.spec;

import static org.assertj.core.api.Assertions.assertThat;

import java.util.Map;
import org.junit.jupiter.api.Tag;
import org.testcontainers.containers.GenericContainer;
import org.testcontainers.utility.MountableFile;

/**
 * Shared browser run: drives the generated SDK in headless Chromium against the same mock server
 * the other specs use. A language whose SDK has a browser target subclasses this and supplies the
 * command that runs its browser suite; the other languages have no browser target and no browser
 * spec. A browser spec is not a {@link AbstractClientSpec}, because that base would overwrite the
 * language's parity record with this run, and it stays outside the parity catalogue.
 *
 * <p>Chromium is part of the image: the Dockerfiles of the languages that have a browser target
 * install it and write {@link #CHROME}. The container runs as root and Chrome refuses to start as
 * root with its sandbox on, so {@link #CHROME} names a small script that starts the browser binary
 * itself (not the distribution's wrapper script) with {@code --no-sandbox}, and without the
 * browser's background update and sync traffic.
 */
@Tag("browser")
public abstract class AbstractBrowserSpec extends AbstractIntegrationSpec {

  /** The Chromium executable a browser run starts: the browser binary with its sandbox off. */
  protected static final String CHROME = "/usr/local/bin/chrome-no-sandbox";

  /**
   * Files the browser run needs that the generated SDK does not ship, as their absolute path in
   * the runtime container and the classpath resource they are copied from. They are written
   * outside {@code /work}, which is restored before every command.
   */
  protected Map<String, String> getBrowserFiles() {
    return Map.of();
  }

  /** {@link AbstractIntegrationSpec} requires build commands; a browser run needs none. */
  @Override
  protected String[] getBuildCommands() {
    return new String[] {};
  }

  /**
   * Runs one browser suite and asserts that it passed.
   *
   * @param runCommand the command that runs the suite in Chromium, started from {@code /work}
   *     with {@link #CHROME} as the browser and the mock server's URL in {@code CHASM_HTTP_URL}
   */
  protected void assertPassesInBrowser(String runCommand) {
    Map<String, String> files = getBrowserFiles();
    if (!files.isEmpty()) {
      GenericContainer<?> container = SharedRuntimeContainer.getOrCreate(this, tempOutputDir);
      files.forEach(
          (path, resource) ->
              container.copyFileToContainer(MountableFile.forClasspathResource(resource), path));
    }

    ExecResult result = executeInRuntimeContainer(new String[] {runCommand});

    assertThat(result.isSuccess())
        .withFailMessage("Browser suite failed:%n%s", result.output())
        .isTrue();
  }
}
