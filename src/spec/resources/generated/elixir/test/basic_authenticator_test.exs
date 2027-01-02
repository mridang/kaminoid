defmodule PetstoreClient.Auth.BasicAuthenticatorTest do
  # Not async: the tests set the credential variables of the whole VM.
  use ExUnit.Case, async: false

  alias PetstoreClient.Auth.ApiKeyAuthenticator
  alias PetstoreClient.Auth.BasicAuthenticator
  alias PetstoreClient.Auth.BearerAuthenticator

  setup do
    saved =
      Map.new(
        ["SWAGGER_PETSTORE_OPEN_API_3_0_USERNAME", "SWAGGER_PETSTORE_OPEN_API_3_0_PASSWORD"],
        fn name -> {name, System.get_env(name)} end
      )

    on_exit(fn -> System.put_env(saved) end)
  end

  describe "BasicAuthenticator" do
    test "a Basic authenticator rejects a username containing a colon with an error" do
      assert_raise ArgumentError, ~r/must not contain ':'/, fn ->
        BasicAuthenticator.new("https://api.example.com", "us:er", "s3cret")
      end
    end

    test "a credential given as a secret is sent plain and never printed" do
      auth =
        BasicAuthenticator.new(
          "https://api.example.com",
          "alice",
          PetstoreClient.SecretString.new("s3cret")
        )

      assert BasicAuthenticator.auth_headers(auth)["Authorization"] == "Basic YWxpY2U6czNjcmV0"
      refute inspect(auth) =~ "s3cret"
    end

    test "the Basic and Bearer scheme authenticators send the same header as their base authenticators" do
      basic = BasicAuthenticator.new("https://api.example.com", "alice", "s3cret")

      admin =
        PetstoreClient.Auth.AdminBasicAuthenticator.new(
          "https://api.example.com",
          "alice",
          "s3cret"
        )

      assert BasicAuthenticator.auth_headers(basic) == %{
               "Authorization" => "Basic YWxpY2U6czNjcmV0"
             }

      assert BasicAuthenticator.auth_headers(admin) == BasicAuthenticator.auth_headers(basic)
      refute inspect(admin) =~ "s3cret"

      bearer = BearerAuthenticator.new("https://api.example.com", "xyz")

      pet_store =
        PetstoreClient.Auth.PetStoreBearerAuthenticator.new("https://api.example.com", "xyz")

      assert BearerAuthenticator.auth_headers(pet_store) ==
               BearerAuthenticator.auth_headers(bearer)

      refute inspect(pet_store) =~ "xyz"

      assert_raise ArgumentError, fn ->
        BasicAuthenticator.new("https://api.example.com", nil, "s3cret")
      end

      assert_raise ArgumentError, fn ->
        PetstoreClient.Auth.AdminBasicAuthenticator.new(
          "https://api.example.com",
          "ali:ce",
          "s3cret"
        )
      end

      assert_raise ArgumentError, fn ->
        PetstoreClient.Auth.PetStoreBearerAuthenticator.new("https://api.example.com", "")
      end
    end

    test "valid credentials produce basic header" do
      auth = BasicAuthenticator.new("https://api.example.com", "alice", "s3cret")
      headers = BasicAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Basic YWxpY2U6czNjcmV0"
    end

    test "basic credentials are read from the environment when none are passed" do
      user = "SWAGGER_PETSTORE_OPEN_API_3_0_USERNAME"
      pass = "SWAGGER_PETSTORE_OPEN_API_3_0_PASSWORD"
      System.put_env(user, "alice")
      System.put_env(pass, "from-env")

      auth = BasicAuthenticator.new("https://api.example.com", nil, nil)

      assert BasicAuthenticator.auth_headers(auth)["Authorization"] ==
               "Basic " <> Base.encode64("alice:from-env")
    end

    test "an environment credential that is set but empty counts as unset and an empty value is refused" do
      user = "SWAGGER_PETSTORE_OPEN_API_3_0_USERNAME"
      pass = "SWAGGER_PETSTORE_OPEN_API_3_0_PASSWORD"
      System.put_env(user, "alice")
      System.put_env(pass, "from-env")

      auth = BasicAuthenticator.new("https://api.example.com", "", "")

      assert BasicAuthenticator.auth_headers(auth)["Authorization"] ==
               "Basic " <> Base.encode64("alice:from-env")
    end

    test "explicit credentials win over the environment" do
      user = "SWAGGER_PETSTORE_OPEN_API_3_0_USERNAME"
      pass = "SWAGGER_PETSTORE_OPEN_API_3_0_PASSWORD"
      System.put_env(user, "env-user")
      System.put_env(pass, "env-pass")

      auth = BasicAuthenticator.new("https://api.example.com", "alice", "explicit-pass")

      assert BasicAuthenticator.auth_headers(auth)["Authorization"] ==
               "Basic " <> Base.encode64("alice:explicit-pass")
    end

    test "missing or empty credentials fail at construction" do
      user = "SWAGGER_PETSTORE_OPEN_API_3_0_USERNAME"
      pass = "SWAGGER_PETSTORE_OPEN_API_3_0_PASSWORD"

      System.put_env(user, "")
      System.delete_env(pass)

      assert_raise ArgumentError,
                   "Missing the credential 'username': pass it, or set the environment variable #{user}",
                   fn -> BasicAuthenticator.new("https://api.example.com", nil, "p") end

      assert_raise ArgumentError,
                   "Missing the credential 'password': pass it, or set the environment variable #{pass}",
                   fn -> BasicAuthenticator.new("https://api.example.com", "alice", nil) end
    end

    test "non-ASCII credentials are encoded with the UTF-8 character set" do
      auth = BasicAuthenticator.new("https://api.example.com", "ünïcødé", "pässwörd")
      headers = BasicAuthenticator.auth_headers(auth)
      assert headers["Authorization"] == "Basic w7xuw69jw7hkw6k6cMOkc3N3w7ZyZA=="
    end

    test "a basic password may contain a colon" do
      auth = BasicAuthenticator.new("https://api.example.com", "alice", "s3:cret")

      assert BasicAuthenticator.auth_headers(auth)["Authorization"] ==
               "Basic " <> Base.encode64("alice:s3:cret")
    end

    test "malformed basic credentials are rejected when the authenticator is built" do
      assert_raise ArgumentError,
                   "Basic auth username must not contain CR, LF, or NUL characters",
                   fn ->
                     BasicAuthenticator.new("https://api.example.com", "ali\nce", "s3cret")
                   end

      assert_raise ArgumentError,
                   "Basic auth username must not contain ':' (RFC 7617 §2)",
                   fn -> BasicAuthenticator.new("https://api.example.com", "ali:ce", "s3cret") end

      assert_raise ArgumentError,
                   "Basic auth password must not contain CR, LF, or NUL characters",
                   fn ->
                     BasicAuthenticator.new("https://api.example.com", "alice", "s3c\rret")
                   end
    end

    test "a credential refused at construction names whether the username or password is wrong" do
      assert_raise ArgumentError, ~r/^Basic auth username must not contain/, fn ->
        PetstoreClient.Auth.BasicAuthenticator.new("https://api.example.com", "ali:ce", "s3cret")
      end

      assert_raise ArgumentError, ~r/^Basic auth password must not contain/, fn ->
        PetstoreClient.Auth.BasicAuthenticator.new("https://api.example.com", "alice", "s3c\rret")
      end
    end

    test "a refused basic credential names the username or password in its error" do
      cases = [
        {["alice\r\n", "s3cret"],
         "Basic auth username must not contain CR, LF, or NUL characters"},
        {["ali:ce", "s3cret"], "Basic auth username must not contain ':' (RFC 7617 §2)"},
        {["alice", "s3c\nret"], "Basic auth password must not contain CR, LF, or NUL characters"}
      ]

      for {[username, password], message} <- cases do
        error =
          assert_raise ArgumentError, fn ->
            BasicAuthenticator.new("https://api.example.com", username, password)
          end

        assert Exception.message(error) == message
      end
    end

    test "rejects username with crlf at construction" do
      assert_raise ArgumentError, fn ->
        BasicAuthenticator.new("https://api.example.com", "alice\r\n", "s3cret")
      end
    end

    test "rejects password with nul at construction" do
      assert_raise ArgumentError, fn ->
        BasicAuthenticator.new("https://api.example.com", "alice", "s3c\0ret")
      end
    end

    test "rejects username with colon at construction" do
      assert_raise ArgumentError, fn ->
        BasicAuthenticator.new("https://api.example.com", "ali:ce", "s3cret")
      end
    end

    test "the string form of the basic scheme masks the password" do
      auth = BasicAuthenticator.new("https://api.example.com", "alice", "s3cret")

      refute inspect(auth) =~ "s3cret"
      assert inspect(auth) =~ "***"
    end
  end

  # bearer-no-empty-token-guard: an empty/whitespace Bearer token must be
  # rejected at construction, not silently emit `Authorization: Bearer `.
  describe "BearerAuthenticator empty-token guard" do
  end

  # authenticator-secret-in-default-string-repr: the secret must never
  # appear in the authenticator's default Inspect representation.
  describe "secret redaction in default inspect" do
    test "the string form of a basic authenticator never contains the password" do
      auth =
        BasicAuthenticator.new("https://api.example.com", "alice", "super-secret-pw")

      refute inspect(auth) =~ "super-secret-pw"
      assert inspect(auth) =~ "alice"
      assert inspect(auth) =~ ~s(password: "***")
    end

    test "a basic authenticator masks the password in its debug output" do
      secret = Enum.join(["super", "secret", "pw"], "-")
      auth = BasicAuthenticator.new("https://api.example.com", "alice", secret)

      refute inspect(auth) =~ secret
      assert inspect(auth) =~ ~s(password: "***")
    end

    test "the redacted repr shows host and username and masks the password" do
      auth = BasicAuthenticator.new("https://api.example.com", "alice", "super-secret-pw")

      assert inspect(auth) =~ ~s(host: "https://api.example.com")
      assert inspect(auth) =~ ~s(username: "alice")
      assert inspect(auth) =~ ~s(password: "***")
    end

    test "an API key authenticator does not leak its key in its default debug output" do
      auth =
        ApiKeyAuthenticator.new(
          "https://api.example.com",
          "X-Api-Key",
          "super-secret-key",
          :header
        )

      refute inspect(auth) =~ "super-secret-key"
      assert inspect(auth) =~ ~s(key_param_name: "X-Api-Key")
      assert inspect(auth) =~ "location: :header"
    end

    test "a generic authenticator without credentials ignores the environment variables of the security schemes and fails" do
      # A generic authenticator reads its own variables only, never those of a security scheme.
      scheme_variables = %{
        "SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_USERNAME" => "alice",
        "SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_PASSWORD" => "env-secret",
        "SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN" => "from-environment"
      }

      own = [
        "SWAGGER_PETSTORE_OPEN_API_3_0_USERNAME",
        "SWAGGER_PETSTORE_OPEN_API_3_0_PASSWORD",
        "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
      ]

      saved =
        Map.new(own ++ Map.keys(scheme_variables), fn name -> {name, System.get_env(name)} end)

      on_exit(fn -> System.put_env(saved) end)

      Enum.each(own, &System.delete_env/1)
      System.put_env(scheme_variables)

      assert_raise ArgumentError,
                   "Missing the credential 'username': pass it, or set the environment variable SWAGGER_PETSTORE_OPEN_API_3_0_USERNAME",
                   fn -> BasicAuthenticator.new("https://api.example.com", nil, nil) end

      assert_raise ArgumentError,
                   "Missing the credential 'token': pass it, or set the environment variable SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN",
                   fn -> BearerAuthenticator.new("https://api.example.com", nil) end
    end

    test "each credential field takes its passed value or else its own environment variable" do
      user = "SWAGGER_PETSTORE_OPEN_API_3_0_USERNAME"
      pass = "SWAGGER_PETSTORE_OPEN_API_3_0_PASSWORD"
      System.put_env(user, "env-user")
      System.put_env(pass, "env-pass")

      only_password = BasicAuthenticator.new("https://api.example.com", nil, "explicit-pass")

      assert BasicAuthenticator.auth_headers(only_password)["Authorization"] ==
               "Basic " <> Base.encode64("env-user:explicit-pass")

      only_user = BasicAuthenticator.new("https://api.example.com", "alice", nil)

      assert BasicAuthenticator.auth_headers(only_user)["Authorization"] ==
               "Basic " <> Base.encode64("alice:env-pass")

      from_environment = BasicAuthenticator.new("https://api.example.com", nil, nil)
      System.put_env(pass, "changed")

      assert BasicAuthenticator.auth_headers(from_environment)["Authorization"] ==
               "Basic " <> Base.encode64("env-user:env-pass")

      mixed = BasicAuthenticator.new("https://api.example.com", "bob", nil)

      assert BasicAuthenticator.auth_headers(mixed)["Authorization"] ==
               "Basic " <> Base.encode64("bob:changed")
    end
  end

  test "a construction error for rejected credentials never includes the rejected value" do
    bearer_error =
      assert_raise ArgumentError, fn ->
        BearerAuthenticator.new("https://api.example.com", "tok\r\nInjected: yes")
      end

    refute Exception.message(bearer_error) =~ "tok\r\nInjected"
    refute Exception.message(bearer_error) =~ "Injected"

    error =
      assert_raise ArgumentError, fn ->
        PetstoreClient.Auth.BasicAuthenticator.new(
          "https://api.example.com",
          "alice",
          "sec\rret-9"
        )
      end

    refute Exception.message(error) =~ "sec"
    refute Exception.message(error) =~ "ret-9"
  end

  describe "DigestAuthenticator" do
    alias PetstoreClient.Auth.DigestAuthenticator

    # The example of RFC 7616 section 3.9.1.
    @rfc_nonce "7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v"
    @rfc_opaque "FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS"
    @rfc_cnonce "f2/wE4q74E6zIJEtWaHKaf5wv/H5QzzpXusqGemxURZJ"

    defp rfc_digest do
      auth = DigestAuthenticator.new("https://api.example.com", "Mufasa", "Circle of Life")
      %{auth | cnonce_source: fn -> @rfc_cnonce end}
    end

    defp rfc_challenge(algorithm) do
      ~s(Digest realm="http-auth@example.org", qop="auth, auth-int", algorithm=#{algorithm}, ) <>
        ~s(nonce="#{@rfc_nonce}", opaque="#{@rfc_opaque}")
    end

    defp rfc_header(algorithm, response) do
      ~s(Digest username="Mufasa", realm="http-auth@example.org", nonce="#{@rfc_nonce}", ) <>
        ~s(uri="/dir/index.html", algorithm=#{algorithm}, response="#{response}", qop=auth, nc=00000001, ) <>
        ~s(cnonce="#{@rfc_cnonce}", opaque="#{@rfc_opaque}")
    end

    defp hex(algorithm, text), do: algorithm |> :crypto.hash(text) |> Base.encode16(case: :lower)

    test "the MD5 answer to the RFC 7616 example challenge has the expected response and field order" do
      auth = rfc_digest()

      assert DigestAuthenticator.authorization(auth, "GET", "/dir/index.html") == nil
      assert DigestAuthenticator.accept_challenge(auth, rfc_challenge("MD5"))

      assert DigestAuthenticator.authorization(auth, "GET", "/dir/index.html") ==
               rfc_header("MD5", "8ca523f5e9506fed4657c9700eebdbec")

      assert DigestAuthenticator.auth_headers(auth) == %{}
    end

    test "the SHA 256 digest answer to the RFC 7616 example challenge has the expected response" do
      auth = rfc_digest()
      assert DigestAuthenticator.accept_challenge(auth, rfc_challenge("SHA-256"))

      assert DigestAuthenticator.authorization(auth, "GET", "/dir/index.html") ==
               rfc_header(
                 "SHA-256",
                 "753927fa0e85d155564e2e272a28d1802ca10daf4496794697cf8db5856cb6c1"
               )

      for {algorithm, hash} <- [{"MD5-sess", :md5}, {"SHA-256-sess", :sha256}] do
        sess = rfc_digest()
        assert DigestAuthenticator.accept_challenge(sess, rfc_challenge(algorithm))

        first =
          hex(
            hash,
            "#{hex(hash, "Mufasa:http-auth@example.org:Circle of Life")}:#{@rfc_nonce}:#{@rfc_cnonce}"
          )

        expected =
          hex(
            hash,
            "#{first}:#{@rfc_nonce}:00000001:#{@rfc_cnonce}:auth:#{hex(hash, "GET:/dir/index.html")}"
          )

        assert DigestAuthenticator.authorization(sess, "GET", "/dir/index.html") ==
                 rfc_header(algorithm, expected)
      end
    end

    test "a challenge without qop is answered in the RFC 2069 form" do
      auth = rfc_digest()

      assert DigestAuthenticator.accept_challenge(auth, [
               ~s(Basic realm="other"),
               ~S(digest realm="r\"1", nonce="n1")
             ])

      first = hex(:md5, ~s(Mufasa:r"1:Circle of Life))
      expected = hex(:md5, "#{first}:n1:#{hex(:md5, "GET:/a?b=c")}")

      assert DigestAuthenticator.authorization(auth, "GET", "/a?b=c") ==
               ~S(Digest username="Mufasa", realm="r\"1", nonce="n1", uri="/a?b=c", response=") <>
                 expected <> ~s(")
    end

    test "a challenge offering only qop auth int or an unknown algorithm is not answered" do
      auth = rfc_digest()

      refute DigestAuthenticator.accept_challenge(
               auth,
               ~s(Digest realm="r", nonce="n", qop="auth-int")
             )

      refute DigestAuthenticator.accept_challenge(
               auth,
               ~s(Digest realm="r", nonce="n", qop="auth", algorithm=SHA-512-256)
             )

      assert DigestAuthenticator.authorization(auth, "GET", "/") == nil
    end

    test "unusable credentials fail at construction and the password is masked" do
      for {username, secret, message} <- [
            {"", "pw", "Digest username must not be empty"},
            {"al\nice", "pw", "Digest credentials must not contain a line break or NUL"},
            {"alice", "p\rw", "Digest credentials must not contain a line break or NUL"},
            {"alice", "p\0w", "Digest credentials must not contain a line break or NUL"},
            {~s(al"ice), "pw", "Digest username must not contain a double quote"}
          ] do
        error =
          assert_raise ArgumentError, fn ->
            DigestAuthenticator.new("https://api.example.com", username, secret)
          end

        assert Exception.message(error) == message
      end

      shown = inspect(rfc_digest())
      assert shown =~ "***"
      refute shown =~ "Circle of Life"
    end
  end
end
