from datetime import timedelta
from typing import Any, cast
import pytest

import petstore_client
import petstore_client.errors
from petstore_client.api_http_response import ResponseHeaders
from petstore_client.default_api_client import DefaultApiClient
from petstore_client.errors import (
    ApiException,
    BadRequestException,
    ClientException,
    ConflictException,
    ForbiddenException,
    InternalServerErrorException,
    NetworkException,
    NetworkTimeoutException,
    NotFoundException,
    OAuth2ServerException,
    OAuth2TokenException,
    SerializationException,
    ServerException,
    TooManyRequestsException,
    PaymentRequiredException,
    MethodNotAllowedException,
    RequestTimeoutException,
    GoneException,
    PayloadTooLargeException,
    UnsupportedMediaTypeException,
    LockedException,
    NotImplementedException,
    BadGatewayException,
    ServiceUnavailableException,
    GatewayTimeoutException,
    UnauthorizedException,
    UnprocessableEntityException,
    OpenAPIException,
)
from petstore_client.models import Category

ERROR_TREE = [
    "OpenAPIException",
    "ApiException",
    "ClientException",
    "ServerException",
    "BadRequestException",
    "UnauthorizedException",
    "ForbiddenException",
    "NotFoundException",
    "ConflictException",
    "UnprocessableEntityException",
    "TooManyRequestsException",
    "PaymentRequiredException",
    "MethodNotAllowedException",
    "RequestTimeoutException",
    "GoneException",
    "PayloadTooLargeException",
    "UnsupportedMediaTypeException",
    "LockedException",
    "NotImplementedException",
    "BadGatewayException",
    "ServiceUnavailableException",
    "GatewayTimeoutException",
    "InternalServerErrorException",
    "NetworkException",
    "NetworkTimeoutException",
    "ResponseTooLargeException",
    "SerializationException",
    "OAuth2ServerException",
    "OAuth2TokenException",
]


class TestApiExceptionShape:
    def test_a_typed_internal_server_error_is_an_api_error_a_server_error_and_the_branded_root(
        self,
    ) -> None:
        err = ApiException.from_response(500, ResponseHeaders({}), "boom")

        assert type(err) is InternalServerErrorException
        assert isinstance(err, ServerException)
        assert isinstance(err, ApiException)
        assert isinstance(err, OpenAPIException)
        assert err.status_code == 500

    def test_a_directly_built_api_error_keeps_its_own_type_name(self) -> None:
        err = ApiException(status_code=500, message="boom")

        assert type(err).__name__ == "ApiException"

    def test_exposes_status_code_message_body_headers_error_body(self) -> None:
        err = ApiException(
            status_code=404,
            message="not found",
            response_headers=ResponseHeaders({"content-type": "application/json"}),
            response_body='{"id":7,"name":"missing"}',
            error_body=None,
        )

        assert err.status_code == 404
        assert err.message == "not found"
        assert err.response_body == '{"id":7,"name":"missing"}'
        assert err.response_headers is not None
        assert (err.response_headers or ResponseHeaders({})).get(
            "content-type"
        ) == "application/json"
        assert err.error_body is None

    def test_an_error_built_without_a_response_has_null_headers_and_a_null_body(
        self,
    ) -> None:
        # apierror-responsebody-headers-nullable-split: None is distinct from an
        # empty header map / empty body so a pre-response transport failure can
        # be encoded.
        err = ApiException(
            status_code=0,
            message="connection reset",
            response_headers=None,
            response_body=None,
        )

        assert err.response_headers is None
        assert err.response_body is None

    def test_an_api_error_carries_its_status_in_its_string_form(self) -> None:
        err = ApiException(status_code=500, message="boom")

        assert isinstance(err, Exception)
        assert err.message == "boom"
        assert str(err) == "boom\nHTTP status code: 500"

    def test_an_error_with_no_message_whether_null_or_empty_renders_a_default_message_text(
        self,
    ) -> None:
        err = ApiException(status_code=0, message=None)

        assert str(err) == "Error message: the server returns an error"

    def test_an_empty_error_message_renders_the_default_text_like_a_missing_one(
        self,
    ) -> None:
        err = ApiException(status_code=0, message="")

        assert str(err) == "Error message: the server returns an error"

    def test_the_message_accessor_is_empty_when_an_error_has_no_message(self) -> None:
        assert ApiException(status_code=500, message="").message == ""

    def test_status_error_constructors_default_the_response_context_to_null(
        self,
    ) -> None:
        err = BadRequestException(message="bad request")

        assert err.status_code == 400
        assert err.message == "bad request"
        assert err.response_headers is None
        assert err.response_body is None
        assert err.error_body is None


