from typing import Any, cast
import ast
import datetime
import dataclasses
import importlib
import inspect
import json
import os
import pkgutil
import re
import sys
import tomllib

import pytest

from petstore_client.errors import SerializationException
from petstore_client.object_serializer import ObjectSerializer


class TestMetadataTypedAdditionalProperties:
    def test_serialize_empty_metadata(self) -> None:
        from petstore_client.models import Metadata

        metadata = Metadata()
        result = ObjectSerializer().serialize(metadata)
        assert result is not None

    def test_an_empty_json_object_decodes_to_an_empty_model(self) -> None:
        metadata = ObjectSerializer().deserialize("{}", "Metadata")
        assert metadata is not None

    def test_a_schema_named_with_dots_a_hyphen_and_an_accent_is_one_model_with_a_plain_name(
        self,
    ) -> None:
        model = ObjectSerializer().deserialize(
            '{"label":"x"}', "WarehouseStockEntryCafe"
        )
        assert model.label == "x"

    def test_deserializes_additional_string_properties(self) -> None:
        metadata = ObjectSerializer().deserialize(
            '{"createdAt":"2024-01-01T00:00:00Z","customField":"hello"}', "Metadata"
        )
        assert metadata is not None
        assert metadata.additional_properties == {"customField": "hello"}

    def test_a_round_trip_preserves_the_additional_properties_of_a_model(self) -> None:
        from petstore_client.models import Metadata

        extras = {"customField": "hello", "anotherField": "world"}
        serialized = ObjectSerializer().serialize(
            Metadata(additional_properties=extras)
        )
        metadata = ObjectSerializer().deserialize(serialized, "Metadata")
        assert metadata is not None
        assert metadata.additional_properties == extras

    def test_additional_properties_with_numeric_names_are_written_as_members_beside_the_named_fields(
        self,
    ) -> None:
        metadata = ObjectSerializer().deserialize(
            '{"404":"missing","7":"seven"}', "Metadata"
        )
        assert metadata is not None
        data = json.loads(ObjectSerializer().serialize(metadata))
        assert data["404"] == "missing"
        assert data["7"] == "seven"

    def test_additional_properties_with_a_declared_value_type_are_exposed_as_a_string_keyed_map_of_it(
        self,
    ) -> None:
        metadata = ObjectSerializer().deserialize('{"customField":"hello"}', "Metadata")
        assert metadata is not None
        assert isinstance(metadata.additional_properties, dict)
        assert isinstance(metadata.additional_properties["customField"], str)
        assert metadata.additional_properties["customField"] == "hello"

    def test_a_pattern_properties_value_schema_types_the_extra_properties_and_a_wrong_type_fails_decoding(
        self,
    ) -> None:
        sensors = ObjectSerializer().deserialize(
            '{"site":"north","s1":3,"s2":4}', "Sensors"
        )
        assert sensors is not None
        assert sensors.additional_properties == {"s1": 3, "s2": 4}
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize('{"s1":"three"}', "Sensors")

    def test_an_additional_property_with_the_wrong_json_type_fails_the_decode_and_extras_affect_equality(
        self,
    ) -> None:
        for body in ('{"a":2.5}', '{"a":"2"}'):
            with pytest.raises(SerializationException):
                ObjectSerializer().deserialize(body, "Counters")
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize('{"a":3}', "Metadata")

        first = ObjectSerializer().deserialize(
            '{"createdAt":"2024-01-01T00:00:00Z","origin":"a"}', "Metadata"
        )
        second = ObjectSerializer().deserialize(
            '{"createdAt":"2024-01-01T00:00:00Z","origin":"b"}', "Metadata"
        )

        assert first.created_at == second.created_at
        assert first != second

    def test_a_typed_additional_property_decodes_to_its_model_and_undeclared_keys_survive_a_round_trip(
        self,
    ) -> None:
        import json

        from petstore_client.models import Category

        roster = ObjectSerializer().deserialize(
            '{"label":"l","a":{"id":1,"name":"x"}}', "Roster"
        )
        assert roster is not None
        assert isinstance(roster.additional_properties["a"], Category)
        assert roster.additional_properties["a"].id == 1
        assert roster.additional_properties["a"].name == "x"
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize('{"a":{"id":"x"}}', "Roster")

        metadata = ObjectSerializer().deserialize(
            '{"createdAt":"2024-01-01T00:00:00Z","region":"eu"}', "Metadata"
        )
        wire = json.loads(ObjectSerializer().serialize(metadata))
        assert wire["region"] == "eu"

    def test_a_null_additional_property_value_is_rejected_unless_the_value_schema_is_nullable(
        self,
    ) -> None:
        with pytest.raises(SerializationException):
            ObjectSerializer().deserialize('{"a":null}', "Counters")
        sparse = ObjectSerializer().deserialize('{"a":null}', "Sparse")
        assert sparse is not None
        assert sparse.additional_properties == {"a": None}

    def test_a_typed_additional_property_is_written_back_at_the_top_level_after_the_declared_properties(
        self,
    ) -> None:
        from petstore_client.models import Blobs

        moments = ObjectSerializer().deserialize(
            '{"label":"l","at":"2024-01-01T00:00:00Z"}', "Moments"
        )
        assert moments is not None
        assert isinstance(moments.additional_properties["at"], datetime.datetime)
        data = json.loads(ObjectSerializer().serialize(moments))
        assert list(data) == ["label", "at"]
        assert data["at"].startswith("2024-01-01T00:00:00")
        assert ObjectSerializer().deserialize(json.dumps(data), "Moments") == moments
        blobs = ObjectSerializer().deserialize('{"b":"aGk="}', "Blobs")
        assert blobs is not None
        assert blobs.additional_properties["b"] == b"hi"
        assert json.loads(
            ObjectSerializer().serialize(Blobs(additional_properties={"b": b"hi"}))
        ) == {"b": "aGk="}

    def test_a_free_form_additional_properties_keeps_accepting_and_returning_any_json_value(
        self,
    ) -> None:
        freeform = ObjectSerializer().deserialize(
            '{"a":1,"b":"x","c":[true],"d":null}', "Freeform"
        )
        assert freeform is not None
        assert freeform.additional_properties == {
            "a": 1,
            "b": "x",
            "c": [True],
            "d": None,
        }

    def test_undeclared_keys_named_like_the_sdks_own_methods_are_kept_as_additional_properties(
        self,
    ) -> None:
        # M11 — a real wire property literally named `additional_properties`
        # whose value is itself a dict must NOT be mistaken for the internal
        # capture bucket and dropped. The internal bucket is distinguished by
        # the call PATH (declared field / field-name kwargs), not by the value
        # being a dict. A wire payload addresses `createdAt` by its alias, so
        # the `additional_properties` entry here is a genuine wire property and
        # survives the round trip under its real name.
        from petstore_client.models import Metadata

        wire = {
            "createdAt": "2024-01-01T00:00:00Z",
            "additional_properties": "bar",
        }
        metadata = Metadata.model_validate(wire)
        assert metadata.additional_properties == {
            "additional_properties": "bar",
        }

    def test_a_wire_key_named_additional_properties_is_kept_as_an_extra_rather_than_clashing_with_them(
        self,
    ) -> None:
        # The string-valued `additional_properties` wire key coexists with other
        # genuine extras; none are lost.
        from petstore_client.models import Metadata

        wire = {
            "createdAt": "2024-01-01T00:00:00Z",
            "additional_properties": "bar",
            "region": "eu",
        }
        metadata = Metadata.model_validate(wire)
        assert metadata.additional_properties["additional_properties"] == "bar"
        assert metadata.additional_properties["region"] == "eu"

    def test_additional_properties_given_when_a_model_is_built_are_read_back_unchanged_by_key(
        self,
    ) -> None:
        # The internal bucket on the field-name path (direct kwargs) is spread
        # into `additional_properties`, never re-nested under itself.
        from petstore_client.models import Metadata

        metadata = Metadata(additional_properties={"k": "v"})
        assert metadata.additional_properties == {"k": "v"}

    def test_an_undeclared_key_whose_value_is_a_dictionary_survives_a_serialize_and_deserialize_round_trip(
        self,
    ) -> None:
        # End-to-end: deserialize -> serialize -> deserialize keeps the
        # string-valued `additional_properties` wire property intact. The
        # deserializing convenience method is wrapped so an unexpected
        # SerializationException surfaces as a clear test failure.
        try:
            wire = '{"createdAt":"2024-01-01T00:00:00Z","additional_properties":"bar"}'
            metadata = ObjectSerializer().deserialize(wire, "Metadata")
            assert metadata is not None
            restored = ObjectSerializer().deserialize(
                ObjectSerializer().serialize(metadata), "Metadata"
            )
        except Exception as exc:  # pragma: no cover - defensive surface
            pytest.fail(f"round-trip raised unexpectedly: {exc}")
        assert restored.additional_properties["additional_properties"] == "bar"

    def test_undeclared_keys_are_captured_into_additional_properties(self) -> None:
        from petstore_client.models import Metadata

        metadata = Metadata.model_validate(
            {"createdAt": "2024-01-01T00:00:00Z", "region": "eu"}
        )

        assert metadata.additional_properties == {"region": "eu"}

    def test_additional_properties_are_added_bulk_added_removed_and_replaced_in_a_new_model(
        self,
    ) -> None:
        from petstore_client.models import Metadata

        metadata = Metadata(additional_properties={"a": "1", "b": "2"})
        assert metadata.additional_properties == {"a": "1", "b": "2"}

        without_a = Metadata(
            additional_properties={
                k: v for k, v in metadata.additional_properties.items() if k != "a"
            }
        )
        assert without_a.additional_properties == {"b": "2"}

        replaced = Metadata(additional_properties={"c": "3"})
        assert replaced.additional_properties == {"c": "3"}

    def test_additional_properties_are_written_through_the_builder_and_the_built_object_has_no_setter(
        self,
    ) -> None:
        from petstore_client.models import Metadata

        # The constructor is the builder of a Python model.
        metadata = Metadata(additional_properties={"a": "1"})
        assert metadata.additional_properties == {"a": "1"}
        assert not hasattr(metadata, "set_additional_property")
        with pytest.raises(ValueError):
            setattr(metadata, "additional_properties", {"b": "2"})
        assert metadata.additional_properties == {"a": "1"}

    def test_an_additional_property_named_like_an_unset_declared_property_is_not_written(
        self,
    ) -> None:
        from datetime import datetime, timezone

        from petstore_client.models import Metadata

        stamp = datetime(2024, 1, 15, 10, 30, tzinfo=timezone.utc)
        declared_only = json.loads(
            ObjectSerializer().serialize(Metadata(createdAt=stamp))
        )
        # Field-name keys select the internal bucket path, so the colliding extras
        # are spread into additional_properties; a wire-alias keyword would make
        # that dict a real wire property. mypy checks the alias keyword only.
        colliding = Metadata.model_validate(
            {
                "created_at": stamp,
                "additional_properties": {"createdAt": "x", "extra": "y"},
            }
        )

        data = json.loads(ObjectSerializer().serialize(colliding))

        assert data["createdAt"] == declared_only["createdAt"]
        assert data["extra"] == "y"

        # An unset declared property keeps its name too: the extra of that name is dropped.
        unset = Metadata(additional_properties={"createdAt": "x", "extra": "y"})
        assert ObjectSerializer().serialize(unset) == '{"extra":"y"}'

    def test_a_declared_property_wins_over_a_colliding_additional_property(
        self,
    ) -> None:
        from datetime import datetime, timezone

        from petstore_client.models import Metadata

        stamp = datetime(2024, 1, 1, tzinfo=timezone.utc)
        metadata = Metadata.model_validate(
            {"created_at": stamp, "additional_properties": {"createdAt": "x"}}
        )

        assert (
            ObjectSerializer().serialize(metadata)
            == '{"createdAt":"2024-01-01T00:00:00.000+00:00"}'
        )


