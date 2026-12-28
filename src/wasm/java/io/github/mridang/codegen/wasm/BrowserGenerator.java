package io.github.mridang.codegen.wasm;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.github.mridang.codegen.Cli;
import io.github.mridang.codegen.Host;
import io.github.mridang.codegen.InMemoryGenerator;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Objects;
import java.util.TimeZone;
import java.util.function.Consumer;
import org.graalvm.webimage.api.JS;
import org.graalvm.webimage.api.JSObject;
import org.graalvm.webimage.api.JSString;

/**
 * Offers {@link InMemoryGenerator} and {@link Cli} to JavaScript. The main method puts them on the global object, and
 * the script that loads the bundle calls them; every value that passes between the two is a string of JSON, because a
 * string is the one type that both sides copy in one step.
 */
public final class BrowserGenerator {

    private static final ObjectMapper JSON = new ObjectMapper();

    /** A function JavaScript can call. */
    @FunctionalInterface
    interface Call {

        /**
         * Generates one SDK.
         *
         * @param document the OpenAPI document
         * @param language the language
         * @param options the options as a JSON object of strings
         * @param written a function that is called with the path of each file
         * @return the answer, see {@link #answer}
         */
        JSString generate(JSString document, JSString language, JSString options, JSObject written);
    }

    /** The function that names the document the host has to fetch, or the empty string. */
    @FunctionalInterface
    interface Remote {

        /**
         * See {@link Cli#remoteSpec}.
         *
         * @param args the arguments as a JSON array of strings
         * @return the URL, or the empty string
         */
        JSString remoteSpec(JSString args);
    }

    /** The command line. */
    @FunctionalInterface
    interface Command {

        /**
         * See {@link Cli#run}.
         *
         * @param args the arguments as a JSON array of strings
         * @param host an object with the methods of {@link Host}, which throw when they fail
         * @return the exit status in digits
         */
        JSString run(JSString args, JSObject host);
    }

    private BrowserGenerator() {
    }

    /**
     * Publishes the function and the languages.
     *
     * @param args not used
     * @throws JsonProcessingException never, the names of the languages are plain strings
     */
    public static void main(String[] args) throws JsonProcessingException {
        // A date in a document is printed in the time zone of the generator, which is UTC in its Docker image.
        TimeZone.setDefault(TimeZone.getTimeZone("UTC"));
        publish((document, language, options, written) ->
                JSString.of(answer(document.asString(), language.asString(), options.asString(),
                        file -> report(written, JSString.of(file)))),
                json -> JSString.of(Objects.requireNonNullElse(Cli.remoteSpec(arguments(json.asString())), "")),
                (json, host) -> JSString.of(String.valueOf(Cli.run(arguments(json.asString()), new JsHost(host)))),
                JSString.of(JSON.writeValueAsString(InMemoryGenerator.languages())));
    }

    private static String[] arguments(String json) {
        try {
            return JSON.readValue(json, String[].class);
        } catch (JsonProcessingException e) {
            throw new IllegalArgumentException(e);
        }
    }

    @JS(args = {"generate", "remoteSpec", "run", "languages"}, value = """
            globalThis.openapiGeneratorPlus = {
                generate: (document, language, options, written) => generate(document, language, options, written),
                remoteSpec: (args) => remoteSpec(args),
                run: (args, host) => run(args, host),
                languages: JSON.parse(languages),
            };
            """)
    private static native void publish(Call generate, Remote remoteSpec, Command run, JSString languages);

    // A JavaScript exception does not reach Java, so each answer says whether it failed.
    @JS(args = {"host", "path"}, value = """
            try {
                return '0' + host.readFile(path);
            } catch (error) {
                return `1Cannot read ${path}: ${error.message}`;
            }
            """)
    private static native JSString read(JSObject host, JSString path);

    @JS(args = {"host", "path", "content"}, value = """
            try {
                host.writeFile(path, content);
                return '';
            } catch (error) {
                return `Cannot write ${path}: ${error.message}`;
            }
            """)
    private static native JSString write(JSObject host, JSString path, JSString content);

    @JS(args = {"host", "path"}, value = "return host.exists(path) ? '1' : '';")
    private static native JSString found(JSObject host, JSString path);

    @JS(args = {"host", "line"}, value = "host.stdout(line);")
    private static native void out(JSObject host, JSString line);

    @JS(args = {"host", "line"}, value = "host.stderr(line);")
    private static native void err(JSObject host, JSString line);

    /** The host that JavaScript gives. */
    private static final class JsHost implements Host {

        private final JSObject host;

        JsHost(JSObject host) {
            this.host = host;
        }

        @Override
        public String readFile(String path) {
            final String answer = read(host, JSString.of(path)).asString();
            if (answer.charAt(0) != '0') {
                throw failure(answer.substring(1));
            }
            return answer.substring(1);
        }

        @Override
        public boolean exists(String path) {
            return !found(host, JSString.of(path)).asString().isEmpty();
        }

        @Override
        public void writeFile(String path, String content) {
            final String error = write(host, JSString.of(path), JSString.of(content)).asString();
            if (!error.isEmpty()) {
                throw failure(error);
            }
        }

        @Override
        public void stdout(String line) {
            out(host, JSString.of(line));
        }

        @Override
        public void stderr(String line) {
            err(host, JSString.of(line));
        }

        private static UncheckedIOException failure(String message) {
            return new UncheckedIOException(message, new IOException(message));
        }
    }

    @JS(args = {"written", "file"}, value = "written(file);")
    private static native void report(JSObject written, JSString file);

    /**
     * Generates and answers with {@code {"files": {path: text}}}, or with {@code {"error": message}} that names
     * every cause.
     *
     * @param document the OpenAPI document
     * @param language the language
     * @param options the options as a JSON object of strings
     * @param written told the path of each file
     * @return the answer as JSON
     */
    static String answer(String document, String language, String options, Consumer<String> written) {
        try {
            final Map<String, String> files = new LinkedHashMap<>();
            InMemoryGenerator.generate(document, language, JSON.readValue(options, new TypeReference<>() { }),
                            written)
                    .forEach((name, content) -> files.put(name, new String(content, StandardCharsets.UTF_8)));
            return JSON.writeValueAsString(Map.of("files", files));
        } catch (JsonProcessingException | RuntimeException | Error e) {
            return "{\"error\":" + quoted(message(e)) + "}";
        }
    }

    private static String quoted(String text) {
        try {
            return JSON.writeValueAsString(text);
        } catch (JsonProcessingException e) {
            return "\"The generator failed.\"";
        }
    }

    private static String message(Throwable failure) {
        final StringBuilder text = new StringBuilder();
        for (Throwable cause = failure; cause != null; cause = cause.getCause()) {
            final String line = cause.getMessage() == null ? cause.getClass().getName() : cause.getMessage();
            if (text.indexOf(line) < 0) {
                text.append(text.length() == 0 ? "" : "\n").append(line);
            }
        }
        return text.toString();
    }
}