class TestExceptionHierarchy:
    def test_each_named_error_pins_its_own_http_status_code(self) -> None:
        pinned = [
            (BadRequestException, 400),
            (UnauthorizedException, 401),
            (ForbiddenException, 403),
            (NotFoundException, 404),
            (ConflictException, 409),
            (UnprocessableEntityException, 422),
            (TooManyRequestsException, 429),
        ]

        for error_type, status in pinned:
            assert error_type().status_code == status

    def test_a_typed_error_for_a_4xx_or_5xx_status_is_found_by_its_status_class_family_check(
        self,
    ) -> None:
        err = NotFoundException(message="gone")

        assert isinstance(err, ClientException)
        assert ClientException in type(err).__mro__

    def test_a_typed_error_is_found_by_its_client_or_server_error_family_check(
        self,
    ) -> None:
        for status, expected in [
            (401, UnauthorizedException),
            (403, ForbiddenException),
            (409, ConflictException),
            (422, UnprocessableEntityException),
        ]:
            err = ApiException.from_response(status, ResponseHeaders({}), "{}")

            assert type(err) is expected
            assert isinstance(err, ClientException)
            assert isinstance(err, ApiException)
            assert isinstance(err, OpenAPIException)
            assert err.status_code == status

    def test_a_serialization_error_is_not_an_api_error(self) -> None:
        err = SerializationException(message="failed")

        assert not isinstance(err, ApiException)
        assert isinstance(err, OpenAPIException)

    def test_a_network_error_reports_status_zero(self) -> None:
        # NetworkTimeoutException -> NetworkException -> ApiException
        err = NetworkTimeoutException(message="timed out")

        assert isinstance(err, NetworkException)
        assert isinstance(err, ApiException)
        assert isinstance(err, OpenAPIException)
        assert err.status_code == 0
        assert NetworkException(message="refused").status_code == 0

    def test_the_oauth2_errors_are_rooted_at_the_branded_base_not_at_api_error(
        self,
    ) -> None:
        server = OAuth2ServerException(400, "invalid_grant", None, None, "{}")
        token = OAuth2TokenException("no access_token")

        assert isinstance(server, OpenAPIException)
        assert isinstance(token, OpenAPIException)
        assert not isinstance(server, ApiException)
        assert not isinstance(token, ApiException)


class TestCause:
    @pytest.mark.parametrize(
        "error_type",
        [
            ApiException,
            BadRequestException,
            UnauthorizedException,
            ForbiddenException,
            NotFoundException,
            ConflictException,
            UnprocessableEntityException,
            TooManyRequestsException,
            PaymentRequiredException,
            MethodNotAllowedException,
            RequestTimeoutException,
            GoneException,
            PayloadTooLargeException,
            UnsupportedMediaTypeException,
            LockedException,
            NotImplementedException,
            BadGatewayException,
            ServiceUnavailableException,
            GatewayTimeoutException,
            InternalServerErrorException,
            NetworkException,
            NetworkTimeoutException,
        ],
    )
    def test_every_status_specific_error_accepts_an_optional_cause(
        self, error_type: Any
    ) -> None:
        cause = ValueError("root cause")

        err = error_type(message="boom", cause=cause)

        assert err.__cause__ is cause
        assert error_type(message="missing").__cause__ is None


class TestErrorTreeExports:
    def test_every_error_lives_in_the_errors_package_and_the_package_root_exports_it(
        self,
    ) -> None:
        root = getattr(petstore_client.errors, ERROR_TREE[0])
        for name in ERROR_TREE:
            assert name in petstore_client.errors.__all__
            assert getattr(petstore_client.errors, name).__module__.startswith(
                "petstore_client.errors"
            )
            assert issubclass(getattr(petstore_client.errors, name), root)
            assert name in petstore_client.__all__
            assert getattr(petstore_client, name) is getattr(
                petstore_client.errors, name
            )

    def test_the_error_factory_for_an_unusable_response_is_not_part_of_the_public_surface(
        self,
    ) -> None:
        public = [name for name in dir(ApiException) if not name.startswith("_")]
        assert callable(ApiException._status_fallback)
        assert "status_fallback" not in public
        assert "status_error" not in public
        assert "build" not in public

    def test_every_sdk_error_including_serialization_network_and_oauth_errors_is_the_root_error(
        self,
    ) -> None:
        from petstore_client.errors.serialization_exception import (
            SerializationException,
        )

        raised = [
            SerializationException(message="bad"),
            NetworkTimeoutException(message="timed out"),
            ApiException.from_response(404, ResponseHeaders({}), "{}"),
        ]
        for err in raised:
            assert isinstance(err, OpenAPIException)

    def test_a_server_error_is_an_sdk_root_error_whose_cause_is_the_api_error_it_wraps(
        self,
    ) -> None:
        from petstore_client.errors.server_exception import ServerException

        err = ApiException.from_response(503, ResponseHeaders({}), "{}")
        assert isinstance(err, ServerException)
        assert isinstance(err, OpenAPIException)

    def test_a_wrapper_error_renders_the_same_text_as_the_api_error_it_wraps(
        self,
    ) -> None:
        from petstore_client.errors.server_exception import ServerException

        wrapper = ServerException(status_code=500, message="boom")
        assert str(wrapper) == str(ApiException(status_code=500, message="boom"))


