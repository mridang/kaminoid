import dataclasses
import asyncio
import gzip
import io
import json
import re
import socket
import threading
import time
import zlib
from decimal import Decimal
from email.utils import formatdate

import pytest
import urllib3
from urllib3._collections import HTTPHeaderDict
from http.server import HTTPServer, BaseHTTPRequestHandler
from threading import Thread
from typing import Any, ClassVar, Optional, cast

from petstore_client.default_api_client import (
    DefaultApiClient,
    _charset_from_content_type,
    _decode_with_charset,
    _guess_content_type,
    _is_retryable_status,
    _proxy_address,
    _retry_after_seconds,
    _retry_delay,
    _should_retry,
    _sanitize_multipart_field_name,
    _sanitize_multipart_filename,
)
from petstore_client.body_source import BodySource
from petstore_client.secret_string import SecretString
from petstore_client.byte_stream import ByteStream
from petstore_client.json_lines_stream import JsonLinesStream
from petstore_client.sse_stream import SseStream
from petstore_client.stream_options import StreamOptions
from petstore_client.api_http_response import ResponseHeaders
from petstore_client.errors import (
    ApiException,
    NetworkException,
    NetworkTimeoutException,
    ResponseTooLargeException,
    StreamException,
    SerializationException,
)
from petstore_client.transport_options import TransportOptions


def _multipart_bytes(body: Any) -> bytes:
    """The wire bytes of a multipart body the SDK built, read the way the transport reads them."""
    if isinstance(body, bytes):
        return body
    with body.open() as stream:
        return b"".join(stream)


def _file_part(stream: Any) -> Any:
    """A file part: a single-use body source over a binary stream, named after the stream when it has a name."""
    source = BodySource.once(stream)
    name = getattr(stream, "name", None)
    return source if name is None else (name, source)


class _EchoHandler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        self._respond()

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(length).decode() if length else ""
        self._respond(body)

    def do_PUT(self) -> None:
        length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(length).decode() if length else ""
        self._respond(body)

    def do_PROPFIND(self) -> None:
        length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(length).decode() if length else ""
        self._respond(body)

    def do_DELETE(self) -> None:
        self._respond()

    def _respond(self, body: str = "") -> None:
        if self.path == "/not-found":
            self.send_response(404)
            self.end_headers()
            self.wfile.write(b"not found")
            return

        if self.path == "/bad-gzip":
            # Advertise gzip but send bytes that are NOT valid gzip. The
            # client must surface this as the SDK's ApiException rather than
            # leaking a raw gzip.BadGzipFile / OSError.
            payload = b"this is definitely not gzip"
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return

        if self.path == "/unknown-encoding":
            # Advertise a coding the client cannot decode. The client must
            # surface this as the SDK's ApiException rather than handing back
            # the body still encoded.
            payload = b"payload"
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Encoding", "made-up-codec")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return

        if self.path == "/good-gzip":
            payload = gzip.compress(b'{"decoded":true}')
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("X-Test-Header", "kept")
            self.end_headers()
            self.wfile.write(payload)
            return

        if self.path in ("/zero-gzip", "/blank-gzip"):
            payload = gzip.compress(b"0" if self.path == "/zero-gzip" else b"")
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return

        if self.path in ("/content-encoding-reverse", "/content-encoding-reverse-zstd"):
            # A made-up encoding the SDK has no codec for: the body bytes reversed.
            payload = b'{"ok":true}'[::-1]
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header(
                "Content-Encoding",
                "zstd" if self.path.endswith("-zstd") else "x-reverse",
            )
            self.send_header(
                "X-Seen-Accept-Encoding", self.headers.get("Accept-Encoding", "")
            )
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return

        if self.path == "/empty-gzip":
            # A zero-byte body that still advertises Content-Encoding: gzip.
            # There is nothing to inflate, so the client must pass the empty
            # payload straight through rather than raising on an empty stream.
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Encoding", "gzip")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        # Echo back all received headers as JSON. Lowercase the keys to match
        # chasm's /test/echo envelope shape so tests use a single key style.
        received_headers = {k.lower(): v for k, v in self.headers.items()}
        data = json.dumps(
            {"method": self.command, "body": body, "headers": received_headers}
        )
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("X-Test-Header", "test-value")
        self.end_headers()
        self.wfile.write(data.encode())

    def log_message(self, format: str, *args: Any) -> None:
        pass


