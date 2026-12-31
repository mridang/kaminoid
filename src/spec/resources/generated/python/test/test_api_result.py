from typing import Any, cast
import pytest

from petstore_client.api_http_response import ResponseHeaders
from petstore_client.api_result import ApiResult
from petstore_client.models.category import Category


class TestApiResult:
    @pytest.mark.bhv("results003")
    def test_exposes_status_code_data_raw_body_and_headers(self) -> None:
        result = ApiResult(
            status_code=200,
            data={"id": 1},
            raw_body='{"id": 1}',
            headers=ResponseHeaders({"Content-Type": "application/json"}),
        )

        assert result.status_code == 200
        assert result.data == {"id": 1}
        assert result.raw_body == '{"id": 1}'
        assert result.headers.get("Content-Type") == "application/json"

    @pytest.mark.bhv("results004")
    def test_an_api_result_exposes_the_deserialized_data(self) -> None:
        result = ApiResult(
            status_code=200, data={"id": 2}, raw_body="", headers=ResponseHeaders()
        )

        assert result.data == {"id": 2}

    def test_an_api_result_exposes_the_deserialized_model_as_its_data(self) -> None:
        category = Category(id=7, name="rex")

        result = ApiResult(
            status_code=201,
            data=category,
            raw_body="",
            headers=ResponseHeaders({"Location": "/resources/7"}),
        )

        assert result.status_code == 201
        assert result.data is category
        assert result.data.id == 7
        assert result.data.name == "rex"
        assert result.headers.get("Location") == "/resources/7"

    @pytest.mark.bhv("results001")
    def test_an_api_result_allows_null_data_for_an_empty_response(self) -> None:
        # A 204 No Content carries no deserialized payload, but raw_body is
        # always populated (an empty string when the server sent no body).
        result: ApiResult[None] = ApiResult(
            status_code=204, data=None, raw_body="", headers=ResponseHeaders()
        )

        assert result.status_code == 204
        assert result.data is None
        assert result.raw_body == ""
        assert len(result.headers) == 0

    @pytest.mark.bhv("results002")
    def test_an_api_result_exposes_the_response_headers_it_was_built_with(self) -> None:
        result: ApiResult[None] = ApiResult(
            status_code=200,
            data=None,
            raw_body="",
            headers=ResponseHeaders([("Content-Type", "application/json")]),
        )

        assert result.headers.get("content-type") == "application/json"
        with pytest.raises(TypeError):
            cast(Any, result.headers)["X-New"] = "1"

    def test_building_a_result_leaves_the_callers_own_header_map_unchanged(
        self,
    ) -> None:
        headers = {"Content-Type": "application/json"}

        result: ApiResult[None] = ApiResult(
            status_code=200, data=None, raw_body="", headers=ResponseHeaders(headers)
        )
        headers["X-Later"] = "1"

        assert headers == {"Content-Type": "application/json", "X-Later": "1"}
        assert result.headers is not headers
        assert list(result.headers) == ["content-type"]

    @pytest.mark.bhv("merged108")
    def test_an_api_result_cannot_be_changed_after_it_is_built(self) -> None:
        # ApiResult is an immutable @dataclass(frozen=True); attribute
        # assignment must raise.
        result: ApiResult[None] = ApiResult(
            status_code=200, data=None, raw_body="", headers=ResponseHeaders()
        )

        with pytest.raises(Exception):
            cast(Any, result).status_code = 500


class TestApiResultHeadersAreReadOnly:
    @pytest.mark.bhv("results006")
    def test_the_headers_of_an_api_result_are_a_read_only_copy_taken_when_the_result_is_built(
        self,
    ) -> None:
        result: ApiResult[None] = ApiResult(
            status_code=200,
            data=None,
            raw_body="",
            headers=ResponseHeaders([("Content-Type", "application/json")]),
        )

        with pytest.raises(TypeError):
            cast(Any, result.headers)["X-Other"] = "x"


class TestSharedResponseHeaderLookup:
    @pytest.mark.bhv("merged320")
    def test_the_response_headers_give_the_first_value_of_a_header_whatever_the_letter_case_of_its_name(
        self,
    ) -> None:
        headers = ResponseHeaders([("X-Trace", "first"), ("x-trace", "second")])
        assert headers.get("X-Trace") == "first"
        assert headers.get("x-trace") == "first"
        assert headers.get("X-TRACE") == "first"
        assert headers.get("X-Trace") != "second"

    @pytest.mark.bhv("merged321")
    def test_the_response_headers_list_their_names_in_lower_case_in_the_order_they_arrived(
        self,
    ) -> None:
        headers = ResponseHeaders(
            [("Content-Type", "application/json"), ("X-B", "1"), ("X-A", "2")]
        )
        assert list(headers) == ["content-type", "x-b", "x-a"]

    @pytest.mark.bhv("merged287")
    def test_the_header_collection_matches_names_without_regard_to_letter_case(
        self,
    ) -> None:
        headers = ResponseHeaders(
            [
                ("Content-Type", "application/json"),
                ("Set-Cookie", "a=1"),
                ("Set-Cookie", "b=2"),
            ]
        )
        assert "CONTENT-TYPE" in headers
        assert "content-type" in headers
        assert headers.get("set-COOKIE") == "a=1"
        assert headers.get_all("SET-cookie") == ("a=1", "b=2")
        assert "X-Missing" not in headers
        assert headers.get_all("x-missing") == ()

    def test_a_result_built_without_headers_has_an_empty_header_collection(
        self,
    ) -> None:
        result: ApiResult[None] = ApiResult(
            status_code=200, data=None, raw_body="", headers=ResponseHeaders()
        )

        assert len(result.headers) == 0
        assert not result.headers

    @pytest.mark.bhv("merged322")
    def test_the_response_headers_say_whether_they_are_empty(self) -> None:
        assert not ResponseHeaders()
        assert not ResponseHeaders({})
        assert bool(ResponseHeaders([("Content-Type", "application/json")]))