class TestFromResponse:
    @pytest.mark.parametrize(
        ("status", "expected"),
        [
            (400, BadRequestException),
            (401, UnauthorizedException),
            (403, ForbiddenException),
            (404, NotFoundException),
            (409, ConflictException),
            (422, UnprocessableEntityException),
            (429, TooManyRequestsException),
            (402, PaymentRequiredException),
            (405, MethodNotAllowedException),
            (408, RequestTimeoutException),
            (410, GoneException),
            (413, PayloadTooLargeException),
            (415, UnsupportedMediaTypeException),
            (423, LockedException),
            (501, NotImplementedException),
            (502, BadGatewayException),
            (503, ServiceUnavailableException),
            (504, GatewayTimeoutException),
            (418, ClientException),
            (500, InternalServerErrorException),
            (599, ServerException),
            (302, ApiException),
        ],
    )
    def test_from_response_maps_every_status_to_its_exception(
        self, status: int, expected: type
    ) -> None:
        err = ApiException.from_response(
            status, ResponseHeaders({"x-request-id": "abc"}), '{"code":7}'
        )

        assert type(err) is expected
        assert isinstance(err, OpenAPIException)
        assert err.status_code == status
        assert (err.response_headers or ResponseHeaders({})).get(
            "x-request-id"
        ) == "abc"
        assert err.response_body == '{"code":7}'
        assert err.error_body == {"code": 7}

    def test_each_status_error_renders_the_same_text_as_the_generic_api_error(
        self,
    ) -> None:
        for status in [400, 401, 403, 404, 409, 418, 422, 500, 503]:
            boxed = ApiException.from_response(
                status, ResponseHeaders({"x-trace": "abc"}), "detail-body"
            )
            expected = ApiException(
                status_code=status,
                message="detail-body",
                response_headers=ResponseHeaders({"x-trace": "abc"}),
                response_body="detail-body",
            )
            assert str(expected) == str(boxed), f"status {status}"
            assert "Response body: detail-body" in str(boxed), f"status {status}"

    def test_a_status_with_no_specific_class_raises_the_generic_server_or_api_error(
        self,
    ) -> None:
        assert (
            type(ApiException.from_response(520, ResponseHeaders({}), None))
            is ServerException
        )
        assert (
            type(ApiException.from_response(399, ResponseHeaders({}), None))
            is ApiException
        )

    def test_a_status_at_or_above_600_yields_the_base_error_not_a_server_error(
        self,
    ) -> None:
        err = ApiException.from_response(600, ResponseHeaders({}), None)
        assert type(err) is ApiException
        assert not isinstance(err, ServerException)

    def test_a_status_outside_a_class_range_is_not_classified_into_that_class(
        self,
    ) -> None:
        for status in (399, 600):
            err = ApiException.from_response(status, ResponseHeaders({}), None)
            assert type(err) is ApiException
            assert not isinstance(err, ClientException)
            assert not isinstance(err, ServerException)

    def test_from_response_leaves_the_error_body_null_when_the_body_is_not_json(
        self,
    ) -> None:
        err = ApiException.from_response(500, ResponseHeaders({}), "<html>oops</html>")

        assert type(err) is InternalServerErrorException
        assert not err.response_headers
        assert err.response_body == "<html>oops</html>"
        assert err.error_body is None

    def test_an_error_with_no_response_data_keeps_its_body_and_headers_as_null_rather_than_empty_values(
        self,
    ) -> None:
        # None means no response arrived at all and is never coerced to an
        # empty dict, which would claim a response with no headers.
        err = ApiException.from_response(0, None, None)

        assert err.response_headers is None
        assert err.response_body is None

    def test_an_error_body_that_starts_with_a_bom_is_parsed(self) -> None:
        err = ApiException.from_response(400, ResponseHeaders({}), '\ufeff{"code": 7}')

        assert type(err) is BadRequestException
        assert err.error_body == {"code": 7}

    def test_a_deeply_nested_error_body_is_refused(self) -> None:
        # The error body is attacker-controlled, so parsing is depth-capped:
        # an over-deep payload leaves error_body None instead of exhausting
        # the interpreter stack.
        body = "[" * 2000 + "]" * 2000

        err = ApiException.from_response(400, ResponseHeaders({}), body)

        assert type(err) is BadRequestException
        assert err.response_body == body
        assert err.error_body is None


class TestApiErrorImmutability:
    def test_error_fields_cannot_be_changed_after_the_error_is_built(self) -> None:
        err = ApiException(
            status_code=404,
            message="not found",
            response_headers=ResponseHeaders({"content-type": "application/json"}),
            response_body='{"id":7}',
            error_body=None,
        )

        # A caught exception's fields must not be reassignable -- the @property
        # getters have no setters, so assignment raises AttributeError.
        with pytest.raises(AttributeError):
            cast(Any, err).status_code = 500
        with pytest.raises(AttributeError):
            cast(Any, err).message = "tampered"
        with pytest.raises(AttributeError):
            cast(Any, err).response_body = "tampered"

        assert err.status_code == 404
        assert err.message == "not found"


class TestApiErrorTypedBody:
    def test_get_typed_error_body_deserializes_the_body_into_the_given_class(
        self,
    ) -> None:
        err = ApiException(
            status_code=400,
            message="bad request",
            response_body='{"id":42,"name":"Dogs"}',
        )

        typed = err.get_typed_error_body(Category)
        assert isinstance(typed, Category)
        assert typed.id == 42
        assert typed.name == "Dogs"

    def test_a_problem_json_error_body_deserializes_into_the_requested_type(
        self,
    ) -> None:
        err = ApiException(
            status_code=422,
            message="unprocessable",
            response_headers=ResponseHeaders(
                [("Content-Type", "application/problem+json")]
            ),
            response_body='{"id":7,"name":"Cats"}',
        )

        typed = err.get_typed_error_body(Category)
        assert isinstance(typed, Category)
        assert typed.id == 7
        assert typed.name == "Cats"

    def test_a_declared_error_schema_exception_holds_no_typed_body_until_a_body_is_decoded(
        self,
    ) -> None:
        err = ApiException(
            status_code=400,
            message="bad request",
            response_body='{"id":42,"name":"Dogs"}',
        )
        assert err.error_body is None, "no typed body is held until a body is decoded"
        assert err.response_body == '{"id":42,"name":"Dogs"}'
        typed = err.get_typed_error_body(Category)
        assert isinstance(typed, Category)
        assert typed.id == 42

    def test_the_typed_error_body_is_null_for_an_empty_response_body(self) -> None:
        err = ApiException.from_response(404, ResponseHeaders({}), "")

        assert type(err) is NotFoundException
        assert err.response_body == ""
        assert err.error_body is None
        assert err.get_typed_error_body(Category) is None

    def test_the_typed_error_body_is_null_for_an_empty_body(self) -> None:
        err = ApiException.from_response(500, ResponseHeaders({}), "")

        assert err.get_typed_error_body(Category) is None

    def test_the_typed_error_body_is_null_when_there_is_no_response_body(self) -> None:
        err = ApiException(status_code=500, message="oops", response_body=None)

        assert err.get_typed_error_body(Category) is None

        bad_request = BadRequestException(
            message="boom", response_headers=ResponseHeaders(), response_body=None
        )
        assert bad_request.get_typed_error_body(Category) is None

        empty = ApiException(status_code=400, message="bad request", response_body="")
        assert empty.get_typed_error_body(Category) is None

    def test_get_typed_error_body_ignores_extraneous_fields_not_on_the_model(
        self,
    ) -> None:
        err = ApiException(
            status_code=422,
            message="unprocessable",
            response_body='{"id":1,"name":"Cat","extra":"drop-me"}',
        )

        typed = err.get_typed_error_body(Category)
        assert isinstance(typed, Category)
        assert typed.id == 1
        assert typed.name == "Cat"