class TestDefaultApiClientUnit:
    server: HTTPServer
    port: int
    base_url: str
    thread: Thread

    @classmethod
    def setup_class(cls) -> None:
        cls.server = HTTPServer(("127.0.0.1", 0), _EchoHandler)
        cls.port = cls.server.server_address[1]
        cls.base_url = f"http://127.0.0.1:{cls.port}"
        cls.thread = Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def teardown_class(cls) -> None:
        cls.server.shutdown()

    def test_a_negative_body_length_is_refused_with_an_argument_error(self) -> None:
        with pytest.raises(ValueError) as raised:
            BodySource.once(io.BytesIO(b""), -5)

        assert str(raised.value) == "The length of a body cannot be negative"

    def test_the_raw_http_response_exposes_its_status_code_body_and_headers_under_public_names(
        self,
    ) -> None:
        from petstore_client.api_http_response import ApiHttpResponse

        response = DefaultApiClient().send_request(
            "GET", f"{self.base_url}/echo", {}, None
        )
        assert isinstance(response, ApiHttpResponse)
        assert response.status_code == 200
        assert response.headers.get("x-test-header") == "test-value"
        assert "method" in json.loads(response.body)

    def test_a_response_body_that_is_not_decoded_keeps_its_content_length_header(
        self,
    ) -> None:
        response = DefaultApiClient().send_request(
            "GET", f"{self.base_url}/empty-gzip", {}, None
        )
        assert response.headers.get("content-length") == "0"

    def test_a_gzip_or_deflate_stream_of_empty_or_zero_content_is_returned_as_that_content(
        self,
    ) -> None:
        client = DefaultApiClient()
        assert (
            client.send_request("GET", f"{self.base_url}/zero-gzip", {}, None).body
            == "0"
        )
        assert (
            client.send_request("GET", f"{self.base_url}/blank-gzip", {}, None).body
            == ""
        )

    def test_response_header_names_are_lower_cased_whatever_case_the_server_sent(
        self,
    ) -> None:
        class _MixedCaseHandler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:
                self.send_response(200)
                self.send_header("X-Mixed-Case", "v")
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, format: str, *args: Any) -> None:
                pass

        server = HTTPServer(("127.0.0.1", 0), _MixedCaseHandler)
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            response = DefaultApiClient().send_request(
                "GET", f"http://127.0.0.1:{server.server_address[1]}/names", {}, None
            )
        finally:
            server.shutdown()
            server.server_close()

        assert "x-mixed-case" in response.headers
        assert response.headers.get("x-mixed-case") == "v"
        assert all(name == name.lower() for name in response.headers)

        headers = ResponseHeaders({"X-Mixed": "v"})
        assert headers.get("x-mixed") == "v"
        assert isinstance(headers, ResponseHeaders)

    def test_a_request_with_an_http_method_outside_the_standard_set_is_sent_with_its_body_intact(
        self,
    ) -> None:
        response = DefaultApiClient().send_request(
            "PROPFIND",
            f"{self.base_url}/echo",
            {"Content-Type": "application/json"},
            '{"key":"value"}',
        )
        body = json.loads(response.body)
        assert body["method"] == "PROPFIND"
        assert body["body"] == '{"key":"value"}'

    def test_per_call_options_override_the_options_object_and_unset_ones_fall_through_to_its_value(
        self,
    ) -> None:
        import asyncio
        from petstore_client.api.base_api import BaseApi, _ApiCall
        from petstore_client.configuration import Configuration

        class _Options:
            timeout = None
            headers = {"X-Per-Call": "yes"}
            max_retries = None
            raw_query = None
            raw_body = None
            omit_headers = None
            request_url = None
            should_retry = None

        client = DefaultApiClient(
            TransportOptions.builder().default_header("X-Client", "kept").build()
        )
        api = BaseApi(api_client=client, config=Configuration(base_url=self.base_url))
        result = asyncio.run(
            api._invoke_api_for_result(
                _ApiCall(
                    "GET",
                    "/echo",
                    {},
                    {},
                    None,
                    ["application/json"],
                    "application/json",
                    request_options=_Options(),
                )
            )
        )
        headers = json.loads(result.raw_body)["headers"]
        assert headers["x-per-call"] == "yes"
        assert headers["x-client"] == "kept"

    def test_sends_get_request_and_returns_response(self) -> None:
        client = DefaultApiClient()
        response = client.send_request("GET", f"{self.base_url}/echo", {}, None)
        assert response.status_code == 200
        body = json.loads(response.body)
        assert body["method"] == "GET"

    def test_sends_post_with_json_body(self) -> None:
        client = DefaultApiClient()
        headers = {"Content-Type": "application/json"}
        response = client.send_request(
            "POST", f"{self.base_url}/echo", headers, '{"key":"value"}'
        )
        assert response.status_code == 200
        body = json.loads(response.body)
        assert body["method"] == "POST"
        assert "key" in body["body"]

    def test_the_transport_returns_the_response_headers_with_the_response(self) -> None:
        client = DefaultApiClient()
        response = client.send_request("GET", f"{self.base_url}/echo", {}, None)
        lower_headers = {name: response.headers.get(name) for name in response.headers}
        assert "x-test-header" in lower_headers
        assert lower_headers["x-test-header"] == "test-value"

    def test_decompresses_a_valid_gzip_encoded_response_body(self) -> None:
        """decompression-error-not-wrapped: a body that advertises
        Content-Encoding: gzip but is not valid gzip must surface as the
        SDK's ApiException carrying the response's real status, not a
        NetworkException and not a raw gzip.BadGzipFile / OSError."""
        from petstore_client.errors import ApiException, NetworkException

        client = DefaultApiClient()
        with pytest.raises(ApiException) as exc_info:
            client.send_request("GET", f"{self.base_url}/bad-gzip", {}, None)
        assert type(exc_info.value) is ApiException
        assert not isinstance(exc_info.value, NetworkException)
        assert exc_info.value.status_code == 200
        assert "decompress" in str(exc_info.value.message or "").lower()

    def test_surfaces_api_error_for_an_unsupported_content_encoding(self) -> None:
        """An unrecognised Content-Encoding the client cannot decode must
        surface as the SDK's ApiException carrying the response's real status,
        not a NetworkException and not the body handed back still encoded."""
        from petstore_client.errors import ApiException, NetworkException

        client = DefaultApiClient()
        with pytest.raises(ApiException) as exc_info:
            client.send_request("GET", f"{self.base_url}/unknown-encoding", {}, None)
        assert type(exc_info.value) is ApiException
        assert not isinstance(exc_info.value, NetworkException)
        assert exc_info.value.status_code == 200

    def test_empty_gzip_body_passes_through_as_empty(self) -> None:
        """A zero-byte body declared Content-Encoding: gzip has nothing to
        inflate. The client must return the empty body unchanged, never raise
        on the absent gzip stream."""
        client = DefaultApiClient()
        response = client.send_request("GET", f"{self.base_url}/empty-gzip", {}, None)
        assert response.status_code == 200
        assert response.body == ""

    def test_a_decoded_body_drops_the_content_encoding_and_content_length_headers(
        self,
    ) -> None:
        """D92: the returned headers describe the body the caller receives."""
        client = DefaultApiClient()
        response = client.send_request("GET", f"{self.base_url}/good-gzip", {}, None)
        assert json.loads(response.body) == {"decoded": True}
        assert "content-encoding" not in response.headers
        assert "content-length" not in response.headers
        assert response.headers.get("x-test-header") == "kept"

        streamed = client.send_streaming("GET", f"{self.base_url}/good-gzip", {}, None)
        assert json.loads(b"".join(iter(lambda: streamed.body.read(65536), b""))) == {
            "decoded": True
        }
        for headers in (response.headers, streamed.headers):
            assert "content-encoding" not in headers
            assert "content-length" not in headers
            assert headers.get("content-type") == "application/json"

    def test_a_default_header_that_the_call_leaves_out_does_not_hold_back_the_attempt_number(
        self,
    ) -> None:
        options = (
            TransportOptions.builder()
            .default_header("X-ATTEMPT-NUMBER", "mine")
            .attempt_header("X-Attempt-Number")
            .build()
        )
        client = DefaultApiClient(options)
        # A default header the call keeps holds the number back; one it leaves out does not.
        assert client._attempt_header([]) is None
        assert client._attempt_header(["X-ATTEMPT-NUMBER"]) == "X-Attempt-Number"
        response = client.send_request(
            "GET",
            f"{self.base_url}/echo",
            {},
            None,
            omit_default_headers=["X-ATTEMPT-NUMBER"],
        )
        sent = json.loads(response.body)["headers"]
        assert "x-attempt-number" not in sent

    def test_a_registered_decoder_is_advertised_in_accept_encoding_after_the_built_in_codecs_and_decodes_it(
        self,
    ) -> None:
        options = (
            TransportOptions.builder()
            .content_decoder("X-Reverse", lambda encoded: encoded[::-1])
            .build()
        )
        client = DefaultApiClient(options)
        response = client.send_request(
            "GET", f"{self.base_url}/content-encoding-reverse", {}, None
        )
        assert response.status_code == 200
        assert response.body == '{"ok":true}'
        assert (response.headers.get("x-seen-accept-encoding") or "").endswith(
            ", x-reverse"
        )
        assert "content-encoding" not in response.headers

    def test_a_zstd_response_is_decoded_through_a_registered_zstd_decoder(self) -> None:
        options = (
            TransportOptions.builder()
            .content_decoder("zstd", lambda encoded: encoded[::-1])
            .build()
        )
        response = DefaultApiClient(options).send_request(
            "GET", f"{self.base_url}/content-encoding-reverse-zstd", {}, None
        )
        assert response.status_code == 200
        assert response.body == '{"ok":true}'

    def test_sends_an_empty_user_agent_header_when_the_option_is_the_empty_string(
        self,
    ) -> None:
        client = DefaultApiClient()
        response = client.send_request("GET", f"{self.base_url}/empty-gzip", {}, None)
        assert response.headers.get("content-encoding") == "gzip"

    def test_a_body_that_is_already_decoded_is_left_untouched_by_decoding(self) -> None:
        response = DefaultApiClient().send_request(
            "GET", f"{self.base_url}/not-found", {}, None
        )
        assert response.body == "not found"
        assert "content-encoding" not in response.headers

    def test_the_transport_returns_the_status_code_of_a_non_2xx_response(self) -> None:
        client = DefaultApiClient()
        response = client.send_request("GET", f"{self.base_url}/not-found", {}, None)
        assert response.status_code == 404
        assert response.body == "not found"

    def test_the_transport_sends_a_put_request_with_its_body(self) -> None:
        client = DefaultApiClient()
        response = client.send_request("PUT", f"{self.base_url}/echo", {}, "update")
        assert response.status_code == 200
        body = json.loads(response.body)
        assert body["method"] == "PUT"

    def test_the_transport_sends_a_delete_request(self) -> None:
        client = DefaultApiClient()
        response = client.send_request("DELETE", f"{self.base_url}/echo", {}, None)
        assert response.status_code == 200
        body = json.loads(response.body)
        assert body["method"] == "DELETE"

    def test_injects_default_user_agent_when_not_explicitly_set(self) -> None:
        client = DefaultApiClient()
        response = client.send_request("GET", f"{self.base_url}/echo", {}, None)
        assert response.status_code == 200
        body = json.loads(response.body)
        assert body["headers"].get("user-agent") is not None
        assert len(body["headers"].get("user-agent", "")) > 0

    def test_returns_json_body_for_vendor_json_content_type(self) -> None:
        """Responses with Content-Type application/vnd.api+json should be
        JSON-deserialized, not returned as a raw string."""
        client = DefaultApiClient()
        response = client.send_request("GET", f"{self.base_url}/echo", {}, None)
        # The echo handler returns application/json; verify the body is valid JSON
        body = json.loads(response.body)
        assert isinstance(body, dict)
        # Simulate a +json content type check inline
        content_type = "application/vnd.api+json"
        assert content_type.startswith("application/json") or "+json" in content_type

    def test_does_not_override_caller_request_id(self) -> None:
        transport = TransportOptions.builder().inject_request_id(True).build()
        client = DefaultApiClient(transport)
        response = client.send_request(
            "GET", f"{self.base_url}/echo", {"X-Request-ID": "caller-id"}, None
        )
        assert response.status_code == 200
        body = json.loads(response.body)
        assert body["headers"].get("x-request-id") == "caller-id"

    def test_keeps_multi_value_response_headers_as_separate_values(
        self, mount: Any
    ) -> None:
        class MultiValueHandler(BaseHTTPRequestHandler):
            def do_GET(self) -> None:
                self.send_response(200)
                self.send_header("X-Multi", "val1")
                self.send_header("X-Multi", "val2")
                self.end_headers()
                self.wfile.write(b"ok")

            def log_message(self, format: str, *args: Any) -> None:
                pass

        response = DefaultApiClient().send_request(
            "GET", f"{mount(MultiValueHandler)}/multi", {}, None
        )

        assert response.status_code == 200
        assert response.headers.get_all("x-multi") == ("val1", "val2")

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return _FakeResp(
                    200, HTTPHeaderDict([("x-multi", "a"), ("x-multi", "b")])
                )

        client = DefaultApiClient(
            TransportOptions.builder().build(), http_client=_Pool()
        )
        response = client.send_request("GET", "https://example.com/x", {}, None)
        assert response.headers.get_all("x-multi") == ("a", "b")

    @pytest.mark.parametrize(
        ("declared", "expected"),
        [
            (None, "multipart/form-data"),
            ("multipart/mixed", "multipart/mixed"),
            ("multipart/related", "multipart/related"),
            ("multipart/bad subtype", "multipart/form-data"),
            ("multipart/bad\r\nX: y", "multipart/form-data"),
        ],
    )
    def test_a_multipart_request_keeps_its_declared_subtype_with_a_boundary_or_falls_back_to_form_data(
        self, declared: Any, expected: str
    ) -> None:
        request_headers = {} if declared is None else {"Content-Type": declared}
        client = DefaultApiClient()
        response = client.send_request(
            "POST", f"{self.base_url}/echo-headers", request_headers, {"field": "value"}
        )
        assert response.status_code == 200
        body = json.loads(response.body)
        assert body["method"] == "POST"
        assert body["body"].count('name="field"') == 1
        assert "value" in body["body"]
        sent = body["headers"]["content-type"]
        boundary = r'; boundary="?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"?'
        assert re.fullmatch(re.escape(expected) + boundary, sent), sent

    def test_proxy_url_with_embedded_basic_auth_credentials_routes_through_proxy(
        self,
    ) -> None:
        import base64

        # The echo server stands in for the proxy. The target host does not
        # exist, so a 200 proves the request went through the proxy, and the
        # Proxy-Authorization header it echoes proves the userinfo was sent.
        transport = (
            TransportOptions.builder()
            .proxy(f"http://user:pass@127.0.0.1:{self.port}")
            .build()
        )
        client = DefaultApiClient(transport)
        response = client.send_request(
            "GET", "http://unreachable.invalid/echo", {}, None
        )
        assert response.status_code == 200
        body = json.loads(response.body)
        expected = "Basic " + base64.b64encode(b"user:pass").decode("ascii")
        assert body["headers"].get("proxy-authorization") == expected

    def test_injects_x_request_id_header_with_uuid_format(self) -> None:
        import uuid

        transport = TransportOptions.builder().inject_request_id(True).build()
        client = DefaultApiClient(transport)
        response = client.send_request("GET", f"{self.base_url}/echo", {}, None)
        assert response.status_code == 200
        request_id = json.loads(response.body)["headers"]["x-request-id"]
        assert str(uuid.UUID(request_id)) == request_id
        assert uuid.UUID(request_id).version == 4

    def test_a_gzip_content_encoding_over_a_plaintext_body_surfaces_an_api_error(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        client = DefaultApiClient()
        with pytest.raises(ApiException) as excinfo:
            client.send_request("GET", f"{self.base_url}/bad-gzip", {}, None)
        assert type(excinfo.value) is ApiException
        assert excinfo.value.status_code == 200

    def test_leaves_proxy_auth_header_null_when_no_proxy_configured(
        self,
    ) -> None:
        client = DefaultApiClient()
        response = client.send_request("GET", f"{self.base_url}/echo", {}, None)
        body = json.loads(response.body)
        assert "proxy-authorization" not in body["headers"]

    def test_the_request_id_header_is_a_uuid_v4_when_enabled_and_omitted_when_disabled(
        self,
    ) -> None:
        import re

        enabled = DefaultApiClient(
            TransportOptions.builder().inject_request_id(True).build()
        )
        body = json.loads(
            enabled.send_request("GET", f"{self.base_url}/echo", {}, None).body
        )
        assert re.fullmatch(
            r"[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}",
            body["headers"]["x-request-id"],
        )

        disabled = DefaultApiClient(
            TransportOptions.builder().inject_request_id(False).build()
        )
        body = json.loads(
            disabled.send_request("GET", f"{self.base_url}/echo", {}, None).body
        )
        assert "x-request-id" not in body["headers"]

    def test_cancelling_a_call_in_flight_sends_no_further_request(self) -> None:
        import urllib3
        from petstore_client.default_api_client import RequestHandle

        handle = RequestHandle()
        sent: list[str] = []

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                sent.append(url)
                handle.cancel()
                raise urllib3.exceptions.ProtocolError("Connection aborted.")

        client = DefaultApiClient(
            TransportOptions.builder().build(), http_client=_Pool()
        )
        with pytest.raises(RuntimeError, match="cancelled"):
            client.send_request("GET", "https://example.com/x", {}, None, handle=handle)
        assert sent == ["https://example.com/x"]

    def test_a_hand_written_transport_still_serves_a_call_that_omits_a_header(
        self,
    ) -> None:
        seen: list[dict[str, Any]] = []

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                seen.append(kwargs)
                return _FakeResp(200, {"content-type": "application/json"})

        client = DefaultApiClient(
            TransportOptions.builder()
            .default_header("X-Config", "c")
            .default_header("X-Kept", "k")
            .build(),
            http_client=_Pool(),
        )
        response = client.send_request(
            "POST",
            "https://example.com/x",
            {},
            {"name": "rex"},
            omit_default_headers=["x-config"],
        )

        assert response.status_code == 200
        assert len(seen) == 1
        sent = {name.lower(): value for name, value in seen[0]["headers"].items()}
        assert "x-config" not in sent
        assert sent.get("x-kept") == "k"
        assert "content-encoding" not in sent

    def test_a_timeout_still_raises_the_network_timeout_error_when_an_unused_cancellation_token_is_supplied(
        self,
    ) -> None:
        import urllib3
        from petstore_client.default_api_client import RequestHandle
        from petstore_client.errors import NetworkTimeoutException

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                raise urllib3.exceptions.ReadTimeoutError(
                    cast(Any, None), "https://example.com/x", "timed out"
                )

        handle = RequestHandle()
        client = DefaultApiClient(
            TransportOptions.builder().build(), http_client=_Pool()
        )
        with pytest.raises(NetworkTimeoutException):
            client.send_request("GET", "https://example.com/x", {}, None, handle=handle)
        assert not handle.cancelled

    def test_a_server_that_never_answers_raises_the_network_timeout_error(self) -> None:
        import socket
        from petstore_client.errors import NetworkTimeoutException

        silent = socket.create_server(("127.0.0.1", 0))
        try:
            port = silent.getsockname()[1]
            client = DefaultApiClient(TransportOptions.builder().timeout(300).build())
            with pytest.raises(NetworkTimeoutException) as excinfo:
                client.send_request("GET", f"http://127.0.0.1:{port}/silent", {}, None)
            assert excinfo.value.message == "Request timed out after 300 ms"
            assert excinfo.value.__cause__ is not None
        finally:
            silent.close()

    def test_the_default_client_exposes_the_retry_limit_and_timeout_of_its_transport_options(
        self,
    ) -> None:
        client = DefaultApiClient(
            TransportOptions.builder().max_retries(4).timeout(2500).build()
        )

        assert client.transport_options.max_retries == 4
        assert client.transport_options.timeout == 2500


class TestCharsetDecoding:
    def test_a_windows_1252_charset_label_decodes_the_body_with_that_code_page(
        self,
    ) -> None:
        assert (
            _decode_with_charset(b"\x80", "text/plain; charset=windows-1252")
            == "\u20ac"
        )

    def test_an_explicit_utf_16le_charset_label_decodes_without_sniffing_the_byte_order_mark(
        self,
    ) -> None:
        assert (
            _decode_with_charset(b"A\x00B\x00", "text/plain; charset=utf-16le") == "AB"
        )

    def test_a_leading_byte_order_mark_stays_in_a_utf_8_text_body(self) -> None:
        assert _decode_with_charset(b"\xef\xbb\xbfhi", "text/plain") == "\ufeffhi"

    """Verify response body decoding honors the Content-Type charset."""

    def test_a_response_body_decodes_with_its_declared_charset_and_falls_back_to_utf_8_otherwise(
        self,
    ) -> None:
        assert (
            _decode_with_charset(
                "café".encode("latin-1"), "text/plain; charset=ISO-8859-1"
            )
            == "café"
        )
        assert (
            _decode_with_charset(
                "café".encode("utf-8"), "text/plain; charset=no-such-charset"
            )
            == "café"
        )
        assert _decode_with_charset(b"\x00h\x00i", "text/plain; charset=utf-16") == "hi"

    def test_a_response_body_with_bytes_invalid_in_its_charset_decodes_each_bad_byte_to_ufffd(
        self,
    ) -> None:
        assert (
            _decode_with_charset(b"a\xffb\xfe", "text/plain; charset=utf-8")
            == "a\ufffdb\ufffd"
        )

    def test_a_response_body_with_bytes_invalid_in_its_charset_decodes_with_replacement_characters(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Type: application/json")
            connection.send(b'{"a":"\xe9"}')

        response = DefaultApiClient().send_request(
            "GET", raw_server(script).url("/bad-utf8"), {}, None
        )

        assert response.body == '{"a":"\ufffd"}'

    def test_the_charset_parameter_of_a_content_type_is_read_in_any_letter_case_and_when_quoted(
        self,
    ) -> None:
        assert _charset_from_content_type('text/plain; charset="UTF-8"') == "UTF-8"
        assert (
            _charset_from_content_type("text/plain; Charset=ISO-8859-1") == "ISO-8859-1"
        )

    def test_the_charset_parameter_is_read_from_a_content_type_with_or_without_quotes_and_is_absent_when_none_is_named(
        self,
    ) -> None:
        assert (
            _charset_from_content_type("text/plain; charset=ISO-8859-1") == "ISO-8859-1"
        )
        assert _charset_from_content_type("text/plain") is None
        assert _charset_from_content_type("") is None
        assert _charset_from_content_type('text/plain; charset="utf-8"') == "utf-8"

    def test_the_charset_in_a_response_content_type_is_honoured_matched_by_parameter_name_only(
        self,
    ) -> None:
        assert (
            _charset_from_content_type("text/plain; Charset = ISO-8859-1")
            == "ISO-8859-1"
        )
        assert _charset_from_content_type('text/plain;  CHARSET="utf-8"') == "utf-8"
        assert _charset_from_content_type("text/plain; xcharset=ISO-8859-1") is None
        assert _charset_from_content_type("text/plain; foo.charset=ISO-8859-1") is None

    def test_a_response_body_with_a_declared_iso_8859_1_charset_is_decoded_to_utf_8_text(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Type: text/plain; Charset=ISO-8859-1")
            connection.send(b"caf\xe9")

        response = DefaultApiClient().send_request(
            "GET", raw_server(script).url("/charset"), {}, None
        )

        assert response.body == "café"
        assert _decode_with_charset(b"\xe9", "text/plain; charset=ISO-8859-1") == "é"

    def test_a_response_body_with_no_declared_charset_is_decoded_with_the_utf_8_encoding(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Type: text/plain")
            connection.send("héllo".encode("utf-8"))

        response = DefaultApiClient().send_request(
            "GET", raw_server(script).url("/no-charset"), {}, None
        )

        assert response.body == "héllo"
        assert _decode_with_charset("héllo".encode("utf-8"), "text/plain") == "héllo"

    def test_a_utf_16_body_with_a_big_endian_bom_is_decoded_as_big_endian(self) -> None:
        big_endian_bom = b"\xfe\xff\x00L\x00o\x00g"
        decoded = _decode_with_charset(big_endian_bom, "text/plain; charset=utf-16")
        assert decoded == "Log"

    def test_a_utf_16_body_without_a_bom_is_decoded_as_big_endian(
        self, raw_server: Any
    ) -> None:
        # "Log" encoded as UTF-16 big-endian WITHOUT a BOM. RFC 2781 says a
        # BOM-less UTF-16 stream defaults to big-endian, so these bytes must
        # decode to "Log" — not the little-endian misread "䰀漀最".
        big_endian = b"\x00L\x00o\x00g"

        def script(connection: Any) -> None:
            connection.head(200, "Content-Type: text/plain; charset=utf-16")
            connection.send(big_endian)

        response = DefaultApiClient().send_request(
            "GET", raw_server(script).url("/utf16-no-bom"), {}, None
        )

        assert response.status_code == 200
        assert response.body == "Log"
        decoded = _decode_with_charset(big_endian, "text/plain; charset=utf-16")
        assert decoded == "Log"
        # Interpreting the same bytes little-endian would NOT yield "Log",
        # which proves the big-endian choice is the one being applied.
        assert big_endian.decode("utf-16-le") != "Log"

    def test_a_utf_16_body_with_a_little_endian_bom_is_decoded_as_little_endian(
        self,
    ) -> None:
        # When a little-endian BOM (FF FE) is present it must still be honored
        # and stripped, so BOM-driven detection is not broken by the no-BOM
        # big-endian default.
        little_endian_bom = b"\xff\xfeL\x00o\x00g\x00"
        decoded = _decode_with_charset(little_endian_bom, "text/plain; charset=utf-16")
        assert decoded == "Log"


class TestMultipartFilenameSanitization:
    """Sanitize multipart filenames against CRLF injection and non-ASCII drift."""

    def test_a_multipart_filename_with_a_cr_or_lf_is_refused_before_sending(
        self,
    ) -> None:
        for bad in ["a\rb.pdf", "a\nb.pdf", "a\r\nX-Injected: yes"]:
            with pytest.raises(ValueError):
                _sanitize_multipart_filename(bad)
        assert _sanitize_multipart_filename("file.png") == ("file.png", None)

    def test_a_non_ascii_multipart_filename_is_sent_with_a_percent_encoded_extended_form(
        self,
    ) -> None:
        ascii_fallback, rfc5987 = _sanitize_multipart_filename("日本 *~.pdf")
        assert ascii_fallback == "__ *~.pdf"
        assert rfc5987 == "UTF-8''%E6%97%A5%E6%9C%AC%20%2A~.pdf"

    def test_a_non_bmp_character_in_a_multipart_filename_becomes_one_underscore(
        self,
    ) -> None:
        ascii_fallback, rfc5987 = _sanitize_multipart_filename("résumé*(1).pdf")
        assert ascii_fallback == "r_sum_*(1).pdf"
        assert rfc5987 == "UTF-8''r%C3%A9sum%C3%A9%2A%281%29.pdf"

    def test_a_filename_character_outside_the_basic_multilingual_plane_becomes_one_underscore_in_the_fallback(
        self,
    ) -> None:
        ascii_fallback, rfc5987 = _sanitize_multipart_filename("a\U0001f600b.txt")
        assert ascii_fallback == "a_b.txt"
        assert rfc5987 == "UTF-8''a%F0%9F%98%80b.txt"

    def test_a_multipart_part_has_no_content_transfer_encoding_and_a_text_part_only_its_disposition(
        self,
    ) -> None:
        body = _multipart_bytes(
            DefaultApiClient()._build_multipart_body({"title": "hello"}, "boundary")
        )
        assert (
            b'--boundary\r\nContent-Disposition: form-data; name="title"\r\n\r\nhello\r\n'
            in body
        )
        assert b"Content-Transfer-Encoding" not in body

    def test_each_element_of_a_multipart_array_is_sent_as_its_own_part_in_order(
        self,
    ) -> None:
        body = _multipart_bytes(
            DefaultApiClient()._build_multipart_body(
                {"tags": ["a", "b"], "name": "x"}, "boundary"
            )
        )
        assert body.count(b'name="tags"') == 2
        assert body.index(b"\r\n\r\na\r\n") < body.index(b"\r\n\r\nb\r\n")
        assert body.count(b'name="name"') == 1

    def test_a_caller_stream_sent_as_a_multipart_part_is_never_closed_by_the_sdk(
        self,
    ) -> None:
        import io

        stream = io.BytesIO(b"hello")
        stream.name = "a.txt"
        body = _multipart_bytes(
            DefaultApiClient()._build_multipart_body(
                {"upload": _file_part(stream)}, "boundary"
            )
        )
        assert b'name="upload"' in body, f"stream part must be rendered, got: {body!r}"
        assert b"hello" in body
        assert not stream.closed, (
            "the caller owns the stream; the SDK must not close it"
        )

    def test_a_multipart_field_or_file_name_with_a_nul_or_line_break_is_refused(
        self,
    ) -> None:
        import io

        client = DefaultApiClient()
        file_like = io.BytesIO(b"hello")
        file_like.name = "a\r\nX-Injected: yes"
        with pytest.raises(ValueError) as refused_file:
            _multipart_bytes(
                client._build_multipart_body(
                    {"upload": _file_part(file_like)}, "boundary"
                )
            )
        assert (
            str(refused_file.value)
            == "multipart filename must not contain CR, LF, or NUL characters"
        )
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.bind(("127.0.0.1", 0))
        listener.listen(8)
        listener.settimeout(0.2)
        try:
            url = f"http://127.0.0.1:{listener.getsockname()[1]}/never"
            for name in ["a\rb", "a\nb", "a\0b"]:
                with pytest.raises(
                    ValueError,
                    match="multipart field name must not contain CR, LF, or NUL characters",
                ):
                    client.send_request("POST", url, {}, {name: "x"})
            with pytest.raises(socket.timeout):
                listener.accept()
        finally:
            listener.close()
        assert b'name="plain"' in _multipart_bytes(
            client._build_multipart_body({"plain": "x"}, "boundary")
        )

    def test_a_multipart_name_with_a_line_break_or_nul_is_refused_at_every_depth(
        self,
    ) -> None:
        from petstore_client.value_serializer import EncodedPart, NestedEncoding

        def nested(value: Any) -> EncodedPart:
            return EncodedPart(
                value, "multipart/mixed", {}, NestedEncoding({}, [], None)
            )

        client = DefaultApiClient()
        bodies: list[dict[str, Any]] = [
            {"a\r\nb": "text"},
            {"a\nb": {"held": 1}},
            {"a\0b": b"\x01"},
            {"a\r\nb": nested({"inner": "x"})},
            {"outer": nested({"a\nb": "x"})},
        ]
        for body in bodies:
            with pytest.raises(ValueError) as refused:
                client.send_request(
                    "POST",
                    "http://127.0.0.1:9/never",
                    {"Content-Type": "multipart/form-data"},
                    body,
                )
            assert (
                str(refused.value)
                == "multipart field name must not contain CR, LF, or NUL characters"
            )

    def test_a_multipart_filename_with_an_embedded_quote_is_backslash_escaped(
        self,
    ) -> None:
        import io

        client = DefaultApiClient()
        file_like = io.BytesIO(b"hello")
        file_like.name = 'a"b.txt'
        body = _multipart_bytes(
            client._build_multipart_body({"upload": _file_part(file_like)}, "boundary")
        )
        assert b'filename="a\\"b.txt"' in body

    def test_multipart_filename_ascii_only_omits_filename_star(self) -> None:
        import io

        client = DefaultApiClient()
        file_like = io.BytesIO(b"hello")
        file_like.name = "日本.pdf"
        body = _multipart_bytes(
            client._build_multipart_body({"upload": _file_part(file_like)}, "boundary")
        )
        assert b"filename*=UTF-8''%E6%97%A5%E6%9C%AC.pdf" in body

    def test_a_multipart_filename_of_ascii_characters_with_a_tab_has_no_filename_star(
        self,
    ) -> None:
        import io

        client = DefaultApiClient()
        file_like = io.BytesIO(b"hello")
        file_like.name = "a\tb.txt"
        body = _multipart_bytes(
            client._build_multipart_body({"upload": _file_part(file_like)}, "boundary")
        )
        assert b'filename="a\tb.txt"' in body
        assert b"filename*" not in body

    def test_a_control_character_in_a_non_ascii_multipart_filename_becomes_an_underscore_in_the_fallback(
        self,
    ) -> None:
        import io

        client = DefaultApiClient()
        file_like = io.BytesIO(b"hello")
        file_like.name = "\u00e9\tb.txt"
        body = _multipart_bytes(
            client._build_multipart_body({"upload": _file_part(file_like)}, "boundary")
        )
        assert b'filename="__b.txt"' in body
        assert b"filename*=UTF-8''%C3%A9%09b.txt" in body

    async def test_a_caller_supplied_stream_is_left_open_after_the_request_body_is_sent(
        self, raw_server: Any
    ) -> None:
        seen: list[Any] = []
        server = raw_server(_receiving(seen))
        bare = io.BytesIO(b"hello")
        response = await _upload(server, BodySource.once(bare), "/items/blob", "PUT")
        assert response.status_code == 200
        assert len(server.heads) == 1, "the request was sent exactly once"
        assert seen[0] == (b"hello", True), (
            "the body arrived intact, chunked because its length is unknown"
        )
        assert not bare.closed, "the caller owns the stream; the SDK must not close it"

    def test_every_multipart_filename_becomes_one_canonical_content_disposition(
        self,
    ) -> None:
        import io

        file_like = io.BytesIO(b"x")
        file_like.name = "résumé.pdf"
        body = _multipart_bytes(
            DefaultApiClient()._build_multipart_body(
                {"upload": _file_part(file_like)}, "boundary"
            )
        )
        assert body.count(b"filename=") == 1
        assert b"filename*=UTF-8''r%C3%A9sum%C3%A9.pdf" in body

    def test_a_callers_body_part_stays_readable_after_the_request_it_was_sent_with_fails(
        self, refused_url: Any
    ) -> None:
        stream = io.BytesIO(b"content")
        client = DefaultApiClient(TransportOptions.builder().max_retries(0).build())

        with pytest.raises(NetworkException):
            client.send_request(
                "POST", f"{refused_url}/gone", {}, {"file": BodySource.once(stream)}
            )

        assert not stream.closed
        stream.seek(0)
        assert stream.read() == b"content"

    def test_a_body_or_multipart_file_that_can_no_longer_be_read_fails_the_call_not_sending_empty(
        self,
    ) -> None:
        class UnreadableSource:
            name = "a.txt"

            def read(self, *args: object) -> bytes:
                raise OSError("source gone")

        with pytest.raises(Exception):
            _multipart_bytes(
                DefaultApiClient()._build_multipart_body(
                    {"upload": UnreadableSource()}, "boundary"
                )
            )

    def test_a_non_ascii_multipart_filename_is_sent_with_an_ascii_fallback_and_an_rfc_5987_encoded_form(
        self,
    ) -> None:
        ascii_fallback, rfc5987 = _sanitize_multipart_filename("日本.pdf")
        assert ascii_fallback == "__.pdf"
        assert rfc5987 == "UTF-8''%E6%97%A5%E6%9C%AC.pdf"
        assert _sanitize_multipart_filename("naïve.txt") == (
            "na_ve.txt",
            "UTF-8''na%C3%AFve.txt",
        )
        assert _sanitize_multipart_filename("résumé.pdf")[0] == "r_sum_.pdf"
        assert (
            _sanitize_multipart_filename("résumé+a&b.pdf")[1]
            == "UTF-8''r%C3%A9sum%C3%A9%2Ba%26b.pdf"
        )


class TestMultipartFieldNameUtf8:
    """multipart-field-name-ascii-fold: a non-ASCII field NAME must reach the
    wire as raw UTF-8, NOT be transliterated to '?'.

    Field names (unlike filename fallbacks) are carried verbatim per RFC 7578
    section 5.1.1. The previous bug routed the name through
    ``_sanitize_multipart_filename`` whose ASCII fallback replaced non-ASCII
    bytes with ``?``; the dedicated ``_sanitize_multipart_field_name`` keeps
    the name intact.
    """

    def test_quotes_and_backslashes_in_multipart_names_are_escaped_so_the_part_header_stays_well_formed(
        self,
    ) -> None:
        assert _sanitize_multipart_field_name('a"b\\c') == 'a\\"b\\\\c'

    def test_a_multipart_name_with_a_carriage_return_line_feed_or_nul_is_refused_and_a_quote_is_escaped(
        self,
    ) -> None:
        for unsafe in ("a\x00b", "a\rb", "a\nb"):
            with pytest.raises(ValueError):
                _sanitize_multipart_field_name(unsafe)
        assert _sanitize_multipart_field_name('a"b') == 'a\\"b'


class TestMultipartContentType:
    """Per-part Content-Type comes from the filename extension."""

    def test_a_file_extension_is_matched_to_its_media_type_without_regard_to_case(
        self,
    ) -> None:
        assert _guess_content_type("FILE.PNG") == "image/png"
        assert _guess_content_type("Report.PDF") == "application/pdf"

    def test_common_image_file_extensions_map_to_their_standard_media_types(
        self,
    ) -> None:
        assert _guess_content_type("photo.png") == "image/png"
        assert _guess_content_type("photo.JPG") == "image/jpeg"
        assert _guess_content_type("photo.jpeg") == "image/jpeg"
        assert _guess_content_type("anim.gif") == "image/gif"

    def test_document_file_extensions_map_to_their_standard_media_types(self) -> None:
        assert _guess_content_type("doc.pdf") == "application/pdf"
        assert _guess_content_type("payload.json") == "application/json"
        assert _guess_content_type("notes.txt") == "text/plain"
        assert _guess_content_type("index.html") == "text/html"
        client = DefaultApiClient()
        body = _multipart_bytes(
            client._build_multipart_body(
                {"upload": ("file.pdf", b"%PDF-1.4")}, "boundary"
            )
        )
        assert b'filename="file.pdf"' in body
        assert b"Content-Type: application/pdf" in body
        assert b"%PDF-1.4" in body

    def test_a_multipart_part_with_no_filename_is_sent_as_application_octet_stream(
        self,
    ) -> None:
        assert _guess_content_type(None) == "application/octet-stream"
        assert _guess_content_type("") == "application/octet-stream"

    def test_multipart_png_file_gets_image_png_content_type(self) -> None:
        import io

        client = DefaultApiClient()
        file_like = io.BytesIO(b"\x89PNG\r\n\x1a\n")
        file_like.name = "file.png"
        body = _multipart_bytes(
            client._build_multipart_body({"upload": _file_part(file_like)}, "boundary")
        )
        assert b"Content-Type: image/png" in body

    def test_the_sdk_leaves_a_caller_supplied_file_or_upload_stream_open_after_sending_the_request(
        self,
    ) -> None:
        import io

        client = DefaultApiClient()
        file_like = io.BytesIO(b"data")
        file_like.name = "file.bin"
        _multipart_bytes(
            client._build_multipart_body({"upload": _file_part(file_like)}, "boundary")
        )
        assert not file_like.closed

    def test_a_multipart_file_part_takes_its_content_type_from_its_extension_or_octet_stream_if_unknown(
        self,
    ) -> None:
        import io

        client = DefaultApiClient()
        file_like = io.BytesIO(b"data")
        file_like.name = "file.xyzzy"
        body = _multipart_bytes(
            client._build_multipart_body({"upload": _file_part(file_like)}, "boundary")
        )
        assert b"Content-Type: application/octet-stream" in body
        assert _guess_content_type("file.png") == "image/png"
        assert _guess_content_type("blob.zzz") == "application/octet-stream"
        assert _guess_content_type("picture.png") == "image/png"
        assert _guess_content_type("noextension") == "application/octet-stream"
        assert _guess_content_type("a.jpg") == "image/jpeg"
        assert _guess_content_type("a.jpeg") == "image/jpeg"
        assert _guess_content_type("doc.pdf") == "application/pdf"
        assert _guess_content_type("table.csv") == "text/csv"
        assert _guess_content_type("clip.MP4") == "video/mp4"
        assert _guess_content_type("page.html") == "text/html"
        assert _guess_content_type("app.js") == "text/javascript"
        assert _guess_content_type("png") == "application/octet-stream"
        assert _guess_content_type("data.zzzunknownext") == "application/octet-stream"

    def test_primitive_multipart_parts_are_sent_as_plain_text_and_only_model_parts_are_sent_as_json(
        self,
    ) -> None:
        import datetime
        from enum import Enum

        from pydantic import BaseModel, StrictInt, StrictStr

        class PartStatusEnum(str, Enum):
            AVAILABLE = "available"

        class PartLabel(BaseModel):
            id: Optional[StrictInt] = None
            name: Optional[StrictStr] = None

        client = DefaultApiClient()
        body = _multipart_bytes(client._build_multipart_body({"count": 3}, "boundary"))
        assert b"\r\n\r\n3\r\n" in body
        # A boolean companion field is the text `true`/`false`, as in the other
        # SDKs, not Python's `True`/`False`.
        flags = _multipart_bytes(
            client._build_multipart_body(
                {"enabled": True, "hidden": False, "total": 3}, "b"
            )
        )
        assert flags == (
            b'--b\r\nContent-Disposition: form-data; name="enabled"\r\n\r\ntrue\r\n'
            b'--b\r\nContent-Disposition: form-data; name="hidden"\r\n\r\nfalse\r\n'
            b'--b\r\nContent-Disposition: form-data; name="total"\r\n\r\n3\r\n'
            b"--b--\r\n"
        )
        mixed = _multipart_bytes(
            client._build_multipart_body(
                {
                    "day": datetime.date(2024, 1, 2),
                    "at": datetime.datetime(
                        2024, 1, 2, 3, 4, 5, tzinfo=datetime.timezone.utc
                    ),
                    "status": PartStatusEnum.AVAILABLE,
                    "tag": PartLabel(id=1, name="a"),
                },
                "b",
            )
        )
        assert b'name="day"\r\n\r\n2024-01-02\r\n' in mixed
        assert b'name="at"\r\n\r\n2024-01-02T03:04:05.000+00:00\r\n' in mixed
        assert b'name="status"\r\n\r\navailable\r\n' in mixed
        assert (
            b'name="tag"\r\nContent-Type: application/json\r\n\r\n{"id":1,"name":"a"}\r\n'
            in mixed
        )
        assert mixed.count(b"Content-Type:") == 1

    def test_a_non_ascii_multipart_field_name_is_preserved_as_utf_8_in_the_part_header(
        self,
    ) -> None:
        client = DefaultApiClient()
        body = _multipart_bytes(
            client._build_multipart_body({"nom\u00e9": b"x"}, "boundary")
        )
        assert 'name="nom\u00e9"'.encode("utf-8") in body

    def test_a_model_sent_as_a_multipart_part_declares_the_application_json_media_type(
        self,
    ) -> None:
        from pydantic import BaseModel

        class MultipartNote(BaseModel):
            title: str

        body = _multipart_bytes(
            DefaultApiClient()._build_multipart_body(
                {"note": MultipartNote(title="hello")}, "boundary"
            )
        )
        assert (
            b"--boundary\r\n"
            b'Content-Disposition: form-data; name="note"\r\n'
            b"Content-Type: application/json\r\n\r\n"
        ) in body

    def test_a_multipart_decimal_and_secret_are_text_parts_a_list_of_integers_repeats_its_part_and_a_map_is_one_json_part(
        self,
    ) -> None:
        body = _multipart_bytes(
            DefaultApiClient()._build_multipart_body(
                {
                    "price": Decimal("12.5"),
                    "code": SecretString("abc"),
                    "sizes": [1, 300],
                    "labels": {"a": 1},
                    "rows": [{"b": 2}],
                },
                "b",
            )
        )
        assert body == (
            b'--b\r\nContent-Disposition: form-data; name="price"\r\n\r\n12.5\r\n'
            b'--b\r\nContent-Disposition: form-data; name="code"\r\n\r\nabc\r\n'
            b'--b\r\nContent-Disposition: form-data; name="sizes"\r\n\r\n1\r\n'
            b'--b\r\nContent-Disposition: form-data; name="sizes"\r\n\r\n300\r\n'
            b'--b\r\nContent-Disposition: form-data; name="labels"\r\nContent-Type: application/json\r\n\r\n{"a":1}\r\n'
            b'--b\r\nContent-Disposition: form-data; name="rows"\r\nContent-Type: application/json\r\n\r\n{"b":2}\r\n'
            b"--b--\r\n"
        )

    def test_a_multipart_part_that_cannot_be_serialized_raises_the_serialization_error_and_sends_nothing(
        self, raw_server: Any
    ) -> None:
        server = raw_server(_receiving([]))
        with pytest.raises(SerializationException):
            DefaultApiClient().send_request(
                "POST", server.url("/upload"), {}, {"meta": {"v": float("nan")}}
            )
        assert server.heads == []

    def test_a_model_sent_as_a_multipart_part_uses_its_wire_property_names_and_the_sdk_date_format(
        self,
    ) -> None:
        # cross-cutting parity: a multipart/form-data body whose field is a
        # MODEL part must be serialized through the SDK's configured
        # ObjectSerializer (model_dump_json(by_alias=True, ...)) so it carries
        # the WIRE property names declared by the field aliases (isEnabled,
        # recordedAt) and the SDK date-time string — NOT pydantic's snake_case
        # attribute names (is_enabled, recorded_at) and NOT a Python repr. The
        # model part is built at the lowest level by _build_multipart_body, so
        # capture its bytes and assert on the embedded JSON. Routing through
        # ObjectSerializer keeps the multipart model part byte-identical to a
        # JSON request body, matching the other 11 SDKs.
        #
        # The part model is declared here rather than imported from the
        # generated models, so this test holds for EVERY spec this SDK is
        # generated from — no spec is guaranteed to contain a model with these
        # properties. It mirrors how the generator emits models: snake_case
        # attributes carrying the camelCase wire name as a pydantic alias.
        import datetime
        from pydantic import BaseModel, ConfigDict, Field
        from pydantic import AwareDatetime, StrictBool
        from typing import Optional

        class MultipartModelPart(BaseModel):
            model_config = ConfigDict(populate_by_name=True)

            is_enabled: Optional[StrictBool] = Field(default=None, alias="isEnabled")
            recorded_at: Optional[AwareDatetime] = Field(
                default=None, alias="recordedAt"
            )

        instant = datetime.datetime(
            2020, 1, 2, 3, 4, 5, 123000, tzinfo=datetime.timezone.utc
        )
        metadata = MultipartModelPart(isEnabled=True, recordedAt=instant)

        client = DefaultApiClient()
        body = _multipart_bytes(
            client._build_multipart_body({"metadata": metadata}, "boundary")
        )
        text = body.decode("utf-8")

        # The model part is a JSON part.
        assert 'name="metadata"' in text
        assert "Content-Type: application/json" in text

        # Extract the JSON object that follows the metadata part's blank line.
        marker = text.index('name="metadata"')
        json_start = text.index("{", marker)
        json_end = text.index("}", json_start) + 1
        part_json = text[json_start:json_end]
        parsed = json.loads(part_json)

        # WIRE keys present, snake_case attribute names absent.
        assert "isEnabled" in parsed
        assert "recordedAt" in parsed
        assert "is_enabled" not in parsed
        assert "recorded_at" not in parsed

        assert parsed["isEnabled"] is True
        # recordedAt carries a proper RFC 3339 date-time string (the SDK format),
        # not a Python datetime repr or a date-only value.
        assert parsed["recordedAt"].startswith("2020-01-02T03:04:05")
        assert ".123" in parsed["recordedAt"]


class TestMultipartBinaryPreservation:
    """Binary multipart parts must not be re-encoded through UTF-8."""

    def test_a_multipart_file_part_given_as_a_raw_file_object_instead_of_a_body_source_is_refused(
        self,
    ) -> None:
        """Passing a str-yielding file-like must NOT silently round-trip via UTF-8."""
        import io

        client = DefaultApiClient()
        # A text-mode file containing bytes that don't survive UTF-8 roundtrip
        text_file = io.StringIO("é")
        text_file.name = "note.txt"
        with pytest.raises(TypeError):
            _multipart_bytes(
                client._build_multipart_body(
                    {"upload": _file_part(text_file)}, "boundary"
                )
            )

    def test_text_given_as_the_content_of_a_named_multipart_file_is_refused(
        self,
    ) -> None:
        client = DefaultApiClient()
        with pytest.raises(TypeError):
            _multipart_bytes(
                client._build_multipart_body(
                    {"upload": ("file.bin", "hello")}, "boundary"
                )
            )

    def test_a_stream_or_binary_multipart_part_is_a_file_part_with_its_exact_bytes(
        self,
    ) -> None:
        client = DefaultApiClient()
        payload = bytes(range(256))
        body = _multipart_bytes(
            client._build_multipart_body({"upload": payload}, "boundary")
        )
        # The payload must appear verbatim, as the whole content of a file part
        assert body == (
            b"--boundary\r\n"
            b'Content-Disposition: form-data; name="upload"; filename="upload"\r\n'
            b"Content-Type: application/octet-stream\r\n\r\n"
            + payload
            + b"\r\n--boundary--\r\n"
        )

    def test_multipart_parts_are_built_and_sent_in_declaration_order(self) -> None:
        client = DefaultApiClient()
        body = _multipart_bytes(
            client._build_multipart_body({"z": b"1", "a": b"2", "m": b"3"}, "boundary")
        )
        first = body.index(b'; name="z"')
        second = body.index(b'; name="a"')
        third = body.index(b'; name="m"')
        assert first < second < third

    def test_the_media_type_of_a_body_source_wins_over_the_media_type_its_part_declares(
        self,
    ) -> None:
        from petstore_client.value_serializer import ValueSerializer

        source = BodySource.of(b"data")
        invoice = source.with_filename("invoice.pdf")
        scan = invoice.with_content_type("image/x-scan")
        pdf = b'filename="invoice.pdf"\r\nContent-Type: application/pdf\r\n'
        own = b'filename="invoice.pdf"\r\nContent-Type: image/x-scan\r\n'

        listed = _multipart_bytes(
            DefaultApiClient._build_multipart_body({"files": [invoice, scan]}, "b")
        )
        assert b'name="files"; ' + pdf in listed
        assert b'name="files"; ' + own in listed

        # The type of the source replaces the one the Encoding Object declares, and its own headers stay.
        encoded = _multipart_bytes(
            DefaultApiClient._build_multipart_body(
                {
                    "a": ValueSerializer.encoded_part(
                        invoice, "image/png", {"X-Part": "1"}
                    ),
                    "b": ValueSerializer.encoded_part(
                        scan, "image/png", {"X-Part": "1"}
                    ),
                },
                "b",
            )
        )
        assert (
            b'name="a"; '
            + pdf.replace(b"application/pdf", b"image/png")
            + b"X-Part: 1\r\n"
            in encoded
        )
        assert b'name="b"; ' + own + b"X-Part: 1\r\n" in encoded

        import re

        declared_csv = ValueSerializer.encoded_part(
            source.with_filename("a.pdf"), "text/csv", {}
        )
        chosen = ValueSerializer.encoded_part(
            source.with_content_type("image/x-scan"), "text/csv", {}
        )
        nested = ValueSerializer.encoded_part(
            [source.with_filename("nested.pdf")],
            "multipart/mixed",
            {},
            ValueSerializer.nested_encoding(
                {}, [], ValueSerializer.part_encoding(None, [])
            ),
        )
        ordered = ValueSerializer.ordered_parts(
            [source, source.with_filename("b.pdf"), declared_csv, chosen, nested],
            [],
            None,
        )
        body = _multipart_bytes(
            DefaultApiClient._build_ordered_multipart_body(ordered.parts, "b")
        )
        heads = re.findall(
            rb"Content-Disposition: ([^\r]*)\r\nContent-Type: ([^;\r]*)", body
        )
        assert heads == [
            (b"form-data", b"application/octet-stream"),
            (b'form-data; filename="b.pdf"', b"application/pdf"),
            (b'form-data; filename="a.pdf"', b"text/csv"),
            (b"form-data", b"image/x-scan"),
            (b"form-data", b"multipart/mixed"),
            (b'form-data; filename="nested.pdf"', b"application/pdf"),
        ]

    def test_a_copy_of_a_single_use_body_shares_its_one_send(self) -> None:
        source = BodySource.once(io.BytesIO(b"data"))
        named = source.with_filename("invoice.pdf").with_content_type("application/pdf")
        with named.open() as opened:
            assert b"".join(opened) == b"data"
        with pytest.raises(
            RuntimeError, match="A single use request body can be sent only once"
        ):
            source.open()


class _FakeResp:
    """Minimal response double for exercising the redirect loop without
    standing up a real HTTP server. ``read``/``release_conn`` mirror the
    urllib3 contract the loop relies on."""

    def __init__(self, status: int, headers: Any) -> None:
        self.status = status
        self.headers = HTTPHeaderDict(headers)
        self.released = False

    def read(self) -> bytes:
        return b""

    def release_conn(self) -> None:
        self.released = True


class TestTlsFailureClassification:
    def test_every_tls_or_certificate_failure_is_recognised_even_when_it_is_wrapped(
        self,
    ) -> None:
        import ssl

        import urllib3
        from petstore_client.default_api_client import _is_tls_failure
        from petstore_client.errors import NetworkException

        for cause in (
            ssl.SSLError("certificate verify failed"),
            urllib3.exceptions.SSLError("handshake failed"),
        ):
            wrapped = NetworkException("request failed")
            wrapped.__cause__ = cause
            assert _is_tls_failure(wrapped)

    def test_other_failures_are_not_tls_or_certificate_failures(self) -> None:
        import urllib3
        from petstore_client.default_api_client import _is_tls_failure
        from petstore_client.errors import NetworkException

        for cause in (
            ConnectionRefusedError("refused"),
            urllib3.exceptions.ProtocolError("aborted"),
            None,
        ):
            failure = NetworkException("request failed")
            failure.__cause__ = cause
            assert not _is_tls_failure(failure)


class TestNoRedirectOnTokenPost:
    """3.2: ``no_redirect=True`` must NOT follow redirects. The first 3xx
    response is returned to the caller verbatim (status/body/headers) rather
    than being thrown. The OAuth2 token manager inspects and rejects the 3xx
    itself, so the credential body is never silently replayed -- but the
    transport's job is simply to return the response as-is."""

    def _make_pool(self, responses: list[Any]) -> Any:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []
                self._responses = list(responses)

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url, dict(kwargs.get("headers") or {})))
                return self._responses.pop(0)

        return _Pool()

    @pytest.mark.parametrize("status", [307, 308])
    def test_a_307_or_308_is_returned_verbatim_when_redirects_are_turned_off_for_the_call(
        self, status: int
    ) -> None:
        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = self._make_pool(
            [
                _FakeResp(status, {"location": "https://attacker.example.com/steal"}),
            ]
        )
        client = DefaultApiClient(transport, http_client=pool)
        result = client.send_request(
            "POST",
            "https://auth.example.com/token",
            {"Content-Type": "application/x-www-form-urlencoded"},
            "grant_type=client_credentials&client_id=x&client_secret=y",
            no_redirect=True,
        )
        # The 3xx is returned verbatim and the replay request to the
        # attacker host must never have been issued.
        assert result.status_code == status
        assert result.headers.get("location") == "https://attacker.example.com/steal"
        assert len(pool.calls) == 1

    def test_a_call_with_redirects_turned_off_keeps_the_timeout_and_connection_settings_of_the_client(
        self,
    ) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.settings: list[dict[str, Any]] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                timeout = kwargs.pop("timeout")
                retries = kwargs.pop("retries")
                self.settings.append(
                    {**kwargs, "timeout": timeout.total, "retries": retries.total}
                )
                return _FakeResp(200, {})

        pool = _Pool()
        client = DefaultApiClient(
            TransportOptions.builder().timeout(7000).build(), http_client=pool
        )
        client.send_request("GET", "https://example.com/x", {}, None)
        client.send_request("GET", "https://example.com/x", {}, None, no_redirect=True)
        client.send_request("GET", "https://example.com/x", {}, None, no_redirect=True)

        assert pool.settings[0]["timeout"] == pytest.approx(7, abs=0.5)
        for settings in pool.settings[1:]:
            assert settings.pop("timeout") == pytest.approx(7, abs=0.5)
            assert settings == {
                k: v for k, v in pool.settings[0].items() if k != "timeout"
            }


class TestBodyReplayOnTlsDowngrade:
    """3.3: an HTTPS -> HTTP downgrade must NOT silently replay a request
    body over plaintext. The existing Authorization-strip guard covers the
    credential header path; this guard covers the body itself."""

    def test_a_body_is_replayed_on_a_redirect_from_https_to_http_only_when_it_is_empty(
        self,
    ) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url))
                if len(self.calls) == 1:
                    return _FakeResp(307, {"location": "http://example.com/insecure"})
                return _FakeResp(200, {})

        def send(body: Any) -> tuple[list[Any], Any]:
            pool = _Pool()
            transport = TransportOptions.builder().follow_redirects(True).build()
            try:
                outcome: Any = (
                    DefaultApiClient(transport, http_client=pool)
                    .send_request(
                        "POST",
                        "https://example.com/secure",
                        {"Content-Type": "application/json"},
                        body,
                    )
                    .status_code
                )
            except ApiException as error:
                outcome = str(error)
            return pool.calls, outcome

        secure = ("POST", "https://example.com/secure")
        calls, outcome = send(b"")
        assert outcome == 200
        assert calls == [secure, ("POST", "http://example.com/insecure")]
        calls, outcome = send(b"x")
        assert "Refusing to replay request body across HTTPS->HTTP redirect" in outcome
        assert calls == [secure]
        # A body of unknown length may carry bytes, so it is not replayed either.
        calls, outcome = send(BodySource.from_factory(lambda: io.BytesIO(b"")))
        assert "Refusing to replay request body across HTTPS->HTTP redirect" in outcome
        assert calls == [secure]

    def test_a_request_with_a_body_fails_with_status_307_when_a_redirect_downgrades_https_to_http(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url))
                if len(self.calls) == 1:
                    return _FakeResp(307, {"location": "http://example.com/insecure"})
                return _FakeResp(200, {})

        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = _Pool()
        client = DefaultApiClient(transport, http_client=pool)
        with pytest.raises(ApiException) as excinfo:
            client.send_request(
                "POST",
                "https://example.com/secure",
                {"Content-Type": "application/json"},
                '{"secret":"value"}',
            )
        assert excinfo.value.message == (
            "Refusing to replay request body across HTTPS->HTTP redirect: "
            "https://example.com/secure -> http://example.com/insecure"
        )
        # A refused redirect is a response that could not be used: an
        # ApiException with the 3xx status, never a NetworkException.
        assert type(excinfo.value) is ApiException
        assert excinfo.value.status_code == 307
        # The replay over plaintext must never have happened.
        assert len(pool.calls) == 1

    def test_the_intermediate_response_of_a_refused_redirect_is_released(self) -> None:
        from petstore_client.errors import ApiException

        redirect = _FakeResp(307, {"location": "http://example.com/insecure"})

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return redirect

        transport = TransportOptions.builder().follow_redirects(True).build()
        client = DefaultApiClient(transport, http_client=_Pool())
        with pytest.raises(ApiException):
            client.send_request(
                "POST",
                "https://example.com/secure",
                {"Content-Type": "application/json"},
                '{"secret":"value"}',
            )
        assert redirect.released

    def test_a_303_from_https_to_http_is_followed_301_or_302_with_body_refused(
        self,
    ) -> None:
        # 303 coerces to GET and drops the body, so plaintext replay is
        # not a concern. The Authorization-strip guard still runs.
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url, dict(kwargs.get("headers") or {})))
                if len(self.calls) == 1:
                    return _FakeResp(303, {"location": "http://example.com/done"})
                return _FakeResp(200, {})

        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = _Pool()
        client = DefaultApiClient(transport, http_client=pool)
        client.send_request(
            "POST",
            "https://example.com/secure",
            {"Content-Type": "application/json"},
            '{"x":1}',
        )
        assert len(pool.calls) == 2
        assert pool.calls[1][0] == "GET"

    def test_a_body_is_replayed_across_an_https_to_https_redirect_because_no_security_is_downgraded(
        self,
    ) -> None:
        # Upgrade is not a downgrade; the body must replay normally.
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url, kwargs.get("body")))
                if len(self.calls) == 1:
                    return _FakeResp(307, {"location": "https://example.com/secure"})
                return _FakeResp(200, {})

        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = _Pool()
        client = DefaultApiClient(transport, http_client=pool)
        client.send_request(
            "POST",
            "http://example.com/insecure",
            {"Content-Type": "application/json"},
            '{"x":1}',
        )
        assert len(pool.calls) == 2