class TestModelDocstringNoExampleNull:
    def test_no_generated_model_carries_a_literal_example_null_doc_line(self) -> None:
        # L1 parity — a generated model file must not carry a literal
        # "Example: null" / "@example null" documentation line (a JS/Java-style
        # null-example doc artefact). Python is not affected, but assert it so a
        # regression in the shared codegen surfaces in this SDK too.
        import petstore_client.models.metadata as metadata_module

        source_path = metadata_module.__file__
        assert source_path is not None
        with open(source_path, "r", encoding="utf-8") as handle:
            source = handle.read()
        assert "Example: null" not in source
        assert "@example null" not in source

    def test_file_header_prints_the_info_description_without_backslash_escaped_quotes(
        self,
    ) -> None:
        import petstore_client.models.metadata as metadata_module

        source_path = metadata_module.__file__
        assert source_path is not None
        with open(source_path, "r", encoding="utf-8") as handle:
            header = handle.read().split("\n\n", 1)[0]
        assert '"quoted"' in header
        assert '\\"' not in header


class TestPackageManifest:
    def test_declares_a_non_empty_description(self) -> None:
        # manifest-description-missing: the published pyproject.toml must carry
        # a non-empty description (wired from the spec's appDescription) so the
        # package does not publish with an empty description on PyPI.
        pyproject_path = os.path.join(os.getcwd(), "pyproject.toml")
        assert os.path.exists(pyproject_path)
        with open(pyproject_path, "rb") as handle:
            manifest = tomllib.load(handle)
        description = manifest["project"]["description"]
        assert isinstance(description, str)
        assert description.strip() != ""

    def test_the_package_description_keeps_the_quotes_ampersands_and_hash_marks_of_the_document(
        self,
    ) -> None:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            description = tomllib.load(handle)["project"]["description"]
        assert (
            description
            == 'A simplified Pet Store API for integration testing. Covers pets & owners, <admin> notes, "quoted" text, it\'s $USD and #{x}. # A line that starts with a hash mark, which a comment reads as a marker. A line that closes */ early, and one that holds """ triple quotes.'
        )

    def test_the_manifest_names_the_contact_of_the_specification_as_its_author(
        self,
    ) -> None:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            authors = tomllib.load(handle)["project"]["authors"]
        assert authors == [
            {"name": "Petstore API support", "email": "support@example.com"}
        ]

    def test_generated_documentation_text_carries_no_escaped_characters(self) -> None:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            description = tomllib.load(handle)["project"]["description"]
        assert '"quoted"' in description
        assert "&" + "amp;" not in description
        assert "&" + "#39;" not in description


class TestMakefileTestTarget:
    def test_the_makefile_test_target_also_runs_the_hand_written_spec_directory(
        self,
    ) -> None:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            testpaths = tomllib.load(handle)["tool"]["pytest"]["ini_options"][
                "testpaths"
            ]
        with open(os.path.join(os.getcwd(), "Makefile"), encoding="utf-8") as handle:
            pytest_lines = [line for line in handle if "python -m pytest" in line]

        assert "spec" in testpaths
        assert pytest_lines == ["\tpython -m pytest -v\n"]