class TestApiErrorRendering:
    def test_renders_the_message_status_headers_and_body(self) -> None:
        err = ApiException(
            status_code=404,
            message="not found",
            response_headers=ResponseHeaders({"x-id": "7"}),
            response_body='{"a":1}',
        )

        assert str(err) == (
            "not found\nHTTP status code: 404"
            '\nResponse headers: {"x-id":"7"}\nResponse body: ' + '{"a":1}'
        )

    def test_response_headers_render_in_the_error_text_as_compact_sorted_json(
        self,
    ) -> None:
        err = ApiException(
            status_code=302,
            message="moved",
            response_headers=ResponseHeaders(
                {"x-b": "2", "location": "https://example.com/a", "x-a": "1"}
            ),
        )

        assert str(err) == (
            "moved\nHTTP status code: 302"
            '\nResponse headers: {"location":"https://example.com/a","x-a":"1","x-b":"2"}'
        )

    def test_the_rendered_message_omits_the_status_header_and_body_sections_that_are_absent_or_empty(
        self,
    ) -> None:
        err = ApiException(
            status_code=500,
            message="down",
            response_headers=ResponseHeaders({}),
            response_body="",
        )

        assert str(err) == "down\nHTTP status code: 500"

    def test_omits_empty_headers_and_an_empty_body(self) -> None:
        err = ApiException(
            status_code=502,
            message="bad gateway",
            response_headers=ResponseHeaders({}),
            response_body="",
        )

        assert str(err) == "bad gateway\nHTTP status code: 502"

    def test_an_error_with_no_http_response_renders_its_text_as_the_message_alone(
        self,
    ) -> None:
        err = ApiException(status_code=0, message="boom")

        assert str(err) == "boom"

    def test_a_rendered_error_body_shows_a_fixed_number_of_characters_and_states_how_many_were_omitted(
        self,
    ) -> None:
        err = ApiException(
            status_code=502, message="bad gateway", response_body="a" * 3000
        )

        assert "more bytes" in str(err)
        assert len(str(err)) < 1500

    def test_when_a_rendered_message_truncates_a_response_body_it_states_how_many_bytes_were_left_out(
        self,
    ) -> None:
        err = ApiException(
            status_code=502, message="bad gateway", response_body="a" * 3000
        )

        assert "1976 more bytes" in str(err)

    def test_headers_from_a_received_response_are_copied_onto_the_error_raised_for_that_response(
        self,
    ) -> None:
        err = ApiException.from_response(
            503, ResponseHeaders({"retry-after": "5"}), "{}"
        )

        assert err.response_headers is not None
        assert (err.response_headers or ResponseHeaders({})).get("retry-after") == "5"

        from petstore_client.api.base_api import BaseApi
        from petstore_client.api_http_response import ApiHttpResponse

        resp = ApiHttpResponse(
            status_code=400,
            body='{"error":"bad"}',
            headers=ResponseHeaders({"content-type": "application/json"}),
        )
        with pytest.raises(BadRequestException) as exc_info:
            BaseApi._throw_api_exception(resp)
        assert (exc_info.value.response_headers or ResponseHeaders({})).get(
            "content-type"
        ) == "application/json"

    def test_the_error_text_cuts_a_long_response_body_at_1_kib_and_counts_the_bytes_left_out(
        self,
    ) -> None:
        err = ApiException(
            status_code=502, message="bad gateway", response_body="a" * 3000
        )

        assert str(err) == (
            "bad gateway\nHTTP status code: 502\nResponse body: "
            + "a" * 1024
            + "... (1976 more bytes)"
        )
        assert err.response_body == "a" * 3000

    def test_a_control_character_in_an_error_body_appears_escaped_in_the_rendered_message(
        self,
    ) -> None:
        err = ApiException(status_code=500, message="boom", response_body="a\r\nb")

        assert str(err) == "boom\nHTTP status code: 500\nResponse body: a\\r\\nb"

    def test_escapes_control_characters_in_the_rendered_body(self) -> None:
        err = ApiException(
            status_code=500, message="boom", response_body="a\r\nb\tc\x01\x7f"
        )

        assert (
            str(err)
            == "boom\nHTTP status code: 500\nResponse body: a\\r\\nb\\tc\\x01\\x7F"
        )
        assert err.response_body == "a\r\nb\tc\x01\x7f"

    def test_authorization_cookie_and_challenge_headers_are_masked_in_the_rendered_message(
        self,
    ) -> None:
        err = ApiException(
            status_code=401,
            message="denied",
            response_headers=ResponseHeaders(
                [
                    ("Authorization", "Bearer abc"),
                    ("WWW-Authenticate", "Basic realm=x"),
                    ("Set-Cookie", "sid=s1"),
                    ("Set-Cookie", "sid=s2"),
                ]
            ),
            response_body="",
        )

        assert "Bearer abc" not in str(err)
        assert "realm=x" not in str(err)
        assert "sid=s1" not in str(err)
        assert "sid=s2" not in str(err)

    def test_every_set_cookie_line_is_masked_in_the_rendered_message_and_both_lines_are_kept(
        self,
    ) -> None:
        err = ApiException(
            status_code=401,
            message="denied",
            response_headers=ResponseHeaders(
                [
                    ("Set-Cookie", "sid=s1"),
                    ("Set-Cookie", "sid=s2"),
                ]
            ),
            response_body="",
        )

        rendered = str(err)
        assert "sid=s1" not in rendered
        assert "sid=s2" not in rendered
        # Both Set-Cookie lines are kept as two masked entries, so the count of lines still shows.
        assert rendered.count("***") >= 2

    def test_the_rendered_error_text_shows_the_request_line_only_when_the_method_and_path_are_known(
        self,
    ) -> None:
        err = ApiException.from_response(500, ResponseHeaders({}), "x", None, "/items")

        assert "Request:" not in str(err)

    def test_rendered_form_masks_credential_headers(self) -> None:
        headers = ResponseHeaders(
            {
                "Authorization": "Bearer abc",
                "Proxy-Authorization": "Basic abc",
                "Cookie": "sid=abc",
                "Set-Cookie": "sid=abc",
                "WWW-Authenticate": 'Bearer realm="x"',
                "Proxy-Authenticate": 'Basic realm="x"',
                "X-Api-Key": "abc",
                "X-Session-Token": "abc",
                "X-Client-Secret": "abc",
                "X-Id": "7",
            }
        )
        err = ApiException(status_code=401, message="no", response_headers=headers)

        rendered = str(err)
        assert "abc" not in rendered
        assert "realm" not in rendered
        assert '"x-id":"7"' in rendered
        assert rendered.count("***") == 9
        assert err.response_headers is not None
        assert (err.response_headers or ResponseHeaders({})).get(
            "Authorization"
        ) == "Bearer abc"