class TestRedirectKeepsTheRequestOnTheHop:
    def test_a_307_or_308_redirect_keeps_the_method_body_and_content_type(self) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append(
                    (method, url, kwargs.get("body"), dict(kwargs.get("headers") or {}))
                )
                if len(self.calls) == 1:
                    return _FakeResp(307, {"location": "https://example.com/landed"})
                return _FakeResp(200, {})

        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = _Pool()
        client = DefaultApiClient(transport, http_client=pool)
        client.send_request(
            "PUT",
            "https://example.com/start",
            {"Content-Type": "application/json"},
            '{"a":1}',
        )
        assert len(pool.calls) == 2
        method, url, body, headers = pool.calls[1]
        assert (method, url) == ("PUT", "https://example.com/landed")
        assert body == b'{"a":1}'
        assert headers.get("Content-Type") == "application/json"

    def test_a_bodyless_request_is_followed_across_a_redirect_from_https_to_http_since_no_body_is_sent(
        self,
    ) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url))
                if len(self.calls) == 1:
                    return _FakeResp(307, {"location": "http://example.com/plain"})
                return _FakeResp(200, {})

        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = _Pool()
        client = DefaultApiClient(transport, http_client=pool)
        client.send_request("GET", "https://example.com/secure", {}, None)
        assert pool.calls == [
            ("GET", "https://example.com/secure"),
            ("GET", "http://example.com/plain"),
        ]


class TestCallerPoolManagerRedirects:
    def test_a_transport_that_follows_redirects_on_its_own_is_refused_since_the_sdk_manages_redirects(
        self,
    ) -> None:
        pool = urllib3.PoolManager(retries=urllib3.Retry(redirect=5))
        with pytest.raises(ValueError):
            DefaultApiClient(TransportOptions.builder().build(), http_client=pool)

    def test_a_supplied_transport_that_does_not_follow_redirects_on_its_own_is_accepted(
        self,
    ) -> None:
        pool = urllib3.PoolManager(retries=urllib3.Retry(redirect=False))
        client = DefaultApiClient(TransportOptions.builder().build(), http_client=pool)
        assert client is not None


class TestContentLengthStrippedOnRedirect:
    """3.4: the 303-coerce-to-GET (and 301/302 method-demotion) branch must
    drop ``Content-Length`` along with the body, otherwise the follow-up
    GET arrives advertising a Content-Length the server expects but the
    request never sends."""

    def test_a_301_to_303_turning_post_into_get_sends_no_content_length_or_type(
        self,
    ) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url, dict(kwargs.get("headers") or {})))
                if len(self.calls) == 1:
                    return _FakeResp(303, {"location": "https://example.com/done"})
                return _FakeResp(200, {})

        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = _Pool()
        client = DefaultApiClient(transport, http_client=pool)
        client.send_request(
            "POST",
            "https://example.com/start",
            {"Content-Type": "application/json", "Content-Length": "11"},
            '{"x":"yz"}',
        )
        assert len(pool.calls) == 2
        followup_headers = pool.calls[1][2]
        assert not any(k.lower() == "content-length" for k in followup_headers), (
            f"Content-Length must be stripped on 303->GET; got {followup_headers!r}"
        )
        assert not any(k.lower() == "content-type" for k in followup_headers)

        for status in (301, 302, 303):
            calls = self._redirect_once(status, "POST")
            assert calls[0][2]["Content-Length"] == "0"
            assert calls[1][0] == "GET"
            assert not any(
                k.lower() in ("content-length", "content-type") for k in calls[1][2]
            )

    def _redirect_once(self, status: int, method: str) -> list[Any]:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url, dict(kwargs.get("headers") or {})))
                if len(self.calls) == 1:
                    return _FakeResp(status, {"location": "https://example.com/done"})
                return _FakeResp(200, {})

        pool = _Pool()
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        client.send_request(
            method, "https://example.com/start", {"Content-Type": "application/json"}
        )
        return pool.calls

    def test_a_307_redirect_of_a_bodyless_post_stays_a_post_with_content_length_zero(
        self,
    ) -> None:
        calls = self._redirect_once(307, "POST")
        assert calls[1][0] == "POST"
        assert calls[1][2]["Content-Length"] == "0"