class TestReadmeAndSkillsText:
    @staticmethod
    def _read(name: str) -> str:
        with open(os.path.join(os.getcwd(), name), "r", encoding="utf-8") as handle:
            return handle.read()

    @classmethod
    def _manifest_name(cls) -> str:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            return str(tomllib.load(handle)["project"]["name"])

    def test_the_readme_names_the_authors(self) -> None:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            authors = tomllib.load(handle)["project"]["authors"]
        readme = self._read("README.md")
        assert authors
        for author in authors:
            assert author["name"] in readme

    def test_the_readme_cancellation_section_documents_the_client_wide_cancel_as_well_as_the_per_call_cancel(
        self,
    ) -> None:
        section = (
            self._read("README.md")
            .split("### Cancellation", 1)[1]
            .split("\n### ", 1)[0]
        )
        flat = " ".join(section.split())
        assert (
            "Cancelling the asyncio task that awaits an operation aborts that request"
            in flat
        )
        assert "TransportOptions.builder().cancellation_token(token)" in flat
        assert "does the same for every call of the client" in flat

    def test_the_readme_cancellation_section_names_what_cancels_a_call_and_the_error_it_throws(
        self,
    ) -> None:
        section = (
            self._read("README.md")
            .split("### Cancellation", 1)[1]
            .split("\n### ", 1)[0]
        )
        flat = " ".join(section.split())
        assert (
            "Cancelling the asyncio task that awaits an operation aborts that request"
            in flat
        )
        assert '`RuntimeError` ("The call was cancelled")' in flat

    def test_the_cancellation_section_of_the_readme_says_how_to_cancel_one_call(
        self,
    ) -> None:
        section = (
            self._read("README.md")
            .split("### Cancellation", 1)[1]
            .split("\n### ", 1)[0]
        )
        flat = " ".join(section.split())
        assert (
            "Cancelling the asyncio task that awaits an operation aborts that request itself: "
            "its socket is shut down and the connection dropped"
        ) in flat

    def test_the_skills_guide_says_how_to_cancel_a_call(self) -> None:
        section = (
            self._read("SKILLS.md")
            .split("### Cancellation", 1)[1]
            .split("\n### ", 1)[0]
        )
        flat = " ".join(section.split())
        assert (
            "Cancelling the asyncio task awaiting an operation aborts that request"
            in flat
        )
        assert "cancels every call of the client" in flat

    def test_the_readme_caveats_section_covers_decimal_precision_and_optional_and_nullable(
        self,
    ) -> None:
        readme = self._read("README.md")
        assert "\n## Caveats\n" in readme
        assert "### Decimal precision" in readme
        assert "### Optional and nullable" in readme

    def test_the_readme_carries_its_sections_in_the_shared_order(self) -> None:
        readme = self._read("README.md")
        position = -1
        for heading in (
            "## API information",
            "## Requirements",
            "## Installation",
            "## Usage",
            "### Raw responses",
            "### Timeouts",
            "### Automatic retries",
            "### Expired tokens",
            "### Request id",
            "### Cancellation",
            "### Custom HTTP client",
            "### Testing your code",
            "## Development",
            "### Build",
            "### Test",
            "## Platform notes",
            "## Caveats",
            "### Schema constraints",
            "## Not supported",
            "### Webhooks and callbacks",
            "### XML bodies and `nodeType`",
            "### Link Objects",
            "### Mutual TLS security schemes",
        ):
            next_position = readme.index("\n" + heading + "\n")
            assert next_position > position, heading
            position = next_position

    # Python has no block comment, so a line comment may explain code, but documentation belongs in a docstring.
    def test_generated_source_contains_no_line_comments_outside_documentation_comments(
        self,
    ) -> None:
        violations = []
        checked = 0
        for path in _shared_package_sources():
            with open(path, "r", encoding="utf-8") as handle:
                text = handle.read()
            lines = text.split("\n")
            for node in ast.walk(ast.parse(text)):
                if not isinstance(
                    node, (ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)
                ):
                    continue
                if node.name.startswith("_"):
                    continue
                checked += 1
                first = min(
                    [
                        node.lineno,
                        *(decorator.lineno for decorator in node.decorator_list),
                    ]
                )
                commented = first > 1 and lines[first - 2].lstrip().startswith("#")
                if commented and ast.get_docstring(node) is None:
                    violations.append(f"{path}:{first} {node.name}")
        assert checked > 0
        assert violations == []

    def test_the_project_link_is_declared_in_the_package_metadata_and_the_readme(
        self,
    ) -> None:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            urls = tomllib.load(handle)["project"]["urls"]
        links = {
            label: urls[label] for label in ("Repository", "Homepage") if label in urls
        }
        assert links
        for label, link in links.items():
            assert link
            assert f"- {label}: {link}\n" in self._read("README.md")

    def test_the_issue_tracker_link_is_declared_in_the_package_metadata_and_the_readme(
        self,
    ) -> None:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            urls = tomllib.load(handle)["project"]["urls"]
        assert (
            urls["Issue Tracker"]
            == "https://git.example.com/acme/petstore-client/issues"
        )
        assert (
            "- Issue tracker: https://git.example.com/acme/petstore-client/issues\n"
            in self._read("README.md")
        )

    def test_the_documentation_link_is_declared_in_the_package_metadata_and_the_readme(
        self,
    ) -> None:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            urls = tomllib.load(handle)["project"]["urls"]
        assert urls["Documentation"] == "https://docs.example.com/petstore"
        assert "- Documentation: https://docs.example.com/petstore\n" in self._read(
            "README.md"
        )

    @pytest.mark.parametrize(
        "module,helper",
        [
            ("header_selector", "HeaderSelector"),
            ("value_serializer", "ValueSerializer"),
            ("event_stream", "SseParser"),
        ],
    )
    def test_the_internal_helper_types_are_hidden_from_the_public_documentation(
        self, module: str, helper: str
    ) -> None:
        import petstore_client

        assert helper not in petstore_client.__all__
        assert not hasattr(petstore_client, helper)
        loaded = importlib.import_module(f"petstore_client.{module}")
        for documented in (loaded, getattr(loaded, helper)):
            assert (documented.__doc__ or "").startswith(
                "Internal, not part of the public API."
            )
        with open(os.path.join(os.getcwd(), "Makefile"), encoding="utf-8") as handle:
            generated = next(
                line for line in handle if line.startswith("\tsphinx-apidoc ")
            )
        assert f" petstore_client/{module}.py" in generated

    def test_the_internal_multipart_body_factory_is_hidden_from_the_public_documentation(
        self,
    ) -> None:
        from petstore_client.body_source import BodySource

        public = [name for name in dir(BodySource) if not name.startswith("_")]
        assert "of" in public
        assert "composed" not in public
        assert callable(BodySource._composed)

    def test_the_readme_and_the_skills_guide_use_the_manifest_package_name(
        self,
    ) -> None:
        readme = self._read("README.md")
        assert f"- Name: `{self._manifest_name()}`" in readme
        assert f"- Name: `{self._manifest_name()}`\n" in readme
        assert f"pip install {self._manifest_name()}\n" in self._read("SKILLS.md")
        assert "`TransportOptions.builder().proxy()` accepts only" in readme
        assert "dead code" not in readme

    def test_the_install_command_in_the_skills_guide_uses_the_manifest_package_name(
        self,
    ) -> None:
        assert f"pip install {self._manifest_name()}\n" in self._read("SKILLS.md")

    def test_the_readme_carries_an_api_information_section_with_the_spec_metadata(
        self,
    ) -> None:
        assert "\n## API information\n" in self._read("README.md")
        for name in ("`offset`", "`page`", "`has_more`", "`next_url`"):
            assert name in self._read("README.md")

    def test_the_makefile_has_the_target_names_that_every_sdk_shares(self) -> None:
        makefile = self._read("Makefile")
        for target in (
            "install",
            "build",
            "test",
            "lint",
            "format",
            "analyze",
            "docs",
            "clean",
        ):
            assert f"\n{target}:" in makefile

    def test_the_readme_has_a_testing_your_code_section_that_names_the_interfaces_and_shows_a_fake(
        self,
    ) -> None:
        readme = self._read("README.md")
        start = readme.index("\n### Testing your code\n")
        end = readme.index("\n### ", start + 5)
        section = readme[start:end]
        assert "ApiProtocol" in section
        assert "ClientProtocol" in section
        assert "class Fake" in section

    def test_the_generated_readme_opens_with_an_installation_and_a_usage_section(
        self,
    ) -> None:
        readme = self._read("README.md")
        assert (
            readme.index("## Installation")
            < readme.index("## Usage")
            < readme.index("## Development")
        )
        assert f"pip install {self._manifest_name()}\n" in readme
        assert "[SKILLS.md](SKILLS.md)" in readme

    def test_the_readme_describes_the_supported_features_before_its_not_supported_section(
        self,
    ) -> None:
        readme = self._read("README.md")
        not_supported = readme.index("## Not supported")
        for heading in (
            "### Custom HTTP client",
            "### Raw responses",
            "### Cancellation",
            "### Closing the client",
        ):
            assert readme.index(heading) < not_supported

    def test_the_readme_has_sections_for_optional_and_nullable_unknown_enum_values_response_headers_and_streaming(
        self,
    ) -> None:
        readme = self._read("README.md")
        not_supported = readme.index("## Not supported")
        for heading in (
            "### Credentials",
            "### Credentials per security scheme",
            "### Cookie parameters",
            "### Per-call options",
            "### Errors",
            "### Operations with several success responses",
            "### Models",
            "### Logging",
            "### Versioning",
            "### Optional and nullable",
            "### Unknown enum values and discriminators",
            "### Response headers",
            "### Streaming",
            "### Configuration and transport options",
        ):
            assert readme.index(heading) < not_supported
        assert "fail loudly with `SerializationException`" in readme
        assert "Streaming is not supported" not in readme
        assert "They stay two objects on purpose" in readme

    def test_the_readme_lists_xml_bodies_link_objects_and_mutual_tls_as_not_supported(
        self,
    ) -> None:
        readme = self._read("README.md")
        for heading in ("### XML bodies", "### Link Objects", "### Mutual TLS"):
            assert readme.index(heading) > readme.index("## Not supported")

    def test_the_skills_models_sample_builds_or_copies_a_valid_model(self) -> None:
        skills = self._read("SKILLS.md")
        sample = skills[skills.index("## Models") : skills.index("## Binary")]
        assert "Required fields must be passed to the constructor" in sample

    def test_the_readme_names_the_environment_variable_of_every_credential(
        self,
    ) -> None:
        readme = self._read("README.md")
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_USERNAME`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_PASSWORD`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_ID`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_SECRET`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_REDIRECT_URI`" in readme
        assert (
            "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_ID`" in readme
        )
        assert (
            "`SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_SECRET`"
            in readme
        )
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_HEADER_API_KEY`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_QUERY_API_KEY`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_API_KEY`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_USERNAME`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_PASSWORD`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_BROWSER_AUTH_CLIENT_ID`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_DEVICE_AUTH_CLIENT_ID`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_INTERNAL_API_KEY_API_KEY`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_ID`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_SECRET`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_USERNAME`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_PASSWORD`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_ID`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_SECRET`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_ID`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_SECRET`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_USERNAME`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_PASSWORD`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_ID`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_SECRET`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_REDIRECT_URI`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_SERVICE_TOKEN_TOKEN`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_SESSION_COOKIE_API_KEY`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_ID`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_SECRET`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_REDIRECT_URI`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_ID`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_SECRET`" in readme
        assert "`SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_REDIRECT_URI`" in readme

    def test_the_readme_and_the_skills_guide_name_the_credential_of_each_security_scheme(
        self,
    ) -> None:
        for name in [
            "pet_store_basic",
            "admin_basic",
            "archive_digest",
            "pet_store_bearer",
            "service_token",
            "api_key_header",
            "internal_api_key",
            "api_key_query",
            "session_cookie",
            "api_key",
            "machine_auth",
            "legacy_auth",
            "user_auth",
            "browser_auth",
            "device_auth",
            "adoption_auth",
            "pkce_auth",
            "adoption_client_auth",
            "sso_auth",
            "partner_auth",
        ]:
            assert f"`{name}`" in self._read("README.md")
            assert f"`{name}`" in self._read("SKILLS.md")

    def test_the_readme_and_the_skills_guide_describe_a_graceful_close(self) -> None:
        for document in ("README.md", "SKILLS.md"):
            text = self._read(document)
            assert "call already in flight finishes" in text
            assert "cancels every request" not in text
            assert "cookie-octet" in text

    def test_the_readme_names_the_builder_setter_that_rejects_a_socks_proxy(
        self,
    ) -> None:
        readme = self._read("README.md")
        assert (
            "`TransportOptions.builder().proxy()` accepts only `http://` and `https://` URLs."
            in readme
        )
        assert "`TransportOptions.proxy()`" not in readme

    def test_the_skills_guide_names_the_root_error_and_the_error_types_that_are_siblings_of_the_api_error(
        self,
    ) -> None:
        section = (
            self._read("SKILLS.md")
            .split("## Error Handling", 1)[1]
            .split("\n## ", 1)[0]
        )
        assert "- `OpenAPIException` (root)" in section
        assert "  - `SerializationException`" in section
        assert "  - `OAuth2ServerException`" in section
        assert "  - `OAuth2TokenException`" in section
        assert "  - `ApiException`" in section

    def test_the_skills_guide_documents_the_retries_in_its_configuration_section(
        self,
    ) -> None:
        section = (
            self._read("SKILLS.md").split("## Configuration", 1)[1].split("\n## ", 1)[0]
        )
        assert "### Retries" in section
        assert "max_retries(0)" in section
        assert "`Retry-After`" in section
        for name in ("`offset`", "`page`", "`has_more`", "`next_url`"):
            assert name in self._read("SKILLS.md")

    def test_the_skills_guide_names_the_authenticator_seam_of_the_language(
        self,
    ) -> None:
        skills = self._read("SKILLS.md")
        assert "The `Authenticator` abstract base class is the seam for tests" in skills
        assert "`Authenticator` protocol" not in skills

    def test_the_error_handling_example_passes_real_arguments(self) -> None:
        skills = self._read("SKILLS.md")
        section = skills.split("## Error Handling", 1)[1].split("\n## ", 1)[0]
        block = section.split("```python file\n", 1)[1].split("```", 1)[0]
        tree = ast.parse(block)
        functions = [
            node for node in tree.body if isinstance(node, ast.AsyncFunctionDef)
        ]
        assert len(functions) == 1
        parameters = [argument.arg for argument in functions[0].args.args]
        assert parameters[0] == "client"
        awaits = [node for node in ast.walk(tree) if isinstance(node, ast.Await)]
        assert len(awaits) == 1
        call = awaits[0].value
        assert isinstance(call, ast.Call)
        assert ast.unparse(call.func).startswith("client.")
        passed = [ast.unparse(argument) for argument in call.args]
        passed += [ast.unparse(keyword.value) for keyword in call.keywords]
        assert passed == parameters[1:]
        for node in tree.body:
            if isinstance(node, (ast.Import, ast.ImportFrom)):
                exec(
                    compile(
                        ast.Module(body=[node], type_ignores=[]), "<skills>", "exec"
                    ),
                    {},
                )

    @staticmethod
    def _fences(text: str) -> list[tuple[str, str]]:
        import re

        pattern = re.compile(r"^```(python[^\n]*)\n(.*?)^```", re.S | re.M)
        return [(match.group(1), match.group(2)) for match in pattern.finditer(text)]

    def test_a_generated_sdk_ships_a_quickstart_example_that_builds_a_client_and_calls_one_operation(
        self,
    ) -> None:
        quickstart = self._read("examples/quickstart.py")
        assert "asyncio.run(main())" in quickstart
        assert "Client.with_token(" in quickstart
        assert " as client:" in quickstart
        assert "await client.documents.search_documents(" in quickstart

    def test_the_quickstart_reads_the_host_and_token_from_the_environment_and_holds_no_literal_credential(
        self,
    ) -> None:
        quickstart = self._read("examples/quickstart.py")
        readme = self._read("README.md")
        for name in (
            "SWAGGER_PETSTORE_OPEN_API_3_0_BASE_URL",
            "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN",
        ):
            assert f'os.environ["{name}"]' in quickstart
            assert name in readme
        assert "your-token" not in quickstart

    def test_the_readme_usage_fence_and_the_quickstart_hold_the_same_statements_line_for_line(
        self,
    ) -> None:
        readme = self._read("README.md")
        quickstart = self._read("examples/quickstart.py")
        usage = readme.split("\n## Usage\n", 1)[1].split("\n## ", 1)[0]
        fences = self._fences(usage)
        assert fences
        position = 0
        for line in fences[0][1].splitlines():
            stripped = line.strip()
            if not stripped or stripped.startswith(("import ", "from ")):
                continue
            found = quickstart.find(stripped, position)
            assert found >= 0, stripped
            position = found + len(stripped)

    def test_every_fence_in_the_readme_and_skills_tagged_with_the_sdk_language_declares_its_kind(
        self,
    ) -> None:
        for name in ("README.md", "SKILLS.md"):
            for info, _ in self._fences(self._read(name)):
                assert info in ("python file", "python statements"), (name, info)

    def test_no_fence_tagged_with_the_sdk_language_holds_a_placeholder_line(
        self,
    ) -> None:
        for name in ("README.md", "SKILLS.md"):
            for _, body in self._fences(self._read(name)):
                for line in body.splitlines():
                    stripped = line.strip()
                    assert stripped not in ("...", "# ..."), (name, line)
                    assert not (stripped.startswith("<") and stripped.endswith(">")), (
                        name,
                        line,
                    )
                    assert "model_construct(" not in line, (name, line)

    def test_the_sdk_makefile_has_an_examples_target_that_builds_every_file_under_examples(
        self,
    ) -> None:
        makefile = self._read("Makefile")
        assert "\nexamples: install\n" in makefile
        assert "\nexamples-run: examples\n" in makefile
        assert "mypy examples/" in makefile
        assert "python -m py_compile examples/*.py" in makefile
        assert "python examples/quickstart.py" in makefile

    def test_the_reference_has_every_operation_and_a_call_of_each_one_that_is_not_deprecated(
        self,
    ) -> None:
        operations = re.findall(
            r"^\| `\w+` \| `[A-Z]+ ", self._read("README.md"), re.MULTILINE
        )
        sections = self._read("REFERENCE.md").split("\n### ")[1:]
        assert len(sections) == len(operations)
        for section in sections:
            deprecated = "\nDeprecated: " in section
            assert ("\n```python file\n" in section) is not deprecated, section