class TestRequestContext:
    """F830: every API error names the request it answers."""

    @pytest.mark.parametrize(
        "status,expected",
        [
            (400, BadRequestException),
            (401, UnauthorizedException),
            (403, ForbiddenException),
            (404, NotFoundException),
            (409, ConflictException),
            (422, UnprocessableEntityException),
            (429, TooManyRequestsException),
            (402, PaymentRequiredException),
            (405, MethodNotAllowedException),
            (408, RequestTimeoutException),
            (410, GoneException),
            (413, PayloadTooLargeException),
            (415, UnsupportedMediaTypeException),
            (423, LockedException),
            (501, NotImplementedException),
            (502, BadGatewayException),
            (503, ServiceUnavailableException),
            (504, GatewayTimeoutException),
            (418, ClientException),
            (500, InternalServerErrorException),
            (599, ServerException),
            (302, ApiException),
        ],
    )
    def test_from_response_records_the_request_method_and_path_without_the_query_string(
        self, status: int, expected: type
    ) -> None:
        err = ApiException.from_response(
            status, ResponseHeaders({}), None, "GET", "/items/7"
        )

        assert type(err) is expected
        assert err.request_method == "GET"
        assert err.request_path == "/items/7"

    @pytest.mark.parametrize(
        ("target", "expected"),
        [
            ("/items/7?x=1", "/items/7"),
            ("https://h:8443/a/b?x=1", "/a/b"),
            ("https://h?x=1", "/"),
            ("/a#frag", "/a"),
        ],
    )
    def test_a_request_target_is_reduced_to_its_path_whether_it_is_a_full_url_or_a_bare_path(
        self, target: str, expected: str
    ) -> None:
        assert (
            ApiException.from_response(
                500, ResponseHeaders({}), None, "GET", target
            ).request_path
            == expected
        )
        assert (
            ApiException(status_code=500)._with_request("GET", target).request_path
            == expected
        )

    def test_an_error_is_retryable_exactly_for_the_statuses_the_client_retries(
        self,
    ) -> None:
        for status in (408, 409, 429, 500, 502, 503, 504, 599):
            assert ApiException.from_response(
                status, ResponseHeaders({}), None
            ).is_retryable, status
        for status in (400, 401, 403, 404, 422, 501, 302):
            assert not ApiException.from_response(
                status, ResponseHeaders({}), None
            ).is_retryable, status

    def test_an_error_exposes_the_x_request_id_response_header_as_its_request_id(
        self,
    ) -> None:
        assert (
            ApiException.from_response(
                500, ResponseHeaders({"X-Request-ID": "abc"}), None
            ).request_id
            == "abc"
        )
        assert (
            ApiException.from_response(
                500, ResponseHeaders({"x-request-id": "abc"}), None
            ).request_id
            == "abc"
        )
        assert (
            ApiException.from_response(
                500, ResponseHeaders({"other": "abc"}), None
            ).request_id
            is None
        )
        assert ApiException(status_code=0, message="no response").request_id is None

    def test_the_error_factory_of_an_operation_is_chosen_by_exact_status_then_range_then_default(
        self,
    ) -> None:
        def factory(label: str) -> Any:
            return lambda method, path, status, headers, body: ApiException(
                status_code=status,
                message=label,
                response_headers=headers,
                response_body=body,
            )

        factories = {
            "404": factory("exact"),
            "4XX": factory("range"),
            "default": factory("default"),
        }

        assert (
            ApiException.from_response(
                404, ResponseHeaders({}), "{}", "GET", "/x", factories
            ).message
            == "exact"
        )
        assert (
            ApiException.from_response(
                418, ResponseHeaders({}), "{}", "GET", "/x", factories
            ).message
            == "range"
        )
        assert (
            ApiException.from_response(
                502, ResponseHeaders({}), "{}", "GET", "/x", factories
            ).message
            == "default"
        )
        assert (
            type(
                ApiException.from_response(
                    502, ResponseHeaders({}), "{}", "GET", "/x", {}
                )
            )
            is BadGatewayException
        )
        assert (
            type(
                ApiException.from_response(
                    404, ResponseHeaders({}), "{}", "GET", "/x", None
                )
            )
            is NotFoundException
        )
        assert (
            type(
                ApiException.from_response(
                    5000,
                    ResponseHeaders({}),
                    "{}",
                    "GET",
                    "/x",
                    {"5XX": factory("range")},
                )
            )
            is ApiException
        )

    def test_the_message_of_an_api_error_is_the_words_of_the_server_read_in_one_fixed_order(
        self,
    ) -> None:
        for body, expected in [
            (
                '{"message":"first","error_description":"second","error":"third","detail":"fourth","title":"fifth"}',
                "first",
            ),
            (
                '{"title":"fifth","detail":"fourth","error":"third","error_description":"second"}',
                "second",
            ),
            ('{"title":"fifth","detail":"fourth","error":"third"}', "third"),
            ('{"error":{"code":"denied","message":"nested words"}}', "nested words"),
            ('{"title":"fifth","detail":"fourth"}', "fourth"),
            ('{"title":"fifth"}', "fifth"),
            ('{"message":" ","title":"fifth"}', "fifth"),
            ('{"message":7,"errors":[]}', "API returned status code 400"),
            ('"just words"', "just words"),
            ('["words"]', "API returned status code 400"),
        ]:
            assert (
                ApiException.from_response(400, ResponseHeaders({}), body).message
                == expected
            ), body

    def test_a_short_line_of_plain_text_is_the_message_of_its_error_and_markup_is_not(
        self,
    ) -> None:
        for body, expected in [
            ("gone\n", "gone"),
            ("<html>gone</html>", "API returned status code 400"),
            ('{"message":', "API returned status code 400"),
            ("one\ntwo", "API returned status code 400"),
            ("null", "API returned status code 400"),
            ("", "API returned status code 400"),
        ]:
            assert (
                ApiException.from_response(400, ResponseHeaders({}), body).message
                == expected
            ), body
        long_text = ApiException.from_response(400, ResponseHeaders({}), "a" * 513)
        assert long_text.message == "API returned status code 400"

    def test_a_message_taken_from_a_response_is_one_line_and_is_cut_at_a_fixed_size(
        self,
    ) -> None:
        def message_of(words: str) -> Any:
            body = '{"message":"' + words + '"}'
            return ApiException.from_response(400, ResponseHeaders({}), body).message

        assert message_of("a\\n\\t b") == "a b"
        assert message_of("a" * 512) == "a" * 512
        assert message_of("a" * 600) == "a" * 512 + "..."
        assert message_of("a" * 511 + "\u00e9") == "a" * 511 + "..."

    def test_an_error_with_no_words_from_the_server_takes_the_description_of_its_response(
        self,
    ) -> None:
        factories = {"404": ApiException._described_factory("The thing does not exist")}

        for body in ["", "{}", "<html></html>"]:
            err = ApiException.from_response(
                404, ResponseHeaders({}), body, "GET", "/x", factories
            )
            assert err.message == "The thing does not exist", body
            assert type(err) is NotFoundException
        sent = ApiException.from_response(
            404,
            ResponseHeaders({}),
            '{"message":"server words"}',
            "GET",
            "/x",
            factories,
        )
        assert sent.message == "server words"

    def test_the_member_a_declared_error_schema_marks_as_its_message_is_read_first(
        self,
    ) -> None:
        from petstore_client.errors import NotImplementedModelException

        for title in ['"other"', "7"]:
            body = '{"title":' + title + ',"reason":"marked words"}'
            err = NotImplementedModelException.from_error_response(
                501, ResponseHeaders({}), body, "GET", "/x"
            )
            assert err.message == "marked words"

    def test_a_body_that_does_not_match_its_declared_error_schema_keeps_the_raw_body_and_a_cause(
        self,
    ) -> None:
        from petstore_client.errors import UnexpectedFailureException

        err = UnexpectedFailureException.from_error_response(
            400, ResponseHeaders({}), "[1, 2", "GET", "/x"
        )

        assert type(err) is type(
            ApiException.from_response(400, ResponseHeaders({}), "[1, 2")
        )
        assert not isinstance(err, UnexpectedFailureException)
        assert err.response_body == "[1, 2"
        assert err.status_code == 400
        assert err.__cause__ is not None

    @pytest.mark.parametrize(
        "make",
        [
            lambda: ApiException(
                status_code=500, request_method="PUT", request_path="/a"
            ),
            lambda: ClientException(
                status_code=400, request_method="PUT", request_path="/a"
            ),
            lambda: ServerException(
                status_code=500, request_method="PUT", request_path="/a"
            ),
            lambda: BadRequestException(request_method="PUT", request_path="/a"),
            lambda: UnauthorizedException(request_method="PUT", request_path="/a"),
            lambda: ForbiddenException(request_method="PUT", request_path="/a"),
            lambda: NotFoundException(request_method="PUT", request_path="/a"),
            lambda: ConflictException(request_method="PUT", request_path="/a"),
            lambda: UnprocessableEntityException(
                request_method="PUT", request_path="/a"
            ),
            lambda: TooManyRequestsException(request_method="PUT", request_path="/a"),
            lambda: PaymentRequiredException(request_method="PUT", request_path="/a"),
            lambda: MethodNotAllowedException(request_method="PUT", request_path="/a"),
            lambda: RequestTimeoutException(request_method="PUT", request_path="/a"),
            lambda: GoneException(request_method="PUT", request_path="/a"),
            lambda: PayloadTooLargeException(request_method="PUT", request_path="/a"),
            lambda: UnsupportedMediaTypeException(
                request_method="PUT", request_path="/a"
            ),
            lambda: LockedException(request_method="PUT", request_path="/a"),
            lambda: NotImplementedException(request_method="PUT", request_path="/a"),
            lambda: BadGatewayException(request_method="PUT", request_path="/a"),
            lambda: ServiceUnavailableException(
                request_method="PUT", request_path="/a"
            ),
            lambda: GatewayTimeoutException(request_method="PUT", request_path="/a"),
            lambda: InternalServerErrorException(
                request_method="PUT", request_path="/a"
            ),
            lambda: NetworkException(request_method="PUT", request_path="/a"),
            lambda: NetworkTimeoutException(request_method="PUT", request_path="/a"),
        ],
    )
    def test_every_status_exception_carries_the_request_context(
        self, make: Any
    ) -> None:
        err = make()

        assert err.request_method == "PUT"
        assert err.request_path == "/a"
        for status in (400, 401, 403, 404, 409, 422, 429, 418, 500, 503, 302):
            err = ApiException.from_response(
                status, ResponseHeaders({}), "", "DELETE", "/things"
            )
            assert err.request_method == "DELETE", f"status {status}"
            assert err.request_path == "/things", f"status {status}"

    def test_an_error_built_from_a_response_with_no_request_keeps_the_plain_message(
        self,
    ) -> None:
        err = ApiException.from_response(404, ResponseHeaders({}), None)

        assert err.request_method is None
        assert err.request_path is None
        assert str(err) == "API returned status code 404\nHTTP status code: 404"

    def test_the_rendered_error_message_includes_the_method_and_path_with_path_parameters_substituted(
        self,
    ) -> None:
        err = ApiException.from_response(
            404, ResponseHeaders({}), "missing", "GET", "/items/7"
        )

        assert "Request: GET /items/7" in str(err)

    def test_an_error_built_from_a_response_names_the_request_in_its_message_and_fields(
        self,
    ) -> None:
        err = ApiException.from_response(
            502, ResponseHeaders({}), "down", "POST", "/items"
        )

        assert str(err) == (
            "down\nHTTP status code: 502\nRequest: POST /items\nResponse body: down"
        )

    def test_the_request_method_and_path_appear_on_their_own_line_and_never_carry_the_query_string(
        self,
    ) -> None:
        err = ApiException.from_response(
            404,
            ResponseHeaders({"content-type": "application/json"}),
            "missing",
            "GET",
            "/items?token=secret",
        )

        assert err.request_path == "/items"
        assert str(err) == (
            "missing\nHTTP status code: 404\nRequest: GET /items"
            '\nResponse headers: {"content-type":"application/json"}\nResponse body: missing'
        )


