defmodule PetstoreClient.Auth.BearerAuthenticatorTest do
  # Not async: the tests set the credential variables of the whole VM.
  use ExUnit.Case, async: false

  alias PetstoreClient.Auth.BearerAuthenticator

  setup do
    saved =
      Map.new(
        ["SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN", "SWAGGER_PETSTORE_OPEN_API_3_0_UNRELATED"],
        fn name -> {name, System.get_env(name)} end
      )

    on_exit(fn -> System.put_env(saved) end)
  end

  describe "BearerAuthenticator" do
    test "a credential given as a secret is sent plain and never printed" do
      auth =
        BearerAuthenticator.new(
          "https://api.example.com",
          PetstoreClient.SecretString.new("opaque-value")
        )

      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer opaque-value"
      refute inspect(auth) =~ "opaque-value"
    end

    test "a token from a token provider is sent under the same Bearer prefix rule as a static token" do
      for {provider, expected} <- [
            {fn -> "xyz" end, "Bearer xyz"},
            {fn -> "Bearer xyz" end, "Bearer xyz"}
          ] do
        auth = BearerAuthenticator.new("https://api.example.com", provider)
        assert BearerAuthenticator.auth_headers(auth)["Authorization"] == expected
      end
    end

    test "a client built without a host or token takes each from the environment when not passed" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "from-env")

      auth = BearerAuthenticator.new("https://api.example.com", nil)
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer from-env"
    end

    test "raw token is prefixed with bearer" do
      auth = BearerAuthenticator.new("https://api.example.com", "xyz")
      headers = BearerAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Bearer xyz"
    end

    test "already prefixed token is not doubled" do
      auth = BearerAuthenticator.new("https://api.example.com", "Bearer xyz")
      headers = BearerAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Bearer xyz"
    end

    test "a lowercase bearer prefix on the token is stripped" do
      auth = BearerAuthenticator.new("https://api.example.com", "bearer xyz")
      headers = BearerAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Bearer xyz"
    end

    test "mixed case bearer prefix is stripped" do
      auth = BearerAuthenticator.new("https://api.example.com", "BeArEr xyz")
      headers = BearerAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Bearer xyz"
    end

    test "a bearer authenticator refuses an empty or whitespace only token" do
      for token <- [
            "",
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

    test "a bearer token with crlf or non ascii characters is rejected as rfc 7230 forbids them" do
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

    test "unicode space is not blank so the printable ascii check rejects it" do
      error =
        assert_raise ArgumentError, fn ->
          BearerAuthenticator.new("https://api.example.com", "\u00A0\u2003")
        end

      assert error.message ==
               "Bearer token must contain only printable ASCII characters (RFC 7230 §3.2.6)"
    end

    test "token that merely begins with the word bearer is kept whole" do
      auth = BearerAuthenticator.new("https://api.example.com", "bearerxyz")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer bearerxyz"
    end

    test "doubled bearer prefix is stripped only once" do
      auth = BearerAuthenticator.new("https://api.example.com", "Bearer Bearer xyz")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer Bearer xyz"
    end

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

    test "an explicit token wins over the environment" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "env-token")

      auth = BearerAuthenticator.new("https://api.example.com", "explicit-token")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer explicit-token"
    end

    test "an authenticator with no credential source is refused at construction" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.delete_env(name)

      assert_raise ArgumentError,
                   "Missing the credential 'token': pass it, or set the environment variable #{name}",
                   fn ->
                     BearerAuthenticator.new("https://api.example.com", nil)
                   end
    end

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

    test "a client built without a token reads it from the environment" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "env-token")

      auth = BearerAuthenticator.new("https://api.example.com", nil)

      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer env-token"
    end

    test "the environment variable is read once at construction" do
      System.put_env("SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN", "first")
      auth = BearerAuthenticator.new("https://api.example.com", nil)
      System.put_env("SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN", "second")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer first"
    end

    test "token provider is called for every request" do
      {:ok, counter} = Agent.start_link(fn -> 0 end)

      provider = fn ->
        "t" <> Integer.to_string(Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end))
      end

      auth = BearerAuthenticator.new("https://api.example.com", provider)

      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer t1"
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer t2"

      sent = for _ <- 1..3, do: BearerAuthenticator.auth_headers(auth)["Authorization"]
      assert sent == ["Bearer t3", "Bearer t4", "Bearer t5"]
      refute inspect(auth) =~ "#Function"
    end

    # A token and a provider share the one credential argument, so a call that names both has no function.
    test "passing both a token and a token provider is rejected with an error" do
      assert_raise UndefinedFunctionError, ~r/BearerAuthenticator\.new\/3/, fn ->
        apply(BearerAuthenticator, :new, ["https://api.example.com", "a", fn -> "b" end])
      end
    end

    test "a provider result is validated like a fixed token" do
      auth = BearerAuthenticator.new("https://api.example.com", fn -> "" end)

      assert_raise ArgumentError, ~r/Bearer token must not be empty/, fn ->
        BearerAuthenticator.auth_headers(auth)
      end
    end

    # authenticator-secret-in-default-string-repr: the token must never
    # appear in the authenticator's default Inspect representation.
    test "the redacted repr shows the host and masks the token" do
      auth = BearerAuthenticator.new("https://api.example.com", "super-secret-token")

      assert inspect(auth) =~ ~s(host: "https://api.example.com")
      assert inspect(auth) =~ ~s(token: "***")
      refute inspect(auth) =~ "super-secret-token"
    end

    test "the bearer authenticator names itself with the token masked" do
      auth = BearerAuthenticator.new("https://api.example.com", "super-secret-token")

      assert inspect(auth) =~ "PetstoreClient.Auth.BearerAuthenticator"
      refute inspect(auth) =~ "super-secret-token"
    end

    test "generated scheme wrapper emits a bearer header and masks the token" do
      wrapper =
        PetstoreClient.Auth.PetStoreBearerAuthenticator.new("https://api.example.com", "xyz")

      assert BearerAuthenticator.auth_headers(wrapper) == %{"Authorization" => "Bearer xyz"}
      refute inspect(wrapper) =~ "xyz"

      assert_raise ArgumentError, fn ->
        PetstoreClient.Auth.PetStoreBearerAuthenticator.new("https://api.example.com", "")
      end
    end

    test "an empty environment token counts as unset and construction fails naming the variable" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "")

      assert_raise ArgumentError, ~r/#{name}/, fn ->
        BearerAuthenticator.new("https://api.example.com", nil)
      end
    end

    test "a bearer token with an inner space or tab is sent as it is" do
      auth = BearerAuthenticator.new("https://api.example.com", "abc def\tghi")

      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer abc def\tghi"
    end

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

    test "the string form of a bearer authenticator masks the token" do
      auth = BearerAuthenticator.new("https://api.example.com", "super-secret-token")

      refute inspect(auth) =~ "super-secret-token"
      assert inspect(auth) =~ "api.example.com"
      assert inspect(auth) =~ ~s(token: "***")
    end

    test "an empty or unset environment variable counts as no value" do
      name = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      System.put_env(name, "")

      auth = BearerAuthenticator.new("https://api.example.com", "explicit-token")
      assert BearerAuthenticator.auth_headers(auth)["Authorization"] == "Bearer explicit-token"

      assert_raise ArgumentError,
                   "Missing the credential 'token': pass it, or set the environment variable #{name}",
                   fn -> BearerAuthenticator.new("https://api.example.com", nil) end
    end

    test "a secret passed to an authenticator never appears in a stack trace error message or dump" do
      secret = "s3cr3t-token-value"

      try do
        BearerAuthenticator.new("https://api.example.com", secret <> "\x01")
      rescue
        error in ArgumentError ->
          refute Exception.message(error) =~ secret
          refute Exception.format(:error, error, __STACKTRACE__) =~ secret
          refute inspect(error) =~ secret
      else
        _ -> flunk("a token with a control character must be rejected at construction")
      end
    end
  end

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

  test "a credential given in code is used when the environment variable is empty" do
    System.put_env("SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN", "")

    auth = BearerAuthenticator.new("https://api.example.com", "given-in-code")

    assert BearerAuthenticator.auth_headers(auth) == %{"Authorization" => "Bearer given-in-code"}
  end

  test "a token provider may return its value asynchronously" do
    auth =
      BearerAuthenticator.new("https://api.example.com", fn ->
        Task.async(fn ->
          Process.sleep(10)
          "late-token"
        end)
        |> Task.await()
      end)

    assert BearerAuthenticator.auth_headers(auth) == %{"Authorization" => "Bearer late-token"}
  end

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
