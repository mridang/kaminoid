defmodule PetstoreClient.ResponseHeadersTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.ResponseHeaders

  test "the header collection matches names without regard to letter case" do
    headers = ResponseHeaders.new(%{"X-First" => ["one", "two"], "x-second" => "three"})

    assert ResponseHeaders.get(headers, "x-first") == "one"
    assert ResponseHeaders.get_all(headers, "X-FIRST") == ["one", "two"]
    assert ResponseHeaders.names(headers) == ["x-first", "x-second"]
    refute ResponseHeaders.empty?(headers)

    reduced = ResponseHeaders.drop(headers, ["X-First"])

    assert ResponseHeaders.names(reduced) == ["x-second"]
    assert ResponseHeaders.names(headers) == ["x-first", "x-second"]
    assert ResponseHeaders.empty?(ResponseHeaders.drop(reduced, ["x-second"]))
    assert ResponseHeaders.names(nil) == []
  end

  test "the response headers give the first value of a header whatever the letter case of its name" do
    headers = ResponseHeaders.new(%{"X-Request-ID" => ["r-1", "r-2"]})

    for name <- ["x-request-id", "X-REQUEST-ID", "X-Request-Id"] do
      assert ResponseHeaders.get(headers, name) == "r-1"
    end

    assert ResponseHeaders.get(headers, "x-missing") == nil
  end

  test "the response headers say whether they are empty and give a copy without the named headers" do
    headers = ResponseHeaders.new(%{"Content-Encoding" => "gzip", "ETag" => "v1"})

    refute ResponseHeaders.empty?(headers)
    assert ResponseHeaders.empty?(ResponseHeaders.new(%{}))

    copy = ResponseHeaders.drop(headers, ["CONTENT-ENCODING"])

    assert ResponseHeaders.names(copy) == ["etag"]
    assert ResponseHeaders.names(headers) == ["content-encoding", "etag"]
  end

  test "the response headers list their names in lower case" do
    headers = ResponseHeaders.new(%{"Content-Type" => "text/plain", "X-TRACE" => "abc"})

    assert ResponseHeaders.names(headers) == ["content-type", "x-trace"]
    assert ResponseHeaders.get(headers, "x-trace") == "abc"
  end
end