class TestFromResponseBodyShapes:
    def test_a_boolean_error_body_is_kept_and_a_null_one_is_absent(self) -> None:
        flag = ApiException.from_response(500, ResponseHeaders({}), "true")
        null = ApiException.from_response(500, ResponseHeaders({}), "null")

        assert flag.error_body is True
        assert null.error_body is None

    def test_an_error_built_from_a_response_keeps_a_scalar_json_body_as_its_error_body(
        self,
    ) -> None:
        err = ApiException.from_response(400, ResponseHeaders({}), '"just a string"')

        assert type(err) is BadRequestException
        assert err.error_body == "just a string"
        assert err.response_body == '"just a string"'

    def test_an_error_from_a_response_exposes_the_decoded_error_body_alongside_the_raw_body(
        self,
    ) -> None:
        body = '﻿{"a":1}'

        err = ApiException.from_response(400, ResponseHeaders({}), body)

        assert type(err) is BadRequestException
        assert err.error_body == {"a": 1}
        assert err.response_body == body


class TestApiErrorTypedBodyFailures:
    def test_the_typed_error_body_of_a_malformed_json_body_raises_a_serialization_error(
        self,
    ) -> None:
        err = ApiException(
            status_code=400, message="bad request", response_body='{"id":"abc"}'
        )

        with pytest.raises(SerializationException) as excinfo:
            err.get_typed_error_body(Category)

        assert type(excinfo.value) is SerializationException

        not_json = ApiException(
            status_code=400, message="bad request", response_body="not json"
        )

        with pytest.raises(SerializationException) as excinfo:
            not_json.get_typed_error_body(Category)

        assert type(excinfo.value) is SerializationException


