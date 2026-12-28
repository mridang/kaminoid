package io.github.mridang.codegen;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.dataformat.yaml.YAMLFactory;
import com.google.common.base.Splitter;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.SortedMap;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import javax.annotation.Nullable;

/**
 * The command line of a host that has no disk access of its own, such as {@code npx @mridang/kaminoid}. It reads the
 * arguments with {@link GenerateArguments}, generates with {@link InMemoryGenerator} and reads and writes through a
 * {@link Host}. Every decision is made here, so that a host only moves text.
 */
public final class Cli {

    static final String HELP = """
            Usage: kaminoid generate -i <spec> -g <language[,language]> [-o <folder>] [options]
                   kaminoid list
                   kaminoid help

              -i, --input-spec             the OpenAPI document, a file or an http or https URL
              -g, --generator-name         a language, or several separated by commas
              -o, --output                 the folder to write to (default .); with several languages,
                                           the parent of one folder per language
              -c, --config                 a YAML or JSON file of client options; <language>=<file>
                                           for one language
              -p, --additional-properties  client options as name=value pairs separated by commas
                  --openapi-normalizer     rules that change the document first
                  --skip-validate-spec     continue when the document has mistakes
              -s, --skip-overwrite         keep files that exist
                  --minimal-update         write only files that change
                  --dry-run                list the files and write nothing

            Files that .openapi-generator-ignore in the output folder matches are not written.
            The code is not formatted, and the document cannot refer to other files or URLs.""";

    private static final int OK = 0;

    private static final int FAILED = 1;

    private static final int REFUSED = 2;

    private static final String IGNORE_FILE = ".openapi-generator-ignore";

    private static final String FILES_LIST = ".openapi-generator/FILES";

    /** The flags that read the disk or the network in a way this command line cannot. */
    private static final List<String> UNSUPPORTED = List.of("allowed-ref-origins", "auth", "enable-post-process-file",
            "ignore-file-override", "template-dir");

    private static final Pattern REMOTE = Pattern.compile("(?i)https?://.*");

    private static final ObjectMapper YAML = new ObjectMapper(new YAMLFactory());

    private Cli() {
    }

    /**
     * The URL the host has to fetch before {@link #run}, which then reads it with {@link Host#readFile}.
     *
     * @param args the arguments
     * @return the URL of the document, or null when it is a file or the arguments are not a run
     */
    @Nullable public static String remoteSpec(String[] args) {
        final String spec = GenerateArguments.parse(args, Cli::generator).spec();
        return spec != null && REMOTE.matcher(spec).matches() ? spec : null;
    }

    /**
     * Runs a command.
     *
     * @param args the arguments after the program name
     * @param host the files and streams
     * @return 0 when it did what was asked, 1 when a language failed, 2 for arguments that cannot be run
     */
    public static int run(String[] args, Host host) {
        final String command = args.length == 0 ? "" : args[0];
        if (args.length == 0 || "help".equals(command) || List.of(args).contains("--help")
                || List.of(args).contains("-h")) {
            host.stdout(HELP);
            return args.length == 0 ? REFUSED : OK;
        }
        if ("list".equals(command)) {
            InMemoryGenerator.languages().forEach(host::stdout);
            return OK;
        }
        if (!"generate".equals(command)) {
            return refuse(host, "Unknown command '" + command + "', run kaminoid help");
        }
        final GenerateArguments arguments = GenerateArguments.parse(args, Cli::generator);
        if (arguments.kind() != GenerateArguments.Kind.GENERATE) {
            return refuse(host, explain(arguments));
        }
        for (String flag : UNSUPPORTED) {
            if (arguments.flags().contains(flag)) {
                return refuse(host, "The flag --" + flag + " is not supported by this command");
            }
        }
        return generate(arguments, host);
    }

    private static int generate(GenerateArguments arguments, Host host) {
        final String spec = String.valueOf(arguments.spec());
        final String document;
        final List<Map<String, String>> options = new ArrayList<>();
        try {
            document = host.readFile(spec);
            for (GenerationRun.Job job : arguments.jobs()) {
                options.add(options(job.configFile(), arguments, host));
            }
        } catch (UncheckedIOException | IllegalArgumentException e) {
            return refuse(host, String.valueOf(e.getMessage()));
        }
        final boolean many = arguments.jobs().size() > 1;
        int failed = 0;
        for (int i = 0; i < arguments.jobs().size(); i++) {
            final GenerationRun.Job job = arguments.jobs().get(i);
            final String language = language(job.name());
            final String output = arguments.output();
            final String base = output == null || output.isBlank() ? "." : output;
            final String folder = many ? base + "/" + language : base;
            try {
                final SortedMap<String, byte[]> files =
                        InMemoryGenerator.generate(document, language, options.get(i), job::customize, path -> { });
                final int written = write(files, folder, arguments, host);
                host.stdout(String.format(Locale.ROOT, "%s: %d files %s %s", language, written,
                        arguments.flags().contains("dry-run") ? "would be written to" : "written to", folder));
            } catch (VirtualMachineError e) {
                throw e;
            } catch (RuntimeException | Error e) {
                host.stderr(language + " was not generated: " + causes(e));
                failed++;
            }
        }
        return failed == 0 ? OK : FAILED;
    }

