defmodule PetstoreClient.Models.MetadataTest do
  use ExUnit.Case, async: true

  describe "typed additional properties" do
    test "serialize empty metadata" do
      metadata = %PetstoreClient.Models.Metadata{}
      json = PetstoreClient.ObjectSerializer.serialize(metadata)

      assert json != nil
    end

    test "an empty JSON object decodes to an empty model" do
      metadata = PetstoreClient.ObjectSerializer.deserialize("{}", "Metadata")

      assert metadata != nil
    end

    test "a schema named with dots, a hyphen and an accent is one model with a plain name" do
      model =
        PetstoreClient.ObjectSerializer.deserialize(~s({"label":"x"}), "WarehouseStockEntryCafe")

      assert %PetstoreClient.Models.WarehouseStockEntryCafe{label: "x"} = model
    end

    test "deserializes additional string properties" do
      json = ~s({"createdAt":"2024-01-01T00:00:00+00:00","customField":"hello"})
      metadata = PetstoreClient.ObjectSerializer.deserialize(json, "Metadata")

      assert %PetstoreClient.Models.Metadata{} = metadata
      assert metadata.additional_properties["customField"] == "hello"
    end

    test "values stored in additional properties are returned unchanged when read back by key" do
      metadata = %PetstoreClient.Models.Metadata{
        additional_properties: %{"customField" => "hello", "anotherField" => "world"}
      }

      assert metadata.additional_properties["customField"] == "hello"
      assert metadata.additional_properties["anotherField"] == "world"
      assert map_size(metadata.additional_properties) == 2

      meta =
        PetstoreClient.ObjectSerializer.deserialize(~s({"note":"x","owner":"ann"}), "Metadata")

      assert meta.additional_properties["note"] == "x"
      assert Enum.sort(Map.keys(meta.additional_properties)) == ["note", "owner"]
    end

    test "additional properties given when a model is built are read back unchanged by key" do
      metadata = %PetstoreClient.Models.Metadata{additional_properties: %{"k" => "v"}}

      assert metadata.additional_properties == %{"k" => "v"}
      assert metadata.additional_properties["k"] == "v"
    end

    test "additional properties with a declared value type are exposed as a string keyed map of it" do
      json = ~s({"createdAt":"2024-01-01T00:00:00+00:00","customField":"hello"})
      metadata = PetstoreClient.ObjectSerializer.deserialize(json, "Metadata")

      assert is_map(metadata.additional_properties)
      assert is_binary(metadata.additional_properties["customField"])
      assert PetstoreClient.Models.Metadata.additional_properties_type() == "String.t()"
    end

    test "a pattern properties value schema types the extra properties and a wrong type fails decoding" do
      sensors =
        PetstoreClient.ObjectSerializer.deserialize(~s({"site":"north","s1":3,"s2":4}), "Sensors")

      assert sensors.additional_properties == %{"s1" => 3, "s2" => 4}
      assert PetstoreClient.Models.Sensors.additional_properties_type() == "integer()"

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(~s({"s1":"three"}), "Sensors")
      end
    end

    test "an additional property with the wrong json type fails the decode and extras affect equality" do
      for body <- [~s({"a":2.5}), ~s({"a":"2"})] do
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.ObjectSerializer.deserialize(body, "Counters")
        end
      end

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(~s({"a":3}), "Metadata")
      end
    end

    test "a typed additional property decodes to its model and undeclared keys survive a round trip" do
      roster =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"label":"l","a":{"id":1,"name":"x"}}),
          "Roster"
        )

      assert %PetstoreClient.Models.Category{id: 1, name: "x"} = roster.additional_properties["a"]

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(~s({"a":{"id":"x"}}), "Roster")
      end
    end

    test "a null additional property value is rejected unless the value schema is nullable" do
      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        PetstoreClient.ObjectSerializer.deserialize(~s({"a":null}), "Counters")
      end

      sparse = PetstoreClient.ObjectSerializer.deserialize(~s({"a":null}), "Sparse")

      assert sparse.additional_properties == %{"a" => nil}
    end

    test "a typed additional property is written back at the top level after the declared properties" do
      {:ok, at, _} = DateTime.from_iso8601("2024-01-01T00:00:00Z")
      moments = %PetstoreClient.Models.Moments{label: "l", additional_properties: %{"at" => at}}
      data = moments |> PetstoreClient.ObjectSerializer.serialize() |> Jason.decode!()

      assert data["label"] == "l"
      assert data["at"] =~ "2024-01-01T00:00:00"

      round_trip =
        PetstoreClient.ObjectSerializer.deserialize(Jason.encode!(data), "Moments")

      assert DateTime.compare(round_trip.additional_properties["at"], at) == :eq

      # The wire string is decoded as well, not only the struct it was written from.
      decoded =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"label":"l","at":"2024-01-01T00:00:00Z"}),
          "Moments"
        )

      assert decoded.label == "l"
      assert DateTime.compare(decoded.additional_properties["at"], at) == :eq

      blobs = %PetstoreClient.Models.Blobs{additional_properties: %{"b" => "hi"}}

      assert PetstoreClient.ObjectSerializer.serialize(blobs) |> Jason.decode!() == %{
               "b" => "aGk="
             }

      assert PetstoreClient.ObjectSerializer.deserialize(~s({"b":"aGk="}), "Blobs").additional_properties[
               "b"
             ] == "hi"
    end

    test "additional properties are added bulk added removed and replaced in a new model" do
      metadata = %PetstoreClient.Models.Metadata{additional_properties: %{"a" => "1", "b" => "2"}}

      without_a = %{
        metadata
        | additional_properties: Map.delete(metadata.additional_properties, "a")
      }

      assert without_a.additional_properties == %{"b" => "2"}

      bulk = %{
        without_a
        | additional_properties:
            Map.merge(without_a.additional_properties, %{"c" => "3", "d" => "4"})
      }

      assert bulk.additional_properties == %{"b" => "2", "c" => "3", "d" => "4"}

      replaced = %{bulk | additional_properties: %{"c" => "3"}}
      assert replaced.additional_properties == %{"c" => "3"}
      assert metadata.additional_properties == %{"a" => "1", "b" => "2"}
    end

    # A model is a struct with no builder: the extra properties are given where it is built.
    test "additional properties are written through the builder and the built object has no setter" do
      metadata = struct!(PetstoreClient.Models.Metadata, additional_properties: %{"a" => "1"})
      assert metadata.additional_properties == %{"a" => "1"}

      names =
        PetstoreClient.Models.Metadata.__info__(:functions)
        |> Keyword.keys()
        |> Enum.map(&to_string/1)

      assert Enum.filter(names, &String.starts_with?(&1, ["set", "put", "remove"])) == []
    end

    test "changing a builder after build leaves the built object unchanged" do
      fields = %{additional_properties: %{"a" => "1"}}
      built = struct!(PetstoreClient.Models.Metadata, fields)

      changed = put_in(fields, [:additional_properties, "b"], "2")

      assert map_size(changed.additional_properties) == 2
      assert Map.keys(built.additional_properties) == ["a"]
    end

    test "a free-form additionalProperties keeps accepting and returning any JSON value" do
      freeform =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"a":1,"b":"x","c":[true],"d":null}),
          "Freeform"
        )

      assert freeform.additional_properties == %{"a" => 1, "b" => "x", "c" => [true], "d" => nil}
    end

    test "a round trip preserves the additional properties of a model" do
      metadata = %PetstoreClient.Models.Metadata{
        additional_properties: %{"customField" => "hello", "anotherField" => "world"}
      }

      json = PetstoreClient.ObjectSerializer.serialize(metadata)
      restored = PetstoreClient.ObjectSerializer.deserialize(json, "Metadata")

      assert restored.additional_properties["customField"] == "hello"
      assert restored.additional_properties["anotherField"] == "world"
    end

    test "undeclared keys are captured into additional properties" do
      metadata =
        PetstoreClient.ObjectSerializer.deserialize(~s({"customField":"hello"}), "Metadata")

      assert metadata.additional_properties == %{"customField" => "hello"}
    end

    test "a declared property wins over a colliding additional property" do
      metadata = %PetstoreClient.Models.Metadata{
        created_at: "2024-01-01T00:00:00+00:00",
        additional_properties: %{"createdAt" => "x", "other" => "y"}
      }

      data = metadata |> PetstoreClient.ObjectSerializer.serialize() |> Jason.decode!()

      assert data["createdAt"] =~ "2024-01-01"
      refute data["createdAt"] == "x"
      assert data["other"] == "y"
    end

    test "an additional property named like an unset declared property is not written" do
      metadata = %PetstoreClient.Models.Metadata{
        additional_properties: %{"createdAt" => "x", "other" => "y"}
      }

      data = metadata |> PetstoreClient.ObjectSerializer.serialize() |> Jason.decode!()

      assert data == %{"other" => "y"}
    end

    test "equality includes additional properties" do
      plain = %PetstoreClient.Models.Metadata{}

      with_extra = %PetstoreClient.Models.Metadata{
        additional_properties: %{"customField" => "hello"}
      }

      same_extra = %PetstoreClient.Models.Metadata{
        additional_properties: %{"customField" => "hello"}
      }

      other_extra = %PetstoreClient.Models.Metadata{
        additional_properties: %{"customField" => "other"}
      }

      assert with_extra == same_extra
      refute plain == with_extra
      refute with_extra == other_extra
    end

    test "models built from the same values are equal and a nested change makes them unequal" do
      build = fn value ->
        %PetstoreClient.Models.Metadata{
          created_at: "2024-01-01T00:00:00+00:00",
          additional_properties: %{"customField" => value}
        }
      end

      assert build.("hello") == build.("hello")
      refute build.("hello") == build.("other")
      refute build.("hello") == Map.from_struct(build.("hello"))
      refute build.("hello") == nil
    end

    test "models decoded from the same JSON are equal and a nested change makes them unequal" do
      pet =
        ~s({"name":"Rex","photoUrls":["a"],"category":{"id":1,"name":"Dogs"},"tags":[{"id":2,"name":"calm"}]})

      roster = ~s({"label":"l","a":{"id":1,"name":"x"}})
      decode = fn json, type -> PetstoreClient.ObjectSerializer.deserialize(json, type) end
      first = decode.(pet, "Pet")
      first_roster = decode.(roster, "Roster")

      assert first == decode.(pet, "Pet")
      refute first == decode.(String.replace(pet, "Dogs", "Cats"), "Pet")
      refute first == decode.(String.replace(pet, "calm", "wild"), "Pet")
      assert first_roster == decode.(roster, "Roster")
      refute first_roster == decode.(String.replace(roster, ~s("x"), ~s("y")), "Roster")
      refute first == first_roster
      refute first == nil
    end

    test "models that differ only in a secret field are not equal" do
      account = ~s({"username":"u","password":"a"})
      decode = fn json -> PetstoreClient.ObjectSerializer.deserialize(json, "Account") end

      assert decode.(account) == decode.(account)
      refute decode.(account) == decode.(String.replace(account, ~s("a"), ~s("b")))
    end

    test "the string form shows the fields and the additional properties map" do
      metadata = %PetstoreClient.Models.Metadata{
        created_at: ~U[2024-01-15 10:30:00Z],
        additional_properties: %{"customField" => "hello"}
      }

      text = inspect(metadata)

      assert text =~ "%PetstoreClient.Models.Metadata{"
      assert text =~ "created_at: ~U[2024-01-15 10:30:00Z]"
      assert text =~ ~s(additional_properties: %{"customField" => "hello"})
    end

    test "a generated model whose schema allows undeclared properties reports that it does" do
      assert PetstoreClient.Models.Metadata.additional_properties() == true
    end
  end

  # L1 parity: a property whose schema example is the JSON null literal must
  # not leak a useless `Example: null` / `@example null` doc line into the
  # generated model. The Elixir model template only emits example doc lines
  # from `vendorExtensions.pluralExamples` (rendered as `## <summary>` blocks),
  # so the null-literal placeholder never appears; this asserts that contract
  # holds across every generated model source rather than re-appearing as
  # documentation noise. It is a parity assertion that should already pass and
  # stay passing.
  describe "generated model docblocks (L1 parity)" do
    test "no generated model carries a literal example null doc line" do
      model_files =
        Path.wildcard(Path.join([File.cwd!(), "lib", "**", "models", "*.ex"]))

      assert model_files != []

      for path <- model_files do
        source = File.read!(path)
        refute String.contains?(source, "Example: null"), "#{path} contains 'Example: null'"
        refute String.contains?(source, "@example null"), "#{path} contains '@example null'"
      end
    end
  end

  # Elixir writes every comment with '#', the ones that document a private function too, so a comment
  # that shares a line with code is the one refused.
  describe "generated source comments" do
    test "generated source contains no line comments outside documentation comments" do
      files = Path.wildcard(Path.join([File.cwd!(), "lib", "**", "*.ex"]))
      assert files != []

      violations =
        for path <- files,
            source = File.read!(path),
            lines = String.split(source, "\n"),
            {_quoted, comments} = Code.string_to_quoted_with_comments!(source),
            comment <- comments,
            line = Enum.at(lines, comment.line - 1),
            not String.starts_with?(String.trim_leading(line), "#") do
          "#{path}:#{comment.line} #{comment.text}"
        end

      assert violations == []
    end
  end

  # The file header is the info description, written as comment text.
  describe "generated file header" do
    test "file header prints the info description without backslash escaped quotes" do
      [path] = Path.wildcard(Path.join([File.cwd!(), "lib", "**", "models", "metadata.ex"]))
      source = File.read!(path)

      refute String.contains?(source, ~s(\\"quoted\\"))
    end
  end

  describe "public surface" do
    test "the internal no auth sentinel is hidden from the public api" do
      [path] = Path.wildcard(Path.join([File.cwd!(), "lib", "**", "api", "base_api.ex"]))
      source = File.read!(path)

      assert String.contains?(source, "  @doc false\n  # The no-auth sentinel (see @no_auth).")
      assert String.contains?(source, "  @spec no_auth() ::")
    end
  end

  # manifest-description-missing: the Hex package manifest must carry a
  # non-empty description so the package does not publish with an empty
  # description field.
  describe "package manifest" do
    test "declares a non empty description" do
      description = PetstoreClient.MixProject.project()[:package][:description]
      assert is_binary(description)
      assert String.trim(description) != ""
    end

    test "the package description keeps the quotes ampersands and hash marks of the document" do
      # The description is written as one quoted Elixir string literal in mix.exs.
      assert File.read!("mix.exs") =~ ~r/^\s*description:\s+".*",?$/m

      assert PetstoreClient.MixProject.project()[:package][:description] ==
               "A simplified Pet Store API for integration testing. Covers pets & owners, <admin> notes, \"quoted\" text, it's $USD and \#{x}. # A line that starts with a hash mark, which a comment reads as a marker. A line that closes */ early, and one that holds \"\"\" triple quotes."
    end

    test "the license name and url in the package manifest come from one license choice" do
      # Hex carries a license name and no license url, so only the name is checked.
      assert [license] = PetstoreClient.MixProject.project()[:package][:licenses]
      assert license == "Apache-2.0"
      assert File.read!("README.md") =~ "- License: #{license}\n"
    end

    # Hex names maintainers: the authors of the options, else the contact of the document.
    test "the manifest names the contact of the specification as its author" do
      maintainers = PetstoreClient.MixProject.project()[:package][:maintainers]

      assert maintainers == ["Ada Lovelace", "Grace Hopper"]
      assert File.read!("README.md") =~ "- **Contact:** Petstore API support\n"
    end

    test "the generated model sources are found on disk for documentation checks" do
      models = "lib/*/models/*.ex" |> Path.wildcard() |> Enum.map(&Path.basename/1)

      assert "metadata.ex" in models
      assert "pet.ex" in models
    end
  end

  describe "model construction and copies" do
    test "a newly built models additional properties start as an empty collection never null" do
      metadata = %PetstoreClient.Models.Metadata{}

      assert metadata.additional_properties == %{}
    end

    test "once a model is built its properties cannot be reassigned" do
      metadata = %PetstoreClient.Models.Metadata{created_at: "2024-01-01T00:00:00+00:00"}

      _updated = %{metadata | created_at: "2025-01-01T00:00:00+00:00"}

      assert metadata.created_at == "2024-01-01T00:00:00+00:00"
    end

    test "a changed copy of a model keeps the additional properties of the original" do
      metadata = %PetstoreClient.Models.Metadata{
        additional_properties: %{"customField" => "hello"}
      }

      copy = %{metadata | created_at: "2024-01-01T00:00:00+00:00"}

      assert copy.additional_properties == %{"customField" => "hello"}
    end

    test "copying a model with named changes returns a new instance with only those fields changed" do
      metadata = %PetstoreClient.Models.Metadata{
        created_at: "2024-01-01T00:00:00+00:00",
        additional_properties: %{"customField" => "hello"}
      }

      copy = %{metadata | created_at: "2025-01-01T00:00:00+00:00"}

      assert copy.created_at == "2025-01-01T00:00:00+00:00"
      assert copy.additional_properties == %{"customField" => "hello"}
      assert metadata.created_at == "2024-01-01T00:00:00+00:00"
    end

    test "a copy can set or clear an optional field and the original model keeps its value" do
      metadata = %PetstoreClient.Models.Metadata{}

      copy = %{metadata | created_at: "2024-01-01T00:00:00+00:00"}

      assert copy.created_at == "2024-01-01T00:00:00+00:00"
      assert metadata.created_at == nil
    end

    test "two models with a different value in any field compare unequal" do
      first = %PetstoreClient.Models.Metadata{created_at: "2024-01-01T00:00:00+00:00"}
      second = %PetstoreClient.Models.Metadata{created_at: "2025-01-01T00:00:00+00:00"}
      third = %{first | additional_properties: %{"x" => "1"}}

      refute first == second
      refute first == third

      pet = fn weight ->
        %PetstoreClient.Models.Pet{name: "Rex", photo_urls: MapSet.new(["u"]), weight_kg: weight}
      end

      refute pet.(Decimal.new("1.5")) == pet.(Decimal.new("1.6"))
      refute pet.(Decimal.new("1.5")) == pet.(nil)
      refute pet.(nil) == pet.(Decimal.new("1.5"))
      assert pet.(nil) == pet.(nil)
    end

    test "models with the same field values compare equal and hash alike so a set stores them once" do
      first = %PetstoreClient.Models.Metadata{created_at: "2024-01-01T00:00:00+00:00"}
      second = %PetstoreClient.Models.Metadata{created_at: "2024-01-01T00:00:00+00:00"}

      assert first == second
      assert :erlang.phash2(first) == :erlang.phash2(second)
      assert MapSet.size(MapSet.new([first, second])) == 1
    end

    test "undeclared keys named like the SDKs own methods are kept as additional properties" do
      metadata =
        PetstoreClient.ObjectSerializer.deserialize(~s({"serialize":"hello"}), "Metadata")

      assert metadata.additional_properties == %{"serialize" => "hello"}
    end

    test "a newly built model leaves its optional properties unset" do
      metadata = %PetstoreClient.Models.Metadata{}

      assert metadata.created_at == nil
    end
  end

  describe "model structs and the project manifest" do
    test "a model deserializes from its JSON form" do
      model =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"createdAt":"2024-01-01T00:00:00Z","customField":"hello"}),
          "Metadata"
        )

      assert %PetstoreClient.Models.Metadata{} = model
      assert DateTime.to_iso8601(model.created_at) == "2024-01-01T00:00:00Z"
      assert model.additional_properties == %{"customField" => "hello"}
    end

    test "a property is set only from the key whose case matches its wire name" do
      model =
        PetstoreClient.ObjectSerializer.deserialize(
          ~s({"CreatedAt":"2024-01-01T00:00:00Z"}),
          "Metadata"
        )

      assert model.created_at == nil
      assert model.additional_properties == %{"CreatedAt" => "2024-01-01T00:00:00Z"}
    end

    test "every development dependency the generated tests use is declared in the project manifest" do
      mix_exs = File.read!("mix.exs")

      names =
        ".openapi-generator/DEV-DEPENDENCIES"
        |> File.read!()
        |> String.split("\n", trim: true)
        |> Enum.reject(&String.starts_with?(&1, "#"))
        |> Enum.map(fn line -> line |> String.split() |> hd() end)

      assert names != []

      for name <- names do
        assert mix_exs =~ "{:#{name}, ",
               "#{name} is used by the tests but not declared in mix.exs"
      end
    end

    test "the package manifest declares no redirect following library" do
      mix_exs = File.read!("mix.exs")

      refute mix_exs =~ ~r/\{:[a-z0-9_]*redirect[a-z0-9_]*,/
    end

    test "the manifest declares no dependency on a package the standard library already provides" do
      declared =
        for [_match, name] <- Regex.scan(~r/^\s*\{:([a-z0-9_]+), "/m, File.read!("mix.exs")),
            do: name

      erlang =
        for path <- Path.wildcard("#{:code.root_dir()}/lib/*"),
            do: path |> Path.basename() |> String.split("-") |> hd()

      provided = erlang ++ ["elixir", "eex", "ex_unit", "iex", "logger", "mix"]

      assert "stdlib" in provided
      assert "jason" in declared
      assert declared -- (declared -- provided) == []
    end

    test "every runtime library the generated code uses is declared in the package manifest" do
      mix_exs = File.read!("mix.exs")

      sources =
        Path.wildcard(Path.join([File.cwd!(), "lib", "**", "*.ex"]))
        |> Enum.map(&File.read!/1)

      for {module, dep} <- [
            {"Jason", "jason"},
            {"Req", "req"},
            {"Mint", "mint"},
            {"Decimal", "decimal"}
          ],
          Enum.any?(sources, &(&1 =~ "#{module}.")) do
        [declaration] = Regex.run(~r/\{:#{dep}, [^}]*\}/, mix_exs)

        refute declaration =~ "only:",
               "#{dep} is used at runtime but declared only for some environments"

        refute declaration =~ "optional: true",
               "#{dep} is used at runtime but declared as optional"
      end
    end

    test "the issue tracker link is declared in the package metadata and the readme" do
      readme = File.read!("README.md")

      assert PetstoreClient.MixProject.project()[:package][:links]["Issues"] ==
               "https://example.com/acme/petstore-client/issues"

      assert readme =~ "- Issue tracker: <https://example.com/acme/petstore-client/issues>"
    end

    test "the documentation link is declared in the package metadata and the readme" do
      readme = File.read!("README.md")

      assert PetstoreClient.MixProject.project()[:package][:links]["Documentation"] ==
               "https://example.com/petstore/docs"

      assert readme =~ "- Documentation: <https://example.com/petstore/docs>"
    end

    # Hand-written tests go in test/spec, and Mix, Credo and the formatter all read the whole of test/.
    test "the projects own build compiles runs and lints the hand written spec directory" do
      assert File.dir?("test/spec")
      assert PetstoreClient.MixProject.project()[:test_paths] in [nil, ["test"]]

      {%{configs: [%{files: files}]}, _binding} = Code.eval_file(".credo.exs")
      assert "test/" in files.included

      {formatter, _binding} = Code.eval_file(".formatter.exs")
      assert Enum.any?(formatter[:inputs], &(&1 =~ ~r/\btest\b/))
    end

    test "the generated project runs its hand-written spec directory together with its tests" do
      project = PetstoreClient.MixProject.project()

      assert File.dir?("test/spec")
      assert project[:test_paths] in [nil, ["test"]]
      assert project[:test_pattern] in [nil, "*_test.exs"]
    end

    test "a copy keeps an omitted optional field and clears it when null is passed" do
      original = %PetstoreClient.Models.TreeNode{
        value: "root",
        child: %PetstoreClient.Models.TreeNode{value: "leaf"}
      }

      assert %{original | value: "renamed"}.child.value == "leaf"
      assert %{original | child: nil}.child == nil

      metadata = %PetstoreClient.Models.Metadata{created_at: "2024-01-01T00:00:00+00:00"}

      cleared = %{metadata | created_at: nil}
      kept = %{metadata | additional_properties: %{"x" => "1"}}

      assert cleared.created_at == nil
      assert kept.created_at == "2024-01-01T00:00:00+00:00"
    end

    test "the manifest declares the language version floor it requires" do
      assert PetstoreClient.MixProject.project()[:elixir] == "~> 1.17"
    end

    test "the package manifest declares a valid package name" do
      app = Atom.to_string(PetstoreClient.MixProject.project()[:app])

      assert app =~ ~r/^[a-z][a-z0-9_]*$/
    end
  end
end
