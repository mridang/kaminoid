defmodule PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticatorTest do
  use ExUnit.Case, async: true

  defmodule FakeApiClient do
    defstruct [:agent]

    def new(responses) do
      {:ok, agent} =
        Agent.start_link(fn ->
          %{responses: responses, last_url: nil, last_body: nil, last_method: nil, get_count: 0}
        end)

      %__MODULE__{agent: agent}
    end

    # A queued exception is raised instead of answered, to simulate a
    # transport failure.
    def send_request(%__MODULE__{agent: agent}, method, url, _headers, body) do
      response =
        Agent.get_and_update(agent, fn state ->
          [response | rest] = state.responses
          get_count = if method == :get, do: state.get_count + 1, else: state.get_count

          new_state = %{
            state
            | responses: rest,
              last_url: url,
              last_body: body,
              last_method: method,
              get_count: get_count
          }

          {response, new_state}
        end)

      if is_exception(response), do: raise(response), else: response
    end

    def last_url(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_url)
    def last_body(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_body)
    def last_method(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_method)
    def get_count(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.get_count)

    # Queue one more response after the ones given to new/1.
    def push(%__MODULE__{agent: agent}, response) do
      Agent.update(agent, fn state -> %{state | responses: state.responses ++ [response]} end)
    end
  end

  # Records the options a discovery request is sent with, and answers with a valid document.
  defmodule DiscoveryOptionsApiClient do
    defstruct []

    def send_request(%__MODULE__{}, :get, _url, _headers, nil, opts) do
      send(self(), {:discovery_opts, opts})

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }
    end
  end

  # Answers the first discovery request with a 503 that asks for no wait and the second with a valid
  # document, and counts the requests it had.
  defmodule RetryingApiClient do
    defstruct [:agent, :transport_options]

    def send_request(%__MODULE__{agent: agent}, :get, _url, _headers, nil, _opts) do
      count = Agent.get_and_update(agent, fn count -> {count + 1, count + 1} end)

      if count == 1 do
        %PetstoreClient.ApiHttpResponse{
          status_code: 503,
          headers: %{"retry-after" => "0"},
          body: ""
        }
      else
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          body:
            Jason.encode!(%{
              "issuer" => "https://auth.example.com",
              "authorization_endpoint" => "https://auth.example.com/authorize",
              "token_endpoint" => "https://auth.example.com/token"
            })
        }
      end
    end
  end

  # Answers discovery at once, and holds the code exchange until the test lets it end.
  defmodule HeldExchangeApiClient do
    defstruct [:gets, :test]

    def send_request(%__MODULE__{gets: gets}, :get, _url, _headers, _body) do
      Agent.update(gets, &(&1 + 1))

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }
    end

    def send_request(%__MODULE__{test: test}, :post, _url, _headers, _body) do
      send(test, {:exchange_sent, self()})

      receive do
        :answer -> %PetstoreClient.ApiHttpResponse{status_code: 500, body: ""}
      end
    end
  end

  @discovery_url "https://auth.example.com/.well-known/openid-configuration"

  defp create_authenticator(discovery_url \\ @discovery_url) do
    PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.new(
      "https://api.example.com",
      discovery_url,
      "my-client-id",
      "my-client-secret",
      "https://app.example.com/callback",
      ["openid", "profile"]
    )
  end

  defp strip_pkce(url) do
    Regex.replace(
      ~r/&code_challenge=[A-Za-z0-9_-]+&code_challenge_method=S256&nonce=[A-Za-z0-9_-]+\z/,
      url,
      ""
    )
  end

  describe "OpenIdConnectAuthenticator" do
    test "builds authorization url from discovery" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com",
                "authorization_endpoint" => "https://auth.example.com/authorize",
                "token_endpoint" => "https://auth.example.com/token"
              })
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      url =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(
          auth,
          "my-state"
        )

      assert String.starts_with?(url, "https://auth.example.com/authorize?")
      assert String.contains?(url, "response_type=code")
      assert String.contains?(url, "client_id=my-client-id")
      assert String.contains?(url, "state=my-state")
    end

    test "the authorization url always requests the openid scope once" do
      for {given, expected} <- [
            {[], "openid"},
            {["profile"], "openid profile"},
            {["profile", "openid"], "openid profile"},
            {["openid", "openid"], "openid"},
            {["OpenID", "profile"], "openid OpenID profile"}
          ] do
        fake_client =
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{
              status_code: 200,
              body:
                Jason.encode!(%{
                  "issuer" => "https://auth.example.com",
                  "authorization_endpoint" => "https://auth.example.com/authorize",
                  "token_endpoint" => "https://auth.example.com/token"
                })
            }
          ])

        auth =
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.new(
            "https://api.example.com",
            "https://auth.example.com/.well-known/openid-configuration",
            "my-client-id",
            "my-client-secret",
            "https://app.example.com/callback",
            given
          )

        auth =
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

        url = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

        scope =
          url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("scope")

        assert scope == expected
      end
    end

    test "omits an empty state from the authorization url" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com",
                "authorization_endpoint" => "https://auth.example.com/authorize",
                "token_endpoint" => "https://auth.example.com/token"
              })
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      url = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth, "")

      assert String.starts_with?(url, "https://auth.example.com/authorize?")
      refute String.contains?(url, "state")
    end

    test "the OpenID Connect authenticator fetches the discovery document" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com",
                "authorization_endpoint" => "https://auth.example.com/authorize",
                "token_endpoint" => "https://auth.example.com/token"
              })
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

      assert FakeApiClient.last_method(fake_client) == :get

      assert FakeApiClient.last_url(fake_client) ==
               "https://auth.example.com/.well-known/openid-configuration"
    end

    test "obtains token after code exchange" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com",
                "authorization_endpoint" => "https://auth.example.com/authorize",
                "token_endpoint" => "https://auth.example.com/token"
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "oidc-tok", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")

      last_body = FakeApiClient.last_body(fake_client)
      assert String.contains?(last_body, "grant_type=authorization_code")
      assert String.contains?(last_body, "code=oidc-code")
    end

    test "get auth headers returns bearer after exchange" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com",
                "authorization_endpoint" => "https://auth.example.com/authorize",
                "token_endpoint" => "https://auth.example.com/token"
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "oidc-tok", "expires_in" => 3600})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "oidc-tok", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      auth = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")
      headers = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.auth_headers(auth)

      assert headers["Authorization"] == "Bearer oidc-tok"
    end

    # set_api_client returns a copy for the client to hold; the caller's own
    # struct must still reach the injected ApiClient, and an exchange done on it
    # must ready the client's copy.
    test "the auth headers carry the bearer token after a code exchange" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com",
                "authorization_endpoint" => "https://auth.example.com/authorize",
                "token_endpoint" => "https://auth.example.com/token"
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "oidc-tok", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      client_copy =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      _ = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")
      headers = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.auth_headers(client_copy)

      assert headers["Authorization"] == "Bearer oidc-tok"
    end

    test "a call without an injected api client raises an error" do
      auth = create_authenticator()

      err =
        assert_raise RuntimeError, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        end

      # A wrong call order is not an SDK error.
      refute PetstoreClient.Errors.OpenAPIException.open_api_error?(err)
    end

    # OIDC discovery is an HTTP call like any other: a 404 is a NotFoundException,
    # a transport failure propagates as the NetworkException / NetworkTimeoutException
    # it already is, and an unparseable document is a SerializationException.
    test "discovery transport failure propagates network exception" do
      discover = fn response ->
        auth =
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
            create_authenticator(),
            FakeApiClient.new([response])
          )

        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
      end

      err =
        assert_raise PetstoreClient.Errors.NotFoundException, fn ->
          discover.(%PetstoreClient.ApiHttpResponse{status_code: 404, body: "missing"})
        end

      assert err.status_code == 404
      assert PetstoreClient.Errors.ClientException.client_error?(err)

      err =
        assert_raise PetstoreClient.Errors.NetworkException, fn ->
          discover.(
            PetstoreClient.Errors.NetworkException.exception(message: "connection refused")
          )
        end

      assert err.status_code == 0

      assert_raise PetstoreClient.Errors.NetworkTimeoutException, fn ->
        discover.(PetstoreClient.Errors.NetworkTimeoutException.exception(message: "timed out"))
      end

      assert_raise PetstoreClient.Errors.SerializationException, fn ->
        discover.(%PetstoreClient.ApiHttpResponse{status_code: 200, body: "{not json"})
      end
    end

    # oauth-oidc-discovery-no-status-check: a non-2xx discovery response must
    # raise the typed ApiException for its status rather than surfacing as an
    # opaque "invalid JSON" parse error.
    test "a failed discovery request reports its method and path in the error" do
      fake_client =
        FakeApiClient.new([%PetstoreClient.ApiHttpResponse{status_code: 404, body: "missing"}])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      error =
        assert_raise PetstoreClient.Errors.NotFoundException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        end

      assert error.request_method == "GET"
      assert error.request_path == "/.well-known/openid-configuration"
    end

    test "a discovery response with a non-2xx status raises an error" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 500,
            body: "<html><body>Internal Server Error</body></html>"
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      err =
        assert_raise PetstoreClient.Errors.InternalServerErrorException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        end

      assert err.status_code == 500
    end

    # oauth-oidc-missing-endpoint-guard: a discovery document missing the
    # authorization/token endpoint must raise rather than silently building
    # a delegate with empty endpoint URLs.
    test "a discovery document without an authorization endpoint is refused" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"token_endpoint" => "https://auth.example.com/token"})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      # An incomplete discovery document is a SerializationException.
      assert_raise PetstoreClient.Errors.SerializationException,
                   ~r/OIDC discovery document is missing 'authorization_endpoint'/,
                   fn ->
                     PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(
                       auth
                     )
                   end
    end

    test "a discovery document without a token endpoint is refused" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com",
                "authorization_endpoint" => "https://auth.example.com/authorize"
              })
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      assert_raise PetstoreClient.Errors.SerializationException, ~r/token_endpoint/, fn ->
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
      end
    end

    test "a discovered endpoint that is not https is rejected" do
      document = %{
        "issuer" => "https://auth.example.com",
        "authorization_endpoint" => "https://auth.example.com/authorize",
        "token_endpoint" => "http://auth.example.com/token"
      }

      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{status_code: 200, body: Jason.encode!(document)}
        ])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      assert_raise PetstoreClient.Errors.SerializationException,
                   ~r/'token_endpoint' must be an https URL/,
                   fn ->
                     PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(
                       auth
                     )
                   end
    end

    test "discovery rejects a clear text endpoint unless it is loopback" do
      refuse = fn doc, pattern ->
        fake_client =
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{status_code: 200, body: Jason.encode!(doc)}
          ])

        auth =
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
            create_authenticator(),
            fake_client
          )

        assert_raise PetstoreClient.Errors.SerializationException, pattern, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        end
      end

      good = %{
        "issuer" => "https://auth.example.com",
        "authorization_endpoint" => "https://auth.example.com/authorize",
        "token_endpoint" => "https://auth.example.com/token"
      }

      refuse.(
        %{good | "token_endpoint" => "http://auth.example.com/token"},
        ~r/'token_endpoint' must be an https URL/
      )

      refuse.(
        %{good | "authorization_endpoint" => "http://auth.example.com/authorize"},
        ~r/'authorization_endpoint' must be an https URL/
      )
    end

    test "a discovery issuer that does not match the discovery URL is refused" do
      for doc <- [
            %{
              "issuer" => "https://evil.example.com",
              "authorization_endpoint" => "https://auth.example.com/authorize",
              "token_endpoint" => "https://auth.example.com/token"
            },
            %{
              "authorization_endpoint" => "https://auth.example.com/authorize",
              "token_endpoint" => "https://auth.example.com/token"
            }
          ] do
        fake_client =
          FakeApiClient.new([
            %PetstoreClient.ApiHttpResponse{status_code: 200, body: Jason.encode!(doc)}
          ])

        auth =
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
            create_authenticator(),
            fake_client
          )

        assert_raise PetstoreClient.Errors.SerializationException,
                     ~r/issuer does not match/,
                     fn ->
                       PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(
                         auth
                       )
                     end
      end
    end

    # Builds an authorization URL from a client that serves the document, and
    # returns the client too, so a test can count its requests.
    defp build_from(document, discovery_url \\ @discovery_url) do
      client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{status_code: 200, body: Jason.encode!(document)}
        ])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(discovery_url),
          client
        )

      {client,
       fn ->
         PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
       end}
    end

    @endpoints %{
      "authorization_endpoint" => "https://auth.example.com/authorize",
      "token_endpoint" => "https://auth.example.com/token"
    }

    test "a discovery document without an issuer is rejected" do
      for issuer <- [%{}, %{"issuer" => nil}, %{"issuer" => 7}] do
        {_client, build} = build_from(Map.merge(@endpoints, issuer))

        error = assert_raise PetstoreClient.Errors.SerializationException, build

        assert Exception.message(error) =~
                 "OIDC discovery document issuer does not match the discovery URL"
      end
    end

    test "a clear text discovery url on a host that is not loopback is refused before any request is sent" do
      for host <- [
            "auth.example.com",
            "idp.localhost",
            "127.example.com",
            "127.0.0.1.example.com",
            "192.168.1.10"
          ] do
        {client, build} =
          build_from(@endpoints, "http://#{host}/.well-known/openid-configuration")

        assert_raise ArgumentError, "OIDC discovery URL must use https", build
        assert FakeApiClient.get_count(client) == 0
      end

      document = Map.put(@endpoints, "issuer", "http://127.0.0.2:8080")

      {_client, build} =
        build_from(document, "http://127.0.0.2:8080/.well-known/openid-configuration")

      assert String.starts_with?(build.(), "https://auth.example.com/authorize?")
    end

    test "a clear text endpoint is accepted on a loopback host only" do
      document = Map.put(@endpoints, "issuer", "https://auth.example.com")

      for host <- ["localhost", "127.0.0.1", "127.0.0.2", "[::1]"] do
        {_client, build} = build_from(%{document | "token_endpoint" => "http://#{host}/token"})
        assert String.starts_with?(build.(), "https://auth.example.com/authorize?")
      end

      for host <- ["idp.localhost", "127.example.com", "127.0.0.1.example.com", "192.168.1.10"] do
        {_client, build} = build_from(%{document | "token_endpoint" => "http://#{host}/token"})
        error = assert_raise PetstoreClient.Errors.SerializationException, build

        assert Exception.message(error) =~
                 "OIDC discovery document 'token_endpoint' must be an https URL"
      end
    end

    test "a max age too long for an integer is read as the one year ceiling" do
      discovery = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{"Cache-Control" => "max-age=99999999999999999999"},
        body: Jason.encode!(Map.put(@endpoints, "issuer", "https://auth.example.com"))
      }

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          FakeApiClient.new([discovery])
        )

      before = System.monotonic_time(:millisecond)
      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

      {_delegate, expiry} = Agent.get(auth.discovery_cache, & &1.discovery)
      assert expiry >= before + 31_536_000 * 1000
      assert expiry <= System.monotonic_time(:millisecond) + 31_536_000 * 1000
    end

    test "a discovery request answered with a 503 is sent again under the transport retry settings, and the authorization url is then built" do
      {:ok, agent} = Agent.start_link(fn -> 0 end)
      transport = PetstoreClient.TransportOptions.new(max_retries: 2)
      client = %RetryingApiClient{agent: agent, transport_options: transport}

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          client
        )

      url = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

      assert url =~ "https://auth.example.com/authorize"
      assert Agent.get(agent, & &1) == 2
    end

    test "a discovery response with status 404 raises the not found error" do
      fake_client =
        FakeApiClient.new([%PetstoreClient.ApiHttpResponse{status_code: 404, body: "missing"}])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      err =
        assert_raise PetstoreClient.Errors.NotFoundException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        end

      assert err.status_code == 404
    end

    test "a discovery document that is not a JSON object raises a serialization error without the body" do
      fake_client =
        FakeApiClient.new([%PetstoreClient.ApiHttpResponse{status_code: 200, body: "[1, 2]"}])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      err =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        end

      assert err.message == "OIDC discovery document is not a JSON object"
      assert Map.get(err, :cause) == nil
      refute err.message =~ "[1, 2]"
    end

    test "a discovery document that does not parse raises the serialization error with no parser detail" do
      fake_client =
        FakeApiClient.new([%PetstoreClient.ApiHttpResponse{status_code: 200, body: "<html>"}])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      err =
        assert_raise PetstoreClient.Errors.SerializationException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        end

      assert err.message == "OIDC discovery document is not valid JSON"
      assert Map.get(err, :cause) == nil
    end

    test "an Open ID Connect authorization URL carries an S256 PKCE challenge and a nonce" do
      discovery =
        Jason.encode!(%{
          "issuer" => "https://auth.example.com",
          "authorization_endpoint" => "https://auth.example.com/authorize",
          "token_endpoint" => "https://auth.example.com/token"
        })

      fake_client =
        FakeApiClient.new([%PetstoreClient.ApiHttpResponse{status_code: 200, body: discovery}])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      url = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

      assert url =~ "code_challenge_method=S256"
      assert url =~ ~r/&nonce=[A-Za-z0-9_-]{43}\z/
    end

    test "malformed discovery document raises serialization exception" do
      fake_client =
        FakeApiClient.new([%PetstoreClient.ApiHttpResponse{status_code: 200, body: "[1, 2]"}])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      assert_raise PetstoreClient.Errors.SerializationException, ~r/not a JSON object/, fn ->
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
      end
    end

    test "the redacted repr shows the non secret fields" do
      repr = inspect(create_authenticator())

      assert repr =~ "https://auth.example.com/.well-known/openid-configuration"
      assert repr =~ ~s(client_id: "my-client-id")
      refute repr =~ "my-client-secret"
    end

    test "discovery accepts a matching issuer with a trailing slash" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com/",
                "authorization_endpoint" => "http://127.0.0.1:8080/authorize",
                "token_endpoint" => "http://localhost:8080/token"
              })
          }
        ])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth) =~
               "http://127.0.0.1:8080/authorize"
    end

    test "discovery follows a redirect and carries none of the transport default headers" do
      {:ok, listen} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
      {:ok, port} = :inet.port(listen)
      base = "http://127.0.0.1:#{port}"
      caller = self()

      document =
        Jason.encode!(%{
          "issuer" => base,
          "authorization_endpoint" => base <> "/authorize",
          "token_endpoint" => base <> "/token"
        })

      spawn(fn ->
        {:ok, first} = :gen_tcp.accept(listen, 5000)
        {:ok, _request} = :gen_tcp.recv(first, 0, 5000)

        :gen_tcp.send(
          first,
          "HTTP/1.1 302 Found\r\nLocation: /doc\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        )

        :gen_tcp.close(first)

        {:ok, second} = :gen_tcp.accept(listen, 5000)
        {:ok, request} = :gen_tcp.recv(second, 0, 5000)
        send(caller, {:document_request, String.downcase(request)})

        :gen_tcp.send(
          second,
          "HTTP/1.1 200 OK\r\n" <>
            "Content-Type: application/json\r\n" <>
            "Content-Length: #{byte_size(document)}\r\n" <>
            "Connection: close\r\n\r\n" <> document
        )

        :gen_tcp.close(second)
      end)

      transport =
        PetstoreClient.TransportOptions.new(default_headers: %{"X-Default" => "transport"})

      client = PetstoreClient.DefaultApiClient.new(transport)

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.new(
          "https://api.example.com",
          base <> "/.well-known/openid-configuration",
          "my-client-id",
          "my-client-secret",
          "https://app.example.com/callback",
          ["openid"]
        )

      auth = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, client)

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth) =~
               base <> "/authorize"

      assert_receive {:document_request, request}, 5000
      refute request =~ "x-default:"
    end

    test "does not send the transport default headers to the discovery endpoint" do
      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          %DiscoveryOptionsApiClient{}
        )

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth) =~
               "https://auth.example.com/authorize"

      assert_received {:discovery_opts, opts}
      assert opts[:no_default_headers] == true
    end

    test "the authenticator reports the host it was configured with" do
      auth = create_authenticator()

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.host(auth) ==
               "https://api.example.com"
    end

    test "invalidate access token keeps the session and the refresh token" do
      discovery = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }

      fake_client =
        FakeApiClient.new([
          discovery,
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 3600
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.invalidate_access_token(auth) ==
               :ok

      auth = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.auth_headers(auth)[
               "Authorization"
             ] ==
               "Bearer tok1"

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.invalidate_access_token(auth) ==
               :ok

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.auth_headers(auth)[
               "Authorization"
             ] ==
               "Bearer tok2"

      assert FakeApiClient.last_body(fake_client) =~ "grant_type=refresh_token"
    end

    test "the string form of an OpenID Connect authenticator masks the client secret" do
      auth = create_authenticator()

      refute inspect(auth) =~ "my-client-secret"
      assert inspect(auth) =~ ~s(client_secret: "***")
    end

    # An expired discovery document is fetched again, but the token state lives
    # on across it: a code exchanged before the expiry is still exchanged after.
    test "rediscovery after max age expiry keeps the exchanged session" do
      discovery = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{"Cache-Control" => "max-age=0"},
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }

      fake_client =
        FakeApiClient.new([
          discovery,
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "oidc-tok", "expires_in" => 3600})
          },
          discovery
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      auth = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")
      headers = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.auth_headers(auth)

      assert FakeApiClient.get_count(fake_client) == 2
      assert headers["Authorization"] == "Bearer oidc-tok"
    end

    # The PKCE verifier lives in the token manager the rediscovery keeps, so a
    # code exchanged after the discovery document expired still proves the
    # challenge of the authorization URL built before it.
    test "rediscovery keeps the pkce verifier of the authorization url" do
      discovery = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{"Cache-Control" => "max-age=0"},
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }

      fake_client =
        FakeApiClient.new([
          discovery,
          discovery,
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "oidc-tok", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      params =
        auth
        |> PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url("s")
        |> URI.parse()
        |> Map.fetch!(:query)
        |> URI.decode_query()

      assert params["code_challenge_method"] == "S256"
      assert byte_size(params["nonce"]) == 43

      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")

      assert FakeApiClient.get_count(fake_client) == 2

      verifier =
        FakeApiClient.last_body(fake_client) |> URI.decode_query() |> Map.fetch!("code_verifier")

      assert byte_size(verifier) == 43

      assert params["code_challenge"] ==
               Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
    end

    # The discovery document is cached for the max-age of its Cache-Control
    # header, and for the default when the header is absent or has no usable
    # max-age.
    test "caches the discovery document for the Cache-Control max age" do
      for headers <- [
            %{"Cache-Control" => "max-age=3600"},
            %{"cache-control" => "public, MAX-AGE=3600"},
            %{"Cache-Control" => "no-cache"},
            %{"Cache-Control" => "max-age=soon"},
            %{}
          ] do
        discovery = %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          headers: headers,
          body:
            Jason.encode!(%{
              "issuer" => "https://auth.example.com",
              "authorization_endpoint" => "https://auth.example.com/authorize",
              "token_endpoint" => "https://auth.example.com/token"
            })
        }

        fake_client = FakeApiClient.new([discovery, discovery])

        auth = create_authenticator()

        auth =
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

        assert FakeApiClient.get_count(fake_client) == 1,
               "discovery refetched for #{inspect(headers)}"
      end
    end

    test "failed rediscovery keeps the old delegate" do
      discovery = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{"Cache-Control" => "max-age=0"},
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }

      fake_client =
        FakeApiClient.new([
          discovery,
          %PetstoreClient.ApiHttpResponse{status_code: 503, body: "unavailable"}
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      first = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
      second = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

      assert strip_pkce(second) == strip_pkce(first)
      assert FakeApiClient.get_count(fake_client) == 2
    end

    test "a cached discovery document is fetched again once its max age has elapsed" do
      discovery = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{"Cache-Control" => "max-age=1"},
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }

      fake_client = FakeApiClient.new([discovery, discovery])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
      assert FakeApiClient.get_count(fake_client) == 1

      Process.sleep(1_100)

      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
      assert FakeApiClient.get_count(fake_client) == 2
    end

    test "a max age beyond one year is clamped to one year" do
      discovery = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{"Cache-Control" => "max-age=99999999999999"},
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }

      fake_client = FakeApiClient.new([discovery])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      before = System.monotonic_time(:millisecond)

      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

      {_delegate, expiry} = Agent.get(auth.discovery_cache, & &1.discovery)
      assert expiry <= before + 31_536_000 * 1000 + 5_000
      assert expiry > before + 31_536_000 * 1000 - 5_000
    end

    test "OIDC discovery runs again when the cached document expires or its max age is zero" do
      discovery = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        headers: %{"Cache-Control" => "max-age=1"},
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }

      fake_client = FakeApiClient.new([discovery, discovery])
      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
      Process.sleep(1_100)
      url = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

      assert FakeApiClient.get_count(fake_client) == 2
      assert url =~ "https://auth.example.com/authorize"
    end

    test "a failed OIDC discovery request reports its request path without the query string" do
      fake_client =
        FakeApiClient.new([%PetstoreClient.ApiHttpResponse{status_code: 404, body: "missing"}])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      error =
        assert_raise PetstoreClient.Errors.NotFoundException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        end

      assert error.request_path == "/.well-known/openid-configuration"
      refute error.request_path =~ "?"
    end

    # The discovery document must be cached: a second build should reuse it
    # rather than issue a second GET to the discovery endpoint.
    test "concurrent callers on a cold authenticator share one discovery request" do
      document = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }

      fake_client = FakeApiClient.new(List.duplicate(document, 8))
      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      1..8
      |> Enum.map(fn _ ->
        Task.async(fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        end)
      end)
      |> Enum.each(&Task.await/1)

      assert FakeApiClient.get_count(fake_client) == 1
    end

    test "a call waiting for discovery leaves when its own cancellation fires" do
      alias PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator
      alias PetstoreClient.RawServer

      test_pid = self()

      server =
        RawServer.start(fn server, socket, _hit, _head ->
          base = RawServer.url(server, "")

          document =
            Jason.encode!(%{
              "issuer" => base,
              "authorization_endpoint" => base <> "/authorize",
              "token_endpoint" => base <> "/token"
            })

          send(test_pid, :discovery_requested)
          RawServer.hold(server)

          RawServer.head(socket, 200, [
            "Content-Type: application/json",
            "Content-Length: #{byte_size(document)}"
          ])

          RawServer.body(socket, document)
        end)

      client =
        PetstoreClient.DefaultApiClient.new(PetstoreClient.TransportOptions.new(max_retries: 0))

      url = RawServer.url(server, "/.well-known/openid-configuration")
      auth = OpenIdConnectAuthenticator.set_api_client(create_authenticator(url), client)

      OpenIdConnectAuthenticator.restore_token(auth, %PetstoreClient.Auth.OAuth.OAuth2Token{
        access_token: PetstoreClient.SecretString.new("held")
      })

      headers = fn token ->
        Task.async(fn ->
          try do
            OpenIdConnectAuthenticator.auth_headers(auth, cancellation_token: token)
          rescue
            error -> error
          end
        end)
      end

      own = PetstoreClient.CancellationToken.new()
      first = headers.(PetstoreClient.CancellationToken.new())
      assert_receive :discovery_requested, 5_000
      second = headers.(own)
      assert Task.yield(second, 100) == nil

      :ok = PetstoreClient.CancellationToken.cancel(own)
      assert %PetstoreClient.Errors.CancelledException{} = error = Task.await(second, 5_000)
      assert Exception.message(error) == "The call was cancelled"
      assert Task.yield(first, 0) == nil

      RawServer.release(server)
      assert %{"Authorization" => "Bearer held"} = Task.await(first, 5_000)
      assert RawServer.hits(server) == 1
    end

    test "fetches discovery document only once" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com",
                "authorization_endpoint" => "https://auth.example.com/authorize",
                "token_endpoint" => "https://auth.example.com/token"
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "issuer" => "https://auth.example.com",
                "authorization_endpoint" => "https://auth.example.com/authorize",
                "token_endpoint" => "https://auth.example.com/token"
              })
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

      assert FakeApiClient.get_count(fake_client) == 1
    end

    test "a cancelled code exchange keeps the discovery document for later calls" do
      alias PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator

      {:ok, gets} = Agent.start_link(fn -> 0 end)

      auth =
        OpenIdConnectAuthenticator.set_api_client(create_authenticator(), %HeldExchangeApiClient{
          gets: gets,
          test: self()
        })

      OpenIdConnectAuthenticator.build_authorization_url(auth)

      {pid, monitor} =
        spawn_monitor(fn -> OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code") end)

      assert_receive {:exchange_sent, sender}, 5_000
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 5_000
      send(sender, :answer)

      assert String.starts_with?(
               OpenIdConnectAuthenticator.build_authorization_url(auth),
               "https://auth.example.com/authorize?"
             )

      assert Agent.get(gets, & &1) == 1
    end

    test "the OpenID Connect authenticator is safe under concurrent use" do
      document = %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body:
          Jason.encode!(%{
            "issuer" => "https://auth.example.com",
            "authorization_endpoint" => "https://auth.example.com/authorize",
            "token_endpoint" => "https://auth.example.com/token"
          })
      }

      fake_client = FakeApiClient.new(List.duplicate(document, 32))

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      urls =
        1..32
        |> Enum.map(fn _ ->
          Task.async(fn ->
            PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
          end)
        end)
        |> Task.await_many()

      assert length(urls) == 32
      assert Enum.all?(urls, &String.starts_with?(&1, "https://auth.example.com/authorize?"))
    end

    test "a discovery response without a usable max age is cached for the default lifetime" do
      for headers <- [%{}, %{"Cache-Control" => "no-cache"}, %{"Cache-Control" => "max-age=soon"}] do
        discovery = %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          headers: headers,
          body:
            Jason.encode!(%{
              "issuer" => "https://auth.example.com",
              "authorization_endpoint" => "https://auth.example.com/authorize",
              "token_endpoint" => "https://auth.example.com/token"
            })
        }

        fake_client = FakeApiClient.new([discovery, discovery])

        auth = create_authenticator()

        auth =
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth)

        assert FakeApiClient.get_count(fake_client) == 1,
               "discovery refetched for #{inspect(headers)}"
      end
    end

    test "after the cached discovery document expires later calls use the newly fetched endpoints" do
      discovery = fn max_age, endpoint ->
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          headers: %{"Cache-Control" => "max-age=#{max_age}"},
          body:
            Jason.encode!(%{
              "issuer" => "https://auth.example.com",
              "authorization_endpoint" => endpoint,
              "token_endpoint" => "https://auth.example.com/token"
            })
        }
      end

      fake_client =
        FakeApiClient.new([
          discovery.(1, "https://auth.example.com/authorize-v1"),
          discovery.(3600, "https://auth.example.com/authorize-v2")
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(auth, fake_client)

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth) =~
               "https://auth.example.com/authorize-v1?"

      Process.sleep(1_100)

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth) =~
               "https://auth.example.com/authorize-v2?"
    end

    test "each authorization url carries a fresh nonce" do
      fake_client = FakeApiClient.new([issuer_discovery()])

      auth =
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
          create_authenticator(),
          fake_client
        )

      first =
        nonce_of(
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth, "s")
        )

      second =
        nonce_of(
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth, "s")
        )

      assert first =~ ~r/\A[A-Za-z0-9_-]{43}\z/
      refute first == second
    end

    test "an id token with the right nonce issuer audience and a future expiry is accepted" do
      auth = authenticator_returning(&id_token(claims(&1, %{"aud" => ["other", "my-client-id"]})))

      auth = PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")

      assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.auth_headers(auth)[
               "Authorization"
             ] == "Bearer oidc-tok"
    end

    test "an id token with a different nonce from the authorization URL is rejected" do
      auth = authenticator_returning(&id_token(claims(&1, %{"nonce" => "replayed"})))

      error =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")
        end

      assert Exception.message(error) ==
               "The id_token nonce does not match the authorization request"
    end

    test "an id token with a different issuer from the discovered issuer is rejected" do
      auth =
        authenticator_returning(&id_token(claims(&1, %{"iss" => "https://evil.example.com"})))

      error =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")
        end

      assert Exception.message(error) ==
               "The id_token issuer does not match the discovered issuer"
    end

    test "an id token whose audience lacks the client id is rejected with the OAuth2 token error" do
      auth = authenticator_returning(&id_token(claims(&1, %{"aud" => "other-client"})))

      error =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")
        end

      assert Exception.message(error) == "The id_token audience does not contain the client id"
    end

    test "an id token expired beyond the clock skew is rejected with the OAuth2 token error" do
      expired = System.os_time(:second) - 120
      auth = authenticator_returning(&id_token(claims(&1, %{"exp" => expired})))

      error =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")
        end

      assert Exception.message(error) == "The id_token has expired"
    end

    test "an id token that is not a decodable JWT is rejected with the OAuth2 token error" do
      auth = authenticator_returning(fn _nonce -> "not-a-jwt" end)

      error =
        assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
          PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")
        end

      assert Exception.message(error) == "The id_token is malformed"
    end

    test "a rejected id token leaves no session behind" do
      auth = authenticator_returning(&id_token(claims(&1, %{"nonce" => "replayed"})))

      assert_raise PetstoreClient.Errors.OAuth2TokenException, fn ->
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.exchange_code(auth, "oidc-code")
      end

      assert_raise RuntimeError, "Must call exchange_code() before making API requests", fn ->
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.auth_headers(auth)
      end
    end
  end

  test "a token restored before discovery authenticates without a code exchange, and after it is revoked the authenticator raises the must-exchange-code error" do
    fake_client =
      FakeApiClient.new([
        issuer_discovery(),
        %PetstoreClient.ApiHttpResponse{status_code: 200, body: ""}
      ])

    saved = %PetstoreClient.Auth.OAuth.OAuth2Token{
      access_token: PetstoreClient.SecretString.new("saved")
    }

    auth =
      create_authenticator()
      |> PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.restore_token(saved)
      |> PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(fake_client)

    assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.auth_headers(auth) == %{
             "Authorization" => "Bearer saved"
           }

    assert PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.revoke_token(
             auth,
             "https://auth.example.com/revoke"
           ) == :ok

    assert FakeApiClient.last_body(fake_client) ==
             "client_id=my-client-id&client_secret=my-client-secret&token=saved&token_type_hint=access_token"

    assert_raise RuntimeError, "Must call exchange_code() before making API requests", fn ->
      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.auth_headers(auth)
    end
  end

  defp issuer_discovery do
    %PetstoreClient.ApiHttpResponse{
      status_code: 200,
      body:
        Jason.encode!(%{
          "issuer" => "https://auth.example.com",
          "authorization_endpoint" => "https://auth.example.com/authorize",
          "token_endpoint" => "https://auth.example.com/token"
        })
    }
  end

  defp nonce_of(url),
    do: url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("nonce")

  # An unsigned compact JWT whose payload is the given claims.
  defp id_token(claims) do
    Base.url_encode64(~s({"alg":"none"}), padding: false) <>
      "." <> Base.url_encode64(Jason.encode!(claims), padding: false) <> ".sig"
  end

  # Claims that pass every check for the given nonce, with the overrides applied.
  defp claims(nonce, overrides) do
    Map.merge(
      %{
        "iss" => "https://auth.example.com",
        "aud" => "my-client-id",
        "exp" => System.os_time(:second) + 3600,
        "nonce" => nonce
      },
      overrides
    )
  end

  # An authenticator that has built an authorization URL and whose token
  # endpoint answers with the id_token built from that URL's nonce.
  defp authenticator_returning(id_token_for_nonce) do
    fake_client = FakeApiClient.new([issuer_discovery()])

    auth =
      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
        create_authenticator(),
        fake_client
      )

    nonce =
      nonce_of(
        PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(auth, "s")
      )

    FakeApiClient.push(fake_client, %PetstoreClient.ApiHttpResponse{
      status_code: 200,
      body:
        Jason.encode!(%{
          "access_token" => "oidc-tok",
          "expires_in" => 3600,
          "id_token" => id_token_for_nonce.(nonce)
        })
    })

    auth
  end
end