    private static int write(SortedMap<String, byte[]> files, String folder, GenerateArguments arguments, Host host) {
        final String ignoreFile = folder + "/" + IGNORE_FILE;
        final IgnoreRules ignored = IgnoreRules.parse(host.exists(ignoreFile) ? host.readFile(ignoreFile) : "");
        int written = 0;
        for (Map.Entry<String, byte[]> file : files.entrySet()) {
            final String name = file.getKey();
            final String path = folder + "/" + name;
            String content = new String(file.getValue(), StandardCharsets.UTF_8);
            if (FILES_LIST.equals(name)) {
                content = Splitter.on('\n').splitToStream(content)
                        .filter(line -> line.isEmpty() || ignored.allows(line))
                        .collect(Collectors.joining("\n"));
            }
            if (!ignored.allows(name) || (host.exists(path) && keeps(name, path, content, arguments, host))) {
                continue;
            }
            if (arguments.flags().contains("dry-run")) {
                host.stdout(path);
            } else {
                host.writeFile(path, content);
            }
            written++;
        }
        return written;
    }

    /** Whether the file that is there stays. The ignore file belongs to its reader once it is there. */
    private static boolean keeps(String name, String path, String content, GenerateArguments arguments, Host host) {
        return IGNORE_FILE.equals(name) || arguments.flags().contains("skip-overwrite")
                || (arguments.flags().contains("minimal-update") && host.readFile(path).equals(content));
    }

    /** The client options of the configuration file of a language, and the option of the command line that wins. */
    private static Map<String, String> options(@Nullable String configFile, GenerateArguments arguments, Host host) {
        final Map<String, String> options = new LinkedHashMap<>();
        if (configFile != null) {
            final Map<String, Object> config;
            try {
                config = YAML.readValue(host.readFile(configFile), new TypeReference<>() { });
            } catch (JsonProcessingException e) {
                throw new IllegalArgumentException("Cannot read " + configFile + ": " + e.getOriginalMessage(), e);
            }
            config.forEach((name, value) -> {
                if ("additionalProperties".equals(name) && value instanceof Map<?, ?> nested) {
                    nested.forEach((key, entry) -> options.put(String.valueOf(key), String.valueOf(entry)));
                } else if (InMemoryGenerator.OPENAPI_NORMALIZER.equals(name) && value instanceof Map<?, ?> rules) {
                    options.put(name, rules.entrySet().stream()
                            .map(rule -> rule.getKey() + "=" + rule.getValue())
                            .collect(Collectors.joining(",")));
                } else if (value instanceof Map || value instanceof List) {
                    throw new IllegalArgumentException("The key " + name + " of " + configFile
                            + " is not supported by this command");
                } else {
                    options.put(name, String.valueOf(value));
                }
            });
        }
        final Boolean validate = arguments.options().validateSpecSetting();
        if (validate != null) {
            options.put(InMemoryGenerator.VALIDATE_SPEC, validate.toString());
        }
        return options;
    }

    /** A language by its name, or by the name of its generator, such as {@code python-plus}. */
    private static Optional<String> generator(String name) {
        final String language = language(name);
        return InMemoryGenerator.languages().contains(language) ? Optional.of(language + "-plus") : Optional.empty();
    }

    private static String language(String name) {
        return name.endsWith("-plus") ? name.substring(0, name.length() - "-plus".length()) : name;
    }

    private static String explain(GenerateArguments arguments) {
        final String why = arguments.message();
        return arguments.kind() == GenerateArguments.Kind.ERROR ? why
                : "Cannot run: " + why + ", run kaminoid help";
    }

    private static int refuse(Host host, String message) {
        host.stderr(message);
        return REFUSED;
    }

    private static String causes(Throwable failure) {
        final Set<String> lines = new HashSet<>();
        final StringBuilder text = new StringBuilder();
        for (Throwable cause = failure; cause != null; cause = cause.getCause()) {
            final String line = cause.getMessage() == null ? cause.getClass().getName() : cause.getMessage();
            if (lines.add(line)) {
                text.append(text.length() == 0 ? "" : "\n").append(line);
            }
        }
        return text.toString();
    }
}