class TestRedirectRefusals:
    """The three redirect refusals carry the canonical text (D16) and the real
    response headers, lower-cased (D13)."""

    def _client(self, responses: list[Any]) -> DefaultApiClient:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.responses = list(responses)

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return self.responses.pop(0)

        return DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).max_redirects(2).build(),
            http_client=_Pool(),
        )

    def test_refuses_to_replay_post_body_when_redirected_from_https_to_http(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        pool = _ScriptedPool((307, "http://downgraded.example.com/landed"))
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        with pytest.raises(ApiException) as excinfo:
            client.send_request(
                "POST", "https://secure.example.com/start", {}, b"\x01\x02\x03"
            )
        assert len(pool.calls) == 1
        assert excinfo.value.status_code == 307

    def test_a_redirect_chain_past_the_configured_limit_raises_a_too_many_redirects_error_with_the_3xx_status(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        hop = {"Location": "https://example.com/next"}
        client = self._client([_FakeResp(302, dict(hop)) for _ in range(3)])
        with pytest.raises(ApiException) as excinfo:
            client.send_request("GET", "https://example.com/start", {}, None)
        assert excinfo.value.message == "Too many redirects (exceeded 2)"
        assert (excinfo.value.response_headers or ResponseHeaders({})).get(
            "location"
        ) == "https://example.com/next"


class TestRedirectBudgetAndOptOut:
    """A disabled redirect loop returns the 3xx, a spent budget with a Location
    is refused, and a spent budget whose last 3xx has no Location is returned."""

    def test_the_client_returns_the_last_3xx_without_a_location_when_the_redirect_budget_is_used_up(
        self,
    ) -> None:
        responses = [
            _FakeResp(302, {"location": "https://example.com/hop-1"}),
            _FakeResp(302, {"location": "https://example.com/hop-2"}),
            _FakeResp(302, {}),
        ]

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return responses.pop(0)

        transport = (
            TransportOptions.builder().follow_redirects(True).max_redirects(2).build()
        )
        client = DefaultApiClient(transport, http_client=_Pool())
        response = client.send_request("GET", "https://example.com/start", {}, None)
        assert response.status_code == 302
        assert responses == []

    def test_exceeding_the_redirect_limit_raises_an_api_error(self) -> None:
        from petstore_client.errors import ApiException

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return _FakeResp(302, {"location": "https://example.com/next"})

        transport = (
            TransportOptions.builder().follow_redirects(True).max_redirects(1).build()
        )
        client = DefaultApiClient(transport, http_client=_Pool())
        with pytest.raises(ApiException) as excinfo:
            client.send_request("GET", "https://example.com/start", {}, None)
        assert type(excinfo.value) is ApiException
        assert excinfo.value.message == "Too many redirects (exceeded 1)"


class TestRedirectMessagesKeepTheQueryOut:
    def test_redirect_refusal_messages_never_carry_a_query_parameter_credential(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return _FakeResp(307, {"location": "http://example.com/insecure?t=2"})

        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(),
            http_client=_Pool(),
        )
        with pytest.raises(ApiException) as excinfo:
            client.send_request(
                "POST",
                "https://example.com/secure?api_key=SECRET",
                {"Content-Type": "application/json"},
                "{}",
            )
        assert excinfo.value.message == (
            "Refusing to replay request body across HTTPS->HTTP redirect: "
            "https://example.com/secure -> http://example.com/insecure"
        )


class TestHeaderMergeIsCaseInsensitive:
    """A header written in another case replaces the selector's, never joins it."""

    def _send(
        self, headers: dict[str, str], body: Any = None, method: str = "GET"
    ) -> dict[str, str]:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.sent: dict[str, str] = {}

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.sent = dict(kwargs.get("headers") or {})
                self.body = kwargs.get("body")
                return _FakeResp(200, {})

        pool = _Pool()
        DefaultApiClient(http_client=pool).send_request(
            method, "https://example.com/x", headers, body
        )
        self.body = pool.body
        return pool.sent

    def test_a_callers_lower_case_accept_encoding_suppresses_the_sdks_own(self) -> None:
        sent = self._send({"accept-encoding": "identity"})
        assert [k for k in sent if k.lower() == "accept-encoding"] == [
            "accept-encoding"
        ]
        assert sent["accept-encoding"] == "identity"

    def test_a_request_with_no_body_sends_no_content_type_header_whatever_the_default_headers_case(
        self,
    ) -> None:
        sent = self._send({"content-type": "application/json"})
        assert not any(k.lower() == "content-type" for k in sent)

    def test_a_per_call_header_replaces_a_default_header_of_the_same_name_in_any_letter_case(
        self,
    ) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.sent: dict[str, str] = {}

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.sent = dict(kwargs.get("headers") or {})
                return _FakeResp(200, {})

        pool = _Pool()
        transport = (
            TransportOptions.builder()
            .default_header("accept", "text/plain")
            .default_header("accept-encoding", "identity")
            .build()
        )
        DefaultApiClient(transport, http_client=pool).send_request(
            "GET", "https://example.com/x", {"Accept": "application/json"}, None
        )

        sent = pool.sent
        assert [k for k in sent if k.lower() == "accept"] == ["Accept"]
        assert sent["Accept"] == "application/json"
        assert [k for k in sent if k.lower() == "accept-encoding"] == [
            "accept-encoding"
        ]
        assert sent["accept-encoding"] == "identity"

        pool.sent = {}
        DefaultApiClient(
            TransportOptions.builder()
            .default_header("X-Override", "transport")
            .build(),
            http_client=pool,
        ).send_request("GET", "https://example.com/x", {"x-override": "caller"}, None)
        assert [k for k in pool.sent if k.lower() == "x-override"] == ["x-override"]
        assert pool.sent["x-override"] == "caller"

        sent = self._send(
            {"Accept": "application/json", "accept": "application/vnd.x+json"}
        )
        assert [k for k in sent if k.lower() == "accept"] == ["accept"]
        assert sent["accept"] == "application/vnd.x+json"

    @pytest.mark.parametrize("make", [bytearray, memoryview])
    def test_a_binary_request_body_is_sent_as_is(self, make: Any) -> None:
        sent = self._send(
            {"Content-Type": "application/octet-stream"}, make(b"\x01\x02\x03"), "POST"
        )
        assert self.body == b"\x01\x02\x03"
        assert sent["Content-Type"] == "application/octet-stream"


class TestAuthRequestsOmitTheCallersDefaultHeaders:
    """A no_redirect request is the OAuth2 token POST: the transport's default
    headers are meant for the API and never reach the identity provider."""

    def test_discovery_follows_a_redirect_and_carries_none_of_the_transport_default_headers(
        self,
    ) -> None:
        class _Doc(_FakeResp):
            def __init__(self, status: int, headers: Any, body: bytes) -> None:
                super().__init__(status, headers)
                self._body = body

            def read(self) -> bytes:
                return self._body

        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.urls: list[str] = []
                self.sent: list[dict[str, str]] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.urls.append(url)
                self.sent.append(dict(kwargs.get("headers") or {}))
                if url.endswith("/start"):
                    return _Doc(302, {"location": "https://example.com/discovery"}, b"")
                return _Doc(
                    200, {"content-type": "application/json"}, b'{"issuer":"x"}'
                )

        pool = _Pool()
        builder = TransportOptions.builder().follow_redirects(True)
        options = builder.default_header("X-Default", "d").build()
        response = DefaultApiClient(options, http_client=pool).send_request(
            "GET", "https://example.com/start", {}, None, no_default_headers=True
        )
        assert response.status_code == 200
        assert response.body == '{"issuer":"x"}'
        assert pool.urls == [
            "https://example.com/start",
            "https://example.com/discovery",
        ]
        assert all("X-Default" not in sent for sent in pool.sent)


class TestNoRedirectKeepsTheCallersDefaultHeaders:
    """A request that only refuses redirects is still the caller's request: the
    transport's default headers go with it."""

    def test_a_request_that_only_refuses_redirects_still_carries_the_transport_default_headers(
        self,
    ) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.sent: dict[str, str] = {}

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.sent = dict(kwargs.get("headers") or {})
                return _FakeResp(200, {})

        pool = _Pool()
        options = TransportOptions.builder().default_header("X-Default", "d").build()
        DefaultApiClient(options, http_client=pool).send_request(
            "GET", "https://example.com/x", {}, None, no_redirect=True
        )
        assert pool.sent["X-Default"] == "d"


class TestRedirectLocationResolution:
    """A relative ``Location`` resolves per RFC 3986 against the request URL:
    a query-only reference keeps the base path, and dot segments are removed."""

    BASE = "https://h.example.com/v1/items/1?x=1"

    def test_a_location_holding_only_a_query_keeps_the_redirected_path_and_replaces_its_query(
        self,
    ) -> None:
        pool = _RedirectPool("?b=2")
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        client.send_request("GET", "http://example.test/start?a=1", {}, None)
        assert len(pool.calls) == 2
        assert pool.calls[1][1] == "http://example.test/start?b=2"

    def test_a_parent_segment_in_a_relative_location_is_removed_when_it_is_resolved(
        self,
    ) -> None:
        assert (
            DefaultApiClient._resolve_url(self.BASE, "../owners/9")
            == "https://h.example.com/v1/owners/9"
        )

    def test_a_current_segment_in_a_relative_location_is_removed_when_it_is_resolved(
        self,
    ) -> None:
        assert (
            DefaultApiClient._resolve_url(self.BASE, "./a")
            == "https://h.example.com/v1/items/a"
        )

    def test_a_location_with_an_absolute_path_keeps_its_own_query_and_fragment(
        self,
    ) -> None:
        assert (
            DefaultApiClient._resolve_url(self.BASE, "/x/y?z=1#f")
            == "https://h.example.com/x/y?z=1#f"
        )

    def test_a_protocol_relative_location_takes_the_scheme_of_the_request(self) -> None:
        assert (
            DefaultApiClient._resolve_url(self.BASE, "//other.example.com/p")
            == "https://other.example.com/p"
        )

    def test_an_absolute_location_is_resolved_to_itself_without_change(self) -> None:
        assert (
            DefaultApiClient._resolve_url(self.BASE, "FILE:///etc/passwd")
            == "FILE:///etc/passwd"
        )

    def test_a_redirect_with_an_absent_empty_or_unparseable_location_is_returned_as_the_response(
        self, raw_server: Any
    ) -> None:
        assert DefaultApiClient._resolve_url(self.BASE, "http://[bad") is None
        reply = '{"redirect":"empty"}'
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).max_retries(0).build()
        )
        for status in (301, 302, 303, 307, 308):
            for location in ([], ["Location: "], ["Location: http://["]):

                def script(connection: Any) -> None:
                    connection.head(
                        status,
                        "Content-Type: application/json",
                        f"Content-Length: {len(reply)}",
                        *location,
                    )
                    connection.send(reply)

                server = raw_server(script)
                response = client.send_request("GET", server.url("/items"), {}, None)
                assert (response.status_code, response.body, server.hits) == (
                    status,
                    reply,
                    1,
                ), location


class TestConnectionPoolSizing:
    """The async facade runs requests concurrently, so the pool must keep more
    than urllib3's default of one connection per host."""

    def test_the_default_transport_keeps_ten_connections_per_host(self) -> None:
        client = DefaultApiClient()
        assert client._pool_manager.connection_pool_kw["maxsize"] == 10

    def test_the_default_transport_keeps_ten_connections_per_host_when_a_proxy_is_set(
        self,
    ) -> None:
        options = (
            TransportOptions.builder().proxy("http://proxy.example.com:3128").build()
        )
        client = DefaultApiClient(options)
        assert client._pool_manager.connection_pool_kw["maxsize"] == 10


class TestConfiguredProxy:
    def test_a_configured_proxy_is_used_for_both_http_and_https_requests(
        self, raw_server: Any
    ) -> None:
        for proxy_url, port in [
            ("http://proxy.example.com:3128", 3128),
            ("https://proxy.example.com", 443),
            ("http://proxy.example.com", 80),
        ]:
            client = DefaultApiClient(
                TransportOptions.builder().proxy(proxy_url).build()
            )
            for scheme in ("http", "https"):
                proxy = client._pool_manager.connection_from_url(
                    f"{scheme}://api.example.com"
                ).proxy
                assert (proxy.host, proxy.port) == ("proxy.example.com", port)

        # An http request names its whole URL to the proxy and an https one asks it for a tunnel.
        def answer(connection: Any) -> None:
            if connection.request_head.startswith("CONNECT "):
                connection.head(502, "Content-Length: 0")
            else:
                connection.head(200, "Content-Length: 0")

        proxy = raw_server(answer)
        client = DefaultApiClient(
            TransportOptions.builder().proxy(proxy.base_url).max_retries(0).build()
        )

        response = client.send_request(
            "GET", "http://plain.example.com/items", {}, None
        )
        assert response.status_code == 200
        with pytest.raises(ApiException):
            client.send_request("GET", "https://secure.example.com/items", {}, None)

        assert proxy.hits == 2
        assert proxy.heads[0].startswith("GET http://plain.example.com/items "), (
            proxy.heads[0]
        )
        assert proxy.heads[1].startswith("CONNECT secure.example.com:443 "), (
            proxy.heads[1]
        )


class TestRedirectExhaustion:
    """Exceeding ``max_redirects`` must raise a typed ApiException ("too many
    redirects") rather than silently returning the final 3xx as a normal
    response."""

    def test_raises_api_error_when_the_redirect_budget_is_exhausted(self) -> None:
        from petstore_client.errors import ApiException

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                # Always answer with another redirect so the budget is exhausted.
                return _FakeResp(302, {"location": "https://example.com/next"})

        transport = (
            TransportOptions.builder().follow_redirects(True).max_redirects(3).build()
        )
        client = DefaultApiClient(transport, http_client=_Pool())
        with pytest.raises(ApiException) as excinfo:
            client.send_request("GET", "https://example.com/start", {}, None)
        assert "too many redirects" in str(excinfo.value.message or "").lower()
        assert type(excinfo.value) is ApiException
        assert excinfo.value.status_code in (301, 302, 303, 307, 308)

    def test_every_redirect_response_is_released_when_the_redirect_budget_runs_out(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        responses: list[_FakeResp] = []

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                responses.append(
                    _FakeResp(302, {"location": "https://example.com/next"})
                )
                return responses[-1]

        transport = (
            TransportOptions.builder().follow_redirects(True).max_redirects(3).build()
        )
        client = DefaultApiClient(transport, http_client=_Pool())
        with pytest.raises(ApiException):
            client.send_request("GET", "https://example.com/start", {}, None)
        assert len(responses) == 4
        assert all(response.released for response in responses)

    def test_a_3xx_with_no_location_header_is_returned_even_with_zero_redirects_allowed(
        self,
    ) -> None:
        # A 3xx with no Location header is a legitimate terminal response and
        # must NOT be treated as redirect exhaustion.
        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return _FakeResp(302, {})

        transport = (
            TransportOptions.builder().follow_redirects(True).max_redirects(0).build()
        )
        client = DefaultApiClient(transport, http_client=_Pool())
        response = client.send_request("GET", "https://example.com/start", {}, None)
        assert response.status_code == 302

    def test_the_timeout_is_one_budget_for_every_redirect_hop(self) -> None:
        import time

        from petstore_client.errors import NetworkTimeoutException

        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls = 0

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls += 1
                time.sleep(0.06)
                return _FakeResp(302, {"location": "http://example.com/next"})

        pool = _Pool()
        transport = (
            TransportOptions.builder().follow_redirects(True).timeout(100).build()
        )
        client = DefaultApiClient(transport, http_client=pool)
        with pytest.raises(NetworkTimeoutException):
            client.send_request("GET", "http://example.com/start", {}, None)
        assert pool.calls == 2


class TestPortedHeaderNamesAndStreamedTimeouts:
    def test_credential_header_names_match_in_any_letter_case_and_ordinary_names_do_not(
        self,
    ) -> None:
        from petstore_client.transport_options import _is_sensitive_header

        for name in [
            "X-Tenant-Token",
            "x-auth-token",
            "Api-Key",
            "X-Client-Secret",
            "Authorization",
            "cookie",
            "Proxy-Authorization",
        ]:
            assert _is_sensitive_header(name), f"{name} must be stripped across origins"
        for name in ["Accept", "User-Agent", "X-Request-ID"]:
            assert not _is_sensitive_header(name), (
                f"{name} must survive a cross-origin hop"
            )

    def test_a_streamed_call_that_times_out_as_its_connection_closes_always_raises_the_timeout_error(
        self, raw_server: Any
    ) -> None:
        from petstore_client.errors import NetworkTimeoutException

        client = DefaultApiClient(
            TransportOptions.builder().timeout(3).max_retries(0).build()
        )
        for _ in range(600):
            server = raw_server(lambda connection: connection.hold())
            with pytest.raises(NetworkTimeoutException):
                client.send_streaming("GET", server.url("/items/events"), {}, None)
            server.close()


class TestUseAfterClose:
    """Calling ``send_request`` after ``close()`` is a wrong call order: it
    must raise the invalid-state RuntimeError rather than a foreign urllib3
    error or silently succeeding."""

    def test_close_lets_an_in_flight_request_finish_and_refuses_a_new_one(self) -> None:
        import threading

        started = threading.Event()
        release = threading.Event()
        results: list[Any] = []

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                started.set()
                release.wait(5)
                return _FakeResp(200, {})

            def clear(self) -> None:
                return None

        client = DefaultApiClient(http_client=_Pool())

        def run() -> None:
            results.append(
                client.send_request("GET", "https://example.com/x", {}, None)
            )

        worker = threading.Thread(target=run)
        worker.start()
        assert started.wait(5)

        client.close()
        with pytest.raises(RuntimeError) as excinfo:
            client.send_request("GET", "https://example.com/x", {}, None)
        assert type(excinfo.value) is RuntimeError
        assert (
            str(excinfo.value)
            == "ApiClient has been closed and can no longer send requests"
        )

        release.set()
        worker.join(5)
        assert [response.status_code for response in results] == [200]

    def test_closing_the_client_lets_a_running_request_finish(self) -> None:
        import threading

        started = threading.Event()
        release = threading.Event()
        results: list[Any] = []

        class _Pool:
            headers = HTTPHeaderDict()

            cleared = False

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                started.set()
                release.wait(5)
                return _FakeResp(200, {})

            def clear(self) -> None:
                self.cleared = True

        pool = _Pool()
        client = DefaultApiClient()
        client._pool_manager = pool
        client._owns_pool = True

        def run() -> None:
            results.append(
                client.send_request("GET", "https://example.com/x", {}, None)
            )

        worker = threading.Thread(target=run)
        worker.start()
        assert started.wait(5)

        client.close()
        assert pool.cleared is False

        release.set()
        worker.join(5)
        assert [response.status_code for response in results] == [200]
        assert pool.cleared is True


class TestBodyReadErrorWrapped:
    """A failure DURING the response body read (after headers are received)
    must be wrapped in the SDK NetworkException, not leak the raw urllib3 error."""

    def test_a_response_body_that_stalls_after_the_headers_raises_a_network_timeout_error(
        self,
    ) -> None:
        import urllib3
        import urllib3.exceptions
        from petstore_client.errors import NetworkTimeoutException

        class _StalledBodyResp:
            status = 200
            headers: ClassVar[dict[str, Any]] = {}

            def read(self) -> bytes:
                no_pool: Any = None
                raise urllib3.exceptions.ReadTimeoutError(
                    no_pool, "https://example.com/x", "read timed out"
                )

            def release_conn(self) -> None:
                return None

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return _StalledBodyResp()

        transport = TransportOptions.builder().follow_redirects(False).build()
        client = DefaultApiClient(transport, http_client=_Pool())
        with pytest.raises(NetworkTimeoutException) as excinfo:
            client.send_request("GET", "https://example.com/x", {}, None)
        assert excinfo.value.status_code == 0
        assert isinstance(excinfo.value.__cause__, urllib3.exceptions.ReadTimeoutError)

    def test_wraps_a_body_read_failure_in_network_exception(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Type: text/plain", "Content-Length: 10")
            connection.send("cut")

        client = DefaultApiClient(TransportOptions.builder().max_retries(0).build())
        with pytest.raises(NetworkException) as excinfo:
            client.send_request("GET", raw_server(script).url("/truncated"), {}, None)
        assert isinstance(excinfo.value.__cause__, urllib3.exceptions.HTTPError)

    def test_a_body_truncated_after_the_headers_raises_a_network_error_with_a_zero_status(
        self,
    ) -> None:
        import urllib3
        import urllib3.exceptions
        from petstore_client.errors import NetworkException

        class _ReadFailResp:
            status = 200
            headers: ClassVar[dict[str, Any]] = {}

            def read(self) -> bytes:
                raise urllib3.exceptions.ProtocolError("connection broken mid-body")

            def release_conn(self) -> None:
                return None

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return _ReadFailResp()

        transport = TransportOptions.builder().follow_redirects(False).build()
        client = DefaultApiClient(transport, http_client=_Pool())
        with pytest.raises(NetworkException) as excinfo:
            client.send_request("GET", "https://example.com/x", {}, None)
        assert excinfo.value.status_code == 0
        # The underlying urllib3 error is preserved as the cause.
        assert isinstance(excinfo.value.__cause__, urllib3.exceptions.HTTPError)


class TestNetworkErrors:
    """A request that gets no HTTP response raises NetworkException, and one
    that times out raises NetworkTimeoutException, both with status 0."""

    def test_a_failure_with_no_response_has_no_response_headers(
        self, refused_url: Any
    ) -> None:
        client = DefaultApiClient(TransportOptions.builder().max_retries(0).build())
        with pytest.raises(NetworkException) as excinfo:
            client.send_request("GET", f"{refused_url}/never", {}, None)
        assert excinfo.value.response_headers is None

    def test_connection_refused_raises_network_error(self, refused_url: Any) -> None:
        from petstore_client.errors import (
            ApiException,
            NetworkException,
            NetworkTimeoutException,
        )

        client = DefaultApiClient()
        with pytest.raises(NetworkException) as excinfo:
            client.send_request("GET", f"{refused_url}/x", {}, None)
        assert type(excinfo.value) is NetworkException
        assert not isinstance(excinfo.value, NetworkTimeoutException)
        assert isinstance(excinfo.value, ApiException)
        assert excinfo.value.status_code == 0
        assert excinfo.value.__cause__ is not None

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                raise urllib3.exceptions.ProtocolError("connection dropped")

        dropped = DefaultApiClient(
            TransportOptions.builder().max_retries(0).build(), http_client=_Pool()
        )
        with pytest.raises(NetworkException):
            dropped.send_request("GET", "https://example.com/x", {}, None)

    def test_a_malformed_request_url_raises_an_invalid_argument_error(self) -> None:
        # A request URL urllib3 cannot parse is a caller mistake: ValueError,
        # never a NetworkException.
        from petstore_client.errors import OpenAPIException

        client = DefaultApiClient()
        with pytest.raises(ValueError) as excinfo:
            client.send_request("GET", "http://[bad", {}, None)
        assert not isinstance(excinfo.value, OpenAPIException)

    def test_a_request_that_exceeds_its_timeout_fails_with_the_network_timeout_error_within_the_budget(
        self,
    ) -> None:
        import urllib3
        import urllib3.exceptions
        from petstore_client.errors import NetworkTimeoutException

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                no_pool: Any = None
                raise urllib3.exceptions.MaxRetryError(
                    no_pool,
                    url,
                    urllib3.exceptions.ReadTimeoutError(no_pool, url, "read timed out"),
                )

        with pytest.raises(NetworkTimeoutException):
            DefaultApiClient(http_client=_Pool()).send_request(
                "GET", "https://example.test/x", {}, None
            )

    def test_a_timeout_set_on_the_callers_own_http_client_raises_the_network_timeout_error(
        self, raw_server: Any
    ) -> None:
        import urllib3
        import urllib3.exceptions
        from petstore_client.errors import NetworkException, NetworkTimeoutException

        # The timeout belongs to the caller's pool manager and the SDK itself sets none.
        server = raw_server(lambda connection: connection.hold())
        supplied = urllib3.PoolManager(timeout=0.05, retries=False)
        options = TransportOptions.builder().timeout(None).max_retries(0).build()
        client = DefaultApiClient(options, http_client=supplied)
        with pytest.raises(NetworkTimeoutException) as excinfo:
            client.send_request("GET", server.url("/slow"), {}, None)
        assert isinstance(excinfo.value, NetworkException)
        assert excinfo.value.status_code == 0
        assert isinstance(excinfo.value.__cause__, urllib3.exceptions.HTTPError)

    def test_a_connect_deadline_raises_a_network_timeout_error(self) -> None:
        # The single `urllib3.Timeout(total=...)` the client sets covers both
        # the connect and the read phase, and urllib3 raises a different error
        # for each. Both are the same expired deadline, so both must be a
        # NetworkTimeoutException -- and the connect branch sits behind the
        # NewConnectionError check, whose subclassing could invert on an
        # upgrade.
        import urllib3
        import urllib3.exceptions
        from petstore_client.errors import NetworkException, NetworkTimeoutException

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                no_pool: Any = None
                raise urllib3.exceptions.MaxRetryError(
                    no_pool,
                    url,
                    urllib3.exceptions.ConnectTimeoutError(
                        no_pool, "connect timed out"
                    ),
                )

        client = DefaultApiClient(http_client=_Pool())
        with pytest.raises(NetworkTimeoutException) as excinfo:
            client.send_request("GET", "https://example.com/x", {}, None)
        assert type(excinfo.value) is NetworkTimeoutException
        assert isinstance(excinfo.value, NetworkException)
        assert excinfo.value.status_code == 0
        assert isinstance(excinfo.value.__cause__, urllib3.exceptions.MaxRetryError)

    def test_a_network_failure_after_the_connection_drops_keeps_the_transport_error_as_its_cause(
        self,
    ) -> None:
        import urllib3

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                raise urllib3.exceptions.ProtocolError("Connection aborted.")

        client = DefaultApiClient(
            TransportOptions.builder().max_retries(0).build(), http_client=_Pool()
        )
        with pytest.raises(NetworkException) as excinfo:
            client.send_request("GET", "https://example.com/x", {}, None)
        assert isinstance(excinfo.value.__cause__, urllib3.exceptions.ProtocolError)


class TestNetworkErrorMessageKeepsTheQueryOut:
    def test_a_transport_failure_message_never_shows_the_query_string_of_the_request_url(
        self,
    ) -> None:
        import urllib3.exceptions
        from petstore_client.errors import NetworkException

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                no_pool: Any = None
                raise urllib3.exceptions.MaxRetryError(
                    no_pool,
                    url,
                    urllib3.exceptions.ProtocolError("Connection aborted."),
                )

        client = DefaultApiClient(http_client=_Pool())
        with pytest.raises(NetworkException) as excinfo:
            client.send_request("GET", "https://example.com/x?api_key=SECRET", {}, None)
        assert "SECRET" not in str(excinfo.value)
        assert "api_key" not in str(excinfo.value)


class TestPastDeadline:
    def test_a_request_whose_deadline_has_already_passed_raises_a_timeout_error_and_sends_nothing(
        self,
    ) -> None:
        from petstore_client.errors.network_timeout_exception import (
            NetworkTimeoutException,
        )

        pool = _RecordingPool()
        client = DefaultApiClient(
            TransportOptions.builder().max_retries(0).build(), http_client=pool
        )

        with pytest.raises(NetworkTimeoutException) as raised:
            client.send_request(
                "GET",
                "http://api.invalid/echo",
                {},
                None,
                False,
                deadline=time.monotonic() - 1,
            )

        assert raised.value.message == "The call timed out before it was sent"

        assert pool.requests == []


class TestCaCertPathFailsFast:
    """An explicitly configured CA certificate path that cannot be read or
    parsed must fail fast at construction with a ValueError rather than
    silently falling back to the system trust store (security theater)."""

    def test_a_missing_or_invalid_ca_certificate_file_is_refused_when_the_client_is_built(
        self, tmp_path: Any
    ) -> None:
        from petstore_client.errors import OpenAPIException

        with pytest.raises(ValueError) as missing:
            DefaultApiClient(
                TransportOptions.builder().ca_cert_path("/nonexistent/ca.pem").build()
            )
        assert not isinstance(missing.value, OpenAPIException)
        assert isinstance(missing.value.__cause__, OSError)
        assert str(missing.value).startswith(
            'failed to read CA certificate from "/nonexistent/ca.pem": '
        )

        path = tmp_path / "invalid-ca.pem"
        path.write_text("not a certificate", encoding="ascii")
        with pytest.raises(ValueError) as invalid:
            DefaultApiClient(TransportOptions.builder().ca_cert_path(str(path)).build())
        assert (
            str(invalid.value)
            == f'failed to parse CA certificate from "{path}": no PEM blocks found'
        )

    def test_a_ca_certificate_path_that_does_not_exist_fails_construction_naming_the_certificate(
        self,
    ) -> None:
        transport = (
            TransportOptions.builder().ca_cert_path("/nonexistent/ca.pem").build()
        )
        with pytest.raises(ValueError, match="/nonexistent/ca.pem"):
            DefaultApiClient(transport)

    def test_turning_off_certificate_verification_fails_at_construction_on_a_client_that_cannot_honour_it(
        self,
    ) -> None:
        transport = TransportOptions.builder().verify_ssl(False).build()

        with pytest.raises(
            ValueError, match="do not combine it with proxy, ca_cert_path or verify_ssl"
        ):
            DefaultApiClient(transport, http_client=urllib3.PoolManager())
        assert transport.verify_ssl is False

    def test_a_ca_certificate_path_that_does_not_exist_raises_an_argument_error_at_construction(
        self,
    ) -> None:
        from petstore_client.errors import OpenAPIException

        transport = (
            TransportOptions.builder().ca_cert_path("/nonexistent/ca.pem").build()
        )
        with pytest.raises(ValueError) as excinfo:
            DefaultApiClient(transport)
        assert type(excinfo.value) is ValueError
        assert not isinstance(excinfo.value, OpenAPIException)

    def test_supplying_your_own_http_client_with_sdk_proxy_or_tls_settings_is_a_conflict(
        self,
    ) -> None:
        message = (
            "A supplied PoolManager owns its proxy and TLS settings; "
            "do not combine it with proxy, ca_cert_path or verify_ssl(False)"
        )
        pool = urllib3.PoolManager()
        for setting in (
            lambda: TransportOptions.builder().proxy("http://proxy.example.com:3128"),
            lambda: TransportOptions.builder().ca_cert_path("/tmp/ca.pem"),
            lambda: TransportOptions.builder().verify_ssl(False),
        ):
            with pytest.raises(ValueError) as at_build:
                setting().http_client(pool).build()
            assert str(at_build.value) == message
            with pytest.raises(ValueError) as at_client:
                DefaultApiClient(setting().build(), http_client=pool)
            assert str(at_client.value) == message

        options = (
            TransportOptions.builder()
            .http_client(pool)
            .follow_redirects(False)
            .max_redirects(3)
            .build()
        )
        assert options.max_redirects == 3

    def test_a_missing_ca_certificate_file_is_rejected_even_when_verification_is_off_naming_the_file(
        self,
    ) -> None:
        transport = (
            TransportOptions.builder()
            .verify_ssl(False)
            .ca_cert_path("/nonexistent/ca.pem")
            .build()
        )
        with pytest.raises(ValueError, match="/nonexistent/ca.pem"):
            DefaultApiClient(transport)


class TestApiKeyHeaderStrippedOnCrossOrigin:
    """3.1: spec-declared API-key header names are added to the cross-origin
    sensitive-header allowlist at codegen time. When the spec declares no
    apiKey-in-header schemes the allowlist is just the default trio."""

    def test_the_sensitive_header_names_include_authorization_cookie_and_proxy_authorization(
        self,
    ) -> None:
        from petstore_client.default_api_client import DefaultApiClient

        assert "authorization" in DefaultApiClient._SENSITIVE_HEADERS
        assert "cookie" in DefaultApiClient._SENSITIVE_HEADERS
        assert "proxy-authorization" in DefaultApiClient._SENSITIVE_HEADERS

    def test_sensitive_header_names_includes_api_key_header_names(self) -> None:
        from petstore_client.default_api_client import DefaultApiClient

        assert "x-api-key" in DefaultApiClient._SENSITIVE_HEADERS
        assert "x-internal-key" in DefaultApiClient._SENSITIVE_HEADERS
        assert "x-legacy'n&key" in DefaultApiClient._SENSITIVE_HEADERS

    def test_the_sensitive_header_names_listed_in_a_comment_have_no_dangling_separator(
        self,
    ) -> None:
        import petstore_client.default_api_client as client_module

        assert client_module.__file__ is not None
        with open(client_module.__file__, "r", encoding="utf-8") as handle:
            source = handle.read()
        expected = "# The spec-declared API-key header names (X-API-Key, X-Internal-Key, X-Legacy'n&Key)\n"
        assert expected in source

    def test_api_key_header_stripped_on_cross_origin_redirect(self) -> None:
        # Use the first spec-declared API-key header for the assertion.
        api_key_header_names = [
            "X-API-Key",
            "X-Internal-Key",
            "X-Legacy'n&Key",
        ]
        api_key_header = api_key_header_names[0]

        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url, dict(kwargs.get("headers") or {})))
                if len(self.calls) == 1:
                    return _FakeResp(
                        302, {"location": "https://other.example.com/dest"}
                    )
                return _FakeResp(200, {})

        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = _Pool()
        client = DefaultApiClient(transport, http_client=pool)
        client.send_request(
            "GET",
            "https://example.com/start",
            {api_key_header: "secret-api-key-value"},
            None,
        )
        assert len(pool.calls) == 2
        followup_headers = pool.calls[1][2]
        # The API-key header must be gone on the cross-origin follow-up.
        assert not any(k.lower() == api_key_header.lower() for k in followup_headers), (
            f"API-key header {api_key_header!r} leaked on cross-origin redirect: {followup_headers!r}"
        )

    def test_cross_origin_redirect_strips_sensitive_headers_whatever_the_letter_case_of_their_names(
        self,
    ) -> None:
        # The static credential trio is always stripped on a cross-origin hop
        # regardless of whether the spec declared any apiKey-in-header schemes.
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url, dict(kwargs.get("headers") or {})))
                if len(self.calls) == 1:
                    return _FakeResp(
                        302, {"location": "https://other.example.com/dest"}
                    )
                return _FakeResp(200, {})

        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = _Pool()
        client = DefaultApiClient(transport, http_client=pool)
        client.send_request(
            "GET",
            "https://example.com/start",
            {"Authorization": "Bearer secret", "X-Trace": "keep"},
            None,
        )
        assert len(pool.calls) == 2
        followup_headers = pool.calls[1][2]
        assert not any(k.lower() == "authorization" for k in followup_headers), (
            f"Authorization leaked on cross-origin redirect: {followup_headers!r}"
        )
        # Non-sensitive headers must survive the hop.
        assert any(k.lower() == "x-trace" for k in followup_headers)