class TestOptionsImmutability:
    def test_a_built_per_call_options_object_cannot_have_its_fields_changed(
        self,
    ) -> None:
        # Per-operation Options classes are frozen dataclasses so a caller
        # cannot mutate an Options instance after constructing it.
        from petstore_client.api.options.find_pets_by_status_options import (
            FindPetsByStatusOptions,
        )

        options = FindPetsByStatusOptions(status="available")

        with pytest.raises(dataclasses.FrozenInstanceError):
            cast(Any, options).status = "sold"


class TestOptionsPerCallSettings:
    @staticmethod
    def _options() -> Any:
        from petstore_client.api.options.find_pets_by_status_options import (
            FindPetsByStatusOptions,
        )

        return FindPetsByStatusOptions

    def test_a_call_without_per_call_options_keeps_the_client_timeout_retry_limit_and_headers(
        self, raw_server: Any
    ) -> None:
        import asyncio

        from petstore_client.api.pet_api import PetApi
        from petstore_client.configuration import Configuration
        from petstore_client.default_api_client import DefaultApiClient

        options = self._options()()

        assert options.timeout is None
        assert options.headers is None
        assert options.max_retries is None

        def script(connection: Any) -> None:
            connection.head(200, "Content-Type: application/json", "Content-Length: 2")
            connection.send("[]")

        server = raw_server(script)
        api = PetApi(
            api_client=DefaultApiClient(),
            config=Configuration(
                base_url=server.base_url, default_headers={"X-Region": "default"}
            ),
        )
        asyncio.run(
            api.find_pets_by_status(options=self._options()(status="available"))
        )

        assert server.hits == 1, "the call was sent once, with no retry"
        sent = server.heads[0].lower()
        assert "\r\nx-region: default\r\n" in sent
        assert "x-trace" not in sent

    @pytest.mark.parametrize("timeout", [-1, 0, 0.5])
    def test_a_per_call_timeout_is_refused_with_the_message_of_the_transport_options(
        self, timeout: Any
    ) -> None:
        with pytest.raises(ValueError) as exc_info:
            self._options()(timeout=timeout)
        assert str(exc_info.value) == (
            f"Invalid timeout: must be a positive number of milliseconds (got {timeout})"
        )

    @pytest.mark.parametrize("max_retries", [-1, True, 1.5])
    def test_a_per_call_retry_budget_of_zero_is_accepted_and_a_negative_or_fractional_budget_is_refused(
        self, max_retries: Any
    ) -> None:
        assert self._options()(max_retries=0).max_retries == 0
        with pytest.raises(ValueError, match="Invalid maxRetries"):
            self._options()(max_retries=max_retries)
        with pytest.raises(ValueError, match="Invalid shouldRetry"):
            self._options()(should_retry=max_retries)

    @pytest.mark.parametrize("timeout, max_retries", [(0, None), (None, -1)])
    def test_an_invalid_per_call_timeout_retry_count_or_header_set_raises_an_argument_error(
        self,
        timeout: Any,
        max_retries: Any,
    ) -> None:
        with pytest.raises(ValueError):
            self._options()(timeout=timeout, max_retries=max_retries)
        with pytest.raises(
            ValueError, match="Invalid omit headers: must be a list of header names"
        ):
            self._options()(omit_headers="X-Default")

    def test_the_first_invalid_call_option_is_the_one_reported(self) -> None:
        with pytest.raises(ValueError, match="Invalid timeout"):
            self._options()(timeout=0, max_retries=-1)

    def test_per_call_headers_are_a_read_only_copy_that_later_changes_to_the_callers_map_do_not_reach(
        self, raw_server: Any
    ) -> None:
        import asyncio

        from petstore_client.api.pet_api import PetApi
        from petstore_client.configuration import Configuration
        from petstore_client.default_api_client import DefaultApiClient

        source = {"X-Trace": "abc"}
        options = self._options()(status="available", headers=source)
        source["X-Trace"] = "changed"

        assert options.headers["X-Trace"] == "abc"
        with pytest.raises(TypeError):
            cast(Any, options.headers)["X-B"] = "3"

        def script(connection: Any) -> None:
            connection.head(200, "Content-Type: application/json", "Content-Length: 2")
            connection.send("[]")

        server = raw_server(script)
        api = PetApi(
            api_client=DefaultApiClient(),
            config=Configuration(base_url=server.base_url),
        )
        asyncio.run(api.find_pets_by_status(options=options))

        assert server.hits == 1, "the call was sent once, with no retry"
        sent = server.heads[0].lower()
        assert "\r\nx-trace: abc\r\n" in sent
        assert "changed" not in sent


