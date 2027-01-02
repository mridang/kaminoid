defmodule PetstoreClient.ApiResultTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.ApiResult

  describe "ApiResult struct" do
    test "exposes status code data raw body and headers" do
      result = %ApiResult{
        status_code: 200,
        data: %{"id" => 1},
        raw_body: ~s({"id":1}),
        headers: PetstoreClient.ResponseHeaders.new(%{"content-type" => "application/json"})
      }

      assert result.status_code == 200
      assert result.data == %{"id" => 1}
      assert result.raw_body == ~s({"id":1})

      assert PetstoreClient.ResponseHeaders.get(result.headers, "content-type") ==
               "application/json"
    end

    test "an API result exposes the deserialized model as its data" do
      model = %{"name" => "lorem", "links" => []}

      result = %ApiResult{
        status_code: 201,
        data: model,
        headers: PetstoreClient.ResponseHeaders.new(%{"location" => "/resources/7"})
      }

      assert result.status_code == 201
      assert result.data == model
      assert PetstoreClient.ResponseHeaders.get(result.headers, "location") == "/resources/7"
    end

    test "an API result exposes the deserialized data" do
      result = %ApiResult{status_code: 200, data: %{"id" => 1}}

      assert result.data == %{"id" => 1}
    end

    test "an API result exposes the response headers it was built with" do
      result = %ApiResult{
        status_code: 200,
        headers: PetstoreClient.ResponseHeaders.new(%{"content-type" => "application/json"})
      }

      assert PetstoreClient.ResponseHeaders.get(result.headers, "content-type") ==
               "application/json"
    end

    test "an API result allows null data for an empty response" do
      result = %ApiResult{status_code: 204}

      assert result.status_code == 204
      assert result.data == nil
      assert result.raw_body == ""
      assert result.headers == PetstoreClient.ResponseHeaders.new(%{})
    end

    test "a result built without headers has an empty header collection" do
      result = %ApiResult{status_code: 200}

      assert result.headers == PetstoreClient.ResponseHeaders.new(%{})
    end
  end

  test "an api result cannot be changed after it is built" do
    built = fn ->
      %ApiResult{
        status_code: 200,
        data: "d",
        raw_body: "b",
        headers: PetstoreClient.ResponseHeaders.new(%{})
      }
    end

    result = built.()

    for field <- result |> Map.from_struct() |> Map.keys() do
      changed = Map.replace!(result, field, :changed)

      assert Map.fetch!(changed, field) == :changed
      assert result == built.()
    end
  end

  describe "headers" do
    test "the headers of an API result are a read only copy taken when the result is built" do
      source = %{"x-request-id" => "1"}
      result = %ApiResult{status_code: 200, headers: PetstoreClient.ResponseHeaders.new(source)}

      _changed = Map.put(source, "x-request-id", "2")

      assert PetstoreClient.ResponseHeaders.get(result.headers, "x-request-id") == "1"
    end

    test "building a result leaves the caller's own header map unchanged" do
      headers = %{"Content-Type" => "application/json"}

      result = %ApiResult{
        status_code: 200,
        raw_body: "",
        headers: PetstoreClient.ResponseHeaders.new(headers)
      }

      assert headers == %{"Content-Type" => "application/json"}

      assert PetstoreClient.ResponseHeaders.get(result.headers, "content-type") ==
               "application/json"
    end
  end
end