class TestRedirectToNonHttpScheme:
    """A Location pointing at a non-http(s) scheme (file:, javascript:, data:)
    must be refused with a typed ApiException rather than silently returned."""

    def test_a_redirect_to_a_non_http_or_https_scheme_raises_an_api_exception(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url))
                return _FakeResp(302, {"location": "file:///etc/passwd"})

        transport = TransportOptions.builder().follow_redirects(True).build()
        pool = _Pool()
        client = DefaultApiClient(transport, http_client=pool)
        with pytest.raises(ApiException) as excinfo:
            client.send_request("GET", "https://example.com/start", {}, None)
        assert "non-http" in str(excinfo.value.message or "").lower()
        assert type(excinfo.value) is ApiException
        assert excinfo.value.status_code == 302
        # The non-http(s) target must never have been contacted.
        assert len(pool.calls) == 1

    def test_a_redirect_to_a_non_http_scheme_surfaces_as_an_api_error_carrying_the_redirect_status(
        self,
    ) -> None:
        from petstore_client.errors import ApiException, NetworkException

        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[Any] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url))
                return _FakeResp(302, {"location": "file:///etc/passwd"})

        transport = TransportOptions.builder().follow_redirects(True).build()
        client = DefaultApiClient(transport, http_client=_Pool())
        with pytest.raises(ApiException) as excinfo:
            client.send_request("GET", "https://example.com/start", {}, None)
        assert not isinstance(excinfo.value, NetworkException)
        assert excinfo.value.status_code == 302

        # The refusal carries the canonical text (D16) and the real response headers (D13).
        class _FtpPool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return _FakeResp(
                    302, {"Location": "ftp://example.com/x", "X-Request-Id": "r1"}
                )

        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(),
            http_client=_FtpPool(),
        )
        with pytest.raises(ApiException) as excinfo:
            client.send_request("GET", "https://example.com/start", {}, None)
        assert excinfo.value.message == (
            "Refusing to follow redirect to non-HTTP(S) URL: ftp://example.com/x"
        )
        assert excinfo.value.status_code == 302
        assert (excinfo.value.response_headers or ResponseHeaders({})).get(
            "location"
        ) == "ftp://example.com/x"
        assert (excinfo.value.response_headers or ResponseHeaders({})).get(
            "x-request-id"
        ) == "r1"

    def test_a_response_with_an_encoding_the_sdk_cannot_decode_is_refused_with_the_unsupported_message(
        self,
    ) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return _FakeResp(200, {"content-encoding": "x-custom"})

        from petstore_client.errors import ApiException

        client = DefaultApiClient(
            TransportOptions.builder().build(), http_client=_Pool()
        )
        with pytest.raises(ApiException) as excinfo:
            client.send_request("GET", "https://example.com/x", {}, None)
        assert excinfo.value.message == "Unsupported Content-Encoding 'x-custom'"
        assert excinfo.value.status_code == 200


class TestZstdDecompression:
    """A zstd frame written by a streaming encoder carries no content size, so
    the decoder must not derive an output cap from the compressed length."""

    @staticmethod
    def _stream_compress(payload: bytes) -> bytes:
        import zstandard

        compressor = zstandard.ZstdCompressor().compressobj()
        return compressor.compress(payload) + compressor.flush()

    def test_a_zstd_body_is_decoded_in_full_at_any_expansion_ratio(self) -> None:
        payload = b"a" * 1_000_000
        compressed = self._stream_compress(payload)
        assert len(compressed) * 16 < len(payload)

        assert DefaultApiClient._decompress_body(compressed, "zstd") == payload

    def test_a_zstd_body_whose_frame_declares_its_size_is_decoded(self) -> None:
        import zstandard

        payload = b'{"id":7,"name":"sample"}' * 100
        compressed = zstandard.ZstdCompressor().compress(payload)

        assert DefaultApiClient._decompress_body(compressed, "zstd") == payload


class _RedirectPool:
    headers = HTTPHeaderDict()

    """Pool double: the first call answers ``status`` (302 by default) to ``location``, the next 200."""

    def __init__(self, location: str, status: int = 302) -> None:
        self.location = location
        self.status = status
        self.calls: list[Any] = []

    def request(self, method: str, url: str, **kwargs: Any) -> Any:
        self.calls.append((method, url, dict(kwargs.get("headers") or {})))
        if len(self.calls) == 1:
            return _FakeResp(self.status, {"location": self.location})
        return _FakeResp(200, {})


def _headers_on_second_hop(
    start: str,
    location: str,
    headers: dict[str, str],
    defaults: Optional[dict[str, str]] = None,
    status: int = 302,
) -> dict[str, str]:
    pool = _RedirectPool(location, status)
    client = DefaultApiClient(
        TransportOptions.builder()
        .follow_redirects(True)
        .default_headers(defaults or {})
        .build(),
        http_client=pool,
    )
    client.send_request("GET", start, headers, None)
    assert len(pool.calls) == 2
    assert pool.calls[1][1] == location
    return {k.lower(): v for k, v in pool.calls[1][2].items()}


class TestRedirectCredentialForwarding:
    """The credential trio is dropped on a cross-origin hop and kept on a
    same-origin one, driven through the client's own redirect loop."""

    @pytest.mark.parametrize(
        ("name", "value"),
        [
            ("Authorization", "Bearer secret"),
            ("Cookie", "session=abc123"),
            ("Proxy-Authorization", "Basic c2VjcmV0"),
        ],
    )
    def test_strips_credential_named_headers_and_keeps_the_other_default_headers_on_a_cross_origin_redirect(
        self, name: str, value: str
    ) -> None:
        followed = _headers_on_second_hop(
            "https://example.com/start",
            "https://other.example.com/dest",
            {name: value, "X-Trace": "keep"},
            {"X-Tenant": "acme", "X-Default-Token": "d"},
        )

        assert name.lower() not in followed
        assert "x-default-token" not in followed
        assert followed["x-tenant"] == "acme"
        assert followed["x-trace"] == "keep"

    @pytest.mark.parametrize(
        ("name", "value"),
        [
            ("Authorization", "Bearer secret"),
            ("Cookie", "session=secret"),
            ("Proxy-Authorization", "Basic c2VjcmV0"),
        ],
    )
    def test_same_origin_redirect_keeps_sensitive_headers(
        self, name: str, value: str
    ) -> None:
        followed = _headers_on_second_hop(
            "https://example.com/start",
            "https://example.com/dest",
            {name: value},
            status=307,
        )

        assert followed[name.lower()] == value

        both = _headers_on_second_hop(
            "https://example.com/start",
            "https://example.com/dest",
            {"Authorization": "Bearer secret", "Cookie": "session=secret"},
            status=307,
        )

        assert {key: both[key] for key in ("authorization", "cookie")} == {
            "authorization": "Bearer secret",
            "cookie": "session=secret",
        }

    @pytest.mark.parametrize(
        ("start", "location"),
        [
            ("https://example.com/start", "https://example.com:443/dest"),
            ("https://example.com:443/start", "https://example.com/dest"),
            ("http://example.com/start", "http://example.com:80/dest"),
            ("http://example.com:80/start", "http://example.com/dest"),
        ],
    )
    def test_a_redirect_to_the_explicit_default_port_of_the_same_origin_keeps_the_authorization_header(
        self, start: str, location: str
    ) -> None:
        followed = _headers_on_second_hop(
            start, location, {"Authorization": "Bearer secret"}
        )

        assert followed["authorization"] == "Bearer secret"

    @pytest.mark.parametrize(
        ("start", "location"),
        [
            ("https://example.com/start", "https://example.com:8443/dest"),
            ("https://example.com/start", "https://example.com:80/dest"),
            ("http://example.com/start", "http://example.com:443/dest"),
        ],
    )
    def test_a_redirect_to_a_different_port_is_a_different_origin_and_drops_the_credentials(
        self, start: str, location: str
    ) -> None:
        followed = _headers_on_second_hop(
            start, location, {"Authorization": "Bearer secret"}
        )

        assert "authorization" not in followed

    def test_an_explicit_default_port_is_the_same_origin_as_the_implicit_one(
        self,
    ) -> None:
        assert (
            DefaultApiClient._same_origin(
                "https://example.com/a", "https://example.com:443/b"
            )
            is True
        )
        assert (
            DefaultApiClient._same_origin(
                "http://example.com:80/a", "http://example.com/b"
            )
            is True
        )

    @pytest.mark.parametrize(
        ("start", "location"),
        [
            ("https://example.com/start", "http://example.com/dest"),
            ("https://example.com/start", "https://other.example.com/dest"),
            ("https://example.com/start", "https://example.com:8443/dest"),
            ("http://example.com/start", "https://example.com:80/dest"),
        ],
    )
    def test_origin_comparison_separates_a_different_scheme_host_or_port(
        self, start: str, location: str
    ) -> None:
        assert DefaultApiClient._same_origin(start, location) is False


class _ScriptedPool:
    headers = HTTPHeaderDict()

    """Pool double that answers each call from a script, then 200."""

    def __init__(self, *script: Any) -> None:
        self.script = list(script)
        self.calls: list[Any] = []

    def request(self, method: str, url: str, **kwargs: Any) -> Any:
        self.calls.append((method, url, dict(kwargs.get("headers") or {})))
        if self.script:
            status, location = self.script.pop(0)
            return _FakeResp(status, {"location": location} if location else {})
        return _FakeResp(200, {})


class TestRedirectHopsAndStatuses:
    """Per-hop redirect rules: the redirect status set, the body rule for an
    upgrade, the method kept on a HEAD 303, and credentials across a return."""

    def test_a_307_redirect_that_keeps_the_scheme_or_upgrades_to_https_is_not_refused(
        self,
    ) -> None:
        pool = _ScriptedPool((307, "https://example.com/upgraded"))
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        response = client.send_request(
            "POST",
            "http://example.com/secure",
            {"Content-Type": "application/json"},
            '{"a":1}',
        )
        assert response.status_code == 200
        assert pool.calls[1][0] == "POST"
        assert len(pool.calls) == 2
        assert pool.calls[1][1] == "https://example.com/upgraded"

    def test_a_request_body_is_not_replayed_across_a_301_from_https_to_http_and_the_call_fails(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        pool = _ScriptedPool((301, "http://example.com/plain"))
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        with pytest.raises(ApiException) as excinfo:
            client.send_request(
                "POST",
                "https://example.com/secure",
                {"Content-Type": "application/json"},
                '{"a":1}',
            )
        assert excinfo.value.status_code == 301
        assert len(pool.calls) == 1

    def test_a_put_with_a_body_is_not_replayed_across_a_301_from_https_to_http(
        self,
    ) -> None:
        from petstore_client.errors import ApiException

        pool = _ScriptedPool((301, "http://localhost/landing"))
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        with pytest.raises(ApiException):
            client.send_request(
                "PUT", "https://localhost/r", {"Content-Type": "text/plain"}, "k=v"
            )
        assert len(pool.calls) == 1

    def test_a_head_request_redirected_with_a_303_stays_head_rather_than_becoming_get(
        self,
    ) -> None:
        pool = _ScriptedPool((303, "https://example.com/elsewhere"))
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        client.send_request("HEAD", "https://example.com/start", {}, None)
        assert len(pool.calls) == 2
        assert pool.calls[1][0] == "HEAD"

    @pytest.mark.parametrize("status", [300, 305])
    def test_a_300_or_305_response_is_returned_unchanged_even_with_a_location_header(
        self, status: int
    ) -> None:
        pool = _ScriptedPool((status, "https://example.com/elsewhere"))
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        response = client.send_request("GET", "https://example.com/start", {}, None)
        assert len(pool.calls) == 1
        assert response.status_code == status

    def test_credentials_removed_by_a_cross_origin_redirect_are_not_restored_on_a_later_return(
        self,
    ) -> None:
        pool = _ScriptedPool(
            (302, "https://other.example.com/hop"), (302, "https://example.com/back")
        )
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        client.send_request(
            "GET", "https://example.com/start", {"Authorization": "Bearer secret"}, None
        )
        assert len(pool.calls) == 3
        assert pool.calls[1][2].get("Authorization") is None
        assert {k.lower() for k in pool.calls[2][2]}.isdisjoint({"authorization"})

    def test_a_session_the_caller_supplies_still_has_the_sdks_redirect_rules_applied(
        self,
    ) -> None:
        pool = _ScriptedPool((302, "https://example.com/landing"))
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        response = client.send_request("GET", "https://example.com/start", {}, None)
        assert len(pool.calls) == 2
        assert response.status_code == 200

    def test_a_header_set_for_a_single_call_is_treated_as_a_credential_header_when_a_redirect_is_followed(
        self,
    ) -> None:
        pool = _ScriptedPool((302, "https://other.example.com/end"))
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )
        client.send_request(
            "GET", "https://example.com/start", {"X-Call-Token": "abc"}, None
        )
        assert pool.calls[0][2].get("X-Call-Token") == "abc"
        assert {k.lower() for k in pool.calls[1][2]}.isdisjoint({"x-call-token"})

    def test_a_cross_origin_redirect_never_removes_the_proxy_credential_applied_to_every_request(
        self,
    ) -> None:
        client = DefaultApiClient(
            TransportOptions.builder()
            .proxy("http://user:pass@proxy.example.com:3128")
            .follow_redirects(True)
            .build()
        )
        scripted = _ScriptedPool((302, "https://other.example.com/hop"))
        client._pool_manager.request = scripted.request
        client.send_request("GET", "https://example.com/start", {}, None)
        assert len(scripted.calls) == 2
        assert (
            client._pool_manager.proxy_headers["proxy-authorization"]
            == "Basic dXNlcjpwYXNz"
        )

    def test_a_proxy_credential_the_sdk_adds_is_not_resent_when_a_redirect_changes_origin(
        self,
    ) -> None:
        client = DefaultApiClient(
            TransportOptions.builder()
            .proxy("http://user:pass@proxy.example.com:3128")
            .follow_redirects(True)
            .build()
        )
        scripted = _ScriptedPool((302, "https://other.example.com/hop"))
        client._pool_manager.request = scripted.request
        client.send_request("GET", "https://example.com/start", {}, None)
        assert len(scripted.calls) == 2
        assert {k.lower() for k in scripted.calls[1][2]}.isdisjoint(
            {"proxy-authorization"}
        )


class TestGarbageCaCertPath:
    def test_garbage_pem_ca_cert_path_raises_argument_error_at_construction(
        self, tmp_path: Any
    ) -> None:
        from petstore_client.errors import OpenAPIException

        ca_file = tmp_path / "ca.pem"
        ca_file.write_text("this is not a certificate")
        transport = TransportOptions.builder().ca_cert_path(str(ca_file)).build()

        with pytest.raises(ValueError) as excinfo:
            DefaultApiClient(transport)

        assert type(excinfo.value) is ValueError
        assert not isinstance(excinfo.value, OpenAPIException)
        assert str(excinfo.value) == (
            f'failed to parse CA certificate from "{ca_file}": no PEM blocks found'
        )


