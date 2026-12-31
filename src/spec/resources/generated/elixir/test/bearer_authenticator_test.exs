defmodule PetstoreClient.Auth.BearerAuthenticatorTest do
  # Not async: the tests set the credential variables of the whole VM.
  use ExUnit.Case, async: false

  alias PetstoreClient.Auth.BearerAuthenticator

  setup do
    saved =
      Map.new(
        [
          "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN",
          "SWAGGER_PETSTORE_OPEN_API_3_0_UNRELATED_AUTH007"
        ],
        fn name -> {name, System.get_env(name)} end
      )

    on_exit(fn -> System.put_env(saved) end)
  end

  describe "BearerAuthenticator" do
    @tag bhv: "authsecret001"
    test "a credential given as a secret is sent as its plain value and never printed" do
      auth =
        BearerAuthenticator.new(
          "https://api.example.com",
          PetstoreClient.SecretString.new("opaque-value")
        )

      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer opaque-value"
      refute inspect(auth) =~ "opaque-value"
    end

    @tag bhv: "misc194"
    test "a token from a token provider is sent under the same Bearer prefix rule as a static token" do
      for {provider, expected} <- [
            {fn -> "xyz" end, "Bearer xyz"},
            {fn -> "Bearer xyz" end, "Bearer xyz"}
          ] do
        auth = BearerAuthenticator.new("https://api.example.com", provider)
        assert BearerAuthenticator.auth_headers(auth)["Authorization"] == expected
      end
    end

    @tag bhv: "misc187"
    test "a client built without a host or token takes each from the environment when not passed" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "from-env")

      auth = BearerAuthenticator.new("https://api.example.com", nil)
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer from-env"
    end

    @tag bhv: "authbearer009"
    test "raw token is prefixed with bearer" do
      auth = BearerAuthenticator.new("https://api.example.com", "xyz")
      headers = BearerAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Bearer xyz"
    end

    @tag bhv: "authbearer003"
    test "already prefixed token is not doubled" do
      auth = BearerAuthenticator.new("https://api.example.com", "Bearer xyz")
      headers = BearerAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Bearer xyz"
    end

    @tag bhv: "authbearer007"
    test "a lowercase bearer prefix on the token is stripped" do
      auth = BearerAuthenticator.new("https://api.example.com", "bearer xyz")
      headers = BearerAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Bearer xyz"
    end

    @tag bhv: "authbearer008"
    test "mixed case bearer prefix is stripped" do
      auth = BearerAuthenticator.new("https://api.example.com", "BeArEr xyz")
      headers = BearerAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Bearer xyz"
    end

    @tag bhv: "authbearer005"
    test "empty token is rejected at construction" do
      error =
        assert_raise ArgumentError, fn ->
          BearerAuthenticator.new("https://api.example.com", "")
        end

      assert error.message ==
               "Bearer token must not be empty"
    end

    @tag bhv: "authbearer017"
    test "whitespace only token is rejected at construction" do
      for token <- [
            "   ",
            "\t",
            "\f",
            "\v",
            " \f ",
            " \t\n\v\f\r",
            " \t\r\n\f\v ",
            " ",
            "\n",
            "\r",
            "  \n"
          ] do
        error =
          assert_raise ArgumentError, fn ->
            BearerAuthenticator.new("https://api.example.com", token)
          end

        assert error.message ==
                 "Bearer token must not be empty"
      end
    end

    @tag bhv: "authbearer012"
    test "rejects crlf and non ascii characters that rfc 7230 forbids" do
      for token <- [
            "abc\r\ndef",
            "abc\rdef",
            "töken",
            "tok\r\nInjected: yes",
            "ñoño",
            "ab\x01cd",
            "tok\x7F",
            "café",
            "t\nok",
            "toké",
            "tok\r\nX-Injected: yes",
            "tok\x01",
            "tok\x7Fen",
            " 　"
          ] do
        error =
          assert_raise ArgumentError, fn ->
            BearerAuthenticator.new("https://api.example.com", token)
          end

        assert error.message ==
                 "Bearer token must contain only printable ASCII characters (RFC 7230 §3.2.6)"
      end
    end

    @tag bhv: "authbearer016"
    test "unicode space is not blank so the printable ascii check rejects it" do
      error =
        assert_raise ArgumentError, fn ->
          BearerAuthenticator.new("https://api.example.com", "\u00A0\u2003")
        end

      assert error.message ==
               "Bearer token must contain only printable ASCII characters (RFC 7230 §3.2.6)"
    end

    @tag bhv: "authbearer015"
    test "token that merely begins with the word bearer is kept whole" do
      auth = BearerAuthenticator.new("https://api.example.com", "bearerxyz")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer bearerxyz"
    end

    @tag bhv: "authbearer004"
    test "doubled bearer prefix is stripped only once" do
      auth = BearerAuthenticator.new("https://api.example.com", "Bearer Bearer xyz")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer Bearer xyz"
    end

    @tag bhv: "auth038"
    test "a passed token provider is used even when the environment holds a token" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "from-env")

      auth = BearerAuthenticator.new("https://api.example.com", fn -> "from-provider" end)
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer from-provider"
    end

    test "a token provider is called for every request and wins over the environment token" do
      {:ok, counter} = Agent.start_link(fn -> 0 end)
      System.put_env("SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN", "env-token")

      provider = fn ->
        "provided-" <>
          Integer.to_string(Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end))
      end

      auth = BearerAuthenticator.new("https://explicit.example.com", provider)

      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer provided-1"
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer provided-2"
    end

    @tag bhv: "authbearer018"
    test "an explicit token wins over the environment" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "env-token")

      auth = BearerAuthenticator.new("https://api.example.com", "explicit-token")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer explicit-token"
    end

    @tag bhv: "auth004"
    test "an authenticator with no credential source is refused at construction" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.delete_env(name)

      assert_raise ArgumentError,
                   "Missing the credential 'token': pass it, or set the environment variable #{name}",
                   fn ->
                     BearerAuthenticator.new("https://api.example.com", nil)
                   end
    end

    @tag bhv: "lifecycle013"
    test "fails when the client is built with no token and no variable" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      message = "Missing the credential 'token': pass it, or set the environment variable #{name}"

      System.put_env(name, "")

      assert_raise ArgumentError, message, fn ->
        BearerAuthenticator.new("https://api.example.com", nil)
      end

      System.delete_env(name)

      assert_raise ArgumentError, message, fn ->
        BearerAuthenticator.new("https://api.example.com", nil)
      end
    end

    @tag bhv: "authbearer010"
    test "a client built without a token reads it from the environment" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "env-token")

      auth = BearerAuthenticator.new("https://api.example.com", nil)

      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer env-token"
    end

    @tag bhv: "authbearer025"
    test "the environment variable is read once at construction" do
      System.put_env("SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN", "first")
      auth = BearerAuthenticator.new("https://api.example.com", nil)
      System.put_env("SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN", "second")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer first"
    end

    @tag bhv: "authbearer014"
    test "token provider is called for every request" do
      {:ok, counter} = Agent.start_link(fn -> 0 end)

      provider = fn ->
        "t" <> Integer.to_string(Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end))
      end

      auth = BearerAuthenticator.new("https://api.example.com", provider)

      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer t1"
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer t2"
      refute inspect(auth) =~ "#Function"
    end

    @tag bhv: "authbearer002"
    test "a provider result is validated like a fixed token" do
      auth = BearerAuthenticator.new("https://api.example.com", fn -> "" end)

      assert_raise ArgumentError, ~r/Bearer token must not be empty/, fn ->
        BearerAuthenticator.auth_headers(auth)
      end
    end

    # authenticator-secret-in-default-string-repr: the token must never
    # appear in the authenticator's default Inspect representation.
    @tag bhv: "authbearer013"
    test "the redacted repr shows the host and masks the token" do
      auth = BearerAuthenticator.new("https://api.example.com", "super-secret-token")

      assert inspect(auth) =~ ~s(host: "https://api.example.com")
      refute inspect(auth) =~ "super-secret-token"
    end

    @tag bhv: "authbearer001"
    test "the bearer authenticator names itself with the token masked" do
      auth = BearerAuthenticator.new("https://api.example.com", "super-secret-token")

      assert inspect(auth) =~ "PetstoreClient.Auth.BearerAuthenticator"
      refute inspect(auth) =~ "super-secret-token"
    end

    @tag bhv: "authbearer006"
    test "generated scheme wrapper emits a bearer header and masks the token" do
      wrapper =
        PetstoreClient.Auth.PetStoreBearerAuthenticator.new("https://api.example.com", "xyz")

      assert BearerAuthenticator.auth_headers(wrapper) == %{"Authorization" => "Bearer xyz"}
      refute inspect(wrapper) =~ "xyz"

      assert_raise ArgumentError, fn ->
        PetstoreClient.Auth.PetStoreBearerAuthenticator.new("https://api.example.com", "")
      end
    end

    @tag bhv: "authbearer019"
    test "an empty environment token counts as unset and construction fails naming the variable" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "")

      assert_raise ArgumentError, ~r/#{name}/, fn ->
        BearerAuthenticator.new("https://api.example.com", nil)
      end
    end

    @tag bhv: "authbearer029"
    test "a bearer token with an inner space or tab is sent as it is" do
      auth = BearerAuthenticator.new("https://api.example.com", "abc def\tghi")

      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer abc def\tghi"
    end

    @tag bhv: "authbearer022"
    test "a bearer authenticator rejects a non ASCII token at construction" do
      for token <- ["ñoño", "töken", "tökén", "café-token", "abc\x7Fdef", "abc\0def", "abc\rdef"] do
        error =
          assert_raise ArgumentError, fn ->
            BearerAuthenticator.new("https://api.example.com", token)
          end

        assert error.message ==
                 "Bearer token must contain only printable ASCII characters (RFC 7230 §3.2.6)"
      end
    end

    @tag bhv: "authbearer011"
    test "the string form of a bearer authenticator masks the token" do
      auth = BearerAuthenticator.new("https://api.example.com", "super-secret-token")

      refute inspect(auth) =~ "super-secret-token"
      assert inspect(auth) =~ "api.example.com"
      assert inspect(auth) =~ ~s(token: "***")
    end

    @tag bhv: "auth003"
    test "an empty or unset environment variable counts as no value" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "")

      auth = BearerAuthenticator.new("https://api.example.com", "explicit-token")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer explicit-token"

      assert_raise ArgumentError,
                   "Missing the credential 'token': pass it, or set the environment variable #{name}",
                   fn -> BearerAuthenticator.new("https://api.example.com", nil) end
    end

    @tag bhv: "auth007"
    test "an authenticator reads only the environment variables it is told to read" do
      own = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      other = "SWAGGER_PETSTORE_OPEN_API_3_0_UNRELATED_AUTH007"
      System.delete_env(own)
      System.put_env(other, "not-a-token")

      assert_raise ArgumentError, ~r/Missing the credential 'token'/, fn ->
        BearerAuthenticator.new("https://api.example.com", nil)
      end
    end

    @tag bhv: "auth018"
    test "a secret passed to an authenticator never appears in a stack trace error message or dump" do
      secret = "abc\r\nsecret-token-018"

      try do
        BearerAuthenticator.new("https://api.example.com", secret)
      rescue
        error in ArgumentError ->
          refute Exception.message(error) =~ "secret-token-018"
          refute Exception.format(:error, error, __STACKTRACE__) =~ "secret-token-018"
      else
        _ -> flunk("a token with a CR/LF must be rejected at construction")
      end
    end
  end

  @tag bhv: "merged003"
  test "a bearer authenticator refuses an empty token when it is built" do
    for token <- ["", "   "] do
      assert_raise ArgumentError, "Bearer token must not be empty", fn ->
        BearerAuthenticator.new("https://api.example.com", token)
      end
    end
  end

  @tag bhv: "merged005"
  test "a bearer token with ordinary punctuation is accepted and sent" do
    token = "abc.def-123_ghi~jkl+mno/pqr=="
    authenticator = BearerAuthenticator.new("https://api.example.com", token)
    test_pid = self()

    adapter = fn request ->
      send(test_pid, {:authorization, Req.Request.get_header(request, "authorization")})
      {request, Req.Response.new(status: 200, body: "")}
    end

    transport = PetstoreClient.TransportOptions.new(req_options: [adapter: adapter])

    state = %{
      config: PetstoreClient.Configuration.new(base_url: "https://api.example.com"),
      api_client: PetstoreClient.DefaultApiClient.new(transport),
      authenticator: authenticator
    }

    assert {:ok, _} =
             PetstoreClient.Api.BaseApi.invoke_api(
               state,
               :get,
               "/things",
               %{},
               %{},
               nil,
               ["application/json"],
               "application/json",
               nil
             )

    expected = "Bearer " <> token
    assert_received {:authorization, [^expected]}
  end

  @tag bhv: "merged044"
  test "a credential given in code is used when the environment variable is empty" do
    System.put_env("SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN", "")

    auth = BearerAuthenticator.new("https://api.example.com", "given-in-code")

    assert BearerAuthenticator.auth_headers(auth) == %{"Authorization" => "Bearer given-in-code"}
  end

  @tag bhv: "merged197"
  test "a synchronous token provider also serves the synchronous header getter" do
    auth = BearerAuthenticator.new("https://api.example.com", fn -> "from-provider" end)

    assert BearerAuthenticator.auth_headers(auth) == %{"Authorization" => "Bearer from-provider"}
  end

  @tag bhv: "merged203"
  test "a token provider is asked again for each request" do
    {:ok, issued} = Agent.start_link(fn -> 0 end)
    provider = fn -> "token-#{Agent.get_and_update(issued, &{&1 + 1, &1 + 1})}" end
    auth = BearerAuthenticator.new("https://api.example.com", provider)

    sent = for _ <- 1..3, do: BearerAuthenticator.auth_headers(auth)["Authorization"]

    assert sent == ["Bearer token-1", "Bearer token-2", "Bearer token-3"]
  end

  @tag bhv: "merged233"
  test "concurrent reads of a token provider each receive the same token" do
    auth = BearerAuthenticator.new("https://api.example.com", fn -> "shared-token" end)

    results =
      1..32
      |> Enum.map(fn _ -> Task.async(fn -> BearerAuthenticator.auth_headers(auth) end) end)
      |> Task.await_many()

    assert length(results) == 32
    assert Enum.uniq(results) == [%{"Authorization" => "Bearer shared-token"}]
  end

  test "the text form of each generated authenticator names its own type" do
    host = "https://api.example.com"

    for {name, auth} <- [
          {"BasicAuthenticator",
           PetstoreClient.Auth.AdminBasicAuthenticator.new(host, "alice", "s3cret")},
          {"BearerAuthenticator",
           PetstoreClient.Auth.PetStoreBearerAuthenticator.new(host, "xyz")},
          {"ApiKeyAuthenticator", PetstoreClient.Auth.ApiKeyQueryAuthenticator.new(host, "k1")}
        ] do
      assert String.starts_with?(inspect(auth), "%#{inspect(PetstoreClient.Auth)}.#{name}{")
    end
  end
end