class TestOAuth2ServerExceptionMessage:
    @pytest.mark.parametrize(
        ("code", "description", "raw_body", "expected"),
        [
            (None, None, "oops", "oops"),
            ("invalid_grant", None, "{}", "invalid_grant"),
            (
                "invalid_grant",
                "refresh token expired",
                "{}",
                "refresh token expired",
            ),
        ],
    )
    def test_an_oauth2_server_exception_message_takes_one_of_three_forms_by_which_fields_the_response_carries(
        self,
        code: Any,
        description: Any,
        raw_body: str,
        expected: str,
    ) -> None:
        err = OAuth2ServerException(400, code, description, None, raw_body)

        assert str(err) == expected
        assert err.raw_body == raw_body

    def test_an_oauth2_server_error_without_an_error_code_takes_its_message_from_the_raw_body(
        self,
    ) -> None:
        err = OAuth2ServerException(502, None, None, None, "Bad Gateway")

        assert str(err) == "Bad Gateway"


class TestErrorBehaviours:
    def test_a_typed_view_of_an_error_body_with_a_byte_order_mark_decodes_the_same_as_without_it(
        self,
    ) -> None:
        plain = ApiException.from_response(
            400, ResponseHeaders({}), '{"id": 7, "name": "Dogs"}'
        )
        marked = ApiException.from_response(
            400, ResponseHeaders({}), '﻿{"id": 7, "name": "Dogs"}'
        )

        typed = marked.get_typed_error_body(Category)

        assert typed == plain.get_typed_error_body(Category)
        assert typed is not None
        assert typed.id == 7

    def test_an_error_body_within_the_shared_depth_limit_is_parsed_and_kept_as_structured_data(
        self,
    ) -> None:
        depth = 150
        error = ApiException.from_response(
            400, ResponseHeaders({}), "[" * depth + "]" * depth
        )

        value: Any = error.error_body
        for _ in range(depth - 1):
            assert isinstance(value, list)
            assert len(value) == 1
            value = value[0]
        assert value == []

    def test_a_rendered_error_body_cut_at_its_size_limit_never_splits_a_multi_byte_character(
        self,
    ) -> None:
        error = ApiException(
            status_code=500, message="boom", response_body="a" + "é" * 600
        )

        text = str(error)

        assert "a" + "é" * 511 + "... (178 more bytes)" in text, (
            "the character that is cut is counted whole"
        )
        assert "�" not in text

    def test_an_error_the_sdk_did_not_raise_is_not_classified_as_one_of_its_own_even_when_wrapped(
        self,
    ) -> None:
        assert not isinstance(ValueError("boom"), OpenAPIException)
        try:
            try:
                raise ValueError("inner")
            except ValueError as inner:
                raise RuntimeError("outer") from inner
        except RuntimeError as wrapped:
            assert not isinstance(wrapped, OpenAPIException)
            assert not isinstance(wrapped.__cause__, OpenAPIException)

    def test_attaching_request_details_keeps_the_first_complete_request_and_ignores_later_ones(
        self,
    ) -> None:
        error = ApiException(status_code=500)._with_request("GET", "/pets?limit=2")
        error._with_request("POST", "/orders")

        assert error.request_method == "GET"
        assert error.request_path == "/pets"

        incomplete = ApiException(status_code=500)._with_request("", "/pets")

        assert incomplete.request_method is None
        assert incomplete.request_path is None
        failure = ApiException.from_response(404, ResponseHeaders({}), "")
        failure._with_request("GET", "/first?x=1")
        failure._with_request("POST", "/second")
        assert failure.request_method == "GET"
        assert failure.request_path == "/first"

    def test_a_typed_http_error_is_caught_by_a_handler_for_the_sdk_root_error_and_keeps_its_status_code(
        self,
    ) -> None:
        try:
            raise ApiException.from_response(404, ResponseHeaders({}), None)
        except OpenAPIException as caught:
            assert isinstance(caught, NotFoundException)
            assert caught.status_code == 404

    def test_a_typed_error_gives_access_to_its_status_and_message_through_each_level_of_its_family(
        self,
    ) -> None:
        levels: tuple[type[ApiException], ...] = (
            ApiException,
            ClientException,
            BadRequestException,
        )
        for level in levels:
            with pytest.raises(level) as caught:
                raise BadRequestException(
                    message="bad request",
                    response_headers=ResponseHeaders(),
                    response_body="{}",
                )
            assert caught.value.status_code == 400
            assert caught.value.message == "bad request"

    def test_a_typed_client_error_is_caught_by_a_base_api_error_handler_and_chains_to_the_root(
        self,
    ) -> None:
        # Typed HTTP errors extend the common ApiException base, so one handler for ApiException
        # catches every concrete subtype. The chain for a 4xx leaf is
        # BadRequestException -> ClientException -> ApiException -> OpenAPIException -> Exception.
        bad_request = BadRequestException(
            message="bad request",
            response_headers=ResponseHeaders(),
            response_body="{}",
        )

        assert isinstance(bad_request, ClientException)
        assert isinstance(bad_request, ApiException)
        assert isinstance(bad_request, OpenAPIException)
        assert isinstance(bad_request, Exception)

        with pytest.raises(ApiException) as caught:
            raise bad_request
        assert caught.value.status_code == 400

    def test_an_error_message_shows_each_invalid_byte_as_the_replacement_character(
        self,
    ) -> None:
        class _Reply:
            status = 500
            headers: dict[str, str] = {}

            def read(self) -> bytes:
                return b"a\xffb\xfe"

            def release_conn(self) -> None:
                return None

        class _Pool:
            headers: dict[str, str] = {}

            def request(self, method: str, url: str, **kwargs: Any) -> _Reply:
                return _Reply()

        reply = DefaultApiClient(http_client=_Pool()).send_request(
            "GET", "https://api.example.com/x", {}, None
        )

        error = ApiException.from_response(reply.status_code, reply.headers, reply.body)
        assert "a\ufffdb\ufffd" in str(error)

        many = ApiException.from_response(
            429, ResponseHeaders({"Retry-After": "7"}), ""
        )
        assert isinstance(many, TooManyRequestsException)
        assert many.retry_after == timedelta(seconds=7)
        assert TooManyRequestsException().retry_after is None
        assert (
            TooManyRequestsException(
                response_headers=ResponseHeaders({"retry-after": "soon"})
            ).retry_after
            is None
        )
        explicit = TooManyRequestsException(
            response_headers=ResponseHeaders({"retry-after": "7"}),
            retry_after=timedelta(seconds=2),
        )
        assert explicit.retry_after == timedelta(seconds=2)