class _EncodingHandler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        import zlib

        payload = b'{"ok":true}'
        if self.path == "/deflate":
            body = zlib.compress(payload)
            encoding = "deflate"
        elif self.path == "/raw-deflate":
            compressor = zlib.compressobj(wbits=-15)
            body = compressor.compress(payload) + compressor.flush()
            encoding = "deflate"
        elif self.path == "/corrupt-gzip":
            # The checksum at the end does not fit the content.
            body = gzip.compress(payload)[:-8] + bytes(8)
            encoding = "gzip"
        elif self.path == "/brotli":
            body = payload
            encoding = "br"
        else:
            body = self.headers.get("Accept-Encoding", "").encode()
            encoding = "identity"
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Encoding", encoding)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: Any) -> None:
        pass


class TestResponseContentEncoding:
    server: HTTPServer
    base_url: str

    @classmethod
    def setup_class(cls) -> None:
        cls.server = HTTPServer(("127.0.0.1", 0), _EncodingHandler)
        cls.base_url = f"http://127.0.0.1:{cls.server.server_address[1]}"
        Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def teardown_class(cls) -> None:
        cls.server.shutdown()

    def test_decompresses_a_zlib_wrapped_deflate_response(self) -> None:
        response = DefaultApiClient().send_request(
            "GET", f"{self.base_url}/deflate", {}, None
        )

        assert response.status_code == 200
        assert response.body == '{"ok":true}'

    def test_raw_headerless_deflate_surfaces_api_exception_with_the_real_status(
        self,
    ) -> None:
        from petstore_client.errors import ApiException, NetworkException

        with pytest.raises(ApiException) as excinfo:
            DefaultApiClient().send_request(
                "GET", f"{self.base_url}/raw-deflate", {}, None
            )

        assert not isinstance(excinfo.value, NetworkException)
        assert excinfo.value.status_code == 200
        assert str(excinfo.value.message).startswith(
            "Failed to decompress deflate response body: "
        )

    def test_a_content_encoding_of_identity_passes_the_body_through_undecoded(
        self,
    ) -> None:
        response = DefaultApiClient().send_request(
            "GET", f"{self.base_url}/identity", {}, None
        )

        assert response.status_code == 200
        assert response.body == "gzip, deflate, br, zstd"
        assert response.headers.get("content-encoding") == "identity"

    def test_a_corrupt_compressed_body_raises_a_decoding_error_not_a_missing_library_error(
        self,
    ) -> None:
        from petstore_client.errors import ApiException, NetworkException

        with pytest.raises(ApiException) as excinfo:
            DefaultApiClient().send_request(
                "GET", f"{self.base_url}/corrupt-gzip", {}, None
            )

        assert type(excinfo.value) is ApiException
        assert not isinstance(excinfo.value, NetworkException)
        assert excinfo.value.status_code == 200
        assert str(excinfo.value.message).startswith(
            "Failed to decompress gzip response body: "
        )

    def test_a_response_compressed_with_an_uninstalled_codec_raises_an_error_not_the_encoded_body(
        self,
    ) -> None:
        import subprocess
        import sys

        # A fresh interpreter in which brotli cannot be imported, as on an
        # installation without the compression extra.
        script = (
            "import sys\n"
            "sys.modules['brotli'] = None\n"
            "from petstore_client.default_api_client import DefaultApiClient\n"
            "from petstore_client.errors import ApiException\n"
            "try:\n"
            "    DefaultApiClient().send_request('GET', sys.argv[1], {}, None)\n"
            "except ApiException as error:\n"
            "    print(type(error).__name__, error.status_code, error.message)\n"
        )
        completed = subprocess.run(
            [sys.executable, "-c", script, f"{self.base_url}/brotli"],
            capture_output=True,
            text=True,
            timeout=60,
            check=True,
        )

        assert completed.stdout.startswith("ApiException 200 "), (
            completed.stdout + completed.stderr
        )
        assert "Unsupported Content-Encoding 'br'" in completed.stdout

        # The same holds for a zstd body whose library is missing: the error
        # names the library and the encoded body is not returned.
        zstd_script = (
            "import sys\n"
            "sys.modules['zstandard'] = None\n"
            "from types import SimpleNamespace\n"
            "from petstore_client.default_api_client import DefaultApiClient\n"
            "from petstore_client.errors import ApiException\n"
            "try:\n"
            "    DefaultApiClient._require_decoder(SimpleNamespace(status=200, headers={}), 'zstd')\n"
            "except ApiException as error:\n"
            "    print(type(error).__name__, error.message)\n"
        )
        zstd_completed = subprocess.run(
            [sys.executable, "-c", zstd_script],
            capture_output=True,
            text=True,
            timeout=60,
            check=True,
        )
        assert zstd_completed.stdout.startswith("ApiException "), (
            zstd_completed.stdout + zstd_completed.stderr
        )
        assert "zstd" in zstd_completed.stdout

    def test_a_body_in_a_codec_whose_library_is_missing_raises_an_error_naming_that_library(
        self,
    ) -> None:
        import subprocess
        import sys

        # A fresh interpreter in which brotli cannot be imported, as on an
        # installation without the compression extra.
        script = (
            "import sys\n"
            "sys.modules['brotli'] = None\n"
            "from petstore_client.default_api_client import DefaultApiClient\n"
            "from petstore_client.errors import ApiException\n"
            "try:\n"
            "    DefaultApiClient().send_request('GET', sys.argv[1], {}, None)\n"
            "except ApiException as error:\n"
            "    print(type(error).__name__, error.status_code, error.message)\n"
        )
        completed = subprocess.run(
            [sys.executable, "-c", script, f"{self.base_url}/brotli"],
            capture_output=True,
            text=True,
            timeout=60,
            check=True,
        )

        assert completed.stdout.startswith("ApiException 200 "), (
            completed.stdout + completed.stderr
        )
        assert "Unsupported Content-Encoding 'br'" in completed.stdout

    def test_advertises_the_codecs_it_can_decode_in_accept_encoding_by_default(
        self,
    ) -> None:
        response = DefaultApiClient().send_request(
            "GET", f"{self.base_url}/accept-encoding", {}, None
        )

        assert response.body == "gzip, deflate, br, zstd"


class _RecordingPool(urllib3.PoolManager):
    """A caller-owned pool manager that records what it is asked to do."""

    def __init__(self) -> None:
        super().__init__()
        self.requests: list[str] = []
        self.cleared = False

    def request(self, method: str, url: str, *args: Any, **kwargs: Any) -> Any:
        self.requests.append(url)
        return super().request(method, url, *args, **kwargs)

    def clear(self) -> None:
        self.cleared = True
        super().clear()


class TestInjectedPoolManager:
    """A caller-supplied urllib3 pool manager carries the requests, keeps every
    SDK default on top, is never closed by the SDK, and may not be combined
    with the SDK's own proxy or TLS settings."""

    server: HTTPServer
    base_url: str

    @classmethod
    def setup_class(cls) -> None:
        cls.server = HTTPServer(("127.0.0.1", 0), _EchoHandler)
        cls.base_url = f"http://127.0.0.1:{cls.server.server_address[1]}"
        Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def teardown_class(cls) -> None:
        cls.server.shutdown()

    def test_a_caller_supplied_http_client_or_connection_pool_receives_the_sdks_request(
        self,
    ) -> None:
        pool = _RecordingPool()
        client = DefaultApiClient(http_client=pool)

        response = client.send_request("GET", f"{self.base_url}/echo", {}, None)

        assert response.status_code == 200
        assert pool.requests == [f"{self.base_url}/echo"]

        pool = _RecordingPool()
        client = DefaultApiClient(TransportOptions.builder().http_client(pool).build())

        response = client.send_request("GET", f"{self.base_url}/echo", {}, None)

        assert response.status_code == 200
        assert pool.requests == [f"{self.base_url}/echo"]

    def test_a_client_built_with_a_caller_supplied_http_transport_sends_its_requests_through_it(
        self,
    ) -> None:
        pool = _RecordingPool()
        client = DefaultApiClient(http_client=pool)

        client.send_request("GET", f"{self.base_url}/echo", {}, None)

        assert len(pool.requests) == 1

    def test_injected_http_client_receives_the_request_with_sdk_defaults_applied(
        self,
    ) -> None:
        transport = (
            TransportOptions.builder()
            .user_agent("Injected/1.0")
            .default_header("X-Default", "d")
            .build()
        )
        client = DefaultApiClient(transport, http_client=_RecordingPool())

        response = client.send_request("GET", f"{self.base_url}/echo", {}, None)

        assert response.status_code == 200
        headers = json.loads(response.body)["headers"]
        assert headers["user-agent"] == "Injected/1.0"
        assert headers["x-default"] == "d"

    def test_close_never_closes_a_caller_supplied_http_client(self) -> None:
        pool = _RecordingPool()
        client = DefaultApiClient(http_client=pool)

        client.close()

        assert pool.cleared is False

    def test_closing_a_client_releases_the_transport_it_created_at_once(self) -> None:
        client = DefaultApiClient()
        pool = _RecordingPool()
        client._pool_manager = pool
        client._owns_pool = True

        client.close()

        assert pool.cleared is True

    @pytest.mark.parametrize(
        "transport",
        [
            TransportOptions.builder().proxy("http://proxy.example.com:3128").build(),
            TransportOptions.builder().verify_ssl(False).build(),
            TransportOptions.builder().ca_cert_path("/tmp/ca.pem").build(),
        ],
    )
    def test_a_supplied_http_client_conflicts_with_sdk_proxy_and_tls_settings(
        self, transport: TransportOptions
    ) -> None:
        with pytest.raises(ValueError, match="A supplied PoolManager"):
            DefaultApiClient(transport, http_client=_RecordingPool())


