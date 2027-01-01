package io.github.mridang.codegen.spec.swift;

import static org.assertj.core.api.Assertions.assertThat;

import io.github.mridang.codegen.spec.AbstractClientSpec;
import java.nio.file.Path;
import org.junit.jupiter.api.parallel.ResourceLock;
import org.testcontainers.junit.jupiter.Testcontainers;

@SuppressWarnings("NewClassNamingConvention")
@Testcontainers
@ResourceLock("generated-swift")
public class SwiftClientSpec extends AbstractClientSpec implements SwiftSpec {

    @Override
    protected String[] getBuildCommands() {
        return new String[] {
            /* The report printed after this run is read from the host's golden
             * directory; clear the previous run's there, so a run that fails
             * before writing one does not print stale results. */
            "find /app/.out/reports -mindepth 1 -delete 2>/dev/null; mkdir -p .out/reports",
            "swift package resolve",
            "swift build --build-tests",
            "SWIFT_SDK_STRICT_WARNINGS=1 swift test --parallel --enable-code-coverage --enable-swift-testing --disable-xctest --xunit-output .out/reports/junit.xml",
            /* URLSession on Linux cannot be given a CA certificate, so the HTTP/2 tests that use
             * TLS run once more with the fixture CA in the system certificate directory. It is taken
             * out again, because other tests check that this CA is refused. */
            "(trap 'rm -f /etc/ssl/certs/sdk-test-ca.pem; openssl rehash /etc/ssl/certs 2> /dev/null' EXIT;"
                + " cp Tests/Fixtures/certs/ca.pem /etc/ssl/certs/sdk-test-ca.pem"
                + " && openssl rehash /etc/ssl/certs 2> /dev/null"
                + " && SWIFT_SDK_STRICT_WARNINGS=1 swift test --skip-build --enable-swift-testing --disable-xctest"
                + " --filter 'Http2|HTTP2' --xunit-output .out/reports/junit-http2.xml)"
        };
    }

    @Override
    protected void assertGeneratedStructure(Path outputDir) {
        assertThat(outputDir.resolve("Package.swift")).exists();
        assertThat(outputDir.resolve("Sources")).isDirectory();
        assertThat(outputDir.resolve("Tests")).isDirectory();
    }
}
