defmodule PetstoreClient.ValueSerializerTest do
  use ExUnit.Case, async: true

  # Two models as the generator writes them: the serializer reads the wire names and their order.
  defmodule Criteria do
    @moduledoc false
    defstruct [:label, :min_count]

    def attribute_map, do: %{label: "label", min_count: "min_count"}
    def json_key_order, do: ["label", "min_count"]
  end

  defmodule Entry do
    @moduledoc false
    defstruct [:id, :complete, status: "open"]

    def attribute_map, do: %{id: "id", status: "status", complete: "complete"}
    def json_key_order, do: ["id", "status", "complete"]
  end

  defmodule Crate do
    @moduledoc false
    defstruct [:id, :name]

    def attribute_map, do: %{id: "id", name: "name"}
    def json_key_order, do: ["id", "name"]
  end

  defmodule Bundle do
    @moduledoc false
    defstruct [:id, :quantity, :code, :complete, status: "placed"]

    def attribute_map,
      do: %{id: "id", quantity: "quantity", code: "code", status: "status", complete: "complete"}

    def json_key_order, do: ["id", "quantity", "code", "status", "complete"]
  end

  describe "path location" do
    test "a parameter with no declared style uses the default style for its location" do
      assert PetstoreClient.ValueSerializer.serialize_styled(
               "id",
               ["a", "b"],
               :path,
               "array",
               nil,
               nil,
               false
             ) ==
               PetstoreClient.ValueSerializer.serialize_styled(
                 "id",
                 ["a", "b"],
                 :path,
                 "array",
                 nil,
                 "simple",
                 false
               )
    end

    test "an absent or null value is sent as null in the query and as an empty value elsewhere" do
      assert PetstoreClient.ValueSerializer.serialize(nil, :query, "string") == nil
      assert PetstoreClient.ValueSerializer.serialize(nil, :header, "string") == ""
      assert PetstoreClient.ValueSerializer.serialize(nil, :path, "string") == ""
    end

    test "string with spaces is URL encoded" do
      assert PetstoreClient.ValueSerializer.serialize("hello world", :path, "string") ==
               "hello%20world"
    end

    test "string with slash is URL encoded" do
      assert PetstoreClient.ValueSerializer.serialize("a/b", :path, "string") == "a%2Fb"
    end

    test "integer returns string for a path value" do
      assert PetstoreClient.ValueSerializer.serialize(42, :path, "integer") == "42"
    end

    test "boolean true returns true for a path value" do
      assert PetstoreClient.ValueSerializer.serialize(true, :path, "boolean") == "true"
    end

    test "boolean false returns false for a path value" do
      assert PetstoreClient.ValueSerializer.serialize(false, :path, "boolean") == "false"
    end
  end

  describe "query location" do
    test "string returns as is for a query value" do
      assert PetstoreClient.ValueSerializer.serialize("hello", :query, "string") == "hello"
    end

    test "integer returns string for a query value" do
      assert PetstoreClient.ValueSerializer.serialize(42, :query, "integer") == "42"
    end

    test "boolean true returns true for a query value" do
      assert PetstoreClient.ValueSerializer.serialize(true, :query, "boolean") == "true"
    end

    test "boolean false returns false for a query value" do
      assert PetstoreClient.ValueSerializer.serialize(false, :query, "boolean") == "false"
    end

    test "array joins with comma by default" do
      assert PetstoreClient.ValueSerializer.serialize(["a", "b", "c"], :query, "array") == "a,b,c"
    end

    test "array items containing a comma keep the literal comma across path styles" do
      assert PetstoreClient.ValueSerializer.serialize_styled(
               "ids",
               ["a,b", "c"],
               :path,
               "array",
               nil,
               "simple",
               false
             ) == "a,b,c"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "ids",
               ["a,b", "c"],
               :path,
               "array",
               nil,
               "label",
               false
             ) == ".a,b,c"
    end

    test "array joins with space for ssv" do
      assert PetstoreClient.ValueSerializer.serialize(["a", "b", "c"], :query, "array",
               collection_format: :ssv
             ) == "a b c"
    end

    test "array joins with tab for tsv" do
      assert PetstoreClient.ValueSerializer.serialize(["a", "b", "c"], :query, "array",
               collection_format: :tsv
             ) == "a\tb\tc"
    end

    test "array joins with comma for csv" do
      assert PetstoreClient.ValueSerializer.serialize(["a", "b", "c"], :query, "array",
               collection_format: :csv
             ) == "a,b,c"
    end

    # A nil element is an empty slot: it is neither skipped nor rendered as the
    # word nil.
    test "a null array element keeps its empty slot" do
      for {format, expected} <- [
            {:csv, "1,,3"},
            {:ssv, "1  3"},
            {:tsv, "1\t\t3"},
            {:pipes, "1||3"},
            {:multi, ["1", "", "3"]}
          ] do
        assert PetstoreClient.ValueSerializer.serialize([1, nil, 3], :query, "array",
                 collection_format: format
               ) == expected
      end
    end

    test "a csv query array keeps an empty slot for a null element" do
      assert PetstoreClient.ValueSerializer.serialize([1, nil, 3], :query, "array",
               collection_format: :csv
             ) == "1,,3"

      assert PetstoreClient.ObjectSerializer.to_query_value(["a", nil, "c"], :csv) == "a,,c"
      assert PetstoreClient.ObjectSerializer.to_query_value(["a", nil, "c"], :ssv) == "a  c"
    end

    test "empty array returns empty string for csv" do
      assert PetstoreClient.ValueSerializer.serialize([], :query, "array") == ""
    end

    test "empty array returns empty list for multi" do
      assert PetstoreClient.ValueSerializer.serialize([], :query, "array",
               collection_format: :multi
             ) == []
    end

    test "single element array returns single value" do
      assert PetstoreClient.ValueSerializer.serialize(["a"], :query, "array") == "a"
    end

    test "array of integers stringifies elements" do
      assert PetstoreClient.ValueSerializer.serialize([1, 2, 3], :query, "array") == "1,2,3"
    end

    test "array of booleans stringifies elements" do
      assert PetstoreClient.ValueSerializer.serialize([true, false], :query, "array") ==
               "true,false"
    end
  end

  describe "array joins in the query" do
    test "an array joins with pipe for pipes" do
      assert PetstoreClient.ValueSerializer.serialize(["a", "b", "c"], :query, "array",
               collection_format: :pipes
             ) == "a|b|c"

      assert PetstoreClient.ValueSerializer.serialize(["blue", "black"], :query, "array",
               collection_format: :pipes
             ) == "blue|black"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "colors",
               ["blue", "black"],
               :query,
               "array",
               :pipes,
               "pipeDelimited",
               false
             ) ==
               "blue|black"
    end

    test "a space delimited array joins with space" do
      assert PetstoreClient.ValueSerializer.serialize(["S", "M"], :query, "array",
               collection_format: :ssv
             ) == "S M"

      styled =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          ["blue", "black"],
          :query,
          "array",
          nil,
          "spaceDelimited",
          false
        )

      assert styled == "blue black"
    end

    test "an array returns a list for multi" do
      assert PetstoreClient.ValueSerializer.serialize(["a", "b", "c"], :query, "array",
               collection_format: :multi
             ) == ["a", "b", "c"]

      assert PetstoreClient.ValueSerializer.serialize(["blue", "black"], :query, "array",
               collection_format: :multi
             ) == ["blue", "black"]
    end

    test "an array of enum values in the multi format returns a list of the wire values" do
      assert PetstoreClient.ValueSerializer.serialize([:blue, :black], :query, "array",
               collection_format: :multi
             ) == ["blue", "black"]
    end
  end

  describe "header location" do
    test "null returns an empty string for a header value" do
      assert PetstoreClient.ValueSerializer.serialize(nil, :header, "string") == ""
    end

    test "string returns as is for a header value" do
      assert PetstoreClient.ValueSerializer.serialize("hello", :header, "string") == "hello"
    end

    test "integer returns string for a header value" do
      assert PetstoreClient.ValueSerializer.serialize(42, :header, "integer") == "42"
    end

    test "boolean true returns true for a header value" do
      assert PetstoreClient.ValueSerializer.serialize(true, :header, "boolean") == "true"
    end

    test "empty array joins to empty string" do
      assert PetstoreClient.ValueSerializer.serialize([], :header, "array") == ""
    end

    test "array of integers stringifies and joins" do
      assert PetstoreClient.ValueSerializer.serialize([1, 2, 3], :header, "array") == "1,2,3"
    end
  end

  describe "cookie location" do
    test "string returns as is for a cookie value" do
      assert PetstoreClient.ValueSerializer.serialize("hello", :cookie, "string") == "hello"
    end

    test "null returns an empty string for a cookie value" do
      assert PetstoreClient.ValueSerializer.serialize(nil, :cookie, "string") == ""
    end
  end

  describe "form location" do
    test "null returns an empty string for a form value" do
      assert PetstoreClient.ValueSerializer.serialize(nil, :form, "string") == ""
    end

    test "string returns as is for a form value" do
      assert PetstoreClient.ValueSerializer.serialize("hello", :form, "string") == "hello"
    end

    test "integer returns string for a form value" do
      assert PetstoreClient.ValueSerializer.serialize(42, :form, "integer") == "42"
    end

    test "boolean true returns true for a form value" do
      assert PetstoreClient.ValueSerializer.serialize(true, :form, "boolean") == "true"
    end

    test "boolean false returns false for a form value" do
      assert PetstoreClient.ValueSerializer.serialize(false, :form, "boolean") == "false"
    end
  end

  describe "serialize_styled/7" do
    test "matrix scalar returns semicolon prefixed name value" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "blue",
          :path,
          "string",
          nil,
          "matrix",
          true
        )

      assert result == ";color=blue"
    end

    test "matrix array with explode true repeats name" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          ["blue", "black"],
          :path,
          "array",
          nil,
          "matrix",
          true
        )

      assert result == ";color=blue;color=black"
    end

    test "matrix null returns empty string" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          nil,
          :path,
          "string",
          nil,
          "matrix",
          true
        )

      assert result == ""
    end

    test "label scalar returns dot prefixed value" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "blue",
          :path,
          "string",
          nil,
          "label",
          true
        )

      assert result == ".blue"
    end

    test "label array with explode false joins with comma" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          ["blue", "black"],
          :path,
          "array",
          nil,
          "label",
          false
        )

      assert result == ".blue,black"
    end

    test "label array with explode true joins with dot separator" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          ["blue", "black"],
          :path,
          "array",
          nil,
          "label",
          true
        )

      assert result == ".blue.black"
    end

    test "label null returns empty string" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          nil,
          :path,
          "string",
          nil,
          "label",
          true
        )

      assert result == ""
    end

    test "space Delimited array with explode true returns list" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          ["blue", "black"],
          :query,
          "array",
          nil,
          "spaceDelimited",
          true
        )

      assert result == ["blue", "black"]
    end

    test "space Delimited scalar returns stringified value" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "blue",
          :query,
          "string",
          nil,
          "spaceDelimited",
          false
        )

      assert result == "blue"
    end

    test "pipe Delimited array with explode true returns list" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          ["blue", "black"],
          :query,
          "array",
          nil,
          "pipeDelimited",
          true
        )

      assert result == ["blue", "black"]
    end

    test "pipe Delimited scalar returns stringified value" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "blue",
          :query,
          "string",
          nil,
          "pipeDelimited",
          false
        )

      assert result == "blue"
    end

    test "form array with explode false joins with comma" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          ["blue", "black"],
          :query,
          "array",
          nil,
          "form",
          false
        )

      assert result == "blue,black"
    end

    test "form scalar with explode true returns string not list" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "blue",
          :query,
          "string",
          nil,
          "form",
          true
        )

      assert is_binary(result)
      assert result == "blue"
    end

    test "form single element array with explode true returns list" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          ["blue"],
          :query,
          "array",
          nil,
          "form",
          true
        )

      assert is_list(result)
      assert result == ["blue"]
    end

    test "form null returns null for query location" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          nil,
          :query,
          "string",
          nil,
          "form",
          true
        )

      assert result == nil
    end

    test "simple null returns empty string" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          nil,
          :path,
          "string",
          nil,
          "simple",
          true
        )

      assert result == ""
    end

    test "simple scalar returns stringified value" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          "5",
          :path,
          "string",
          nil,
          "simple",
          false
        )

      assert result == "5"
    end

    test "simple array joins with comma" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          ["3", "4", "5"],
          :path,
          "array",
          nil,
          "simple",
          false
        )

      assert result == "3,4,5"
    end

    test "simple scalar URL encodes path value" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          "hello world",
          :path,
          "string",
          nil,
          "simple",
          false
        )

      assert result == "hello%20world"
    end

    test "an ipv4 or ipv6 parameter is written in the same canonical text as a body field" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "blue",
          :query,
          "string",
          nil,
          "form",
          true
        )

      assert result == "blue"

      assert PetstoreClient.ObjectSerializer.stringify({192, 0, 2, 1}) == "192.0.2.1"

      assert PetstoreClient.ObjectSerializer.stringify({0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}) ==
               "2001:db8::1"
    end

    test "a null style path parameter behaves like the simple style" do
      null_style =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          "hello world",
          :path,
          "string",
          nil,
          nil,
          false
        )

      simple =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          "hello world",
          :path,
          "string",
          nil,
          "simple",
          false
        )

      assert null_style == simple
      assert null_style == "hello%20world"

      for {given, expected} <- [
            {"1.50E+3", "1500"},
            {"12.345678901234567890123", "12.345678901234567890123"}
          ] do
        assert PetstoreClient.ValueSerializer.serialize_styled(
                 "amount",
                 Decimal.new(given),
                 :query,
                 "Decimal.t()",
                 nil,
                 "form",
                 true
               ) ==
                 expected
      end
    end

    test "an exact decimal query parameter is written with every digit" do
      assert PetstoreClient.ValueSerializer.serialize_styled(
               "maxFee",
               Decimal.new("10.12345678901234567890123"),
               :query,
               "Decimal.t()",
               nil,
               "form",
               true
             ) == "10.12345678901234567890123"
    end

    test "an object parameter in every style is written as its explode setting defines" do
      criteria = %{"color" => "red", "min_count" => 3}

      for {style, explode, expected} <- [
            {"simple", false, "color,red,min_count,3"},
            {"simple", true, "color=red,min_count=3"},
            {"matrix", false, ";criteria=color,red,min_count,3"},
            {"matrix", true, ";color=red;min_count=3"},
            {"label", false, ".color,red,min_count,3"},
            {"label", true, ".color=red.min_count=3"},
            {"pipeDelimited", false, "color|red|min_count|3"},
            {"spaceDelimited", false, "color red min_count 3"}
          ] do
        assert PetstoreClient.ValueSerializer.serialize_styled(
                 "criteria",
                 criteria,
                 :header,
                 "Criteria",
                 nil,
                 style,
                 explode
               ) == expected
      end
    end

    test "an unknown parameter style falls back to plain value serialization" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          "5",
          :query,
          "string",
          nil,
          "unknownStyle",
          false
        )

      assert result == "5"
    end

    test "empty style falls back to location default" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          "5",
          :path,
          "string",
          nil,
          "",
          false
        )

      assert result == "5"
    end
  end

  describe "styled array joins" do
    test "an array of enum values in form style joins the wire values with commas" do
      assert PetstoreClient.ValueSerializer.serialize_styled(
               "colors",
               [:blue, :black],
               :query,
               "array",
               nil,
               "form",
               false
             ) == "blue,black"
    end

    test "a pipe delimited array of enum values joins the wire values with pipes" do
      assert PetstoreClient.ValueSerializer.serialize_styled(
               "colors",
               [:blue, :black],
               :query,
               "array",
               nil,
               "pipeDelimited",
               false
             ) == "blue|black"
    end

    test "a matrix array with explode false joins with comma" do
      assert PetstoreClient.ValueSerializer.serialize_styled(
               "color",
               ["red", "green"],
               :path,
               "array",
               nil,
               "matrix",
               false
             ) == ";color=red,green"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "color",
               ["blue", "black"],
               :path,
               "array",
               nil,
               "matrix",
               false
             ) == ";color=blue,black"
    end

    test "a form array with explode true returns a list" do
      assert PetstoreClient.ValueSerializer.serialize_styled(
               "colors",
               ["blue", "black"],
               :query,
               "array",
               nil,
               "form",
               true
             ) == ["blue", "black"]

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "color",
               ["blue", "black"],
               :query,
               "array",
               nil,
               "form",
               true
             ) == ["blue", "black"]
    end
  end

  describe "uniqueItems (MapSet) parameters" do
    test "a set parameter is expanded like a list" do
      set = MapSet.new(["red", "blue"])

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "labels",
               set,
               :query,
               "array",
               nil,
               "form",
               true
             ) ==
               ["blue", "red"]

      assert PetstoreClient.ValueSerializer.serialize(set, :query, "array",
               collection_format: :multi
             ) == ["blue", "red"]

      assert PetstoreClient.ValueSerializer.serialize(set, :query, "array",
               collection_format: :csv
             ) == "blue,red"
    end
  end

  describe "object-valued parameters (D47)" do
    test "an object valued parameter built from a model is written under each wire name in every style" do
      criteria = %Criteria{label: "lab", min_count: 3}

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "criteria",
               criteria,
               :query,
               "Criteria",
               nil,
               "form",
               true
             ) ==
               {:exploded_object, [{"label", "lab"}, {"min_count", "3"}]}

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "criteria",
               criteria,
               :query,
               "Criteria",
               nil,
               "form",
               false
             ) ==
               "label,lab,min_count,3"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "criteria",
               criteria,
               :header,
               "Criteria",
               nil,
               "simple",
               false
             ) ==
               "label,lab,min_count,3"

      assert PetstoreClient.ValueSerializer.serialize_deep_object("criteria", criteria) ==
               [{"criteria[label]", "lab"}, {"criteria[min_count]", "3"}]
    end

    test "an unset optional property or a null map entry is left out of the serialized output" do
      criteria = %Criteria{label: "lab"}

      assert PetstoreClient.ValueSerializer.object_pairs("p", criteria) == [{"label", "lab"}]

      assert PetstoreClient.ValueSerializer.object_pairs("p", %{"b" => 2, "a" => 1}) == [
               {"a", "1"},
               {"b", "2"}
             ]
    end

    test "a nested object leaf in a styled parameter is rejected with a serialization error" do
      for leaf <- [%{"x" => 1}, [1, 2]] do
        text =
          "Parameter 'criteria' has a nested value under 'a', which cannot be written in this style"

        assert_raise PetstoreClient.Errors.SerializationException, text, fn ->
          PetstoreClient.ValueSerializer.serialize_styled(
            "criteria",
            %{"a" => leaf},
            :query,
            "map()",
            nil,
            "form",
            false
          )
        end

        assert_raise PetstoreClient.Errors.SerializationException, text, fn ->
          PetstoreClient.ValueSerializer.serialize_deep_object("criteria", %{"a" => leaf})
        end
      end
    end
  end

  describe "form and simple object expansion" do
    test "expands an exploded form query value to one entry per property" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "criteria",
          %{"breed" => "lab", "min_age" => "3"},
          :query,
          "object",
          nil,
          "form",
          true
        )

      assert result == {:exploded_object, [{"breed", "lab"}, {"min_age", "3"}]}
    end

    test "form not exploded is one comma separated key and value list" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "filter",
          %{"a" => "1", "b" => "2"},
          :query,
          "object",
          nil,
          "form",
          false
        )

      assert result == "a,1,b,2"
    end

    test "serialize Styled writes a simple style object as a header list" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "X-Filter",
          %{"a" => "1", "b" => "2"},
          :header,
          "object",
          nil,
          "simple",
          false
        )

      assert result == "a,1,b,2"

      for location <- [:header, :path] do
        assert PetstoreClient.ValueSerializer.serialize_styled(
                 "X-Filter",
                 %{"a" => "1", "b" => "2"},
                 location,
                 "object",
                 nil,
                 "simple",
                 true
               ) ==
                 "a=1,b=2"
      end
    end
  end

  describe "date-time parameter" do
    test "the time of a date time parameter that is not a date format is kept" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "since",
          ~U[2024-01-15 10:30:00Z],
          :path,
          "string",
          nil,
          "simple",
          false
        )

      assert String.starts_with?(result, "2024-01-15T10:30:00")
    end
  end

  test "a list parameter that holds an object or a list is refused" do
    styles = [
      {:query, "form", true},
      {:query, "form", false},
      {:query, "spaceDelimited", false},
      {:query, "pipeDelimited", false},
      {:path, "simple", false},
      {:path, "label", false},
      {:path, "matrix", false},
      {:header, "simple", false},
      {:cookie, "form", false},
      {:query, nil, false}
    ]

    for {items, index} <- [
          {["plain", %{"key" => "value"}], 1},
          {[%{"key" => "value"}], 0},
          {["plain", ["inner"]], 1}
        ] do
      text =
        "Parameter 'filter' has a nested value under '#{index}', which cannot be written in this style"

      for {location, style, explode} <- styles do
        error =
          assert_raise PetstoreClient.Errors.SerializationException, fn ->
            PetstoreClient.ValueSerializer.serialize_styled(
              "filter",
              items,
              location,
              "array",
              nil,
              style,
              explode
            )
          end

        assert error.message == text, "#{location} #{style}"
      end

      for explode <- [true, false] do
        error =
          assert_raise PetstoreClient.Errors.SerializationException, fn ->
            PetstoreClient.ValueSerializer.cookie_pairs("filter", items, explode)
          end

        assert error.message == text
      end
    end

    # Without the name of the parameter the error says `value`.
    for {items, index} <- [{["plain", %{"key" => "value"}], 1}, {[["inner"]], 0}],
        location <- [:query, :path, :header] do
      error =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ValueSerializer.serialize(items, location, "array")
        end

      assert error.message ==
               "Parameter 'value' has a nested value under '#{index}', which cannot be written in this style"
    end

    # A date, a decimal, an address and a secret are one scalar each.
    scalars = [
      ~D[2024-01-02],
      Decimal.new("1.50"),
      {127, 0, 0, 1},
      PetstoreClient.SecretString.new("word")
    ]

    assert PetstoreClient.ValueSerializer.serialize_styled(
             "filter",
             scalars,
             :query,
             "array",
             nil,
             "form",
             false
           ) ==
             "2024-01-02,1.50,127.0.0.1,word"
  end

  describe "object-valued parameters refuse nested values" do
    test "a nested object or array inside an object valued parameter is refused with a serialization error" do
      for nested <- [%{"c" => 1}, [1, 2]] do
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ValueSerializer.object_pairs("p", %{"a" => nested})
        end
      end
    end
  end

  describe "format:date parameter given a date-time" do
    test "a cookie parameter carrying a json model is fully percent encoded colons and dots included" do
      result = PetstoreClient.ValueSerializer.encode_content_cookie(~s({"a":1.5}))

      assert result == "%7B%22a%22%3A1%2E5%7D"
    end

    test "a date time for a date format parameter is written as its calendar date" do
      assert PetstoreClient.ValueSerializer.serialize(~U[2024-01-02 23:30:00Z], :query, "date") ==
               "2024-01-02"

      assert PetstoreClient.ValueSerializer.serialize(~N[2024-01-02 10:30:00], :query, "date") ==
               "2024-01-02"

      assert PetstoreClient.ValueSerializer.serialize(
               [~U[2024-01-02 23:30:00Z], ~D[2024-01-03]],
               :query,
               "date[]"
             ) ==
               "2024-01-02,2024-01-03"
    end
  end

  describe "serialize_query_string/4" do
    test "a querystring parameter repeats a key per item applies the encodings and refuses a nested object" do
      fields = %{
        "term" => "a b",
        "tags" => ["x", "y"],
        "states" => ["on", "off"],
        "path" => "a/b",
        "extra" => [1, 2],
        "unset" => nil,
        "none" => []
      }

      forms = %{"states" => "|", "extra" => "json"}
      result = PetstoreClient.ValueSerializer.serialize_query_string("q", fields, forms, ["path"])

      assert Map.new(result) == %{
               "term" => "a b",
               "tags" => ["x", "y"],
               "states" => "on|off",
               "path" => {:allow_reserved, "a/b"},
               "extra" => "[1,2]"
             }

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ValueSerializer.serialize_query_string(
          "q",
          %{"inner" => %{"deeper" => 1}},
          %{},
          []
        )
      end
    end
  end

  describe "serialize_deep_object/2" do
    test "a deep Object parameter writes each property as name key" do
      result =
        PetstoreClient.ValueSerializer.serialize_deep_object("filter", %{
          "type" => "dog",
          "status" => "active"
        })

      assert result == [{"filter[status]", "active"}, {"filter[type]", "dog"}]
    end

    test "a deep object parameter built from a model keeps its declaration order" do
      entry = %Entry{id: 1, complete: true}
      result = PetstoreClient.ValueSerializer.serialize_deep_object("entry", entry)
      assert Enum.map(result, &elem(&1, 0)) == ["entry[id]", "entry[status]", "entry[complete]"]
    end

    test "a deep object parameter built from a model writes each property under its own name in brackets" do
      result =
        PetstoreClient.ValueSerializer.serialize_deep_object("filter", %Crate{id: 3, name: "Dogs"})

      assert {"filter[id]", "3"} in result
      assert {"filter[name]", "Dogs"} in result
    end

    test "deep object pairs follow declaration order for a model and ascending key order for a map" do
      # The unset code between the quantity and the status is left out.
      order = %Bundle{id: 3, quantity: 2, complete: true}

      assert PetstoreClient.ValueSerializer.serialize_deep_object("filter", order) == [
               {"filter[id]", "3"},
               {"filter[quantity]", "2"},
               {"filter[status]", "placed"},
               {"filter[complete]", "true"}
             ]

      map = Map.new(["size", "color", "brand", "age"], &{&1, String.upcase(&1)})

      assert PetstoreClient.ValueSerializer.serialize_deep_object("filter", map) == [
               {"filter[age]", "AGE"},
               {"filter[brand]", "BRAND"},
               {"filter[color]", "COLOR"},
               {"filter[size]", "SIZE"}
             ]

      assert PetstoreClient.ValueSerializer.serialize_deep_object("expand", ["a", "b"]) == [
               {"expand[0]", "a"},
               {"expand[1]", "b"}
             ]
    end

    test "basic map returns bracketed keys" do
      result =
        PetstoreClient.ValueSerializer.serialize_deep_object("filter", %{
          "color" => "blue",
          "size" => "large"
        })

      assert result == [{"filter[color]", "blue"}, {"filter[size]", "large"}]
    end

    test "a null deep object parameter serializes to no pairs" do
      result = PetstoreClient.ValueSerializer.serialize_deep_object("filter", nil)
      assert result == []
    end
  end

  # Cross-language parity tests for path-segment percent-encoding.
  # Every SDK must produce identical encoded strings for these inputs.
  describe "path encoding parity" do
    test "ASCII safe pass through" do
      assert PetstoreClient.ValueSerializer.serialize("abc123", :path, "string") == "abc123"
    end

    test "a question mark in a path value is percent-encoded" do
      assert PetstoreClient.ValueSerializer.serialize("a?b", :path, "string") == "a%3Fb"
    end

    test "a hash sign in a path value is percent-encoded" do
      assert PetstoreClient.ValueSerializer.serialize("a#b", :path, "string") == "a%23b"
    end

    test "a plus sign is preserved as a sub delimiter" do
      assert PetstoreClient.ValueSerializer.serialize("a+b", :path, "string") == "a+b"
    end

    test "path is segment encoded once" do
      for {char, encoded} <- [
            {" ", "%20"},
            {"/", "%2F"},
            {"?", "%3F"},
            {"#", "%23"},
            {"[", "%5B"},
            {"]", "%5D"},
            {"%", "%25"},
            {"\"", "%22"},
            {"<", "%3C"},
            {">", "%3E"},
            {"|", "%7C"},
            {"^", "%5E"},
            {"`", "%60"},
            {"{", "%7B"},
            {"}", "%7D"},
            {"\\", "%5C"}
          ] do
        assert PetstoreClient.ValueSerializer.serialize("a" <> char <> "b", :path, "string") ==
                 "a" <> encoded <> "b"
      end
    end

    test "a path value keeps unreserved and sub delimiter characters literal and encodes the rest" do
      literal = "-._~!$&'()*+,;=:@"

      for code <- 0x20..0x7E do
        char = <<code>>
        kept = URI.char_unreserved?(code) or String.contains?(literal, char)
        expected = if kept, do: char, else: "%" <> Base.encode16(char)

        assert PetstoreClient.ValueSerializer.serialize("a" <> char <> "b", :path, "string") ==
                 "a" <> expected <> "b"
      end
    end

    test "a tilde is kept literal in a path parameter value" do
      assert PetstoreClient.ValueSerializer.serialize("a~b", :path, "string") == "a~b"
      assert PetstoreClient.ValueSerializer.serialize("~", :path, "string") == "~"
    end

    test "an already percent encoded value is encoded again" do
      assert PetstoreClient.ValueSerializer.serialize("a%20b", :path, "string") == "a%2520b"
    end

    test "unicode encoded as UTF-8 percent" do
      assert PetstoreClient.ValueSerializer.serialize("日本", :path, "string") ==
               "%E6%97%A5%E6%9C%AC"
    end

    test "a request url holding non ascii text is percent encoded on the wire" do
      assert PetstoreClient.ValueSerializer.serialize("café", :path, "string") == "caf%C3%A9"
    end

    test "an empty string path value is kept as an empty string" do
      assert PetstoreClient.ValueSerializer.serialize("", :path, "string") == ""
    end

    test "a scalar in the simple style is percent-encoded" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "a b",
          :path,
          "string",
          nil,
          "simple",
          false
        )

      assert result == "a%20b"
    end

    test "simple style array encodes each item" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          ["a b", "c?d"],
          :path,
          "array",
          nil,
          "simple",
          false
        )

      assert result == "a%20b,c%3Fd"
    end

    test "path array item with reserved char is percent encoded" do
      # Gap W1 regression: every per-item path value in a styled array
      # must be percent-encoded BEFORE being joined with the structural
      # separator. Otherwise '/', '?', '#', space leak into the URL.
      items = ["a/b", "c"]

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "name",
               items,
               :path,
               "array",
               nil,
               "simple",
               false
             ) == "a%2Fb,c"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "name",
               items,
               :path,
               "array",
               nil,
               "label",
               true
             ) == ".a%2Fb.c"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "name",
               items,
               :path,
               "array",
               nil,
               "matrix",
               false
             ) == ";name=a%2Fb,c"
    end

    test "a matrix style path value is written with its prefix and percent-encoded" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "a b",
          :path,
          "string",
          nil,
          "matrix",
          false
        )

      assert result == ";color=a%20b"
    end

    test "a label style path value is written with its prefix and percent-encoded" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "a b",
          :path,
          "string",
          nil,
          "label",
          false
        )

      assert result == ".a%20b"
    end

    test "query location is not path encoded" do
      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "color",
          "a b",
          :query,
          "string",
          nil,
          "form",
          false
        )

      assert result == "a b"
    end

    test "an empty string path parameter is refused" do
      # Gap W — empty-string path values silently produce malformed
      # URLs like `/resource//details`; reject at serialization time so
      # callers see the real error rather than a downstream 404.
      assert_raise ArgumentError, fn ->
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          "",
          :path,
          "string",
          nil,
          "simple",
          false
        )
      end
    end

    test "path styled simple keeps dots inside a value" do
      assert PetstoreClient.ValueSerializer.serialize_styled(
               "name",
               "a..b",
               :path,
               "string",
               nil,
               "simple",
               false
             ) ==
               "a..b"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "name",
               ".hidden",
               :path,
               "string",
               nil,
               nil,
               false
             ) ==
               ".hidden"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "name",
               "..",
               :path,
               "string",
               nil,
               "label",
               false
             ) ==
               "...",
             "the label style writes three dots, which is not a dot segment"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "name",
               ".",
               :path,
               "string",
               nil,
               "matrix",
               false
             ) == ";name=."

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "name",
               "..",
               :path,
               "string",
               nil,
               "matrix",
               false
             ) == ";name=.."

      error =
        assert_raise ArgumentError, fn ->
          PetstoreClient.ValueSerializer.serialize_styled(
            "name",
            ".",
            :path,
            "string",
            nil,
            "label",
            false
          )
        end

      assert error.message == "Path parameter 'name' must not be '.' or '..'"
    end

    test "a path value is percent encoded exactly once never twice" do
      # path-double-encoding: serialize_styled already percent-encodes the path
      # segment, so the api template must NOT wrap it again. A space must become
      # %20 (never %2520) and a slash %2F (never %252F).
      space =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          "a b",
          :path,
          "string",
          nil,
          "simple",
          false
        )

      assert space == "a%20b"
      refute String.contains?(space, "%2520")

      slash =
        PetstoreClient.ValueSerializer.serialize_styled(
          "id",
          "a/b",
          :path,
          "string",
          nil,
          "simple",
          false
        )

      assert slash == "a%2Fb"
      refute String.contains?(slash, "%252F")
    end
  end

  # N3/W3 parity: `format: date` path parameters must emit a date-only
  # string (YYYY-MM-DD), not a full ISO datetime. Elixir models
  # `format: date` as `Date`, whose `Date.to_iso8601/1` already produces
  # YYYY-MM-DD.
  describe "format:date path parameter emits YYYY-MM-DD" do
    test "a date value is written as YYYY MM DD" do
      date = ~D[2024-01-15]
      assert PetstoreClient.ValueSerializer.serialize(date, :query, "string") == "2024-01-15"
      assert PetstoreClient.ValueSerializer.serialize(date, :header, "string") == "2024-01-15"
      assert PetstoreClient.ValueSerializer.serialize(date, :path, "string") == "2024-01-15"
    end

    test "a date only cookie value is written as a bare date" do
      assert PetstoreClient.ValueSerializer.cookie_pairs("c", ~D[2024-01-01], true) ==
               "c=2024-01-01"

      assert PetstoreClient.ObjectSerializer.to_cookie_value(~D[2024-01-01]) == "2024-01-01"
    end

    test "an array of date values is written with each element as YYYY MM DD" do
      dates = [~D[2024-01-15], ~D[2024-02-01]]

      assert PetstoreClient.ValueSerializer.serialize(dates, :header, "array") ==
               "2024-01-15,2024-02-01"

      assert PetstoreClient.ValueSerializer.serialize(dates, :query, "array") ==
               "2024-01-15,2024-02-01"

      assert PetstoreClient.ValueSerializer.serialize(dates, :query, "array",
               collection_format: :csv
             ) == "2024-01-15,2024-02-01"

      assert PetstoreClient.ValueSerializer.serialize(dates, :query, "array",
               collection_format: :multi
             ) == ["2024-01-15", "2024-02-01"]

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "d",
               dates,
               :query,
               "array",
               nil,
               "form",
               true
             ) == ["2024-01-15", "2024-02-01"]
    end

    test "date in path returns YYYY MM DD" do
      date = ~D[2024-01-15]
      assert PetstoreClient.ValueSerializer.serialize(date, :path, "string") == "2024-01-15"
    end

    test "local Date via serialize Styled simple path returns YYYY MM DD" do
      date = ~D[2024-01-15]

      result =
        PetstoreClient.ValueSerializer.serialize_styled(
          "since",
          date,
          :path,
          "string",
          nil,
          "simple",
          false
        )

      assert result == "2024-01-15"
    end

    test "a date at a day or year boundary still emits a date only value" do
      # UTC/midnight edge: a date on the year boundary must serialize as a bare
      # YYYY-MM-DD with no time/offset suffix, matching the stringifyDate UTC
      # behaviour of Go/Node/Swift/Dart.
      date = ~D[2024-12-31]
      assert PetstoreClient.ValueSerializer.serialize(date, :path, "string") == "2024-12-31"
    end
  end

  describe "allowReserved query encoding" do
    test "an allowReserved value still percent-encodes non-ASCII characters" do
      assert PetstoreClient.ValueSerializer.encode_query_allowing_reserved("ñ/é a") ==
               "%C3%B1/%C3%A9%20a"
    end

    test "only the RFC 3986 query legal reserved set stays literal" do
      assert PetstoreClient.ValueSerializer.encode_query_allowing_reserved(
               "a:b/c?d[e]f@g!h$i&j'k(l)m*n+o,p;q=r~s#t u"
             ) ==
               "a:b/c?d%5Be%5Df@g!h$i&j'k(l)m*n+o,p;q=r~s%23t%20u"
    end

    test "reserved characters left literal other characters still encoded" do
      assert PetstoreClient.ValueSerializer.encode_query_allowing_reserved("v1.0/beta:rc1") ==
               "v1.0/beta:rc1"

      # Space is illegal in a URL and must still be percent-encoded (as %20, not
      # +) even when reserved characters are preserved.
      assert PetstoreClient.ValueSerializer.encode_query_allowing_reserved("a b:c") == "a%20b:c"

      # A percent sign is encoded like any character, so an existing triplet is not kept.
      assert PetstoreClient.ValueSerializer.encode_query_allowing_reserved("a%2Fb") == "a%252Fb"
    end

    test "a value is marked allow-reserved only when the parameter allows reserved characters" do
      assert PetstoreClient.ValueSerializer.maybe_allow_reserved("plain", false) == "plain"

      assert PetstoreClient.ValueSerializer.maybe_allow_reserved("v1/beta", true) ==
               {:allow_reserved, "v1/beta"}

      assert PetstoreClient.ValueSerializer.maybe_allow_reserved(nil, true) == nil
    end
  end

  test "an object valued path or query parameter is written with the prefix separators and explode of its style" do
    object = %{"role" => "admin", "firstName" => "Alex"}

    assert PetstoreClient.ValueSerializer.serialize_styled(
             "filter",
             object,
             :path,
             "object",
             nil,
             "label",
             false
           ) ==
             ".firstName,Alex,role,admin"

    assert PetstoreClient.ValueSerializer.serialize_styled(
             "filter",
             object,
             :path,
             "object",
             nil,
             "label",
             true
           ) ==
             ".firstName=Alex.role=admin"

    assert PetstoreClient.ValueSerializer.serialize_styled(
             "filter",
             object,
             :path,
             "object",
             nil,
             "matrix",
             false
           ) ==
             ";filter=firstName,Alex,role,admin"

    assert PetstoreClient.ValueSerializer.serialize_styled(
             "filter",
             object,
             :path,
             "object",
             nil,
             "matrix",
             true
           ) ==
             ";firstName=Alex;role=admin"

    assert PetstoreClient.ValueSerializer.serialize_styled(
             "filter",
             object,
             :query,
             "object",
             nil,
             "form",
             false
           ) ==
             "firstName,Alex,role,admin"
  end

  test "an object valued parameter in a delimited style alternates keys and values joined by the delimiter" do
    object = %{"role" => "admin", "firstName" => "Alex"}

    for explode <- [false, true] do
      assert PetstoreClient.ValueSerializer.serialize_styled(
               "filter",
               object,
               :query,
               "object",
               nil,
               "pipeDelimited",
               explode
             ) ==
               "firstName|Alex|role|admin"

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "filter",
               object,
               :query,
               "object",
               nil,
               "spaceDelimited",
               explode
             ) ==
               "firstName Alex role admin"
    end
  end

  test "an allow reserved query value keeps reserved characters literal and encodes other characters" do
    items = ["a/b", "c"]

    assert PetstoreClient.ValueSerializer.serialize_styled(
             "name",
             items,
             :path,
             "array",
             nil,
             "simple",
             false
           ) ==
             "a%2Fb,c"

    assert PetstoreClient.ValueSerializer.serialize_styled(
             "name",
             items,
             :path,
             "array",
             nil,
             "label",
             true
           ) ==
             ".a%2Fb.c"

    assert PetstoreClient.ValueSerializer.serialize_styled(
             "name",
             items,
             :path,
             "array",
             nil,
             "matrix",
             false
           ) ==
             ";name=a%2Fb,c"

    assert PetstoreClient.ValueSerializer.encode_query_allowing_reserved("v1.0/beta:rc1") ==
             "v1.0/beta:rc1"

    assert PetstoreClient.ValueSerializer.encode_query_allowing_reserved("a b:c") == "a%20b:c"

    assert PetstoreClient.ValueSerializer.encode_query_allowing_reserved(
             "a:b/c?d[e]f@g!h$i&j'k(l)m*n+o,p;q=r~s#t u"
           ) ==
             "a:b/c?d%5Be%5Df@g!h$i&j'k(l)m*n+o,p;q=r~s%23t%20u"
  end

  describe "content cookie bytes" do
    test "a content cookie keeps only unreserved characters literal and encodes the dot too" do
      json = PetstoreClient.ObjectSerializer.serialize(%{"k" => "a b~*é"})

      assert PetstoreClient.ValueSerializer.encode_content_cookie(json) ==
               "%7B%22k%22%3A%22a%20b~%2A%C3%A9%22%7D"

      assert PetstoreClient.ObjectSerializer.stringify(
               Duration.new!(second: 3600, microsecond: {0, 6})
             ) == "3600s"
    end
  end

  describe "query and path encoding rules" do
    test "only RFC 3986 unreserved characters stay literal and every other character is encoded" do
      assert PetstoreClient.ValueSerializer.encode_path_segment("a~b c/é") == "a~b%20c%2F%C3%A9"
    end

    test "a string value passes through unchanged without normalising its form" do
      decomposed = "é"

      assert PetstoreClient.ValueSerializer.serialize(decomposed, :path, "string") == "e%CC%81"
    end
  end

  describe "misc wire behaviours" do
    test "a set optional scalar parameter sends its value in every location and style" do
      for location <- [:path, :query, :header, :cookie] do
        assert PetstoreClient.ValueSerializer.serialize(5, location, "integer") == "5"
      end
    end
  end

  describe "misc parity deep object" do
    test "an object parameter becomes name and value pairs keyed by wire name sorted" do
      assert PetstoreClient.ValueSerializer.serialize_deep_object("filter", %{
               "b" => "2",
               "c" => nil,
               "a" => "1"
             }) ==
               [{"filter[a]", "1"}, {"filter[b]", "2"}]

      assert PetstoreClient.ValueSerializer.serialize_styled(
               "filter",
               %{"b" => "2", "c" => nil, "a" => "1"},
               :query,
               "object",
               nil,
               "form",
               false
             ) ==
               "a,1,b,2"
    end
  end

  describe "cookie style and allowReserved in a path" do
    test "a cookie style value is written as RFC 6265 pairs and never percent encoded" do
      vs = PetstoreClient.ValueSerializer
      assert vs.cookie_pairs("region", "eu", true) == "region=eu"
      assert vs.cookie_pairs("region", ["a", "b"], false) == "region=a,b"
      assert vs.cookie_pairs("region", ["a", "b"], true) == "region=a; region=b"

      assert vs.cookie_pairs("region", %{"k1" => "v1", "k2" => "v2"}, false) ==
               "region=k1,v1,k2,v2"

      assert vs.cookie_pairs("region", %{"k1" => "v1", "k2" => "v2"}, true) == "k1=v1; k2=v2"
      assert vs.cookie_pairs("region", "a%2Cb", true) == "region=a%2Cb"
      assert vs.cookie_pairs("region", nil, true) == ""
    end

    test "a cookie style value with a character outside the cookie octet set is refused naming the cookie" do
      vs = PetstoreClient.ValueSerializer

      for {value, explode} <- [{["a b"], false}, {"a;b", true}, {["a,b"], true}] do
        error = assert_raise ArgumentError, fn -> vs.cookie_pairs("region", value, explode) end

        assert error.message ==
                 "Cookie value for 'region' contains characters outside the RFC 6265 cookie-octet set; percent-encode the value before passing it"
      end
    end

    test "a path value with allow Reserved keeps path legal reserved characters literal" do
      vs = PetstoreClient.ValueSerializer

      assert vs.allow_reserved_in_path(vs.encode_path_segment("v1.0/beta:rc1@x")) ==
               "v1.0/beta:rc1@x"

      assert vs.allow_reserved_in_path(vs.encode_path_segment("a?b#c[d]e%f g")) ==
               "a%3Fb%23c%5Bd%5De%25f%20g"

      assert vs.allow_reserved_in_path("%2f") == "/"
    end
  end

  test "a json content value in a cookie is fully percent encoded." do
    json = PetstoreClient.ObjectSerializer.serialize(%{"id" => [1, 2], "tag" => "a.b:c"})

    assert PetstoreClient.ValueSerializer.encode_content_cookie(json) ==
             "%7B%22id%22%3A%5B1%2C2%5D%2C%22tag%22%3A%22a%2Eb%3Ac%22%7D"
  end

  test "a json content value in a path is percent encoded once." do
    json = PetstoreClient.ObjectSerializer.serialize(%{"q" => "100%25 a/b"})

    assert PetstoreClient.ValueSerializer.encode_path_segment(json) ==
             "%7B%22q%22:%22100%2525%20a%2Fb%22%7D"
  end

  test "a number has one text in every location" do
    vs = PetstoreClient.ValueSerializer
    serializer = PetstoreClient.ObjectSerializer

    for {value, text} <- [{1.5, "1.5"}, {-7, "-7"}, {Decimal.new("10.50"), "10.50"}] do
      for {location, style} <- [
            {:path, "simple"},
            {:query, "form"},
            {:header, "simple"},
            {:cookie, "form"}
          ] do
        assert vs.serialize_styled("n", value, location, "number", nil, style, false) == text
      end

      assert serializer.to_form_value(value) == text
      assert serializer.serialize(value) == text
    end

    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      vs.serialize_styled("n", Decimal.new("Infinity"), :query, "number", nil, "form", false)
    end

    assert_raise PetstoreClient.Errors.SerializationException, fn ->
      serializer.serialize(Decimal.new("NaN"))
    end
  end

  test "a tilde in each element of a styled array is kept literal." do
    vs = PetstoreClient.ValueSerializer

    assert vs.serialize_styled("ids", ["~a", "b~c"], :path, "array", nil, "simple", false) ==
             "~a,b~c"

    assert vs.serialize_styled("ids", ["a~b", "c~d"], :path, "array", nil, "simple", false) ==
             "a~b,c~d"
  end
end