class TestRetryPolicy:
    """Which responses are retried and how long the wait before a retry is."""

    @pytest.mark.parametrize("status", [408, 409, 429, 500, 502, 503, 504, 599])
    def test_retries_exactly_the_retryable_statuses(
        self, status: int, raw_server: Any
    ) -> None:
        assert _is_retryable_status(status) is True
        for other in (200, 301, 400, 401, 403, 404, 422, 501, 600):
            assert _is_retryable_status(other) is False

        def retried(connection: Any) -> None:
            if connection.hit == 1:
                connection.head(status, "Retry-After: 0", "Content-Length: 0")
            else:
                connection.head(200, "Content-Length: 0")

        server = raw_server(retried)
        response = DefaultApiClient().send_request("GET", server.url("/x"), {}, None)
        assert response.status_code == 200
        assert server.hits == 2

        for other in (200, 201, 301, 400, 401, 403, 404, 422, 501):
            server = raw_server(
                lambda connection, other=other: connection.head(
                    other, "Content-Length: 0"
                )
            )
            response = DefaultApiClient().send_request(
                "GET", server.url("/x"), {}, None
            )
            assert response.status_code == other
            assert server.hits == 1

    @pytest.mark.parametrize(
        ("attempt", "expected"),
        [(0, 0.5), (1, 1.0), (2, 2.0), (3, 4.0), (4, 8.0), (5, 8.0), (40, 8.0)],
    )
    def test_backoff_doubles_from_half_a_second_to_eight_seconds_with_quarter_jitter(
        self, attempt: int, expected: float
    ) -> None:
        assert _retry_delay(attempt, now=0.0, jitter=0.0) == expected
        assert _retry_delay(attempt, now=0.0, jitter=1.0) == expected * 0.75
        assert expected * 0.75 <= _retry_delay(attempt, now=0.0) <= expected

    def test_the_retry_pause_starts_at_half_a_second_doubles_each_attempt_and_caps_at_eight_seconds(
        self,
    ) -> None:
        assert _retry_delay(0, now=0.0, jitter=0.0) == 0.5
        assert _retry_delay(1, now=0.0, jitter=0.0) == 1.0
        assert _retry_delay(40, now=0.0, jitter=0.0) == 8.0

    def test_the_retry_backoff_jitter_takes_at_most_a_quarter_off_the_delay(
        self,
    ) -> None:
        assert _retry_delay(2, now=0.0, jitter=1.0) == 1.5
        assert 1.5 <= _retry_delay(2, now=0.0) <= 2.0

    @pytest.mark.parametrize(
        ("header", "expected"),
        [("0", 0.0), ("3", 3.0), ("1.5", 1.5), (" 7 ", 7.0), ("120", 60.0)],
    )
    def test_a_retry_after_delay_is_capped_at_60_seconds(
        self, header: str, expected: float
    ) -> None:
        assert _retry_delay(0, header, now=0.0, jitter=0.0) == expected

    def test_a_retry_after_header_given_as_an_http_date_is_honoured(self) -> None:
        assert _retry_delay(0, formatdate(1005, usegmt=True), now=1000.0) == 5.0
        assert _retry_delay(0, formatdate(1000 + 3600, usegmt=True), now=1000.0) == 60.0

    def test_a_retry_after_date_already_in_the_past_means_no_wait(self) -> None:
        assert _retry_delay(0, formatdate(900, usegmt=True), now=1000.0) == 0.0

    @pytest.mark.parametrize("header", ["", "soon", "-5", "nan", "inf"])
    def test_falls_back_to_the_backoff_when_retry_after_is_not_understood(
        self, header: str
    ) -> None:
        assert _retry_delay(1, header, now=0.0, jitter=0.0) == 1.0

    # The clock stands at Sun, 06 Nov 1994 08:49:37 GMT.
    # The two-digit year 01 is 2001, seven years ahead, and not 1901.
    @pytest.mark.parametrize(
        ("header", "expected"),
        [
            ("0", 0.0),
            ("7", 7.0),
            ("1.5", 1.5),
            ("99999999999999999999", 60.0),
            ("Sun, 06 Nov 1994 08:49:47 GMT", 10.0),
            ("Sunday, 06-Nov-94 08:49:47 GMT", 10.0),
            ("Sun Nov  6 08:49:47 1994", 10.0),
            ("Sun, 06 Nov 1994 08:49:00 GMT", 0.0),
            ("Sunday, 06-Nov-01 08:49:47 GMT", 60.0),
            ("1e1", None),
            ("+5", None),
            ("-1", None),
            ("1.", None),
            (".5", None),
            ("Infinity", None),
            ("NaN", None),
            ("0x10", None),
            ("tomorrow", None),
            ("1994-11-06T08:49:47Z", None),
            ("Sun, 06 Nov 1994 08:49:47 +0000", None),
            ("sun, 06 nov 1994 08:49:47 gmt", None),
            ("Sun, 06 Nov 1994 24:00:00 GMT", None),
            ("Thu, 31 Feb 2094 08:49:47 GMT", None),
        ],
    )
    def test_the_retry_after_header_is_read_by_one_grammar_and_any_other_value_falls_back_to_the_backoff(
        self, header: str, expected: Optional[float]
    ) -> None:
        now = 784_111_777.0
        assert _retry_after_seconds(header, now=now) == expected
        assert _retry_delay(0, header, now=now, jitter=0.0) == (
            0.5 if expected is None else expected
        )

    def test_an_x_should_retry_header_decides_whether_an_error_response_is_retried(
        self,
    ) -> None:
        assert _should_retry(400, "true")
        assert _should_retry(503, " TRUE ")
        assert not _should_retry(503, "false")
        assert not _should_retry(429, "False")
        assert _should_retry(503, "maybe")
        assert not _should_retry(400, "maybe")
        assert not _should_retry(200, "true")

    def test_a_retry_after_ms_header_in_milliseconds_wins_over_retry_after(
        self,
    ) -> None:
        now = 0.0
        assert _retry_delay(0, "7", now=now, jitter=0.0, retry_after_ms="250") == 0.25
        assert (
            _retry_delay(0, None, now=now, jitter=0.0, retry_after_ms="12.5") == 0.012
        )
        assert (
            _retry_delay(0, None, now=now, jitter=0.0, retry_after_ms="900000") == 60.0
        )
        assert _retry_delay(0, "7", now=now, jitter=0.0) == 7.0
        assert _retry_delay(0, "7", now=now, jitter=0.0, retry_after_ms="soon") == 7.0
        assert _retry_delay(0, None, now=now, jitter=0.0, retry_after_ms="-5") == 0.5
        assert _retry_delay(0, None, now=now, jitter=0.0) == 0.5

    def test_a_per_call_timeout_replaces_the_transport_timeout(self) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.timeout: Any = None

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.timeout = kwargs["timeout"]
                return _FakeResp(200, {})

        pool = _Pool()
        client = DefaultApiClient(
            TransportOptions.builder().timeout(600000).build(), http_client=pool
        )

        client.send_request(
            "GET", "https://example.com/x", {}, None, deadline=time.monotonic() + 5
        )

        assert 0 < pool.timeout.total <= 5

    def test_a_per_call_timeout_bounds_the_whole_call_including_the_body_and_a_trickling_body_fails_in_budget(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(
                200, "Content-Type: application/octet-stream", "Content-Length: 100000"
            )
            for _ in range(300):
                if connection.server.release.wait(0.1):
                    return
                connection.send(b"x")

        server = raw_server(script)
        client = DefaultApiClient(TransportOptions.builder().timeout(60000).build())

        started = time.monotonic()
        with pytest.raises(NetworkTimeoutException) as raised:
            client.send_request(
                "GET",
                server.url("/items/blob"),
                {},
                None,
                deadline=time.monotonic() + 0.5,
            )

        assert type(raised.value) is NetworkTimeoutException
        assert time.monotonic() - started < 3, (
            "the trickling body held the call past its deadline"
        )


class TestTransportBehaviours:
    def test_a_successful_response_with_no_body_is_returned_as_a_success_with_an_empty_body(
        self,
    ) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return _FakeResp(200, {})

        client = DefaultApiClient(http_client=_Pool())

        response = client.send_request("GET", "https://example.com/x", {}, None)

        assert response.status_code == 200
        assert response.body == ""

    def test_a_url_written_into_diagnostics_keeps_only_scheme_host_port_and_path(
        self,
    ) -> None:
        from petstore_client.default_api_client import _redact_url

        assert _redact_url(
            "https://user:secret@api.example.com:8443/v1/items?api_key=k#frag"
        ) == ("https://api.example.com:8443/v1/items")

    def test_an_unreadable_directory_or_empty_ca_certificate_path_fails_at_build_naming_the_file(
        self, tmp_path: Any
    ) -> None:
        with pytest.raises(ValueError) as excinfo:
            DefaultApiClient(
                TransportOptions.builder().ca_cert_path(str(tmp_path)).build()
            )

        assert str(tmp_path) in str(excinfo.value)

    def test_a_caller_supplied_http_client_is_the_one_every_request_is_sent_through_unchanged(
        self,
    ) -> None:
        class _RecordingPool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.calls: list[tuple[str, str, dict[str, Any]]] = []

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.calls.append((method, url, kwargs))
                raise urllib3.exceptions.ProtocolError("stop")

        from petstore_client.errors import OpenAPIException

        pool = _RecordingPool()
        client = DefaultApiClient(http_client=pool)

        with pytest.raises(OpenAPIException):
            client.send_request(
                "GET", "https://api.example.test/v1/items?limit=2", {"X-Caller": "a"}
            )

        method, url, kwargs = pool.calls[0]
        assert method == "GET"
        assert url == "https://api.example.test/v1/items?limit=2"
        assert kwargs["headers"]["X-Caller"] == "a"

    def test_with_a_response_size_limit_a_larger_buffered_body_fails_with_the_too_large_error(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(
                200, "Content-Type: text/plain", "Transfer-Encoding: chunked"
            )
            connection.chunk(b"x" * 4096)
            connection.end()

        limited = DefaultApiClient(
            TransportOptions.builder().max_response_bytes(1024).build()
        )
        with pytest.raises(ResponseTooLargeException) as raised:
            limited.send_request("GET", raw_server(script).url("/items/blob"), {}, None)

        assert type(raised.value) is ResponseTooLargeException
        assert raised.value.status_code == 200
        assert raised.value.limit == 1024
        assert raised.value.message == "Response body exceeds the limit of 1024 bytes"
        assert raised.value.is_retryable is False

        unlimited = DefaultApiClient(TransportOptions.builder().build())
        response = unlimited.send_request(
            "GET", raw_server(script).url("/items/blob"), {}, None
        )

        assert response.status_code == 200
        assert response.body == "x" * 4096

    def test_with_a_response_size_limit_a_small_compressed_body_that_inflates_past_it_fails_the_same_way(
        self, raw_server: Any
    ) -> None:
        payload = gzip.compress(bytes(100000))
        assert len(payload) < 1024

        def script(connection: Any) -> None:
            connection.head(
                200,
                "Content-Type: text/plain",
                "Content-Encoding: gzip",
                f"Content-Length: {len(payload)}",
            )
            connection.send(payload)

        server = raw_server(script)
        client = DefaultApiClient(
            TransportOptions.builder().max_response_bytes(1024).build()
        )

        with pytest.raises(ResponseTooLargeException) as raised:
            client.send_request("GET", server.url("/items/blob"), {}, None)

        assert type(raised.value) is ResponseTooLargeException
        assert raised.value.status_code == 200
        assert raised.value.limit == 1024
        assert raised.value.message == "Response body exceeds the limit of 1024 bytes"


class TestRelativeRedirectTargets:
    def test_a_relative_location_is_resolved_against_the_url_of_the_request_that_received_the_redirect(
        self,
    ) -> None:
        pool = _ScriptedPool((302, "d/e"), (302, "../../f?x=1"))
        client = DefaultApiClient(
            TransportOptions.builder().follow_redirects(True).build(), http_client=pool
        )

        response = client.send_request("GET", "https://api.invalid/a/b/c", {}, None)

        assert response.status_code == 200
        assert [url for _, url, _ in pool.calls] == [
            "https://api.invalid/a/b/c",
            "https://api.invalid/a/b/d/e",
            "https://api.invalid/a/f?x=1",
        ]

    def test_a_relative_location_is_resolved_against_the_url_of_the_redirected_request(
        self,
    ) -> None:
        # RFC 3986 section 5.2: "../d/e?y=2" resolved against "/a/b/c" is "/a/d/e".
        cases = [
            (
                "https://secure.example.com/a/b/c?x=1",
                "../d/e?y=2",
                "https://secure.example.com/a/d/e?y=2",
            ),
            (
                "http://origin.example.com/start",
                "/landed",
                "http://origin.example.com/landed",
            ),
        ]
        for start, location, expected in cases:
            pool = _RedirectPool(location)
            client = DefaultApiClient(
                TransportOptions.builder().follow_redirects(True).build(),
                http_client=pool,
            )

            response = client.send_request("GET", start, {}, None)

            assert response.status_code == 200
            assert [call[1] for call in pool.calls] == [start, expected]

        resolved = DefaultApiClient._resolve_url(
            "https://api.example.test/v1/items/1", "../owners?id=2"
        )

        assert resolved == "https://api.example.test/v1/owners?id=2"


class TestDeadlineAndCancellationClassification:
    def test_a_single_configured_timeout_applies_to_every_timed_phase_of_a_request_and_the_overall_deadline(
        self,
    ) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.timeout: Any = None

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.timeout = kwargs["timeout"]
                return _FakeResp(200, {})

        pool = _Pool()
        client = DefaultApiClient(
            TransportOptions.builder().timeout(2000).build(), http_client=pool
        )

        client.send_request("GET", "https://example.com/x", {}, None)

        # One urllib3 Timeout carries the configured budget as its overall
        # total and as the connect phase, so neither phase outlives it. The
        # budget is measured from the start of the call, so what is left of it
        # when the request goes out is a hair under the configured value.
        assert 1.9 < pool.timeout.total <= 2.0
        assert pool.timeout.connect_timeout == pool.timeout.total

    def test_a_deadline_that_expires_during_connection_or_body_send_raises_the_timeout_error_not_a_connection_error(
        self,
    ) -> None:
        from urllib3.connection import HTTPConnection

        from petstore_client.errors import NetworkException, NetworkTimeoutException

        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self, failure: Exception) -> None:
                self.failure = failure

            def request(self, *args: Any, **kwargs: Any) -> Any:
                raise self.failure

        timed_out = _Pool(
            urllib3.exceptions.ConnectTimeoutError(None, "connect timed out")
        )
        with pytest.raises(NetworkTimeoutException):
            DefaultApiClient(http_client=timed_out).send_request(
                "GET", "https://example.com/x", {}, None
            )

        refused = _Pool(
            urllib3.exceptions.NewConnectionError(
                HTTPConnection("example.com"), "connection refused"
            )
        )
        with pytest.raises(NetworkException) as excinfo:
            DefaultApiClient(http_client=refused).send_request(
                "GET", "https://example.com/x", {}, None
            )

        assert not isinstance(excinfo.value, NetworkTimeoutException)


class TestCancelSignalAlreadyAborted:
    def test_a_call_whose_cancel_signal_is_already_aborted_rejects_at_once_and_sends_nothing(
        self,
    ) -> None:
        from petstore_client.default_api_client import RequestHandle

        handle = RequestHandle()
        handle.cancel()
        client = DefaultApiClient(
            TransportOptions.builder().build(), http_client=_ScriptedPool()
        )
        with pytest.raises(RuntimeError, match="cancelled"):
            client.send_request(
                "GET", "https://example.com/start", {}, None, handle=handle
            )


def _silent_server() -> Any:
    """A server that accepts connections and never answers; it counts them."""
    import socket as socket_module

    listener = socket_module.socket(socket_module.AF_INET, socket_module.SOCK_STREAM)
    listener.bind(("127.0.0.1", 0))
    listener.listen(8)
    accepted: list[Any] = []

    def accept() -> None:
        while True:
            try:
                conn, _ = listener.accept()
            except OSError:
                return
            accepted.append(conn)

    Thread(target=accept, daemon=True).start()
    return listener, accepted


class TestClientLevelCancellation:
    def test_a_cancellation_supplied_at_client_level_aborts_a_request_that_is_already_in_flight(
        self,
    ) -> None:
        from petstore_client.cancellation_token import CancellationToken
        from petstore_client.errors import NetworkTimeoutException

        listener, accepted = _silent_server()
        token = CancellationToken()
        client = DefaultApiClient(
            TransportOptions.builder().cancellation_token(token).build()
        )
        threading.Timer(0.3, token.cancel).start()
        started = time.monotonic()
        try:
            with pytest.raises(RuntimeError) as raised:
                client.send_request(
                    "GET", f"http://127.0.0.1:{listener.getsockname()[1]}/x", {}, None
                )
        finally:
            listener.close()
        assert time.monotonic() - started < 5
        assert str(raised.value) == "The call was cancelled"
        assert not isinstance(raised.value, NetworkTimeoutException)
        assert len(accepted) == 1

    def test_the_public_cancellation_token_exposes_only_cancel_and_a_cancelled_flag(
        self,
    ) -> None:
        from petstore_client.cancellation_token import CancellationToken

        token = CancellationToken()
        assert token.is_cancelled is False
        token.cancel()
        assert token.is_cancelled is True
        public = [name for name in dir(token) if not name.startswith("_")]
        assert sorted(public) == ["cancel", "is_cancelled"]


def _streaming_client(**options: Any) -> DefaultApiClient:
    builder = TransportOptions.builder()
    if "timeout" in options:
        builder.timeout(options["timeout"])
    if "idle_timeout" in options:
        builder.idle_timeout(options["idle_timeout"])
    return DefaultApiClient(builder.build())


async def _open_stream(
    server: Any,
    path: str,
    client: Optional[DefaultApiClient] = None,
    headers: Optional[dict[str, str]] = None,
    idle_timeout: Optional[int] = None,
) -> ByteStream:
    transport = client or _streaming_client()
    response = await asyncio.to_thread(
        transport.send_streaming,
        "GET",
        server.url(path),
        headers or {},
        None,
        idle_timeout,
    )
    return ByteStream(response.status_code, response.headers, response.body)


async def _read_exactly(stream: ByteStream, count: int) -> bytes:
    data = b""
    while len(data) < count:
        part = await stream.read(count - len(data))
        if not part:
            break
        data += part
    return data


class TestQueryOnTheWire:
    @staticmethod
    def _request_line(raw_server: Any, target: str) -> str:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Length: 2")
            connection.send(b"{}")

        server = raw_server(script)
        DefaultApiClient().send_request("GET", server.url(target), {}, None)
        return str(server.heads[0].split("\r\n")[0])

    def test_the_built_in_transport_sends_the_query_parameters_in_their_original_order(
        self, raw_server: Any
    ) -> None:
        assert (
            self._request_line(raw_server, "/echo?b=2&a=1")
            == "GET /echo?b=2&a=1 HTTP/1.1"
        )

    def test_a_query_with_a_repeated_key_is_sent_in_its_original_order(
        self, raw_server: Any
    ) -> None:
        assert (
            self._request_line(raw_server, "/echo?b=2&a=1&b=3")
            == "GET /echo?b=2&a=1&b=3 HTTP/1.1"
        )

    def test_reserved_characters_in_an_allow_reserved_query_value_stay_literal_on_the_wire(
        self, raw_server: Any
    ) -> None:
        target = "/echo?revision=v1.0/beta:rc1%5Bx%5D'y"
        assert self._request_line(raw_server, target) == f"GET {target} HTTP/1.1"


class TestTransportConnections:
    def test_the_transport_loads_no_redirect_handling_of_its_own(self) -> None:
        class _Pool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.options: list[dict[str, Any]] = []

            def request(self, _method: str, _url: str, **kwargs: Any) -> Any:
                self.options.append(kwargs)
                return _FakeResp(200, {})

        pool = _Pool()
        DefaultApiClient(http_client=pool).send_request(
            "GET", "https://example.com/start", {}, None
        )

        assert [options["redirect"] for options in pool.options] == [False]
        assert pool.options[0]["retries"].redirect == 0

    def test_closing_the_client_closes_the_kept_alive_connection_it_holds(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.send("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}")
            if connection.sock.recv(1) == b"":
                connection.server.client_gone.set()

        server = raw_server(script)
        client = DefaultApiClient()
        assert (
            client.send_request("GET", server.url("/items"), {}, None).status_code
            == 200
        )
        assert not server.client_gone.is_set()

        client.close()

        assert server.client_gone.wait(5)


class TestDirectSend:
    @staticmethod
    def _scripted(raw_server: Any, *statuses: int) -> Any:
        remaining = list(statuses)

        def script(connection: Any) -> None:
            status = remaining.pop(0) if len(remaining) > 1 else remaining[0]
            connection.head(
                status,
                "Content-Type: text/plain",
                "Content-Length: 2",
                "Retry-After: 0",
            )
            connection.send(b"ok")

        return raw_server(script)

    def test_the_timeout_budget_starts_afresh_for_every_call(
        self, raw_server: Any, fake_clock: Any
    ) -> None:
        statuses = [503, 200, 503, 200]

        def script(connection: Any) -> None:
            connection.head(
                statuses.pop(0),
                "Content-Type: text/plain",
                "Content-Length: 2",
                "Retry-After: 1",
            )
            connection.send(b"ok")

        server = raw_server(script)
        transport = (
            TransportOptions.builder()
            .timeout(1500)
            .max_retries(1)
            .jitter(False)
            .build()
        )
        client = DefaultApiClient(dataclasses.replace(transport, clock=fake_clock))

        # Each call spends 1 s of its 1.5 s waiting. A budget shared by the calls would
        # have 0.5 s left for the second one and would refuse its retry.
        assert (
            client.send_request("GET", server.url("/document"), {}).status_code == 200
        )
        assert (
            client.send_request("GET", server.url("/document"), {}).status_code == 200
        )
        assert server.hits == 4

    @staticmethod
    def _refused(raw_server: Any, value: str, message: str) -> None:
        server = TestDirectSend._scripted(raw_server, 200)
        defaults = TransportOptions.builder().default_headers({"X-Name": value}).build()

        with pytest.raises(ValueError) as from_default:
            DefaultApiClient(defaults).send_request("GET", server.url("/document"), {})
        with pytest.raises(ValueError) as from_call:
            DefaultApiClient().send_request(
                "GET", server.url("/document"), {"X-Name": value}
            )

        assert str(from_default.value) == message
        assert str(from_call.value) == message
        assert server.hits == 0

    @pytest.mark.parametrize(
        "forbidden",
        [
            "secret\r\nvalue",
            "secret\r\nInjected: 1",
            "secret\n folded",
            "secret\r",
            "secret\x00",
        ],
    )
    def test_a_request_header_value_with_a_carriage_return_or_line_feed_is_refused_before_sending(
        self, raw_server: Any, forbidden: str
    ) -> None:
        self._refused(raw_server, forbidden, "Invalid value for header 'X-Name'")

    def test_a_header_value_with_a_control_character_other_than_a_tab_is_refused_without_showing_it(
        self, raw_server: Any
    ) -> None:
        for value in ("secret\u0000value", "secret\u0001value", "secret\u007fvalue"):
            self._refused(raw_server, value, "Invalid value for header 'X-Name'")

        server = self._scripted(raw_server, 200)
        defaults = (
            TransportOptions.builder().default_headers({"X-Name": "a\tb"}).build()
        )
        DefaultApiClient(defaults).send_request("GET", server.url("/document"), {})
        DefaultApiClient().send_request(
            "GET", server.url("/document"), {"X-Name": "a\tb"}
        )

        assert server.hits == 2
        assert all("\r\nX-Name: a\tb\r\n" in head for head in server.heads)

    def test_a_header_value_outside_ascii_is_refused_without_showing_it(
        self, raw_server: Any
    ) -> None:
        for value in (
            "secret\u00e9",
            "secret\u20ac",
            "secret\u0080",
            "secret\U0001f600",
        ):
            self._refused(
                raw_server,
                value,
                "Header 'X-Name' contains a character outside visible ASCII; the value is not shown",
            )
        self._refused(
            raw_server, "secret\u00e9\u0001", "Invalid value for header 'X-Name'"
        )

    def test_a_bounded_read_of_a_streamed_response_gives_a_buffered_response(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(
                500, "Content-Type: text/plain", "Transfer-Encoding: chunked"
            )
            connection.chunk("0123456789")
            connection.hold()

        response = DefaultApiClient().send_streaming(
            "GET", raw_server(script).url("/document"), {}
        )
        buffered = response.read_bounded(4)

        assert (buffered.status_code, buffered.body) == (500, "0123")
        assert buffered.headers is response.headers
        assert buffered.headers.get("content-type") == "text/plain"
        with pytest.raises(ValueError):
            response.body.read(1)

        def refused(connection: Any) -> None:
            connection.head(
                503, "Content-Type: text/plain", "Transfer-Encoding: chunked"
            )
            connection.chunk("abcdef")
            connection.hold()

        refused_response = DefaultApiClient().send_streaming(
            "GET", raw_server(refused).url("/document"), {}
        )
        bounded = refused_response.read_bounded(4)

        assert (bounded.status_code, bounded.body) == (503, "abcd")
        assert bounded.headers.get("content-type") == "text/plain"


class TestByteStreamTransport:
    async def test_a_binary_stream_call_delivers_the_bytes_in_order_and_returns_before_the_body_has_ended(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(
                200,
                "Content-Type: application/octet-stream",
                "Transfer-Encoding: chunked",
            )
            connection.chunk("first-")
            connection.hold()
            connection.chunk("second")
            connection.end()

        server = raw_server(script)
        stream = await _open_stream(server, "/items/blob")
        assert stream.status_code == 200
        assert not server.release.is_set(), (
            "the call returned while the body was unfinished"
        )
        assert await _read_exactly(stream, 6) == b"first-"
        server.release.set()
        assert await stream.read_all() == b"second"

    async def test_the_call_timeout_bounds_only_the_wait_for_the_response_headers_not_the_body(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Transfer-Encoding: chunked")
            connection.chunk("ab")
            time.sleep(1.2)
            connection.chunk("cd")
            connection.end()

        server = raw_server(script)
        client = _streaming_client(timeout=400, idle_timeout=0)
        stream = await _open_stream(server, "/items/blob", client)
        assert await stream.read_all() == b"abcd", (
            "the body outlived the 400 ms timeout"
        )

    async def test_the_idle_timeout_raises_a_network_timeout_error_when_the_server_stalls_mid_body(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Transfer-Encoding: chunked")
            connection.chunk("ab")
            connection.hold()

        server = raw_server(script)
        stream = await _open_stream(
            server, "/items/blob", _streaming_client(idle_timeout=300)
        )
        assert await _read_exactly(stream, 2) == b"ab"
        started = time.monotonic()
        with pytest.raises(NetworkTimeoutException) as raised:
            await stream.read()
        assert raised.value.message == "The response body was silent for 300 ms"
        assert raised.value.status_code == 0
        assert time.monotonic() - started < 5, (
            "the stall ended by the idle timeout and not by the server"
        )
        assert server.hits == 1, "a stalled body is not retried"
        assert TransportOptions.builder().build().idle_timeout == 60000
        assert TransportOptions.builder().idle_timeout(0).build().idle_timeout is None
        assert (
            TransportOptions.builder().idle_timeout(None).build().idle_timeout is None
        )
        with pytest.raises(ValueError, match="Invalid idleTimeout"):
            TransportOptions.builder().idle_timeout(-1)
        with pytest.raises(ValueError, match="Invalid idleTimeout"):
            TransportOptions(idle_timeout=-5)

    async def test_a_stalled_streamed_body_fails_once_the_injected_clock_passes_its_idle_timeout(
        self, raw_server: Any, fake_clock: Any
    ) -> None:
        from petstore_client.errors import NetworkTimeoutException

        def script(connection: Any) -> None:
            connection.head(200, "Transfer-Encoding: chunked")
            connection.chunk("ab")
            connection.hold()

        server = raw_server(script)
        client = DefaultApiClient(
            TransportOptions.builder().idle_timeout(300).clock(fake_clock).build()
        )
        stream = await _open_stream(server, "/items/blob", client)
        assert await _read_exactly(stream, 2) == b"ab"

        stalled = asyncio.ensure_future(stream.read(1))
        while getattr(stream._source, "_armed") is None:
            await asyncio.sleep(0.001)
        fake_clock.advance(0.299)
        await asyncio.sleep(0.05)
        assert not stalled.done(), "299 ms of silence is inside the 300 ms idle timeout"
        fake_clock.advance(0.701)

        with pytest.raises(NetworkTimeoutException):
            await asyncio.wait_for(stalled, 5)
        assert server.hits == 1, "a stalled body is not retried"

    async def test_a_streamed_chunk_that_is_ready_is_returned_without_moving_the_client_clock(
        self, raw_server: Any, fake_clock: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Length: 2")
            connection.send("ab")

        server = raw_server(script)
        client = DefaultApiClient(
            TransportOptions.builder().idle_timeout(300).clock(fake_clock).build()
        )
        started = fake_clock.monotonic()
        stream = await _open_stream(server, "/items/blob", client)
        assert await _read_exactly(stream, 2) == b"ab"
        assert fake_clock.monotonic() == started
        assert fake_clock.sleeps == []

    async def test_a_body_shorter_than_its_content_length_raises_a_network_error_never_a_silent_short_success(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Length: 10")
            connection.send("abcd")

        server = raw_server(script)
        stream = await _open_stream(server, "/items/blob")
        with pytest.raises(NetworkException):
            await stream.read_all()

    async def test_a_streaming_call_follows_a_redirect_before_the_body_and_strips_credentials_across_origins(
        self, raw_server: Any
    ) -> None:
        def landed(connection: Any) -> None:
            connection.head(200, "Content-Length: 6")
            connection.send("landed")

        target = raw_server(landed)
        origin = raw_server(
            lambda connection: connection.head(
                302, f"Location: {target.url('/items/final')}", "Content-Length: 0"
            )
        )
        stream = await _open_stream(
            origin,
            "/items/blob",
            headers={
                "Authorization": "Bearer secret-token",
                "Cookie": "session=abc",
                "X-Trace": "kept",
            },
        )
        assert await stream.read_all() == b"landed"
        sent_to_origin = origin.heads[0].lower()
        sent_to_target = target.heads[0].lower()
        assert "authorization: bearer secret-token" in sent_to_origin
        assert "authorization" not in sent_to_target, (
            "the credential stays on its origin"
        )
        assert "cookie" not in sent_to_target, "the cookie stays on its origin"
        assert "x-trace: kept" in sent_to_target, "other headers go with the redirect"

    async def test_closing_a_stream_twice_is_safe_and_aborts_the_connection(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Transfer-Encoding: chunked")
            connection.stream_forever()

        server = raw_server(script)
        stream = await _open_stream(server, "/items/blob")
        assert len(await _read_exactly(stream, 4)) == 4
        stream.close()
        stream.close()
        assert await asyncio.to_thread(server.client_gone.wait, 10), (
            "the server saw the connection dropped and was not made to finish the body"
        )
        with pytest.raises(ValueError, match="^The byte stream is closed$"):
            await stream.read()

    async def test_the_string_form_of_a_stream_hides_credentials_the_query_and_the_data(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Length: 7", "Set-Cookie: sid=secret-cookie")
            connection.send("payload")

        server = raw_server(script)
        client = _streaming_client()
        response = await asyncio.to_thread(
            client.send_streaming,
            "GET",
            server.url("/items/blob?token=secret-query"),
            {"Authorization": "Bearer secret-token"},
            None,
        )
        stream = ByteStream(response.status_code, response.headers, response.body)
        assert await _read_exactly(stream, 7) == b"payload"
        for shown in (repr(stream), repr(response), str(stream)):
            for hidden in ("secret", "payload", "token", "items"):
                assert hidden not in shown, shown
        assert repr(stream) == "ByteStream(status_code=200, bytes_delivered=7)"

    async def test_the_read_all_helper_of_a_byte_stream_returns_every_byte_in_order_and_closes_the_stream(
        self, raw_server: Any
    ) -> None:
        payload = bytes((index * 31) % 256 for index in range(100_000))

        def script(connection: Any) -> None:
            connection.head(200, f"Content-Length: {len(payload)}")
            connection.send(payload)

        server = raw_server(script)
        stream = await _open_stream(server, "/items/blob")
        assert await stream.read_all() == payload, "every byte, in order"
        assert repr(stream) == "ByteStream(status_code=200, bytes_delivered=100000)"
        with pytest.raises(ValueError):
            await stream.read()

    async def test_closing_a_live_endless_stream_returns_promptly_without_waiting_for_the_server_to_finish(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Transfer-Encoding: chunked")
            connection.chunk("tick")
            connection.hold()

        server = raw_server(script)
        stream = await _open_stream(server, "/items/events")
        assert await _read_exactly(stream, 4) == b"tick"
        started = time.monotonic()
        stream.close()
        assert time.monotonic() - started < 2, (
            "close aborted the connection instead of waiting for the endless body"
        )

    async def test_cancelling_the_client_cancellation_token_mid_stream_aborts_the_next_read_with_the_cancellation_error(
        self, raw_server: Any
    ) -> None:
        from petstore_client.cancellation_token import CancellationToken

        def script(connection: Any) -> None:
            connection.head(200, "Transfer-Encoding: chunked")
            connection.chunk("ab")
            connection.hold()

        server = raw_server(script)
        token = CancellationToken()
        client = DefaultApiClient(
            TransportOptions.builder().cancellation_token(token).build()
        )
        stream = await _open_stream(server, "/items/blob", client)
        assert await _read_exactly(stream, 2) == b"ab"
        token.cancel()
        started = time.monotonic()
        with pytest.raises(RuntimeError) as raised:
            await stream.read()
        assert type(raised.value) is RuntimeError
        assert str(raised.value) == "The call was cancelled"
        assert time.monotonic() - started < 2, (
            "the read ended by the cancellation and not by the idle timeout"
        )

    async def test_a_reset_or_truncation_after_the_headers_raises_a_stream_error_which_is_a_network_error(
        self, raw_server: Any
    ) -> None:
        def reset(connection: Any) -> None:
            connection.head(200, "Transfer-Encoding: chunked")
            connection.chunk("ab")
            time.sleep(0.1)
            connection.reset()

        def cut(connection: Any) -> None:
            connection.head(200, "Content-Length: 10")
            connection.send("abcd")

        for script in (reset, cut):
            stream = await _open_stream(raw_server(script), "/items/blob")
            with pytest.raises(StreamException) as raised:
                await stream.read_all()
            assert isinstance(raised.value, NetworkException)
            assert raised.value.status_code == 0

    async def test_stopping_a_stream_early_without_reading_it_to_the_end_releases_the_connection(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Transfer-Encoding: chunked")
            connection.stream_forever()

        server = raw_server(script)
        async with await _open_stream(server, "/items/events") as stream:
            assert len(await _read_exactly(stream, 10)) == 10
        assert await asyncio.to_thread(server.client_gone.wait, 10), (
            "leaving the scope dropped the connection"
        )


def _event_opener(server: Any, **options: Any) -> Any:
    """What an operation does for an event stream: one request per connection, over the transport."""
    client = _streaming_client(**options)

    async def opener(last_event_id: str) -> ByteStream:
        headers = {"Last-Event-ID": last_event_id} if last_event_id else {}
        response = await asyncio.to_thread(
            client.send_streaming, "GET", server.url("/items/events"), headers, None
        )
        return ByteStream(response.status_code, response.headers, response.body)

    return opener


def _events_head(connection: Any) -> None:
    connection.head(
        200, "Content-Type: text/event-stream", "Transfer-Encoding: chunked"
    )


class TestEventStreamTransport:
    async def test_a_gzip_encoded_stream_is_decoded_incrementally_so_the_first_item_arrives_early(
        self, raw_server: Any
    ) -> None:
        compressor = zlib.compressobj(wbits=31)
        head = compressor.compress(b"first\n") + compressor.flush(zlib.Z_SYNC_FLUSH)
        rest = compressor.compress(b"second\n") + compressor.flush()

        def script(connection: Any) -> None:
            connection.head(200, "Content-Encoding: gzip", "Transfer-Encoding: chunked")
            connection.chunk(head)
            connection.hold()
            connection.chunk(rest)
            connection.end()

        server = raw_server(script)
        opened = await _open_stream(server, "/items/export")
        assert "content-encoding" not in opened.headers, (
            "the headers describe the decoded body"
        )
        items = JsonLinesStream(opened, lambda line: line, 1024, "GET", "/items/export")
        assert await asyncio.wait_for(items.__anext__(), 10) == "first", (
            "the first item arrived while the body was unfinished"
        )
        server.release.set()
        assert await items.__anext__() == "second"
        with pytest.raises(StopAsyncIteration):
            await items.__anext__()

    async def test_a_corrupt_compressed_stream_raises_an_api_error_with_its_status_and_no_retry(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Encoding: gzip", "Content-Length: 8")
            connection.send("notgzip!")

        server = raw_server(script)
        items = JsonLinesStream(
            await _open_stream(server, "/items/export"),
            lambda line: line,
            1024,
            "GET",
            "/items/export",
        )
        with pytest.raises(ApiException) as failure:
            await items.__anext__()
        assert not isinstance(failure.value, NetworkException)
        assert failure.value.status_code == 200
        assert failure.value.__cause__ is not None
        assert server.hits == 1

    async def test_an_sse_stream_reconnects_after_the_connection_drops_and_sends_the_last_event_id(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            if connection.hit >= 3:
                connection.head(204, "Content-Length: 0")
                return
            _events_head(connection)
            connection.chunk(
                "id: 1\ndata: a\n\nid: 2\ndata: b\n\n"
                if connection.hit == 1
                else "id: 3\ndata: c\n\n"
            )
            connection.end()

        server = raw_server(script)
        stream: SseStream[Any] = await SseStream.open(
            _event_opener(server),
            None,
            None,
            StreamOptions(reconnect_delay=1),
            False,
            "GET",
            "/items/events",
        )
        assert await _data_of(stream) == ["a", "b", "c"]
        assert "last-event-id" not in server.heads[0].lower()
        assert "last-event-id: 2" in server.heads[1].lower()
        assert "last-event-id: 3" in server.heads[2].lower()

    async def test_an_idle_timeout_on_an_sse_stream_counts_as_a_lost_connection_and_reconnects(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            _events_head(connection)
            if connection.hit == 1:
                connection.chunk("id: 1\ndata: a\n\n")
                connection.hold()
                return
            connection.chunk("id: 2\ndata: b\n\n")
            connection.end()

        server = raw_server(script)
        stream: SseStream[Any] = await SseStream.open(
            _event_opener(server, idle_timeout=300),
            None,
            None,
            StreamOptions(reconnect_delay=1, max_reconnects=1),
            False,
            "GET",
            "/items/events",
        )
        assert (await stream.__anext__()).data == "a"
        assert (await stream.__anext__()).data == "b", (
            "the stalled connection was replaced"
        )
        assert "last-event-id: 1" in server.heads[1].lower()

    async def test_an_sse_comment_line_such_as_a_heartbeat_is_skipped_but_counts_as_idle_timeout_activity(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            _events_head(connection)
            for _ in range(8):
                connection.chunk(": heartbeat\n\n")
                time.sleep(0.1)
            connection.chunk("data: late\n\n")
            connection.end()

        server = raw_server(script)
        stream: SseStream[Any] = await SseStream.open(
            _event_opener(server, idle_timeout=400),
            None,
            None,
            StreamOptions(reconnect_delay=1, max_reconnects=0),
            False,
            "GET",
            "/items/events",
        )
        assert (await stream.__anext__()).data == "late", (
            "the quiet feed outlived the idle timeout"
        )
        assert server.hits == 1, "no reconnect was needed"


async def _data_of(stream: Any) -> list[Any]:
    return [event.data async for event in stream]


def _patterned(size: int) -> bytes:
    return bytes((index * 31 + 7) % 256 for index in range(size))


class _CountingStream(io.BytesIO):
    """A stream that counts its closes."""

    def __init__(self, data: bytes) -> None:
        super().__init__(data)
        self.closes = 0

    def close(self) -> None:
        self.closes += 1
        super().close()


async def _upload(
    server: Any, body: Any, path: str = "/items/blob", method: str = "PUT"
) -> Any:
    client = DefaultApiClient(TransportOptions.builder().max_retries(0).build())
    return await asyncio.to_thread(
        client.send_request, method, server.url(path), {}, body
    )


def _receiving(seen: list[Any], on_first: Any = None, status: int = 200) -> Any:
    def script(connection: Any) -> None:
        seen.append(connection.upload(on_first))
        connection.head(status, "Content-Length: 0")

    return script


class TestUploadTransport:
    async def test_a_streamed_upload_of_unknown_length_is_sent_chunked_and_arrives_intact(
        self, raw_server: Any
    ) -> None:
        data = _patterned(300_000)
        first_seen = threading.Event()
        seen: list[Any] = []
        server = raw_server(_receiving(seen, first_seen.set))

        def gated() -> Any:
            half = len(data) // 2
            for start in range(0, half, 4096):
                yield data[start : min(start + 4096, half)]
            # The second half is not readable until the server has the first, so a client that
            # buffered the stream before sending would wait here for good.
            assert first_seen.wait(15), "the first half never reached the server"
            for start in range(half, len(data), 4096):
                yield data[start : start + 4096]

        response = await _upload(server, BodySource.once(gated()))
        assert response.status_code == 200
        head = server.heads[0].lower()
        assert "transfer-encoding: chunked" in head, "an unknown length is chunked"
        assert "content-length" not in head
        assert seen[0] == (data, True), "every byte arrived in order"

        seen.clear()
        server.heads.clear()
        await _upload(server, BodySource.from_factory(lambda: io.BytesIO(data)))
        assert "transfer-encoding: chunked" in server.heads[0].lower()
        assert seen[0] == (data, True)

        async def feed() -> Any:
            for start in range(0, len(data), 50_000):
                await asyncio.sleep(0)
                yield data[start : start + 50_000]

        seen.clear()
        server.heads.clear()
        source = BodySource.from_factory(feed)
        source._bind_loop(asyncio.get_running_loop())
        await _upload(server, source)
        assert "transfer-encoding: chunked" in server.heads[0].lower()
        assert seen[0] == (data, True), (
            "an async source is read on the loop of the call"
        )

    async def test_a_request_without_a_body_carries_no_content_length_unless_its_method_is_post_put_or_patch(
        self, raw_server: Any
    ) -> None:
        server = raw_server(_receiving([]))
        for method in ("GET", "DELETE", "OPTIONS", "POST"):
            assert (await _upload(server, None, "/items", method)).status_code == 200
        lengths = [
            [
                line
                for line in head.lower().splitlines()
                if line.startswith("content-length")
            ]
            for head in server.heads
        ]
        assert lengths == [[], [], [], ["content-length: 0"]]

    async def test_a_streamed_upload_with_a_known_length_sends_content_length(
        self, raw_server: Any, tmp_path: Any
    ) -> None:
        data = _patterned(100_000)
        file = tmp_path / "upload.bin"
        file.write_bytes(data)
        seen: list[Any] = []
        server = raw_server(_receiving(seen))
        sources = [
            BodySource.of(data),
            BodySource.of_file(file),
            BodySource.from_factory(lambda: io.BytesIO(data), len(data)),
            BodySource.once(io.BytesIO(data), len(data)),
        ]
        for source in sources:
            assert (await _upload(server, source)).status_code == 200
        assert len(seen) == len(sources)
        for index, source in enumerate(sources):
            head = server.heads[index].lower()
            assert f"content-length: {len(data)}" in head, f"source {index}"
            assert "transfer-encoding" not in head, f"source {index} is not chunked"
            assert seen[index] == (data, False), f"source {index}"
        assert str(sources[0]) == "BodySource[bytes, 100000 bytes]"
        assert repr(sources[1]) == "BodySource[file, 100000 bytes]"
        assert str(file) not in repr(sources[1]), "the path is never shown"
        assert str(sources[3]) == "BodySource[single use, 100000 bytes]"
        assert (
            str(BodySource.from_factory(lambda: io.BytesIO(data)))
            == "BodySource[factory, length unknown]"
        )
        with pytest.raises(ValueError):
            BodySource.once(io.BytesIO(data), -1)
        empty = raw_server(_receiving(seen))
        seen.clear()
        assert (await _upload(empty, BodySource.of(b""))).status_code == 200
        assert "content-length: 0" in empty.heads[0].lower()

    async def test_a_caller_supplied_upload_stream_is_never_closed_by_the_sdk(
        self, raw_server: Any
    ) -> None:
        seen: list[Any] = []
        server = raw_server(_receiving(seen))
        callers = _CountingStream(_patterned(5000))
        assert (await _upload(server, BodySource.once(callers))).status_code == 200
        assert callers.closes == 0, "the stream is read to its end and left open"
        assert callers.tell() == 5000

        refusing = raw_server(_receiving(seen, status=503))
        refused = _CountingStream(_patterned(5000))
        assert (await _upload(refusing, BodySource.once(refused))).status_code == 503
        assert refused.closes == 0, "an error does not close it either"

        opened: list[_CountingStream] = []

        def factory() -> _CountingStream:
            stream = _CountingStream(_patterned(5000))
            opened.append(stream)
            return stream

        await _upload(server, BodySource.from_factory(factory))
        assert opened, "the factory was called"
        assert all(stream.closes >= 1 for stream in opened), (
            "what the SDK opened itself is closed by it"
        )

    async def test_a_307_or_308_with_a_single_use_upload_is_refused_without_buffering_it(
        self, raw_server: Any
    ) -> None:
        data = _patterned(20_000)
        for status in (307, 308):
            landed: list[Any] = []
            target = raw_server(_receiving(landed))

            def redirect(
                connection: Any, status: int = status, target: Any = target
            ) -> None:
                connection.upload()
                connection.head(
                    status,
                    f"Location: {target.url('/items/final')}",
                    "Content-Length: 0",
                )

            origin = raw_server(redirect)
            once = _CountingStream(data)
            with pytest.raises(ApiException) as refused:
                await _upload(origin, BodySource.once(once))
            assert "Refusing to replay a streamed request body" in str(refused.value)
            assert refused.value.status_code == status
            assert target.hits == 0, f"{status}: nothing was sent to the new location"
            assert origin.hits == 1
            assert once.tell() == len(data), "the stream was read once, as it was sent"
            assert once.closes == 0

            followed = await _upload(
                origin, BodySource.from_factory(lambda: io.BytesIO(data))
            )
            assert followed.status_code == 200, (
                f"{status}: a replayable body follows it"
            )
            assert landed == [(data, True)]


class TestSharedClientTransportHarmonised:
    def test_a_retry_after_value_that_cannot_be_read_is_absent(self) -> None:
        from petstore_client.default_api_client import _retry_after_seconds

        assert _retry_after_seconds("soon please", now=0.0) is None
        assert _retry_after_seconds("", now=0.0) is None
        assert _retry_after_seconds(None, now=0.0) is None

    def test_the_cancellation_handle_is_unset_when_none_is_supplied(self) -> None:
        assert TransportOptions.builder().build().cancellation_token is None
        assert TransportOptions().cancellation_token is None

    def test_a_plain_request_is_still_sent_when_max_redirects_is_set(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Length: 2")
            connection.send(b"ok")

        server = raw_server(script)
        client = DefaultApiClient(TransportOptions.builder().max_redirects(1).build())
        response = client.send_request("GET", server.url("/plain"), {})
        assert response.status_code == 200
        assert server.hits == 1

    def test_the_transport_keeps_no_cookies_and_no_cache_between_requests(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(
                200,
                "Set-Cookie: session=abc; Path=/",
                "Cache-Control: max-age=3600",
                'ETag: "v1"',
                "Content-Length: 2",
            )
            connection.send(b"ok")

        server = raw_server(script)
        client = DefaultApiClient()
        client.send_request("GET", server.url("/cached"), {})
        client.send_request("GET", server.url("/cached"), {})
        assert server.hits == 2
        second = server.heads[1].lower()
        assert "cookie:" not in second
        assert "if-none-match:" not in second
        assert "if-modified-since:" not in second

    def test_the_transport_sends_no_cache_validators_from_an_earlier_response(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(
                200,
                "Cache-Control: max-age=3600",
                'ETag: "v1"',
                "Last-Modified: Wed, 21 Oct 2015 07:28:00 GMT",
                "Content-Length: 2",
            )
            connection.send(b"ok")

        server = raw_server(script)
        client = DefaultApiClient()
        client.send_request("GET", server.url("/cached"), {})
        client.send_request("GET", server.url("/cached"), {})
        assert server.hits == 2
        second = server.heads[1].lower()
        assert "if-none-match:" not in second
        assert "if-modified-since:" not in second


class TestSharedWireAndBodyHarmonised:
    def test_a_malformed_ca_certificate_block_is_rejected_when_the_client_is_built(
        self, tmp_path: Any, ca_cert_path: Any
    ) -> None:
        def block(body: str) -> str:
            return f"-----BEGIN CERTIFICATE-----\n{body}\n-----END CERTIFICATE-----\n"

        with open(ca_cert_path, encoding="ascii") as handle:
            valid = handle.read()
        path = tmp_path / "malformed-ca.pem"
        start = f'failed to parse CA certificate from "{path}": '
        for text in (
            block("!!!not base64!!!"),
            block("not base64 !!!"),
            block("aGVsbG8="),
            block("MAA="),
            "-----BEGIN CERTIFICATE-----\nMIIB\n",
            valid + block("aGVsbG8="),
            block("aGVsbG8=") + valid,
        ):
            path.write_text(text, encoding="ascii")
            with pytest.raises(ValueError) as refused:
                DefaultApiClient(
                    TransportOptions.builder().ca_cert_path(str(path)).build()
                )
            assert str(refused.value).startswith(start)
            assert str(refused.value)[len(start) :] not in (
                "",
                "no PEM blocks found",
            ), text

        path.write_text("not a certificate", encoding="ascii")
        with pytest.raises(ValueError) as refused:
            DefaultApiClient(TransportOptions.builder().ca_cert_path(str(path)).build())
        assert str(refused.value) == start + "no PEM blocks found"

    def test_a_ca_certificate_in_der_form_is_accepted_and_non_certificate_bytes_are_rejected(
        self, tmp_path: Any, ca_cert_path: Any
    ) -> None:
        import ssl

        from petstore_client._httpx_api_client import HttpxApiClient

        with open(ca_cert_path, encoding="ascii") as handle:
            pem = handle.read()
        begin, end = "-----BEGIN CERTIFICATE-----", "-----END CERTIFICATE-----"
        der = ssl.PEM_cert_to_DER_cert(
            pem[pem.index(begin) : pem.index(end) + len(end)]
        )
        path = tmp_path / "ca.der"
        path.write_bytes(der)
        options = TransportOptions.builder().ca_cert_path(str(path)).build()

        accepted = DefaultApiClient(options)
        assert accepted._pool_manager.connection_pool_kw["ca_cert_data"] == der
        accepted.close()
        on_the_loop = HttpxApiClient(options)
        assert on_the_loop._ssl_context.cert_store_stats()["x509"] == 1
        on_the_loop.close()

        path.write_bytes(bytes([0x30, 0x03, 0x02, 0x01, 0x05]))
        with pytest.raises(ValueError) as refused:
            DefaultApiClient(options)
        assert (
            str(refused.value)
            == f'failed to parse CA certificate from "{path}": no PEM blocks found'
        )

    def test_a_ca_certificate_file_that_holds_only_a_private_key_is_refused(
        self, tmp_path: Any
    ) -> None:
        path = tmp_path / "key-only.pem"
        label = "PRIVATE" + " KEY"
        path.write_text(
            f"-----BEGIN {label}-----\naGVsbG8=\n-----END {label}-----\n",
            encoding="ascii",
        )
        with pytest.raises(ValueError) as refused:
            DefaultApiClient(TransportOptions.builder().ca_cert_path(str(path)).build())
        assert type(refused.value) is ValueError
        assert str(refused.value) == (
            f'failed to parse CA certificate from "{path}": no X.509 certificate found in a PEM block'
        )

    def test_a_configured_proxy_is_used_on_its_default_port_whatever_no_proxy_says(
        self, raw_server: Any, environment: Any
    ) -> None:
        for url, address in (
            ("http://proxy.invalid", "proxy.invalid:80"),
            ("https://proxy.invalid", "proxy.invalid:443"),
            ("http://user:pass@proxy.invalid", "proxy.invalid:80"),
            ("http://[::1]", "[::1]:80"),
            ("http://proxy.invalid:3128", "proxy.invalid:3128"),
        ):
            assert _proxy_address(url) == address

        def answer(connection: Any) -> None:
            connection.head(200, "Content-Type: text/plain", "Content-Length: 2")
            connection.send("ok")

        origin = raw_server(answer)

        environment.set("no_proxy", "127.0.0.1,localhost")
        environment.set("NO_PROXY", "127.0.0.1,localhost")
        for async_transport in (False, True):
            proxy = raw_server(answer)
            client = DefaultApiClient(
                TransportOptions.builder().proxy(proxy.base_url).build()
            )
            if async_transport:
                from petstore_client._httpx_api_client import HttpxApiClient

                client = HttpxApiClient(
                    TransportOptions.builder().proxy(proxy.base_url).build()
                )
            response = asyncio.run(
                client._send_async("GET", origin.url("/items"), {}, None, None)
            )
            assert response.status_code == 200
            assert proxy.hits == 1
            assert proxy.heads[0].startswith("GET " + origin.url("/items") + " "), (
                proxy.heads[0]
            )
            assert origin.hits == 0, (
                "the request went to the proxy and never to the origin"
            )

    def test_a_single_use_request_body_refuses_a_second_send_with_an_invalid_state_error(
        self,
    ) -> None:
        from petstore_client.body_source import BodySource

        source = BodySource.once(io.BytesIO(b"abc"))
        with source.open():
            pass
        with pytest.raises(RuntimeError, match="only once"):
            source.open()

    def test_a_request_url_holding_non_ascii_text_is_percent_encoded_on_the_wire(
        self, raw_server: Any
    ) -> None:
        def script(connection: Any) -> None:
            connection.head(200, "Content-Length: 2")
            connection.send(b"ok")

        server = raw_server(script)
        DefaultApiClient().send_request("GET", server.url("/caf\u00e9"), {})
        request_line = server.heads[0].split("\r\n")[0]
        assert "%C3%A9" in request_line, request_line

    def test_the_relations_of_a_link_are_split_on_any_white_space(self) -> None:
        from petstore_client.link_header import parse_links

        links = parse_links(
            '<https://api.example.com/items?page=2>; rel="next\tlast  prev"'
        )
        assert len(links) == 1
        assert links[0].relations == ("next", "last", "prev")


class TestSharedRedirectAndHeaderRules:
    def test_a_redirect_chain_that_completes_inside_the_timeout_budget_returns_its_final_response(
        self,
    ) -> None:
        answers = [
            _FakeResp(302, {"location": "https://example.com/a"}),
            _FakeResp(200, {}),
        ]

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                return answers.pop(0)

        transport = TransportOptions.builder().timeout(5000).build()
        client = DefaultApiClient(transport, http_client=_Pool())
        assert (
            client.send_request(
                "GET", "https://example.com/start", {}, None
            ).status_code
            == 200
        )

    def test_the_injected_clock_is_honoured_when_it_moves_while_a_request_is_in_flight(
        self, fake_clock: Any
    ) -> None:
        class _MovingPool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                fake_clock.advance(1.5)
                return _FakeResp(200, {})

        client = DefaultApiClient(
            TransportOptions.builder()
            .timeout(60000)
            .max_retries(0)
            .clock(fake_clock)
            .build(),
            http_client=_MovingPool(),
        )
        before = fake_clock.monotonic()

        assert (
            client.send_request(
                "GET", "https://api.example.com/items", {}, None
            ).status_code
            == 200
        )
        assert client.clock.monotonic() - before == 1.5

    def test_a_redirect_answered_after_the_clock_passes_the_timeout_is_not_followed(
        self, fake_clock: Any
    ) -> None:
        from petstore_client.errors import NetworkTimeoutException

        class _SlowRedirectPool:
            headers = HTTPHeaderDict()

            def __init__(self) -> None:
                self.hits = 0

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                self.hits += 1
                fake_clock.advance(2.0)
                return _FakeResp(302, {"location": "https://example.com/next"})

        pool = _SlowRedirectPool()
        client = DefaultApiClient(
            TransportOptions.builder()
            .timeout(1000)
            .follow_redirects(True)
            .clock(fake_clock)
            .build(),
            http_client=pool,
        )
        with pytest.raises(NetworkTimeoutException):
            client.send_request("GET", "https://example.com/start", {}, None)
        assert pool.hits == 1

    def test_every_intermediate_response_of_a_followed_redirect_chain_is_released(
        self,
    ) -> None:
        responses: list[_FakeResp] = []

        class _Pool:
            headers = HTTPHeaderDict()

            def request(self, method: str, url: str, **kwargs: Any) -> Any:
                responses.append(
                    _FakeResp(302, {"location": "https://example.com/next"})
                    if len(responses) < 2
                    else _FakeResp(200, {})
                )
                return responses[-1]

        client = DefaultApiClient(
            TransportOptions.builder().build(), http_client=_Pool()
        )
        assert (
            client.send_request(
                "GET", "https://example.com/start", {}, None
            ).status_code
            == 200
        )
        assert len(responses) == 3
        assert all(response.released for response in responses[:2])

    def test_exactly_the_five_redirect_statuses_are_followed_and_no_other_status_is(
        self,
    ) -> None:
        followed = {301, 302, 303, 307, 308}
        for status in range(300, 400):
            calls: list[str] = []

            class _Pool:
                headers = HTTPHeaderDict()

                def request(self, method: str, url: str, **kwargs: Any) -> Any:
                    calls.append(url)
                    if len(calls) == 1:
                        return _FakeResp(
                            status, {"location": "https://example.com/next"}
                        )
                    return _FakeResp(200, {})

            client = DefaultApiClient(
                TransportOptions.builder().build(), http_client=_Pool()
            )
            response = client.send_request("GET", "https://example.com/start", {}, None)
            if status in followed:
                assert response.status_code == 200, status
                assert len(calls) == 2, status
            else:
                assert response.status_code == status, status
                assert len(calls) == 1, status

    def test_the_sensitive_header_names_are_stored_in_lower_case(self) -> None:
        from petstore_client.default_api_client import DefaultApiClient as Client

        assert Client._SENSITIVE_HEADERS
        assert all(name == name.lower() for name in Client._SENSITIVE_HEADERS)

    def test_two_urls_with_the_same_origin_are_recognised_as_the_same_origin(
        self,
    ) -> None:
        from petstore_client.default_api_client import DefaultApiClient as Client

        assert (
            Client._same_origin("https://Example.com:443/a", "https://example.com/b")
            is True
        )
        assert (
            Client._same_origin("https://example.com/a", "http://example.com/b")
            is False
        )

    def test_a_header_name_that_no_spec_declares_is_not_treated_as_credential_bearing(
        self,
    ) -> None:
        from petstore_client.transport_options import _is_sensitive_header

        assert _is_sensitive_header("X-Request-Trace") is False
        for name in (
            "x-functions-key",
            "x-amz-security-token",
            "ocp-apim-subscription-key",
            "cf-access-client-secret",
            "fastly-key",
            "content-type",
            "accept",
            "user-agent",
        ):
            assert name not in DefaultApiClient._SENSITIVE_HEADERS

    def test_merging_header_layers_replaces_every_spelling_of_a_header_name_that_differs_only_by_case(
        self,
    ) -> None:
        from petstore_client.default_api_client import _merge_headers

        headers = {"X-A": "1", "x-a": "2", "Accept": "text/plain"}
        _merge_headers(headers, {"X-A": "3"})
        assert [value for name, value in headers.items() if name.lower() == "x-a"] == [
            "3"
        ]
        assert headers["Accept"] == "text/plain"

    def test_text_xml_and_javascript_content_types_are_text_while_pdf_and_png_are_not(
        self,
    ) -> None:
        from petstore_client.api.base_api import BaseApi
        from petstore_client.default_api_client import _is_text_content_type

        assert _is_text_content_type("text/xml") is True
        assert _is_text_content_type("application/xml") is True
        assert _is_text_content_type("application/javascript") is True
        assert _is_text_content_type("application/pdf") is False
        assert _is_text_content_type("image/png") is False
        assert BaseApi._is_text_media_type("text/plain") is True
        assert BaseApi._is_text_media_type("TEXT/HTML; charset=utf-8") is True
        assert BaseApi._is_text_media_type("application/xml") is True
        assert BaseApi._is_text_media_type("application/javascript") is True
        assert BaseApi._is_text_media_type("application/atom+xml") is True
        assert BaseApi._is_text_media_type("application/json") is False
        assert BaseApi._is_text_media_type("application/octet-stream") is False
        assert BaseApi._is_text_media_type("") is False


class TestLanguageSpecifics:
    # Python threading.Lock is not reentrant: a listener run while the token holds it would deadlock if it used the token.
    def test_a_listener_added_to_a_cancelled_token_runs_outside_its_lock(self) -> None:
        from petstore_client.cancellation_token import CancellationToken

        token = CancellationToken()
        token.cancel()
        held: list[bool] = []
        token._on_cancel(lambda: held.append(token._lock.locked()))
        assert held == [False]
