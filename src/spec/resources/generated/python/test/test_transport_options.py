import dataclasses
import os
import tomllib

import pytest
import urllib3
from types import MappingProxyType
from typing import Any

from petstore_client import __version__
from petstore_client.errors import OpenAPIException
from petstore_client.transport_options import TransportOptions


class TestTransportOptions:
    def test_the_verify_ssl_option_defaults_to_true(self) -> None:
        opts = TransportOptions.builder().build()
        assert opts.verify_ssl is True

    def test_a_caller_connection_setting_is_accepted_when_no_proxy_or_tls_setting_is_configured(
        self,
    ) -> None:
        supplied = urllib3.PoolManager()

        opts = TransportOptions.builder().http_client(supplied).build()

        assert opts.http_client is supplied
        assert opts.proxy is None

        class _Frozen:
            pass

        frozen: Any = _Frozen()

        assert TransportOptions.builder().build().clock is None
        assert TransportOptions.builder().clock(frozen).build().clock is frozen

    def test_the_timeout_defaults_to_60_seconds(self) -> None:
        opts = TransportOptions.builder().build()
        assert opts.timeout == 60000

    def test_the_follow_redirects_option_defaults_to_true(self) -> None:
        opts = TransportOptions.builder().build()
        assert opts.follow_redirects is True

    def test_user_agent_defaults_to_non_empty_string(self) -> None:
        opts = TransportOptions.builder().build()
        assert opts.user_agent is not None
        assert len(opts.user_agent) > 0

    def test_user_agent_defaults_to_the_published_artifact_name_version_and_language(
        self,
    ) -> None:
        with open(os.path.join(os.getcwd(), "pyproject.toml"), "rb") as handle:
            project = tomllib.load(handle)["project"]
        opts = TransportOptions.builder().build()
        assert opts.user_agent == f"{project['name']}/{project['version']} (python)"

    def test_the_version_constant_is_the_version_the_default_user_agent_names(
        self,
    ) -> None:
        assert __version__ == "2.4.1"
        expected = f"petstore-client/{__version__} (python)"
        assert TransportOptions.builder().build().user_agent == expected
        assert TransportOptions().user_agent == expected

    def test_default_headers_defaults_to_empty_map(self) -> None:
        opts = TransportOptions.builder().build()
        assert len(opts.default_headers) == 0

    def test_inject_request_id_defaults_to_false(self) -> None:
        opts = TransportOptions.builder().build()
        assert opts.inject_request_id is False

    def test_the_retry_limit_defaults_to_two_retries(self) -> None:
        assert TransportOptions.builder().build().max_retries == 2
        assert TransportOptions().max_retries == 2

    def test_max_retries_is_set_by_the_builder_and_by_the_constructor_0_disabling_retries(
        self,
    ) -> None:
        assert TransportOptions.builder().max_retries(5).build().max_retries == 5
        assert TransportOptions.builder().max_retries(0).build().max_retries == 0

    @pytest.mark.parametrize("value", [-1, True, 1.5, float("nan")])
    def test_a_negative_max_retries_is_rejected(self, value: Any) -> None:
        message = f"Invalid maxRetries: must be a non-negative integer (got {value})"
        with pytest.raises(ValueError) as exc_info:
            TransportOptions.builder().max_retries(value)
        assert str(exc_info.value) == message
        with pytest.raises(ValueError) as direct:
            TransportOptions(max_retries=value)
        assert str(direct.value) == message

    def test_the_builder_carries_every_field_that_is_set_onto_the_built_object(
        self,
    ) -> None:
        opts = (
            TransportOptions.builder()
            .verify_ssl(False)
            .ca_cert_path("/path/to/ca.pem")
            .proxy("http://proxy:8080")
            .timeout(5000)
            .follow_redirects(False)
            .max_redirects(3)
            .user_agent("TestAgent/1.0")
            .default_header("X-Custom", "value")
            .inject_request_id(True)
            .build()
        )

        assert opts.verify_ssl is False
        assert opts.ca_cert_path == "/path/to/ca.pem"
        assert opts.proxy == "http://proxy:8080"
        assert opts.timeout == 5000
        assert opts.follow_redirects is False
        assert opts.max_redirects == 3
        assert opts.user_agent == "TestAgent/1.0"
        assert opts.default_headers["X-Custom"] == "value"
        assert opts.inject_request_id is True

    def test_the_follow_redirects_option_defaults_to_true_with_a_null_max_redirects(
        self,
    ) -> None:
        opts = TransportOptions.builder().follow_redirects(True).build()

        assert opts.follow_redirects is True
        assert opts.max_redirects is None

    @pytest.mark.parametrize("value", [-1, 0, 0.5, float("nan"), float("inf"), "30"])
    def test_rejects_a_non_positive_timeout_with_the_canonical_message(
        self, value: Any
    ) -> None:
        message = (
            f"Invalid timeout: must be a positive number of milliseconds (got {value})"
        )
        with pytest.raises(ValueError) as exc_info:
            TransportOptions.builder().timeout(value)
        assert str(exc_info.value) == message
        with pytest.raises(ValueError) as direct:
            TransportOptions(timeout=value)
        assert str(direct.value) == message

    def test_the_first_invalid_transport_option_is_the_one_reported(self) -> None:
        with pytest.raises(ValueError, match="Invalid timeout"):
            TransportOptions.builder().timeout(-1).proxy(
                "socks5://proxy.example.com:1080"
            )

    def test_a_zero_timeout_is_refused_when_the_configuration_is_built_with_an_argument_error(
        self,
    ) -> None:
        with pytest.raises(ValueError) as exc_info:
            TransportOptions.builder().timeout(0)
        assert type(exc_info.value) is ValueError
        assert not isinstance(exc_info.value, OpenAPIException)

    def test_a_negative_idle_timeout_is_refused_on_the_options_and_for_one_stream_call(
        self,
    ) -> None:
        from petstore_client.stream_options import StreamOptions

        for refused in (
            lambda: TransportOptions.builder().idle_timeout(-1),
            lambda: TransportOptions(idle_timeout=-1),
            lambda: StreamOptions(idle_timeout=-1),
        ):
            with pytest.raises(ValueError) as raised:
                refused()
            assert str(raised.value) == (
                "Invalid idleTimeout: must be a non-negative number of milliseconds (got -1)"
            )

    def test_a_negative_max_redirects_is_rejected_at_configuration(self) -> None:
        with pytest.raises(ValueError) as exc_info:
            TransportOptions.builder().max_redirects(-1)
        assert str(exc_info.value) == (
            "Invalid maxRedirects: must be a non-negative integer (got -1)"
        )
        with pytest.raises(ValueError):
            TransportOptions(max_redirects=-1)
        assert TransportOptions.builder().max_redirects(0).build().max_redirects == 0

    def test_configuration_mistakes_and_wrong_call_order_produce_errors_that_are_not_api_errors(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        with pytest.raises(ValueError) as exc_info:
            TransportOptions(timeout=-1)
        assert not isinstance(exc_info.value, ApiException)

    def test_a_proxy_url_with_a_scheme_other_than_http_or_https_is_rejected(
        self,
    ) -> None:
        with pytest.raises(ValueError) as exc_info:
            TransportOptions.builder().proxy("socks5://proxy.example.com:1080").build()
        assert str(exc_info.value) == (
            "Invalid proxy URL (must use http or https scheme): socks5://proxy.example.com:1080"
        )

    def test_an_invalid_proxy_url_is_refused(self) -> None:
        with pytest.raises(ValueError) as exc_info:
            TransportOptions.builder().proxy("not-a-url").build()
        assert type(exc_info.value) is ValueError
        assert not isinstance(exc_info.value, OpenAPIException)

    def test_a_proxy_url_error_drops_the_query_string_and_the_fragment(self) -> None:
        with pytest.raises(ValueError) as exc_info:
            TransportOptions.builder().proxy(
                "socks5://svc:s3cret@proxy.example.com:1080/relay?token=query-value#part"
            ).build()
        message = str(exc_info.value)
        assert message.endswith("socks5://***@proxy.example.com:1080/relay")
        assert "token=query-value" not in message
        assert "#part" not in message
        assert "s3cret" not in message

    def test_a_proxy_url_with_no_host_is_rejected(self) -> None:
        with pytest.raises(ValueError) as exc_info:
            TransportOptions(proxy="http://")
        assert str(exc_info.value) == "Invalid proxy URL (missing host): http://"

    def test_an_invalid_proxy_url_is_rejected_at_build_not_in_the_setter(self) -> None:
        builder = TransportOptions.builder().proxy("socks5://proxy.example.com:1080")
        with pytest.raises(ValueError):
            builder.build()
        valid = TransportOptions(proxy="http://proxy.example.com:3128")
        with pytest.raises(ValueError):
            dataclasses.replace(valid, proxy="socks5://proxy.example.com:1080")

    def test_transport_options_built_with_a_valid_proxy_url_keep_it_and_with_no_proxy_it_is_unset(
        self,
    ) -> None:
        assert TransportOptions(proxy="https://proxy.example.com:3128").proxy == (
            "https://proxy.example.com:3128"
        )
        assert TransportOptions().proxy is None

    def test_clearing_the_proxy_removes_an_earlier_proxy_and_an_empty_proxy_string_is_refused(
        self,
    ) -> None:
        opts = (
            TransportOptions.builder()
            .proxy("http://proxy.example.com:3128")
            .proxy(None)
            .build()
        )
        assert opts.proxy is None
        with pytest.raises(ValueError):
            TransportOptions.builder().proxy("http://proxy.example.com:3128").proxy(
                ""
            ).build()

    def test_null_proxy_url_is_accepted(self) -> None:
        opts = TransportOptions.builder().proxy(None).build()
        assert opts.proxy is None

    def test_a_proxy_url_carrying_credentials_is_accepted(self) -> None:
        proxy = "http://proxy-user:" + "not-a-real-secret" + "@proxy.example.com:3128"

        assert TransportOptions(proxy=proxy).proxy == proxy
        assert TransportOptions.builder().proxy(proxy).build().proxy == proxy

    def test_builder_methods_return_same_instance(self) -> None:
        builder = TransportOptions.builder()

        assert builder.verify_ssl(True) is builder
        assert builder.ca_cert_path(None) is builder
        assert builder.proxy(None) is builder
        assert builder.timeout(None) is builder
        assert builder.follow_redirects(True) is builder
        assert builder.max_redirects(None) is builder
        assert builder.user_agent(None) is builder
        assert builder.default_header("X-Key", "val") is builder
        assert builder.default_headers({}) is builder
        assert builder.inject_request_id(False) is builder

    def test_accumulates_headers_from_default_header_calls(self) -> None:
        opts = (
            TransportOptions.builder()
            .default_header("X-First", "one")
            .default_header("X-Second", "two")
            .build()
        )

        assert len(opts.default_headers) == 2
        assert opts.default_headers["X-First"] == "one"
        assert opts.default_headers["X-Second"] == "two"

    def test_merges_headers_from_default_headers_call(self) -> None:
        opts = (
            TransportOptions.builder()
            .default_header("X-First", "one")
            .default_headers({"X-Second": "two", "X-Third": "three"})
            .build()
        )

        assert len(opts.default_headers) == 3
        assert opts.default_headers["X-First"] == "one"
        assert opts.default_headers["X-Second"] == "two"
        assert opts.default_headers["X-Third"] == "three"

    def test_modifying_source_map_does_not_affect_built_options(self) -> None:
        headers = {"X-Original": "original"}

        opts = TransportOptions.builder().default_headers(headers).build()

        headers["X-Added"] = "added"

        assert len(opts.default_headers) == 1
        assert opts.default_headers["X-Original"] == "original"
        assert "X-Added" not in opts.default_headers
        assert isinstance(opts.default_headers, MappingProxyType)

    def test_two_objects_built_from_one_builder_are_separate_instances(self) -> None:
        builder = TransportOptions.builder().verify_ssl(False)
        first = builder.build()
        second = builder.build()

        assert first.verify_ssl == second.verify_ssl
        assert first is not second

    # TimeoutConfigTests

    def test_timeout_can_be_explicitly_disabled(self) -> None:
        opts = TransportOptions.builder().timeout(None).build()
        assert opts.timeout is None

    def test_timeout_field_is_named_exactly_timeout(self) -> None:
        # Verify via the attribute that the field is named 'timeout'
        # (not e.g. 'connection_timeout' or 'open_timeout').
        opts = TransportOptions.builder().timeout(1000).build()
        assert opts.timeout is not None
        assert opts.timeout == 1000

    # ProxyConfigTests

    def test_setting_proxy_url_is_preserved_on_read_back(self) -> None:
        opts = TransportOptions.builder().proxy("http://proxy.example.com:8080").build()
        assert opts.proxy == "http://proxy.example.com:8080"

    def test_setting_proxy_is_supported_on_all_platforms(self) -> None:
        # Proxy configuration must not raise on any platform.
        opts = TransportOptions.builder().proxy("http://proxy.example.com:8080").build()
        assert opts.proxy == "http://proxy.example.com:8080"


class TestProxyUrlValidation:
    @pytest.mark.parametrize(
        ("proxy", "shown"),
        [
            ("http://[::1:3128", "http://[::1:3128"),
            ("http://user@[::1:3128", "http://***@[::1:3128"),
        ],
    )
    def test_a_proxy_url_with_an_unterminated_i_pv6_literal_is_rejected(
        self, proxy: str, shown: str
    ) -> None:
        with pytest.raises(ValueError) as exc_info:
            TransportOptions.builder().proxy(proxy).build()

        assert type(exc_info.value) is ValueError
        assert str(exc_info.value) == f"Invalid proxy URL: {shown}"

    @pytest.mark.parametrize(
        "proxy",
        [
            "http://user:pw@proxy:3128",
            "http://user@proxy",
            "http://[::1]:3128",
            "http://proxy:3128/path?q=1",
        ],
    )
    def test_a_proxy_url_with_an_ipv6_literal_host_is_accepted_and_kept_verbatim(
        self, proxy: str
    ) -> None:
        assert TransportOptions.builder().proxy(proxy).build().proxy == proxy

    @pytest.mark.parametrize(
        ("proxy", "message"),
        [
            ("", "Invalid proxy URL (must use http or https scheme): "),
            (
                "ftp://proxy.example.com:21",
                "Invalid proxy URL (must use http or https scheme): ftp://proxy.example.com:21",
            ),
            (
                "socks5://proxy.example.com:1080",
                "Invalid proxy URL (must use http or https scheme): socks5://proxy.example.com:1080",
            ),
            (
                "not a valid url ^%$",
                "Invalid proxy URL (must use http or https scheme): not a valid url ^%$",
            ),
            ("http://", "Invalid proxy URL (missing host): http://"),
            ("https:///path", "Invalid proxy URL (missing host): https:///path"),
        ],
    )
    def test_a_proxy_url_is_rejected_with_the_canonical_message(
        self, proxy: str, message: str
    ) -> None:
        with pytest.raises(ValueError) as exc_info:
            TransportOptions.builder().proxy(proxy).build()

        assert type(exc_info.value) is ValueError
        assert str(exc_info.value) == message

    @pytest.mark.parametrize(
        ("proxy", "message"),
        [
            (
                "socks5://svc:s3cret@proxy.example.com:1080",
                "Invalid proxy URL (must use http or https scheme): socks5://***@proxy.example.com:1080",
            ),
            (
                "ftp://svc@proxy.example.com:21",
                "Invalid proxy URL (must use http or https scheme): ftp://***@proxy.example.com:21",
            ),
            (
                "http://svc:s3cret@",
                "Invalid proxy URL (missing host): http://***@",
            ),
        ],
    )
    def test_a_proxy_url_error_never_carries_the_user_info(
        self, proxy: str, message: str
    ) -> None:
        with pytest.raises(ValueError) as builder_exc:
            TransportOptions.builder().proxy(proxy).build()
        with pytest.raises(ValueError) as direct_exc:
            TransportOptions(proxy=proxy)

        assert str(builder_exc.value) == message
        assert str(direct_exc.value) == message
        assert "s3cret" not in str(builder_exc.value)

    @pytest.mark.parametrize(
        "proxy", ["HTTP://proxy.example.com:3128", "Https://proxy.example.com:3128"]
    )
    def test_an_upper_case_proxy_scheme_is_accepted(self, proxy: str) -> None:
        assert TransportOptions.builder().proxy(proxy).build().proxy == proxy


class TestTransportOptionsRepr:
    def test_the_printable_transport_options_show_a_proxy_url_with_no_credentials_exactly_as_configured(
        self,
    ) -> None:
        opts = TransportOptions.builder().proxy("http://proxy.example.com:3128").build()

        assert "proxy='http://proxy.example.com:3128'" in repr(opts)

    def test_the_printable_form_of_transport_options_omits_the_cancellation_handle(
        self,
    ) -> None:
        from petstore_client.cancellation_token import CancellationToken

        opts = (
            TransportOptions.builder().cancellation_token(CancellationToken()).build()
        )

        assert "cancellation_token" not in repr(opts)
        for printed in (repr(opts), repr(TransportOptions.builder().build())):
            assert "cancellation" not in printed.lower()
            assert "timeout" in printed

    @pytest.mark.parametrize(
        "name",
        [
            "Authorization",
            "proxy-authorization",
            "Cookie",
            "X-Api-Key",
            "X-Auth-Token",
            "x-client-SECRET",
        ],
    )
    def test_inspect_masks_the_proxy_password_and_sensitive_default_headers(
        self, name: str
    ) -> None:
        opts = (
            TransportOptions.builder()
            .proxy("http://svc:s3cret@proxy.example.com:3128")
            .default_header(name, "hunter2")
            .default_header("X-Trace", "visible")
            .build()
        )
        text = repr(opts)

        assert "s3cret" not in text
        assert "hunter2" not in text
        assert "proxy='http://svc:***@proxy.example.com:3128'" in text
        assert f"{name!r}: '***'" in text
        assert "'X-Trace': 'visible'" in text


class TestTransportOptionsBehaviours:
    def test_the_transport_options_builder_entry_point_carries_the_values_set_on_it_and_the_same_defaults(
        self,
    ) -> None:
        direct = TransportOptions()
        built = TransportOptions.builder().timeout(5000).build()

        assert built.timeout == 5000
        assert built.verify_ssl == direct.verify_ssl
        assert built.max_retries == direct.max_retries
        assert built.follow_redirects == direct.follow_redirects
        assert TransportOptions.builder().build() == direct

    def test_a_user_agent_set_on_transport_options_is_kept_as_given_and_none_sends_no_user_agent_header(
        self,
    ) -> None:
        assert (
            TransportOptions.builder().user_agent("MyApp/1.0").build().user_agent
            == "MyApp/1.0"
        )
        assert TransportOptions.builder().user_agent(None).build().user_agent is None

    def test_an_options_object_reports_the_values_it_was_built_with_and_unset_fields_read_back_as_absent(
        self,
    ) -> None:
        opts = TransportOptions.builder().timeout(5000).build()

        assert opts.timeout == 5000
        assert opts.proxy is None
        assert opts.ca_cert_path is None

    def test_the_printable_form_of_transport_options_shows_the_configured_maximum_number_of_retries(
        self,
    ) -> None:
        opts = TransportOptions.builder().max_retries(3).build()

        assert "max_retries=3" in repr(opts)

    def test_the_maximum_response_size_is_off_by_default_and_refuses_zero_or_a_negative_value(
        self,
    ) -> None:
        assert TransportOptions.builder().build().max_response_bytes is None
        assert TransportOptions().max_response_bytes is None

        opts = TransportOptions.builder().max_response_bytes(1024).build()
        assert opts.max_response_bytes == 1024
        assert "max_response_bytes=1024" in repr(opts)

        for value in (0, -1):
            message = f"Invalid maxResponseBytes: must be a positive number of bytes (got {value})"
            with pytest.raises(ValueError) as exc_info:
                TransportOptions.builder().max_response_bytes(value)
            assert str(exc_info.value) == message
            with pytest.raises(ValueError) as direct:
                TransportOptions(max_response_bytes=value)
            assert str(direct.value) == message

    def test_an_idempotency_header_is_off_by_default_and_a_name_that_is_not_a_valid_header_name_is_refused_when_the_transport_options_are_built(
        self,
    ) -> None:
        assert TransportOptions.builder().build().idempotency_header is None
        assert TransportOptions().idempotency_header is None

        opts = TransportOptions.builder().idempotency_header("Idempotency-Key").build()
        assert opts.idempotency_header == "Idempotency-Key"
        assert "idempotency_header='Idempotency-Key'" in repr(opts)

        for name in ("", "Idempotency Key", "Key:", "Key\r\nX-Evil", "Key\n", "Clé"):
            message = f"Invalid idempotencyHeader: must be a valid HTTP header name (got '{name}')"
            with pytest.raises(ValueError) as exc_info:
                TransportOptions.builder().idempotency_header(name)
            assert str(exc_info.value) == message
            with pytest.raises(ValueError) as direct:
                TransportOptions(idempotency_header=name)
            assert str(direct.value) == message

    def test_an_attempt_header_is_off_by_default_and_a_name_that_is_not_a_valid_header_name_is_refused(
        self,
    ) -> None:
        for off in (TransportOptions.builder().build(), TransportOptions()):
            assert off.attempt_header is None
            assert off.compress_requests is False

        name = "X-Attempt-Number"
        opts = (
            TransportOptions.builder()
            .attempt_header(name)
            .compress_requests(True)
            .build()
        )
        assert opts.attempt_header == name
        assert opts.compress_requests is True
        assert f"attempt_header='{name}', compress_requests=True" in repr(opts)

        for name in (
            "",
            "Attempt Number",
            "Attempt:",
            "Attempt\r\nX-Evil",
            "Attempt\n",
            "Clé",
        ):
            message = f"Invalid attemptHeader: must be a valid HTTP header name (got '{name}')"
            with pytest.raises(ValueError) as exc_info:
                TransportOptions.builder().attempt_header(name)
            assert str(exc_info.value) == message
            with pytest.raises(ValueError) as direct:
                TransportOptions(attempt_header=name)
            assert str(direct.value) == message

    def test_a_decoder_registered_under_a_non_token_name_or_under_identity_is_refused_naming_the_name(
        self,
    ) -> None:
        for name in ("", "x reverse", "x,reverse", "identity", "Identity"):
            with pytest.raises(ValueError) as exc_info:
                TransportOptions.builder().content_decoder(
                    name, lambda encoded: encoded
                )
            assert type(exc_info.value) is ValueError
            assert str(exc_info.value) == (
                f"Invalid content decoder name: must be an HTTP token other than identity (got '{name}')"
            )

    def test_a_custom_http_connection_with_tls_verification_disabled_is_refused_when_options_are_built(
        self,
    ) -> None:
        with pytest.raises(ValueError, match="verify_ssl"):
            TransportOptions.builder().http_client(urllib3.PoolManager()).verify_ssl(
                False
            ).build()

    def test_a_proxy_setting_the_client_cannot_apply_fails_construction_rather_than_being_dropped(
        self,
    ) -> None:
        with pytest.raises(ValueError):
            TransportOptions.builder().proxy("socks5://127.0.0.1:1080").build()


class TestCredentialHeaderNames:
    def test_credential_bearing_header_names_are_recognised_in_any_letter_case_others_are_not(
        self,
    ) -> None:
        from petstore_client.transport_options import _is_sensitive_header

        assert _is_sensitive_header("X-API-KEY") is True
        assert _is_sensitive_header("x-auth-TOKEN") is True
        assert _is_sensitive_header("Authorization") is True
        assert _is_sensitive_header("Accept") is False
        assert _is_sensitive_header("X-Request-Id") is False


def test_a_cancellation_handle_given_to_the_builder_is_stored_on_the_built_configuration() -> (
    None
):
    from petstore_client.cancellation_token import CancellationToken

    token = CancellationToken()
    assert (
        TransportOptions.builder().cancellation_token(token).build().cancellation_token
        is token
    )


class TestSharedProxyMaskingHarmonised:
    def test_a_proxy_user_name_that_stands_alone_is_masked_in_the_printable_transport_options(
        self,
    ) -> None:
        from petstore_client.transport_options import TransportOptions

        options = (
            TransportOptions.builder()
            .proxy("http://alice-operator@proxy.example.com:3128")
            .build()
        )
        assert "alice-operator" not in repr(options)
        assert "'http://***@proxy.example.com:3128'" in repr(options)
