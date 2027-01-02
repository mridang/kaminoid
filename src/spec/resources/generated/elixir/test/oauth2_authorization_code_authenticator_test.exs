defmodule PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticatorTest do
  use ExUnit.Case, async: true

  defmodule FakeApiClient do
    defstruct [:agent]

    def new(responses) do
      {:ok, agent} =
        Agent.start_link(fn ->
          %{responses: responses, last_url: nil, last_body: nil, requests: []}
        end)

      %__MODULE__{agent: agent}
    end

    def send_request(%__MODULE__{agent: agent}, _method, url, _headers, body) do
      Agent.get_and_update(agent, fn state ->
        [response | rest] = state.responses

        new_state = %{
          state
          | responses: rest,
            last_url: url,
            last_body: body,
            requests: state.requests ++ [{url, body}]
        }

        {response, new_state}
      end)
    end

    def last_url(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_url)
    def last_body(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.last_body)
    def requests(%__MODULE__{agent: agent}), do: Agent.get(agent, & &1.requests)
  end

  defp create_authenticator do
    PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.new(
      "https://api.example.com",
      "my-client-id",
      "my-client-secret",
      "https://auth.example.com/authorize",
      "https://auth.example.com/token",
      "https://app.example.com/callback",
      ["read", "write"]
    )
  end

  defmodule NetworkFailingApiClient do
    defstruct []

    def send_request(%__MODULE__{}, _method, _url, _headers, _body),
      do: raise(RuntimeError, "connection reset")
  end

  # Every authorization URL ends in its own PKCE challenge, so a comparison of two
  # URLs drops it first.
  defp strip_pkce(url) do
    Regex.replace(~r/&code_challenge=[A-Za-z0-9_-]+&code_challenge_method=S256\z/, url, "")
  end

  defp query_params(url) do
    url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
  end

  describe "OAuth2AuthorizationCodeAuthenticator" do
    test "a client id or client secret with a control character is refused when the authenticator is built" do
      for {id, secret, credential} <- [
            {"a\r\nb", "secret", "client id"},
            {"id", "a\nb", "client secret"}
          ] do
        assert_raise ArgumentError,
                     "OAuth2 #{credential} must not contain CR, LF, or NUL characters",
                     fn ->
                       PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.new(
                         "https://api.example.com",
                         id,
                         secret,
                         "https://auth.example.com/authorize",
                         "https://auth.example.com/token",
                         "https://app.example.com/callback",
                         ["read"]
                       )
                     end
      end
    end

    test "the authorization code scheme wrapper sends the declared scopes and urls" do
      auth =
        PetstoreClient.Auth.OAuth.UserAuthAuthorizationCodeAuthenticator.new(
          "https://api.example.com",
          "my-client-id",
          "my-client-secret",
          "https://app.example.com/callback"
        )

      assert auth.authorization_url == "https://auth.example.com/authorize"
      assert auth.token_url == "https://auth.example.com/oauth/token"
      assert auth.refresh_url == "https://auth.example.com/oauth/refresh"
      assert auth.redirect_uri == "https://app.example.com/callback"

      assert auth.scopes |> Enum.map(&(&1 |> String.split(":") |> List.last())) |> Enum.sort() ==
               ["read", "write"]

      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth
        )

      assert String.contains?(url, "scope=")
    end

    test "builds authorization url with required params" do
      auth = create_authenticator()

      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth
        )

      assert String.starts_with?(url, "https://auth.example.com/authorize?")
      assert String.contains?(url, "response_type=code")
      assert String.contains?(url, "client_id=my-client-id")
      assert String.contains?(url, "redirect_uri=")
      assert String.contains?(url, "scope=read%20write")
      refute String.contains?(url, "scope=read+write")
    end

    # RFC 3986 unreserved characters (including ~) stay literal; * ! ' ( ) are
    # percent-encoded, and a space is %20 rather than +.
    test "the authorization URL percent encodes reserved punctuation and keeps tilde literal" do
      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.new(
          "https://api.example.com",
          "id~*!'()",
          "my-client-secret",
          "https://auth.example.com/authorize",
          "https://auth.example.com/token",
          "https://app.example.com/callback",
          ["read", "a*b(c)"]
        )

      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth,
          "s t'a!te"
        )

      assert String.contains?(url, "client_id=id~%2A%21%27%28%29")
      assert String.contains?(url, "scope=read%20a%2Ab%28c%29")
      assert String.contains?(url, "state=s%20t%27a%21te")
      assert String.contains?(url, "redirect_uri=https%3A%2F%2Fapp.example.com%2Fcallback")
    end

    test "the authorization url carries the state value" do
      auth = create_authenticator()

      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth,
          "csrf-state-123"
        )

      assert String.contains?(url, "state=csrf-state-123")
    end

    test "omits an empty state from the authorization url" do
      auth = create_authenticator()

      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth,
          ""
        )

      refute String.contains?(url, "state")

      assert strip_pkce(url) ==
               strip_pkce(
                 PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
                   auth
                 )
               )
    end

    test "the code exchange body keeps tilde literal and percent encodes reserved punctuation" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.new(
          "https://api.example.com",
          "id~*!'()",
          "secret~*!'()",
          "https://auth.example.com/authorize",
          "https://auth.example.com/token",
          "https://app.example.com/callback",
          ["read"]
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
        auth,
        "code~*!'()"
      )

      last_body = FakeApiClient.last_body(fake_client)
      assert String.contains?(last_body, "client_id=id~%2A%21%27%28%29")
      assert String.contains?(last_body, "client_secret=secret~%2A%21%27%28%29")
      assert String.contains?(last_body, "code=code~%2A%21%27%28%29")
    end

    test "exchanges code with correct grant type" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 3600
              })
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
        auth,
        "auth-code-xyz"
      )

      last_body = FakeApiClient.last_body(fake_client)
      assert String.contains?(last_body, "grant_type=authorization_code")
      assert String.contains?(last_body, "code=auth-code-xyz")
      assert String.contains?(last_body, "client_id=my-client-id")
      assert String.contains?(last_body, "client_secret=my-client-secret")
    end

    test "includes refresh token on refresh" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "auth-code-xyz"
        )

      headers = PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)

      last_body = FakeApiClient.last_body(fake_client)
      assert String.contains?(last_body, "refresh_token=ref1")
      assert String.contains?(last_body, "grant_type=refresh_token")
      assert headers["Authorization"] == "Bearer tok2"
    end

    test "the refresh grant carries the client credentials" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "auth-code-xyz"
        )

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)

      assert URI.decode_query(FakeApiClient.last_body(fake_client)) == %{
               "grant_type" => "refresh_token",
               "refresh_token" => "ref1",
               "client_id" => "my-client-id",
               "client_secret" => "my-client-secret"
             }
    end

    test "the code exchange goes to token url and the refresh grant to refresh url" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.new(
          "https://api.example.com",
          "my-client-id",
          "my-client-secret",
          "https://auth.example.com/authorize",
          "https://auth.example.com/token",
          "https://app.example.com/callback",
          ["read"],
          refresh_url: "https://auth.example.com/refresh"
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "auth-code-xyz"
        )

      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/token"

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)
      assert FakeApiClient.last_url(fake_client) == "https://auth.example.com/refresh"
    end

    test "without a refresh url the refresh grant also goes to token url" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "auth-code-xyz"
        )

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)

      assert Enum.map(FakeApiClient.requests(fake_client), fn {url, _body} -> url end) ==
               ["https://auth.example.com/token", "https://auth.example.com/token"]
    end

    test "a rejected refresh surfaces OAuth2 server exception after one POST" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "auth-code-xyz"
        )

      error =
        assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
          PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)
        end

      assert error.code == "invalid_grant"
      assert length(FakeApiClient.requests(fake_client)) == 2
    end

    test "second exchange code sends the new code" do
      fake_client =
        FakeApiClient.new([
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
            body:
              Jason.encode!(%{
                "access_token" => "tok2",
                "refresh_token" => "ref2",
                "expires_in" => 3600
              })
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "a")

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "b")

      second = URI.decode_query(FakeApiClient.last_body(fake_client))
      assert second["grant_type"] == "authorization_code"
      assert second["code"] == "b"

      assert PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)[
               "Authorization"
             ] ==
               "Bearer tok2"
    end

    test "second exchange without refresh token drops the old refresh token" do
      fake_client =
        FakeApiClient.new([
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
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 0})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "a")

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "b")

      assert length(FakeApiClient.requests(fake_client)) == 2
      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(auth.token_manager) == nil

      assert_raise PetstoreClient.Errors.OAuth2TokenException,
                   "The access token has expired and no refresh token is held",
                   fn ->
                     PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(
                       auth
                     )
                   end
    end

    test "failed exchange keeps the previous session" do
      fake_client =
        FakeApiClient.new([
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
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "a")

      assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "bad")
      end

      assert PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)[
               "Authorization"
             ] ==
               "Bearer tok1"
    end

    test "the authorization URL and token request bodies keep one fixed parameter order and encoding" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth,
          "s"
        )

      assert strip_pkce(url) ==
               "https://auth.example.com/authorize?response_type=code&client_id=my-client-id" <>
                 "&redirect_uri=https%3A%2F%2Fapp.example.com%2Fcallback&scope=read%20write&state=s"

      verifier = PetstoreClient.Auth.OAuth.OAuth2TokenManager.code_verifier(auth.token_manager)

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "C")

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)

      assert [{_, exchange}, {_, refresh}] = FakeApiClient.requests(fake_client)

      assert exchange ==
               "grant_type=authorization_code&code=C&client_id=my-client-id&client_secret=my-client-secret" <>
                 "&redirect_uri=https%3A%2F%2Fapp.example.com%2Fcallback&code_verifier=#{verifier}"

      assert refresh ==
               "grant_type=refresh_token&refresh_token=ref1&client_id=my-client-id&client_secret=my-client-secret"
    end

    test "the authorization URL carries a PKCE S256 challenge that the code exchange proves" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      params =
        auth
        |> PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          "s"
        )
        |> query_params()

      assert params["code_challenge_method"] == "S256"
      refute Map.has_key?(params, "nonce")

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
        auth,
        "the-code"
      )

      form = FakeApiClient.last_body(fake_client) |> URI.decode_query()
      verifier = form["code_verifier"]

      assert byte_size(verifier) == 43
      assert verifier =~ ~r/\A[A-Za-z0-9_-]+\z/

      assert params["code_challenge"] ==
               Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
    end

    test "code exchange proves the challenge of the authorization url" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      params =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth
        )
        |> query_params()

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
        auth,
        "the-code"
      )

      verifier =
        FakeApiClient.last_body(fake_client) |> URI.decode_query() |> Map.fetch!("code_verifier")

      assert params["code_challenge"] ==
               Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)
    end

    test "a generated PKCE verifier is 43 unreserved characters and differs on every call" do
      auth = create_authenticator()

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(auth)
      first = PetstoreClient.Auth.OAuth.OAuth2TokenManager.code_verifier(auth.token_manager)

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(auth)
      second = PetstoreClient.Auth.OAuth.OAuth2TokenManager.code_verifier(auth.token_manager)

      assert first =~ ~r/\A[A-Za-z0-9\-._~]{43}\z/
      assert first != second
    end

    test "a call made during a code exchange reuses the discovered configuration" do
      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          %NetworkFailingApiClient{}
        )

      assert_raise RuntimeError, "connection reset", fn ->
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "auth-code-xyz"
        )
      end

      caught =
        try do
          PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)
          nil
        rescue
          e in RuntimeError -> e
        end

      assert caught != nil
      assert caught.message == "Must call exchange_code() before making API requests"
    end

    test "every authorization URL starts a new verifier" do
      auth = create_authenticator()

      first =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth
        )
        |> query_params()

      second =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth
        )
        |> query_params()

      assert first["code_challenge"] != second["code_challenge"]
    end

    test "a code exchange without a built authorization url sends no code verifier" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
        auth,
        "the-code"
      )

      refute String.contains?(FakeApiClient.last_body(fake_client), "code_verifier")
    end

    test "a pkce code verifier is sent only on first code exchange, never on refresh" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 0
              })
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(auth)

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "C")

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)

      assert [{_, exchange}, {_, refresh}] = FakeApiClient.requests(fake_client)
      assert exchange =~ "code_verifier="
      refute refresh =~ "code_verifier"

      # A failed exchange keeps the verifier, so the same code can be tried again with it; a
      # successful one spends it.
      retry_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          },
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok2", "expires_in" => 3600})
          }
        ])

      retrying =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          create_authenticator(),
          retry_client
        )

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
        retrying
      )

      assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          retrying,
          "C1"
        )
      end

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(retrying, "C1")
      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(retrying, "C2")

      assert [{_, _refused}, {_, retried}, {_, spent}] = FakeApiClient.requests(retry_client)
      assert retried =~ "code_verifier="
      refute spent =~ "code_verifier"
    end

    # The exchange is recorded in the shared token manager, not in the struct, so
    # a copy of the authenticator (such as the one the client holds) is ready as
    # soon as exchange_code ran on any other copy, whatever it returned.
    test "a successful code exchange makes the authenticator send the new access token" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body:
              Jason.encode!(%{
                "access_token" => "tok1",
                "refresh_token" => "ref1",
                "expires_in" => 3600
              })
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      _ =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "auth-code-xyz"
        )

      headers = PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)

      assert headers["Authorization"] == "Bearer tok1"
    end

    test "exchanging an empty authorization code is refused" do
      auth = create_authenticator()

      err =
        assert_raise ArgumentError, fn ->
          PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "")
        end

      assert err.message == "Authorization code must not be empty"
    end

    test "exchange code rejects whitespace only code" do
      fake_client = FakeApiClient.new([])
      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      assert_raise ArgumentError, fn ->
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "   ")
      end

      assert FakeApiClient.requests(fake_client) == []
    end

    test "an oauth authenticator with no token refuses to produce headers" do
      auth = create_authenticator()

      assert_raise RuntimeError, "Must call exchange_code() before making API requests", fn ->
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)
      end
    end

    test "the authorization code exchange body uses a fixed parameter order" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 200,
            body: Jason.encode!(%{"access_token" => "tok1", "expires_in" => 3600})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "C")

      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)

      assert FakeApiClient.last_body(fake_client) ==
               "grant_type=authorization_code&code=C&client_id=my-client-id&client_secret=my-client-secret" <>
                 "&redirect_uri=https%3A%2F%2Fapp.example.com%2Fcallback"
    end

    test "the authenticator reports the host it was configured with" do
      auth = create_authenticator()

      assert PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.host(auth) ==
               "https://api.example.com"
    end

    test "auth headers before exchange returns recoverable error" do
      auth = create_authenticator()

      # Calling auth_headers before exchange_code is a precondition
      # violation. It must surface as a catchable exception so callers
      # can recover -- not as a process crash.
      caught =
        try do
          PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)
          nil
        rescue
          e in RuntimeError -> e
        end

      assert caught != nil, "expected auth_headers to raise before exchange_code"
      assert caught.message == "Must call exchange_code() before making API requests"

      # Caller continues normally after rescuing -- no process crash.
      assert PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.host(auth) ==
               "https://api.example.com"
    end

    test "authorize url with existing query string uses amp separator" do
      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.new(
          "https://api.example.com",
          "my-client-id",
          "my-client-secret",
          "https://x.auth0.com/authorize?audience=api",
          "https://x.auth0.com/oauth/token",
          "https://app.example.com/callback",
          ["read"]
        )

      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth
        )

      assert String.contains?(url, "audience=api")
      assert String.contains?(url, "response_type=code")
      assert length(String.split(url, "?")) - 1 == 1
    end

    test "invalidate access token drops the access token and keeps the refresh token" do
      fake_client =
        FakeApiClient.new([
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
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "C")

      assert PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)[
               "Authorization"
             ] ==
               "Bearer tok1"

      assert PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.invalidate_access_token(
               auth
             ) == :ok

      assert PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)[
               "Authorization"
             ] ==
               "Bearer tok2"

      assert [{_, _exchange}, {_, refresh}] = FakeApiClient.requests(fake_client)
      assert refresh =~ "grant_type=refresh_token"
      assert refresh =~ "refresh_token=ref1"
    end

    test "the string form of an authorization code authenticator masks the client secret" do
      auth = create_authenticator()

      refute inspect(auth) =~ "my-client-secret"
      assert inspect(auth) =~ ~s(client_secret: "***")
    end

    test "the redacted repr shows the non secret fields" do
      shown = create_authenticator() |> inspect()

      assert shown =~ ~s(client_id: "my-client-id")
      assert shown =~ ~s(authorization_url: "https://auth.example.com/authorize")
      assert shown =~ ~s(redirect_uri: "https://app.example.com/callback")
      assert shown =~ ~s(client_secret: "***")
      refute shown =~ "my-client-secret"
    end

    test "the PKCE S256 challenge matches the RFC 7636 appendix b value" do
      verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"

      assert Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false) ==
               "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

      {:ok, manager} = PetstoreClient.Auth.OAuth.OAuth2TokenManager.start_link()
      challenge = PetstoreClient.Auth.OAuth.OAuth2TokenManager.begin_pkce(manager)
      drawn = PetstoreClient.Auth.OAuth.OAuth2TokenManager.code_verifier(manager)

      assert challenge == Base.url_encode64(:crypto.hash(:sha256, drawn), padding: false)
    end

    # The published known answers of FIPS 180-4.
    test "the sha256 digest matches the published known answers" do
      for {input, hex} <- [
            {"", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"},
            {"abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"},
            {"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
             "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"}
          ] do
        assert Base.encode16(:crypto.hash(:sha256, input), case: :lower) == hex
      end
    end

    test "the authorization URL encodes spaces between scopes as %20 and never as a plus sign" do
      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          create_authenticator(),
          "s"
        )

      assert url =~ "scope=read%20write"
      refute url =~ "+"
    end

    test "the authorization code flow builds the exact authorize URL with the declared scopes" do
      auth = create_authenticator()

      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth
        )

      assert String.starts_with?(url, "https://auth.example.com/authorize?")
      assert query_params(url)["scope"] == "read write"
    end

    test "the configured authorization endpoint and redirect URI reach the URL exactly as configured" do
      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.new(
          "https://api.example.com",
          "my-client-id",
          "my-client-secret",
          "https://Auth.Example.com:443/authorize",
          "https://auth.example.com/token",
          "https://MyApp.example.com:443/callback",
          ["read"]
        )

      url =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.build_authorization_url(
          auth
        )

      assert String.starts_with?(url, "https://Auth.Example.com:443/authorize?")
      assert query_params(url)["redirect_uri"] == "https://MyApp.example.com:443/callback"

      implicit =
        PetstoreClient.Auth.OAuth.OAuth2ImplicitAuthenticator.new(
          "https://api.example.com",
          "my-client-id",
          "https://Auth.Example.com:443/authorize",
          ["read"]
        )

      implicit_url =
        PetstoreClient.Auth.OAuth.OAuth2ImplicitAuthenticator.build_authorization_url(implicit)

      assert String.starts_with?(
               implicit_url,
               "https://Auth.Example.com:443/authorize?response_type=token&"
             )
    end

    test "auth headers before the code exchange fail naming the exchange call to make first" do
      auth = create_authenticator()

      assert_raise RuntimeError, "Must call exchange_code() before making API requests", fn ->
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)
      end
    end

    test "exchanging a code discards any refresh token previously held" do
      fake_client =
        FakeApiClient.new([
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
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "first"
        )

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "second"
        )

      assert PetstoreClient.Auth.OAuth.OAuth2TokenManager.refresh_token(auth.token_manager) == nil
    end

    test "a non success token response surfaces as an OAuth2 server error with status and body" do
      fake_client =
        FakeApiClient.new([
          %PetstoreClient.ApiHttpResponse{
            status_code: 400,
            body: Jason.encode!(%{"error" => "invalid_grant"})
          }
        ])

      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          fake_client
        )

      error =
        assert_raise PetstoreClient.Errors.OAuth2ServerException, fn ->
          PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
            auth,
            "auth-code-xyz"
          )
        end

      assert error.status_code == 400
      assert error.message =~ "invalid_grant"
    end

    test "a network failure during a token request reaches the caller unchanged" do
      auth = create_authenticator()

      auth =
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
          auth,
          %NetworkFailingApiClient{}
        )

      assert_raise RuntimeError, "connection reset", fn ->
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
          auth,
          "auth-code-xyz"
        )
      end
    end
  end

  test "a restored token authenticates without an exchange and a revoked one needs a new exchange" do
    fake_client =
      FakeApiClient.new([
        %PetstoreClient.ApiHttpResponse{
          status_code: 200,
          body: ~s({"access_token":"tok2","refresh_token":"ref2","expires_in":3600})
        },
        %PetstoreClient.ApiHttpResponse{status_code: 200, body: ""}
      ])

    test_pid = self()

    saved = %PetstoreClient.Auth.OAuth.OAuth2Token{
      access_token: PetstoreClient.SecretString.new(""),
      refresh_token: PetstoreClient.SecretString.new("ref1")
    }

    auth =
      create_authenticator()
      |> PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
        fake_client
      )
      |> PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.restore_token(saved)
      |> PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_token_listener(
        &send(test_pid, {:saved, PetstoreClient.SecretString.expose(&1.refresh_token)})
      )

    assert PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth) == %{
             "Authorization" => "Bearer tok2"
           }

    assert_received {:saved, "ref2"}

    assert PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.revoke_token(
             auth,
             "https://auth.example.com/revoke"
           ) == :ok

    assert FakeApiClient.last_body(fake_client) ==
             "client_id=my-client-id&client_secret=my-client-secret&token=ref2&token_type_hint=refresh_token"

    assert_raise RuntimeError, "Must call exchange_code() before making API requests", fn ->
      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)
    end
  end

  test "shared authenticator state is safe under concurrent use" do
    token = %PetstoreClient.Auth.OAuth.OAuth2Token{
      access_token: PetstoreClient.SecretString.new("t"),
      refresh_token: nil,
      expires_at: DateTime.add(DateTime.utc_now(), 3600, :second)
    }

    auth =
      create_authenticator()
      |> PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.restore_token(token)

    headers =
      1..50
      |> Task.async_stream(
        fn _ ->
          PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)
        end,
        max_concurrency: 50
      )
      |> Enum.map(fn {:ok, headers} -> headers["Authorization"] end)

    assert Enum.all?(headers, &(&1 == "Bearer t")), "every concurrent call sees the same token"
  end

  test "a transport failure during the code exchange reaches the caller as the same error" do
    # The socket stays bound for the whole test and never listens, so it refuses the connection.
    {:ok, socket} = :socket.open(:inet, :stream, :tcp)
    :ok = :socket.bind(socket, %{family: :inet, addr: {127, 0, 0, 1}, port: 0})
    {:ok, %{port: port}} = :socket.sockname(socket)
    on_exit(fn -> :socket.close(socket) end)

    auth =
      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.new(
        "https://api.example.com",
        "my-client-id",
        "my-client-secret",
        "https://auth.example.com/authorize",
        "http://127.0.0.1:#{port}/token",
        "https://app.example.com/callback",
        ["read"]
      )

    auth =
      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.set_api_client(
        auth,
        PetstoreClient.DefaultApiClient.new()
      )

    assert_raise PetstoreClient.Errors.NetworkException, fn ->
      PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(
        auth,
        "auth-code-xyz"
      )
    end
  end

  test "an oauth2 authorization code error is a plain error with no source." do
    auth = create_authenticator()

    unexchanged =
      assert_raise RuntimeError, fn ->
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.auth_headers(auth)
      end

    empty =
      assert_raise ArgumentError, fn ->
        PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator.exchange_code(auth, "")
      end

    for error <- [unexchanged, empty] do
      assert Exception.message(error) != ""
      refute Map.has_key?(error, :cause)
      refute PetstoreClient.Errors.OpenAPIException.open_api_error?(error)
    end
  end
end