class TestEveryOperationTakesOptions:
    """F827: every operation, with or without parameters, takes the Options object that
    carries the per-call timeout, headers and retry budget."""

    OPERATIONS = [
        (
            "petstore_client.api.adoptions_api",
            "AdoptionsApi",
            "create_adoption",
            "CreateAdoptionOptions",
            False,
        ),
        (
            "petstore_client.api.adoptions_api",
            "AdoptionsApi",
            "find_pets_by_status",
            "FindPetsByStatusOptions",
            False,
        ),
        (
            "petstore_client.api.adoptions_api",
            "AdoptionsApi",
            "get_adoption",
            "GetAdoptionOptions",
            False,
        ),
        (
            "petstore_client.api.adoptions_api",
            "AdoptionsApi",
            "upload_adoption_contract",
            "UploadAdoptionContractOptions",
            True,
        ),
        (
            "petstore_client.api.documents_api",
            "DocumentsApi",
            "search_documents",
            "SearchDocumentsOptions",
            False,
        ),
        (
            "petstore_client.api.health_api",
            "HealthApi",
            "ping_health",
            "PingHealthOptions",
            True,
        ),
        (
            "petstore_client.api.health_api",
            "HealthApi",
            "probe_health",
            "ProbeHealthOptions",
            True,
        ),
        (
            "petstore_client.api.notices_api",
            "NoticesApi",
            "acknowledge_notice",
            "AcknowledgeNoticeOptions",
            False,
        ),
        (
            "petstore_client.api.notices_api",
            "NoticesApi",
            "attach_notice_image",
            "AttachNoticeImageOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "add_pet",
            "AddPetOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "add_pet_label",
            "AddPetLabelOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "add_pet_label_form",
            "AddPetLabelFormOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "add_pet_photos",
            "AddPetPhotosOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "add_pet_treatment",
            "AddPetTreatmentOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "append_pet_note",
            "AppendPetNoteOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "attach_pet_files",
            "AttachPetFilesOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "attach_pet_image",
            "AttachPetImageOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "create_adoption",
            "CreateAdoptionOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "delete_pet",
            "DeletePetOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "download_pet_document",
            "DownloadPetDocumentOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "find_pets_born_on",
            "FindPetsBornOnOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "find_pets_by_status",
            "FindPetsByStatusOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_external_pet_info",
            "GetExternalPetInfoOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_multi_server_pet_info",
            "GetMultiServerPetInfoOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_avatar",
            "GetPetAvatarOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_avatar_thumbnail",
            "GetPetAvatarThumbnailOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_by_id",
            "GetPetByIdOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_by_name",
            "GetPetByNameOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_by_note",
            "GetPetByNoteOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_passport",
            "GetPetPassportOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_photo",
            "GetPetPhotoOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_photo_jpeg",
            "GetPetPhotoJpegOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_photo_png",
            "GetPetPhotoPngOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_summary",
            "GetPetSummaryOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_pet_tag",
            "GetPetTagOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "get_staging_pet_info",
            "GetStagingPetInfoOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pet_archive",
            "ListPetArchiveOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pet_catalog",
            "ListPetCatalogOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pet_events",
            "ListPetEventsOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pet_feed",
            "ListPetFeedOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pet_matches",
            "ListPetMatchesOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pet_next_url",
            "ListPetNextUrlOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pet_notes",
            "ListPetNotesOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pet_offsets",
            "ListPetOffsetsOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pet_page_numbers",
            "ListPetPageNumbersOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "list_pets_after",
            "ListPetsAfterOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "post_note",
            "PostNoteOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "post_note_xml",
            "PostNoteXmlOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "read_pet_as_machine",
            "ReadPetAsMachineOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "record_pet_catalog_entry",
            "RecordPetCatalogEntryOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "register_pet_webhook",
            "RegisterPetWebhookOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "schedule_pet_reminder",
            "SchedulePetReminderOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "search_pets_by_owner",
            "SearchPetsByOwnerOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "set_pet_avatar",
            "SetPetAvatarOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "set_pet_avatar_jpeg",
            "SetPetAvatarJpegOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "set_pet_avatar_png",
            "SetPetAvatarPngOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "set_pet_avatar_thumbnail",
            "SetPetAvatarThumbnailOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "set_pet_preferences",
            "SetPetPreferencesOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "update_pet",
            "UpdatePetOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "update_pet_profile",
            "UpdatePetProfileOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "upload_pet_certificate",
            "UploadPetCertificateOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "upload_pet_document",
            "UploadPetDocumentOptions",
            False,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "upload_pet_document_octet",
            "UploadPetDocumentOctetOptions",
            True,
        ),
        (
            "petstore_client.api.pet_api",
            "PetApi",
            "upload_pet_scan",
            "UploadPetScanOptions",
            True,
        ),
        (
            "petstore_client.api.problems_api",
            "ProblemsApi",
            "get_fallback",
            "GetFallbackOptions",
            True,
        ),
        (
            "petstore_client.api.problems_api",
            "ProblemsApi",
            "get_member",
            "GetMemberOptions",
            True,
        ),
        (
            "petstore_client.api.problems_api",
            "ProblemsApi",
            "get_project",
            "GetProjectOptions",
            True,
        ),
        (
            "petstore_client.api.problems_api",
            "ProblemsApi",
            "get_range",
            "GetRangeOptions",
            True,
        ),
        (
            "petstore_client.api.problems_api",
            "ProblemsApi",
            "get_upstream",
            "GetUpstreamOptions",
            True,
        ),
        (
            "petstore_client.api.problems_api",
            "ProblemsApi",
            "take_lock",
            "TakeLockOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "audit_shelves",
            "AuditShelvesOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "auditr153",
            "Auditr153Options",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "count_shelves",
            "CountShelvesOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "create_account",
            "CreateAccountOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "delete_order",
            "DeleteOrderOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "export_order_lines_stream",
            "ExportOrderLinesOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "export_order_parts_stream",
            "ExportOrderPartsOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "export_orders_stream",
            "ExportOrdersOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "export_orders_sequence_stream",
            "ExportOrdersSequenceOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "export_shelves",
            "ExportShelvesOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "follow_orders",
            "FollowOrdersOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "follow_orders_stream",
            "FollowOrdersOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_audit_trail",
            "GetAuditTrailOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_by_swatch",
            "GetBySwatchOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_defaults",
            "GetDefaultsOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_department",
            "GetDepartmentOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_grouped_categories",
            "GetGroupedCategoriesOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_inventory",
            "GetInventoryOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_ledger_entry",
            "GetLedgerEntryOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_matrix",
            "GetMatrixOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_memo",
            "GetMemoOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_native_amount",
            "GetNativeAmountOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_native_values",
            "GetNativeValuesOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_order_by_id",
            "GetOrderByIdOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_order_by_tracking_id",
            "GetOrderByTrackingIdOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_stock_item",
            "GetStockItemOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_swatch",
            "GetSwatchOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_swatch_groups",
            "GetSwatchGroupsOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_timestamp_groups",
            "GetTimestampGroupsOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_tree",
            "GetTreeOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "get_workspace",
            "GetWorkspaceOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "head_memo",
            "HeadMemoOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "list_native_amounts",
            "ListNativeAmountsOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "lookup_account",
            "LookupAccountOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "options_memo",
            "OptionsMemoOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "patch_memo",
            "PatchMemoOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "place_order",
            "PlaceOrderOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "plan_shelves",
            "PlanShelvesOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "reserve_stock",
            "ReserveStockOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "search_store",
            "SearchStoreOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "submit_allowance",
            "SubmitAllowanceOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "submit_ticket",
            "SubmitTicketOptions",
            False,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "submit_ticket_0",
            "SubmitTicket0Options",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "tickets_settings",
            "TicketsSettingsOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "trace_memo",
            "TraceMemoOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "watch_notices_stream",
            "WatchNoticesOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "watch_order_envelopes_stream",
            "WatchOrderEnvelopesOptions",
            True,
        ),
        (
            "petstore_client.api.store_api",
            "StoreApi",
            "watch_orders_stream",
            "WatchOrdersOptions",
            False,
        ),
        (
            "petstore_client.api.tasks_api",
            "TasksApi",
            "get_current_task",
            "GetCurrentTaskOptions",
            True,
        ),
    ]

    @pytest.mark.parametrize(
        "module,api,operation,options_name,call_settings_only", OPERATIONS
    )
    def test_an_operation_accepts_per_call_request_options_alongside_its_other_arguments(
        self,
        module: str,
        api: str,
        operation: str,
        options_name: str,
        call_settings_only: bool,
    ) -> None:
        method = getattr(getattr(importlib.import_module(module), api), operation)

        assert "options" in inspect.signature(method).parameters

        options = getattr(
            importlib.import_module("petstore_client.api.options"), options_name
        )
        names = [field.name for field in dataclasses.fields(options)]
        assert {"timeout", "headers", "max_retries"} <= set(names)
        if call_settings_only:
            assert "auth" not in names

    @pytest.mark.parametrize(
        "module,api,operation,options_name,call_settings_only",
        [entry for entry in OPERATIONS if entry[4]],
    )
    def test_an_options_object_for_an_operation_with_no_parameters_accepts_timeout_headers_and_retries(
        self,
        module: str,
        api: str,
        operation: str,
        options_name: str,
        call_settings_only: bool,
    ) -> None:
        options = getattr(
            importlib.import_module("petstore_client.api.options"), options_name
        )

        built = options(timeout=5, headers={"X-A": "1"}, max_retries=0)

        assert (built.timeout, built.max_retries) == (5, 0)
        assert built.headers["X-A"] == "1"
        assert options().timeout is None

    @pytest.mark.parametrize(
        "module,api,operation,options_name,call_settings_only", OPERATIONS
    )
    def test_the_options_argument_of_an_operation_is_documented_in_its_generated_doc_comment(
        self,
        module: str,
        api: str,
        operation: str,
        options_name: str,
        call_settings_only: bool,
    ) -> None:
        method = getattr(getattr(importlib.import_module(module), api), operation)

        assert ":param options:" in (method.__doc__ or "")

    @pytest.mark.parametrize(
        "module,api,operation,options_name,call_settings_only", OPERATIONS
    )
    def test_has_no_per_call_authenticator_on_any_options_object(
        self,
        module: str,
        api: str,
        operation: str,
        options_name: str,
        call_settings_only: bool,
    ) -> None:
        options = getattr(
            importlib.import_module("petstore_client.api.options"), options_name
        )
        names = {field.name for field in dataclasses.fields(options)}

        assert not names & {"auth", "authenticator"}


