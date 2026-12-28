package io.github.mridang.codegen;

import com.google.common.base.Splitter;
import java.util.ArrayList;
import java.util.List;
import org.openapitools.codegen.ignore.rules.DirectoryRule;
import org.openapitools.codegen.ignore.rules.Rule;

/**
 * The rules of an {@code .openapi-generator-ignore} file that is in memory. Upstream reads the file from the disk only,
 * so this reads the lines and combines the upstream rules the way its ignore processor does.
 */
final class IgnoreRules {

    private final List<Rule> exclusions = new ArrayList<>();

    private final List<Rule> inclusions = new ArrayList<>();

    private IgnoreRules() {
    }

    /**
     * Reads the rules of a file.
     *
     * @param text the content of the file, empty for none
     * @return the rules
     */
    static IgnoreRules parse(String text) {
        final IgnoreRules rules = new IgnoreRules();
        for (String line : Splitter.onPattern("\r?\n").split(text)) {
            if (!line.isEmpty()) {
                final Rule rule = Rule.create(line);
                if (rule != null) {
                    (Boolean.TRUE.equals(rule.getNegated()) ? rules.inclusions : rules.exclusions).add(rule);
                }
            }
        }
        return rules;
    }

    /**
     * Whether a file is written.
     *
     * @param path the path relative to the folder of the ignore file
     * @return false when a rule ignores it
     */
    boolean allows(String path) {
        boolean excluded = false;
        boolean directoryExcluded = false;
        for (Rule rule : exclusions) {
            switch (rule.evaluate(path)) {
                case EXCLUDE -> {
                    excluded = true;
                    directoryExcluded |= rule instanceof DirectoryRule;
                }
                case INCLUDE -> excluded = false;
                case EXCLUDE_AND_TERMINATE -> {
                    return false;
                }
                case NOOP -> {
                }
            }
        }
        for (Rule rule : inclusions) {
            if (rule.evaluate(path) == Rule.Operation.INCLUDE) {
                if (rule instanceof DirectoryRule) {
                    if (directoryExcluded) {
                        directoryExcluded = false;
                        excluded = false;
                    }
                } else if (!directoryExcluded) {
                    excluded = false;
                }
            }
        }
        return !excluded;
    }
}
