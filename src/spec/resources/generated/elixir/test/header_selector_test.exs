defmodule PetstoreClient.HeaderSelectorTest do
  use ExUnit.Case, async: true

  test "the internal helper types are hidden from the public documentation" do
    for module <- [
          PetstoreClient.HeaderSelector,
          PetstoreClient.ValueSerializer,
          PetstoreClient.EventStream
        ] do
      assert {:docs_v1, _, _, _, :hidden, _, _} = Code.fetch_docs(module)
    end
  end

  describe "json_mime?/1" do
    test "returns true for application json with a charset" do
      assert PetstoreClient.HeaderSelector.json_mime?("application/json; charset=UTF-8") == true
    end

    test "application json in any letter case is recognised as a json media type" do
      assert PetstoreClient.HeaderSelector.json_mime?("APPLICATION/JSON") == true
    end

    test "returns true for vendor JSON types" do
      assert PetstoreClient.HeaderSelector.json_mime?("application/vnd.api+json") == true
      assert PetstoreClient.HeaderSelector.json_mime?("application/vnd.company+json") == true
      assert PetstoreClient.HeaderSelector.json_mime?("application/hal+json") == true
    end

    test "JSON media types are recognised and other media types are not" do
      assert PetstoreClient.HeaderSelector.json_mime?("application/json") == true
      assert PetstoreClient.HeaderSelector.json_mime?("application/json; charset=utf-8") == true
      assert PetstoreClient.HeaderSelector.json_mime?("application/vnd.api+json") == true
      assert PetstoreClient.HeaderSelector.json_mime?("application/xml") == false
      assert PetstoreClient.HeaderSelector.json_mime?("text/plain") == false
      assert PetstoreClient.HeaderSelector.json_mime?("") == false
      assert PetstoreClient.HeaderSelector.json_mime?("application/octet-stream") == false
      assert PetstoreClient.HeaderSelector.json_mime?("application/hal+json") == true
    end

    test "returns false for text html" do
      assert PetstoreClient.HeaderSelector.json_mime?("text/html") == false
    end

    test "returns false for application xml" do
      assert PetstoreClient.HeaderSelector.json_mime?("application/xml") == false
    end

    test "a null media type is not a JSON media type" do
      assert PetstoreClient.HeaderSelector.json_mime?(nil) == false
    end

    test "returns false for empty string" do
      assert PetstoreClient.HeaderSelector.json_mime?("") == false
    end

    test "returns false for application octet stream" do
      assert PetstoreClient.HeaderSelector.json_mime?("application/octet-stream") == false
    end
  end

  describe "select_headers/3" do
    test "sets Accept header when accepts provided" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["application/json"],
          "application/json",
          false
        )

      assert headers["Accept"] == "application/json"
    end

    test "does not set Accept header for empty accepts" do
      headers = PetstoreClient.HeaderSelector.select_headers([], "application/json", false)
      assert headers["Accept"] == nil
      refute Map.has_key?(headers, "Accept")
    end

    test "returns empty string for empty accept array" do
      headers = PetstoreClient.HeaderSelector.select_headers([], "application/json", false)
      assert headers == %{"Content-Type" => "application/json"}
    end

    test "does not set Accept header for null accepts" do
      headers = PetstoreClient.HeaderSelector.select_headers(nil, "application/json", false)
      refute Map.has_key?(headers, "Accept")
    end

    test "the Accept header is empty when every entry is blank" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(["  ", "\t", ""], "application/json", false)

      assert headers == %{"Content-Type" => "application/json"}
    end

    test "sets Content-Type header when not multipart" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["application/json"],
          "application/json",
          false
        )

      assert headers["Content-Type"] == "application/json"
    end

    test "does not set Content-Type header when multipart" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["application/json"],
          "application/json",
          true
        )

      assert headers["Content-Type"] == nil
    end

    test "defaults Content-Type to application json when empty" do
      headers = PetstoreClient.HeaderSelector.select_headers(["application/json"], "", false)
      assert headers["Content-Type"] == "application/json"
    end

    test "the Content-Type defaults to application/json when none is given" do
      headers = PetstoreClient.HeaderSelector.select_headers(["application/json"], nil, false)
      assert headers["Content-Type"] == "application/json"
    end

    test "returns single accept as is" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["application/json"],
          "application/json",
          false
        )

      assert headers["Accept"] == "application/json"
    end

    test "returns single non JSON accept as is" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(["text/html"], "application/json", false)

      assert headers["Accept"] == "text/html"
    end

    test "joins media types in declaration order with a comma" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["image/jpeg", "image/png", "application/json"],
          "application/json",
          false
        )

      assert headers["Accept"] == "image/jpeg, image/png, application/json"
    end

    test "does not reorder or prioritize JSON types" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["text/html", "application/json"],
          "application/json",
          false
        )

      assert headers["Accept"] == "text/html, application/json"
    end

    test "should join non JSON types in declaration order" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["text/html", "text/plain"],
          "application/json",
          false
        )

      assert headers["Accept"] == "text/html, text/plain"
    end

    test "filters out empty entries" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["", "image/png", nil, "application/json"],
          "application/json",
          false
        )

      assert headers["Accept"] == "image/png, application/json"
    end

    test "drops whitespace only entries" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["   ", "application/json"],
          "application/json",
          false
        )

      assert headers["Accept"] == "application/json"
    end

    test "filters out empty and blank entries" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["application/json"],
          "application/json",
          false
        )

      assert headers["Accept"] == "application/json"
    end
  end

  describe "Accept header weights" do
    test "the Accept header lists media types without quality weights" do
      headers =
        PetstoreClient.HeaderSelector.select_headers(
          ["application/json", "application/xml"],
          "application/json",
          false
        )

      assert headers["Accept"] == "application/json, application/xml"
      refute headers["Accept"] =~ "q="
    end
  end
end