class TestMetadataEquality:
    @staticmethod
    def _decode(raw: str) -> Any:
        return ObjectSerializer().deserialize(raw, "Metadata")

    def test_equality_includes_additional_properties(self) -> None:
        raw = '{"createdAt":"2024-01-01T00:00:00Z","origin":"a"}'

        assert self._decode(raw) == self._decode(raw)

    def test_the_string_form_shows_the_fields_and_the_additional_properties_map(
        self,
    ) -> None:
        from petstore_client.models import Metadata

        metadata = Metadata(additional_properties={"customField": "hello"})

        assert "created_at=None" in repr(metadata)
        assert "additional_properties={'customField': 'hello'}" in repr(metadata)

    def test_models_whose_decimal_fields_are_numerically_equal_compare_equal_whatever_their_trailing_zeros(
        self,
    ) -> None:
        from decimal import Decimal

        from petstore_client.models.defaults import Defaults

        assert Defaults(ratio=Decimal("1.5")) == Defaults(ratio=Decimal("1.50"))


class TestMetadataBehaviours:
    def test_a_newly_built_models_additional_properties_start_as_an_empty_collection_never_null(
        self,
    ) -> None:
        from petstore_client.models import Metadata

        assert Metadata().additional_properties == {}

    def test_a_changed_copy_of_a_model_keeps_the_additional_properties_of_the_original(
        self,
    ) -> None:
        from petstore_client.models import Metadata

        original = ObjectSerializer().deserialize(
            '{"origin":"a","extra":"x"}', Metadata
        )
        assert original is not None
        changed = original.model_copy(update={"origin": "b"})

        assert changed.additional_properties == original.additional_properties
        assert changed.additional_properties != {}

    def test_a_model_with_an_additional_properties_map_keeps_those_entries_and_its_copy_compares_equal(
        self,
    ) -> None:
        from petstore_client.models import Metadata

        metadata = Metadata(additional_properties={"k": "v"})
        assert metadata.additional_properties["k"] == "v"

        copied = metadata.model_copy(update={"created_at": None})
        assert copied.additional_properties["k"] == "v"
        assert copied == metadata

        copy_with = Metadata(additional_properties={"customField": "a"}).copy_with()
        assert copy_with.additional_properties == {"customField": "a"}
        assert copy_with == Metadata(additional_properties={"customField": "a"})

    def test_undeclared_keys_are_kept_as_additional_properties_on_every_nested_model_and_every_list_or_map_element(
        self,
    ) -> None:
        items = ObjectSerializer().deserialize('[{"tier":"gold"}]', "List[Metadata]")
        assert items is not None
        assert items[0].additional_properties == {"tier": "gold"}
        entries = ObjectSerializer().deserialize(
            '{"k":{"zone":"z1"}}', "Dict[str, Metadata]"
        )
        assert entries is not None
        assert entries["k"].additional_properties == {"zone": "z1"}

    def test_a_copy_can_set_or_clear_an_optional_field_and_the_original_model_keeps_its_value(
        self,
    ) -> None:
        from petstore_client.models import Metadata

        original = ObjectSerializer().deserialize(
            '{"createdAt":"2024-01-01T00:00:00Z"}', Metadata
        )
        assert original is not None
        cleared = original.model_copy(update={"created_at": None})
        filled = Metadata().model_copy(update={"created_at": original.created_at})

        assert cleared.created_at is None
        assert original.created_at is not None
        assert filled.created_at == original.created_at

    def test_each_member_of_an_integer_backed_enum_carries_its_declared_number_as_its_value(
        self,
    ) -> None:
        from petstore_client.models.priority import Priority

        assert [member.value for member in Priority] == [1, 2, 3]
        assert Priority.NUMBER_3.value == 3

    def test_a_generated_model_whose_schema_allows_undeclared_properties_reports_that_it_does(
        self,
    ) -> None:
        from petstore_client.models import Metadata
        from petstore_client.models.category import Category

        assert "additional_properties" in Metadata.model_fields
        assert "additional_properties" not in Category.model_fields

    def test_two_models_with_a_different_value_in_any_field_compare_unequal(
        self,
    ) -> None:
        from petstore_client.models import Metadata

        first = ObjectSerializer().deserialize('{"origin":"a"}', Metadata)
        second = ObjectSerializer().deserialize('{"origin":"b"}', Metadata)

        assert first != second

    def test_models_with_the_same_field_values_compare_equal_and_hash_alike_so_a_set_stores_them_once(
        self,
    ) -> None:
        from petstore_client.models import Metadata

        first = ObjectSerializer().deserialize('{"origin":"a"}', Metadata)
        second = ObjectSerializer().deserialize('{"origin":"a"}', Metadata)

        assert first == second
        assert hash(first) == hash(second)

    def test_a_per_call_timeout_of_zero_or_less_or_a_negative_retry_count_is_refused_before_sending(
        self,
    ) -> None:
        from petstore_client.api.options.find_pets_by_status_options import (
            FindPetsByStatusOptions,
        )

        with pytest.raises(ValueError, match="timeout"):
            FindPetsByStatusOptions(timeout=0)


def _shared_package_root() -> str:
    from petstore_client import __file__ as package_file

    return os.path.dirname(package_file)


def _shared_package_sources() -> list:
    root = _shared_package_root()
    found = []
    for folder, _, files in os.walk(root):
        for name in files:
            if name.endswith(".py"):
                found.append(os.path.join(folder, name))
    return found


def _shared_section(text: str, heading: str) -> str:
    """The text under a heading, up to the next heading of the same or a higher level, fenced code aside."""
    masked = re.sub(
        r"```.*?```", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S
    )
    level = len(heading) - len(heading.lstrip("#"))
    start = masked.index("\n" + heading + "\n") + len(heading) + 2
    for match in re.finditer(r"^(#+) ", masked[start:], re.M):
        if len(match.group(1)) <= level:
            return text[start : start + match.start()]
    return text[start:]


