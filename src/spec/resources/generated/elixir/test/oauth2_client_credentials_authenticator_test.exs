defmodule PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticatorTest do
  use ExUnit.Case, async: true

  defmodule FakeApiClient do
    defstruct [:agent]

    def new(responses) do
      {:ok, agent} =
        Agent.start_link(fn ->
          %{responses: responses, last_url: nil, last_body: nil, last_headers: nil}
        end)

      %__MODULE__{agent: agent}
    end

    def send_request(%__MODULE__{agent: agent}, _method, url, headers, body) do
      Agent.get_and_update(agent, fn state ->
        [response | rest] = state.responses

        new_state = %{
          state
          | responses: rest,
            last_url: url,
            last_body: body,
            last_headers: headers
        }

        {response, new_state}
      end)
    end

    def last_url(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_url)
    def last_body(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_body)
    def last_headers(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_headers)
  end

  defp create_authenticator do
    PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
      "https://api.example.com",
      "my-client-id",
      "my-client-secret",
      "https://auth.example.com/token",
      ["read", "write"]
    )
  end

  test "an oauth2 credential read from the environment without a line break is accepted" do
    name = "SWAGGER_PETSTORE_OPEN_API_3_0_OAUTH2_CLIENT_ID_READ"
    System.put_env(name, "from-env")
    on_exit(fn -> System.delete_env(name) end)

    assert PetstoreClient.Auth.BaseAuthenticator.credential(nil, "OAuth2 client ID", name) ==
             "from-env"
  end

  describe "OAuth2ClientCredentialsAuthenticator" do
    test "a client credentials authenticator refuses a missing client id or secret" do
      for {client_id, client_secret, field} <- [
            {nil, "my-client-secret", "client_id"},
            {"my-client-id", nil, "client_secret"}
          ] do
        assert_raise ArgumentError,
                     "Missing the credential '#{field}': pass it as an argument",
                     fn ->
                       PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
                         "https://api.example.com",
                         client_id,
                         client_secret,
                         "https://auth.example.com/token",
                         []
                       )
                     end
      end
    end

    # Elixir compares structs by value, so what keeps two authenticators apart is the process that holds the tokens.
    test "two authenticators with equal credentials are never equal" do
      first = create_authenticator()
      second = create_authenticator()

      refute first == second
      assert Map.delete(first, :token_manager) == Map.delete(second, :token_manager)
    end

    # Elixir data is immutable: an update makes a new struct and the authenticator keeps its own.
    test "the credentials of an authenticator cannot be reassigned" do
      auth = create_authenticator()
      kept = Map.take(auth, [:client_id, :client_secret, :token_url])

      _changed = %{
        auth
        | client_id: "other",
          client_secret: "other",
          token_url: "https://other.example.com/token"
      }

      assert Map.take(auth, [:client_id, :client_secret, :token_url]) == kept
      assert auth.client_id == "my-client-id"
      assert auth.token_url == "https://auth.example.com/token"
    end

    test "a client credentials authenticator refuses a missing token url" do
      arguments = ["https://api.example.com", "my_client_id", "my_client_secret"]

      assert_raise UndefinedFunctionError, ~r/OAuth2ClientCredentialsAuthenticator\.new\/3/, fn ->
        apply(PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator, :new, arguments)
      end
    end

    test "the scheme wrapper sends the declared scopes to the declared token url" do
      auth =
        PetstoreClient.Auth.OAuth.MachineAuthClientCredentialsAuthenticator.new(
          "https://api.example.com",
          "my-client-id",
          "my-client-secret"
        )

      assert auth.scopes |> Enum.map(&(&1 |> String.split(":") |> List.last())) |> Enum.sort() ==
               ["read", "write"]

      assert auth.token_url == "https://auth.example.com/oauth/token"

      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      assert auth.scopes != []

      assert URI.decode_query(FakeApiClient.last_body(fake_client))["scope"] ==
               Enum.join(auth.scopes, " ")
    end

    test "an empty client id or client secret is refused when the authenticator is built" do
      for {id, secret} <- [{"", "secret"}, {"id", ""}, {"", ""}] do
        assert_raise ArgumentError,
                     "OAuth2 client credentials need both a client id and a client secret",
                     fn ->
                       PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
                         "https://api.example.com",
                         id,
                         secret,
                         "https://auth.example.com/token",
                         ["read"]
                       )
                     end
      end
    end

    test "a client id or client secret with a control character is refused when the authenticator is built" do
      for {id, secret, credential} <- [
            {"a\r\nb", "secret", "client id"},
            {"id", "a\nb", "client secret"},
            {"id", "a\0b", "client secret"}
          ] do
        assert_raise ArgumentError,
                     "OAuth2 #{credential} must not contain CR, LF, or NUL characters",
                     fn ->
                       PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
                         "https://api.example.com",
                         id,
                         secret,
                         "https://auth.example.com/token",
                         ["read"]
                       )
                     end
      end
    end

    test "the client credentials token request body uses a fixed parameter order" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      assert FakeApiClient.last_body(fake_client) ==
               "grant_type=client_credentials&client_id=my-client-id&client_secret=my-client-secret&scope=read+write"
    end

    test "a new client credentials grant without expires in clears the expiry of the previous token" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 0})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2"})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)
      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)
      headers = PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      assert headers["Authorization"] == "Bearer tok2"
    end

    test "the access token is returned as a bearer authorization header" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok-abc", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      headers = PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      assert headers["Authorization"] == "Bearer tok-abc"
    end

    test "sends request to token url" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/token"
    end

    test "the authenticator reports the host it was configured with" do
      auth = create_authenticator()

      assert PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.host(auth) ==
               "https://api.example.com"
    end

    test "token fetch error is surfaced not swallowed" do
      # oauth-cc-authheaders-error-swallow: a failed client-credentials token
      # exchange must surface to the caller as a raised error — NOT be
      # swallowed into an empty header map that would send the API request
      # unauthenticated and produce a confusing downstream 401.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 401,
            body: Jason.encode!(%{"error" => "invalid_client"})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)
      end
    end

    test "a non success token response surfaces as an oauth server error with its status and raw body" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{status_code: 500, body: "oops"}
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      error =
        assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
          PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)
        end

      assert error.status_code == 500
      assert error.code == nil
      assert error.raw_body == "oops"
    end

    test "a fetched token is reused across calls" do
      # The token manager caches the access token until expiry, so two
      # consecutive header requests reuse the same token and issue only a
      # single token request. Only one response is queued; a second token
      # fetch would fail to match `[response | rest]` on an empty list and
      # raise, proving single-flight.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "cached-cc-token", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      headers1 = PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)
      headers2 = PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      assert headers1["Authorization"] == "Bearer cached-cc-token"
      assert headers2["Authorization"] == "Bearer cached-cc-token"
    end

    test "one token is requested and cached per scope set" do
      # Three responses are queued: a fourth token request would raise.
      fake_client =
        FakeApiClient.new(
          for token <- ["read", "write-read", "base"] do
            %PetstoreClient.ApiHttpResponse{
              status_code: 200,
              body: Jason.encode!(%{"access_token" => token, "expires_in" => 3600})
            }
          end
        )

      module = PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator

      auth =
        module.new(
          "https://api.example.com",
          "my-client",
          "cs",
          "https://auth.example.com/token",
          ["base"]
        )

      auth = module.set_api_client(auth, fake_client)

      tokens =
        for scopes <- [["read"], ["write", "read"], ["read"], ["read", "write"], ["base"], []] do
          auth
          |> module.with_scopes(scopes)
          |> module.auth_headers()
          |> Map.fetch!("Authorization")
        end

      assert tokens == [
               "Bearer read",
               "Bearer write-read",
               "Bearer read",
               "Bearer write-read",
               "Bearer base",
               "Bearer base"
             ]
    end

    test "basic auth url encodes client id and secret" do
      # Gap R: RFC 6749 §2.3.1 — when using client_secret_basic, both
      # client_id and client_secret MUST be application/x-www-form-
      # urlencoded BEFORE being joined with ':' and base64-encoded.
      # Verifies a client_id with `+` and a secret with `&` are encoded
      # (not raw) before the colon-join + base64.
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "at", "expires_in" => 3600})
          }
        ])

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
          "https://api.example.com",
          "id+with/special",
          "secret&with=stuff",
          "https://auth.example.com/token",
          ["read"],
          client_auth_method: :basic
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      headers = FakeApiClient.last_headers(fake_client)
      auth_header = headers["Authorization"]
      assert auth_header != nil
      assert String.starts_with?(auth_header, "Basic ")
      encoded = String.slice(auth_header, String.length("Basic ")..-1//1)
      decoded = Base.decode64!(encoded)
      # Expected: form-urlencoded id ':' form-urlencoded secret
      assert decoded == "id%2Bwith%2Fspecial:secret%26with%3Dstuff"
    end

    # RFC 3986 unreserved characters (including ~) stay literal; the others in
    # the sub-delimiter set that URL encoders often miss are percent-encoded.
    test "the token request body keeps tilde literal and percent encodes reserved punctuation" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "at", "expires_in" => 3600})
          }
        ])

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
          "https://api.example.com",
          "id~*!'()",
          "secret~*!'()",
          "https://auth.example.com/token",
          ["read"]
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      last_body = FakeApiClient.last_body(fake_client)
      assert String.contains?(last_body, "client_id=id~%2A%21%27%28%29")
      assert String.contains?(last_body, "client_secret=secret~%2A%21%27%28%29")
    end

    test "basic auth keeps the unreserved tilde literal and percent encodes reserved punctuation" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "at", "expires_in" => 3600})
          }
        ])

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
          "https://api.example.com",
          "id~*!'()",
          "secret~*!'()",
          "https://auth.example.com/token",
          ["read"],
          client_auth_method: :basic
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      "Basic " <> encoded = FakeApiClient.last_headers(fake_client)["Authorization"]
      assert Base.decode64!(encoded) == "id~%2A%21%27%28%29:secret~%2A%21%27%28%29"
    end

    test "invalidate access token drops the cached token so the next call fetches a new one" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      assert PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)[
               "Authorization"
             ] ==
               "Bearer tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)[
               "Authorization"
             ] ==
               "Bearer tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.invalidate_access_token(
               auth
             ) == :ok

      assert PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)[
               "Authorization"
             ] ==
               "Bearer tok2"
    end

    test "the string form of a client credentials authenticator masks the client secret" do
      auth = create_authenticator()

      refute inspect(auth) =~ "my-client-secret"
      assert inspect(auth) =~ ~s(client_secret: "***")

      saved = %PetstoreClient.Auth.OAuth.OAuth2Token{
        access_token: PetstoreClient.SecretString.new("access-secret"),
        refresh_token: PetstoreClient.SecretString.new("refresh-secret")
      }

      auth
      |> PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_token_params(%{
        "assertion" => "param-secret"
      })
      |> PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.restore_token(saved)

      state = :sys.get_state(auth.token_manager)
      assert state.access_token == "access-secret"
      assert inspect(state) =~ "OAuth2TokenManager"
      refute inspect(state) =~ "-secret"
    end

    test "the redacted repr shows the non secret fields" do
      shown = create_authenticator() |> inspect()

      assert shown =~ ~s(host: "https://api.example.com")
      assert shown =~ ~s(client_id: "my-client-id")
      assert shown =~ ~s(token_url: "https://auth.example.com/token")
      assert shown =~ ~s(client_secret: "***")
      refute shown =~ "my-client-secret"
    end

    test "a token request body encodes non ascii form values in the utf 8 character set" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
          "https://api.example.com",
          "my-client-id",
          "my-client-secret",
          "https://auth.example.com/token",
          ["café"]
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      body = FakeApiClient.last_body(fake_client)
      assert String.contains?(body, "scope=caf%C3%A9")
      assert URI.decode_query(body)["scope"] == "café"
    end

    test "the client credentials grant posts the declared scopes joined by a plus to the token URL" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)

      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/token"

      assert String.contains?(
               FakeApiClient.last_body(fake_client),
               "grant_type=client_credentials"
             )

      assert String.contains?(FakeApiClient.last_body(fake_client), "scope=read+write")
    end

    test "the client credentials authenticator sends its token parameters, hands its token to the listener and revokes it with its own client authentication" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: ~s({"access_token":"tok1","expires_in":3600})
          },
          %PetstoreClient.ApiHttpResponse{status_code: 200, body: ""}
        ])

      test_pid = self()

      auth =
        %{create_authenticator() | client_auth_method: :basic}
        |> PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
          fake_client
        )
        |> PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_token_params(%{
          "audience" => "a"
        })
        |> PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_token_listener(
          &send(test_pid, {:saved, PetstoreClient.SecretString.expose(&1.access_token)})
        )

      PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)
      assert_received {:saved, "tok1"}
      assert String.ends_with?(FakeApiClient.last_body(fake_client), "&audience=a")

      assert PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.revoke_token(
               auth,
               "https://auth.example.com/revoke"
             ) == :ok

      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/revoke"
      assert FakeApiClient.last_body(fake_client) == "token=tok1&token_type_hint=access_token"

      assert FakeApiClient.last_headers(fake_client)["Authorization"] ==
               "Basic " <> Base.encode64("my-client-id:my-client-secret")
    end

    test "an error from the token listener on renewal after a 401 reaches the caller unchanged" do
      {:ok, tokens} = Agent.start_link(fn -> 0 end)

      adapter = fn request ->
        response =
          if request.url.path == "/token" do
            number = Agent.get_and_update(tokens, &{&1 + 1, &1 + 1})
            Req.Response.new(status: 200, body: ~s({"access_token":"tok#{number}"}))
          else
            Req.Response.new(status: 401, body: "")
          end

        {request, response}
      end

      auth =
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.new(
          "http://request.invalid",
          "id",
          "sec",
          "http://request.invalid/token",
          []
        )
        |> PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_token_listener(
          fn token ->
            if PetstoreClient.SecretString.expose(token.access_token) == "tok2",
              do: raise("the disk is full")
          end
        )

      transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])
      client = PetstoreClient.Client.new(auth, transport)

      assert_raise RuntimeError, "the disk is full", fn ->
        PetstoreClient.Client.request(client, :get, "/v1/things")
      end
    end
  end

  # Elixir has one header getter, a synchronous one with no async variant: when the token step has
  # no client to run on, it raises instead of returning headers without a credential.
  describe "language specifics" do
    test "a synchronous header call on a credential needing an async step raises an error" do
      auth = create_authenticator()

      assert_raise RuntimeError, ~r/ApiClient has not been injected/, fn ->
        PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers(auth)
      end
    end
  end
end
