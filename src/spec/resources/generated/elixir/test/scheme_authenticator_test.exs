defmodule PetstoreClient.SchemeAuthenticatorTest do
  use ExUnit.Case, async: false

  @host "https://api.example.com"

  # The authenticator of each security scheme and, for each credential it takes,
  # the argument name and the environment variable it falls back to.
  @schemes [
    {PetstoreClient.Auth.PetStoreBasicAuthenticator,
     [
       {"username", "SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_USERNAME"},
       {"password", "SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BASIC_PASSWORD"}
     ]},
    {PetstoreClient.Auth.AdminBasicAuthenticator,
     [
       {"username", "SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_USERNAME"},
       {"password", "SWAGGER_PETSTORE_OPEN_API_3_0_ADMIN_BASIC_PASSWORD"}
     ]},
    {PetstoreClient.Auth.ArchiveDigestAuthenticator,
     [
       {"username", "SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_USERNAME"},
       {"password", "SWAGGER_PETSTORE_OPEN_API_3_0_ARCHIVE_DIGEST_PASSWORD"}
     ]},
    {PetstoreClient.Auth.PetStoreBearerAuthenticator,
     [{"token", "SWAGGER_PETSTORE_OPEN_API_3_0_PET_STORE_BEARER_TOKEN"}]},
    {PetstoreClient.Auth.ServiceTokenAuthenticator,
     [{"token", "SWAGGER_PETSTORE_OPEN_API_3_0_SERVICE_TOKEN_TOKEN"}]},
    {PetstoreClient.Auth.ApiKeyHeaderAuthenticator,
     [{"api_key", "SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_HEADER_API_KEY"}]},
    {PetstoreClient.Auth.InternalApiKeyAuthenticator,
     [{"api_key", "SWAGGER_PETSTORE_OPEN_API_3_0_INTERNAL_API_KEY_API_KEY"}]},
    {PetstoreClient.Auth.ApiKeyQueryAuthenticator,
     [{"api_key", "SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_QUERY_API_KEY"}]},
    {PetstoreClient.Auth.SessionCookieAuthenticator,
     [{"api_key", "SWAGGER_PETSTORE_OPEN_API_3_0_SESSION_COOKIE_API_KEY"}]},
    {PetstoreClient.Auth.ApiKeySchemeAuthenticator,
     [{"api_key", "SWAGGER_PETSTORE_OPEN_API_3_0_API_KEY_API_KEY"}]},
    {PetstoreClient.Auth.OAuth.MachineAuthClientCredentialsAuthenticator,
     [
       {"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_ID"},
       {"client_secret", "SWAGGER_PETSTORE_OPEN_API_3_0_MACHINE_AUTH_CLIENT_SECRET"}
     ]},
    {PetstoreClient.Auth.OAuth.LegacyAuthPasswordAuthenticator,
     [
       {"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_ID"},
       {"client_secret", "SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_CLIENT_SECRET"},
       {"username", "SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_USERNAME"},
       {"password", "SWAGGER_PETSTORE_OPEN_API_3_0_LEGACY_AUTH_PASSWORD"}
     ]},
    {PetstoreClient.Auth.OAuth.UserAuthAuthorizationCodeAuthenticator,
     [
       {"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_ID"},
       {"client_secret", "SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_CLIENT_SECRET"},
       {"redirect_uri", "SWAGGER_PETSTORE_OPEN_API_3_0_USER_AUTH_REDIRECT_URI"}
     ]},
    {PetstoreClient.Auth.OAuth.BrowserAuthImplicitAuthenticator,
     [{"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_BROWSER_AUTH_CLIENT_ID"}]},
    {PetstoreClient.Auth.OAuth.DeviceAuthDeviceAuthorizationAuthenticator,
     [{"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_DEVICE_AUTH_CLIENT_ID"}]},
    {PetstoreClient.Auth.OAuth.AdoptionAuthAuthorizationCodeAuthenticator,
     [
       {"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_ID"},
       {"client_secret", "SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_CLIENT_SECRET"},
       {"redirect_uri", "SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_AUTH_REDIRECT_URI"}
     ]},
    {PetstoreClient.Auth.OAuth.PkceAuthAuthorizationCodeAuthenticator,
     [
       {"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_ID"},
       {"client_secret", "SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_CLIENT_SECRET"},
       {"redirect_uri", "SWAGGER_PETSTORE_OPEN_API_3_0_PKCE_AUTH_REDIRECT_URI"}
     ]},
    {PetstoreClient.Auth.OAuth.AdoptionClientAuthClientCredentialsAuthenticator,
     [
       {"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_ID"},
       {"client_secret", "SWAGGER_PETSTORE_OPEN_API_3_0_ADOPTION_CLIENT_AUTH_CLIENT_SECRET"}
     ]},
    {PetstoreClient.Auth.OAuth.SsoAuthAuthenticator,
     [
       {"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_ID"},
       {"client_secret", "SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_CLIENT_SECRET"},
       {"redirect_uri", "SWAGGER_PETSTORE_OPEN_API_3_0_SSO_AUTH_REDIRECT_URI"}
     ]},
    {PetstoreClient.Auth.OAuth.PartnerAuthClientCredentialsAuthenticator,
     [
       {"client_id", "SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_ID"},
       {"client_secret", "SWAGGER_PETSTORE_OPEN_API_3_0_PARTNER_AUTH_CLIENT_SECRET"}
     ]}
  ]

  # The modules of the schemes that send HTTP Basic credentials; a Digest scheme also takes a
  # username and a password but answers a challenge instead.
  Module.register_attribute(__MODULE__, :basic_modules, accumulate: true)
  @basic_modules PetstoreClient.Auth.PetStoreBasicAuthenticator
  @basic_modules PetstoreClient.Auth.AdminBasicAuthenticator

  # The basic schemes are the Basic ones whose credentials are a username and a password.
  @basic_schemes for {module, [{"username", user_env}, {"password", pass_env}]} <- @schemes,
                     module in @basic_modules,
                     do: {module, user_env, pass_env}

  @bearer_schemes for {module, [{"token", env}]} <- @schemes, do: {module, env}

  setup do
    names = for {_module, vars} <- @schemes, {_arg, env} <- vars, do: env
    saved = Map.new(names, fn name -> {name, System.get_env(name)} end)
    Enum.each(names, &System.delete_env/1)

    on_exit(fn ->
      Enum.each(saved, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end)

    :ok
  end

  defp build(module, args), do: apply(module, :new, args)

  # An empty variable counts as unset: building the authenticator fails and names each variable.
  defp assert_empty_variables_are_named(module) do
    {^module, vars} = List.keyfind!(@schemes, module, 0)

    for {arg, env} <- vars do
      Enum.each(vars, fn {other, other_env} -> System.put_env(other_env, "from-env-" <> other) end)

      System.put_env(env, "")

      assert_raise ArgumentError, ~r/'#{arg}'.*#{env}/, fn ->
        build(module, [@host])
      end
    end
  end

  # Records the URL a discovery request is sent to, and answers with a valid document.
  defmodule DiscoveryRecorder do
    defstruct []

    def send_request(%__MODULE__{}, :get, url, _headers, nil) do
      send(self(), {:discovered, url})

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

  test "generated scheme wrapper discovers from its spec url and sends the open id scope" do
    for {module, vars} <- @schemes do
      auth = build(module, [@host | Enum.map(vars, fn {arg, _env} -> "explicit-" <> arg end)])

      case auth do
        %{__struct__: PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator} ->
          authenticator =
            PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
              auth,
              %DiscoveryRecorder{}
            )

          url =
            PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(
              authenticator
            )

          assert_received {:discovered, discovered_url}
          assert discovered_url == auth.openid_connect_url
          assert url =~ "scope=openid"

        _other ->
          :ok
      end
    end

    discovery = "https://auth.example.com/.well-known/openid-configuration"

    auth =
      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.new(
        @host,
        discovery,
        "my-client-id",
        "my-client-secret",
        "https://app.example.com/callback",
        []
      )

    authenticator =
      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.set_api_client(
        auth,
        %DiscoveryRecorder{}
      )

    url =
      PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator.build_authorization_url(authenticator)

    assert_received {:discovered, ^discovery}
    assert url =~ "response_type=code"
    assert url =~ "client_id=my-client-id"
    assert url =~ "redirect_uri=https%3A%2F%2Fapp.example.com%2Fcallback"
    assert url =~ "scope=openid"
  end

  defp field_text(auth, name) do
    case Map.fetch!(auth, String.to_atom(name)) do
      %{__struct__: PetstoreClient.SecretString} = secret ->
        PetstoreClient.SecretString.expose(secret)

      value ->
        value
    end
  end

  # Runs the body once per scheme with a clean environment; the scheme is named in any failure.
  defp each_scheme(fun) do
    for {module, vars} <- @schemes do
      Enum.each(@schemes, fn {_m, vs} ->
        Enum.each(vs, fn {_a, env} -> System.delete_env(env) end)
      end)

      try do
        fun.(module, vars)
      rescue
        error in [ExUnit.AssertionError] ->
          reraise %{error | message: "#{inspect(module)}: " <> error.message}, __STACKTRACE__
      end
    end
  end

  test "every generated scheme authenticator can be loaded from the package" do
    refute Enum.empty?(@schemes)

    for {module, _vars} <- @schemes do
      assert Code.ensure_loaded?(module), "#{inspect(module)} is not loaded"
    end
  end

  test "a scheme reads its own credential variables from the environment" do
    each_scheme(fn module, vars ->
      Enum.each(vars, fn {arg, env} -> System.put_env(env, "from-env-" <> arg) end)

      auth = build(module, [@host])

      for {arg, _env} <- vars do
        assert field_text(auth, arg) == "from-env-" <> arg
      end
    end)
  end

  test "a credential passed explicitly wins over its environment variable" do
    each_scheme(fn module, vars ->
      Enum.each(vars, fn {arg, env} -> System.put_env(env, "from-env-" <> arg) end)
      [{first, _env} | rest] = vars

      auth = build(module, [@host, "explicit-" <> first | Enum.map(rest, fn _ -> nil end)])

      assert field_text(auth, first) == "explicit-" <> first

      for {arg, _env} <- rest do
        assert field_text(auth, arg) == "from-env-" <> arg
      end
    end)
  end

  test "a bearer scheme wrapper prefers a passed token provider over the environment token" do
    for {module, env} <- @bearer_schemes do
      auth = build(module, [@host, fn -> "from-provider" end])

      assert PetstoreClient.Auth.BearerAuthenticator.auth_headers(auth) ==
               %{"Authorization" => "Bearer from-provider"}

      System.put_env(env, "from-env")
      auth = build(module, [@host, fn -> "from-provider" end])

      assert PetstoreClient.Auth.BearerAuthenticator.auth_headers(auth) ==
               %{"Authorization" => "Bearer from-provider"}
    end
  end

  test "scheme authenticators accept the same arguments as their base authenticators" do
    each_scheme(fn module, vars ->
      # A module is loaded on its first call, so the check loads it before it asks about its functions.
      assert {:module, ^module} = Code.ensure_loaded(module)
      assert function_exported?(module, :new, 1 + length(vars))
    end)

    for {module, _user_env, _pass_env} <- @basic_schemes do
      base = PetstoreClient.Auth.BasicAuthenticator.new(@host, "alice", "s3cret")
      scheme = build(module, [@host, "alice", "s3cret"])

      assert PetstoreClient.Auth.BasicAuthenticator.auth_headers(scheme) ==
               PetstoreClient.Auth.BasicAuthenticator.auth_headers(base)
    end

    for {module, _env} <- @bearer_schemes do
      base = PetstoreClient.Auth.BearerAuthenticator.new(@host, "tok")
      scheme = build(module, [@host, "tok"])

      assert PetstoreClient.Auth.BearerAuthenticator.auth_headers(scheme) ==
               PetstoreClient.Auth.BearerAuthenticator.auth_headers(base)
    end
  end

  test "every bearer scheme counts an empty environment variable as unset and fails naming it" do
    for {module, env} <- @bearer_schemes do
      System.put_env(env, "")
      error = assert_raise ArgumentError, fn -> build(module, [@host]) end
      assert Exception.message(error) =~ env
    end
  end

  test "an oauth2 credential read from the environment with a line break is refused" do
    each_scheme(fn module, vars ->
      for {arg, env} <- vars do
        Enum.each(vars, fn {other, other_env} ->
          System.put_env(other_env, "from-env-" <> other)
        end)

        System.put_env(env, "bad\r\nvalue")

        assert_raise ArgumentError,
                     "The credential '#{arg}' must not contain CR, LF or NUL",
                     fn ->
                       build(module, [@host])
                     end
      end
    end)
  end

  test "explicit arguments need no environment" do
    each_scheme(fn module, vars ->
      args = Enum.map(vars, fn {arg, _env} -> "explicit-" <> arg end)

      auth = build(module, [@host | args])

      for {arg, _env} <- vars do
        assert field_text(auth, arg) == "explicit-" <> arg
      end
    end)
  end

  test "a missing credential error names the variable that should have supplied it" do
    each_scheme(fn module, vars ->
      for {arg, env} <- vars do
        Enum.each(vars, fn {other, other_env} ->
          System.put_env(other_env, "from-env-" <> other)
        end)

        System.delete_env(env)

        assert_raise ArgumentError, ~r/'#{arg}'.*#{env}/, fn ->
          build(module, [@host])
        end
      end
    end)
  end

  test "an empty environment variable for the basic scheme counts as unset and fails naming it" do
    each_scheme(fn module, vars ->
      for {arg, env} <- vars do
        Enum.each(vars, fn {other, other_env} ->
          System.put_env(other_env, "from-env-" <> other)
        end)

        System.put_env(env, "")

        assert_raise ArgumentError, ~r/'#{arg}'.*#{env}/, fn ->
          build(module, [@host])
        end
      end
    end)
  end

  test "the client provides a generated wrapper class for every security scheme the spec declares" do
    for module <- [
          PetstoreClient.Auth.PetStoreBasicAuthenticator,
          PetstoreClient.Auth.AdminBasicAuthenticator,
          PetstoreClient.Auth.ArchiveDigestAuthenticator,
          PetstoreClient.Auth.PetStoreBearerAuthenticator,
          PetstoreClient.Auth.ServiceTokenAuthenticator,
          PetstoreClient.Auth.ApiKeyHeaderAuthenticator,
          PetstoreClient.Auth.InternalApiKeyAuthenticator,
          PetstoreClient.Auth.ApiKeyQueryAuthenticator,
          PetstoreClient.Auth.SessionCookieAuthenticator,
          PetstoreClient.Auth.ApiKeySchemeAuthenticator,
          PetstoreClient.Auth.OAuth.MachineAuthClientCredentialsAuthenticator,
          PetstoreClient.Auth.OAuth.LegacyAuthPasswordAuthenticator,
          PetstoreClient.Auth.OAuth.UserAuthAuthorizationCodeAuthenticator,
          PetstoreClient.Auth.OAuth.BrowserAuthImplicitAuthenticator,
          PetstoreClient.Auth.OAuth.DeviceAuthDeviceAuthorizationAuthenticator,
          PetstoreClient.Auth.OAuth.AdoptionAuthAuthorizationCodeAuthenticator,
          PetstoreClient.Auth.OAuth.PkceAuthAuthorizationCodeAuthenticator,
          PetstoreClient.Auth.OAuth.AdoptionClientAuthClientCredentialsAuthenticator,
          PetstoreClient.Auth.OAuth.SsoAuthAuthenticator,
          PetstoreClient.Auth.OAuth.PartnerAuthClientCredentialsAuthenticator
        ] do
      assert Code.ensure_loaded?(module)
    end
  end

  test "every scheme authenticator is exported from the package entry point and builds on its base authenticator" do
    # A scheme module has no struct of its own: `new` builds its base authenticator, which is the
    # module that implements the behaviour and takes the challenge callback.
    for {module, base} <- [
          {PetstoreClient.Auth.PetStoreBasicAuthenticator,
           PetstoreClient.Auth.BasicAuthenticator},
          {PetstoreClient.Auth.AdminBasicAuthenticator, PetstoreClient.Auth.BasicAuthenticator},
          {PetstoreClient.Auth.ArchiveDigestAuthenticator,
           PetstoreClient.Auth.DigestAuthenticator},
          {PetstoreClient.Auth.PetStoreBearerAuthenticator,
           PetstoreClient.Auth.BearerAuthenticator},
          {PetstoreClient.Auth.ServiceTokenAuthenticator,
           PetstoreClient.Auth.BearerAuthenticator},
          {PetstoreClient.Auth.ApiKeyHeaderAuthenticator,
           PetstoreClient.Auth.ApiKeyAuthenticator},
          {PetstoreClient.Auth.InternalApiKeyAuthenticator,
           PetstoreClient.Auth.ApiKeyAuthenticator},
          {PetstoreClient.Auth.ApiKeyQueryAuthenticator, PetstoreClient.Auth.ApiKeyAuthenticator},
          {PetstoreClient.Auth.SessionCookieAuthenticator,
           PetstoreClient.Auth.ApiKeyAuthenticator},
          {PetstoreClient.Auth.ApiKeySchemeAuthenticator,
           PetstoreClient.Auth.ApiKeyAuthenticator},
          {PetstoreClient.Auth.OAuth.MachineAuthClientCredentialsAuthenticator,
           PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator},
          {PetstoreClient.Auth.OAuth.LegacyAuthPasswordAuthenticator,
           PetstoreClient.Auth.OAuth.OAuth2PasswordAuthenticator},
          {PetstoreClient.Auth.OAuth.UserAuthAuthorizationCodeAuthenticator,
           PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator},
          {PetstoreClient.Auth.OAuth.BrowserAuthImplicitAuthenticator,
           PetstoreClient.Auth.OAuth.OAuth2ImplicitAuthenticator},
          {PetstoreClient.Auth.OAuth.DeviceAuthDeviceAuthorizationAuthenticator,
           PetstoreClient.Auth.OAuth.OAuth2DeviceAuthorizationAuthenticator},
          {PetstoreClient.Auth.OAuth.AdoptionAuthAuthorizationCodeAuthenticator,
           PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator},
          {PetstoreClient.Auth.OAuth.PkceAuthAuthorizationCodeAuthenticator,
           PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator},
          {PetstoreClient.Auth.OAuth.AdoptionClientAuthClientCredentialsAuthenticator,
           PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator},
          {PetstoreClient.Auth.OAuth.SsoAuthAuthenticator,
           PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator},
          {PetstoreClient.Auth.OAuth.PartnerAuthClientCredentialsAuthenticator,
           PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator}
        ] do
      {^module, vars} = List.keyfind!(@schemes, module, 0)

      assert Code.ensure_loaded?(module)

      assert is_struct(
               build(module, [@host | Enum.map(vars, fn {arg, _env} -> "explicit-" <> arg end)]),
               base
             )

      assert PetstoreClient.Auth.Authenticator in Keyword.get(
               base.module_info(:attributes),
               :behaviour,
               []
             )

      assert function_exported?(base, :set_challenge_callback, 2)
    end
  end

  describe "every scheme" do
    test "a scheme authenticator fails at construction naming its variable when it is empty" do
      Enum.each(@schemes, fn {module, _vars} -> assert_empty_variables_are_named(module) end)
    end
  end

  test "an empty environment variable for the admin basic scheme counts as unset and fails naming it" do
    assert_empty_variables_are_named(PetstoreClient.Auth.AdminBasicAuthenticator)
  end

  test "the api key header scheme treats an empty variable as unset and names it" do
    assert_empty_variables_are_named(PetstoreClient.Auth.ApiKeyHeaderAuthenticator)
  end

  test "an empty environment variable for the api key query scheme counts as unset" do
    assert_empty_variables_are_named(PetstoreClient.Auth.ApiKeyQueryAuthenticator)
  end

  test "an empty session cookie variable counts as unset and fails naming it" do
    assert_empty_variables_are_named(PetstoreClient.Auth.SessionCookieAuthenticator)
  end

  test "an empty sso auth credential variable makes construction fail and the error names it" do
    assert_empty_variables_are_named(PetstoreClient.Auth.OAuth.SsoAuthAuthenticator)
  end

  test "an empty environment variable for a second bearer scheme counts as unset and fails naming it" do
    assert_empty_variables_are_named(PetstoreClient.Auth.ServiceTokenAuthenticator)
  end

  test "the internal api key scheme treats an empty variable as unset and names it" do
    assert_empty_variables_are_named(PetstoreClient.Auth.InternalApiKeyAuthenticator)
  end

  # Reports the body of a token request to the test, and answers with a token.
  defmodule TokenRequestRecorder do
    defstruct [:test]

    def send_request(%__MODULE__{test: test}, :post, _url, _headers, body) do
      send(test, {:token_request_body, body})

      %PetstoreClient.ApiHttpResponse{
        status_code: 200,
        body: Jason.encode!(%{"access_token" => "tok", "expires_in" => 3600})
      }
    end
  end

  test "a client credentials wrapper reads both credentials from its own environment variables" do
    module = PetstoreClient.Auth.OAuth.MachineAuthClientCredentialsAuthenticator
    {^module, vars} = List.keyfind!(@schemes, module, 0)
    env = Map.new(vars)
    System.put_env(env["client_id"], "env-id")
    System.put_env(env["client_secret"], "env-client-secret")

    module
    |> build([@host])
    |> PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.set_api_client(
      %TokenRequestRecorder{test: self()}
    )
    |> PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator.auth_headers()

    assert_received {:token_request_body, body}
    sent = URI.decode_query(body)
    assert sent["client_id"] == "env-id"
    assert sent["client_secret"] == "env-client-secret"
  end

  test "an empty environment variable for the client credentials scheme counts as unset and fails naming it" do
    assert_empty_variables_are_named(
      PetstoreClient.Auth.OAuth.MachineAuthClientCredentialsAuthenticator
    )
  end

  test "an empty password scheme variable counts as unset and fails naming it" do
    assert_empty_variables_are_named(PetstoreClient.Auth.OAuth.LegacyAuthPasswordAuthenticator)
  end

  test "an empty authorization code environment variable counts as unset and fails naming it" do
    assert_empty_variables_are_named(
      PetstoreClient.Auth.OAuth.UserAuthAuthorizationCodeAuthenticator
    )
  end

  test "every implicit scheme counts an empty environment variable as unset and fails naming it" do
    assert_empty_variables_are_named(PetstoreClient.Auth.OAuth.BrowserAuthImplicitAuthenticator)
  end

  # The variables a generic authenticator once fell back to are set, and are not read.
  test "an authenticator reads only the environment variables it is told to read" do
    names = [
      "SWAGGER_PETSTORE_OPEN_API_3_0_CLIENT_ID",
      "SWAGGER_PETSTORE_OPEN_API_3_0_CLIENT_SECRET",
      "SWAGGER_PETSTORE_OPEN_API_3_0_USERNAME",
      "SWAGGER_PETSTORE_OPEN_API_3_0_PASSWORD"
    ]

    saved = Map.new(names, fn name -> {name, System.get_env(name)} end)

    on_exit(fn ->
      Enum.each(saved, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end)

    Enum.each(names, &System.put_env(&1, "from-env"))
    url = "https://auth.example.com"

    calls = [
      {"client_id", PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator,
       [@host, nil, "secret", url, []]},
      {"client_secret", PetstoreClient.Auth.OAuth.OAuth2ClientCredentialsAuthenticator,
       [@host, "id", nil, url, []]},
      {"username", PetstoreClient.Auth.OAuth.OAuth2PasswordAuthenticator,
       [@host, "id", "secret", url, nil, "pass", []]},
      {"password", PetstoreClient.Auth.OAuth.OAuth2PasswordAuthenticator,
       [@host, "id", "secret", url, "user", nil, []]},
      {"client_id", PetstoreClient.Auth.OAuth.OAuth2AuthorizationCodeAuthenticator,
       [@host, nil, "secret", url, url, url, []]},
      {"client_id", PetstoreClient.Auth.OAuth.OAuth2ImplicitAuthenticator, [@host, nil, url, []]},
      {"client_id", PetstoreClient.Auth.OAuth.OAuth2DeviceAuthorizationAuthenticator,
       [@host, nil, url, url, []]},
      {"client_id", PetstoreClient.Auth.OAuth.OpenIdConnectAuthenticator,
       [@host, url, nil, "secret", url, []]}
    ]

    for {field, module, args} <- calls do
      assert_raise ArgumentError,
                   "Missing the credential '#{field}': pass it as an argument",
                   fn ->
                     build(module, args)
                   end
    end

    # The bearer authenticator reads only its own token variable, not an unrelated one.
    own = "SWAGGER_PETSTORE_OPEN_API_3_0_TOKEN"
    unrelated = "SWAGGER_PETSTORE_OPEN_API_3_0_UNRELATED"
    previous_own = System.get_env(own)
    previous_unrelated = System.get_env(unrelated)

    try do
      System.delete_env(own)
      System.put_env(unrelated, "not-a-token")

      assert_raise ArgumentError, ~r/Missing the credential 'token'/, fn ->
        PetstoreClient.Auth.BearerAuthenticator.new("https://api.example.com", nil)
      end
    after
      if previous_own, do: System.put_env(own, previous_own), else: System.delete_env(own)

      if previous_unrelated,
        do: System.put_env(unrelated, previous_unrelated),
        else: System.delete_env(unrelated)
    end
  end

  test "a scheme that declares a metadata URL exposes it as a constant on its wrapper" do
    assert PetstoreClient.Auth.OAuth.MachineAuthClientCredentialsAuthenticator.metadata_url() ==
             "https://auth.example.com/.well-known/oauth-authorization-server"
  end

  describe "generated basic scheme wrappers" do
    test "generated basic scheme wrappers emit the same basic header as the base authenticator" do
      refute @basic_schemes == []

      for {module, user_env, pass_env} <- @basic_schemes do
        System.put_env(user_env, "alice")
        System.put_env(pass_env, "s3cret")

        wrapper = apply(module, :new, [@host])
        base = PetstoreClient.Auth.BasicAuthenticator.new(@host, "alice", "s3cret")

        assert PetstoreClient.Auth.BasicAuthenticator.auth_headers(wrapper) ==
                 %{"Authorization" => "Basic YWxpY2U6czNjcmV0"}

        assert PetstoreClient.Auth.BasicAuthenticator.auth_headers(wrapper) ==
                 PetstoreClient.Auth.BasicAuthenticator.auth_headers(base)

        assert PetstoreClient.Auth.BasicAuthenticator.host(wrapper) == "https://api.example.com"
      end
    end

    test "generated scheme wrapper emits a basic header and masks the password" do
      refute @basic_schemes == []

      for {module, user_env, pass_env} <- @basic_schemes do
        System.put_env(user_env, "alice")
        System.put_env(pass_env, "s3cret")

        auth = apply(module, :new, [@host])

        assert PetstoreClient.Auth.BasicAuthenticator.auth_headers(auth)["Authorization"] ==
                 "Basic YWxpY2U6czNjcmV0"

        refute inspect(auth) =~ "s3cret"

        System.put_env(user_env, "al:ice")
        assert_raise ArgumentError, fn -> apply(module, :new, [@host]) end
        System.put_env(user_env, "alice")
      end
    end
  end

  describe "generated bearer scheme wrappers" do
    test "generated bearer scheme wrappers emit a Bearer header and keep their own name" do
      refute @bearer_schemes == []

      for {module, env} <- @bearer_schemes do
        System.put_env(env, "from-env-token")

        wrapper = apply(module, :new, [@host])

        assert function_exported?(module, :new, 1)
        assert %PetstoreClient.Auth.BearerAuthenticator{host: @host} = wrapper

        assert PetstoreClient.Auth.BearerAuthenticator.auth_headers(wrapper) ==
                 %{"Authorization" => "Bearer from-env-token"}
      end
    end
  end

  test "no two security schemes share a credential environment variable" do
    names =
      for {_module, credentials} <- @schemes, {_argument, env_name} <- credentials, do: env_name

    assert length(names) > 1
    assert names == Enum.uniq(names)
  end
end