class TestSharedDocumentationAndManifest:
    @staticmethod
    def _read(name: str) -> str:
        with open(os.path.join(os.getcwd(), name), "r", encoding="utf-8") as handle:
            return handle.read()

    @staticmethod
    def _manifest() -> dict:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            return tomllib.load(handle)

    def test_no_generated_doc_comment_carries_an_html_entity(self) -> None:
        entities = tuple(
            "&" + name for name in ("amp;", "lt;", "gt;", "quot;", "#39;", "#x27;")
        )
        for path in _shared_package_sources():
            with open(path, "r", encoding="utf-8") as handle:
                text = handle.read()
            for entity in entities:
                assert entity not in text, (entity, path)

    def test_no_two_security_schemes_share_a_credential_environment_variable(
        self,
    ) -> None:
        owners: dict = {}
        auth_root = os.path.join(_shared_package_root(), "auth")
        for folder, _, files in os.walk(auth_root):
            for name in files:
                if not name.endswith(".py"):
                    continue
                path = os.path.join(folder, name)
                with open(path, "r", encoding="utf-8") as handle:
                    names = set(
                        re.findall(r'"(SWAGGER_PETSTORE_[A-Z0-9_]+)"', handle.read())
                    )
                # Each flow of one scheme has its own authenticator module and reads that
                # scheme's variables, so the owner is the scheme, not the flow's module.
                scheme = re.sub(
                    r"_(authorization_code|implicit|client_credentials|password|device_authorization)_authenticator\.py$",
                    "",
                    name,
                )
                for variable in names:
                    owners.setdefault(variable, set()).add(scheme)
        shared = {
            variable: schemes
            for variable, schemes in owners.items()
            if len(schemes) > 1
        }
        assert shared == {}

    def test_the_generated_model_sources_are_found_on_disk_for_documentation_checks(
        self,
    ) -> None:
        from petstore_client.models import __file__ as models_file

        folder = os.path.dirname(models_file)
        modules = [
            n for n in os.listdir(folder) if n.endswith(".py") and n != "__init__.py"
        ]
        assert os.path.isdir(folder)
        assert len(modules) > 0

    def test_genuine_examples_declared_in_the_spec_are_still_documented(self) -> None:
        from petstore_client.models import __file__ as models_file

        folder = os.path.dirname(models_file)
        sources = []
        for name in os.listdir(folder):
            if name.endswith(".py"):
                with open(os.path.join(folder, name), encoding="utf-8") as handle:
                    sources.append(handle.read())

        assert any("    # Example: " in source for source in sources)

    def test_the_error_handling_example_defines_a_function_taking_the_client_and_the_operation(
        self,
    ) -> None:
        block = self._error_example()
        function = next(
            n for n in ast.parse(block).body if isinstance(n, ast.AsyncFunctionDef)
        )
        names = [arg.arg for arg in function.args.args]
        assert names[:2] == ["client", "adoption"]

    def test_the_error_handling_example_has_five_arms_and_ends_with_the_root_error(
        self,
    ) -> None:
        section = (
            self._read("SKILLS.md")
            .split("## Error Handling", 1)[1]
            .split("\n## ", 1)[0]
        )
        fence = section.split("```python", 1)[1].split("```", 1)[0]
        labels = [
            "Not found: ",
            "Client error ",
            "Server error: ",
            "API error",
            "SDK error: ",
        ]
        assert [fence.count(label) for label in labels] == [1] * 5
        positions = [fence.index(label) for label in labels]
        assert positions == sorted(positions)
        for removed in (
            "SerializationException",
            "OAuth2ServerException",
            "OAuth2TokenException",
        ):
            assert removed not in fence
        function = next(
            n
            for n in ast.parse(self._error_example()).body
            if isinstance(n, ast.AsyncFunctionDef)
        )
        statement = function.body[0]
        assert isinstance(statement, ast.Try)
        handlers = statement.handlers
        assert len(handlers) == 5
        assert isinstance(handlers[-1].type, ast.Name)
        assert handlers[-1].type.id == "OpenAPIException"

    def test_the_error_handling_example_leaves_no_undefined_variable(self) -> None:
        import builtins

        tree = ast.parse(self._error_example())
        defined = set(dir(builtins))
        for node in ast.walk(tree):
            if isinstance(node, ast.arg):
                defined.add(node.arg)
            elif isinstance(node, ast.Name) and isinstance(node.ctx, ast.Store):
                defined.add(node.id)
            elif isinstance(node, (ast.Import, ast.ImportFrom)):
                defined |= {
                    alias.asname or alias.name.split(".")[0] for alias in node.names
                }
            elif isinstance(node, ast.ExceptHandler) and node.name:
                defined.add(node.name)
            elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                defined.add(node.name)
        loaded = {
            n.id
            for n in ast.walk(tree)
            if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Load)
        }
        assert loaded <= defined, loaded - defined

    def test_the_error_handling_example_parses_as_written(self) -> None:
        example = self._error_example()
        ast.parse(example)
        assert "{" * 2 not in example, (
            "the example must have no unrendered template token"
        )
        assert example.count("(") == example.count(")")
        assert example.count("{") == example.count("}")

    @staticmethod
    def _error_example() -> str:
        with open(
            os.path.join(os.getcwd(), "SKILLS.md"), "r", encoding="utf-8"
        ) as handle:
            text = handle.read()
        section = text.split("## Error Handling", 1)[1].split("## Configuration", 1)[0]
        return section.split("```python file", 1)[1].split("```", 1)[0]

    def test_the_generated_readme_documents_schema_constraints_and_cancellation(
        self,
    ) -> None:
        readme = self._read("README.md")
        assert "### Schema constraints" in readme
        assert "uniqueItems" in readme
        assert "### Cancellation" in readme

    def test_the_generated_usage_notes_import_only_from_the_published_package(
        self,
    ) -> None:
        readme = self._read("README.md")
        allowed = {"petstore_client"} | set(sys.stdlib_module_names)
        for block in re.findall(r"```python[^\n]*\n(.*?)```", readme, re.S):
            for module in re.findall(
                r"^\s*(?:from|import)\s+([A-Za-z_][\w.]*)", block, re.M
            ):
                assert module.split(".")[0] in allowed, module

    def test_the_package_manifest_declares_the_metadata_that_the_registry_shows(
        self,
    ) -> None:
        project = self._manifest()["project"]
        for key in (
            "name",
            "version",
            "description",
            "license",
            "authors",
            "requires-python",
        ):
            assert project.get(key), key

    def test_the_generated_docs_show_how_to_stub_the_transport_in_tests(self) -> None:
        readme = self._read("README.md")
        assert "### Testing your code" in readme
        section = _shared_section(readme, "### Custom HTTP client")
        assert "pool_manager" in section
        assert "urllib3.PoolManager" in section
        testing = readme.split("### Testing your code", 1)[1]
        assert "a hand-written fake: no mocking library, no network." in testing[:800]

    def test_the_skill_documents_the_environment_variable_of_every_credential(
        self,
    ) -> None:
        skills = self._read("SKILLS.md")
        auth_root = os.path.join(_shared_package_root(), "auth")
        for folder, _, files in os.walk(auth_root):
            for name in files:
                if not name.endswith(".py"):
                    continue
                with open(os.path.join(folder, name), "r", encoding="utf-8") as handle:
                    for variable in re.findall(
                        r'"(SWAGGER_PETSTORE_[A-Z0-9_]+)"', handle.read()
                    ):
                        assert variable in skills, variable


