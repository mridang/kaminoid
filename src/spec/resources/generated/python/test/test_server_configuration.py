import pytest

from petstore_client.errors import OpenAPIException
from petstore_client.server_configuration import ServerConfiguration, ServerVariable
from petstore_client.servers import ALL, by_name


class TestServerConfiguration:
    def test_a_server_variable_without_an_override_uses_its_default_value_in_the_url(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com/v{version}",
            description="primary server",
            variables={
                "env": ServerVariable(
                    default_value="prod", enum_values=["prod", "staging"]
                ),
                "version": ServerVariable(default_value="1"),
            },
        )

        assert config.get_url() == "https://prod.api.example.com/v1"

        config = ServerConfiguration(
            url_template="https://{env}.example.com",
            variables={"env": ServerVariable(default_value="prod")},
        )

        assert config.get_url() == "https://prod.example.com"

    def test_a_partial_override_keeps_the_other_variables_defaults(self) -> None:
        # "env" is overridden, "version" is left to its default — the resolved
        # URL must mix both.
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com/v{version}",
            variables={
                "env": ServerVariable(
                    default_value="prod", enum_values=["prod", "staging"]
                ),
                "version": ServerVariable(default_value="1"),
            },
        )

        assert (
            config.get_url({"env": "staging"}) == "https://staging.api.example.com/v1"
        )

    def test_a_server_without_a_description_is_allowed(self) -> None:
        config = ServerConfiguration(url_template="https://api.example.com")

        assert config.description is None
        assert config.get_url() == "https://api.example.com"

    def test_a_null_description_is_allowed(self) -> None:
        config = ServerConfiguration(
            url_template="https://api.example.com", description=None
        )

        assert config.description is None
        assert config.get_url() == "https://api.example.com"

    def test_rejects_override_value_outside_the_variable_enum(self) -> None:
        # server-variable-enum-validation: an override that is not in the
        # variable's enum is rejected at resolution time.
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com",
            variables={
                "env": ServerVariable(
                    default_value="prod", enum_values=["prod", "staging"]
                ),
            },
        )

        with pytest.raises(ValueError) as exc_info:
            config.get_url({"env": "dev"})
        assert type(exc_info.value) is ValueError
        assert not isinstance(exc_info.value, OpenAPIException)

    def test_template_without_variables_is_returned_unchanged(self) -> None:
        config = ServerConfiguration(url_template="https://api.example.com")

        assert config.get_url() == "https://api.example.com"

    def test_changing_the_variables_map_a_server_configuration_was_built_from_does_not_change_it(
        self,
    ) -> None:
        declared = {"env": ServerVariable(default_value="prod")}
        config = ServerConfiguration(
            url_template="https://{env}.example.com", variables=declared
        )

        declared["extra"] = ServerVariable(default_value="x")

        assert list(config.variables) == ["env"]
        assert config.variables["env"].default_value == "prod"
        assert config.get_url() == "https://prod.example.com"


class TestGeneratedServers:
    def test_substitutes_variables_with_their_default_values(self) -> None:
        for server in ALL:
            defaults = {
                name: variable.default_value
                for name, variable in server.variables.items()
            }

            assert server.get_url() == server.url_template.format(**defaults)

    def test_the_generated_server_list_and_its_variables_cannot_be_changed_after_creation(
        self,
    ) -> None:
        assert isinstance(ALL, tuple)
        count = len(ALL)
        with pytest.raises(TypeError):
            ALL[0] = ALL[0]  # type: ignore[index]
        with pytest.raises(AttributeError):
            ALL.append(ALL[0])  # type: ignore[attr-defined]
        assert len(ALL) == count
        for server in ALL:
            with pytest.raises(TypeError):
                server.variables["injected"] = ServerVariable(default_value="x")  # type: ignore[index]
            for variable in server.variables.values():
                assert isinstance(variable.enum_values, tuple)


