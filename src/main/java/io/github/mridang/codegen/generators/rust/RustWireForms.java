package io.github.mridang.codegen.generators.rust;

import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.annotation.Nullable;
import org.openapitools.codegen.CodegenParameter;
import org.openapitools.codegen.CodegenProperty;

/**
 * Tells the bodies that are themselves a list, a set or a map of values whose wire form is not their serde form. Such
 * a body has no model field whose adapter writes it, so the trait {@code WireForm} of the serializer does.
 */
final class RustWireForms {

    private static final String DECIMAL = "rust_decimal::Decimal";

    private static final Pattern CONTAINERS = Pattern.compile(
            "(?:(?:Vec|Option|std::collections::HashSet)<|std::collections::HashMap<String, )+"
                    + "(chrono::TimeDelta|chrono::NaiveTime|Vec<u8>|rust_decimal::Decimal)>+");

    private RustWireForms() {
    }

    /**
     * Whether the innermost items of the type have a wire form of their own. A decimal has one only when its schema
     * is a number: serde already writes one of a string schema as a string.
     */
    static boolean holds(@Nullable String type, @Nullable CodegenProperty property) {
        final Matcher matcher = CONTAINERS.matcher(RustTexts.text(type));
        if (!matcher.matches()) {
            return false;
        }
        CodegenProperty leaf = property;
        while (leaf != null && (leaf.items != null || leaf.getAdditionalProperties() != null)) {
            leaf = leaf.items != null ? leaf.items : leaf.getAdditionalProperties();
        }
        return !DECIMAL.equals(matcher.group(1)) || (leaf != null && leaf.isNumber);
    }

    /** The call of the serializer that writes the body, given the expression that borrows it. */
    static String writer(CodegenParameter body, String value) {
        final CodegenProperty item = body.items != null ? body.items : body.getAdditionalProperties();
        if (holds(body.dataType, item)) {
            return "serialize_wire_form(" + value + ")";
        }
        final boolean decimalText = DECIMAL.equals(body.dataType) && !body.isNumber;
        return (decimalText ? "serialize_decimal_text_body(" : "serialize_request_body(") + value
                + ", request_content_type)";
    }
}
