defmodule PetstoreClient.ServerConfigurationTest do
  use ExUnit.Case, async: true

  alias PetstoreClient.ServerConfiguration
  alias PetstoreClient.ServerVariable

  test "a server without a description is allowed" do
    assert %ServerConfiguration{url_template: "https://api.example.com"}.description == nil
  end

  describe "url/2" do
    @tag bhv: "servers011"
    test "template without variables is returned unchanged" do
      config = %ServerConfiguration{url_template: "https://api.example.com/v1"}

      assert ServerConfiguration.url(config) == "https://api.example.com/v1"
    end

    @tag bhv: "servers010"
    test "substitutes variables with their default values" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com/v{version}",
        variables: %{
          "env" => %ServerVariable{default_value: "prod"},
          "version" => %ServerVariable{default_value: "2"}
        }
      }

      assert ServerConfiguration.url(config) == "https://prod.api.example.com/v2"
    end

    test "a templated server url resolves from the default of each variable when no overrides are given" do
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

      assert PetstoreClient.ServerConfiguration.url(server) == "https://api.example.com/api/v3"

      # Every variable has a default, because one without it cannot be built.
      assert_raise ArgumentError, fn ->
        struct!(PetstoreClient.ServerVariable, description: "missing default")
      end
    end

    test "a null set of server variable overrides is refused when the URL is built" do
      server = %PetstoreClient.ServerConfiguration{
        url_template: "https://{env}.example.com",
        variables: %{
          "env" => %PetstoreClient.ServerVariable{
            default_value: "prod",
            enum_values: ["prod", "staging"]
          }
        }
      }

      assert_raise BadMapError, fn -> PetstoreClient.ServerConfiguration.url(server, nil) end
    end

    @tag bhv: "servers003"
    test "accepts an override value that is in the variable enum" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{
          "env" => %ServerVariable{
            default_value: "prod",
            enum_values: ["prod", "staging"]
          }
        }
      }

      assert ServerConfiguration.url(config, %{"env" => "staging"}) ==
               "https://staging.api.example.com"
    end

    @tag bhv: "servers019"
    test "enum does not contain a value outside the allowed set" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{
          "env" => %ServerVariable{default_value: "prod", enum_values: ["prod", "staging"]}
        }
      }

      for allowed <- ["prod", "staging"] do
        assert ServerConfiguration.url(config, %{"env" => allowed}) ==
                 "https://#{allowed}.api.example.com"
      end

      assert_raise ArgumentError, fn ->
        ServerConfiguration.url(config, %{"env" => "dev"})
      end
    end

    @tag bhv: "servers008"
    test "rejects override value outside the variable enum" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{
          "env" => %ServerVariable{
            default_value: "prod",
            enum_values: ["prod", "staging"]
          }
        }
      }

      assert_raise ArgumentError, fn ->
        ServerConfiguration.url(config, %{"env" => "dev"})
      end
    end

    @tag bhv: "misc260"
    test "passing null for an enum variable is rejected with an error instead of being substituted" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{
          "env" => %ServerVariable{default_value: "prod", enum_values: ["prod", "staging"]}
        }
      }

      assert_raise ArgumentError, fn -> ServerConfiguration.url(config, %{"env" => nil}) end
    end

    @tag bhv: "servers501"
    test "a server keeps the name it was built with and a server built without a name has none" do
      named = %ServerConfiguration{url_template: "https://api.example.com", name: "primary"}
      unnamed = %ServerConfiguration{url_template: "https://api.example.com"}

      assert named.name == "primary"
      assert unnamed.name == nil
    end

    @tag bhv: "servers502"
    test "looking up a server by a name that no server has fails listing the known names" do
      assert_raise ArgumentError,
                   "Unknown server name 'missing'. Known names: []",
                   fn -> PetstoreClient.Servers.by_name("missing") end
    end

    @tag bhv: "servers005"
    test "does not expand a placeholder that a substituted value introduces" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com/{version}",
        variables: %{
          "env" => %ServerVariable{default_value: "prod"},
          "version" => %ServerVariable{default_value: "v2"}
        }
      }

      assert ServerConfiguration.url(config, %{"env" => "{version}"}) ==
               "https://{version}.api.example.com/v2"
    end

    @tag bhv: "servers023"
    test "a server variable value containing replacement patterns is substituted literally" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{"env" => %ServerVariable{default_value: "a\\1b$&"}}
      }

      assert ServerConfiguration.url(config) == "https://a\\1b$&.api.example.com"
    end

    @tag bhv: "misc261"
    test "a value containing backslash sequences is inserted into the URL exactly as given" do
      value = "a\\n\\1\\\\b"

      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{"env" => %ServerVariable{default_value: "prod"}}
      }

      assert ServerConfiguration.url(config, %{"env" => value}) ==
               "https://#{value}.api.example.com"
    end

    @tag bhv: "servers007"
    test "leaves an unknown placeholder in the template untouched" do
      config = %ServerConfiguration{url_template: "https://{unknown}.example.com"}

      assert ServerConfiguration.url(config) == "https://{unknown}.example.com"
    end

    @tag bhv: "servers004"
    test "default value outside the enum is rejected" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{
          "env" => %ServerVariable{default_value: "dev", enum_values: ["prod", "staging"]}
        }
      }

      assert_raise ArgumentError,
                   ~s(Invalid value 'dev' for server variable 'env'. Allowed values: [prod, staging]),
                   fn -> ServerConfiguration.url(config) end
    end

    @tag bhv: "servers014"
    test "variable without an enum accepts any override" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{"env" => %ServerVariable{default_value: "prod"}}
      }

      assert ServerConfiguration.url(config, %{"env" => "anything-goes"}) ==
               "https://anything-goes.api.example.com"
    end

    @tag bhv: "misc258"
    test "when no override is supplied for a variable its default value is used in the URL" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{
          "env" => %ServerVariable{default_value: "staging", enum_values: ["prod", "staging"]}
        }
      }

      assert ServerConfiguration.url(config) == "https://staging.api.example.com"
    end

    @tag bhv: "servers001"
    test "a partial override keeps the other variables defaults" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com/v{version}",
        variables: %{
          "env" => %ServerVariable{default_value: "prod"},
          "version" => %ServerVariable{default_value: "2"}
        }
      }

      assert ServerConfiguration.url(config, %{"version" => "3"}) ==
               "https://prod.api.example.com/v3"
    end

    @tag bhv: "servers002"
    test "a variable repeated in the template is replaced everywhere" do
      config = %ServerConfiguration{
        url_template: "https://{region}.example.com/{region}/v1",
        variables: %{"region" => %ServerVariable{default_value: "eu"}}
      }

      assert ServerConfiguration.url(config) == "https://eu.example.com/eu/v1"
    end

    @tag bhv: "misc297"
    test "server URL template variables are replaced with the supplied values when the URL is built" do
      config = %ServerConfiguration{
        url_template: "https://{env}.{region}.example.com/v{version}",
        variables: %{
          "env" => %ServerVariable{default_value: "prod"},
          "region" => %ServerVariable{default_value: "eu"},
          "version" => %ServerVariable{default_value: "1"}
        }
      }

      assert ServerConfiguration.url(config, %{
               "env" => "staging",
               "region" => "us",
               "version" => "2"
             }) ==
               "https://staging.us.example.com/v2"
    end
  end

  describe "copies and the generated server list" do
    @tag bhv: "servers025"
    test "changing the variables map a server configuration was built from does not change it" do
      variables = %{"env" => %ServerVariable{default_value: "prod"}}

      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: variables
      }

      _changed = Map.put(variables, "env", %ServerVariable{default_value: "dev"})

      assert ServerConfiguration.url(config) == "https://prod.api.example.com"
    end

    @tag bhv: "servers026"
    test "changing the allowed values a server variable was built from does not change them" do
      enum_values = ["prod", "staging"]
      variable = %ServerVariable{default_value: "prod", enum_values: enum_values}

      _changed = List.delete(enum_values, "staging")

      assert variable.enum_values == ["prod", "staging"]
    end

    @tag bhv: "servers028"
    test "the generated server list and its variables cannot be changed after creation" do
      servers = PetstoreClient.Servers.all()

      assert Enum.all?(servers, &match?(%ServerConfiguration{}, &1))
      assert PetstoreClient.Servers.all() == servers
    end
  end

  describe "misc parity five" do
    @tag bhv: "misc154"
    test "editing the variables map from a server configuration does not change the configuration" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com",
        variables: %{"env" => %ServerVariable{default_value: "prod"}}
      }

      edited = Map.put(config.variables, "env", %ServerVariable{default_value: "dev"})
      assert edited["env"].default_value == "dev"
      assert config.variables["env"].default_value == "prod"
    end

    @tag bhv: "misc157"
    test "a server built with explicit variable values resolves those values into its URL" do
      config = %ServerConfiguration{
        url_template: "https://{env}.api.example.com/v{version}",
        variables: %{
          "env" => %ServerVariable{default_value: "prod"},
          "version" => %ServerVariable{default_value: "2"}
        }
      }

      assert ServerConfiguration.url(config, %{"env" => "dev", "version" => "3"}) ==
               "https://dev.api.example.com/v3"
    end

    @tag bhv: "misc158"
    test "a server built with a fixed URL reports exactly that URL unchanged" do
      config = %ServerConfiguration{url_template: "https://api.example.com/v1"}

      assert ServerConfiguration.url(config) == "https://api.example.com/v1"
    end
  end

  @tag bhv: "merged219"
  test "a variable default value drives the substituted server url" do
    config = %ServerConfiguration{
      url_template: "https://{region}.example.com/{basePath}",
      variables: %{
        "region" => %ServerVariable{default_value: "eu-west"},
        "basePath" => %ServerVariable{default_value: "v7"}
      }
    }

    assert ServerConfiguration.url(config) == "https://eu-west.example.com/v7"

    assert PetstoreClient.Configuration.from_server(config).base_url ==
             "https://eu-west.example.com/v7"
  end

  describe "generated server list" do
    test "the generated server list cannot be changed after creation" do
      servers = PetstoreClient.Servers.all()
      assert [_first | _rest] = servers

      # A caller only ever changes its own copy of the list.
      assert List.delete_at(servers, 0) != servers
      assert PetstoreClient.Servers.all() == servers
    end
  end
end