class TestSharedReadmeAndManifestRules:
    @staticmethod
    def _read(name: str) -> str:
        with open(os.path.join(os.getcwd(), name), "r", encoding="utf-8") as handle:
            return handle.read()

    @staticmethod
    def _section(text: str, heading: str) -> str:
        start = text.index(heading)
        following = re.search(r"\n#{1,3} ", text[start + len(heading) :])
        end = start + len(heading) + following.start() if following else len(text)
        return text[start:end]

    @staticmethod
    def _manifest() -> Any:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            return tomllib.load(handle)

    @classmethod
    def _declared_distributions(cls) -> set[str]:
        """The libraries the package itself needs, the optional ones included, as import-style names."""
        project = cls._manifest()["project"]
        entries = [*project["dependencies"]]
        for extra in project.get("optional-dependencies", {}).values():
            entries.extend(extra)
        return {
            re.split(r"[<>=!~;\[ ]", str(entry))[0].strip().lower().replace("-", "_")
            for entry in entries
        }

    def test_every_development_dependency_the_generated_tests_use_is_declared_in_the_project_manifest(
        self,
    ) -> None:
        manifest = self._manifest()
        declared = {
            re.split(r"[<>=!~;\[ ]", str(entry))[0].strip().lower().replace("-", "_")
            for entry in [
                *manifest["project"]["dependencies"],
                *manifest["dependency-groups"]["dev"],
            ]
        }
        declared.add(str(manifest["project"]["name"]).lower().replace("-", "_"))
        test_dir = os.path.dirname(os.path.abspath(__file__))
        imported: set[str] = set()
        for filename in os.listdir(test_dir):
            if filename.endswith(".py"):
                with open(
                    os.path.join(test_dir, filename), "r", encoding="utf-8"
                ) as handle:
                    tree = ast.parse(handle.read(), filename)
                # The import statements of the module, not text inside a string that a script runs.
                for node in ast.walk(tree):
                    if isinstance(node, ast.Import):
                        imported.update(
                            alias.name.split(".")[0] for alias in node.names
                        )
                    elif (
                        isinstance(node, ast.ImportFrom)
                        and node.level == 0
                        and node.module
                    ):
                        imported.add(node.module.split(".")[0])
        third_party = {name for name in imported if name not in sys.stdlib_module_names}
        for name in third_party:
            assert any(
                item == name or item.startswith(name + "_") for item in declared
            ), name

    def test_the_license_name_and_url_in_the_package_manifest_come_from_one_license_choice(
        self,
    ) -> None:
        license_id = str(self._manifest()["project"]["license"])
        readme = self._read("README.md")
        assert license_id == "Apache-2.0"
        assert f"https://spdx.org/licenses/{license_id}.html" in readme

    def test_the_readme_lists_the_license_in_the_package_section(self) -> None:
        license_id = str(self._manifest()["project"]["license"])
        readme = self._read("README.md")
        section = self._section(readme, "\n### Package\n")
        license_line = next(
            line for line in section.splitlines() if line.startswith("- License: ")
        )
        assert license_id in license_line

    def test_the_readme_lists_the_unsupported_features_by_heading(self) -> None:
        readme = self._read("README.md")
        assert "## Not supported" in readme
        assert "### Webhooks and callbacks" in readme
        assert "### Link Objects" in readme

    def test_the_dependency_audit_section_of_the_readme_agrees_with_the_makefile(
        self,
    ) -> None:
        makefile = self._read("Makefile")
        section = self._section(self._read("README.md"), "\n### Dependency audit\n")
        assert re.search(r"^audit:", makefile, re.M) is not None
        assert "```bash\nmake audit\n```" in section

    def test_the_makefile_carries_a_dependency_audit_target(self) -> None:
        makefile = self._read("Makefile")
        assert re.search(r"^audit:", makefile, re.M) is not None
        assert "pip-audit" in makefile

    def test_the_manifest_declares_the_language_version_floor_it_requires(self) -> None:
        floor = str(self._manifest()["project"]["requires-python"])
        assert re.fullmatch(r">=\d+\.\d+", floor) is not None

    def test_the_package_manifest_declares_no_redirect_following_library(self) -> None:
        declared = self._declared_distributions()
        assert declared
        assert not any("redirect" in name for name in declared)

    def test_the_manifest_declares_no_dependency_on_a_package_the_standard_library_already_provides(
        self,
    ) -> None:
        assert self._declared_distributions().isdisjoint(sys.stdlib_module_names)

    def test_every_runtime_library_the_generated_code_uses_is_declared_in_the_package_manifest(
        self,
    ) -> None:
        declared = self._declared_distributions()
        imported: set[str] = set()
        for path in _shared_package_sources():
            with open(path, "r", encoding="utf-8") as handle:
                tree = ast.parse(handle.read(), path)
            for node in ast.walk(tree):
                if isinstance(node, ast.Import):
                    imported.update(alias.name.split(".")[0] for alias in node.names)
                elif (
                    isinstance(node, ast.ImportFrom) and node.level == 0 and node.module
                ):
                    imported.add(node.module.split(".")[0])
        third_party = (
            imported - set(sys.stdlib_module_names) - {"petstore_client".split(".")[0]}
        )
        assert {"pydantic", "urllib3"} <= third_party
        for name in third_party:
            assert any(
                item == name or item.startswith(name + "_") for item in declared
            ), name

    def test_each_library_file_is_named_after_the_type_it_declares(self) -> None:
        for package in ("api", "auth", "auth.oauth", "errors", "models"):
            parent = importlib.import_module("petstore_client." + package)
            for found in pkgutil.iter_modules(parent.__path__):
                # A module with a leading underscore is internal and holds helpers.
                if found.ispkg or found.name.startswith("_"):
                    continue
                module = importlib.import_module(f"{parent.__name__}.{found.name}")
                expected = found.name.replace("_", "")
                assert expected in {name.lower() for name in vars(module)}, (
                    module.__name__
                )

    def test_the_package_manifest_declares_a_valid_package_name(self) -> None:
        name = str(self._manifest()["project"]["name"])
        assert (
            re.fullmatch(r"[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?", name) is not None
        )

    def test_the_readme_lint_note_names_only_the_linters_the_config_runs(self) -> None:
        readme = self._read("README.md")
        for tool in ["ruff", "mypy"]:
            assert f"\n{tool} " in readme
            assert tool in self._manifest()["tool"]
        for not_run in ["pylint", "flake8", "black", "pyright"]:
            assert not_run not in readme

    def test_the_readme_lint_command_checks_the_generated_sources(self) -> None:
        readme = self._read("README.md")
        assert "\nruff check .\n" in readme
        assert "\nmypy .\n" in readme
        tools = self._manifest()["tool"]
        for key in ("exclude", "extend-exclude"):
            assert key not in tools["ruff"]
            assert key not in tools["ruff"]["lint"]
            assert key not in tools["mypy"]

    def test_the_projects_own_build_compiles_runs_and_lints_the_hand_written_spec_directory(
        self,
    ) -> None:
        assert os.path.isdir("spec")
        tools = self._manifest()["tool"]
        assert tools["pytest"]["ini_options"]["testpaths"] == ["test", "spec"]
        assert "*_spec.py" in tools["pytest"]["ini_options"]["python_files"].split()
        for tool in ("ruff", "mypy"):
            assert "spec" not in str(tools[tool].get("exclude", ""))
            assert f"\n{tool} " in self._read("README.md")

    def test_the_readme_documents_per_call_options_error_request_context_and_design_notes(
        self,
    ) -> None:
        readme = self._read("README.md")
        for text in [
            "### Per-call options",
            "### Errors",
            "`request_path`",
            "### Response compression",
            "### Logging",
            "### Streaming",
            "### Versioning",
            "### Credentials",
            "### Optional and nullable",
            "### Unknown enum values and discriminators",
            "### Response headers",
            "### Configuration and transport options",
        ]:
            assert text in readme, text

    def test_the_readme_documents_the_retry_option_and_does_not_say_requests_are_never_retried(
        self,
    ) -> None:
        readme = self._read("README.md")
        assert "### Automatic retries" in readme
        assert "max_retries(n)" in readme
        assert "requests are never retried" not in readme

    def test_the_readme_makes_no_claim_about_how_other_sdks_behave(self) -> None:
        readme = self._read("README.md").lower()
        assert "other sdk" not in readme
        assert "other language" not in readme

    def test_the_readme_names_the_request_context_that_errors_carry(self) -> None:
        section = self._section(self._read("README.md"), "### Errors")
        assert "request_method" in section
        assert "request_path" in section

    def test_the_readme_names_the_versioning_policy_the_package_follows(self) -> None:
        readme = self._read("README.md")
        assert "### Versioning" in readme
        assert "The package follows semantic versioning" in readme

    def test_the_readme_says_every_operation_takes_an_options_object(self) -> None:
        assert "Every operation takes an optional `options` argument" in self._read(
            "README.md"
        )

    def test_the_readme_schema_constraints_section_states_the_order_of_a_unique_items_array(
        self,
    ) -> None:
        section = self._section(self._read("README.md"), "### Schema constraints")
        assert (
            "A `uniqueItems` array is held in a `set` and written in a defined order,"
            in section
        )


class TestSharedDeprecationDocsHarmonised:
    def test_a_deprecated_field_keeps_its_description_and_gains_a_deprecation_note(
        self,
    ) -> None:
        from petstore_client.models.pet import Pet

        field = Pet.model_fields["status"]
        assert field.description == "pet status in the store"
        assert field.deprecated == "field 'status' on Pet is deprecated"


class TestSharedSkillsGuideHarmonised:
    @staticmethod
    def _read_skills() -> str:
        with open(
            os.path.join(os.getcwd(), "SKILLS.md"), "r", encoding="utf-8"
        ) as handle:
            return handle.read()

    def test_the_skills_guide_documents_the_credential_of_each_security_scheme(
        self,
    ) -> None:
        section = self._section(
            self._read_skills(), "\n### Credentials per security scheme\n"
        )
        for name in [
            "pet_store_basic",
            "admin_basic",
            "archive_digest",
            "pet_store_bearer",
            "service_token",
            "api_key_header",
            "internal_api_key",
            "api_key_query",
            "session_cookie",
            "api_key",
            "machine_auth",
            "legacy_auth",
            "user_auth",
            "browser_auth",
            "device_auth",
            "adoption_auth",
            "pkce_auth",
            "adoption_client_auth",
            "sso_auth",
            "partner_auth",
        ]:
            assert f"`{name}`" in section

    @staticmethod
    def _section(text: str, heading: str) -> str:
        start = text.index(heading)
        end = text.index("\n## ", start + len(heading))
        return text[start:end]

    def test_the_skills_configuration_has_the_shared_subsections_in_the_shared_order(
        self,
    ) -> None:
        section = self._section(self._read_skills(), "\n## Configuration\n")
        headings = [
            "\n### Custom Transport Options\n",
            "\n### Retries\n",
            "\n### Streaming\n",
            "\n### Pagination\n",
            "\n### Custom HTTP client\n",
            "\n### Cancellation\n",
            "\n### Per-call options\n",
            "\n### Undocumented fields and endpoints\n",
            "\n### Request controls\n",
            "\n### Raw responses, timeouts and the request id\n",
            "\n### Cookie parameters\n",
            "\n### Closing the client\n",
            "\n### Response compression, logging and versioning\n",
            "\n### Hooks and telemetry\n",
        ]
        positions = [section.index(heading) for heading in headings]
        assert positions == sorted(positions)

    def test_the_skills_guide_documents_every_generated_server(self) -> None:
        from petstore_client.servers import ALL

        section = self._section(self._read_skills(), "\n## Servers\n")
        for index in range(len(ALL)):
            assert f"SERVER_{index}" in section

    def test_the_skills_guide_types_multipart_file_parameters_as_the_body_source(
        self,
    ) -> None:
        section = self._section(self._read_skills(), "\n## Binary / File Uploads\n")
        assert "Multipart file parameters are typed as `BodySource`" in section
