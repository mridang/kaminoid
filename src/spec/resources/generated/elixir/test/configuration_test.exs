defmodule PetstoreClient.ConfigurationTest do
  use ExUnit.Case, async: true

  test "a configuration built with no settings has the documented defaults" do
    config = PetstoreClient.Configuration.new()

    assert config.base_url == "/api/v3"
    assert config.default_headers == %{}
  end

  test "the base URL that is set is read back" do
    config = PetstoreClient.Configuration.new(base_url: "https://custom.example.com")
    assert config.base_url == "https://custom.example.com"
  end

  # Elixir has no builder object: `new/1` takes the options and the struct it returns is updated in place of one.
  test "builder returns configuration builder instance" do
    assert is_struct(PetstoreClient.Configuration.new(), PetstoreClient.Configuration)
  end

  # Elixir data is immutable, so each step returns a configuration that the next one takes.
  test "every builder setter returns the same builder so calls chain" do
    first = PetstoreClient.Configuration.new()
    second = %{first | base_url: "https://example.com"}
    third = %{second | default_headers: %{"X-Key" => "value"}}
    last = %{third | default_query_params: %{"tenant" => "one"}}

    assert last ==
             PetstoreClient.Configuration.new(
               base_url: "https://example.com",
               default_headers: %{"X-Key" => "value"},
               default_query_params: %{"tenant" => "one"}
             )

    assert first == PetstoreClient.Configuration.new()
  end

  # There is no setter for one header, so a header is added to the map the configuration holds.
  test "builder accumulates headers" do
    first = PetstoreClient.Configuration.new(default_headers: %{"X-First" => "one"})
    second = Map.update!(first, :default_headers, &Map.put(&1, "X-Second", "two"))
    config = Map.update!(second, :default_headers, &Map.merge(&1, %{"X-Third" => "three"}))

    assert config.default_headers == %{
             "X-First" => "one",
             "X-Second" => "two",
             "X-Third" => "three"
           }

    assert first.default_headers == %{"X-First" => "one"}
  end

  test "builder sets single default header" do
    config =
      PetstoreClient.Configuration.new(default_headers: %{"Authorization" => "Bearer token123"})

    assert config.default_headers == %{"Authorization" => "Bearer token123"}
  end

  test "the builder carries every field that is set onto the built object" do
    config =
      PetstoreClient.Configuration.new(
        base_url: "https://api.example.com",
        default_headers: %{
          "Authorization" => "Bearer token",
          "X-Custom" => "value"
        }
      )

    assert config.base_url == "https://api.example.com"
    assert config.default_headers["Authorization"] == "Bearer token"
    assert config.default_headers["X-Custom"] == "value"
  end

  test "builder sets multiple default headers" do
    config =
      PetstoreClient.Configuration.new(
        default_headers: %{
          "Authorization" => "Bearer token123",
          "X-Custom" => "value"
        }
      )

    assert map_size(config.default_headers) == 2
    assert config.default_headers["Authorization"] == "Bearer token123"
    assert config.default_headers["X-Custom"] == "value"
  end

  test "two objects built from one builder are separate instances" do
    config1 = PetstoreClient.Configuration.new(base_url: "https://example.com")
    config2 = PetstoreClient.Configuration.new(base_url: "https://example.com")

    assert config1.base_url == config2.base_url

    changed = %{config1 | base_url: "https://changed.example.com"}
    assert config2.base_url == "https://example.com"
    assert changed.base_url == "https://changed.example.com"
    refute changed == config2
  end

  test "a default constructed or built configuration uses the base URL from the spec" do
    assert PetstoreClient.Configuration.new().base_url == "/api/v3"

    built = PetstoreClient.Configuration.new(default_headers: %{"X-Trace" => "1"})
    assert built.base_url == "/api/v3"
  end

  test "the text form of a configuration masks a default query parameter whose name is sensitive" do
    defaults = %{"tenant" => "shown-value", "api_key" => "hidden-value"}

    for given <- [defaults, Map.to_list(defaults)] do
      text = inspect(PetstoreClient.Configuration.new(default_query_params: given))
      assert text =~ "shown-value"
      refute text =~ "hidden-value"
    end
  end

  test "the default configuration and builder both use the base URL declared in the specification" do
    assert PetstoreClient.Configuration.default_configuration().base_url == "/api/v3"
    assert PetstoreClient.Configuration.new().base_url == "/api/v3"
  end

  test "the default configuration factory returns the spec base URL" do
    config = PetstoreClient.Configuration.default_configuration()

    assert config.base_url == "/api/v3"
    assert config.default_headers == %{}
  end

  test "a configuration builder chain sets the base URL and default headers in one configuration" do
    config =
      PetstoreClient.Configuration.new(
        base_url: "https://custom.example.com",
        default_headers: %{"X-One" => "1", "X-Two" => "2"}
      )

    assert config.base_url == "https://custom.example.com"
    assert config.default_headers == %{"X-One" => "1", "X-Two" => "2"}
  end

  test "a templated server url resolves from each variables default when no overrides are given" do
    server = %PetstoreClient.ServerConfiguration{
      url_template: "https://{env}.example.com/{version}",
      variables: %{
        "env" => %PetstoreClient.ServerVariable{default_value: "api"},
        "version" => %PetstoreClient.ServerVariable{default_value: "v3"}
      }
    }

    assert PetstoreClient.Configuration.from_server(server).base_url ==
             "https://api.example.com/v3"

    nested = %PetstoreClient.ServerConfiguration{
      url_template: "https://{env}.example.com/api/{version}",
      variables: %{
        "env" => %PetstoreClient.ServerVariable{
          default_value: "api",
          enum_values: ["api", "staging"]
        },
        "version" => %PetstoreClient.ServerVariable{
          default_value: "v3",
          enum_values: ["v2", "v3"]
        }
      }
    }

    assert PetstoreClient.ServerConfiguration.url(nested) == "https://api.example.com/api/v3"

    # Every variable has a default, because one without it cannot be built.
    assert_raise ArgumentError, fn ->
      struct!(PetstoreClient.ServerVariable, description: "missing default")
    end
  end

  test "mutating the returned default headers does not change the configuration" do
    config = PetstoreClient.Configuration.new(default_headers: %{"X-One" => "1"})
    _changed = Map.put(config.default_headers, "X-Two", "2")

    assert config.default_headers == %{"X-One" => "1"}
  end

  test "changing the headers returned from a configuration does not change the headers it holds" do
    config = PetstoreClient.Configuration.new(default_headers: %{"X-One" => "1"})
    _changed = Map.put(config.default_headers, "X-Two", "2")

    assert config.default_headers == %{"X-One" => "1"}
  end

  test "no process wide default configuration exists so each lookup returns a fresh configuration" do
    Code.ensure_loaded!(PetstoreClient.Configuration)

    for name <- [:set_default, :put_default, :set_default_base_url, :set_default_headers] do
      refute function_exported?(PetstoreClient.Configuration, name, 1)
    end

    refute Enum.any?(PetstoreClient.Configuration.__info__(:functions), fn {name, _arity} ->
             String.starts_with?(Atom.to_string(name), "set")
           end)

    PetstoreClient.Configuration.new(base_url: "https://elsewhere.example.com")
    assert PetstoreClient.Configuration.default_configuration().base_url == "/api/v3"
  end

  test "builder server resolves url" do
    server = %PetstoreClient.ServerConfiguration{
      url_template: "https://{env}.example.com/api/{version}",
      description: "Test server",
      variables: %{
        "env" => %PetstoreClient.ServerVariable{
          default_value: "api",
          enum_values: ["api", "staging"]
        },
        "version" => %PetstoreClient.ServerVariable{
          default_value: "v3",
          enum_values: ["v2", "v3"]
        }
      }
    }

    config = PetstoreClient.Configuration.from_server(server)
    assert config.base_url == "https://api.example.com/api/v3"
  end

  test "builder server with variable overrides" do
    server = %PetstoreClient.ServerConfiguration{
      url_template: "https://{env}.example.com/api/{version}",
      variables: %{
        "env" => %PetstoreClient.ServerVariable{
          default_value: "api",
          enum_values: ["api", "staging"]
        },
        "version" => %PetstoreClient.ServerVariable{
          default_value: "v3",
          enum_values: ["v2", "v3"]
        }
      }
    }

    config =
      PetstoreClient.Configuration.from_server(server, %{"env" => "staging", "version" => "v2"})

    assert config.base_url == "https://staging.example.com/api/v2"
  end

  test "a base URL set on the builder takes precedence over a chosen server" do
    server = %PetstoreClient.ServerConfiguration{
      url_template: "https://api.example.com"
    }

    config =
      PetstoreClient.Configuration.from_server(server)
      |> Map.put(:base_url, "https://override.example.com")

    assert config.base_url == "https://override.example.com"
  end

  test "default configuration is stateless" do
    config = PetstoreClient.Configuration.default_configuration()
    assert %PetstoreClient.Configuration{} = config
    assert config.base_url == "/api/v3"
  end

  test "inspect masks sensitive default headers" do
    config =
      PetstoreClient.Configuration.new(
        default_headers: %{"Authorization" => "Bearer abc123", "Accept" => "application/json"}
      )

    shown = inspect(config)
    refute shown =~ "abc123"
    assert shown =~ ~s("Authorization" => "***")
    assert shown =~ "application/json"
    assert config.default_headers["Authorization"] == "Bearer abc123"
  end

  defmodule SomeHook do
    @behaviour PetstoreClient.CallHook

    @impl true
    def start(_info, headers), do: {headers, nil}

    @impl true
    def start(_info, headers, _opts), do: {headers, nil}

    @impl true
    def finish(_state, _outcome), do: :ok
  end

  test "a configuration has no call hook until one is set" do
    assert PetstoreClient.Configuration.new().call_hook == nil

    config = PetstoreClient.Configuration.new(call_hook: {SomeHook, %{password: "hunter2"}})

    assert config.call_hook == {SomeHook, %{password: "hunter2"}}
  end

  test "the builder stores the call hook on the configuration it builds" do
    hook = {SomeHook, %{}}

    assert PetstoreClient.Configuration.new(call_hook: hook).call_hook == hook
  end

  test "the configuration builder refuses a call hook that cannot start a call" do
    for hook <- [%{}, "hook", {"hook", []}, __MODULE__, __MODULE__.Unknown] do
      assert_raise ArgumentError, "call_hook must define start/2", fn ->
        PetstoreClient.Configuration.new(call_hook: hook)
      end
    end

    assert_raise ArgumentError, "call_hook must define start/3", fn ->
      PetstoreClient.Configuration.new(call_hook: {__MODULE__, []})
    end
  end

  test "the string form of a configuration does not print the call hook" do
    shown =
      inspect(PetstoreClient.Configuration.new(call_hook: {SomeHook, %{password: "hunter2"}}))

    refute shown =~ "hunter2"
    refute shown =~ "SomeHook"
    assert shown =~ "call_hook: :set"
  end

  test "a configuration built through the builder returns the base URL set on the builder" do
    config = PetstoreClient.Configuration.new(base_url: "https://builder.example.com")

    assert config.base_url == "https://builder.example.com"
  end

  test "the last base url set on the builder wins" do
    config =
      PetstoreClient.Configuration.new(base_url: "https://first.example.com")
      |> Map.put(:base_url, "https://last.example.com")

    assert config.base_url == "https://last.example.com"
  end

  test "passing null to the builder clears the call hook" do
    hooked = PetstoreClient.Configuration.new(call_hook: {SomeHook, %{password: "hunter2"}})
    assert hooked.call_hook == {SomeHook, %{password: "hunter2"}}

    config = Map.put(hooked, :call_hook, nil)

    assert config.call_hook == nil
  end

  describe "misc parity four" do
    test "the configurations debug text shows the base URL and the non sensitive default headers" do
      config =
        PetstoreClient.Configuration.new(
          base_url: "https://api.example.com",
          default_headers: %{"Accept" => "text/plain"}
        )

      text = inspect(config)
      assert text =~ "https://api.example.com"
      assert text =~ "text/plain"
    end
  end
end