class TestServerVariableResolution:
    def test_accepts_an_override_value_that_is_in_the_variable_enum(self) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com",
            variables={
                "env": ServerVariable(
                    default_value="prod", enum_values=["prod", "staging"]
                )
            },
        )

        assert config.get_url({"env": "staging"}) == "https://staging.api.example.com"

    def test_leaves_an_unknown_placeholder_in_the_template_untouched(self) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com/{unknown}",
            variables={"env": ServerVariable(default_value="prod")},
        )

        assert config.get_url() == "https://prod.api.example.com/{unknown}"

    def test_variable_without_an_enum_accepts_any_override(self) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com",
            variables={"env": ServerVariable(default_value="prod")},
        )

        assert config.get_url({"env": "anything-goes"}) == (
            "https://anything-goes.api.example.com"
        )

    def test_default_value_outside_the_enum_is_rejected(self) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com",
            variables={
                "env": ServerVariable(
                    default_value="dev", enum_values=["prod", "staging"]
                )
            },
        )

        with pytest.raises(ValueError) as exc_info:
            config.get_url()

        assert str(exc_info.value) == (
            "Invalid value 'dev' for server variable 'env'. "
            "Allowed values: [prod, staging]"
        )

    def test_a_server_keeps_the_name_it_was_built_with_and_a_server_built_without_a_name_has_none(
        self,
    ) -> None:
        named = ServerConfiguration(
            url_template="https://api.example.com", name="primary"
        )
        unnamed = ServerConfiguration(url_template="https://api.example.com")

        assert named.name == "primary"
        assert unnamed.name is None

    def test_looking_up_a_server_by_a_name_that_no_server_has_fails_listing_the_known_names(
        self,
    ) -> None:
        with pytest.raises(ValueError) as exc_info:
            by_name("missing")

        assert str(exc_info.value) == "Unknown server name 'missing'. Known names: []"

    def test_does_not_expand_a_placeholder_that_a_substituted_value_introduces(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com/{version}",
            variables={
                "env": ServerVariable(default_value="{version}"),
                "version": ServerVariable(default_value="v2"),
            },
        )

        assert config.get_url() == "https://{version}.api.example.com/v2"

    def test_a_server_variable_value_containing_replacement_patterns_is_substituted_literally(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com",
            variables={"env": ServerVariable(default_value="a\\1b$&")},
        )

        assert config.get_url() == "https://a\\1b$&.api.example.com"

    def test_a_variable_repeated_in_the_template_is_replaced_everywhere(self) -> None:
        config = ServerConfiguration(
            url_template="https://{region}.a.example.com/{region}/v1",
            variables={"region": ServerVariable(default_value="eu")},
        )

        assert config.get_url({"region": "us"}) == "https://us.a.example.com/us/v1"


class TestServerVariableOrderAndResolution:
    def test_editing_the_variables_map_from_a_server_configuration_does_not_change_the_configuration(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://{region}.example.com",
            variables={"region": ServerVariable(default_value="eu")},
        )
        with pytest.raises(TypeError):
            config.variables["region"] = ServerVariable(default_value="us")  # type: ignore[index]
        with pytest.raises(TypeError):
            del config.variables["region"]  # type: ignore[attr-defined]
        assert list(config.variables) == ["region"]
        assert config.get_url() == "https://eu.example.com"

    def test_the_list_of_all_generated_servers_keeps_the_order_in_which_they_are_declared(
        self,
    ) -> None:
        import petstore_client.servers as servers

        for index, server in enumerate(ALL):
            assert server is getattr(servers, f"SERVER_{index}")

    def test_a_server_built_with_explicit_variable_values_resolves_those_values_into_its_url(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.api.example.com/v{version}",
            variables={
                "env": ServerVariable(default_value="prod"),
                "version": ServerVariable(default_value="2"),
            },
        )
        assert config.get_url() == "https://prod.api.example.com/v2"
        assert (
            config.get_url({"env": "staging", "version": "5"})
            == "https://staging.api.example.com/v5"
        )

    def test_passing_null_for_an_enum_variable_is_rejected_with_an_error_instead_of_being_substituted(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.example.com",
            variables={
                "env": ServerVariable(
                    default_value="prod", enum_values=["prod", "staging"]
                )
            },
        )

        with pytest.raises(ValueError):
            config.get_url({"env": None})  # type: ignore[dict-item]

    # Python spells an argument that is not given as None, the documented default of get_url, so None is no override at all.
    def test_a_null_set_of_server_variable_overrides_is_refused_when_the_url_is_built(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.example.com",
            variables={
                "env": ServerVariable(
                    default_value="prod", enum_values=["prod", "staging"]
                )
            },
        )

        assert config.get_url(None) == "https://prod.example.com"
        assert config.get_url(None) == config.get_url({})

    def test_a_value_containing_backslash_sequences_is_inserted_into_the_url_exactly_as_given(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://example.com/{path}",
            variables={"path": ServerVariable(default_value="x")},
        )

        assert config.get_url({"path": "a\\b\\n"}) == "https://example.com/a\\b\\n"

    def test_a_templated_server_url_resolves_from_each_variables_default_when_no_overrides_are_given(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.example.com/v{version}",
            variables={
                "env": ServerVariable(default_value="prod"),
                "version": ServerVariable(default_value="2"),
            },
        )

        assert config.get_url() == "https://prod.example.com/v2"

        config = ServerConfiguration(
            url_template="https://{env}.example.com/api/{version}",
            variables={
                "env": ServerVariable(
                    default_value="api", enum_values=["api", "staging"]
                ),
                "version": ServerVariable(default_value="v3", enum_values=["v2", "v3"]),
            },
        )

        assert config.get_url() == "https://api.example.com/api/v3"

    def test_server_url_template_variables_are_replaced_with_the_supplied_values_when_the_url_is_built(
        self,
    ) -> None:
        config = ServerConfiguration(
            url_template="https://{env}.{region}.example.com/v{version}",
            variables={
                "env": ServerVariable(default_value="prod"),
                "region": ServerVariable(default_value="eu"),
                "version": ServerVariable(default_value="3"),
            },
        )

        assert config.get_url({"region": "us"}) == "https://prod.us.example.com/v3"


class TestFixedServerUrl:
    def test_a_server_built_with_a_fixed_url_reports_exactly_that_url_unchanged(
        self,
    ) -> None:
        config = ServerConfiguration(url_template="https://fixed.example.com/v1/items")
        assert config.get_url() == "https://fixed.example.com/v1/items"
